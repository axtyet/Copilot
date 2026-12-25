package main

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

// 代理结论过期重探：30min 内信记忆；过期后放行重探；重探仍失败（Remember proxy）
// 则退避翻倍，下一次有效期按 1h 走。直连结论永不过期。
func TestDomainMemoryAdapter_ProxyBackoff(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	repo := repository.NewProxyDomainMemoryRepository(db)
	adapter := newNetworkDomainMemory(repo).(*networkDomainMemoryAdapter)

	require.NoError(t, repo.Set(ctx, "www.youtube.com", "proxy"))
	if mode, ok := adapter.MemoryModeFor(ctx, "www.youtube.com"); !ok || mode != "proxy" {
		t.Fatalf("刚记下的 proxy 应当命中: %q %v", mode, ok)
	}

	// 把时间拨到 31 分钟前：应放行重探（返回未命中）
	_, err := db.Exec(`UPDATE proxy_domain_memory SET updated_at = ? WHERE host = ?`,
		time.Now().Add(-31*time.Minute).UTC().Format(time.RFC3339), "www.youtube.com")
	require.NoError(t, err)
	if _, ok := adapter.MemoryModeFor(ctx, "www.youtube.com"); ok {
		t.Fatal("超过 30min 的 proxy 结论应当过期、允许重探直连")
	}

	// 重探直连仍失败 → 记 proxy 应累加退避并刷新时间，下一次有效期变 1h
	adapter.Remember(ctx, "www.youtube.com", "proxy")
	if mode, ok := adapter.MemoryModeFor(ctx, "www.youtube.com"); !ok || mode != "proxy" {
		t.Fatalf("重探失败后应回到代理并重新计时: %q %v", mode, ok)
	}
	m, err := repo.Get(ctx, "www.youtube.com")
	require.NoError(t, err)
	require.Equal(t, 1, m.RetryCount)

	// 直连结论永不过期
	require.NoError(t, repo.Set(ctx, "i2.hdslb.com", "direct"))
	_, err = db.Exec(`UPDATE proxy_domain_memory SET updated_at = ? WHERE host = ?`,
		time.Now().Add(-240*time.Hour).UTC().Format(time.RFC3339), "i2.hdslb.com")
	require.NoError(t, err)
	if mode, ok := adapter.MemoryModeFor(ctx, "i2.hdslb.com"); !ok || mode != "direct" {
		t.Fatalf("direct 结论不应过期: %q %v", mode, ok)
	}
}

// 退避上限 24h，避免天文数字。
func TestProxyMemoryTTL(t *testing.T) {
	require.Equal(t, 30*time.Minute, proxyMemoryTTL(0))
	require.Equal(t, time.Hour, proxyMemoryTTL(1))
	require.Equal(t, 2*time.Hour, proxyMemoryTTL(2))
	require.Equal(t, 24*time.Hour, proxyMemoryTTL(10))
}
