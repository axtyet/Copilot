package service_test

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"krss/backend/internal/service"
	"krss/backend/pkg/network"

	"github.com/stretchr/testify/require"
)

// newResilienceProxy 构造一个可注入短超时 / 负缓存策略的代理服务（测试专用）。
func newResilienceProxy(t *testing.T, p service.ProxyPolicy) service.ProxyService {
	t.Helper()
	svc := service.NewProxyService(network.NewClientFactoryForTest(&http.Client{}), nil)
	return svc.WithProxyPolicy(p)
}

// a) 挂起/慢图片：在短超时内快速失败并映射为 ErrRequestTimeout（handler 回 504），
//
//	不能干等到 30/60s。
func TestProxyImage_SlowUpstreamTimesOut(t *testing.T) {
	var hits int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		select {
		case <-time.After(2 * time.Second): // 挂起：迟迟不回响应头
		case <-r.Context().Done():
			return
		}
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(testPNGData)
	}))
	defer server.Close()

	svc := newResilienceProxy(t, service.ProxyPolicy{
		ImageFetchTimeout:  300 * time.Millisecond,
		ImageHeaderTimeout: 150 * time.Millisecond,
		NegativeCacheTTL:   time.Second,
	})

	start := time.Now()
	_, err := svc.FetchImage(context.Background(), server.URL+"/img.png", "")
	elapsed := time.Since(start)

	require.ErrorIs(t, err, service.ErrRequestTimeout)
	require.Less(t, elapsed, 1500*time.Millisecond, "挂起上游应在短超时内快速失败")
}

// b) 失败负缓存：TTL 内同一 URL 不再出网；TTL 过期后可重试。
func TestProxyImage_NegativeCacheWithinTTL(t *testing.T) {
	var nowMs int64 = 1_000_000
	clock := func() time.Time { return time.UnixMilli(atomic.LoadInt64(&nowMs)) }

	var hits int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		time.Sleep(50 * time.Millisecond)
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("not-an-image"))
	}))
	defer server.Close()

	svc := newResilienceProxy(t, service.ProxyPolicy{
		NegativeCacheTTL: 100 * time.Millisecond,
		Now:              clock,
	})

	_, err := svc.FetchImage(context.Background(), server.URL+"/img.png", "")
	require.ErrorIs(t, err, service.ErrInvalidImage)
	hitsAfterFirst := atomic.LoadInt32(&hits)
	require.Greater(t, hitsAfterFirst, int32(0))

	// TTL 内第二次：负缓存命中，不得再出新网（标准/兜底两腿都被挡住）。
	_, err = svc.FetchImage(context.Background(), server.URL+"/img.png", "")
	require.ErrorIs(t, err, service.ErrInvalidImage)
	require.Equal(t, hitsAfterFirst, atomic.LoadInt32(&hits), "TTL 内不得再次出网")

	// TTL 过期后：允许重新出网。
	atomic.StoreInt64(&nowMs, 1_000_000+200)
	_, err = svc.FetchImage(context.Background(), server.URL+"/img.png", "")
	require.ErrorIs(t, err, service.ErrInvalidImage)
	require.Greater(t, atomic.LoadInt32(&hits), hitsAfterFirst, "TTL 过期后应重新出网")
}

// c) 并发同 URL 只出网一次，所有等待者都拿到同一份数据。
func TestProxyImage_ConcurrentSameURLSingleFlight(t *testing.T) {
	var hits int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		time.Sleep(150 * time.Millisecond) // 拉开并发窗口
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(testPNGData)
	}))
	defer server.Close()

	svc := newResilienceProxy(t, service.ProxyPolicy{})

	const n = 8
	var wg sync.WaitGroup
	results := make([]*service.ProxyResult, n)
	errs := make([]error, n)
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			results[i], errs[i] = svc.FetchImage(context.Background(), server.URL+"/img.png", "")
		}(i)
	}
	wg.Wait()

	for i := 0; i < n; i++ {
		require.NoError(t, errs[i])
		require.Equal(t, testPNGData, results[i].Data)
	}
	require.Equal(t, int32(1), atomic.LoadInt32(&hits), "并发同 URL 只应出网一次")
}

// d) 视频流式长响应不得被图片短超时误杀：注入很短的图片超时，视频流仍要完整读完。
func TestProxyStream_VideoNotKilledByImageTimeout(t *testing.T) {
	body := make([]byte, 16<<10)
	for i := range body {
		body[i] = byte(i % 251)
	}

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("Content-Length", strconv.Itoa(len(body)))
		flusher, _ := w.(http.Flusher)
		chunk := len(body) / 4
		for i := 0; i < 4; i++ {
			_, _ = w.Write(body[i*chunk : (i+1)*chunk])
			if flusher != nil {
				flusher.Flush()
			}
			time.Sleep(60 * time.Millisecond) // 总时长明显超过图片短超时
		}
	}))
	defer server.Close()

	svc := newResilienceProxy(t, service.ProxyPolicy{
		ImageFetchTimeout:  100 * time.Millisecond,
		ImageHeaderTimeout: 50 * time.Millisecond,
	})

	stream, err := svc.FetchMediaStream(context.Background(), server.URL+"/v.mp4", "", "")
	require.NoError(t, err)
	defer stream.Body.Close()

	data, err := io.ReadAll(stream.Body)
	require.NoError(t, err)
	require.Equal(t, body, data)
	require.Equal(t, "video/mp4", stream.ContentType)
}
