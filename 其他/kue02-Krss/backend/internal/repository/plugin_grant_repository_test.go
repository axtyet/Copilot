package repository_test

import (
	"context"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func testGrant(pluginID, kind, value string) repository.PluginGrant {
	return repository.PluginGrant{
		PluginID:  pluginID,
		Kind:      kind,
		Value:     value,
		Source:    repository.PluginGrantSourceUser,
		GrantedAt: "2027-01-01T00:00:00Z",
		GrantedBy: "user",
	}
}

// TestPluginGrantRepository_SyncWithConsentWritesBoth 同一事务里授权行与同意快照一起落库。
func TestPluginGrantRepository_SyncWithConsentWritesBoth(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginGrantRepository(db)
	ctx := context.Background()

	rows := []repository.PluginGrant{
		testGrant("demo", repository.PluginGrantKindCapability, "feeds:read"),
		testGrant("demo", repository.PluginGrantKindHost, "example.com"),
	}
	snap := `{"capabilities":["feeds:read"],"hosts":["example.com"]}`
	require.NoError(t, repo.SyncWithConsent(ctx, "demo", rows, &snap))

	grants, err := repo.List(ctx, "demo")
	require.NoError(t, err)
	require.Len(t, grants, 2)

	consent, err := repo.GetConsent(ctx, "demo")
	require.NoError(t, err)
	require.Equal(t, snap, consent)
}

// TestPluginGrantRepository_SyncWithConsentNilKeepsConsent consent=nil 时只同步授权行，
// 既有同意快照原样保留（部分 / 空保存不能覆盖旧快照）。
func TestPluginGrantRepository_SyncWithConsentNilKeepsConsent(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginGrantRepository(db)
	ctx := context.Background()

	snap := `{"capabilities":["feeds:read","network"],"hosts":["example.com"]}`
	require.NoError(t, repo.SetConsent(ctx, "demo", snap))

	// 部分保存：只授 feeds:read，consent 传 nil。
	rows := []repository.PluginGrant{
		testGrant("demo", repository.PluginGrantKindCapability, "feeds:read"),
	}
	require.NoError(t, repo.SyncWithConsent(ctx, "demo", rows, nil))

	consent, err := repo.GetConsent(ctx, "demo")
	require.NoError(t, err)
	require.Equal(t, snap, consent, "nil consent 不能清掉既有快照")

	grants, err := repo.List(ctx, "demo")
	require.NoError(t, err)
	require.Len(t, grants, 1)
	require.Equal(t, "feeds:read", grants[0].Value)
}

// TestPluginGrantRepository_SyncWithConsentInvalidRejected 非法授权行在校验阶段就拒绝，
// 事务不开，既有授权行与快照都不动。
func TestPluginGrantRepository_SyncWithConsentInvalidRejected(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginGrantRepository(db)
	ctx := context.Background()

	seed := []repository.PluginGrant{
		testGrant("demo", repository.PluginGrantKindCapability, "feeds:read"),
	}
	require.NoError(t, repo.Sync(ctx, "demo", seed))
	require.NoError(t, repo.SetConsent(ctx, "demo", `{"capabilities":["feeds:read"]}`))

	bad := []repository.PluginGrant{
		testGrant("demo", repository.PluginGrantKindCapability, ""),
	}
	snap := `{"capabilities":[]}`
	err := repo.SyncWithConsent(ctx, "demo", bad, &snap)
	require.ErrorIs(t, err, repository.ErrPluginGrantInvalid)

	grants, err := repo.List(ctx, "demo")
	require.NoError(t, err)
	require.Len(t, grants, 1, "非法请求不能清掉既有授权行")

	consent, err := repo.GetConsent(ctx, "demo")
	require.NoError(t, err)
	require.Equal(t, `{"capabilities":["feeds:read"]}`, consent, "非法请求不能改快照")
}

// TestPluginGrantRepository_DeleteAllClearsConsent DeleteAll 在同一事务里清授权行与同意态，
// 且不误伤别的插件。
func TestPluginGrantRepository_DeleteAllClearsConsent(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginGrantRepository(db)
	ctx := context.Background()

	require.NoError(t, repo.Sync(ctx, "p1", []repository.PluginGrant{
		testGrant("p1", repository.PluginGrantKindCapability, "feeds:read"),
		testGrant("p1", repository.PluginGrantKindHost, "a.example.com"),
	}))
	require.NoError(t, repo.SetConsent(ctx, "p1", `{"capabilities":["feeds:read"],"hosts":["a.example.com"]}`))
	require.NoError(t, repo.Sync(ctx, "p2", []repository.PluginGrant{
		testGrant("p2", repository.PluginGrantKindCapability, "network"),
	}))
	require.NoError(t, repo.SetConsent(ctx, "p2", `{"capabilities":["network"]}`))

	removed, err := repo.DeleteAll(ctx, "p1")
	require.NoError(t, err)
	require.Equal(t, int64(2), removed)

	grants, err := repo.List(ctx, "p1")
	require.NoError(t, err)
	require.Empty(t, grants)
	consent, err := repo.GetConsent(ctx, "p1")
	require.NoError(t, err)
	require.Empty(t, consent)

	// p2 原样保留。
	p2Grants, err := repo.List(ctx, "p2")
	require.NoError(t, err)
	require.Len(t, p2Grants, 1)
	p2Consent, err := repo.GetConsent(ctx, "p2")
	require.NoError(t, err)
	require.Equal(t, `{"capabilities":["network"]}`, p2Consent)
}

// TestPluginGrantRepository_SyncWithConsentConcurrent 两个 goroutine 并发同步同一插件：
// 不报错、不产生重复 / 残缺行，最终落库是某一整份授权集合（SQLite 串行化事务）。
func TestPluginGrantRepository_SyncWithConsentConcurrent(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewPluginGrantRepository(db)
	ctx := context.Background()

	capsA := []repository.PluginGrant{
		testGrant("demo", repository.PluginGrantKindCapability, "feeds:read"),
		testGrant("demo", repository.PluginGrantKindHost, "a.example.com"),
	}
	capsB := []repository.PluginGrant{
		testGrant("demo", repository.PluginGrantKindCapability, "network"),
		testGrant("demo", repository.PluginGrantKindHost, "b.example.com"),
	}
	snapA := `{"capabilities":["feeds:read"],"hosts":["a.example.com"]}`
	snapB := `{"capabilities":["network"],"hosts":["b.example.com"]}`

	var wg sync.WaitGroup
	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			if i%2 == 0 {
				_ = repo.SyncWithConsent(ctx, "demo", capsA, &snapA)
			} else {
				_ = repo.SyncWithConsent(ctx, "demo", capsB, &snapB)
			}
		}(i)
	}
	wg.Wait()

	grants, err := repo.List(ctx, "demo")
	require.NoError(t, err)
	require.Len(t, grants, 2, "最终只能是 A 或 B 整份，不能两份行混在一起")

	consent, err := repo.GetConsent(ctx, "demo")
	require.NoError(t, err)
	require.True(t, consent == snapA || consent == snapB, "快照必须与最后一份授权一致: %s", consent)
}
