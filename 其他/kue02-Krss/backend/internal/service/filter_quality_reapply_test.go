package service_test

import (
	"context"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/require"
)

// countingWebhook 只数「真的发出了几次」，用于验证补跑不重复外发 webhook。
type countingWebhook struct{ calls int32 }

func (c *countingWebhook) Send(context.Context, string, []byte) (int, error) {
	atomic.AddInt32(&c.calls, 1)
	return 200, nil
}

// newFilterFixtureWithWebhook 与 newFilterFixture 同构，只多注入一个 webhook 发送器。
func newFilterFixtureWithWebhook(t *testing.T, sender service.FilterWebhookSender) *filterFixture {
	t.Helper()
	dbConn := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(dbConn)
	feedRepo := repository.NewFeedRepository(dbConn)
	folderRepo := repository.NewFolderRepository(dbConn)
	filterRepo := repository.NewFilterRepository(dbConn)
	qualityRepo := repository.NewEntryAIQualityRepository(dbConn)

	return &filterFixture{
		db: dbConn,
		service: service.NewFilterService(service.FilterServiceDeps{
			Filters: filterRepo,
			Entries: entryRepo,
			Feeds:   feedRepo,
			Folders: folderRepo,
			Quality: qualityRepo,
			Webhook: sender,
		}),
		entries: entryRepo,
		feeds:   feedRepo,
		filters: filterRepo,
		quality: qualityRepo,
	}
}

// P2-4：keepOnly + 质量规则不能把未打分的新条目全部静音。
// 入库阶段（ApplyToEntries）跳过质量规则 → 打分后 Reapply 补跑：高分（命中 keepOnly）保留，低分（不命中）静音。
func TestReapplyQualityRules_KeepOnlyKeepsHighMutesLow(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "Feed", "article")
	hi1 := fixture.seedEntry(t, feed.ID, "h-hi1", "高分一", timePtr(time.Now()))
	hi2 := fixture.seedEntry(t, feed.ID, "h-hi2", "高分二", timePtr(time.Now()))
	lo1 := fixture.seedEntry(t, feed.ID, "h-lo1", "低分一", timePtr(time.Now()))
	lo2 := fixture.seedEntry(t, feed.ID, "h-lo2", "低分二", timePtr(time.Now()))
	entries := []model.Entry{hi1, hi2, lo1, lo2}

	fixture.create(t, service.FilterWriteParams{
		Name:       "只保留高质量",
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpGreaterThanOrEqual, Value: "70"}},
		Actions:    model.FilterActions{KeepOnly: true},
	})

	// 入库阶段还没分：质量规则必须被跳过，不能静音任何条目。
	applied, err := fixture.service.ApplyToEntries(ctx, feed, entries)
	require.NoError(t, err)
	require.Zero(t, applied, "入库未打分时含质量条件的规则应被跳过")
	for _, e := range entries {
		require.False(t, fixture.reload(t, e.ID).Muted, "入库阶段不应把新条目静音")
	}

	// 打分完成后再补跑。
	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	for _, e := range []model.Entry{hi1, hi2} {
		require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: e.ID, Quality: 80, Category: "干货"}))
	}
	for _, e := range []model.Entry{lo1, lo2} {
		require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: e.ID, Quality: 20, Category: "推广软文"}))
	}

	ids := []int64{hi1.ID, hi2.ID, lo1.ID, lo2.ID}
	applied, err = fixture.service.ReapplyQualityRules(ctx, ids)
	require.NoError(t, err)
	require.Equal(t, 2, applied, "只有两条低分条目需要静音")

	for _, e := range []model.Entry{hi1, hi2} {
		require.False(t, fixture.reload(t, e.ID).Muted, "高分（命中 keepOnly）应保留")
	}
	for _, e := range []model.Entry{lo1, lo2} {
		require.True(t, fixture.reload(t, e.ID).Muted, "低分（不命中 keepOnly）应静音")
	}
}

// P2-2：质量规则带 webhook 时，命中后恰好发一次；重复 Reapply 不再发（幂等）。
func TestReapplyQualityRules_WebhookOnceAndIdempotent(t *testing.T) {
	sender := &countingWebhook{}
	fixture := newFilterFixtureWithWebhook(t, sender)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "Feed", "article")
	entry := fixture.seedEntry(t, feed.ID, "h1", "低质标题", timePtr(time.Now()))

	rule := fixture.create(t, service.FilterWriteParams{
		Name:       "低分告警",
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpLessThan, Value: "40"}},
		Actions:    model.FilterActions{Webhook: true, WebhookURL: "https://example.com/hook"},
	})

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: entry.ID, Quality: 20, Category: "推广软文"}))

	applied, err := fixture.service.ReapplyQualityRules(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Equal(t, 1, applied, "低分命中质量规则应补跑一次")

	// webhook 是异步投递，轮询等它发出。
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) && atomic.LoadInt32(&sender.calls) == 0 {
		time.Sleep(20 * time.Millisecond)
	}
	require.Equal(t, int32(1), atomic.LoadInt32(&sender.calls), "webhook 应恰好发出一次")

	// 重复补跑：直接幂等返回 0，且不再外发。
	applied, err = fixture.service.ReapplyQualityRules(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Zero(t, applied, "重复补跑不应再次应用")
	time.Sleep(150 * time.Millisecond)
	require.Equal(t, int32(1), atomic.LoadInt32(&sender.calls), "重复补跑不应重发 webhook")

	matches, err := fixture.service.ListMatches(ctx, rule.ID, 50)
	require.NoError(t, err)
	require.Len(t, matches, 1, "不应产生重复命中记录")
}

// P2-4：条目入库时已被普通规则设过 FilterID，质量规则补跑仍要能评估它（不被误跳过）。
func TestReapplyQualityRules_EvaluatesEntriesTaggedByOtherRule(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "Feed", "article")
	entry := fixture.seedEntry(t, feed.ID, "h1", "标题", timePtr(time.Now()))

	// 普通规则先把条目加星（会写 FilterID）。
	ordinary := fixture.create(t, service.FilterWriteParams{
		Name:       "加星",
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "标题"}},
		Actions:    model.FilterActions{Star: true},
	})
	applied, err := fixture.service.ApplyToEntries(ctx, feed, []model.Entry{entry})
	require.NoError(t, err)
	require.Equal(t, 1, applied)
	tagged := fixture.reload(t, entry.ID)
	require.NotNil(t, tagged.FilterID)
	require.Equal(t, ordinary.ID, *tagged.FilterID)
	require.True(t, tagged.Starred)

	// 再来一条质量规则；条目的 FilterID 已被普通规则占用，也不能跳过质量评估。
	qualityRule := fixture.create(t, service.FilterWriteParams{
		Name:       "低分静音",
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpLessThan, Value: "40"}},
		Actions:    model.FilterActions{Mute: true},
	})
	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: entry.ID, Quality: 20, Category: "推广软文"}))

	applied, err = fixture.service.ReapplyQualityRules(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Equal(t, 1, applied, "已被普通规则标记的条目仍应参与质量补跑")

	got := fixture.reload(t, entry.ID)
	require.True(t, got.Muted, "质量规则应把低分条目静音")
	require.NotNil(t, got.FilterID)
	require.Equal(t, qualityRule.ID, *got.FilterID, "质量规则应接管该条目")
}
