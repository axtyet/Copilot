package service_test

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// guardAI 可配置的 AI 替身：能切换 intent 是否走 Jev（TypeSafe），并记录调用次数。
type guardAI struct {
	mu            sync.Mutex
	calls         int
	jev           bool
	intentMatched bool
	completeReply string
	err           error
}

func (g *guardAI) Complete(context.Context, string, string) (string, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.calls++
	if g.err != nil {
		return "", g.err
	}
	if g.completeReply != "" {
		return g.completeReply, nil
	}
	return "YES", nil
}

func (g *guardAI) ModelName(context.Context) string { return "guard-model" }

func (g *guardAI) JudgeIntent(context.Context, string, string, string) (bool, float64, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.calls++
	if g.err != nil {
		return false, 0, g.err
	}
	return g.intentMatched, 0.9, nil
}

func (g *guardAI) IntentUsesJev(context.Context) bool { return g.jev }

func (g *guardAI) Calls() int {
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.calls
}

type guardFixture struct {
	db      *sql.DB
	service service.FilterService
	entries repository.EntryRepository
	filters repository.FilterRepository
}

func newGuardFixture(t *testing.T, ai service.AICompleter) *guardFixture {
	t.Helper()
	return newGuardFixtureWithPlugins(t, ai, nil)
}

func newGuardFixtureWithPlugins(t *testing.T, ai service.AICompleter, registry *plugin.Registry) *guardFixture {
	t.Helper()
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	folderRepo := repository.NewFolderRepository(db)
	filterRepo := repository.NewFilterRepository(db)
	deps := service.FilterServiceDeps{
		Filters: filterRepo,
		Entries: entryRepo,
		Feeds:   feedRepo,
		Folders: folderRepo,
	}
	if ai != nil {
		deps.AI = ai
	}
	if registry != nil {
		deps.Plugins = registry
	}
	return &guardFixture{db: db, service: service.NewFilterService(deps), entries: entryRepo, filters: filterRepo}
}

func (f *guardFixture) seedFeed(t *testing.T, title string) model.Feed {
	t.Helper()
	return f.seedFeedType(t, title, "article")
}

func (f *guardFixture) seedFeedType(t *testing.T, title, contentType string) model.Feed {
	t.Helper()
	feed := model.Feed{Title: title, URL: "https://example.com/" + title + ".xml", Type: contentType}
	feed.ID = testutil.SeedFeed(t, f.db, feed)
	return feed
}

func (f *guardFixture) seedEntry(t *testing.T, feedID int64, hash, title, content string) model.Entry {
	t.Helper()
	now := time.Now()
	entry := model.Entry{
		FeedID:      feedID,
		Hash:        hash,
		Title:       &title,
		URL:         strPtr("https://example.com/" + hash),
		Content:     &content,
		PublishedAt: &now,
	}
	entry.ID = testutil.SeedEntry(t, f.db, entry)
	return entry
}

func (f *guardFixture) create(t *testing.T, params service.FilterWriteParams) model.Filter {
	t.Helper()
	created, err := f.service.Create(context.Background(), params)
	require.NoError(t, err)
	return created
}

func (f *guardFixture) reloadFilter(t *testing.T, id int64) model.Filter {
	t.Helper()
	filter, err := f.filters.GetByID(context.Background(), id)
	require.NoError(t, err)
	return filter
}

func (f *guardFixture) reloadEntry(t *testing.T, id int64) model.Entry {
	t.Helper()
	entry, err := f.entries.GetByID(context.Background(), id)
	require.NoError(t, err)
	return entry
}

func intentRule(name, value string) service.FilterWriteParams {
	return service.FilterWriteParams{
		Name:      name,
		ScopeType: model.FilterScopeAll,
		Conditions: []model.FilterCondition{{
			Field:    model.FilterFieldIntent,
			Operator: model.FilterOpMatches,
			Value:    value,
		}},
		Actions: model.FilterActions{Mute: true},
	}
}

