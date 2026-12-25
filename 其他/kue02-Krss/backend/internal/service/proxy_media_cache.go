package service

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"krss/backend/pkg/logger"
)

// 代理媒体的磁盘缓存（50-2 起，本轮升级为分块 v2）。
//
// 为什么要有它：图片/视频都要过 /api/proxy/image 出网取一遍，原来只给浏览器缓存，
// 服务端一点不留，第二次起照样慢。
//
// 两种落盘格式（读路径都兼容，不会因格式升级读坏/崩溃）：
//
//	v1（旧，图片整段）：`<meta-json>\n<原始字节>` 单文件 `<dir>/<h2>/<sha>.bin`。
//	v2（新，音视频分块）：`<dir>/<h2>/<sha>/meta.json` + 定长 1MiB 分片 `<idx>.bin`。
//	任意 Range 只命中已落盘分片即可回放；缺失分片边转发边写，客户端断开时已写满的分片
//	保留，后续 seek / 重开直接复用，不再整段出网。
//
// 缓存键：完整原始 URL（含 query）。签名参数刷新会导致缓存失效 —— 是否做签名参数
// 规范化列为待观察，拿不准时不做（避免误伤以 query 区分内容的 URL）。

const (
	// 默认缓存上限 512 MB；超过就按 mtime 从旧到新删到 80%
	defaultMediaCacheBytes = int64(512) << 20
	// 单件上限：超过这个大小的媒体不落盘，省得把缓存挤爆。
	// 256MiB 装得下几分钟的 4K 视频；视频必须落盘后，后续 Range 才能从磁盘切片、不再出网。
	maxCacheableMediaBytes = int64(256) << 20
	// mediaCacheTTL 缓存条目存活 7 天：视频/图片内容可能变，太久就重新取。
	// 过期当未命中并顺手删文件（见 openEntry）。
	mediaCacheTTL = 7 * 24 * time.Hour
	// chunkSize v2 分块大小：1 MiB。任意 Range 按分片对齐，写满一块就立刻成为可回放的持久块。
	chunkSize = int64(1 << 20)
)

// v1 旧格式元信息（图片整段条目沿用）。
type mediaCacheMeta struct {
	ContentType  string `json:"contentType"`
	StatusCode   int    `json:"statusCode"`
	AcceptRanges string `json:"acceptRanges,omitempty"`
	ContentRange string `json:"contentRange,omitempty"`
	ContentLength int64 `json:"contentLength,omitempty"`
	CreatedAt    time.Time `json:"createdAt,omitempty"`
}

type mediaCache struct {
	dir      string
	maxBytes int64

	mu sync.Mutex // 只用来序列化 prune，别在读写文件时长期持有

	// fills 标记「某个 key 正在填充中」：浏览器一次播放会并发来好几个 Range，
	// 不能都去写同一个 URL 的分片（浪费带宽 + 抢同一组目标文件）。
	// 只有抢到标记的那个请求负责落盘，其余请求纯流式转发、不写缓存。
	fills sync.Map
}

func newMediaCache(dir string, maxBytes int64) *mediaCache {
	if maxBytes <= 0 {
		maxBytes = defaultMediaCacheBytes
	}
	return &mediaCache{dir: dir, maxBytes: maxBytes}
}

// v1 单文件路径：`<dir>/<h2>/<sha>.bin`。
func (c *mediaCache) keyPathV1(key string) string {
	sum := sha256.Sum256([]byte(key))
	name := hex.EncodeToString(sum[:])
	return filepath.Join(c.dir, name[:2], name+".bin")
}

// v2 条目目录：`<dir>/<h2>/<sha>/`。
func (c *mediaCache) keyDirV2(key string) string {
	sum := sha256.Sum256([]byte(key))
	name := hex.EncodeToString(sum[:])
	return filepath.Join(c.dir, name[:2], name)
}

func (c *mediaCache) metaPathV2(dir string) string {
	return filepath.Join(dir, "meta.json")
}

func (c *mediaCache) chunkPathV2(dir string, idx int64) string {
	return filepath.Join(dir, strconv.FormatInt(idx, 10)+".bin")
}

// errMediaCacheEntryTooLarge 单件超过 maxCacheableMediaBytes：放弃落盘，但
// 不影响把字节继续回给客户端（缓存永远只是加速，不能变成失败原因）。
var errMediaCacheEntryTooLarge = errors.New("media cache entry too large")

// staleMediaCacheTempAge 临时文件多久没被碰过才算「写入者已经死了」的残留。
const staleMediaCacheTempAge = 10 * time.Minute

// Put 把一段完整结果写成 v1 整段条目（图片 / 无 Range 的兜底整段）。
func (c *mediaCache) Put(key string, result *ProxyResult) {
	if c == nil || c.dir == "" || result == nil || len(result.Data) == 0 {
		return
	}
	if int64(len(result.Data)) > maxCacheableMediaBytes {
		return
	}
	w, err := c.newWriterV1(key, mediaCacheMeta{
		ContentType:  result.ContentType,
		StatusCode:   result.StatusCode,
		AcceptRanges: result.AcceptRanges,
		ContentRange: result.ContentRange,
	})
	if err != nil {
		return
	}
	if _, err := w.Write(result.Data); err != nil {
		return // Write 失败时已经 Abort 掉临时文件
	}
	w.Commit()
}

// v1Writer 旧格式落盘入口：先写「meta + '\n' + 原始字节」到 .tmp，Commit 时 rename。
// 只服务 Put（图片整段）；流式音视频走 v2 chunkWriter。
type v1Writer struct {
	cache  *mediaCache
	path   string
	tmp    string
	file   *os.File
	size   int64
	onDone func()
	done   bool
}

