package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
)

// diagEntries 在 fakeRecommendEntries 基础上补 GetByID 定向返回（诊断用）。
type diagEntries struct {
	fakeRecommendEntries
	byID      map[int64]model.Entry
	feedTypes map[int64]string
}

func (d *diagEntries) GetByID(_ context.Context, id int64) (model.Entry, error) {
	if e, ok := d.byID[id]; ok {
		return e, nil
	}
	return model.Entry{}, sql.ErrNoRows
}

func (d *diagEntries) GetFeedTypeByID(_ context.Context, feedID int64) (string, error) {
	return d.feedTypes[feedID], nil
}

// diagSignalRepo 诊断用最小信号仓储替身，只返回指定条目的曝光/停留信号。
type diagSignalRepo map[int64]repository.EntrySignal

func (d diagSignalRepo) GetEntrySignals(_ context.Context, ids []int64) (map[int64]repository.EntrySignal, error) {
	out := map[int64]repository.EntrySignal{}
	for _, id := range ids {
		if signal, ok := d[id]; ok {
			out[id] = signal
		}
	}
	return out, nil
}

func (diagSignalRepo) DwellSampleStats(context.Context) (int, float64, error) {
	return 0, 0, nil
}

func (diagSignalRepo) FeedCreatedAts(context.Context, []int64) (map[int64]time.Time, error) {
	return map[int64]time.Time{}, nil
}

func (diagSignalRepo) TopicActivityStats(context.Context) ([]repository.TopicActivityStat, error) {
	return nil, nil
}

func (diagSignalRepo) DislikedQualityCategories(context.Context) (map[string]bool, error) {
	return map[string]bool{}, nil
}

type diagTagRepo struct {
	byID map[int64][]repository.EntryTag
}

func (t diagTagRepo) ListEntryTags(_ context.Context, ids []int64) (map[int64][]repository.EntryTag, error) {
	out := map[int64][]repository.EntryTag{}
	for _, id := range ids {
		if tags, ok := t.byID[id]; ok {
			out[id] = tags
		}
	}
	return out, nil
}

func newDiagMemorySvc(source *fakeMemorySource, invoker *fakeMemoryInvoker) ExternalMemoryService {
	return NewExternalMemoryService(source).(*externalMemoryService).WithInvoker(invoker).(*externalMemoryService)
}

func newDiagService(entries *diagEntries, tags diagTagRepo, mem ExternalMemoryService) *recommendService {
	svc := NewRecommendService(entries, &fakeRecommendDecisions{byID: map[int64]model.EntryAIDecision{}}, &fakeProfileSource{profile: &ReadingProfile{}}).(*recommendService)
	svc.tags = tags
	if mem != nil {
		svc.memory = mem
	}
	return svc
}

func diagTestEntry(id int64, feedID int64, title, author string, read bool) model.Entry {
	now := time.Now()
	e := model.Entry{
		ID:         id,
		FeedID:     feedID,
		Title:      &title,
		Author:     &author,
		PublishedAt: &now,
		Read:       read,
	}
	return e
}

// 诊断响应：entryId 为 string、标题/作者/标签齐全；进推荐时给 1-based 位次；外部记忆只 Peek 不写缓存。
func TestDiagnoseEntry_DiagnosisShapeAndPeek(t *testing.T) {
	ctx := context.Background()
	const entryID int64 = 2137348354592477184

	target := diagTestEntry(entryID, 7, "量子计算最新进展", "作者甲", false)
	entries := &diagEntries{
		byID: map[int64]model.Entry{entryID: target},
	}
	entries.candidates = []repository.RecommendedCandidate{{Entry: target, FeedTitle: "科技订阅"}}

	tags := diagTagRepo{byID: map[int64][]repository.EntryTag{
		entryID: {
			{Tag: repository.Tag{ID: 1, Name: "量子", Status: "active"}},
			{Tag: repository.Tag{ID: 2, Name: "已归档", Status: "archived"}},
		},
	}}

	// 外部记忆：先 Recall 一次建立缓存；诊断路径必须只 Peek，不再派发 Provider。
	source := &fakeMemorySource{ref: &plugin.ProviderRef{Kind: plugin.ProviderKindMemory, PluginID: "p", ID: "default"}}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{
		Items: []plugin.MemoryItem{{ID: "m1", Title: "量子计算综述", Keywords: []string{"量子"}}},
	})}
	memSvc := newDiagMemorySvc(source, invoker)
	_ = memSvc.Recall(ctx)
	require.Equal(t, 1, invoker.callCount())

	svc := newDiagService(entries, tags, memSvc)

	diag, err := svc.DiagnoseEntry(ctx, entryID)
	require.NoError(t, err)

	require.Equal(t, "2137348354592477184", diag.EntryID)
	require.Equal(t, "量子计算最新进展", diag.EntryTitle)
	require.Equal(t, "作者甲", diag.EntryAuthor)
	require.Equal(t, []string{"量子"}, diag.EntryTags)
	require.True(t, diag.Recommended)
	require.Equal(t, 1, diag.Position)
	require.Empty(t, diag.SkipReasons)
	require.NotEmpty(t, diag.Trace)
	require.Greater(t, diag.MemoryBonus, 0.0)
	require.Len(t, diag.ExternalMemory, 1)

	// 诊断前后 Provider 派发次数不变，缓存条目数不变（只读 Peek）。
	require.Equal(t, 1, invoker.callCount(), "诊断不得再调用 Provider")
	require.Len(t, memSvc.Peek(ctx).Items, 1)
}

