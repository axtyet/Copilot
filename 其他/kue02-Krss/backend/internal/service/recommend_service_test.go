package service

import (
	"context"
	"database/sql"
	"math"
	"strings"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"

	"github.com/stretchr/testify/require"
)

type fakeRecommendEntries struct {
	candidates       []repository.RecommendedCandidate
	allEntries       []repository.RecommendedCandidate
	foldedCandidates []repository.RecommendedCandidate
	stats            map[int64]repository.FeedFeedbackStat
	folderFeedIDs    map[int64][]int64
	// scopedCandidates / scopedAllEntries 非 nil 时模拟「SQL 下推后再 LIMIT」的返回值，
	// 与全站列表（前 500 条）不同；nil 时从全站列表按范围过滤，保持既有用例语义。
	scopedCandidates []repository.RecommendedCandidate
	scopedAllEntries []repository.RecommendedCandidate
	scopedCalls      int
	lastFoldedSince  time.Time
	lastFoldedLimit  int
	foldedCalls      int
}

func (f *fakeRecommendEntries) ListFeedIDsByFolderSubtree(_ context.Context, folderID int64) ([]int64, error) {
	return f.folderFeedIDs[folderID], nil
}

func (f *fakeRecommendEntries) ListRecommendedCandidates(_ context.Context, _ time.Time, _ int) ([]repository.RecommendedCandidate, error) {
	return f.candidates, nil
}

func (f *fakeRecommendEntries) ListRecommendedAll(_ context.Context, _ time.Time, _ int) ([]repository.RecommendedCandidate, error) {
	return f.allEntries, nil
}

func filterFakeRecommended(candidates []repository.RecommendedCandidate, feedID, folderID *int64, folderFeedIDs map[int64][]int64) []repository.RecommendedCandidate {
	if feedID == nil && folderID == nil {
		return candidates
	}
	var allowed map[int64]bool
	if folderID != nil {
		allowed = make(map[int64]bool)
		for _, id := range folderFeedIDs[*folderID] {
			allowed[id] = true
		}
	}
	out := make([]repository.RecommendedCandidate, 0, len(candidates))
	for _, cand := range candidates {
		if feedID != nil && cand.Entry.FeedID != *feedID {
			continue
		}
		if allowed != nil && !allowed[cand.Entry.FeedID] {
			continue
		}
		out = append(out, cand)
	}
	return out
}

func (f *fakeRecommendEntries) ListRecommendedCandidatesScoped(_ context.Context, _ time.Time, _ int, feedID, folderID *int64) ([]repository.RecommendedCandidate, error) {
	f.scopedCalls++
	if f.scopedCandidates != nil {
		return f.scopedCandidates, nil
	}
	return filterFakeRecommended(f.candidates, feedID, folderID, f.folderFeedIDs), nil
}

func (f *fakeRecommendEntries) ListRecommendedAllScoped(_ context.Context, _ time.Time, _ int, feedID, folderID *int64) ([]repository.RecommendedCandidate, error) {
	f.scopedCalls++
	if f.scopedAllEntries != nil {
		return f.scopedAllEntries, nil
	}
	return filterFakeRecommended(f.allEntries, feedID, folderID, f.folderFeedIDs), nil
}

func (f *fakeRecommendEntries) ListRecommendedFoldedCandidates(_ context.Context, since time.Time, limit int) ([]repository.RecommendedCandidate, error) {
	f.lastFoldedSince = since
	f.lastFoldedLimit = limit
	f.foldedCalls++
	return f.foldedCandidates, nil
}

func (f *fakeRecommendEntries) FeedFeedbackStats(_ context.Context, _ time.Time) (map[int64]repository.FeedFeedbackStat, error) {
	return f.stats, nil
}

func (f *fakeRecommendEntries) GetByID(_ context.Context, _ int64) (model.Entry, error) {
	return model.Entry{}, sql.ErrNoRows
}

type fakeRecommendDecisions struct {
	byID map[int64]model.EntryAIDecision
}

func (f *fakeRecommendDecisions) GetByEntryIDs(_ context.Context, _ []int64) (map[int64]model.EntryAIDecision, error) {
	return f.byID, nil
}

type fakeProfileSource struct {
	profile *ReadingProfile
}

func (f *fakeProfileSource) GetReadingProfile(_ context.Context) (*ReadingProfile, error) {
	return f.profile, nil
}

func testRecommendEntry(id, feedID int64, published time.Time, starred bool) model.Entry {
	title := "标题"
	url := "https://example.com/" + string(rune('a'+id%26))
	e := model.Entry{ID: id, FeedID: feedID, Title: &title, URL: &url, PublishedAt: &published, Starred: starred}
	return e
}