// Jev 路径的 intent 不再套 400 字门槛：~150 字短正文也能判定、命中并静音。
func TestFilterGuard_JevIntentJudgesShortEntry(t *testing.T) {
	ai := &guardAI{jev: true, intentMatched: true}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "短讯源")
	shortBody := "寒潮今晚来袭，多地气温骤降 8℃，气象台发布大风蓝色预警，请市民注意防寒保暖，减少夜间外出。" +
		"预计明晨最低气温将降至零下，山区有道路结冰风险。"
	require.Less(t, len([]rune(shortBody)), 400)
	entry := fixture.seedEntry(t, feed.ID, "hash-short-intent", "寒潮预警", shortBody)

	rule := fixture.create(t, intentRule("短正文天气意图", "天气预警、寒潮降温相关内容"))

	applied, err := fixture.service.ApplyToEntries(ctx, feed, []model.Entry{entry})
	require.NoError(t, err)
	require.Equal(t, 1, applied, "Jev 路径短正文应能判定并命中")
	require.Equal(t, 1, ai.Calls())
	require.True(t, fixture.reloadEntry(t, entry.ID).Muted)
	require.Nil(t, fixture.reloadFilter(t, rule.ID).LastError)
}

// 普通聊天模型回退路径仍保留 400 字护栏（不花钱、原因可查）。
func TestFilterGuard_ChatIntentKeeps400CharThreshold(t *testing.T) {
	ai := &guardAI{jev: false, intentMatched: true}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "短讯源")
	short := fixture.seedEntry(t, feed.ID, "hash-chat-short", "寒潮预警", "寒潮今晚来袭，气温骤降 8℃，注意防寒。")
	long := fixture.seedEntry(t, feed.ID, "hash-chat-long", "寒潮深度分析", longText(400))

	rule := fixture.create(t, intentRule("聊天回退意图", "天气预警、寒潮降温相关内容"))

	applied, err := fixture.service.ApplyToEntries(ctx, feed, []model.Entry{short, long})
	require.NoError(t, err)
	require.Equal(t, 1, applied, "短正文不判，长正文正常判定命中")
	require.Equal(t, 1, ai.Calls())
	require.False(t, fixture.reloadEntry(t, short.ID).Muted)
	require.True(t, fixture.reloadEntry(t, long.ID).Muted)
	require.NotNil(t, fixture.reloadFilter(t, rule.ID).LastError)
	require.Contains(t, *fixture.reloadFilter(t, rule.ID).LastError, "1 条正文短于 400 字")
}

// Jev 路径只剩「标题与正文都为空」这一条跳过条件，原因单独写清楚，不能笼统说短于 400 字。
func TestFilterGuard_JevIntentSkipsEmptyTitleAndBodyWithOwnReason(t *testing.T) {
	ai := &guardAI{jev: true, intentMatched: true}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "空内容源")
	entry := fixture.seedEntry(t, feed.ID, "hash-empty-intent", "", "<p> </p>")

	rule := fixture.create(t, intentRule("空正文意图", "天气预警"))

	applied, err := fixture.service.ApplyToEntries(ctx, feed, []model.Entry{entry})
	require.NoError(t, err)
	require.Equal(t, 0, applied)
	require.Equal(t, 0, ai.Calls(), "标题与正文都为空不该发起调用")
	lastErr := fixture.reloadFilter(t, rule.ID).LastError
	require.NotNil(t, lastErr)
	require.Contains(t, *lastErr, "1 条标题与正文都为空")
	require.NotContains(t, *lastErr, "正文短于")
}

// Jev 路径额度放宽到单次 100 次：105 条短正文每次只问 100 次，剩下的写明达到上限（Jev 额度）。
func TestFilterGuard_JevIntentBudgetIs100PerRun(t *testing.T) {
	ai := &guardAI{jev: true, intentMatched: true}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "批量源")
	entries := make([]model.Entry, 0, 105)
	for i := 0; i < 105; i++ {
		entries = append(entries, fixture.seedEntry(t, feed.ID, "hash-batch-"+strconvItoa(i), "寒潮预警", "寒潮今晚来袭，气温骤降 8℃，注意防寒保暖。"))
	}

	rule := fixture.create(t, intentRule("Jev 额度", "天气预警"))

	applied, err := fixture.service.ApplyToEntries(ctx, feed, entries)
	require.NoError(t, err)
	require.Equal(t, 100, applied)
	require.Equal(t, 100, ai.Calls(), "Jev 单次额度应为 100")
	lastErr := fixture.reloadFilter(t, rule.ID).LastError
	require.NotNil(t, lastErr)
	require.Contains(t, *lastErr, "5 条达到本次 AI 判定上限")
	require.Contains(t, *lastErr, "单次 100 次 / 10 分钟 1000 次")
	require.NotContains(t, *lastErr, "正文短于")
}

