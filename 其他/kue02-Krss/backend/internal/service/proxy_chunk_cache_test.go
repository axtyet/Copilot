package service_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

/**
 * v2 分块磁盘缓存专项：
 *  - 命中流式读（不整段进内存）、任意 Range 切片正确；
 *  - 开放式 / 后缀 / 越界 416；
 *  - 中途断开保留已写满分片，后续 seek 直接复用、不再出网；
 *  - 并发同 URL 不踩坏；旧 v1 单文件条目兼容；裁剪整目录剔除。
 */

func readAllStream(t *testing.T, stream *service.MediaStream) []byte {
	t.Helper()
	data, err := io.ReadAll(stream.Body)
	require.NoError(t, err)
	require.NoError(t, stream.Body.Close())
	return data
}

func cacheFileNames(t *testing.T, dir string) []string {
	t.Helper()
	var files []string
	require.NoError(t, filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if !d.IsDir() {
			files = append(files, d.Name())
		}
		return nil
	}))
	return files
}

// 开放式 bytes=0- 边收边写分块；之后中间片段与整段都从磁盘命中，上游只被调一次。
func TestChunkCache_RangeServedFromDiskAfterOpenEndedFill(t *testing.T) {
	const total = 3 << 20
	up := newMediaUpstream(t, total)
	svc := newProxy(t, t.TempDir())

	first, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=0-")
	require.NoError(t, err)
	readAllStream(t, first)
	require.Equal(t, int32(1), up.hitCount(), "首播出网一次")

	// 中间跨两个分片的片段：磁盘命中，字节正确，不再出网。
	second, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=1048576-2621439")
	require.NoError(t, err)
	require.Equal(t, http.StatusPartialContent, second.StatusCode)
	mid := readAllStream(t, second)
	require.Equal(t, up.body[1048576:2621440], mid)
	require.Equal(t, int32(1), up.hitCount(), "跨分片片段必须走磁盘")

	// 整段也命中磁盘。
	third, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "")
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, third.StatusCode)
	all := readAllStream(t, third)
	require.Equal(t, up.body, all)
	require.Equal(t, int32(1), up.hitCount())
}

// 后缀 Range（bytes=-N）从磁盘命中最后 N 字节。
func TestChunkCache_SuffixRangeFromDisk(t *testing.T) {
	const total = 3 << 20
	up := newMediaUpstream(t, total)
	svc := newProxy(t, t.TempDir())

	first, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=0-")
	require.NoError(t, err)
	readAllStream(t, first)

	stream, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=-1024")
	require.NoError(t, err)
	require.Equal(t, http.StatusPartialContent, stream.StatusCode)
	tail := readAllStream(t, stream)
	require.Equal(t, up.body[total-1024:], tail)
	require.Equal(t, int32(1), up.hitCount())
}

// 越界起点回 416 + `bytes */total`，不出网。
func TestChunkCache_OutOfRange416(t *testing.T) {
	const total = 3 << 20
	up := newMediaUpstream(t, total)
	svc := newProxy(t, t.TempDir())

	first, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=0-")
	require.NoError(t, err)
	readAllStream(t, first)

	stream, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=999999999-")
	require.NoError(t, err)
	require.Equal(t, http.StatusRequestedRangeNotSatisfiable, stream.StatusCode)
	require.Equal(t, "bytes */3145728", stream.ContentRange)
	readAllStream(t, stream)
	require.Equal(t, int32(1), up.hitCount())
}

// 中途断开：已写满的分片保留且可复用，未写满的当前块丢弃。
func TestChunkCache_AbortKeepsCompletedChunkReusable(t *testing.T) {
	const total = 3 << 20
	up := newMediaUpstream(t, total)
	cacheDir := t.TempDir()
	svc := newProxy(t, cacheDir)

	stream, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=0-")
	require.NoError(t, err)

	// 读 1.5 MiB（写满第 0 块，第 1 块只写一半）后断开。
	buf := make([]byte, 1<<20+512<<10)
	_, err = io.ReadFull(stream.Body, buf)
	require.NoError(t, err)
	require.NoError(t, stream.Body.Close())

	// 磁盘上：meta.json + 完整的第 0 块；第 1 块残缺不保留。
	var files []string
	require.NoError(t, filepath.WalkDir(cacheDir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if !d.IsDir() {
			files = append(files, d.Name())
		}
		return nil
	}))
	require.Contains(t, files, "meta.json")
	require.Contains(t, files, "0.bin")
	require.NotContains(t, files, "1.bin")

	// 已完成的第 0 块后续 seek 直接命中磁盘，不再出网。
	second, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=0-1023")
	require.NoError(t, err)
	got := readAllStream(t, second)
	require.Equal(t, up.body[:1024], got)
	require.Equal(t, int32(1), up.hitCount(), "第 0 块已落盘，不该再向上游要")

	// 未完成的第 1 块区间仍需出网补。
	third, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=1048576-1049599")
	require.NoError(t, err)
	require.Equal(t, int32(2), up.hitCount())
	got3 := readAllStream(t, third)
	require.Equal(t, up.body[1048576:1049600], got3)
}