func TestSourceScore(t *testing.T) {
	// 全正反馈 → 正分；全负反馈 → 负分。
	positive := repository.FeedFeedbackStat{Starred: 3, ReadCompleted: 2, Muted: 0, Folded: 0, NotInterested: 0}
	require.Greater(t, sourceScore(positive), 0.0)

	negative := repository.FeedFeedbackStat{Starred: 0, ReadCompleted: 0, Muted: 2, Folded: 1, NotInterested: 2}
	require.Less(t, sourceScore(negative), 0.0)

	// 无信号 → clearFactor=0，来源分为 0。
	require.Zero(t, sourceScore(repository.FeedFeedbackStat{}))

	// 精确数值锁定：tanh(raw/20)*0.18*clamp(clear/10,0,1)。
	require.InDelta(t, math.Tanh(26.0/20.0)*0.18*0.5, sourceScore(positive), 1e-12)
	// 显式「不感兴趣」不再进入来源分（由强负覆盖统一处理），剩余静音/折叠：raw -3.5*2-1.5=-8.5、clear 3。
	require.InDelta(t, math.Tanh(-8.5/20.0)*0.18*0.3, sourceScore(negative), 1e-12)
	// clear_signals 封顶 10：10 个星标与 20 个星标同样按 1.0 系数。
	require.InDelta(t, math.Tanh(60.0/20.0)*0.18, sourceScore(repository.FeedFeedbackStat{Starred: 10}), 1e-12)
	require.InDelta(t, math.Tanh(120.0/20.0)*0.18, sourceScore(repository.FeedFeedbackStat{Starred: 20}), 1e-12)

	// 感兴趣：raw +4、clear +1（2 条感兴趣 → raw 8，clear 2）。
	require.InDelta(t, math.Tanh(8.0/20.0)*0.18*0.2, sourceScore(repository.FeedFeedbackStat{Interested: 2}), 1e-12)
	// 「多看这类」与感兴趣同权 +4，并计入 clear 置信度（按篇去重由 SQL 保证）。
	require.InDelta(t, math.Tanh(8.0/20.0)*0.18*0.2, sourceScore(repository.FeedFeedbackStat{MoreLike: 2}), 1e-12)

	// open 弱信号增强：没有明确反馈时置信度 0.25，raw 每打开 1 条 +1.5；
	// open-only 理论上限 0.18×0.25=0.045 < 0.05，仍不足以单独形成来源理由。
	openOnly := sourceScore(repository.FeedFeedbackStat{Opened: 4})
	require.InDelta(t, math.Tanh(6.0/20.0)*0.18*0.25, openOnly, 1e-12)
	require.Greater(t, openOnly, 0.0)
	require.Less(t, openOnly, 0.05, "open-only 不足以单独形成来源理由")
	require.InDelta(t, math.Tanh(-3.5/20.0)*0.18*0.1, sourceScore(repository.FeedFeedbackStat{Muted: 1}), 1e-12, "只有负向明确反馈时不走 open-only 分支")
	// 有明确反馈时 open 只加 raw，不改变 clearFactor：raw = 星标 6 + 2×1.5 = 9。
	require.InDelta(t, math.Tanh(9.0/20.0)*0.18*0.1, sourceScore(repository.FeedFeedbackStat{Starred: 1, Opened: 2}), 1e-12)

	// 取消星标立即撤销来源分加分：starred 1 → 0，来源分回落到无信号的 0，无历史残留。
	starred := repository.FeedFeedbackStat{Starred: 1}
	unstarred := repository.FeedFeedbackStat{}
	require.Greater(t, sourceScore(starred), sourceScore(unstarred))
	require.Zero(t, sourceScore(unstarred))
}

func TestScoreEntry_Judged(t *testing.T) {
	now := time.Now()
	svc := &recommendService{now: func() time.Time { return now }}
	entry := testRecommendEntry(1, 1, now.Add(-2*time.Hour), false)

	// 高 want、低 skip → 高得分。
	high := svc.scoreEntry(entry, model.EntryAIDecision{Want: 0.9, SkipProb: 0.1}, true, 0.1, now, false)
	require.Greater(t, high, 0.5)

	// skip_prob 恰在门槛 0.62：neg 为 0；0.8 才产生负向折减。
	at := svc.scoreEntry(entry, model.EntryAIDecision{Want: 0.9, SkipProb: 0.62}, true, 0.1, now, false)
	above := svc.scoreEntry(entry, model.EntryAIDecision{Want: 0.9, SkipProb: 0.8}, true, 0.1, now, false)
	require.Greater(t, at, above)

	// 无判定：走无判定公式 0.55*exp(-age/36)+source+state。
	none := svc.scoreEntry(entry, model.EntryAIDecision{}, false, 0.1, now, false)
	age := now.Sub(publishedAt(entry)).Hours()
	expected := recommendNoJudgmentFreshness*math.Exp(-age/recommendFreshnessDecayHours) + 0.1
	require.InDelta(t, expected, none, 1e-9)

	// clamp：极端正值压到 1，极端负值压到 0。
	require.Equal(t, 1.0, svc.scoreEntry(entry, model.EntryAIDecision{Want: 1, SkipProb: 0}, true, 10, now, false))
	require.Equal(t, 0.0, svc.scoreEntry(entry, model.EntryAIDecision{Want: 0, SkipProb: 1}, true, -10, now, false))
}