func strconvItoa(n int) string {
	if n == 0 {
		return "0"
	}
	digits := ""
	for n > 0 {
		digits = string(rune('0'+n%10)) + digits
		n /= 10
	}
	return digits
}

// 聊天模型路径（ai_relevance）额度保持单次 5 次，且不混进 Jev 额度文案。
func TestFilterGuard_ChatRelevanceBudgetStays5PerRun(t *testing.T) {
	ai := &guardAI{jev: true, completeReply: "YES"}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "批量源")
	entries := make([]model.Entry, 0, 7)
	for i := 0; i < 7; i++ {
		entries = append(entries, fixture.seedEntry(t, feed.ID, "hash-rel-"+strconvItoa(i), "长文", longText(400)))
	}
	rule := fixture.create(t, service.FilterWriteParams{
		Name:      "相关性额度",
		ScopeType: model.FilterScopeAll,
		Conditions: []model.FilterCondition{{
			Field:    model.FilterFieldAIRelevance,
			Operator: model.FilterOpIsRelevant,
			Value:    "AI 编程",
		}},
		Actions: model.FilterActions{Star: true},
	})

	applied, err := fixture.service.ApplyToEntries(ctx, feed, entries)
	require.NoError(t, err)
	require.Equal(t, 5, applied)
	require.Equal(t, 5, ai.Calls())
	lastErr := fixture.reloadFilter(t, rule.ID).LastError
	require.NotNil(t, lastErr)
	require.Contains(t, *lastErr, "2 条达到本次 AI 判定上限")
	require.Contains(t, *lastErr, "单次 5 次 / 10 分钟 60 次")
	require.NotContains(t, *lastErr, "Jev")
}

// 调用失败不能算成「达到额度上限」：last_error 只写失败原因。
func TestFilterGuard_CallFailureNotCountedAsLimit(t *testing.T) {
	ai := &guardAI{err: errors.New("boom")}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "失败源")
	entry := fixture.seedEntry(t, feed.ID, "hash-fail", "长文", longText(400))
	rule := fixture.create(t, service.FilterWriteParams{
		Name:      "调用失败",
		ScopeType: model.FilterScopeAll,
		Conditions: []model.FilterCondition{{
			Field:    model.FilterFieldAIRelevance,
			Operator: model.FilterOpIsRelevant,
			Value:    "AI 编程",
		}},
		Actions: model.FilterActions{Star: true},
	})

	applied, err := fixture.service.ApplyToEntries(ctx, feed, []model.Entry{entry})
	require.NoError(t, err)
	require.Equal(t, 0, applied)
	lastErr := fixture.reloadFilter(t, rule.ID).LastError
	require.NotNil(t, lastErr)
	require.Contains(t, *lastErr, "AI 判定调用失败")
	require.NotContains(t, *lastErr, "达到本次 AI 判定上限")
}

