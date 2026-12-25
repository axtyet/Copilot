package handler

import (
	"container/list"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"sync"
	"time"
)

// 云端朗读音频缓存：同一段文本、同一音色/模型/语速/格式/上游，只向上游合成一次，
// 避免重复计费（见 docs/dev/IDEA.md「音频做缓存避免重复计费」）。
//
// 纯内存实现：进程重启即失效，符合「热点段落复用」的诉求，也不需要新的磁盘表/迁移。
// 用 LRU 控制内存（默认 64 MiB、256 条、1 小时 TTL），过期或超限自动淘汰。
const (
	ttsCacheTTL      = time.Hour
	ttsCacheMaxBytes = 64 << 20 // 64 MiB
	ttsCacheMaxItems = 256
)

type ttsCacheEntry struct {
	key         string
	audio       []byte
	contentType string
	expiresAt   time.Time
	elem        *list.Element
}

type ttsAudioCache struct {
	mu       sync.Mutex
	order    *list.List // 前端 = 最近使用
	items    map[string]*ttsCacheEntry
	bytes    int
	maxBytes int
	maxItems int
	ttl      time.Duration
	now      func() time.Time
}

func newTTSAudioCache() *ttsAudioCache {
	return &ttsAudioCache{
		order:    list.New(),
		items:    make(map[string]*ttsCacheEntry),
		maxBytes: ttsCacheMaxBytes,
		maxItems: ttsCacheMaxItems,
		ttl:      ttsCacheTTL,
		now:      time.Now,
	}
}

// ttsCacheKey 由所有会影响音频字节的输入组成；上游 baseURL 也纳入，切换提供商即失效。
func ttsCacheKey(baseURL, model, voice, format string, speed float64, text string) string {
	h := sha256.New()
	// 用 \x00 分隔，避免字段拼接歧义。
	parts := []string{baseURL, model, voice, format, strconv.FormatFloat(speed, 'g', -1, 64), text}
	for i, p := range parts {
		if i > 0 {
			h.Write([]byte{0})
		}
		h.Write([]byte(p))
	}
	return hex.EncodeToString(h.Sum(nil))
}

// get 命中则返回音频副本与 Content-Type，并把条目提到 LRU 前端；过期/不存在返回 false。
func (c *ttsAudioCache) get(key string) ([]byte, string, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	entry, ok := c.items[key]
	if !ok {
		return nil, "", false
	}
	if !entry.expiresAt.IsZero() && c.now().After(entry.expiresAt) {
		c.removeLocked(entry)
		return nil, "", false
	}
	c.order.MoveToFront(entry.elem)
	return entry.audio, entry.contentType, true
}

// put 写入一条缓存；空音频或单条超过容量上限直接跳过（不值得为它挤掉其它条目）。
func (c *ttsAudioCache) put(key string, audio []byte, contentType string) {
	if len(audio) == 0 || len(audio) > c.maxBytes {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if existing, ok := c.items[key]; ok {
		c.removeLocked(existing)
	}
	entry := &ttsCacheEntry{
		key:         key,
		audio:       audio,
		contentType: contentType,
		expiresAt:   c.now().Add(c.ttl),
	}
	entry.elem = c.order.PushFront(entry)
	c.items[key] = entry
	c.bytes += len(audio)
	for (c.bytes > c.maxBytes || c.order.Len() > c.maxItems) && c.order.Len() > 0 {
		oldest := c.order.Back()
		if oldest == nil {
			break
		}
		c.removeLocked(oldest.Value.(*ttsCacheEntry))
	}
}

func (c *ttsAudioCache) removeLocked(entry *ttsCacheEntry) {
	if entry.elem != nil {
		c.order.Remove(entry.elem)
		entry.elem = nil
	}
	delete(c.items, entry.key)
	c.bytes -= len(entry.audio)
	if c.bytes < 0 {
		c.bytes = 0
	}
}
