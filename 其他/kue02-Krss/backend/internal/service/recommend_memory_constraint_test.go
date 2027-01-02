package service

import (
	"context"
	"database/sql"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func strPtrMem(s string) *string { return &s }

// 外部记忆命中加分：确定性词项重叠时给小加分，理由取记忆条目标题。
func TestMemoryBonusFor_HitAndLabel(t *testing.T) {
	svc := &externalMemoryService{}
	snap := ExternalMemorySnapshot{
		Items: []plugin.MemoryItem{
			{ID: "m1", Title: "量子计算综述", Summary: "量子比特与纠错"},
		},
	}
	entry := model.Entry{ID: 1, FeedID: 2, Title: strPtrMem("量子计算最新进展"), Content: strPtrMem("一篇关于量子比特的文章")}

	hit := svc.BonusFor(entry, nil, snap)
	require.Greater(t, hit.Bonus, 0.0)
	require.Equal(t, "量子计算综述", hit.Label)
}

// 外部记忆加分封顶 0.08，即使重叠词项很多也不越界。
func TestMemoryBonusFor_CappedAt08(t *testing.T) {
	svc := &externalMemoryService{}
	items := []plugin.MemoryItem{
		{ID: "m1", Title: "机器学习 模型 训练 数据 评估 部署 框架 推理"},
		{ID: "m2", Title: "深度学习 网络 损失 优化 梯度 特征 表征"},
	}
	snap := ExternalMemorySnapshot{Items: items}
	entry := model.Entry{ID: 1, Title: strPtrMem("机器学习 模型 训练 数据 评估 部署 框架 推理")}

	hit := svc.BonusFor(entry, nil, snap)
	require.LessOrEqual(t, hit.Bonus, recommendExternalMemoryMaxBonus+1e-9)
}

// 空快照 / 无匹配：加分 0、无理由。
func TestMemoryBonusFor_NoMatch(t *testing.T) {
	svc := &externalMemoryService{}
	entry := model.Entry{ID: 1, Title: strPtrMem("完全不相干的另一篇文章")}
	hit := svc.BonusFor(entry, nil, ExternalMemorySnapshot{})
	require.Zero(t, hit.Bonus)
	require.Empty(t, hit.Label)

	snap := ExternalMemorySnapshot{Items: []plugin.MemoryItem{{ID: "x", Title: "量子"}}}
	hit = svc.BonusFor(entry, nil, snap)
	require.Zero(t, hit.Bonus)
	require.Empty(t, hit.Label)
}

// 少看约束：feed / author / tag 三维度任一命中都能识别。
func TestMatchConstraints_MultiDimension(t *testing.T) {
	sets := map[string]map[string]string{
		"feed":   {"2": "测试订阅"},
		"author": {"alice": "Alice"},
		"tag":    {"100": "人工智能"},
	}
	entry := model.Entry{ID: 9, FeedID: 2, Author: strPtrMem("Alice")}

	hits := matchConstraints(entry, "Alice", []int64{100}, sets)
	require.Len(t, hits, 3)
	labels := map[string]string{}
	for _, h := range hits {
		labels[h.Dimension] = h.Label
	}
	require.Equal(t, "测试订阅", labels["feed"])
	require.Equal(t, "Alice", labels["author"])
	require.Equal(t, "人工智能", labels["tag"])

	require.Empty(t, matchConstraints(entry, "Alice", []int64{100}, nil))
}

// 约束仓储：Upsert 同 dimension+value 复用并刷新标签；撤销后不再出现在活跃集合。
func TestConstraintRepository_UpsertRevoke(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewRecommendConstraintRepository(db)
	ctx := context.Background()
	now := time.Now()

	first, err := repo.Upsert(ctx, repository.RecommendConstraint{Dimension: "author", Value: "alice", Label: "Alice"}, now, 30*24*time.Hour)
	require.NoError(t, err)

	second, err := repo.Upsert(ctx, repository.RecommendConstraint{Dimension: "author", Value: "alice", Label: "Alice Renamed"}, now, 30*24*time.Hour)
	require.NoError(t, err)
	require.Equal(t, first.ID, second.ID)
	require.Equal(t, "Alice Renamed", second.Label)

	// 复用刷新时接口返回的 createdAt 必须是 DB 原值，而不是本次刷新时间。
	require.Equal(t, first.CreatedAt, second.CreatedAt)

	active, err := repo.ActiveSets(ctx, now)
	require.NoError(t, err)
	require.Equal(t, "Alice Renamed", active["author"]["alice"])

	// 30 天到期后自动失效：未来时间点查活跃集合与列表都为空。
	future := now.Add(31 * 24 * time.Hour)
	expired, err := repo.ActiveSets(ctx, future)
	require.NoError(t, err)
	require.Empty(t, expired["author"])
	listed, err := repo.ListActive(ctx, future)
	require.NoError(t, err)
	require.Empty(t, listed)

	require.NoError(t, repo.Revoke(ctx, first.ID, now))
	active, err = repo.ActiveSets(ctx, now)
	require.NoError(t, err)
	require.Empty(t, active["author"])
}

type fakeConstraintEntries struct {
	entry model.Entry
}

func (f *fakeConstraintEntries) GetByID(_ context.Context, id int64) (model.Entry, error) {
	if id != f.entry.ID {
		return model.Entry{}, sql.ErrNoRows
	}
	return f.entry, nil
}

type fakeConstraintFeeds struct{ feeds map[int64]model.Feed }

func (f *fakeConstraintFeeds) GetByID(_ context.Context, id int64) (model.Feed, error) {
	feed, ok := f.feeds[id]
	if !ok {
		return model.Feed{}, sql.ErrNoRows
	}
	return feed, nil
}

type fakeConstraintTags struct {
	tags      map[string]*repository.Tag
	entryTags []repository.EntryTag
}

func (f *fakeConstraintTags) GetEntryTags(_ context.Context, _ int64) ([]repository.EntryTag, error) {
	return f.entryTags, nil
}

func (f *fakeConstraintTags) LookupTag(_ context.Context, value string) (*repository.Tag, error) {
	tag, ok := f.tags[value]
	if !ok {
		return nil, sql.ErrNoRows
	}
	return tag, nil
}

// 约束服务校验：tag 支持 id/slug、拒绝 archived；feed 不存在 NotFound；空作者/未知维度 Invalid。
func TestConstraintsService_Validation(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewRecommendConstraintRepository(db)
	ctx := context.Background()
	now := time.Now()
	entries := &fakeConstraintEntries{entry: model.Entry{ID: 9, FeedID: 2, Title: strPtrMem("标题"), Author: strPtrMem("Alice  Smith")}}
	feeds := &fakeConstraintFeeds{feeds: map[int64]model.Feed{2: {ID: 2, Title: "测试订阅"}}}
	tags := &fakeConstraintTags{tags: map[string]*repository.Tag{
		"ai":       {ID: 100, Name: "人工智能", Slug: "ai", Status: "active"},
		"100":      {ID: 100, Name: "人工智能", Slug: "ai", Status: "active"},
		"archived": {ID: 101, Name: "旧标签", Slug: "archived", Status: "archived"},
	}, entryTags: []repository.EntryTag{{Tag: repository.Tag{ID: 100, Name: "人工智能", Slug: "ai", Status: "active"}, Confidence: 0.9}}}
	svc := NewRecommendConstraintsService(repo, entries, feeds, tags).(*recommendConstraintsService)
	svc.now = func() time.Time { return now }

	bySlug, err := svc.Create(ctx, "tag", "ai", "")
	require.NoError(t, err)
	require.Equal(t, "100", bySlug.Value)
	require.Equal(t, "人工智能", bySlug.Label)
	require.Equal(t, 30*24*time.Hour, mustParseRFC3339(t, bySlug.ExpiresAt).Sub(mustParseRFC3339(t, bySlug.CreatedAt)))

	_, err = svc.Create(ctx, "tag", "archived", "")
	require.ErrorIs(t, err, ErrNotFound)

	feedItem, err := svc.Create(ctx, "feed", "2", "")
	require.NoError(t, err)
	require.Equal(t, "测试订阅", feedItem.Label)
	_, err = svc.Create(ctx, "feed", "999", "")
	require.ErrorIs(t, err, ErrNotFound)

	authorItem, err := svc.Create(ctx, "author", " Alice   Smith ", "")
	require.NoError(t, err)
	require.Equal(t, "alice smith", authorItem.Value)

	_, err = svc.Create(ctx, "author", "   ", "")
	require.ErrorIs(t, err, ErrInvalid)
	_, err = svc.Create(ctx, "unknown", "x", "")
	require.ErrorIs(t, err, ErrInvalid)

	// 撤销不存在/已撤销 id → NotFound。
	require.ErrorIs(t, svc.Revoke(ctx, 999999), ErrNotFound)

	// 反馈选项：无作者/标签为空数组，标签按 confidence 排序。
	opts, err := svc.FeedbackOptions(ctx, 9)
	require.NoError(t, err)
	require.Len(t, opts.Tags, 1)
	require.Equal(t, "100", opts.Tags[0].ID)
	entries.entry.Author = nil
	opts, err = svc.FeedbackOptions(ctx, 9)
	require.NoError(t, err)
	require.NotNil(t, opts.Author)
	require.Equal(t, "", opts.Author.Key)
	require.Equal(t, "", opts.Author.Label)
}

func mustParseRFC3339(t *testing.T, raw string) time.Time {
	t.Helper()
	parsed, err := time.Parse(time.RFC3339, raw)
	require.NoError(t, err)
	return parsed
}

// 打分顺序与边界：外部记忆加分在少看约束乘数之前；多维命中只乘一次 0.5；低质硬底最终收口 ≤0.35。
func TestScoreEntry_ConstraintAndMemoryOrder(t *testing.T) {
	now := time.Now()
	svc := &recommendService{now: func() time.Time { return now }}
	entry := testRecommendEntry(1, 1, now, false)

	baseCtx := scoredEntry{cand: repository.RecommendedCandidate{Entry: entry}}
	base := svc.scoreEntryDetailed(entry, model.EntryAIDecision{}, false, 0, now, true, baseCtx).score

	withMemory := baseCtx
	withMemory.memoryBonus = 0.08
	gotMemory := svc.scoreEntryDetailed(entry, model.EntryAIDecision{}, false, 0, now, true, withMemory)
	require.InDelta(t, base+0.08, gotMemory.score, 1e-9)
	require.Contains(t, traceKeys(gotMemory.trace), "external_memory")

	// 两个维度同时命中（feed + tag）只乘一次 0.5，且乘数作用于记忆加分之后。
	withBoth := withMemory
	withBoth.constraintHits = []ConstraintHit{
		{Dimension: "feed", Value: "1", Label: "订阅"},
		{Dimension: "tag", Value: "100", Label: "AI"},
	}
	gotBoth := svc.scoreEntryDetailed(entry, model.EntryAIDecision{}, false, 0, now, true, withBoth)
	require.InDelta(t, (base+0.08)*recommendConstraintMultiplier, gotBoth.score, 1e-9)
	keys := traceKeys(gotBoth.trace)
	idxMem := indexOfKey(keys, "external_memory")
	idxConstraint := indexOfKey(keys, "constraint_multiplier")
	require.GreaterOrEqual(t, idxMem, 0)
	require.Greater(t, idxConstraint, idxMem)

	// 低质条目：即使有记忆加分 + 约束乘数，最终仍被 ≤0.35 硬底收口。
	lowQuality := withBoth
	lowQuality.dwellBoost = true
	lowQuality.qualityScored = true
	lowQuality.quality = model.EntryAIQuality{Quality: 10}
	gotLow := svc.scoreEntryDetailed(entry, model.EntryAIDecision{}, false, 1, now, true, lowQuality)
	require.LessOrEqual(t, gotLow.score, recommendQualityFloorScore+1e-9)
	require.Contains(t, traceKeys(gotLow.trace), "quality_floor_final")
}

func traceKeys(trace []ScoreTraceItem) []string {
	out := make([]string, 0, len(trace))
	for _, item := range trace {
		out = append(out, item.Key)
	}
	return out
}

func indexOfKey(keys []string, key string) int {
	for i, k := range keys {
		if k == key {
			return i
		}
	}
	return -1
}