// 预览会真发起 AI 判定（Jev 廉价路径），新判结果写进判定缓存；同条件再点一次直接吃缓存、不再调模型。
func TestFilterGuard_PreviewJudgesAndCaches(t *testing.T) {
	ai := &guardAI{jev: true}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "预览源")
	entry := fixture.seedEntry(t, feed.ID, "hash-preview", "寒潮预警", "寒潮今晚来袭，气温骤降 8℃，注意防寒保暖。")
	params := service.FilterWriteParams{
		Kind:      model.FilterKindRule,
		ScopeType: model.FilterScopeAll,
		Conditions: []model.FilterCondition{{
			Field:    model.FilterFieldIntent,
			Operator: model.FilterOpMatches,
			Value:    "天气预警",
		}},
		Actions: model.FilterActions{Mute: true},
	}

	first, err := fixture.service.Preview(ctx, params, 50)
	require.NoError(t, err)
	require.Equal(t, 1, ai.Calls(), "预览应真发起判定")
	require.Equal(t, 1, first.AISampleTotal)
	require.Equal(t, 1, first.AIJudged)
	require.Equal(t, 1, first.AINew)
	require.Equal(t, 0, first.AICached)
	require.Equal(t, 0, first.AIUnjudged)
	require.Empty(t, first.AISkipReasons)

	// 不写条目状态、不写命中记录：预览只落 AI 判定缓存
	reloaded := fixture.reloadEntry(t, entry.ID)
	require.False(t, reloaded.Muted)
	require.False(t, reloaded.Read)
	var matchCount int
	require.NoError(t, fixture.db.QueryRow(`SELECT COUNT(*) FROM filter_matches`).Scan(&matchCount))
	require.Equal(t, 0, matchCount)

	// 再点一次预览：命中缓存，不再调模型
	second, err := fixture.service.Preview(ctx, params, 50)
	require.NoError(t, err)
	require.Equal(t, 1, ai.Calls(), "已判结果应走缓存")
	require.Equal(t, 1, second.AISampleTotal)
	require.Equal(t, 1, second.AIJudged)
	require.Equal(t, 0, second.AINew)
	require.Equal(t, 1, second.AICached)
	require.Equal(t, 0, second.AIUnjudged)
}

// 预览固定取前 previewAIJudgeMaxCalls(40) 条样本：其余按「超出本次预览样本上限」分项报出来；
// 同条件再点预览全部命中缓存、不再调模型。
func TestFilterGuard_PreviewSampleCap(t *testing.T) {
	ai := &guardAI{jev: true}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "预览上限源")
	for i := 0; i < 45; i++ {
		fixture.seedEntry(t, feed.ID, "hash-cap-"+string(rune('a'+i%26))+string(rune('a'+i/26)), "寒潮预警", "寒潮今晚来袭，注意保暖。")
	}

	preview, err := fixture.service.Preview(ctx, service.FilterWriteParams{
		Kind:      model.FilterKindRule,
		ScopeType: model.FilterScopeAll,
		Conditions: []model.FilterCondition{{
			Field:    model.FilterFieldIntent,
			Operator: model.FilterOpMatches,
			Value:    "天气预警",
		}},
		Actions: model.FilterActions{Mute: true},
	}, 50)
	require.NoError(t, err)
	require.Equal(t, 40, ai.Calls(), "一次预览最多新判 40 条样本")
	require.Equal(t, 45, preview.AISampleTotal)
	require.Equal(t, 40, preview.AIJudged)
	require.Equal(t, 40, preview.AINew)
	require.Equal(t, 0, preview.AICached)
	require.Equal(t, 5, preview.AIUnjudged)
	require.NotEmpty(t, preview.AISkipReasons)
	require.Contains(t, strings.Join(preview.AISkipReasons, "；"), "超出本次预览样本上限")
	require.Contains(t, strings.Join(preview.AISkipReasons, "；"), "前 40 条")

	second, err := fixture.service.Preview(ctx, service.FilterWriteParams{
		Kind:      model.FilterKindRule,
		ScopeType: model.FilterScopeAll,
		Conditions: []model.FilterCondition{{
			Field:    model.FilterFieldIntent,
			Operator: model.FilterOpMatches,
			Value:    "天气预警",
		}},
		Actions: model.FilterActions{Mute: true},
	}, 50)
	require.NoError(t, err)
	require.Equal(t, 40, ai.Calls(), "同条件再点预览不应再调模型")
	require.Equal(t, 40, second.AIJudged)
	require.Equal(t, 0, second.AINew)
	require.Equal(t, 40, second.AICached)
	require.Equal(t, 5, second.AIUnjudged)
}

// —— 内容类型视图范围（scope_type=view） ——
//
// 范围 → 视图 = 视图切换器里的内容类型视图（文章/图片/通知/社交媒体/视频/播客，以及可映射到内容类型的
// 插件声明式视图），不是保存的筛选视图/智能文件夹。判定语义 = 订阅内容类型属于所选视图类型。