func TestScoreEntry_BasicWhenProfileEmpty(t *testing.T) {
	now := time.Now()
	svc := &recommendService{now: func() time.Time { return now }}
	entry := testRecommendEntry(1, 1, now.Add(-2*time.Hour), false)
	// 画像为空强制基础公式：即使有判定也不取 interest/neg。
	basic := svc.scoreEntry(entry, model.EntryAIDecision{Want: 0.9, SkipProb: 0.9}, true, 0.1, now, true)
	age := now.Sub(publishedAt(entry)).Hours()
	expected := recommendNoJudgmentFreshness*math.Exp(-age/recommendFreshnessDecayHours) + 0.1
	require.InDelta(t, expected, basic, 1e-9)
}

func TestDiversifyRecommend_PerTopicLimit(t *testing.T) {
	now := time.Now()
	items := make([]scoredEntry, 0, 6)
	for i := 1; i <= 6; i++ {
		entry := testRecommendEntry(int64(i), int64(100+i), now.Add(-time.Hour), false)
		topic := "编程"
		if i == 6 {
			topic = "设计"
		}
		items = append(items, scoredEntry{
			cand:        repository.RecommendedCandidate{Entry: entry, FeedTitle: "不同订阅"},
			hasDecision: true,
			decision:    model.EntryAIDecision{Want: 0.9, SkipProb: 0.1, Topic: topic},
			score:       float64(10 - i),
		})
	}
	out := diversifyRecommend(items)
	require.Len(t, out, 6)
	// 前 20 名内同一主题最多 4 条：第 5 条（编程）顺延，第 6 条（设计）仍在原位，待定条目追加在末尾。
	got := make([]int64, len(out))
	for i, se := range out {
		got[i] = se.cand.Entry.ID
	}
	require.Equal(t, []int64{1, 2, 3, 4, 6, 5}, got)
}

func TestDiversifyRecommend_PerFeedLimit(t *testing.T) {
	now := time.Now()
	items := make([]scoredEntry, 0, 6)
	for i := 1; i <= 6; i++ {
		entry := testRecommendEntry(int64(i), 100, now.Add(-time.Hour), false)
		items = append(items, scoredEntry{cand: repository.RecommendedCandidate{Entry: entry, FeedTitle: "同订阅"}, score: float64(10 - i)})
	}
	out := diversifyRecommend(items)
	require.Len(t, out, 6)
	// 前 20 名窗口内同订阅最多 5 条：前 5 名在前，第 6 条顺延到末尾。
	require.Equal(t, int64(1), out[0].cand.Entry.ID)
	require.Equal(t, int64(5), out[4].cand.Entry.ID)
	require.Equal(t, int64(6), out[5].cand.Entry.ID)
}

