package service_test

import (
	"context"
	"io"
	"math"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"

	"github.com/mmcdole/gofeed"
	"github.com/stretchr/testify/require"
)

// fakeDecisionAI 是 decisionJudgeAI 的黑盒替身：记录调用次数，返回固定判定分。
type fakeDecisionAI struct {
	ready bool
	calls int32
	score *service.ReadingDecisionScore
}

func (f *fakeDecisionAI) ReadingDecisionSceneReady(context.Context) bool { return f.ready }

func (f *fakeDecisionAI) JudgeReadingDecision(_ context.Context, _, _, _ string) (*service.ReadingDecisionScore, error) {
	atomic.AddInt32(&f.calls, 1)
	return f.score, nil
}

// fakeDecisionProfile 是 decisionProfileReader 的黑盒替身。
type fakeDecisionProfile struct {
	profile *service.ReadingProfile
}

func (f fakeDecisionProfile) GetReadingProfile(context.Context) (*service.ReadingProfile, error) {
	return f.profile, nil
}

// waitDecision 轮询真实仓储直到出现判定记录或超时。
func waitDecision(t *testing.T, repo repository.EntryAIDecisionRepository, id int64) model.EntryAIDecision {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		m, err := repo.GetByEntryIDs(context.Background(), []int64{id})
		require.NoError(t, err)
		if d, ok := m[id]; ok {
			return d
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("等待 entry %d 的阅读判定超时", id)
	return model.EntryAIDecision{}
}

// waitDecisionWant 轮询直到某条判定的 want 与期望值一致（用于旧记录已存在、
// 需要等后台重判覆盖的场景），避免「记录已存在但还是旧值」时提前返回。
func waitDecisionWant(t *testing.T, repo repository.EntryAIDecisionRepository, id int64, want float64) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		m, err := repo.GetByEntryIDs(context.Background(), []int64{id})
		require.NoError(t, err)
		if d, ok := m[id]; ok && math.Abs(d.Want-want) < 1e-9 {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("等待 entry %d 判定 want=%v 超时", id, want)
}

func newDecisionScorer(
	ai *fakeDecisionAI,
	repo repository.EntryAIDecisionRepository,
	profiles fakeDecisionProfile,
	entries repository.EntryRepository,
) service.ReadingDecisionScorer {
	return service.NewReadingDecisionScorer(ai, repo, entries, profiles, entries)
}

// 入库后应异步判定并落库；记录字段与画像 hash 正确。
func TestDecisionScorer_JudgesAfterEntrySave(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	decisionRepo := repository.NewEntryAIDecisionRepository(fixture.db)

	profile := &service.ReadingProfile{Learned: "想看：\n- 编程\n不想看：\n- 广告"}
	ai := &fakeDecisionAI{ready: true, score: &service.ReadingDecisionScore{
		Want: 0.8, SkipProb: 0.1, Confidence: 0.9, Model: "jev-latest",
	}}
	scorer := newDecisionScorer(ai, decisionRepo, fakeDecisionProfile{profile: profile}, fixture.entries)

	feed := fixture.seedFeed(t, "Feed", "article")
	entry := fixture.seedEntry(t, feed.ID, "hash-1", "标题", timePtr(time.Now()))

	scorer.ScoreNewEntriesAsync(ctx, feed, []model.Entry{entry})
	d := waitDecision(t, decisionRepo, entry.ID)
	require.InDelta(t, 0.8, d.Want, 1e-9)
	require.InDelta(t, 0.1, d.SkipProb, 1e-9)
	require.InDelta(t, 0.9, d.Confidence, 1e-9)
	require.Equal(t, "jev-latest", d.Model)
	require.Equal(t, service.HashReadingProfile(profile), d.ProfileHash)
}

// fail open：自动画像为空时不判定、不报错；场景未就绪时同样跳过。
func TestDecisionScorer_FailOpen(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	decisionRepo := repository.NewEntryAIDecisionRepository(fixture.db)

	// 画像空：不调用 AI。
	emptyProfile := &service.ReadingProfile{}
	ai := &fakeDecisionAI{ready: true, score: &service.ReadingDecisionScore{Want: 0.7}}
	scorer := newDecisionScorer(ai, decisionRepo, fakeDecisionProfile{profile: emptyProfile}, fixture.entries)
	feed := fixture.seedFeed(t, "Feed", "article")
	entry := fixture.seedEntry(t, feed.ID, "hash-empty", "标题", timePtr(time.Now()))
	scorer.ScoreNewEntriesAsync(ctx, feed, []model.Entry{entry})
	time.Sleep(150 * time.Millisecond)
	require.Zero(t, atomic.LoadInt32(&ai.calls), "画像为空不应调用判定")
	m, err := decisionRepo.GetByEntryIDs(ctx, []int64{entry.ID})
	require.NoError(t, err)
	require.Empty(t, m)

	// 场景未就绪：画像非空也不调用。
	ai2 := &fakeDecisionAI{ready: false, score: &service.ReadingDecisionScore{Want: 0.7}}
	scorer2 := newDecisionScorer(ai2, decisionRepo, fakeDecisionProfile{profile: &service.ReadingProfile{Learned: "想看：\n- 编程"}}, fixture.entries)
	scorer2.ScoreNewEntriesAsync(ctx, feed, []model.Entry{entry})
	time.Sleep(150 * time.Millisecond)
	require.Zero(t, atomic.LoadInt32(&ai2.calls), "场景未就绪不应调用判定")
}

// 画像过期重判：旧 hash 的条目重新判定；hash 相同的跳过。
func TestDecisionScorer_StaleProfileRejudged(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	decisionRepo := repository.NewEntryAIDecisionRepository(fixture.db)

	profile := &service.ReadingProfile{Learned: "想看：\n- 编程\n不想看：\n- 广告"}
	ai := &fakeDecisionAI{ready: true, score: &service.ReadingDecisionScore{Want: 0.6, Model: "jev"}}
	scorer := newDecisionScorer(ai, decisionRepo, fakeDecisionProfile{profile: profile}, fixture.entries)

	feed := fixture.seedFeed(t, "Feed", "article")
	e1 := fixture.seedEntry(t, feed.ID, "hash-a", "旧画像条目", timePtr(time.Now()))
	e2 := fixture.seedEntry(t, feed.ID, "hash-b", "新条目", timePtr(time.Now()))

	// e1 早先按旧画像判定。
	require.NoError(t, decisionRepo.Save(ctx, model.EntryAIDecision{
		EntryID: e1.ID, Want: 0.2, ProfileHash: "old-hash", Model: "jev",
	}))

	scorer.ScoreNewEntriesAsync(ctx, feed, []model.Entry{e1, e2})
	waitDecisionWant(t, decisionRepo, e1.ID, 0.6)
	waitDecisionWant(t, decisionRepo, e2.ID, 0.6)
}

// 手动重判：返回启动队列条数；未判定 / 过期条目被判定落库。
func TestDecisionScorer_RescoreAsync(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	decisionRepo := repository.NewEntryAIDecisionRepository(fixture.db)

	profile := &service.ReadingProfile{Learned: "想看：\n- 编程\n不想看：\n- 广告"}
	ai := &fakeDecisionAI{ready: true, score: &service.ReadingDecisionScore{Want: 0.55, Confidence: 0.8}}
	scorer := newDecisionScorer(ai, decisionRepo, fakeDecisionProfile{profile: profile}, fixture.entries)

	feed := fixture.seedFeed(t, "Feed", "article")
	e1 := fixture.seedEntry(t, feed.ID, "hash-1", "未判定", timePtr(time.Now()))
	e2 := fixture.seedEntry(t, feed.ID, "hash-2", "过期判定", timePtr(time.Now()))
	require.NoError(t, decisionRepo.Save(ctx, model.EntryAIDecision{EntryID: e2.ID, ProfileHash: "old-hash"}))

	queued := scorer.RescoreAsync(ctx, 50)
	require.Equal(t, 2, queued, "两条未判定/过期条目都应进队列")
	waitDecisionWant(t, decisionRepo, e1.ID, 0.55)
	waitDecisionWant(t, decisionRepo, e2.ID, 0.55)

	// 画像为空：fail open，返回 0、不调用 AI。
	ai2 := &fakeDecisionAI{ready: true, score: &service.ReadingDecisionScore{Want: 0.5}}
	scorer2 := newDecisionScorer(ai2, decisionRepo, fakeDecisionProfile{profile: &service.ReadingProfile{}}, fixture.entries)
	require.Zero(t, scorer2.RescoreAsync(ctx, 50))
	require.Zero(t, atomic.LoadInt32(&ai2.calls))
}

// 入库路径一：feedService.Add 拿到首批条目后应触发阅读判定。
func TestDecisionScorer_TriggersOnFeedAdd(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	decisionRepo := repository.NewEntryAIDecisionRepository(fixture.db)

	profile := &service.ReadingProfile{Learned: "想看：\n- 编程\n不想看：\n- 广告"}
	ai := &fakeDecisionAI{ready: true, score: &service.ReadingDecisionScore{Want: 0.7, Model: "jev"}}
	scorer := newDecisionScorer(ai, decisionRepo, fakeDecisionProfile{profile: profile}, fixture.entries)

	client := &http.Client{Transport: roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(sampleRSS)), Header: make(http.Header), Request: req}, nil
	})}
	feedSvc := service.NewFeedService(
		fixture.feeds, repository.NewFolderRepository(fixture.db), fixture.entries,
		nil, nil, network.NewClientFactoryForTest(client), nil, nil,
	).WithReadingDecisionScorer(scorer)

	feed, err := feedSvc.Add(ctx, "https://example.com/rss", nil, "", "article", false)
	require.NoError(t, err)

	entries, err := fixture.entries.List(ctx, repository.EntryListFilter{FeedID: &feed.ID, Limit: 10, IncludeMuted: true})
	require.NoError(t, err)
	require.Len(t, entries, 1, "sampleRSS 只有一条可入库条目")
	waitDecision(t, decisionRepo, entries[0].ID)
	require.Equal(t, int32(1), atomic.LoadInt32(&ai.calls), "Add 入库后应触发一次判定")
}

