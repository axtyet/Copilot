package service

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"krss/backend/pkg/logger"
)

// v2 分块条目元信息（meta.json）。
type chunkCacheMeta struct {
	Format       int       `json:"format"` // 2
	ContentType  string    `json:"contentType"`
	AcceptRanges string   `json:"acceptRanges,omitempty"`
	Total        int64     `json:"total"`
	CreatedAt    time.Time `json:"createdAt"`
}

// cachedEntry 一次打开的缓存条目（v1 单文件或 v2 分块目录）。
type cachedEntry struct {
	format int // 1 = v1 单文件，2 = v2 分块

	// v1
	file       *os.File
	legacyOff  int64
	legacyMeta mediaCacheMeta

	// v2
	v2   chunkCacheMeta
	dir  string
	total int64
}

func (e *cachedEntry) contentType() string {
	if e.format == 2 {
		return e.v2.ContentType
	}
	return e.legacyMeta.ContentType
}

func (e *cachedEntry) acceptRanges() string {
	if e.format == 2 {
		return e.v2.AcceptRanges
	}
	return e.legacyMeta.AcceptRanges
}

func (e *cachedEntry) close() {
	if e.file != nil {
		_ = e.file.Close()
		e.file = nil
	}
}

// openEntry 打开条目：优先 v2 分块目录，缺省回退 v1 单文件；任何异常都当未命中。
func (c *mediaCache) openEntry(key string) (*cachedEntry, bool) {
	if c == nil || c.dir == "" {
		return nil, false
	}

	// v2 分块目录
	dir := c.keyDirV2(key)
	if metaBytes, err := os.ReadFile(filepath.Join(dir, "meta.json")); err == nil {
		var meta chunkCacheMeta
		if jsonErr := json.Unmarshal(bytesTrimmed(metaBytes), &meta); jsonErr == nil && meta.Total > 0 {
			created := meta.CreatedAt
			if created.IsZero() {
				if info, err := os.Stat(dir); err == nil {
					created = info.ModTime()
				}
			}
			if !created.IsZero() && time.Since(created) > mediaCacheTTL {
				_ = os.RemoveAll(dir)
				return nil, false
			}
			return &cachedEntry{format: 2, v2: meta, dir: dir, total: meta.Total}, true
		}
	}

	// v1 单文件
	path := c.keyPathV1(key)
	file, err := os.Open(path)
	if err != nil {
		return nil, false
	}
	info, err := file.Stat()
	if err != nil {
		_ = file.Close()
		return nil, false
	}
	br := bufio.NewReaderSize(file, 64*1024)
	line, err := br.ReadString('\n')
	if err != nil || len(line) < 2 {
		_ = file.Close()
		return nil, false
	}
	var meta mediaCacheMeta
	if jsonErr := json.Unmarshal(bytesTrimmed([]byte(strings.TrimSuffix(line, "\n"))), &meta); jsonErr != nil {
		_ = file.Close()
		return nil, false
	}
	created := meta.CreatedAt
	if created.IsZero() {
		created = info.ModTime()
	}
	if time.Since(created) > mediaCacheTTL {
		_ = file.Close()
		_ = os.Remove(path)
		return nil, false
	}
	off := int64(len(line))
	size := info.Size() - off
	if size <= 0 {
		_ = file.Close()
		return nil, false
	}
	_ = touchFile(path)
	return &cachedEntry{format: 1, file: file, legacyOff: off, legacyMeta: meta, total: size}, true
}

func bytesTrimmed(b []byte) []byte {
	return bytes.TrimSpace(b)
}

// chunkPart 一个分片内的一段读取区间。
type chunkPart struct {
	path   string
	offset int64
	length int64
}

// chunkParts 把 [start, end] 拆成分片区间列表；调用方逐个校验存在性。
func (e *cachedEntry) chunkParts(start, end int64) []chunkPart {
	first := start / chunkSize
	last := end / chunkSize
	parts := make([]chunkPart, 0, last-first+1)
	for idx := first; idx <= last; idx++ {
		partStart := idx * chunkSize
		partEnd := partStart + chunkSize - 1
		if partEnd > e.total-1 {
			partEnd = e.total - 1
		}
		offInChunk := start - partStart
		if offInChunk < 0 {
			offInChunk = 0
		}
		segStart := partStart + offInChunk
		segEnd := end
		if segEnd > partEnd {
			segEnd = partEnd
		}
		parts = append(parts, chunkPart{
			path:   filepath.Join(e.dir, fmt.Sprintf("%d.bin", idx)),
			offset: offInChunk,
			length: segEnd - segStart + 1,
		})
	}
	return parts
}

