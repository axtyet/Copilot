package service

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"

	"github.com/stretchr/testify/require"
)

func newScoredEntryTestCandidate(id, feedID int64, title string) repository.RecommendedCandidate {
	t := title
	u := "https://example.com/" + title
	return repository.RecommendedCandidate{Entry: model.Entry{ID: id, FeedID: feedID, Title: &t, URL: &u}, FeedTitle: "F"}
}

func TestScoreEntryDetailed_QualityAxis(t *testing.T) {
	svc := &recommendService{now: time.Now}
	now := time.Now()
	entry := model.Entry{ID: 1, FeedID: 2, PublishedAt: &now}
	d := model.EntryAIDecision{Want: 0.8, SkipProb: 0.2}
	base := svc.scoreEntry(entry, d, true, 0.1, now, false)

	high := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		qualityScored: true, quality: model.EntryAIQuality{Quality: 80, Category: "评测"},
	})
	require.InDelta(t, clamp01(base+0.12*0.8), high.score, 1e-9)
	require.True(t, high.qualityScored)
	require.False(t, high.shownDecay)

	ad := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		qualityScored: true, quality: model.EntryAIQuality{Quality: 80, IsAd: true},
	})
	require.InDelta(t, clamp01(base+0.12*0.8-0.10), ad.score, 1e-9)

	clickbait := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		qualityScored: true, quality: model.EntryAIQuality{Quality: 80, IsClickbait: true},
	})
	require.InDelta(t, clamp01(base+0.12*0.8-0.08), clickbait.score, 1e-9)

	low := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		qualityScored: true, quality: model.EntryAIQuality{Quality: 30},
	})
	require.LessOrEqual(t, low.score, recommendQualityFloorScore)

	lowAd := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		qualityScored: true, quality: model.EntryAIQuality{Quality: 45, IsAd: true},
	})
	require.LessOrEqual(t, lowAd.score, recommendQualityFloorScore)
}

func TestScoreEntryDetailed_ShownDecayAndDwell(t *testing.T) {
	svc := &recommendService{now: time.Now}
	now := time.Now()
	entry := model.Entry{ID: 1, FeedID: 2, PublishedAt: &now}
	d := model.EntryAIDecision{Want: 0.7, SkipProb: 0.2}

	decayed := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		signal: repository.EntrySignal{ShownCount: 3},
	})
	base := svc.scoreEntry(entry, d, true, 0.1, now, false)
	require.InDelta(t, base*0.85*0.85, decayed.score, 1e-9)
	require.True(t, decayed.shownDecay)

	// 最多衰减 3 次：shown_count=10 与 shown_count=4 相同。
	maxDecay := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		signal: repository.EntrySignal{ShownCount: 10},
	})
	require.InDelta(t, base*0.85*0.85*0.85, maxDecay.score, 1e-9)

	// 星标豁免。
	starred := entry
	starred.Starred = true
	starBase := svc.scoreEntry(starred, d, true, 0.1, now, false)
	starDecayed := svc.scoreEntryDetailed(starred, d, true, 0.1, now, false, scoredEntry{
		signal: repository.EntrySignal{ShownCount: 4},
	})
	require.InDelta(t, starBase, starDecayed.score, 1e-9)
	require.False(t, starDecayed.shownDecay)

	// 社交媒体订阅豁免曝光衰减：卡片可直接展开全文，滑过不等于不感兴趣。
	social := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		cand:   repository.RecommendedCandidate{Entry: entry, FeedType: "social"},
		signal: repository.EntrySignal{ShownCount: 10},
	})
	require.InDelta(t, base, social.score, 1e-9)
	require.False(t, social.shownDecay)

	// 高质（≥70）豁免；从未打开才衰减；打开过不衰减。
	highQuality := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		signal: repository.EntrySignal{ShownCount: 4}, qualityScored: true, quality: model.EntryAIQuality{Quality: 75},
	})
	highBase := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		qualityScored: true, quality: model.EntryAIQuality{Quality: 75},
	})
	require.InDelta(t, highBase.score, highQuality.score, 1e-9)
	require.False(t, highQuality.shownDecay)

	openedAt := now.Add(-time.Hour)
	opened := entry
	opened.OpenCount = 1
	opened.OpenedAt = &openedAt
	openedDecayed := svc.scoreEntryDetailed(opened, d, true, 0.1, now, false, scoredEntry{
		signal: repository.EntrySignal{ShownCount: 4},
	})
	require.InDelta(t, svc.scoreEntry(opened, d, true, 0.1, now, false), openedDecayed.score, 1e-9)

	// 停留达到 P75 且 ≥3s：+0.5。
	dwelled := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{dwellBoost: true})
	require.InDelta(t, base+recommendDwellBonus, dwelled.score, 1e-9)
}

