package handler

import (
	"math"
	"net"
	"sync"
	"time"
)

// 匿名公开只读路由（publicRoutes）的通用限流口径：60 次/分钟、突发 20，按「插件 id + 客户端 host」分桶。
// 只作用于命中插件公开前缀的请求，不影响登录 API 与普通静态资源。
const (
	pluginPublicRateLimitPerMinute = 60
	pluginPublicRateLimitBurst     = 20
	pluginPublicBucketTTL          = 2 * time.Minute
	pluginPublicCleanupEvery       = time.Minute
)

type pluginPublicBucket struct {
	tokens float64
	last   time.Time
}

// pluginPublicRateLimiter 所有 publicRoutes 插件共用的内存令牌桶。
// 键 = pluginID + "|" + RemoteAddr host（不信任可伪造的 X-Forwarded-For）；时钟可注入便于测试。
type pluginPublicRateLimiter struct {
	mu           sync.Mutex
	buckets      map[string]*pluginPublicBucket
	refillPerSec float64
	burst        float64
	now          func() time.Time
	lastCleanup  time.Time
}

func newPluginPublicRateLimiter() *pluginPublicRateLimiter {
	return newPluginPublicRateLimiterWithClock(time.Now)
}

func newPluginPublicRateLimiterWithClock(now func() time.Time) *pluginPublicRateLimiter {
	if now == nil {
		now = time.Now
	}
	return &pluginPublicRateLimiter{
		buckets:      map[string]*pluginPublicBucket{},
		refillPerSec: float64(pluginPublicRateLimitPerMinute) / 60,
		burst:        float64(pluginPublicRateLimitBurst),
		now:          now,
		lastCleanup:  now(),
	}
}

// allow 返回是否放行与建议的 Retry-After（秒取整由调用方做）。
func (l *pluginPublicRateLimiter) allow(pluginID, remoteAddr string) (bool, time.Duration) {
	key := pluginID + "|" + clientHost(remoteAddr)
	l.mu.Lock()
	defer l.mu.Unlock()

	now := l.now()
	l.cleanupLocked(now)

	b, ok := l.buckets[key]
	if !ok {
		b = &pluginPublicBucket{tokens: l.burst, last: now}
		l.buckets[key] = b
	}
	if elapsed := now.Sub(b.last).Seconds(); elapsed > 0 {
		b.tokens = math.Min(l.burst, b.tokens+elapsed*l.refillPerSec)
		b.last = now
	}
	if b.tokens >= 1 {
		b.tokens--
		return true, 0
	}
	retryAfter := time.Duration((1 - b.tokens) / l.refillPerSec * float64(time.Second))
	return false, retryAfter
}

func (l *pluginPublicRateLimiter) cleanupLocked(now time.Time) {
	if now.Sub(l.lastCleanup) < pluginPublicCleanupEvery {
		return
	}
	l.lastCleanup = now
	for key, b := range l.buckets {
		if now.Sub(b.last) > pluginPublicBucketTTL {
			delete(l.buckets, key)
		}
	}
}

// clientHost 从 RemoteAddr 取 host；解析失败时整串当键（不读 X-Forwarded-For）。
func clientHost(remoteAddr string) string {
	host, _, err := net.SplitHostPort(remoteAddr)
	if err != nil || host == "" {
		return remoteAddr
	}
	return host
}