// chunkComplete 判断分片是否完整落盘：非末块必须正好 chunkSize，末块大小 = 总长 − 起始偏移。
// 截断/残缺分片（硬崩溃残留）不算命中，避免把短片段当完整分片回放。
func (e *cachedEntry) chunkComplete(idx int64) bool {
	info, err := os.Stat(filepath.Join(e.dir, fmt.Sprintf("%d.bin", idx)))
	if err != nil {
		return false
	}
	expected := chunkSize
	if last := e.total - idx*chunkSize; last > 0 && last < chunkSize {
		expected = last
	}
	return info.Size() == expected
}

// cacheHit 一次缓存命中：Body 流式可读（不整段进内存），调用方负责 Close。
type cacheHit struct {
	Body          io.ReadCloser
	ContentType   string
	StatusCode    int
	ContentRange  string
	ContentLength int64
	AcceptRanges  string
}

// GetWholeStream 整段命中（无 Range 请求）：v2 全部分片或 v1 整文件，流式返回 200。
func (c *mediaCache) GetWholeStream(key string) (*cacheHit, bool) {
	entry, ok := c.openEntry(key)
	if !ok {
		return nil, false
	}
	if entry.format == 2 {
		first, last := int64(0), (entry.total-1)/chunkSize
		for idx := first; idx <= last; idx++ {
			if !entry.chunkComplete(idx) {
				entry.close()
				return nil, false
			}
		}
		parts := entry.chunkParts(0, entry.total-1)
		return &cacheHit{
			Body:          newLazyConcatReader(parts),
			ContentType:   entry.contentType(),
			StatusCode:    http.StatusOK,
			ContentLength: entry.total,
			AcceptRanges:  entry.acceptRanges(),
		}, true
	}

	sec := io.NewSectionReader(entry.file, entry.legacyOff, entry.total)
	return &cacheHit{
		Body:          &sectionCloser{Reader: sec, file: entry.file},
		ContentType:   entry.contentType(),
		StatusCode:    http.StatusOK,
		ContentLength: entry.total,
		AcceptRanges:  entry.acceptRanges(),
	}, true
}

// GetRangeStream 从缓存按 Range 切片（不出网）。起点越界回 416 + `bytes */total`（ok=true 是确定性答案）。
// 分片不完整（部分分片缺失）时返回未命中，交给上游补缺失区间。
func (c *mediaCache) GetRangeStream(key string, spec mediaRange) (*cacheHit, bool) {
	entry, ok := c.openEntry(key)
	if !ok {
		return nil, false
	}
	start, end, ok := resolveMediaRange(spec, entry.total)
	if !ok {
		entry.close()
		return &cacheHit{
			Body:          io.NopCloser(strings.NewReader("")),
			ContentType:   entry.contentType(),
			StatusCode:    http.StatusRequestedRangeNotSatisfiable,
			ContentRange:  fmt.Sprintf("bytes */%d", entry.total),
			ContentLength: 0,
			AcceptRanges:  entry.acceptRanges(),
		}, true
	}
	length := end - start + 1

	if entry.format == 2 {
		first, last := start/chunkSize, end/chunkSize
		for idx := first; idx <= last; idx++ {
			if !entry.chunkComplete(idx) {
				entry.close()
				return nil, false
			}
		}
		parts := entry.chunkParts(start, end)
		return &cacheHit{
			Body:          newLazyConcatReader(parts),
			ContentType:   entry.contentType(),
			StatusCode:    http.StatusPartialContent,
			ContentRange:  fmt.Sprintf("bytes %d-%d/%d", start, end, entry.total),
			ContentLength: length,
			AcceptRanges:  entry.acceptRanges(),
		}, true
	}

	sec := io.NewSectionReader(entry.file, entry.legacyOff+start, length)
	return &cacheHit{
		Body:          &sectionCloser{Reader: sec, file: entry.file},
		ContentType:   entry.contentType(),
		StatusCode:    http.StatusPartialContent,
		ContentRange:  fmt.Sprintf("bytes %d-%d/%d", start, end, entry.total),
		ContentLength: length,
		AcceptRanges:  entry.acceptRanges(),
	}, true
}