// 入库路径二：refreshService 刷新拿到新条目后应触发阅读判定。
func TestDecisionScorer_TriggersOnRefresh(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	decisionRepo := repository.NewEntryAIDecisionRepository(fixture.db)

	profile := &service.ReadingProfile{Learned: "想看：\n- 编程\n不想看：\n- 广告"}
	ai := &fakeDecisionAI{ready: true, score: &service.ReadingDecisionScore{Want: 0.65, Model: "jev"}}
	scorer := newDecisionScorer(ai, decisionRepo, fakeDecisionProfile{profile: profile}, fixture.entries)

	feed := fixture.seedFeed(t, "RefreshFeed", "article")
	client := &http.Client{Transport: roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		header := make(http.Header)
		header.Set("ETag", "etag-value")
		header.Set("Last-Modified", "Mon, 02 Jan 2006 15:04:05 GMT")
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(sampleRSS)), Header: header, Request: req}, nil
	})}
	refreshSvc := service.NewRefreshService(
		fixture.feeds, fixture.entries, nil, nil,
		network.NewClientFactoryForTest(client), nil, nil, fixture.service,
	).WithReadingDecisionScorer(scorer)

	require.NoError(t, refreshSvc.RefreshFeed(ctx, feed.ID))

	entries, err := fixture.entries.List(ctx, repository.EntryListFilter{FeedID: &feed.ID, Limit: 10, IncludeMuted: true})
	require.NoError(t, err)
	require.Len(t, entries, 1)
	waitDecision(t, decisionRepo, entries[0].ID)
	require.Equal(t, int32(1), atomic.LoadInt32(&ai.calls), "刷新入库后应触发一次判定")
}

