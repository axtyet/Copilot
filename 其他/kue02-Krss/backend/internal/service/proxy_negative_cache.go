package service

import (
	"sync"
	"time"
)

// 失败负缓存（fix/proxy-image-resilience）。
//
// 背景：外网图片挂起（dial/响应头超时、SSRF 拒绝、非法响应）时，页面会并发拉同一批
// 坏图，每个请求都干等到超时才失败，占满浏览器同源连接。负缓存让同一 URL 在短 TTL
// 内直接复用上次的失败结果，不再出网；成功取到后立即清除对应负缓存。
//
// 只在「图片整段缓冲路径」启用（见 fetchImageWithDedup）；流式音视频不参与。

// negativeCacheEntry 一条负缓存记录：错误 + 过期时刻。
type negativeCacheEntry struct {
	err       error
	expiresAt time.Time
}

// negativeCache 有界 FIFO 负缓存：TTL 内复用失败结果，超出容量按插入序淘汰最旧条目。
type negativeCache struct {
	mu      sync.Mutex
	entries map[string]negativeCacheEntry
	order   []string // 插入序，FIFO 淘汰用
	ttl     time.Duration
	max     int
	now     func() time.Time
}

func newNegativeCache(ttl time.Duration, max int, now func() time.Time) *negativeCache {
	if now == nil {
		now = time.Now
	}
	if max <= 0 {
		max = defaultNegativeCacheMax
	}
	return &negativeCache{
		entries: map[string]negativeCacheEntry{},
		ttl:     ttl,
		max:     max,
		now:     now,
	}
}

// get 读取未过期的负缓存；过期条目顺手清除。返回 (错误, 是否命中)。
func (c *negativeCache) get(key string) (error, bool) {
	if c == nil {
		return nil, false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	entry, ok := c.entries[key]
	if !ok {
		return nil, false
	}
	if c.now().After(entry.expiresAt) {
		c.deleteLocked(key)
		return nil, false
	}
	return entry.err, true
}

// put 写入一条失败记录；已存在则刷新过期时刻。
func (c *negativeCache) put(key string, err error) {
	if c == nil {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if _, ok := c.entries[key]; !ok {
		c.order = append(c.order, key)
	}
	c.entries[key] = negativeCacheEntry{err: err, expiresAt: c.now().Add(c.ttl)}
	for len(c.order) > c.max {
		oldest := c.order[0]
		c.order = c.order[1:]
		delete(c.entries, oldest)
	}
}

// delete 清除某 URL 的负缓存（成功取到后调用，避免坏记录压住后续重试）。
func (c *negativeCache) delete(key string) {
	if c == nil {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.deleteLocked(key)
}

func (c *negativeCache) deleteLocked(key string) {
	if _, ok := c.entries[key]; !ok {
		return
	}
	delete(c.entries, key)
	for i, k := range c.order {
		if k == key {
			c.order = append(c.order[:i], c.order[i+1:]...)
			break
		}
	}
}