// sectionCloser 把 SectionReader 包成可关闭句柄（关闭时同时关底层文件）。
type sectionCloser struct {
	io.Reader
	file *os.File
}

func (s *sectionCloser) Close() error {
	return s.file.Close()
}

// lazyConcatReader 按需逐个打开分片文件拼接读取：首包不等其它分片，内存占用恒定。
type lazyConcatReader struct {
	parts []chunkPart
	idx   int
	cur   io.ReadCloser
}

func newLazyConcatReader(parts []chunkPart) *lazyConcatReader {
	return &lazyConcatReader{parts: parts}
}

func (r *lazyConcatReader) Read(p []byte) (int, error) {
	for r.idx < len(r.parts) {
		if r.cur == nil {
			f, err := os.Open(r.parts[r.idx].path)
			if err != nil {
				return 0, err
			}
			sec := io.NewSectionReader(f, r.parts[r.idx].offset, r.parts[r.idx].length)
			r.cur = &sectionCloser{Reader: sec, file: f}
		}
		n, err := r.cur.Read(p)
		if n > 0 {
			return n, nil
		}
		if err == io.EOF {
			_ = r.cur.Close()
			r.cur = nil
			r.idx++
			continue
		}
		return n, err
	}
	return 0, io.EOF
}

func (r *lazyConcatReader) Close() error {
	if r.cur != nil {
		_ = r.cur.Close()
		r.cur = nil
	}
	return nil
}

// ---------- v2 分块写入器 ----------

// chunkWriter 边收边写 v2 分片：写满一块立刻关闭成为持久块；断开/出错只丢未写满的当前块。
//
// 并发：同一 key 同时只有抢到 beginFill 的请求写盘；其余请求纯转发。写分片按绝对偏移
// 落位，与上游返回的区间对齐；已写满的旧分片跳过不重写。
type chunkWriter struct {
	cache *mediaCache
	dir   string
	meta  chunkCacheMeta
	total int64 // 已知总长（>0）；0 = 未知

	mu      sync.Mutex
	cur     *os.File
	curIdx  int64
	curSize int64
	skip    int64 // 当前分片已是完整旧块：跳过写入的剩余字节
	pos     int64 // 下一字节的绝对偏移
	done    bool
	onDone  func()
}

var errChunkWriterClosed = errors.New("chunk writer closed")

func (c *mediaCache) newChunkWriter(key string, contentType, acceptRanges string, upstreamStart, total int64) (*chunkWriter, error) {
	if c == nil || c.dir == "" {
		return nil, errors.New("media cache disabled")
	}
	dir := c.keyDirV2(key)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, err
	}
	return &chunkWriter{
		cache: c,
		dir:   dir,
		pos:   upstreamStart,
		total: total,
		meta: chunkCacheMeta{
			Format:       2,
			ContentType:  contentType,
			AcceptRanges: acceptRanges,
			Total:        total,
			CreatedAt:    time.Now(),
		},
	}, nil
}

func (w *chunkWriter) Write(p []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.done {
		return 0, errChunkWriterClosed
	}
	written := 0
	for written < len(p) {
		n, err := w.writeChunk(p[written:])
		written += n
		if err != nil {
			return written, err
		}
	}
	return written, nil
}

// chunkExpectedSize 分片应有的字节数：普通块 chunkSize，末块 = 总长 − 起始偏移。
func (w *chunkWriter) chunkExpectedSize(idx int64) int64 {
	if w.total > 0 {
		if remain := w.total - idx*chunkSize; remain < chunkSize {
			if remain < 0 {
				return 0
			}
			return remain
		}
	}
	return chunkSize
}