// 契约 §3：手动档位（主题/订阅/作者）与标签 focus/more/less 不再参与打分；
// 只有 tag.preference=ignore 保留为硬过滤。这里断言这些字段不再改变分数。
func TestScoreEntryDetailed_ManualLevelsNoLongerScore(t *testing.T) {
	svc := &recommendService{now: time.Now}
	now := time.Now()
	entry := model.Entry{ID: 1, FeedID: 2, PublishedAt: &now}
	d := model.EntryAIDecision{Want: 0.7, SkipProb: 0.2}
	base := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{})
	variants := []scoredEntry{
		{topicLevel: "less"}, {topicLevel: "more"},
		{feedLevel: "less"}, {feedLevel: "more"},
		{authorLevel: "less"}, {authorLevel: "more"},
		{tagPref: tagPrefFocus}, {tagPref: tagPrefMore}, {tagPref: tagPrefLess},
	}
	for _, v := range variants {
		got := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, v)
		require.InDelta(t, base.score, got.score, 1e-9, "level/tagPref must not affect score: %+v", v)
	}
}

func TestBuildRecommendReasons_QualityAndSlots(t *testing.T) {
	se := scoredEntry{
		cand: newScoredEntryTestCandidate(1, 2, "标题"), hasDecision: true,
		decision:      model.EntryAIDecision{Want: 0.8, SkipProb: 0.1, Topic: "AI"},
		qualityScored: true, quality: model.EntryAIQuality{Quality: 82, Category: "评测"},
	}
	reasons := buildRecommendReasons(se, repository.FeedFeedbackStat{})
	require.NotEmpty(t, reasons)
	found := false
	for _, r := range reasons {
		if r.Type == "quality" {
			found = true
			require.Equal(t, "positive", r.Impact)
			require.Contains(t, r.Label, "82")
			require.Contains(t, r.Label, "评测")
		}
	}
	require.True(t, found)

	ad := se
	ad.quality = model.EntryAIQuality{Quality: 60, IsAd: true}
	found = false
	for _, r := range buildRecommendReasons(ad, repository.FeedFeedbackStat{}) {
		if r.Type == "quality" {
			found = true
			require.Equal(t, "negative", r.Impact)
			require.Contains(t, r.Label, "推广")
		}
	}
	require.True(t, found)

	slot := scoredEntry{cand: newScoredEntryTestCandidate(2, 2, "槽位"), slot: "exploration", basic: true}
	found = false
	for _, r := range buildRecommendReasons(slot, repository.FeedFeedbackStat{}) {
		if r.Type == "explore" {
			found = true
		}
	}
	require.True(t, found)
	require.LessOrEqual(t, len(buildRecommendReasons(se, repository.FeedFeedbackStat{})), 3)
}

func TestApplyRecommendSlots_DailyCapAndExploration(t *testing.T) {
	now := time.Now()
	prefs := defaultRecommendPreferences()
	prefs.DailySourceCap = 10
	prefs.ExplorationEnabled = false
	quality := make(map[int64]model.EntryAIQuality)
	items := make([]scoredEntry, 0, 25)
	for i := 1; i <= 24; i++ {
		feedID := int64(1)
		if i > 12 {
			feedID = 2
		}
		items = append(items, scoredEntry{
			cand: newScoredEntryTestCandidate(int64(i), feedID, "e"), score: 1.0 - float64(i)*0.01,
			interestBucket: interestBucketFamiliar,
		})
		quality[int64(i)] = model.EntryAIQuality{Quality: 80, Category: "主流"}
	}
	// 第 25 条来自第三订阅，分类小众且排最后（兴趣桶=陌生）。
	items = append(items, scoredEntry{
		cand: newScoredEntryTestCandidate(25, 3, "e"), score: 0.01, interestBucket: interestBucketUnfamiliar,
	})
	quality[25] = model.EntryAIQuality{Quality: 80, Category: "小众"}

	capped := applyRecommendSlots(items, prefs, quality, nil, nil, nil, now)
	// 每个订阅最多 10 条：feed1 留 10、feed2 留 10、feed3 留 1 → 21 条。
	require.Len(t, capped, 21)
	require.Equal(t, 10, feedCountByID(capped, 1, 0, len(capped)))
	require.Equal(t, 10, feedCountByID(capped, 2, 0, len(capped)))

	// 打开兴趣配比：每 10 条 6 熟悉 / 2 相邻 / 1 挑战 / 1 陌生；第 9 位（下标 8）给陌生桶条目。
	prefs.ExplorationEnabled = true
	explored := applyRecommendSlots(items, prefs, quality, nil, nil, nil, now)
	// 兴趣配比是移动而非复制，总条数不变。
	require.Len(t, explored, 21)
	require.Equal(t, int64(25), explored[8].cand.Entry.ID)
	require.Equal(t, "exploration", explored[8].slot)

	prefs.ExplorationEnabled = false
	noExplore := applyRecommendSlots(items, prefs, quality, nil, nil, nil, now)
	for _, item := range noExplore {
		require.NotEqual(t, "exploration", item.slot)
	}
}