func TestBuildRecommendReasons(t *testing.T) {
	now := time.Now()
	stat := repository.FeedFeedbackStat{Starred: 3}

	// 有判定 + 有主题 + 正向来源 + 新鲜 + 星标过：interest 优先，最终 ≤3。
	se := scoredEntry{
		cand:        repository.RecommendedCandidate{Entry: testRecommendEntry(1, 1, now.Add(-1*time.Hour), false), FeedTitle: "科技周刊"},
		hasDecision: true,
		decision:    model.EntryAIDecision{Want: 0.8, SkipProb: 0.1, Topic: "机器学习"},
		source:      0.1,
	}
	reasons := buildRecommendReasons(se, stat)
	require.LessOrEqual(t, len(reasons), 3)
	require.Equal(t, "interest", reasons[0].Type)
	require.Equal(t, "符合画像「机器学习」", reasons[0].Label)
	require.Equal(t, "positive", reasons[0].Impact)

	// 负向 skip → 独立 type 的负向理由，不会与正向 interest 互相去重吞掉。
	se.decision = model.EntryAIDecision{Want: 0.2, SkipProb: 0.8}
	reasons = buildRecommendReasons(se, repository.FeedFeedbackStat{})
	require.Equal(t, "interest_negative", reasons[0].Type)
	require.Equal(t, "命中画像「不想看」· 已降权", reasons[0].Label)
	require.Equal(t, "negative", reasons[0].Impact)

	// 同时 want≥0.5 且 skip≥0.62：正负两条都在；有 source 理由时 feedback 不补位。
	seBoth := scoredEntry{
		cand:        repository.RecommendedCandidate{Entry: testRecommendEntry(5, 5, now.Add(-1*time.Hour), false), FeedTitle: "双面"},
		hasDecision: true,
		decision:    model.EntryAIDecision{Want: 0.8, SkipProb: 0.8},
		source:      0.1,
	}
	reasons = buildRecommendReasons(seBoth, repository.FeedFeedbackStat{Starred: 9})
	require.Contains(t, reasonTypes(reasons), "interest")
	require.Contains(t, reasonTypes(reasons), "interest_negative")
	require.NotContains(t, reasonTypes(reasons), "feedback", "已有 source 理由时 feedback 不占名额")

	// 无 source 理由时 feedback 补位。
	seNoSource := scoredEntry{
		cand:        repository.RecommendedCandidate{Entry: testRecommendEntry(6, 6, now.Add(-1*time.Hour), false), FeedTitle: "补位"},
		hasDecision: true,
		decision:    model.EntryAIDecision{Want: 0.8, SkipProb: 0.1},
		source:      0.01,
	}
	reasons = buildRecommendReasons(seNoSource, repository.FeedFeedbackStat{Starred: 4})
	require.Contains(t, reasonTypes(reasons), "feedback")

	// 无判定 + 20h 前：不再输出 freshness /「N 小时前」时间 chip，只保留 fallback。
	seNone := scoredEntry{cand: repository.RecommendedCandidate{Entry: testRecommendEntry(2, 2, now.Add(-20*time.Hour), false), FeedTitle: "B"}, source: 0}
	reasons = buildRecommendReasons(seNone, repository.FeedFeedbackStat{})
	require.NotContains(t, reasonTypes(reasons), "freshness")
	require.Len(t, reasons, 1)
	require.Equal(t, "fallback", reasons[0].Type)
	require.Equal(t, "还没判定 · 按新鲜度与订阅分排序", reasons[0].Label)

	// 无判定 + 1h 前：来源分 ≥0.05 给正向 source 理由，同样不出现时间理由。
	seFresh := scoredEntry{cand: repository.RecommendedCandidate{Entry: testRecommendEntry(3, 3, now.Add(-1*time.Hour), false), FeedTitle: "周刊C"}, source: 0.06}
	reasons = buildRecommendReasons(seFresh, repository.FeedFeedbackStat{})
	require.Contains(t, reasonTypes(reasons), "source")
	require.NotContains(t, reasonTypes(reasons), "freshness")
	require.Len(t, reasons, 2)
	require.Equal(t, "source", reasons[0].Type)
	require.Equal(t, "fallback", reasons[1].Type)
	require.Contains(t, reasons[0].Label, "周刊C")
	for _, r := range reasons {
		require.NotContains(t, r.Type, "freshness")
		require.NotContains(t, r.Label, "小时前")
		require.NotContains(t, r.Label, "刚发布")
	}

	// 来源分 ≤ -0.05：negative source 理由。
	seNeg := scoredEntry{cand: repository.RecommendedCandidate{Entry: testRecommendEntry(4, 4, now.Add(-5*time.Hour), false), FeedTitle: "号D"}, source: -0.06}
	reasons = buildRecommendReasons(seNeg, repository.FeedFeedbackStat{})
	require.Contains(t, reasonTypes(reasons), "source")
	require.Equal(t, "negative", reasons[0].Impact)

	// hasDecision=true 但 want<0.5、skip<0.62、source 中性且无星标：不能为空，补「已判定中性」兜底。
	neutralDecision := scoredEntry{
		cand:        repository.RecommendedCandidate{Entry: testRecommendEntry(7, 7, now.Add(-3*time.Hour), false), FeedTitle: "中性订阅"},
		hasDecision: true,
		decision:    model.EntryAIDecision{Want: 0.3, SkipProb: 0.2},
		source:      0.01,
	}
	reasons = buildRecommendReasons(neutralDecision, repository.FeedFeedbackStat{})
	require.Len(t, reasons, 1)
	require.Equal(t, "fallback", reasons[0].Type)
	require.Equal(t, "已判定 · 综合画像、新鲜度与订阅分排序", reasons[0].Label)
	require.NotEmpty(t, reasons[0].Label)

	// 过期判定：fallback 明确提示旧判定过期，不输出时间 chip。
	staleDecision := scoredEntry{
		cand:          repository.RecommendedCandidate{Entry: testRecommendEntry(8, 8, now.Add(-3*time.Hour), false), FeedTitle: "旧判定"},
		staleDecision: true,
		source:        0,
	}
	reasons = buildRecommendReasons(staleDecision, repository.FeedFeedbackStat{})
	require.NotEmpty(t, reasons)
	require.Equal(t, "fallback", reasons[0].Type)
	require.Contains(t, reasons[0].Label, "旧判定已过期")

	// 画像为空 / 基础排序：即便有判定也不输出 interest，固定有基础排序兜底；来源正向时并存。
	basicDecision := scoredEntry{
		cand:        repository.RecommendedCandidate{Entry: testRecommendEntry(9, 9, now.Add(-3*time.Hour), false), FeedTitle: "学习中"},
		hasDecision: true,
		basic:       true,
		decision:    model.EntryAIDecision{Want: 0.9, SkipProb: 0.1, Topic: "编程"},
		source:      0.1,
	}
	reasons = buildRecommendReasons(basicDecision, repository.FeedFeedbackStat{})
	require.NotContains(t, reasonTypes(reasons), "interest")
	require.Contains(t, reasonTypes(reasons), "source")
	require.Contains(t, reasonTypes(reasons), "fallback")
	require.Equal(t, "画像学习中 · 按新鲜度与订阅分排序", reasons[len(reasons)-1].Label)

	// 空 feed 标题与 want≥0.5 无 topic 也有非空文案。
	noTopic := scoredEntry{
		cand:        repository.RecommendedCandidate{Entry: testRecommendEntry(10, 10, now.Add(-3*time.Hour), false), FeedTitle: "  "},
		hasDecision: true,
		decision:    model.EntryAIDecision{Want: 0.8, SkipProb: 0.1},
		source:      0.1,
	}
	reasons = buildRecommendReasons(noTopic, repository.FeedFeedbackStat{})
	require.Equal(t, "interest", reasons[0].Type)
	require.NotEmpty(t, reasons[0].Label)
	for _, r := range reasons {
		require.NotEmpty(t, r.Label)
		require.NotContains(t, r.Label, "小时前")
		require.NotContains(t, r.Label, "刚发布")
	}
}