func (w *chunkWriter) writeChunk(p []byte) (int, error) {
	if w.total > 0 && w.pos >= w.total {
		return 0, errChunkWriterClosed
	}
	idx := w.pos / chunkSize
	if w.cur == nil && w.skip == 0 {
		w.beginChunk(idx)
		if w.cur == nil && w.skip == 0 {
			return 0, errChunkWriterClosed
		}
	}
	if w.skip > 0 {
		n := minInt64(w.skip, int64(len(p)))
		w.skip -= n
		w.pos += n
		return int(n), nil
	}
	boundary := (idx + 1) * chunkSize
	if w.total > 0 && boundary > w.total {
		boundary = w.total
	}
	remain := boundary - w.pos
	n := minInt64(remain, int64(len(p)))
	if _, err := w.cur.Write(p[:n]); err != nil {
		w.closeCurrentLocked()
		return 0, err
	}
	w.curSize += n
	w.pos += n
	if w.pos >= boundary {
		// 分片写满（或末块写到总长末尾）：立刻关闭持久化。
		_ = w.cur.Close()
		w.cur = nil
		w.curSize = 0
	}
	return int(n), nil
}

// beginChunk 从分片内偏移 pos 开始写第 idx 块：
//   - 已有完整旧片：跳过本片剩余字节（expected − 块内偏移），不重写；
//   - 起点在分片中间且无完整旧片：本片缺前缀，不能落出「大小看似完整但内容错位」的
//     分片（读取端只按大小校验完整性），因此丢弃本片剩余字节，等下一个分片边界再正常落盘，
//     顺手清掉可能残留的残缺旧片；
//   - 起点在块首：截断旧片重写。
func (w *chunkWriter) beginChunk(idx int64) {
	if w.cur != nil {
		_ = w.cur.Close()
		w.cur = nil
		w.curSize = 0
	}
	w.curIdx = idx
	expected := w.chunkExpectedSize(idx)
	off := w.pos - idx*chunkSize
	if expected <= 0 || off < 0 || off >= expected {
		return
	}
	path := w.cache.chunkPathV2(w.dir, idx)
	if info, err := os.Stat(path); err == nil && info.Size() == expected {
		w.skip = expected - off
		return
	}
	if off > 0 {
		_ = os.Remove(path)
		w.skip = expected - off
		return
	}
	f, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE|os.O_TRUNC, 0o644)
	if err != nil {
		logger.Warn("proxy chunk cache open failed", "module", "service", "action", "write", "resource", "proxy", "result", "failed", "path", path, "error", err)
		return
	}
	w.cur = f
	w.curSize = 0
	w.skip = 0
}

// Commit 读完上游：总长已知才写 meta.json；未写满的当前块按末块校验，不匹配就删掉。
func (w *chunkWriter) Commit(total int64) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.done {
		return
	}
	w.done = true
	if w.onDone != nil {
		w.onDone()
	}
	if total > 0 {
		w.total = total
		w.meta.Total = total
	}
	w.closeCurrentLocked()
	w.persistMetaLocked()
	w.cache.pruneIfNeeded()
}

// Abort 客户端断开 / 上游出错：保留已写满的分片，丢弃未写满的当前块；
// 总长已知时仍写 meta.json，让已完成的分片后续能直接复用。
func (w *chunkWriter) Abort() {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.done {
		return
	}
	w.done = true
	if w.onDone != nil {
		w.onDone()
	}
	w.closeCurrentLocked()
	w.persistMetaLocked()
}

// persistMetaLocked 总长已知时落 meta.json；未知则留待 prune/TTL 清理，不影响播放。
func (w *chunkWriter) persistMetaLocked() {
	if w.total <= 0 {
		return
	}
	header, err := json.Marshal(w.meta)
	if err != nil {
		return
	}
	if err := os.WriteFile(w.cache.metaPathV2(w.dir), append(header, '\n'), 0o644); err != nil {
		logger.Warn("proxy chunk cache meta write failed", "module", "service", "action", "commit", "resource", "proxy", "result", "failed", "dir", w.dir, "error", err)
	}
}

// closeCurrentLocked 关闭当前分片；大小不等于应有大小（未写满 / 超出）就删掉。
func (w *chunkWriter) closeCurrentLocked() {
	if w.cur == nil {
		return
	}
	_ = w.cur.Close()
	w.cur = nil
	if w.curSize != w.chunkExpectedSize(w.curIdx) {
		_ = os.Remove(w.cache.chunkPathV2(w.dir, w.curIdx))
	}
	w.curSize = 0
}

func minInt64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}