func feedCountByID(items []scoredEntry, feedID int64, start, end int) int {
	count := 0
	for i := start; i < end; i++ {
		if items[i].cand.Entry.FeedID == feedID {
			count++
		}
	}
	return count
}

func TestApplyRecommendSlots_NewSourceAndRevisit(t *testing.T) {
	now := time.Now()
	prefs := defaultRecommendPreferences()
	items := make([]scoredEntry, 0, 14)
	for i := 1; i <= 13; i++ {
		items = append(items, scoredEntry{
			cand:  newScoredEntryTestCandidate(int64(i), int64(100+i), "e"),
			score: 1.0 - float64(i)*0.01, hasDecision: true,
			decision: model.EntryAIDecision{Topic: "普通"},
		})
	}
	// 第 12 条来自新订阅（feed 999），第 13 条属于回访主题。
	items[11].cand.Entry.FeedID = 999
	items[12].decision.Topic = "老爱好"
	feedCreated := map[int64]time.Time{999: now.Add(-24 * time.Hour)}
	topicStats := []repository.TopicActivityStat{{Topic: "老爱好", LastInteractionAt: timePtr(now.Add(-20 * 24 * time.Hour)), HighInteractions: 3}}
	result := applyRecommendSlots(items, prefs, nil, feedCreated, topicStats, nil, now)
	require.Equal(t, int64(12), result[0].cand.Entry.ID)
	require.Equal(t, "new_source", result[0].slot)
	// 回访槽插到前 10 的第 3 位（index 2），且不是重复条目。
	require.Equal(t, int64(13), result[2].cand.Entry.ID)
	require.Equal(t, "revisit", result[2].slot)
}

func timePtr(t time.Time) *time.Time { return &t }

func TestStabilizeRecommendOrder_SessionStability(t *testing.T) {
	svc := &recommendService{}
	now := time.Now()
	items := []scoredEntry{
		{cand: newScoredEntryTestCandidate(1, 1, "a"), score: 0.9},
		{cand: newScoredEntryTestCandidate(2, 1, "b"), score: 0.8},
	}
	first := svc.stabilizeRecommendOrder(items, "key", 30*time.Minute, now, false)
	require.Equal(t, int64(1), first[0].cand.Entry.ID)

	// 分数反转（如新增曝光信号）后，会话快照内顺序保持不变。
	changed := []scoredEntry{
		{cand: newScoredEntryTestCandidate(2, 1, "b"), score: 0.95},
		{cand: newScoredEntryTestCandidate(1, 1, "a"), score: 0.6},
	}
	stable := svc.stabilizeRecommendOrder(changed, "key", 30*time.Minute, now.Add(time.Minute), false)
	require.Equal(t, int64(1), stable[0].cand.Entry.ID)
	require.Equal(t, int64(2), stable[1].cand.Entry.ID)

	// 新进入的条目追加在末尾。
	added := append(append([]scoredEntry{}, changed...), scoredEntry{cand: newScoredEntryTestCandidate(3, 1, "c"), score: 0.99})
	withNew := svc.stabilizeRecommendOrder(added, "key", 30*time.Minute, now.Add(2*time.Minute), false)
	require.Equal(t, []int64{1, 2, 3}, []int64{withNew[0].cand.Entry.ID, withNew[1].cand.Entry.ID, withNew[2].cand.Entry.ID})

	// 显式刷新重建快照。
	refreshed := svc.stabilizeRecommendOrder(changed, "key", 30*time.Minute, now.Add(3*time.Minute), true)
	require.Equal(t, int64(2), refreshed[0].cand.Entry.ID)

	// 过期后重建。
	expired := svc.stabilizeRecommendOrder(changed, "key", 30*time.Minute, now.Add(2*time.Hour), false)
	require.Equal(t, int64(2), expired[0].cand.Entry.ID)
}