// 并发同 URL：只有一个写盘方，两路字节都正确，-race 下无踩坏。
func TestChunkCache_ConcurrentSameURL(t *testing.T) {
	const total = 2 << 20
	up := newMediaUpstream(t, total)
	svc := newProxy(t, t.TempDir())

	var wg sync.WaitGroup
	var firstErr, secondErr error
	var first, second []byte
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			stream, err := svc.FetchMediaStream(context.Background(), up.server.URL+"/v.mp4", "", "bytes=0-")
			if err != nil {
				if idx == 0 {
					firstErr = err
				} else {
					secondErr = err
				}
				return
			}
			data := readAllStream(t, stream)
			if idx == 0 {
				first = data
			} else {
				second = data
			}
		}(i)
	}
	wg.Wait()
	require.NoError(t, firstErr)
	require.NoError(t, secondErr)
	require.Equal(t, up.body, first)
	require.Equal(t, up.body, second)
}

// 旧 v1 单文件条目（图片整段）仍能被 Range 流式读取，不读坏、不崩溃。
func TestChunkCache_LegacyV1Compat(t *testing.T) {
	server, hits := imageUpstream(t)
	svc := newProxy(t, t.TempDir())

	// 无 Range 整段走缓冲路径，写 v1 条目。
	whole, err := svc.FetchMedia(context.Background(), server.URL+"/a.png", "", "")
	require.NoError(t, err)
	require.Equal(t, onePixelPNG, whole.Data)

	// Range 从 v1 条目流式切片命中。
	stream, err := svc.FetchMediaStream(context.Background(), server.URL+"/a.png", "", "bytes=0-3")
	require.NoError(t, err)
	require.Equal(t, http.StatusPartialContent, stream.StatusCode)
	got := readAllStream(t, stream)
	require.Equal(t, onePixelPNG[:4], got)
	require.Equal(t, int32(1), atomic.LoadInt32(hits), "v1 命中不该再出网")
}

// 裁剪时 v2 条目整目录剔除（meta + 全部分片一起清）。
func TestChunkCache_PruneRemovesWholeV2Dir(t *testing.T) {
	// 上限 2MiB：首条 1MiB 留下，第二条触发裁剪把最早的 v2 整目录剔除。
	svc := service.NewProxyService(network.NewClientFactoryForTest(&http.Client{}), nil).WithMediaCache(t.TempDir(), 2<<20)

	body := bytes.Repeat([]byte("x"), 1<<20)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("Content-Length", strconv.Itoa(len(body)))
		_, _ = w.Write(body)
	}))
	defer server.Close()

	for i := 0; i < 2; i++ {
		stream, err := svc.FetchMediaStream(context.Background(), server.URL+"/v"+string(rune('a'+i))+".mp4", "", "")
		require.NoError(t, err)
		readAllStream(t, stream)
	}

	files, bytesCached := svc.MediaCacheStats()
	require.LessOrEqual(t, bytesCached, int64(2<<20), "裁剪后总量必须回到上限之内（实际 %d）", bytesCached)
	require.Positive(t, files)
}

