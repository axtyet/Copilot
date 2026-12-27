package service_test

import (
	"context"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"

	"github.com/stretchr/testify/require"
)

// fakeQualityAI 是 qualityJudgeAI 的黑盒替身：可控睡眠、记录调用次数，返回固定分。
type fakeQualityAI struct {
	sleep       time.Duration
	calls       int32
	score       *service.QualityScore
	ready       bool
	mu          sync.Mutex
	lastTitle   string
	lastContent string
}

func (f *fakeQualityAI) QualitySceneReady(context.Context) bool { return f.ready }

func (f *fakeQualityAI) JudgeQuality(ctx context.Context, title, content string) (*service.QualityScore, error) {
	atomic.AddInt32(&f.calls, 1)
	f.mu.Lock()
	f.lastTitle = title
	f.lastContent = content
	f.mu.Unlock()
	if f.sleep > 0 {
		select {
		case <-time.After(f.sleep):
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	return f.score, nil
}

type fakeQualitySettings struct {
	rescore bool
	ui      *service.UISettings
}

func (f fakeQualitySettings) GetAISettings(context.Context) (*service.AISettings, error) {
	return &service.AISettings{QualityRescoreOnFullText: f.rescore}, nil
}

func (f fakeQualitySettings) GetUISettings(context.Context) (*service.UISettings, error) {
	if f.ui != nil {
		return f.ui, nil
	}
	return &service.UISettings{UI: []byte("{}")}, nil
}

// enableQuality 返回把订阅级自动打分强制打开的副本（阶段四改为逐订阅默认关）。
func enableQuality(f model.Feed) model.Feed {
	yes := true
	f.QualityAutoScore = &yes
	return f
}

// waitQuality 轮询真实仓储直到出现打分或超时。
func waitQuality(t *testing.T, repo repository.EntryAIQualityRepository, id int64) model.EntryAIQuality {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		m, err := repo.GetBatch(context.Background(), []int64{id})
		require.NoError(t, err)
		if q, ok := m[id]; ok {
			return q
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("等待 entry %d 的打分超时", id)
	return model.EntryAIQuality{}
}

// 入库（feedService.Add）后应自动打分并落库。
func TestQualityAutoScorer_ScoresAfterFeedAdd(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)

	ai := &fakeQualityAI{ready: true, sleep: 30 * time.Millisecond, score: &service.QualityScore{Quality: 85, Category: "教程", IsAd: true}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{}, fixture.entries)

	client := &http.Client{Transport: roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(sampleRSS)), Header: make(http.Header), Request: req}, nil
	})}
	feedSvc := service.NewFeedService(
		fixture.feeds, repository.NewFolderRepository(fixture.db), fixture.entries,
		nil, nil, network.NewClientFactoryForTest(client), nil, nil,
	).WithQualityAutoScorer(scorer)

	feed, err := feedSvc.Add(ctx, "https://example.com/rss", nil, "", "article", false)
	require.NoError(t, err)

	entries, err := fixture.entries.List(ctx, repository.EntryListFilter{FeedID: &feed.ID, Limit: 10, IncludeMuted: true})
	require.NoError(t, err)
	require.Len(t, entries, 1, "sampleRSS 只有一条可入库条目")
	// sampleRSS 的正文是短摘要，真实路径会推迟到全文；这里补成长文验证打分主流程。
	_, err = fixture.db.ExecContext(ctx, `UPDATE entries SET content = ? WHERE id = ?`, strings.Repeat("这是一段足够长的文章正文内容。", 60), entries[0].ID)
	require.NoError(t, err)
	entries, err = fixture.entries.List(ctx, repository.EntryListFilter{FeedID: &feed.ID, Limit: 10, IncludeMuted: true})
	require.NoError(t, err)
	// 阶段四：默认关，逐订阅开启后才入库打分（Add 时 feed 还是 nil，这里显式开）
	scorer.ScoreNewEntriesAsync(ctx, enableQuality(feed), entries)

	q := waitQuality(t, qualityRepo, entries[0].ID)
	require.Equal(t, 85, q.Quality)
	require.Equal(t, "教程", q.Category)
	require.True(t, q.IsAd)
}