func reasonTypes(reasons []RecommendReason) []string {
	out := make([]string, len(reasons))
	for i, r := range reasons {
		out[i] = r.Type
	}
	return out
}

func TestListRecommended_Integration(t *testing.T) {
	now := time.Now()
	entries := []repository.RecommendedCandidate{
		{Entry: testRecommendEntry(1, 1, now.Add(-1*time.Hour), false), FeedTitle: "A"},
		{Entry: testRecommendEntry(2, 2, now.Add(-5*time.Hour), true), FeedTitle: "B"},
		{Entry: testRecommendEntry(3, 3, now.Add(-20*time.Hour), false), FeedTitle: "C"},
	}
	entries[0].Entry.Starred = false
	entries[1].Entry.Starred = true

	profile := &ReadingProfile{Learned: "想看：\n- 编程\n不想看：\n- 广告"}
	svc := NewRecommendService(
		&fakeRecommendEntries{candidates: entries, stats: map[int64]repository.FeedFeedbackStat{}},
		&fakeRecommendDecisions{byID: map[int64]model.EntryAIDecision{
			1: {Want: 0.8, SkipProb: 0.1, Topic: "编程", ProfileHash: HashReadingProfile(profile)},
		}},
		&fakeProfileSource{profile: profile},
	)
	result, err := svc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	require.Len(t, result.Entries, 3)
	require.Equal(t, 3, result.Total)
	require.Equal(t, 1, result.Decided)
	require.False(t, result.ProfileEmpty)
	require.False(t, result.Basic)
	require.NotEmpty(t, result.Reasons[1])

	// 画像自动重学后 hash 变了：旧判定视为过期，不计入 Decided、也不再用于理由。
	staleSvc := NewRecommendService(
		&fakeRecommendEntries{candidates: entries, stats: map[int64]repository.FeedFeedbackStat{}},
		&fakeRecommendDecisions{byID: map[int64]model.EntryAIDecision{
			1: {Want: 0.8, SkipProb: 0.1, Topic: "编程", ProfileHash: "old-hash"},
		}},
		&fakeProfileSource{profile: profile},
	)
	staleResult, err := staleSvc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	require.Equal(t, 0, staleResult.Decided, "过期 hash 的判定不算当前已判")
	for _, entry := range staleResult.Entries {
		reasons := staleResult.Reasons[entry.ID]
		require.NotEmpty(t, reasons, "stale 条目也必须有理由: %d", entry.ID)
		for _, r := range reasons {
			require.NotEmpty(t, r.Label)
			require.NotContains(t, r.Label, "小时前")
		}
	}
	staleReasons := staleResult.Reasons[staleResult.Entries[0].ID]
	if staleReasons[0].Type == "fallback" {
		require.Contains(t, staleReasons[0].Label, "旧判定已过期")
	}

	// 分页：offset 截断。
	result, err = svc.ListRecommended(context.Background(), 1, 1, RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	require.Len(t, result.Entries, 1)
	require.Equal(t, 3, result.Total)

	// 画像为空 → profileEmpty/basic=true。
	emptySvc := NewRecommendService(
		&fakeRecommendEntries{candidates: entries, stats: map[int64]repository.FeedFeedbackStat{}},
		&fakeRecommendDecisions{byID: map[int64]model.EntryAIDecision{}},
		&fakeProfileSource{profile: &ReadingProfile{}},
	)
	result, err = emptySvc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	require.True(t, result.ProfileEmpty)
	require.True(t, result.Basic)

	count, err := emptySvc.CountRecommended(context.Background(), RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	require.Equal(t, 3, count.Total)
}

func TestListRecommended_EveryEntryHasReason(t *testing.T) {
	now := time.Now()
	entries := make([]repository.RecommendedCandidate, 0, 8)
	for i := 1; i <= 8; i++ {
		entries = append(entries, repository.RecommendedCandidate{
			Entry:     testRecommendEntry(int64(i), int64(i), now.Add(-time.Duration(i)*time.Hour), false),
			FeedTitle: "订阅" + string(rune('A'+i)),
		})
	}
	profile := &ReadingProfile{Learned: "想看：\n- 编程"}
	hash := HashReadingProfile(profile)
	decisions := map[int64]model.EntryAIDecision{
		1: {Want: 0.9, SkipProb: 0.1, Topic: "编程", ProfileHash: hash},
		2: {Want: 0.8, SkipProb: 0.1, ProfileHash: hash},
		3: {Want: 0.2, SkipProb: 0.8, ProfileHash: hash},
		4: {Want: 0.3, SkipProb: 0.2, ProfileHash: hash},                    // 判定中性
		5: {Want: 0.9, SkipProb: 0.1, Topic: "编程", ProfileHash: "old-hash"}, // 过期判定
		// 6/7/8 无判定
	}
	stats := map[int64]repository.FeedFeedbackStat{}
	checkAll := func(t *testing.T, result *RecommendResult) {
		t.Helper()
		require.NotEmpty(t, result.Entries)
		allowedTypes := map[string]bool{"interest": true, "interest_negative": true, "source": true, "feedback": true, "fallback": true}
		for _, entry := range result.Entries {
			reasons := result.Reasons[entry.ID]
			require.NotEmpty(t, reasons, "条目 %d 必须有至少 1 条理由", entry.ID)
			require.LessOrEqual(t, len(reasons), 3)
			for _, r := range reasons {
				require.True(t, allowedTypes[r.Type], "未知理由类型: %s", r.Type)
				require.NotEmpty(t, strings.TrimSpace(r.Label), "理由 label 不能为空")
				require.NotContains(t, r.Label, "小时前")
				require.NotContains(t, r.Label, "刚发布")
				require.Contains(t, []string{"positive", "negative", "neutral"}, r.Impact)
			}
		}
	}

	svc := NewRecommendService(
		&fakeRecommendEntries{candidates: entries, stats: stats},
		&fakeRecommendDecisions{byID: decisions},
		&fakeProfileSource{profile: profile},
	)
	result, err := svc.ListRecommended(context.Background(), 20, 0, RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	checkAll(t, result)
	// 中性判定条目走「已判定中性」兜底。
	require.Equal(t, "fallback", result.Reasons[4][0].Type)
	require.Contains(t, result.Reasons[4][0].Label, "已判定")
	// 过期判定条目走「旧判定过期」兜底。
	require.Equal(t, "fallback", result.Reasons[5][0].Type)
	require.Contains(t, result.Reasons[5][0].Label, "旧判定已过期")
	// 无判定条目走未判定兜底。
	require.Equal(t, "fallback", result.Reasons[6][0].Type)
	require.Contains(t, result.Reasons[6][0].Label, "还没判定")

	// 画像为空 / 基础排序：全部条目仍有 ≥1 条理由，且不出现 interest。
	emptySvc := NewRecommendService(
		&fakeRecommendEntries{candidates: entries, stats: stats},
		&fakeRecommendDecisions{byID: decisions},
		&fakeProfileSource{profile: &ReadingProfile{}},
	)
	emptyResult, err := emptySvc.ListRecommended(context.Background(), 20, 0, RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	checkAll(t, emptyResult)
	for _, entry := range emptyResult.Entries {
		for _, r := range emptyResult.Reasons[entry.ID] {
			require.NotEqual(t, "interest", r.Type, "基础排序不应输出判定命中理由")
			require.NotEqual(t, "interest_negative", r.Type)
		}
	}
	require.Contains(t, emptyResult.Reasons[emptyResult.Entries[0].ID][len(emptyResult.Reasons[emptyResult.Entries[0].ID])-1].Label, "画像学习中")

	// 全部（unreadOnly=false）同样保证每条都有理由。
	allEntries := make([]repository.RecommendedCandidate, 0, len(entries))
	for _, c := range entries {
		e := c.Entry
		e.Read = true
		allEntries = append(allEntries, repository.RecommendedCandidate{Entry: e, FeedTitle: c.FeedTitle})
	}
	allSvc := NewRecommendService(
		&fakeRecommendEntries{candidates: entries, allEntries: allEntries, stats: stats},
		&fakeRecommendDecisions{byID: decisions},
		&fakeProfileSource{profile: profile},
	)
	allResult, err := allSvc.ListRecommended(context.Background(), 20, 0, RecommendQuery{UnreadOnly: false})
	require.NoError(t, err)
	checkAll(t, allResult)
}

func TestListRecommended_UnreadOnlyToggle(t *testing.T) {
	now := time.Now()
	unread := []repository.RecommendedCandidate{
		{Entry: testRecommendEntry(1, 1, now.Add(-1*time.Hour), false), FeedTitle: "A"},
		{Entry: testRecommendEntry(2, 2, now.Add(-2*time.Hour), false), FeedTitle: "B"},
	}
	readEntry := func(id int64) model.Entry {
		e := testRecommendEntry(id, id, now.Add(-3*time.Hour), false)
		e.Read = true
		return e
	}
	notInterested := readEntry(11)
	notInterested.NotInterested = true
	interested := readEntry(12)
	interested.Interested = true
	allEntries := []repository.RecommendedCandidate{
		{Entry: unread[0].Entry, FeedTitle: "A"},
		{Entry: unread[1].Entry, FeedTitle: "B"},
		{Entry: readEntry(10), FeedTitle: "R1"},
		{Entry: notInterested, FeedTitle: "R2"},
		{Entry: interested, FeedTitle: "R3"},
	}
	profile := &ReadingProfile{Learned: "想看：\n- 编程"}
	decision := model.EntryAIDecision{Want: 0.9, SkipProb: 0.1, ProfileHash: HashReadingProfile(profile)}
	svc := NewRecommendService(
		&fakeRecommendEntries{candidates: unread, allEntries: allEntries, stats: map[int64]repository.FeedFeedbackStat{}},
		&fakeRecommendDecisions{byID: map[int64]model.EntryAIDecision{1: decision, 10: decision, 11: decision, 2: {Want: 0.1, ProfileHash: "old"}}},
		&fakeProfileSource{profile: profile},
	)

	// unreadOnly=true：未读候选，CandidateTotal 与 Total 都是候选数，Decided 只统计候选内有效判定。
	unreadResult, err := svc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	require.Len(t, unreadResult.Entries, 2)
	require.Equal(t, 2, unreadResult.Total)
	require.Equal(t, 2, unreadResult.CandidateTotal)
	require.Equal(t, 1, unreadResult.Decided)

	// unreadOnly=false（全部）：7 天窗内未读+已读全部条目（含 notInterested / interested），按同一推荐分排。
	allResult, err := svc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: false})
	require.NoError(t, err)
	require.Len(t, allResult.Entries, 5)
	require.Equal(t, 5, allResult.Total)
	require.Equal(t, 2, allResult.CandidateTotal, "CandidateTotal 仍是未读候选数")
	require.Equal(t, 3, allResult.Decided, "全部列表内 3 条 hash 有效")
	seen := map[int64]bool{}
	for _, e := range allResult.Entries {
		require.False(t, seen[e.ID], "条目不应重复: %d", e.ID)
		seen[e.ID] = true
	}
	require.True(t, seen[11], "不感兴趣只是标记，仍应出现在全部列表")
	require.True(t, seen[12], "感兴趣只是标记，仍应出现在全部列表")

	// count 与列表同口径。
	cnt, err := svc.CountRecommended(context.Background(), RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	require.Equal(t, 2, cnt.Total)
	cnt, err = svc.CountRecommended(context.Background(), RecommendQuery{UnreadOnly: false})
	require.NoError(t, err)
	require.Equal(t, 5, cnt.Total)
}

// TestListRecommendedFolded 推荐折叠页脚：与推荐候选同 7 天窗、limit 500 上限取数，分页与 Count 同口径。
func TestListRecommendedFolded(t *testing.T) {
	fixedNow := time.Date(2026, 12, 24, 10, 30, 0, 0, time.UTC)
	entries := []repository.RecommendedCandidate{
		{Entry: testRecommendEntry(1, 1, fixedNow.Add(-1*time.Hour), false), FeedTitle: "A"},
		{Entry: testRecommendEntry(2, 2, fixedNow.Add(-2*time.Hour), false), FeedTitle: "B"},
		{Entry: testRecommendEntry(3, 3, fixedNow.Add(-3*time.Hour), false), FeedTitle: "C"},
	}
	entries[0].Entry.Folded = true
	entries[0].Entry.Read = true
	entries[1].Entry.Folded = true
	entries[1].Entry.Read = true
	entries[2].Entry.Folded = true
	entries[2].Entry.Read = true
	fake := &fakeRecommendEntries{foldedCandidates: entries, stats: map[int64]repository.FeedFeedbackStat{}}
	svc := NewRecommendService(fake, &fakeRecommendDecisions{byID: map[int64]model.EntryAIDecision{}}, &fakeProfileSource{profile: &ReadingProfile{}})
	svc.(*recommendService).now = func() time.Time { return fixedNow }

	// 第一页 + 分页 offset；Total 恒为同口径总数。
	result, err := svc.ListRecommendedFolded(context.Background(), 2, 0)
	require.NoError(t, err)
	require.Equal(t, 3, result.Total)
	require.Len(t, result.Entries, 2)
	require.Equal(t, int64(1), result.Entries[0].ID)
	require.Equal(t, int64(2), result.Entries[1].ID)
	require.Equal(t, fixedNow.Add(-7*24*time.Hour), fake.lastFoldedSince, "7 天窗动态计算应与推荐候选一致")
	require.Equal(t, 500, fake.lastFoldedLimit, "候选上限沿用推荐上限 500")
	require.True(t, result.Entries[0].Folded, "folded 且 read=1 的条目应保留")
	require.True(t, result.Entries[0].Read)

	result, err = svc.ListRecommendedFolded(context.Background(), 2, 2)
	require.NoError(t, err)
	require.Equal(t, 3, result.Total)
	require.Len(t, result.Entries, 1)
	require.Equal(t, int64(3), result.Entries[0].ID)

	// 超出 offset 返回空列表但总数不变。
	result, err = svc.ListRecommendedFolded(context.Background(), 10, 10)
	require.NoError(t, err)
	require.Equal(t, 3, result.Total)
	require.Empty(t, result.Entries)

	// Count 与列表同口径。
	count, err := svc.CountRecommendedFolded(context.Background())
	require.NoError(t, err)
	require.Equal(t, result.Total, count)
	require.Equal(t, 3, count)
}

// TestRecommendFilter_PushdownBeforeLimit 全站前 500 条被其它订阅占满时，选中订阅仍应通过 SQL 下推拿到自己的候选与计数。
func TestRecommendFilter_PushdownBeforeLimit(t *testing.T) {
	now := time.Now()
	global := make([]repository.RecommendedCandidate, 0, 500)
	for i := 0; i < 500; i++ {
		global = append(global, repository.RecommendedCandidate{
			Entry:     testRecommendEntry(int64(i+1), 1, now.Add(-time.Duration(i)*time.Minute), false),
			FeedTitle: "A",
		})
	}
	feedID := int64(9)
	scoped := []repository.RecommendedCandidate{
		{Entry: testRecommendEntry(1001, feedID, now.Add(-5*time.Hour), false), FeedTitle: "Target"},
		{Entry: testRecommendEntry(1002, feedID, now.Add(-6*time.Hour), false), FeedTitle: "Target"},
	}
	fake := &fakeRecommendEntries{
		candidates:       global,
		allEntries:       global,
		scopedCandidates: scoped,
		scopedAllEntries: scoped,
		stats:            map[int64]repository.FeedFeedbackStat{},
	}
	svc := NewRecommendService(
		fake,
		&fakeRecommendDecisions{byID: map[int64]model.EntryAIDecision{}},
		&fakeProfileSource{profile: &ReadingProfile{}},
	).(*recommendService)

	res, err := svc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: true, FeedID: &feedID})
	require.NoError(t, err)
	require.Equal(t, 2, res.Total, "目标订阅候选不应因全站 LIMIT 500 被截掉")
	require.Equal(t, 2, res.CandidateTotal)
	for _, e := range res.Entries {
		require.Equal(t, feedID, e.FeedID)
	}
	require.GreaterOrEqual(t, fake.scopedCalls, 1, "选中订阅应走 SQL 下推取候选")

	all, err := svc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: false, FeedID: &feedID})
	require.NoError(t, err)
	require.Equal(t, 2, all.Total)

	counts, err := svc.CountRecommended(context.Background(), RecommendQuery{UnreadOnly: true, FeedID: &feedID})
	require.NoError(t, err)
	require.Equal(t, 2, counts.Total, "计数也应走同一范围下推口径")
	require.GreaterOrEqual(t, fake.scopedCalls, 3)
}