func viewScopeParams(view string, ruleConditions []model.FilterCondition, actions model.FilterActions) service.FilterWriteParams {
	return service.FilterWriteParams{
		Name:       "内容类型视图规则",
		ScopeType:  model.FilterScopeView,
		ScopeView:  view,
		Conditions: ruleConditions,
		Actions:    actions,
	}
}

type guardViewPlugin struct {
	meta  plugin.Meta
	views []plugin.View
}

func (p guardViewPlugin) Meta() plugin.Meta                          { return p.meta }
func (p guardViewPlugin) Actions() []plugin.Action                   { return nil }
func (p guardViewPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p guardViewPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p guardViewPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p guardViewPlugin) Views() []plugin.View                       { return p.views }

func newGuardViewPluginRegistry(t *testing.T) *plugin.Registry {
	t.Helper()
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(guardViewPlugin{
		meta: plugin.Meta{ID: "alpha", Name: "Alpha", Builtin: true},
		views: []plugin.View{
			{ID: "picks", Label: "精选", Kind: plugin.ViewKindDeclarative, Query: &plugin.ViewQuery{Types: []string{"article", "video"}}},
			{ID: "empty", Label: "空类型", Kind: plugin.ViewKindDeclarative, Query: &plugin.ViewQuery{}},
			{ID: "custom", Label: "自定义", Kind: plugin.ViewKindCustom},
		},
	}))
	return registry
}

// 内容类型视图范围校验：内置内容类型合法；旧「保存筛选视图 id」/ 未知类型 / 无法映射的插件视图拒绝；
// 保存筛选视图自身也可以用内容类型范围（不是嵌套）。
func TestFilterScopeView_Validation(t *testing.T) {
	fixture := newGuardFixtureWithPlugins(t, nil, newGuardViewPluginRegistry(t))
	ctx := context.Background()

	// 内置内容类型：article 合法，落 scope_view 且清空旧 scopeId/scopeIds
	rule := fixture.create(t, service.FilterWriteParams{
		Name:       "文章规则",
		ScopeType:  model.FilterScopeView,
		ScopeView:  "article",
		ScopeID:    int64Ptr(123),
		ScopeIDs:   []int64{456},
		Conditions: []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "寒潮"}},
		Actions:    model.FilterActions{Mute: true},
	})
	require.Equal(t, model.FilterScopeView, rule.ScopeType)
	require.Equal(t, "article", rule.ScopeView)
	require.Nil(t, rule.ScopeID, "内容类型视图不再写 scope_id")
	require.Empty(t, rule.ScopeIDs)

	// 插件声明式视图映射到 article/video：合法
	pluginRule := fixture.create(t, viewScopeParams("plugin:alpha:picks", []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "x"}}, model.FilterActions{Mute: true}))
	require.Equal(t, "plugin:alpha:picks", pluginRule.ScopeView)

	// 保存筛选视图自身也可以用内容类型范围
	savedView := fixture.create(t, service.FilterWriteParams{
		Name:       "文章视图",
		Kind:       model.FilterKindView,
		ScopeType:  model.FilterScopeView,
		ScopeView:  "article",
		Conditions: []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "天气"}},
	})
	require.Equal(t, "article", savedView.ScopeView)

	// 旧语义（scopeId 指向保存的视图 id）不再合法
	oldViewID := int64(999999)
	_, err := fixture.service.Create(ctx, service.FilterWriteParams{
		Name:       "旧按视图规则",
		ScopeType:  model.FilterScopeView,
		ScopeID:    &oldViewID,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "x"}},
		Actions:    model.FilterActions{Mute: true},
	})
	require.ErrorIs(t, err, service.ErrInvalidFilter)

	// 未知内容类型 / 空值 / 无法映射的插件视图（custom / 空 types / 不存在）都拒绝
	for _, bad := range []string{"", "weather", "plugin:alpha:custom", "plugin:alpha:empty", "plugin:alpha:missing", "plugin:other:picks"} {
		_, err := fixture.service.Create(ctx, viewScopeParams(bad, []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "x"}}, model.FilterActions{Mute: true}))
		require.ErrorIs(t, err, service.ErrInvalidFilter, "value=%q", bad)
	}

	// 更新切回全部：清空 scope_view
	updated, err := fixture.service.Update(ctx, rule.ID, service.FilterWriteParams{
		Name:       "文章规则",
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "寒潮"}},
		Actions:    model.FilterActions{Mute: true},
	})
	require.NoError(t, err)
	require.Empty(t, updated.ScopeView)

	// ValidateFilterParamsBody 只查语法：内置/plugin key 通过，空/未知拒绝
	require.NoError(t, service.ValidateFilterParamsBody(viewScopeParams("article", []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "x"}}, model.FilterActions{Mute: true})))
	require.NoError(t, service.ValidateFilterParamsBody(viewScopeParams("plugin:alpha:picks", []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "x"}}, model.FilterActions{Mute: true})))
	require.ErrorIs(t, service.ValidateFilterParamsBody(viewScopeParams("", []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "x"}}, model.FilterActions{Mute: true})), service.ErrInvalidFilter)
	require.ErrorIs(t, service.ValidateFilterParamsBody(viewScopeParams("weather", []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "x"}}, model.FilterActions{Mute: true})), service.ErrInvalidFilter)
}

