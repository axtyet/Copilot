package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

// 市场缓存过期后应立即返回旧清单，并在后台刷新一次（stale-while-revalidate）。
func TestMarketCache_StaleWhileRevalidate(t *testing.T) {
	var calls int32
	release := make(chan struct{})
	fetch := func(context.Context) ([]MarketItem, error) {
		n := atomic.AddInt32(&calls, 1)
		if n > 1 {
			<-release // 第二次拉取挂起，验证过期后的调用方不会等它
		}
		return []MarketItem{{ID: fmt.Sprintf("v%d", n)}}, nil
	}
	var c marketCache
	first, err := c.get(context.Background(), fetch, time.Hour)
	require.NoError(t, err)
	require.Equal(t, "v1", first[0].ID)

	c.mu.Lock()
	c.fetched = time.Now().Add(-2 * time.Hour) // 模拟 TTL 过期
	c.mu.Unlock()

	type result struct {
		items []MarketItem
		err   error
	}
	done := make(chan result, 1)
	go func() {
		items, ferr := c.get(context.Background(), fetch, time.Hour)
		done <- result{items: items, err: ferr}
	}()
	select {
	case got := <-done:
		require.NoError(t, got.err)
		require.Equal(t, "v1", got.items[0].ID, "过期时应立即返回旧清单")
	case <-time.After(500 * time.Millisecond):
		t.Fatal("过期缓存不应阻塞等待后台刷新")
	}
	require.Eventually(t, func() bool { return atomic.LoadInt32(&calls) == 2 }, time.Second, 5*time.Millisecond)

	// 后台刷新进行中再次请求：仍立即返回旧值，且不会重复起刷新。
	items, err := c.get(context.Background(), fetch, time.Hour)
	require.NoError(t, err)
	require.Equal(t, "v1", items[0].ID)
	require.Equal(t, int32(2), atomic.LoadInt32(&calls))

	close(release)
	require.Eventually(t, func() bool {
		items, err := c.get(context.Background(), fetch, time.Hour)
		return err == nil && len(items) == 1 && items[0].ID == "v2"
	}, time.Second, 5*time.Millisecond)
}

// 后台刷新失败时保留旧清单，失败冷却内不重复触发；冷却过后允许再次后台刷新。
func TestMarketCache_RefreshFailureKeepsStale(t *testing.T) {
	var calls int32
	var failing atomic.Bool
	fetch := func(context.Context) ([]MarketItem, error) {
		n := atomic.AddInt32(&calls, 1)
		if failing.Load() {
			return nil, errors.New("boom")
		}
		return []MarketItem{{ID: fmt.Sprintf("v%d", n)}}, nil
	}
	var c marketCache
	_, err := c.get(context.Background(), fetch, time.Hour)
	require.NoError(t, err)

	failing.Store(true)
	c.mu.Lock()
	c.fetched = time.Now().Add(-2 * time.Hour)
	c.mu.Unlock()

	got, err := c.get(context.Background(), fetch, time.Hour)
	require.NoError(t, err)
	require.Equal(t, "v1", got[0].ID, "后台刷新失败也不能丢掉旧清单")
	require.Eventually(t, func() bool {
		c.mu.Lock()
		defer c.mu.Unlock()
		return c.inflight == nil && atomic.LoadInt32(&calls) == 2
	}, time.Second, 5*time.Millisecond)

	got, err = c.get(context.Background(), fetch, time.Hour)
	require.NoError(t, err)
	require.Equal(t, "v1", got[0].ID)
	time.Sleep(30 * time.Millisecond)
	require.Equal(t, int32(2), atomic.LoadInt32(&calls), "失败冷却期内不应再重复打网络")

	// 冷却过后（30 秒）允许再次后台刷新，并恢复为新清单。
	c.mu.Lock()
	c.refreshFailedAt = time.Now().Add(-marketRefreshFailCooldown)
	c.mu.Unlock()
	failing.Store(false)
	got, err = c.get(context.Background(), fetch, time.Hour)
	require.NoError(t, err)
	require.Equal(t, "v1", got[0].ID, "冷却过后仍先返回旧值")
	require.Eventually(t, func() bool {
		got, err := c.get(context.Background(), fetch, time.Hour)
		return err == nil && len(got) == 1 && got[0].ID == "v3"
	}, time.Second, 5*time.Millisecond)
	require.Equal(t, int32(3), atomic.LoadInt32(&calls))
}