func TestRecommendPreferencesSanitize(t *testing.T) {
	clean, err := sanitizeRecommendPreferences(&RecommendPreferences{
		TopicLevels: map[string]string{"AI": "more", " 生活 ": "normal"}, FeedLevels: map[string]string{"12": "less"},
		DailySourceCap: 5, ExplorationEnabled: true, NewSourceEnabled: true, RevisitEnabled: true, SessionStableMinute: 30,
	})
	require.NoError(t, err)
	// 手动档位字段仅作兼容读写，不校验档位取值，key 做 trim 后原样保留。
	require.Equal(t, map[string]string{"AI": "more", "生活": "normal"}, clean.TopicLevels)
	require.Equal(t, map[string]string{"12": "less"}, clean.FeedLevels)
	require.Equal(t, ExplorationLevelStandard, clean.ExplorationLevel)

	_, err = sanitizeRecommendPreferences(&RecommendPreferences{DailySourceCap: 99})
	require.ErrorIs(t, err, ErrInvalid)
	_, err = sanitizeRecommendPreferences(&RecommendPreferences{SessionStableMinute: 999})
	require.ErrorIs(t, err, ErrInvalid)
}

func TestTagService_BlacklistNormalizeAutoActivateMerge(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewTagRepository(db)
	svc := NewTagService(repo)
	ctx := context.Background()

	// 泛词 / 空值 / 非法类型拒绝。
	_, err := svc.CreateTag(ctx, "新闻", "topic", "")
	require.ErrorIs(t, err, ErrInvalid)
	_, err = svc.CreateTag(ctx, "   ", "topic", "")
	require.ErrorIs(t, err, ErrInvalid)
	_, err = svc.CreateTag(ctx, "AI 编程", "bad", "")
	require.ErrorIs(t, err, ErrInvalid)

	tag, err := svc.CreateTag(ctx, "AI 编程", "topic", "人工智能与软件开发")
	require.NoError(t, err)
	require.Equal(t, "ai编程", tag.Slug)
	require.Equal(t, "candidate", tag.Status)
	_, err = svc.CreateTag(ctx, "ai-编程", "topic", "")
	require.ErrorIs(t, err, ErrInvalid)

	// 归一化命中已有标签，不新建；黑名单候选返回 nil,nil。
	normalized, err := svc.AssignCandidate(ctx, 1, " AI-编程 ", "topic", "jev", 0.9)
	require.NoError(t, err)
	require.NotNil(t, normalized)
	require.Equal(t, tag.ID, normalized.ID)
	ignored, err := svc.AssignCandidate(ctx, 1, "快讯", "topic", "jev", 0.9)
	require.NoError(t, err)
	require.Nil(t, ignored)

	// 手动建了只有 1 条关联的标签，service 不能用未存在的 entry 绑定（AttachEntryTag 检查 entries）。
	require.Equal(t, 0, normalized.RefCount)

	// 别名更新与偏好校验。
	pref := "focus"
	updated, err := svc.UpdateTag(ctx, tag.ID, TagPatch{Preference: &pref, Aliases: []string{"AI 开发", " ", "news"}})
	require.NoError(t, err)
	require.Equal(t, "focus", updated.Preference)
	require.Equal(t, []string{"ai开发"}, updated.Aliases)
	bad := "whatever"
	_, err = svc.UpdateTag(ctx, tag.ID, TagPatch{Preference: &bad})
	require.ErrorIs(t, err, ErrInvalid)

	// 合并：源归档并保留 merged_into，目标继承源名称/别名。
	target, err := svc.CreateTag(ctx, "大模型", "topic", "")
	require.NoError(t, err)
	require.NoError(t, svc.MergeTags(ctx, tag.ID, target.ID))
	mergedTarget, err := repo.GetTag(ctx, target.ID)
	require.NoError(t, err)
	require.Contains(t, mergedTarget.Aliases, "ai编程")
	require.True(t, GenericTagKeyPresent(mergedTarget.Aliases, "ai编程"))
	source, err := repo.GetTag(ctx, tag.ID)
	require.NoError(t, err)
	require.Equal(t, "archived", source.Status)
	require.NotNil(t, source.MergedInto)
	require.Equal(t, target.ID, *source.MergedInto)

	// 归档标签再次作为候选：沿 merged_into 落到目标。
	redirected, err := svc.AssignCandidate(ctx, 1, "AI 编程", "topic", "jev", 0.9)
	require.NoError(t, err)
	require.NotNil(t, redirected)
	require.Equal(t, target.ID, redirected.ID)
}