// 内容类型视图范围在预览 / 回溯 / 入库三处口径一致：只作用于所选内容类型的订阅条目，不按保存筛选视图条件收窄。
func TestFilterScopeView_MatchesInPreviewHistoryAndIntake(t *testing.T) {
	fixture := newGuardFixture(t, nil)
	ctx := context.Background()
	feedArticle := fixture.seedFeedType(t, "文章源", "article")
	feedPicture := fixture.seedFeedType(t, "图片源", "picture")

	hitHistory := fixture.seedEntry(t, feedArticle.ID, "h-hit-view", "寒潮天气预警", "寒潮来袭，注意保暖。")
	missHistory := fixture.seedEntry(t, feedArticle.ID, "h-miss-view", "读书笔记", "今天读完一本书。")
	pictureHistory := fixture.seedEntry(t, feedPicture.ID, "h-picture", "寒潮天气预警", "寒潮来袭，注意保暖。")

	rule := fixture.create(t, viewScopeParams("article", []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "寒潮"}}, model.FilterActions{Mute: true}))

	// 订阅内容类型命中判定
	require.True(t, service.ScopeMatches(rule, feedArticle))
	require.False(t, service.ScopeMatches(rule, feedPicture))

	// 预览：只扫文章源两条，命中 1 条
	preview, err := fixture.service.Preview(ctx, viewScopeParams("article", rule.Conditions, rule.Actions), 50)
	require.NoError(t, err)
	require.Equal(t, 2, preview.Scanned)
	require.Equal(t, 1, preview.MatchedCount)

	// 预览非法内容类型：ErrInvalidFilter
	_, err = fixture.service.Preview(ctx, viewScopeParams("weather", rule.Conditions, rule.Actions), 50)
	require.ErrorIs(t, err, service.ErrInvalidFilter)

	// 回溯：只扫文章源两条，只静音命中的那条
	scanned, applied, err := fixture.service.ApplyToHistory(ctx, rule.ID, 50)
	require.NoError(t, err)
	require.Equal(t, 2, scanned)
	require.Equal(t, 1, applied)
	require.True(t, fixture.reloadEntry(t, hitHistory.ID).Muted)
	require.False(t, fixture.reloadEntry(t, missHistory.ID).Muted)
	require.False(t, fixture.reloadEntry(t, pictureHistory.ID).Muted)

	// 入库：文章源新条目命中；图片源同标题不命中
	intakeHit := fixture.seedEntry(t, feedArticle.ID, "h-intake-hit", "寒潮天气提醒", "寒潮天气提醒。")
	intakeEntry, err := fixture.entries.GetByID(ctx, intakeHit.ID)
	require.NoError(t, err)
	appliedIntake, err := fixture.service.ApplyToEntries(ctx, feedArticle, []model.Entry{intakeEntry})
	require.NoError(t, err)
	require.Equal(t, 1, appliedIntake)
	require.True(t, fixture.reloadEntry(t, intakeHit.ID).Muted)

	intakePicture := fixture.seedEntry(t, feedPicture.ID, "h-intake-picture", "寒潮天气提醒", "寒潮天气提醒。")
	intakePictureEntry, err := fixture.entries.GetByID(ctx, intakePicture.ID)
	require.NoError(t, err)
	appliedPicture, err := fixture.service.ApplyToEntries(ctx, feedPicture, []model.Entry{intakePictureEntry})
	require.NoError(t, err)
	require.Equal(t, 0, appliedPicture)
	require.False(t, fixture.reloadEntry(t, intakePicture.ID).Muted)
}