// 未进推荐的条目：recommended=false、position=0，并按当前状态给出 skipReasons。
func TestDiagnoseEntry_NotRecommendedSkipReasons(t *testing.T) {
	ctx := context.Background()
	const entryID int64 = 2137348354592477185
	entry := diagTestEntry(entryID, 7, "已读条目", "作者乙", true)

	entries := &diagEntries{byID: map[int64]model.Entry{entryID: entry}}
	// 候选列表不含该条目（已读被 SQL 过滤）。
	entries.candidates = nil

	svc := newDiagService(entries, diagTagRepo{}, nil)

	diag, err := svc.DiagnoseEntry(ctx, entryID)
	require.NoError(t, err)
	require.Equal(t, "2137348354592477185", diag.EntryID)
	require.False(t, diag.Recommended)
	require.Equal(t, 0, diag.Position)
	require.Contains(t, diag.SkipReasons, "read")
}

// 缓存为空时诊断 Peek 也不派发 Provider（零调用、空快照）。
func TestDiagnoseEntry_PeekEmptyCacheNoInvoke(t *testing.T) {
	ctx := context.Background()
	const entryID int64 = 2137348354592477186
	entry := diagTestEntry(entryID, 7, "冷启动条目", "作者丙", false)

	entries := &diagEntries{byID: map[int64]model.Entry{entryID: entry}}
	entries.candidates = []repository.RecommendedCandidate{{Entry: entry}}

	source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "p", ID: "default"}}
	invoker := &fakeMemoryInvoker{}
	memSvc := newDiagMemorySvc(source, invoker)

	svc := newDiagService(entries, diagTagRepo{}, memSvc)

	_, err := svc.DiagnoseEntry(ctx, entryID)
	require.NoError(t, err)
	require.Equal(t, 0, invoker.callCount(), "空缓存诊断也不得派发 Provider")
}

// 诊断用订阅类型判断社媒豁免：社媒条目的 trace 不应出现 shown_decay，同条件文章条目应有。
func TestDiagnoseEntry_SocialSkipsShownDecay(t *testing.T) {
	ctx := context.Background()
	const entryID int64 = 2137348354592477187
	entry := diagTestEntry(entryID, 7, "社媒长文", "作者丁", false)
	entries := &diagEntries{
		byID:      map[int64]model.Entry{entryID: entry},
		feedTypes: map[int64]string{7: "social"},
	}
	entries.candidates = []repository.RecommendedCandidate{{Entry: entry, FeedTitle: "社媒号", FeedType: "social"}}
	svc := newDiagService(entries, diagTagRepo{}, nil)
	svc.recSignals = diagSignalRepo{entryID: repository.EntrySignal{ShownCount: 5}}

	traceKeys := func(diag *RecommendDiagnosis) map[string]bool {
		keys := map[string]bool{}
		for _, item := range diag.Trace {
			keys[item.Key] = true
		}
		return keys
	}

	socialDiag, err := svc.DiagnoseEntry(ctx, entryID)
	require.NoError(t, err)
	require.False(t, traceKeys(socialDiag)["shown_decay"], "社媒条目不应有曝光衰减轨迹")

	// 对照：同样的曝光/未打开条件，文章订阅仍按原规则衰减。
	entries.feedTypes[7] = "article"
	entries.candidates[0].FeedType = "article"
	entries.candidates[0].FeedTitle = "文章号"
	articleDiag, err := svc.DiagnoseEntry(ctx, entryID)
	require.NoError(t, err)
	require.True(t, traceKeys(articleDiag)["shown_decay"], "文章条目应仍有曝光衰减轨迹")
}

// 外部记忆未配置时状态响应 provider 序列化为 null（不是缺字段）。
func TestExternalMemoryStatus_ProviderNullWhenUnconfigured(t *testing.T) {
	source := &fakeMemorySource{ref: nil}
	invoker := &fakeMemoryInvoker{}
	memSvc := newDiagMemorySvc(source, invoker)

	status := memSvc.Status(context.Background())
	require.False(t, status.Configured)
	require.Nil(t, status.Provider)

	raw, err := json.Marshal(status)
	require.NoError(t, err)
	var body map[string]any
	require.NoError(t, json.Unmarshal(raw, &body))
	provider, ok := body["provider"]
	require.True(t, ok, "provider 字段必须存在")
	require.Nil(t, provider)
}
