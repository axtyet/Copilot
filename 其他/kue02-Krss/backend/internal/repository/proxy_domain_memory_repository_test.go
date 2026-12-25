package repository_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

// 迁移 44：代理结论的退避计数。Set(proxy) 从 0 开始；连续「重探失败仍代理」累加；
// 任何一个新结论（尤其 direct）都要清零，避免下次误用旧的退避值。
func TestProxyDomainMemory_RetryCount(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	repo := repository.NewProxyDomainMemoryRepository(db)

	require.NoError(t, repo.Set(ctx, "www.youtube.com", "proxy"))
	m, err := repo.Get(ctx, "www.youtube.com")
	require.NoError(t, err)
	require.Equal(t, "proxy", m.Mode)
	require.Equal(t, 0, m.RetryCount)

	require.NoError(t, repo.RecordProxyRetry(ctx, "www.youtube.com"))
	require.NoError(t, repo.RecordProxyRetry(ctx, "www.youtube.com"))
	m, err = repo.Get(ctx, "www.youtube.com")
	require.NoError(t, err)
	require.Equal(t, 2, m.RetryCount)

	// 改成 direct 必须清零退避计数
	require.NoError(t, repo.Set(ctx, "www.youtube.com", "direct"))
	m, err = repo.Get(ctx, "www.youtube.com")
	require.NoError(t, err)
	require.Equal(t, "direct", m.Mode)
	require.Equal(t, 0, m.RetryCount)
}