// TestRecommendFilter_FeedAndFolder 推荐视图第一栏选中订阅/文件夹时，候选与计数按范围过滤；
// FeedCounts 始终给出未叠加选择的全量参与订阅条数（第一栏只列参与推荐的订阅）。
func TestRecommendFilter_FeedAndFolder(t *testing.T) {
	now := time.Now()
	candidates := []repository.RecommendedCandidate{
		{Entry: testRecommendEntry(1, 1, now.Add(-1*time.Hour), false), FeedTitle: "A"},
		{Entry: testRecommendEntry(2, 2, now.Add(-2*time.Hour), false), FeedTitle: "B"},
		{Entry: testRecommendEntry(3, 1, now.Add(-3*time.Hour), false), FeedTitle: "A"},
		{Entry: testRecommendEntry(4, 3, now.Add(-4*time.Hour), false), FeedTitle: "C"},
	}
	svc := NewRecommendService(
		&fakeRecommendEntries{
			candidates:    candidates,
			allEntries:    candidates,
			stats:         map[int64]repository.FeedFeedbackStat{},
			folderFeedIDs: map[int64][]int64{7: {1, 2}},
		},
		&fakeRecommendDecisions{byID: map[int64]model.EntryAIDecision{}},
		&fakeProfileSource{profile: &ReadingProfile{}},
	).(*recommendService)

	// 不筛：全部 4 条 + 各订阅条数。
	counts, err := svc.CountRecommended(context.Background(), RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	require.Equal(t, 4, counts.Total)
	require.Equal(t, map[int64]int{1: 2, 2: 1, 3: 1}, counts.FeedCounts)

	// 选中订阅 1：列表/计数都只剩订阅 1，FeedCounts 仍是全量。
	feedID := int64(1)
	filtered, err := svc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: true, FeedID: &feedID})
	require.NoError(t, err)
	require.Equal(t, 2, filtered.Total)
	require.Equal(t, 2, filtered.CandidateTotal)
	for _, e := range filtered.Entries {
		require.Equal(t, feedID, e.FeedID)
	}
	counts, err = svc.CountRecommended(context.Background(), RecommendQuery{UnreadOnly: true, FeedID: &feedID})
	require.NoError(t, err)
	require.Equal(t, 2, counts.Total)
	require.Equal(t, map[int64]int{1: 2, 2: 1, 3: 1}, counts.FeedCounts)

	// 选中文件夹 7（子树订阅 {1,2}）：只剩订阅 1/2 的 3 条。
	folderID := int64(7)
	folderList, err := svc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: true, FolderID: &folderID})
	require.NoError(t, err)
	require.Equal(t, 3, folderList.Total)
	for _, e := range folderList.Entries {
		require.NotEqual(t, int64(3), e.FeedID)
	}
	folderCounts, err := svc.CountRecommended(context.Background(), RecommendQuery{UnreadOnly: false, FolderID: &folderID})
	require.NoError(t, err)
	require.Equal(t, 3, folderCounts.Total)

	// 全部档（unreadOnly=false）同样过滤。
	allFeed, err := svc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: false, FeedID: &feedID})
	require.NoError(t, err)
	require.Equal(t, 2, allFeed.Total)
}