// 自动打分必须异步不阻塞，且已有记录的去重跳过。
func TestQualityAutoScorer_DoesNotBlockAndDedupes(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "Feed", "article")
	e1 := fixture.seedEntry(t, feed.ID, "h1", "第一篇", timePtr(time.Now()))
	e2 := fixture.seedEntry(t, feed.ID, "h2", "第二篇", timePtr(time.Now()))

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	// e1 预先打好分，应被去重跳过。
	require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: e1.ID, Quality: 60, Category: "新闻资讯"}))

	ai := &fakeQualityAI{ready: true, sleep: 300 * time.Millisecond, score: &service.QualityScore{Quality: 90, Category: "教程"}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{}, fixture.entries)

	start := time.Now()
	scorer.ScoreNewEntriesAsync(ctx, enableQuality(feed), []model.Entry{e1, e2})
	require.Less(t, time.Since(start), 100*time.Millisecond, "入库自动打分不能阻塞调用方")

	q2 := waitQuality(t, qualityRepo, e2.ID)
	require.Equal(t, 90, q2.Quality)
	require.Equal(t, int32(1), atomic.LoadInt32(&ai.calls), "已打分的条目应被跳过，只对 e2 调用一次")

	q1, err := qualityRepo.GetBatch(ctx, []int64{e1.ID})
	require.NoError(t, err)
	require.Equal(t, 60, q1[e1.ID].Quality, "已有记录不被覆盖")
}

// 开关关闭 / 场景不可用时完全不打分。
func TestQualityAutoScorer_SkipsWhenDisabled(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "Feed", "article")
	entry := fixture.seedEntry(t, feed.ID, "h1", "标题", timePtr(time.Now()))

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 90}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{}, fixture.entries)

	scorer.ScoreNewEntriesAsync(ctx, feed, []model.Entry{entry})
	time.Sleep(150 * time.Millisecond)

	require.Zero(t, atomic.LoadInt32(&ai.calls))
	m, err := qualityRepo.GetBatch(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Empty(t, m)
}

func scoreCond(op, val string) []model.FilterCondition {
	return []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: op, Value: val}}
}

// 质量类过滤字段的求值：匹配 / 不匹配、未打分视为不命中。
func TestFilterFields_AIQuality_Match(t *testing.T) {
	now := time.Now()
	scored := service.EntryContext{QualityScored: true, QualityScore: 85, AICategory: "教程", AIIsAd: true, AIIsClickbait: false}
	unscored := service.EntryContext{}

	require.True(t, service.MatchConditions(scored, scoreCond(model.FilterOpGreaterThan, "75"), now, nil))
	require.True(t, service.MatchConditions(scored, scoreCond(model.FilterOpGreaterThanOrEqual, "85"), now, nil))
	require.False(t, service.MatchConditions(scored, scoreCond(model.FilterOpGreaterThan, "90"), now, nil))
	require.True(t, service.MatchConditions(scored, scoreCond(model.FilterOpLessThan, "90"), now, nil))
	require.True(t, service.MatchConditions(scored, scoreCond(model.FilterOpLessThanOrEqual, "85"), now, nil))
	require.True(t, service.MatchConditions(scored, scoreCond(model.FilterOpEqual, "85"), now, nil))
	require.False(t, service.MatchConditions(scored, scoreCond(model.FilterOpEqual, "84"), now, nil))
	require.False(t, service.MatchConditions(unscored, scoreCond(model.FilterOpGreaterThan, "0"), now, nil))

	cat := []model.FilterCondition{{Field: model.FilterFieldAICategory, Operator: model.FilterOpExact, Value: "教程"}}
	require.True(t, service.MatchConditions(scored, cat, now, nil))
	require.False(t, service.MatchConditions(unscored, cat, now, nil))

	ad := []model.FilterCondition{{Field: model.FilterFieldAIIsAd, Operator: model.FilterOpExact, Value: "true"}}
	require.True(t, service.MatchConditions(scored, ad, now, nil))
	cb := []model.FilterCondition{{Field: model.FilterFieldAIIsClickbait, Operator: model.FilterOpExact, Value: "true"}}
	require.False(t, service.MatchConditions(scored, cb, now, nil))
	require.False(t, service.MatchConditions(unscored, ad, now, nil))

	// 取反语义：已打分按布尔取反；未打分始终不命中（取反也不能把未打分变成匹配）。
	negHigh := []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpGreaterThanOrEqual, Value: "75", Negate: true}}
	low := service.EntryContext{QualityScored: true, QualityScore: 20}
	require.False(t, service.MatchConditions(scored, negHigh, now, nil), "85 分是高质量，取反后不命中")
	require.True(t, service.MatchConditions(low, negHigh, now, nil), "20 分取反后命中")
	require.False(t, service.MatchConditions(unscored, negHigh, now, nil), "未打分即使取反也不算命中")
}