func GenericTagKeyPresent(values []string, key string) bool {
	for _, v := range values {
		if v == key {
			return true
		}
	}
	return false
}

func TestScoreEntryDetailed_LowQualityFloorHoldsAfterBoosts(t *testing.T) {
	svc := &recommendService{now: time.Now}
	now := time.Now()
	entry := model.Entry{ID: 1, FeedID: 2, PublishedAt: &now}
	d := model.EntryAIDecision{Want: 0.9, SkipProb: 0.1}
	// 低质条目叠满停留奖励后仍必须被硬底压在 0.35（审查 P1-1）。
	out := svc.scoreEntryDetailed(entry, d, true, 0.1, now, false, scoredEntry{
		qualityScored: true,
		quality:       model.EntryAIQuality{Quality: 20},
		dwellBoost:    true,
	})
	require.LessOrEqual(t, out.score, recommendQualityFloorScore+1e-9)
}

type fakeErrorRecommendSignals struct{}

func (fakeErrorRecommendSignals) GetEntrySignals(context.Context, []int64) (map[int64]repository.EntrySignal, error) {
	return nil, errors.New("signals down")
}
func (fakeErrorRecommendSignals) DwellSampleStats(context.Context) (int, float64, error) {
	return 0, 0, errors.New("dwell down")
}
func (fakeErrorRecommendSignals) FeedCreatedAts(context.Context, []int64) (map[int64]time.Time, error) {
	return nil, errors.New("feed created down")
}
func (fakeErrorRecommendSignals) TopicActivityStats(context.Context) ([]repository.TopicActivityStat, error) {
	return nil, errors.New("topic stats down")
}
func (fakeErrorRecommendSignals) DislikedQualityCategories(context.Context) (map[string]bool, error) {
	return nil, errors.New("disliked cats down")
}

// 三条辅助信号查询失败时必须 fail-open：推荐列表照常返回，不因增强项 500（复核 P2-3）。
func TestListRecommended_AuxSignalsFailOpen(t *testing.T) {
	now := time.Now()
	cand := newScoredEntryTestCandidate(101, 7, "aux-fail-open")
	cand.Entry.PublishedAt = &now
	entries := &fakeRecommendEntries{
		candidates: []repository.RecommendedCandidate{cand},
		stats:      map[int64]repository.FeedFeedbackStat{},
	}
	base := NewRecommendService(entries, &fakeRecommendDecisions{byID: map[int64]model.EntryAIDecision{}}, &fakeProfileSource{profile: &ReadingProfile{}})
	svc := base.(*recommendService)
	svc.now = func() time.Time { return now }
	svc.recSignals = fakeErrorRecommendSignals{}

	result, err := svc.ListRecommended(context.Background(), 10, 0, RecommendQuery{UnreadOnly: true})
	require.NoError(t, err)
	require.Len(t, result.Entries, 1)
	require.Equal(t, int64(101), result.Entries[0].ID)
}

func TestTagService_RenameRecalculatesSlugAndKeepsOldAlias(t *testing.T) {
	db := testutil.NewTestDB(t)
	svc := NewTagService(repository.NewTagRepository(db))
	ctx := context.Background()
	tag, err := svc.CreateTag(ctx, "旧名字", "topic", "")
	require.NoError(t, err)
	require.Equal(t, "旧名字", tag.Slug)

	newName := "新 名 字"
	renamed, err := svc.UpdateTag(ctx, tag.ID, TagPatch{Name: &newName})
	require.NoError(t, err)
	require.Equal(t, "新名字", renamed.Slug)
	require.Contains(t, renamed.Aliases, "旧名字")

	other, err := svc.CreateTag(ctx, "别的标签", "topic", "")
	require.NoError(t, err)
	_, err = svc.UpdateTag(ctx, other.ID, TagPatch{Name: &newName})
	require.ErrorIs(t, err, ErrInvalid)
}