// 成员来源 registry 过期后立即返回旧解析结果，后台刷新一次。
func TestFetchMemberRegistry_StaleWhileRevalidate(t *testing.T) {
	var hits int32
	release := make(chan struct{})
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		n := atomic.AddInt32(&hits, 1)
		if n > 1 {
			<-release
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"version": 1,
			"plugins": []any{map[string]any{
				"id": fmt.Sprintf("p%d", n), "name": "P", "version": "1.0.0",
			}},
		})
	}))
	defer ts.Close()

	baseURL := ts.URL + "/registry.json"
	svc := &pluginService{marketClient: ts.Client()}
	first, err := svc.fetchMemberRegistry(context.Background(), baseURL)
	require.NoError(t, err)
	require.Equal(t, "p1", first[0].ID)

	svc.memberRegistryMu.Lock()
	e := svc.memberRegistryCache[baseURL]
	e.fetched = time.Now().Add(-2 * time.Hour)
	svc.memberRegistryCache[baseURL] = e
	svc.memberRegistryMu.Unlock()

	type result struct {
		items []MarketItem
		err   error
	}
	done := make(chan result, 1)
	go func() {
		items, ferr := svc.fetchMemberRegistry(context.Background(), baseURL)
		done <- result{items: items, err: ferr}
	}()
	select {
	case got := <-done:
		require.NoError(t, got.err)
		require.Equal(t, "p1", got.items[0].ID, "过期时应立即返回旧值")
	case <-time.After(500 * time.Millisecond):
		t.Fatal("过期成员 registry 不应阻塞等待后台刷新")
	}
	require.Eventually(t, func() bool { return atomic.LoadInt32(&hits) == 2 }, time.Second, 5*time.Millisecond)
	close(release)
	require.Eventually(t, func() bool {
		items, err := svc.fetchMemberRegistry(context.Background(), baseURL)
		return err == nil && len(items) == 1 && items[0].ID == "p2"
	}, time.Second, 5*time.Millisecond)
}

// 审核清单过期后立即返回旧清单，后台刷新一次。
func TestLoadReviewed_StaleWhileRevalidate(t *testing.T) {
	var hits int32
	release := make(chan struct{})
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		n := atomic.AddInt32(&hits, 1)
		if n > 1 {
			<-release
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"version": 1,
			"plugins": []any{map[string]any{
				"repo": "alice/foo", "id": fmt.Sprintf("demo%d", n), "versions": []string{"1.0.0"},
			}},
		})
	}))
	defer ts.Close()

	svc := &pluginService{marketURL: ts.URL + "/registry.json", marketClient: ts.Client()}
	first := svc.loadReviewed(context.Background())
	require.False(t, first.failed)
	require.Len(t, first.entries, 1)
	require.Equal(t, "demo1", first.entries[0].ID)

	svc.reviewedMu.Lock()
	svc.reviewedCache.fetched = time.Now().Add(-2 * time.Hour)
	svc.reviewedMu.Unlock()

	done := make(chan reviewedList, 1)
	go func() { done <- svc.loadReviewed(context.Background()) }()
	select {
	case got := <-done:
		require.Len(t, got.entries, 1)
		require.Equal(t, "demo1", got.entries[0].ID, "过期时应立即返回旧清单")
	case <-time.After(500 * time.Millisecond):
		t.Fatal("过期审核清单不应阻塞等待后台刷新")
	}
	require.Eventually(t, func() bool { return atomic.LoadInt32(&hits) == 2 }, time.Second, 5*time.Millisecond)
	close(release)
	require.Eventually(t, func() bool {
		list := svc.loadReviewed(context.Background())
		return len(list.entries) == 1 && list.entries[0].ID == "demo2"
	}, time.Second, 5*time.Millisecond)
}

// 审核清单后台刷新失败时保留旧清单，不能用失败的空清单覆盖仍可用的审核结果。
func TestLoadReviewed_RefreshFailureKeepsStale(t *testing.T) {
	var hits int32
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		n := atomic.AddInt32(&hits, 1)
		if n > 1 {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"version": 1,
			"plugins": []any{map[string]any{
				"repo": "alice/foo", "id": "demo", "versions": []string{"1.0.0"},
			}},
		})
	}))
	defer ts.Close()

	svc := &pluginService{marketURL: ts.URL + "/registry.json", marketClient: ts.Client()}
	first := svc.loadReviewed(context.Background())
	require.False(t, first.failed)
	require.Len(t, first.entries, 1)

	svc.reviewedMu.Lock()
	svc.reviewedCache.fetched = time.Now().Add(-2 * time.Hour)
	svc.reviewedMu.Unlock()

	got := svc.loadReviewed(context.Background())
	require.Len(t, got.entries, 1, "过期时应立即返回旧清单")
	require.Eventually(t, func() bool { return atomic.LoadInt32(&hits) == 2 }, time.Second, 5*time.Millisecond)
	require.Eventually(t, func() bool {
		svc.reviewedMu.Lock()
		defer svc.reviewedMu.Unlock()
		return !svc.reviewedRefreshing && svc.reviewedCache != nil && svc.reviewedCache.failed
	}, time.Second, 5*time.Millisecond)

	kept := svc.loadReviewed(context.Background())
	require.Len(t, kept.entries, 1, "后台刷新失败必须保留旧审核清单")
	require.Equal(t, "demo", kept.entries[0].ID)
	require.True(t, kept.failed)
}