// 过滤条件校验：数值字段只接受数值比较符 + 数字值；数值符不能用于文本字段。
func TestValidateFilterParams_AIQuality(t *testing.T) {
	base := service.FilterWriteParams{
		Name:       "高质量",
		Kind:       model.FilterKindView,
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpGreaterThanOrEqual, Value: "75"}},
	}
	require.NoError(t, service.ValidateFilterParams(base))

	bad := base
	bad.Conditions = []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpContains, Value: "75"}}
	require.ErrorIs(t, service.ValidateFilterParams(bad), service.ErrInvalidFilter)

	bad2 := base
	bad2.Conditions = []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpGreaterThan, Value: "75"}}
	require.ErrorIs(t, service.ValidateFilterParams(bad2), service.ErrInvalidFilter)

	bad3 := base
	bad3.Conditions = []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpGreaterThanOrEqual, Value: "高"}}
	require.ErrorIs(t, service.ValidateFilterParams(bad3), service.ErrInvalidFilter)

	// 非 quality 字段用 eq（数值比较符）必须被拒；改用 exact 才合法。
	bad4 := base
	bad4.Conditions = []model.FilterCondition{{Field: model.FilterFieldAICategory, Operator: model.FilterOpEqual, Value: "教程"}}
	require.ErrorIs(t, service.ValidateFilterParams(bad4), service.ErrInvalidFilter, "ai_category 不许用 eq")

	bad5 := base
	bad5.Conditions = []model.FilterCondition{{Field: model.FilterFieldAIIsAd, Operator: model.FilterOpEqual, Value: "true"}}
	require.ErrorIs(t, service.ValidateFilterParams(bad5), service.ErrInvalidFilter, "ai_is_ad 不许用 eq")

	ok := base
	ok.Conditions = []model.FilterCondition{
		{Field: model.FilterFieldAICategory, Operator: model.FilterOpExact, Value: "教程"},
		{Field: model.FilterFieldAIIsAd, Operator: model.FilterOpExact, Value: "true"},
	}
	require.NoError(t, service.ValidateFilterParams(ok), "category/bool 用 exact 合法")
}

// 视图（筛选项）落地求值：entryService 按 ai_quality_score 过滤，未打分不命中。
func TestEntryService_ViewWithAIQualityField(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "Feed", "article")
	e1 := fixture.seedEntry(t, feed.ID, "h1", "好文", timePtr(time.Now()))
	e2 := fixture.seedEntry(t, feed.ID, "h2", "水文", timePtr(time.Now()))

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: e1.ID, Quality: 90, Category: "教程"}))
	require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: e2.ID, Quality: 30, Category: "推广软文"}))
	// e3 没打分：质量条件下不应命中。
	fixture.seedEntry(t, feed.ID, "h3", "没打分", timePtr(time.Now()))

	view := fixture.create(t, service.FilterWriteParams{
		Name:       "高质量",
		Kind:       model.FilterKindView,
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpGreaterThanOrEqual, Value: "75"}},
	})

	svc := newEntryServiceForViews(fixture).WithAIQuality(qualityRepo)
	got, err := svc.List(ctx, service.EntryListParams{ViewID: &view.ID, Limit: 10})
	require.NoError(t, err)
	require.Len(t, got, 1)
	require.Equal(t, e1.ID, got[0].ID)
}

