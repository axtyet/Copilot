package repository_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

// TestPluginNetHostRepository_RoundTrip 往返 + 幂等 Add + 按插件隔离 + 字典序排序。
func TestPluginNetHostRepository_RoundTrip(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginNetHostRepository(db)
	ctx := context.Background()

	require.NoError(t, repo.Add(ctx, "rsshub", "https://rsshub.example.com"))
	require.NoError(t, repo.Add(ctx, "rsshub", "http://10.0.0.2:8080"))
	// 主键冲突视为已存在（幂等），不报错、不插新行。
	require.NoError(t, repo.Add(ctx, "rsshub", "https://rsshub.example.com"))

	hosts, err := repo.List(ctx, "rsshub")
	require.NoError(t, err)
	require.Equal(t, []string{"http://10.0.0.2:8080", "https://rsshub.example.com"}, hosts)

	count, err := repo.Count(ctx, "rsshub")
	require.NoError(t, err)
	require.Equal(t, 2, count)

	// 别的插件互不干扰。
	require.NoError(t, repo.Add(ctx, "bark", "https://bark.example.com"))
	other, err := repo.List(ctx, "bark")
	require.NoError(t, err)
	require.Equal(t, []string{"https://bark.example.com"}, other)
}

// TestPluginNetHostRepository_RemoveAndDeleteAll Remove 删单条、不存在返 ErrNotFound；
// DeleteAll 级联清掉某插件的全部主机（卸载插件时用）。
func TestPluginNetHostRepository_RemoveAndDeleteAll(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginNetHostRepository(db)
	ctx := context.Background()

	require.NoError(t, repo.Add(ctx, "p1", "https://a.example.com"))
	require.NoError(t, repo.Add(ctx, "p1", "https://b.example.com"))
	require.NoError(t, repo.Add(ctx, "p2", "https://c.example.com"))

	require.NoError(t, repo.Remove(ctx, "p1", "https://a.example.com"))
	hosts, err := repo.List(ctx, "p1")
	require.NoError(t, err)
	require.Equal(t, []string{"https://b.example.com"}, hosts)

	// 再删已不存在的一条：返 ErrNotFound（service 层按幂等处理）。
	require.ErrorIs(t, repo.Remove(ctx, "p1", "https://a.example.com"), repository.ErrNotFound)

	removed, err := repo.DeleteAll(ctx, "p1")
	require.NoError(t, err)
	require.Equal(t, int64(1), removed)
	hosts, err = repo.List(ctx, "p1")
	require.NoError(t, err)
	require.Empty(t, hosts)

	// p2 没被级联误伤。
	other, err := repo.List(ctx, "p2")
	require.NoError(t, err)
	require.Equal(t, []string{"https://c.example.com"}, other)
}
