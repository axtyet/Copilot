package service_test

import (
	"context"
	"testing"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"

	"github.com/kue02/krss/sdk/model"
	"github.com/stretchr/testify/require"
)

// TestFeedService_UpdateAIOverrides_KeepPerField 覆盖「不修改」语义：
// 每个 AI 字段传 nil 表示保持原值不变，只有非 nil 的字段才被改写。
// 这是批量设置里「不修改」档的底层保证 —— 只为改代理而保存时，不能把
// 已有的自动翻译/摘要/打开方式/质量覆盖清空。
func TestFeedService_UpdateAIOverrides_KeepPerField(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	svc := service.NewFeedService(repo, nil, nil, nil, nil, nil, nil, nil)
	ctx := context.Background()

	id := testutil.SeedFeed(t, db, model.Feed{Title: "Keep Feed", URL: "https://example.com/keep"})

	// 先写满四个 AI 覆盖
	_, err := svc.UpdateAIOverrides(ctx, id, service.SetTriState(true), service.SetTriState(false), service.SetTriStateString(model.ArticleModeReader), service.KeepTriState(), service.SetTriState(true))
	require.NoError(t, err)

	base, err := repo.GetByID(ctx, id)
	require.NoError(t, err)
	require.NotNil(t, base.AutoTranslate)
	require.True(t, *base.AutoTranslate)
	require.NotNil(t, base.AutoSummary)
	require.False(t, *base.AutoSummary)
	require.NotNil(t, base.ReaderMode)
	require.True(t, *base.ReaderMode)
	require.NotNil(t, base.QualityAutoScore)
	require.True(t, *base.QualityAutoScore)

	// 全部传 Keep（= 不修改）：四个字段都应保持，不被清空
	kept, err := svc.UpdateAIOverrides(ctx, id, service.KeepTriState(), service.KeepTriState(), service.KeepTriStateString(), service.KeepTriState(), service.KeepTriState())
	require.NoError(t, err)
	require.NotNil(t, kept.AutoTranslate)
	require.True(t, *kept.AutoTranslate)
	require.NotNil(t, kept.AutoSummary)
	require.False(t, *kept.AutoSummary)
	require.NotNil(t, kept.ReaderMode)
	require.True(t, *kept.ReaderMode)
	require.NotNil(t, kept.QualityAutoScore)
	require.True(t, *kept.QualityAutoScore)

	persisted, err := repo.GetByID(ctx, id)
	require.NoError(t, err)
	require.NotNil(t, persisted.AutoTranslate)
	require.NotNil(t, persisted.QualityAutoScore)

	// 只改一个字段（autoSummary=true），其余 Keep 保持
	_, err = svc.UpdateAIOverrides(ctx, id, service.KeepTriState(), service.SetTriState(true), service.KeepTriStateString(), service.KeepTriState(), service.KeepTriState())
	require.NoError(t, err)

	after, err := repo.GetByID(ctx, id)
	require.NoError(t, err)
	require.NotNil(t, after.AutoSummary)
	require.True(t, *after.AutoSummary) // 被改
	require.NotNil(t, after.AutoTranslate)
	require.True(t, *after.AutoTranslate) // 保持
	require.NotNil(t, after.ReaderMode)
	require.True(t, *after.ReaderMode) // 保持
}
