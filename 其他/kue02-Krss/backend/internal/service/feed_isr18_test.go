package service_test

import (
	"context"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/require"
)

// TestFeedService_UpdateAIOverrides_IsR18 覆盖迁移 42：用真实 sqlite + 仓储，
// UpdateAIOverrides 传 isR18=ptr(true) 落库为 true；随后传 nil 应保持 true 不变。
func TestFeedService_UpdateAIOverrides_IsR18(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	svc := service.NewFeedService(repo, nil, nil, nil, nil, nil, nil, nil)
	ctx := context.Background()

	id := testutil.SeedFeed(t, db, model.Feed{Title: "R18 Feed", URL: "https://example.com/r18"})

	base, err := repo.GetByID(ctx, id)
	require.NoError(t, err)
	require.False(t, base.IsR18)

	updated, err := svc.UpdateAIOverrides(ctx, id, service.KeepTriState(), service.KeepTriState(), service.KeepTriStateString(), service.SetTriState(true), service.KeepTriState())
	require.NoError(t, err)
	require.True(t, updated.IsR18)

	persisted, err := repo.GetByID(ctx, id)
	require.NoError(t, err)
	require.True(t, persisted.IsR18)

	// isR18 传 Keep → 保持原值，不应被重置为 false
	unchanged, err := svc.UpdateAIOverrides(ctx, id, service.KeepTriState(), service.KeepTriState(), service.KeepTriStateString(), service.KeepTriState(), service.KeepTriState())
	require.NoError(t, err)
	require.True(t, unchanged.IsR18)

	persisted, err = repo.GetByID(ctx, id)
	require.NoError(t, err)
	require.True(t, persisted.IsR18)
}