// fakeMCPFetcher 只实现 FetchFeedItems（其余 MCPService 方法不需要被 AddMCP 调用）。
type fakeMCPFetcher struct {
	service.MCPService
	item *gofeed.Item
}

func (f *fakeMCPFetcher) FetchFeedItems(context.Context, model.Feed) (service.MCPFetchResult, error) {
	return service.MCPFetchResult{Items: []*gofeed.Item{f.item}}, nil
}

// 入库路径三：MCP 订阅 AddMCP 拿到首批条目后同样触发阅读判定。
func TestDecisionScorer_TriggersOnMCPAdd(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	decisionRepo := repository.NewEntryAIDecisionRepository(fixture.db)

	profile := &service.ReadingProfile{Learned: "想看：\n- 编程\n不想看：\n- 广告"}
	ai := &fakeDecisionAI{ready: true, score: &service.ReadingDecisionScore{Want: 0.7, Model: "jev"}}
	scorer := newDecisionScorer(ai, decisionRepo, fakeDecisionProfile{profile: profile}, fixture.entries)

	now := time.Now()
	mcp := &fakeMCPFetcher{item: &gofeed.Item{
		Title:           "MCP 条目",
		Link:            "https://example.com/mcp-1",
		Description:     "MCP 正文",
		PublishedParsed: &now,
	}}
	feedSvc := service.NewFeedService(
		fixture.feeds, repository.NewFolderRepository(fixture.db), fixture.entries,
		nil, nil, nil, nil, nil, mcp,
	).WithReadingDecisionScorer(scorer)

	feed, err := feedSvc.AddMCP(ctx, service.MCPFeedAddInput{
		ServerID: 1, Kind: "tool", ToolName: "search", FeedType: "article",
	})
	require.NoError(t, err)

	entries, err := fixture.entries.List(ctx, repository.EntryListFilter{FeedID: &feed.ID, Limit: 10, IncludeMuted: true})
	require.NoError(t, err)
	require.Len(t, entries, 1)
	waitDecision(t, decisionRepo, entries[0].ID)
	require.Equal(t, int32(1), atomic.LoadInt32(&ai.calls), "AddMCP 入库后应触发一次判定")
}