// 非对齐起点的填充/续填：首块缺前缀不能落成「大小完整但内容错位」的分片；
// 已有完整旧片时按块内偏移折算跳过量，后续分片仍按绝对偏移对齐。
func TestChunkCache_MidChunkResumeKeepsChunksAligned(t *testing.T) {
	const total = 4 << 20
	up := newMediaUpstream(t, total)
	cacheDir := t.TempDir()
	svc := newProxy(t, cacheDir)
	url := up.server.URL + "/v.mp4"

	// 1) 从块 1 中间开始拉到块 2 末尾：块 1 缺前缀不落盘，块 2 必须完整对齐。
	s1, err := svc.FetchMediaStream(context.Background(), url, "", "bytes=1500000-3145727")
	require.NoError(t, err)
	require.Equal(t, up.body[1500000:3145728], readAllStream(t, s1))
	require.NotContains(t, cacheFileNames(t, cacheDir), "1.bin", "缺前缀的块 1 不得落盘")

	// 块 2 已完整落盘：单独取块 2 应磁盘命中、不出网。
	hits := up.hitCount()
	s2, err := svc.FetchMediaStream(context.Background(), url, "", "bytes=2097152-3145727")
	require.NoError(t, err)
	require.Equal(t, up.body[2097152:3145728], readAllStream(t, s2))
	require.Equal(t, hits, up.hitCount(), "对齐落盘的块 2 应直接被复用")

	// 2) 补齐块 0，再从块 1 中间开始续填：块 1 仍丢弃，跨过已完整块 2，块 3 对齐落盘。
	s3, err := svc.FetchMediaStream(context.Background(), url, "", "bytes=0-1048575")
	require.NoError(t, err)
	require.Equal(t, up.body[:1048576], readAllStream(t, s3))

	s4, err := svc.FetchMediaStream(context.Background(), url, "", "bytes=1500000-")
	require.NoError(t, err)
	require.Equal(t, up.body[1500000:], readAllStream(t, s4))
	require.Contains(t, cacheFileNames(t, cacheDir), "3.bin", "块 3 应按绝对偏移对齐落盘")
	require.NotContains(t, cacheFileNames(t, cacheDir), "1.bin")

	// 3) 已落盘块直接复用，内容不串位。
	hitsBefore := up.hitCount()
	s5, err := svc.FetchMediaStream(context.Background(), url, "", "bytes=0-1048575")
	require.NoError(t, err)
	require.Equal(t, up.body[:1048576], readAllStream(t, s5))
	require.Equal(t, hitsBefore, up.hitCount())
	s6, err := svc.FetchMediaStream(context.Background(), url, "", "bytes=3145728-4194303")
	require.NoError(t, err)
	require.Equal(t, up.body[3145728:4194304], readAllStream(t, s6))
	require.Equal(t, hitsBefore, up.hitCount(), "块 3 复用不应出网")

	// 4) 全量补齐后，整段重放逐字节一致。
	s7, err := svc.FetchMediaStream(context.Background(), url, "", "")
	require.NoError(t, err)
	require.Equal(t, up.body, readAllStream(t, s7))
	hitsAfter := up.hitCount()
	s8, err := svc.FetchMediaStream(context.Background(), url, "", "")
	require.NoError(t, err)
	require.Equal(t, up.body, readAllStream(t, s8))
	require.Equal(t, hitsAfter, up.hitCount(), "补齐全部分片后整段应磁盘命中")
}

// 写盘失败（分片路径不可写）必须释放填充标记：修好后重新请求仍能成为写盘方并落盘。
func TestChunkCache_WriteFailureReleasesFillMarker(t *testing.T) {
	const total = 2 << 20
	up := newMediaUpstream(t, total)
	cacheDir := t.TempDir()
	svc := newProxy(t, cacheDir)
	url := up.server.URL + "/v.mp4"

	// 预先在 0.bin 位置放一个目录，让分片打开失败（模拟磁盘异常）。
	sum := sha256.Sum256([]byte(url))
	name := hex.EncodeToString(sum[:])
	entryDir := filepath.Join(cacheDir, name[:2], name)
	require.NoError(t, os.MkdirAll(filepath.Join(entryDir, "0.bin"), 0o755))

	first, err := svc.FetchMediaStream(context.Background(), url, "", "bytes=0-")
	require.NoError(t, err)
	require.Equal(t, up.body, readAllStream(t, first), "写盘失败不影响把字节回给客户端")

	// 清掉阻塞目录后再次请求：标记已释放，这次必须能抢到写盘方并把分片落盘。
	require.NoError(t, os.RemoveAll(filepath.Join(entryDir, "0.bin")))
	second, err := svc.FetchMediaStream(context.Background(), url, "", "bytes=0-")
	require.NoError(t, err)
	require.Equal(t, up.body, readAllStream(t, second))
	require.Contains(t, cacheFileNames(t, cacheDir), "0.bin")

	hits := up.hitCount()
	third, err := svc.FetchMediaStream(context.Background(), url, "", "bytes=0-1023")
	require.NoError(t, err)
	require.Equal(t, up.body[:1024], readAllStream(t, third))
	require.Equal(t, hits, up.hitCount(), "写盘恢复后应命中磁盘")
}