// 开关打开但质量场景解析不到可用提供商时，也应完全不打分（P2）。
func TestQualityAutoScorer_SkipsWhenSceneNotReady(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "Feed", "article")
	entry := fixture.seedEntry(t, feed.ID, "h1", "标题", timePtr(time.Now()))

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	ai := &fakeQualityAI{ready: false, score: &service.QualityScore{Quality: 90}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{}, fixture.entries)

	scorer.ScoreNewEntriesAsync(ctx, enableQuality(feed), []model.Entry{entry})
	time.Sleep(150 * time.Millisecond)

	require.Zero(t, atomic.LoadInt32(&ai.calls), "场景不可用不应调用打分")
	m, err := qualityRepo.GetBatch(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Empty(t, m)
}

// 单次入库超过 20 条时只打分前 20 条，其余截断（P2）。
func TestQualityAutoScorer_TruncatesBeyondLimit(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "Feed", "article")

	entries := make([]model.Entry, 0, 25)
	ids := make([]int64, 0, 25)
	for i := 0; i < 25; i++ {
		e := fixture.seedEntry(t, feed.ID, "h"+string(rune('a'+i)), "标题", timePtr(time.Now()))
		entries = append(entries, e)
		ids = append(ids, e.ID)
	}

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 90}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{}, fixture.entries)

	scorer.ScoreNewEntriesAsync(ctx, enableQuality(feed), entries)

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		m, err := qualityRepo.GetBatch(ctx, ids)
		require.NoError(t, err)
		if len(m) >= 20 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	time.Sleep(120 * time.Millisecond)
	m, err := qualityRepo.GetBatch(ctx, ids)
	require.NoError(t, err)
	require.Len(t, m, 20, "超过单次上限的部分应被截断")
	require.Equal(t, int32(20), atomic.LoadInt32(&ai.calls))
}