// 插件声明式视图映射到多个内容类型：预览/回溯按 query.types 的并集判定；停用或无法映射的插件视图不接受。
func TestFilterScopeView_PluginViewMapping(t *testing.T) {
	registry := newGuardViewPluginRegistry(t)
	fixture := newGuardFixtureWithPlugins(t, nil, registry)
	ctx := context.Background()
	feedArticle := fixture.seedFeedType(t, "文章源", "article")
	feedVideo := fixture.seedFeedType(t, "视频源", "video")
	feedPicture := fixture.seedFeedType(t, "图片源", "picture")
	articleHit := fixture.seedEntry(t, feedArticle.ID, "h-plugin-article", "寒潮预警", "寒潮来袭。")
	videoHit := fixture.seedEntry(t, feedVideo.ID, "h-plugin-video", "寒潮预警", "寒潮来袭。")
	pictureHit := fixture.seedEntry(t, feedPicture.ID, "h-plugin-picture", "寒潮预警", "寒潮来袭。")

	rule := fixture.create(t, viewScopeParams("plugin:alpha:picks", []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "寒潮"}}, model.FilterActions{Mute: true}))
	scanned, applied, err := fixture.service.ApplyToHistory(ctx, rule.ID, 50)
	require.NoError(t, err)
	require.Equal(t, 2, scanned, "只扫 article + video")
	require.Equal(t, 2, applied)
	require.True(t, fixture.reloadEntry(t, articleHit.ID).Muted)
	require.True(t, fixture.reloadEntry(t, videoHit.ID).Muted)
	require.False(t, fixture.reloadEntry(t, pictureHit.ID).Muted)

	preview, err := fixture.service.Preview(ctx, viewScopeParams("plugin:alpha:picks", rule.Conditions, rule.Actions), 50)
	require.NoError(t, err)
	require.Equal(t, 2, preview.Scanned)
	require.Equal(t, 2, preview.MatchedCount)
}

// —— 预览手动选择条目 ——

// 手动选条目预览：只评测所选条目、逐条返回命中/未命中与命中条件/动作、AI 真判并缓存、不写库。
func TestFilterGuard_PreviewSelectedEntries(t *testing.T) {
	ai := &guardAI{jev: true, intentMatched: true}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "手动预览源")
	hit := fixture.seedEntry(t, feed.ID, "h-manual-hit", "寒潮预警", "寒潮今晚来袭，注意保暖。")
	miss := fixture.seedEntry(t, feed.ID, "h-manual-miss", "读书笔记", "今天读完一本书。")

	params := viewScopeParams("article", []model.FilterCondition{
		{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "寒潮"},
		{Field: model.FilterFieldIntent, Operator: model.FilterOpMatches, Value: "天气预警", Logic: "and"},
	}, model.FilterActions{Mute: true})
	params.EntryIDs = []int64{hit.ID, miss.ID}

	first, err := fixture.service.Preview(ctx, params, 200)
	require.NoError(t, err)
	require.Equal(t, 2, first.Scanned)
	require.Equal(t, 1, first.MatchedCount)
	require.Len(t, first.Results, 2, "逐条返回所选条目")
	require.Equal(t, hit.ID, first.Results[0].ID)
	require.True(t, first.Results[0].Matched)
	require.True(t, first.Results[0].InScope)
	require.True(t, first.Results[0].Actions.Mute)
	require.NotEmpty(t, first.Results[0].MatchedConditions)
	require.Equal(t, miss.ID, first.Results[1].ID)
	require.False(t, first.Results[1].Matched)
	require.False(t, first.Results[1].Actions.Mute)
	require.Equal(t, 2, ai.Calls(), "所选条目里的 AI 条件真的判")
	require.Equal(t, 2, first.AIJudged)
	require.Equal(t, 2, first.AINew)
	require.Equal(t, 0, first.AIUnjudged)
	require.Empty(t, first.AISkipReasons)

	// 不写条目状态、不写命中记录
	require.False(t, fixture.reloadEntry(t, hit.ID).Muted)
	require.False(t, fixture.reloadEntry(t, hit.ID).Read)
	var matchCount int
	require.NoError(t, fixture.db.QueryRow(`SELECT COUNT(*) FROM filter_matches`).Scan(&matchCount))
	require.Equal(t, 0, matchCount)

	// 同条件再点：AI 走缓存，不再调模型，结果仍然逐条可见
	second, err := fixture.service.Preview(ctx, params, 200)
	require.NoError(t, err)
	require.Equal(t, 2, ai.Calls())
	require.Equal(t, 2, second.AIJudged)
	require.Equal(t, 0, second.AINew)
	require.Equal(t, 2, second.AICached)
	require.Len(t, second.Results, 2)
	require.True(t, second.Results[0].Matched)
	require.False(t, second.Results[1].Matched)
}