func (c *mediaCache) newWriterV1(key string, meta mediaCacheMeta) (*v1Writer, error) {
	if c == nil || c.dir == "" {
		return nil, errors.New("media cache disabled")
	}
	if meta.CreatedAt.IsZero() {
		meta.CreatedAt = time.Now()
	}
	header, err := json.Marshal(meta)
	if err != nil {
		return nil, err
	}
	path := c.keyPathV1(key)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, err
	}
	file, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+"-*.tmp")
	if err != nil {
		return nil, err
	}
	w := &v1Writer{cache: c, path: path, tmp: file.Name(), file: file}
	if _, err := file.Write(append(header, '\n')); err != nil {
		w.Abort()
		return nil, err
	}
	return w, nil
}

func (w *v1Writer) Write(p []byte) (int, error) {
	if w == nil || w.done || w.file == nil {
		return 0, errors.New("media cache writer closed")
	}
	if w.size+int64(len(p)) > maxCacheableMediaBytes {
		w.Abort()
		return 0, errMediaCacheEntryTooLarge
	}
	n, err := w.file.Write(p)
	w.size += int64(n)
	if err != nil {
		w.Abort()
	}
	return n, err
}

func (w *v1Writer) Commit() {
	if w == nil || w.done {
		return
	}
	w.done = true
	if w.onDone != nil {
		w.onDone()
	}
	if err := w.file.Close(); err != nil {
		logger.Warn("proxy media cache close temp failed", "module", "service", "action", "commit", "resource", "proxy", "result", "failed", "path", w.tmp, "error", err)
		_ = os.Remove(w.tmp)
		return
	}
	if err := os.Rename(w.tmp, w.path); err != nil {
		logger.Warn("proxy media cache rename failed", "module", "service", "action", "commit", "resource", "proxy", "result", "failed", "tmp", w.tmp, "path", w.path, "error", err)
		_ = os.Remove(w.tmp)
		return
	}
	w.cache.pruneIfNeeded()
}

func (w *v1Writer) Abort() {
	if w == nil || w.done {
		return
	}
	w.done = true
	if w.onDone != nil {
		w.onDone()
	}
	if w.file != nil {
		_ = w.file.Close()
	}
	_ = os.Remove(w.tmp)
}

// pruneIfNeeded 超出上限就按 mtime 从旧到新删，直到降到 80%。
// 只在写入后跑一次，加锁避免并发写时反复全目录扫描。
func (c *mediaCache) pruneIfNeeded() {
	c.mu.Lock()
	defer c.mu.Unlock()

	type entry struct {
		path string
		size int64
		mod  int64
	}
	var entries []entry
	var total int64
	_ = filepath.Walk(c.dir, func(path string, info os.FileInfo, err error) error {
		if err != nil || info == nil || info.IsDir() {
			return nil
		}
		// 只清「陈旧」的临时文件：另一个 writer 可能正在写同名 key 的 .tmp。
		if strings.HasSuffix(path, ".tmp") {
			if time.Since(info.ModTime()) > staleMediaCacheTempAge {
				_ = os.Remove(path)
			}
			return nil
		}
		entries = append(entries, entry{path: path, size: info.Size(), mod: info.ModTime().UnixNano()})
		total += info.Size()
		return nil
	})

	if total <= c.maxBytes {
		return
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].mod < entries[j].mod })
	target := c.maxBytes * 8 / 10
	removed := int64(0)
	for _, e := range entries {
		if total-removed <= target {
			break
		}
		// v2 条目：删整个条目目录（meta.json + 全部分片），别只删单个分片留下孤儿。
		dir := c.entryDirForPrune(e.path)
		var err error
		if dir != "" {
			err = os.RemoveAll(dir)
		} else {
			err = os.Remove(e.path)
		}
		if err == nil {
			removed += e.size
		}
	}
	logger.Info("proxy media cache pruned", "module", "service", "action", "prune", "resource", "proxy", "result", "ok",
		"removed_bytes", removed, "cap", c.maxBytes)
}

// entryDirForPrune 判断文件是否属于 v2 条目目录；是则返回该目录（整目录剔除）。
func (c *mediaCache) entryDirForPrune(path string) string {
	parent := filepath.Dir(path)
	if parent == c.dir || parent == filepath.Dir(c.dir) {
		return ""
	}
	if _, err := os.Stat(filepath.Join(parent, "meta.json")); err == nil {
		return parent
	}
	return ""
}

// beginFill 尝试抢占「填充」标记；返回 true 表示由本请求负责写缓存。
// 已有别的请求在填充同一 key 时返回 false —— 本请求纯流式转发、不重复落盘。
func (c *mediaCache) beginFill(key string) bool {
	if c == nil || c.dir == "" {
		return false
	}
	_, loaded := c.fills.LoadOrStore(key, struct{}{})
	return !loaded
}

// endFill 释放「填充」标记。
func (c *mediaCache) endFill(key string) {
	if c == nil {
		return
	}
	c.fills.Delete(key)
}

// MediaCacheStats 给排查用（日志/测试）：文件数与总字节。
func (c *mediaCache) Stats() (files int, bytes int64) {
	if c == nil || c.dir == "" {
		return 0, 0
	}
	_ = filepath.Walk(c.dir, func(_ string, info os.FileInfo, err error) error {
		if err != nil || info == nil || info.IsDir() {
			return nil
		}
		files++
		bytes += info.Size()
		return nil
	})
	return files, bytes
}

// touchFile 把文件的 mtime 推到当前时间（LRU 用）。
func touchFile(path string) error {
	now := time.Now()
	return os.Chtimes(path, now, now)
}