// P1-2：入库时质量规则不命中，异步打分完成后应补跑质量规则动作（静音），且重复跑无副作用。
func TestQualityAutoScorer_ReappliesQualityRulesAfterScoring(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()

	// 低分即静音：入库时未打分不命中，打分（20 分）后应由补跑逻辑静音。
	rule := fixture.create(t, service.FilterWriteParams{
		Name:       "低分静音",
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpLessThan, Value: "40"}},
		Actions:    model.FilterActions{Mute: true},
	})

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 20, Category: "推广软文", IsAd: true}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{}, fixture.entries).
		WithQualityRuleReapplier(fixture.service)

	client := &http.Client{Transport: roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(sampleRSS)), Header: make(http.Header), Request: req}, nil
	})}
	feedSvc := service.NewFeedService(
		fixture.feeds, repository.NewFolderRepository(fixture.db), fixture.entries,
		nil, nil, network.NewClientFactoryForTest(client), nil, fixture.service,
	).WithQualityAutoScorer(scorer)

	feed, err := feedSvc.Add(ctx, "https://example.com/rss", nil, "", "article", false)
	require.NoError(t, err)
	entries, err := fixture.entries.List(ctx, repository.EntryListFilter{FeedID: &feed.ID, Limit: 10, IncludeMuted: true})
	require.NoError(t, err)
	require.Len(t, entries, 1)
	id := entries[0].ID
	_, err = fixture.db.ExecContext(ctx, `UPDATE entries SET content = ? WHERE id = ?`, strings.Repeat("这是一段足够长的文章正文内容。", 60), id)
	require.NoError(t, err)
	entries, err = fixture.entries.List(ctx, repository.EntryListFilter{FeedID: &feed.ID, Limit: 10, IncludeMuted: true})
	require.NoError(t, err)
	scorer.ScoreNewEntriesAsync(ctx, enableQuality(feed), entries)

	waitQuality(t, qualityRepo, id)

	// 轮询等待补跑规则把条目静音。
	deadline := time.Now().Add(3 * time.Second)
	var muted bool
	for time.Now().Before(deadline) {
		if fixture.reload(t, id).Muted {
			muted = true
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	require.True(t, muted, "打分完成后 quality<40 规则应把条目静音")
	require.NotNil(t, fixture.reload(t, id).FilterID, "应记录命中的规则")

	matches, err := fixture.service.ListMatches(ctx, rule.ID, 50)
	require.NoError(t, err)
	require.Len(t, matches, 1)

	// 幂等：同一 entry 再跑一次不重复副作用。
	applied, err := fixture.service.ReapplyQualityRules(ctx, []int64{id})
	require.NoError(t, err)
	require.Zero(t, applied, "已应用过的条目不应再次应用")
	matches2, err := fixture.service.ListMatches(ctx, rule.ID, 50)
	require.NoError(t, err)
	require.Len(t, matches2, 1, "不应产生重复命中记录")
}

// P1-1：质量过滤候选超过 200 条时不能静默截断（历史 bug：GetBatch >=200 break）。
// 用「偏移 205 条仍能取到命中」证明 200 之后的条目也参与了质量匹配。
func TestEntryService_ViewWithAIQualityBeyond200(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "Feed", "article")

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	const total = 250
	for i := 0; i < total; i++ {
		e := fixture.seedEntry(t, feed.ID, "h"+strconv.Itoa(i), "标题"+strconv.Itoa(i), timePtr(time.Now().Add(-time.Duration(i)*time.Minute)))
		require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: e.ID, Quality: 90, Category: "教程"}))
	}

	view := fixture.create(t, service.FilterWriteParams{
		Name:       "高质量",
		Kind:       model.FilterKindView,
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldAIQualityScore, Operator: model.FilterOpGreaterThanOrEqual, Value: "75"}},
	})

	svc := newEntryServiceForViews(fixture).WithAIQuality(qualityRepo)
	got, err := svc.List(ctx, service.EntryListParams{ViewID: &view.ID, Limit: 10, Offset: 205})
	require.NoError(t, err)
	require.Len(t, got, 10, "第 200 条之后的候选也应按质量命中")
}

// 阶段四：默认关（订阅 QualityAutoScore=nil 不打分），订阅开启后才打分，不再按内容类型范围。
func TestQualityAutoScorer_DefaultOffUnlessFeedEnabled(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 88, Category: "教程"}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{}, fixture.entries)

	feed := fixture.seedFeed(t, "A", "article")
	entry := fixture.seedEntry(t, feed.ID, "ha", "好文", timePtr(time.Now()))
	scorer.ScoreNewEntriesAsync(ctx, feed, []model.Entry{entry})
	time.Sleep(200 * time.Millisecond)
	m, err := qualityRepo.GetBatch(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Empty(t, m, "订阅未开启时默认不打分")
	require.Zero(t, atomic.LoadInt32(&ai.calls))

	_, err = fixture.db.ExecContext(ctx, `UPDATE entries SET content = ? WHERE id = ?`, strings.Repeat("这是一段足够长的文章正文内容。", 60), entry.ID)
	require.NoError(t, err)
	entry, err = fixture.entries.GetByID(ctx, entry.ID)
	require.NoError(t, err)
	scorer.ScoreNewEntriesAsync(ctx, enableQuality(feed), []model.Entry{entry})
	q := waitQuality(t, qualityRepo, entry.ID)
	require.Equal(t, 88, q.Quality, "订阅开启后应打分")
}

