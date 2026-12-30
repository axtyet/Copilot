package handler

import "time"

// 需鉴权 API 路由（apiRoutes）的宿主兜底限流口径：1200 次/分钟、突发 240，按「插件 id + 客户端 host」分桶。
// 只防单个来源把宿主/插件打满；业务级 token/会话限流由插件自行负责。
const (
	pluginAPIRateLimitPerMinute = 1200
	pluginAPIRateLimitBurst     = 240
)

func newPluginAPIRateLimiter() *pluginPublicRateLimiter {
	return newPluginAPIRateLimiterWithClock(time.Now)
}

func newPluginAPIRateLimiterWithClock(now func() time.Time) *pluginPublicRateLimiter {
	if now == nil {
		now = time.Now
	}
	return &pluginPublicRateLimiter{
		buckets:      map[string]*pluginPublicBucket{},
		refillPerSec: float64(pluginAPIRateLimitPerMinute) / 60,
		burst:        float64(pluginAPIRateLimitBurst),
		now:          now,
		lastCleanup:  now(),
	}
}