// 手动选条目：不在范围里的条目也逐条列出（命中=false、inScope=false），且不为它花 AI 调用。
func TestFilterGuard_PreviewSelectedRespectsScope(t *testing.T) {
	ai := &guardAI{jev: true, intentMatched: true}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()
	feedArticle := fixture.seedFeedType(t, "文章源", "article")
	feedPicture := fixture.seedFeedType(t, "图片源", "picture")
	articleEntry := fixture.seedEntry(t, feedArticle.ID, "h-manual-scope-a", "寒潮预警", "寒潮来袭。")
	pictureEntry := fixture.seedEntry(t, feedPicture.ID, "h-manual-scope-p", "寒潮预警", "寒潮来袭。")

	params := viewScopeParams("article", []model.FilterCondition{{Field: model.FilterFieldIntent, Operator: model.FilterOpMatches, Value: "天气预警"}}, model.FilterActions{Mute: true})
	params.EntryIDs = []int64{articleEntry.ID, pictureEntry.ID}
	result, err := fixture.service.Preview(ctx, params, 200)
	require.NoError(t, err)
	require.Equal(t, 2, result.Scanned)
	require.Len(t, result.Results, 2)
	require.True(t, result.Results[0].InScope)
	require.True(t, result.Results[0].Matched)
	require.False(t, result.Results[1].InScope)
	require.False(t, result.Results[1].Matched)
	require.Equal(t, 1, ai.Calls(), "范围外的所选条目不求值 AI 条件")
	require.Equal(t, 1, result.AISampleTotal)
}

// 手动选条目预览不套「订阅扫描前 40 条」样本上限：选 45 条就判 45 条；上限 50 条。
func TestFilterGuard_PreviewSelectedNotCappedAt40(t *testing.T) {
	ai := &guardAI{jev: true, intentMatched: true}
	fixture := newGuardFixture(t, ai)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "手动预览45源")
	ids := make([]int64, 0, 45)
	for i := 0; i < 45; i++ {
		entry := fixture.seedEntry(t, feed.ID, "h-manual-45-"+string(rune('a'+i%26))+string(rune('a'+i/26)), "寒潮预警", "寒潮今晚来袭，注意保暖。")
		ids = append(ids, entry.ID)
	}
	params := intentRule("手动45条", "天气预警")
	params.EntryIDs = ids
	result, err := fixture.service.Preview(ctx, params, 200)
	require.NoError(t, err)
	require.Equal(t, 45, result.Scanned)
	require.Equal(t, 45, result.AISampleTotal)
	require.Equal(t, 45, result.AIJudged)
	require.Equal(t, 45, result.AINew)
	require.Equal(t, 0, result.AIUnjudged)
	require.Empty(t, result.AISkipReasons)
	require.Equal(t, 45, ai.Calls(), "手动选条目不套 40 条订阅扫描样本上限")
	require.Len(t, result.Results, 45)

	// 51 条超过上限：拒绝
	tooMany := make([]int64, 0, 51)
	for i := 1; i <= 51; i++ {
		tooMany = append(tooMany, int64(i))
	}
	params.EntryIDs = tooMany
	_, err = fixture.service.Preview(ctx, params, 200)
	require.ErrorIs(t, err, service.ErrInvalidFilter)
}