// 阶段四：正文只有摘要（<400 字）时，无论视图是否开自动全文，入库都跳过打分，等全文抓回再打。
func TestQualityAutoScorer_DefersToFullText(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "A", "article")
	shortEntry := fixture.seedEntry(t, feed.ID, "hs", "短摘要", timePtr(time.Now()))
	_, err := fixture.db.ExecContext(ctx, `UPDATE entries SET content = ? WHERE id = ?`, "很短的一段摘要", shortEntry.ID)
	require.NoError(t, err)
	longEntry := fixture.seedEntry(t, feed.ID, "hl", "长文", timePtr(time.Now()))
	longBody := strings.Repeat("这是一段足够长的正文内容。", 60)
	_, err = fixture.db.ExecContext(ctx, `UPDATE entries SET content = ? WHERE id = ?`, longBody, longEntry.ID)
	require.NoError(t, err)

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 80}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries,
		fakeQualitySettings{}, fixture.entries)

	shortEntry, err = fixture.entries.GetByID(ctx, shortEntry.ID)
	require.NoError(t, err)
	longEntry, err = fixture.entries.GetByID(ctx, longEntry.ID)
	require.NoError(t, err)
	scorer.ScoreNewEntriesAsync(ctx, enableQuality(feed), []model.Entry{shortEntry, longEntry})
	q := waitQuality(t, qualityRepo, longEntry.ID)
	require.Equal(t, 80, q.Quality, "正文够长的仍入库打分")
	time.Sleep(150 * time.Millisecond)
	m, err := qualityRepo.GetBatch(ctx, []int64{shortEntry.ID})
	require.NoError(t, err)
	require.Empty(t, m, "短摘要条目应推迟到全文抓回后再打分")
	require.Equal(t, int32(1), atomic.LoadInt32(&ai.calls))
}

// 阶段四：手动「重新打分」忽略“获取全文后重打分”开关，订阅开启即可打（即使此前无记录）。
func TestQualityAutoScorer_ManualRescoreIgnoresSwitch(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "F", "article")
	feed.QualityAutoScore = func() *bool { yes := true; return &yes }()
	// 把订阅开关写进库，供 WithFeedGetter 读到
	_, err := fixture.db.ExecContext(ctx, `UPDATE feeds SET quality_auto_score = 1 WHERE id = ?`, feed.ID)
	require.NoError(t, err)
	entry := fixture.seedEntry(t, feed.ID, "h1", "公告", timePtr(time.Now()))

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 66}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries,
		fakeQualitySettings{rescore: false}, fixture.entries).WithFeedGetter(fixture.feeds)

	scorer.RescoreEntryNowAsync(ctx, entry.ID)
	q := waitQuality(t, qualityRepo, entry.ID)
	require.Equal(t, 66, q.Quality, "手动重打分不应被开关拦住")
}

// 阶段四：手动「重新打分」必须无条件生效——即使订阅未开启、此前也没有质量记录。
func TestQualityAutoScorer_ManualRescoreWithoutExistingOrFeedSwitch(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "D", "article") // quality_auto_score 默认 NULL
	entry := fixture.seedEntry(t, feed.ID, "hd", "从未打过分", timePtr(time.Now()))

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 71}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries,
		fakeQualitySettings{}, fixture.entries)

	scorer.RescoreEntryNowAsync(ctx, entry.ID)
	q := waitQuality(t, qualityRepo, entry.ID)
	require.Equal(t, 71, q.Quality, "手动重打分不应要求已有记录或订阅开关")
}

// 订阅级三态覆盖：video+true 强制打分，article+false 强制跳过（issue #12 阶段三 A/B）。
func TestQualityAutoScorer_FeedOverride(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 77}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{}, fixture.entries)

	yes := true
	videoFeed := fixture.seedFeed(t, "V", "video")
	videoFeed.QualityAutoScore = &yes
	videoEntry := fixture.seedEntry(t, videoFeed.ID, "hv", "视频", timePtr(time.Now()))
	_, err := fixture.db.ExecContext(ctx, `UPDATE entries SET content = ? WHERE id = ?`, strings.Repeat("这是一段足够长的视频正文内容。", 60), videoEntry.ID)
	require.NoError(t, err)
	videoEntry, err = fixture.entries.GetByID(ctx, videoEntry.ID)
	require.NoError(t, err)
	scorer.ScoreNewEntriesAsync(ctx, videoFeed, []model.Entry{videoEntry})
	q := waitQuality(t, qualityRepo, videoEntry.ID)
	require.Equal(t, 77, q.Quality, "video 被订阅强制开，应打分")

	no := false
	articleFeed := fixture.seedFeed(t, "A", "article")
	articleFeed.QualityAutoScore = &no
	articleEntry := fixture.seedEntry(t, articleFeed.ID, "ha", "好文", timePtr(time.Now()))
	_, err = fixture.db.ExecContext(ctx, `UPDATE entries SET content = ? WHERE id = ?`, strings.Repeat("这是一段足够长的文章正文内容。", 60), articleEntry.ID)
	require.NoError(t, err)
	articleEntry, err = fixture.entries.GetByID(ctx, articleEntry.ID)
	require.NoError(t, err)
	scorer.ScoreNewEntriesAsync(ctx, articleFeed, []model.Entry{articleEntry})
	time.Sleep(200 * time.Millisecond)
	m, err := qualityRepo.GetBatch(ctx, []int64{articleEntry.ID})
	require.NoError(t, err)
	require.Empty(t, m, "article 被订阅强制关，应跳过")
}

// 已有记录 + 开关 true → 用 readable 内容重打并覆盖落库（issue #12 阶段三 C）。
func TestQualityAutoScorer_RescoreUsesReadable(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "F", "article")
	entry := fixture.seedEntry(t, feed.ID, "h1", "公告", timePtr(time.Now()))
	_, err := fixture.db.ExecContext(ctx, `UPDATE entries SET content = ?, readable_content = ? WHERE id = ?`, "原正文", "抓取后的全文正文", entry.ID)
	require.NoError(t, err)

	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)
	require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: entry.ID, Quality: 50, Category: "旧分类"}))

	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 93, Category: "新分类"}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{rescore: true}, fixture.entries)
	scorer.RescoreEntryAsync(ctx, entry.ID)

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		m, gerr := qualityRepo.GetBatch(ctx, []int64{entry.ID})
		require.NoError(t, gerr)
		if q, ok := m[entry.ID]; ok && q.Quality == 93 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	m, err := qualityRepo.GetBatch(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Equal(t, 93, m[entry.ID].Quality, "重打分应覆盖旧记录")
	require.Equal(t, "新分类", m[entry.ID].Category)

	ai.mu.Lock()
	gotContent := ai.lastContent
	ai.mu.Unlock()
	require.Equal(t, "抓取后的全文正文", gotContent, "应优先用 readable 正文重打")
}

// 无记录 / 开关关闭 → 不触发重打分（issue #12 阶段三 C）。
func TestQualityAutoScorer_RescoreSkips(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "F", "article")
	entry := fixture.seedEntry(t, feed.ID, "h1", "公告", timePtr(time.Now()))
	qualityRepo := repository.NewEntryAIQualityRepository(fixture.db)

	// 无质量记录：即便开关打开也不重打。
	ai := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 90}}
	scorer := service.NewQualityAutoScorer(ai, qualityRepo, fixture.entries, fakeQualitySettings{rescore: true}, fixture.entries)
	scorer.RescoreEntryAsync(ctx, entry.ID)
	time.Sleep(200 * time.Millisecond)
	require.Zero(t, atomic.LoadInt32(&ai.calls), "无既有记录不应重打分")

	// 有记录但开关关闭：不重打，旧记录保持不变。
	require.NoError(t, qualityRepo.Save(ctx, model.EntryAIQuality{EntryID: entry.ID, Quality: 40, Category: "旧"}))
	ai2 := &fakeQualityAI{ready: true, score: &service.QualityScore{Quality: 91}}
	scorer2 := service.NewQualityAutoScorer(ai2, qualityRepo, fixture.entries, fakeQualitySettings{rescore: false}, fixture.entries)
	scorer2.RescoreEntryAsync(ctx, entry.ID)
	time.Sleep(200 * time.Millisecond)
	require.Zero(t, atomic.LoadInt32(&ai2.calls), "开关关闭不应重打分")
	m, err := qualityRepo.GetBatch(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Equal(t, 40, m[entry.ID].Quality, "旧记录保持不变")
}
