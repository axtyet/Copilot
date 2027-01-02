package service

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"
	"krss/backend/internal/repository/testutil"
)

// fakeMemorySource 替身：按当前是否有选中 Provider 返回引用（契约 §7）。
type fakeMemorySource struct {
	ref *plugin.ProviderRef
	err error
}

func (f *fakeMemorySource) SelectedProvider(_ context.Context, _ string) (*plugin.ProviderRef, error) {
	return f.ref, f.err
}

// fakeInvoker 替身：记录每次派发的类别与请求，可配置返回结果 / 错误。
type fakeMemoryInvoker struct {
	mu      sync.Mutex
	calls   int
	hitKind string
	lastReq plugin.MemoryRequest
	result  plugin.CapabilityResult
	err     error
}

func (f *fakeMemoryInvoker) Invoke(_ context.Context, kind string, payload any) (plugin.CapabilityResult, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls++
	f.hitKind = kind
	if req, ok := payload.(plugin.MemoryRequest); ok {
		f.lastReq = req
	}
	if f.err != nil {
		return plugin.CapabilityResult{}, f.err
	}
	return f.result, nil
}

func (f *fakeMemoryInvoker) HasSelected(_ context.Context, _ string) bool { return true }

func (f *fakeMemoryInvoker) callCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.calls
}

func memCapabilityResult(mem plugin.MemoryResponse) plugin.CapabilityResult {
	b, _ := json.Marshal(mem)
	return plugin.CapabilityResult{Payload: b}
}

func newMemorySvc(source *fakeMemorySource, invoker *fakeMemoryInvoker) *externalMemoryService {
	return NewExternalMemoryService(source).(*externalMemoryService).WithInvoker(invoker).(*externalMemoryService)
}

// 选中 memory Provider 时：派发类别为 memory，请求含 ProviderID / Limit=20 / Context.view=recommend。
func TestExternalMemory_InvokeRequestShape(t *testing.T) {
	source := &fakeMemorySource{ref: &plugin.ProviderRef{Kind: plugin.ProviderKindMemory, PluginID: "nowledge", ID: "default"}}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{
		Items: []plugin.MemoryItem{{ID: "m1", Title: "量子计算综述", Keywords: []string{"量子"}}},
	})}
	svc := newMemorySvc(source, invoker)

	snap := svc.Recall(context.Background())
	require.True(t, snap.Connected)
	require.Equal(t, 1, invoker.callCount())
	require.Equal(t, plugin.ProviderKindMemory, invoker.hitKind)
	require.Equal(t, "default", invoker.lastReq.ProviderID)
	require.Equal(t, 20, invoker.lastReq.Limit)
	require.Equal(t, "recommend", invoker.lastReq.Context["view"])
	require.Len(t, snap.Items, 1)

	entry := model.Entry{ID: 1, Title: strPtrMem("量子计算最新进展")}
	hit := svc.BonusFor(entry, nil, snap)
	require.Greater(t, hit.Bonus, 0.0)
	require.Equal(t, "量子计算综述", hit.Label)
}

// TTL 缓存：有效期内重复 Recall 只派发一次；Refresh 强制重新派发。
func TestExternalMemory_TTLCacheReuse(t *testing.T) {
	source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "nowledge", ID: "default"}}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{Items: []plugin.MemoryItem{{ID: "m1", Title: "量子"}}})}
	svc := newMemorySvc(source, invoker)

	_ = svc.Recall(context.Background())
	_ = svc.Recall(context.Background())
	require.Equal(t, 1, invoker.callCount(), "缓存命中不应重复派发")

	_ = svc.Refresh(context.Background())
	require.Equal(t, 2, invoker.callCount(), "Refresh 应绕过缓存重新派发")
}

// Invoke 返回错误 → 静默降级：Connected=false、记录 lastError、空条目，不影响推荐。
func TestExternalMemory_InvokeErrorDegrade(t *testing.T) {
	source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "nowledge", ID: "default"}}
	invoker := &fakeMemoryInvoker{err: errors.New("timeout")}
	svc := newMemorySvc(source, invoker)

	snap := svc.Recall(context.Background())
	require.False(t, snap.Connected)
	require.Empty(t, snap.Items)
	require.NotEmpty(t, snap.LastError)

	// 降级后再次召回仍走缓存（失败快照也缓存），不 panic。
	snap2 := svc.Recall(context.Background())
	require.False(t, snap2.Connected)
}

// 响应 Error 字段非空 → 同样静默降级。
func TestExternalMemory_ResponseErrorDegrade(t *testing.T) {
	source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "nowledge", ID: "default"}}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{Error: "provider unavailable"})}
	svc := newMemorySvc(source, invoker)

	snap := svc.Recall(context.Background())
	require.False(t, snap.Connected)
	require.Empty(t, snap.Items)
	require.Equal(t, "provider unavailable", snap.LastError)
}

// CacheTTLSeconds clamp 到 30–3600 秒。
func TestExternalMemory_TTLClamp(t *testing.T) {
	cases := []struct {
		ttl    int
		expect time.Duration
	}{
		{ttl: 5, expect: 30 * time.Second},
		{ttl: 0, expect: 300 * time.Second},
		{ttl: 999999, expect: 3600 * time.Second},
	}
	for _, tc := range cases {
		source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "p", ID: "d"}}
		invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{CacheTTLSeconds: tc.ttl})}
		svc := newMemorySvc(source, invoker)
		snap := svc.Recall(context.Background())
		ttl := snap.ExpiresAt.Sub(snap.FetchedAt)
		require.InDelta(t, tc.expect.Seconds(), ttl.Seconds(), 1.0)
	}
}

// 未选中 Provider → 不派发，空快照。
func TestExternalMemory_NoSelectedNoInvoke(t *testing.T) {
	source := &fakeMemorySource{ref: nil}
	invoker := &fakeMemoryInvoker{}
	svc := newMemorySvc(source, invoker)

	snap := svc.Recall(context.Background())
	require.Equal(t, 0, invoker.callCount())
	require.False(t, snap.Connected)
	require.Empty(t, snap.Items)
}

// 清除 Provider 后：source 不再返回引用，后续召回不派发。
func TestExternalMemory_ClearProviderNoInvoke(t *testing.T) {
	source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "nowledge", ID: "default"}}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{Items: []plugin.MemoryItem{{ID: "m1", Title: "量子"}}})}
	svc := newMemorySvc(source, invoker)

	_ = svc.Recall(context.Background())
	require.Equal(t, 1, invoker.callCount())

	// 清除 Provider：SelectedProvider 回落 nil → 立即失效进程内陈旧快照，不能在 TTL 内继续返回旧记忆。
	source.ref = nil
	peek := svc.Peek(context.Background())
	require.Empty(t, peek.Items, "清除 Provider 后 Peek 不应返回陈旧记忆")
	recalled := svc.Recall(context.Background())
	require.Empty(t, recalled.Items, "清除 Provider 后 Recall 不应返回陈旧记忆")
	require.False(t, recalled.Connected)
	require.Equal(t, 1, invoker.callCount(), "清除 Provider 后不应再派发")
	status := svc.Status(context.Background())
	require.False(t, status.Configured)
	require.Equal(t, 0, status.ItemCount, "清除 Provider 后状态条目数应为 0")
	require.Equal(t, 1, invoker.callCount(), "Status 不应派发")

	// 重新选中同一 Provider 应重新派发，而不是复用之前被清掉的快照。
	source.ref = &plugin.ProviderRef{PluginID: "nowledge", ID: "default"}
	fresh := svc.Recall(context.Background())
	require.Len(t, fresh.Items, 1)
	require.Equal(t, 2, invoker.callCount())
}

// 切换 Provider：ProviderID 变化时旧快照失效，重新派发。
func TestExternalMemory_SwitchProviderInvalidatesSnapshot(t *testing.T) {
	source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "p1", ID: "a"}}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{Items: []plugin.MemoryItem{{ID: "old", Title: "旧记忆"}}})}
	svc := newMemorySvc(source, invoker)

	snap := svc.Recall(context.Background())
	require.Equal(t, "a", snap.ProviderID)
	require.Equal(t, 1, invoker.callCount())

	source.ref = &plugin.ProviderRef{PluginID: "p2", ID: "b"}
	invoker.result = memCapabilityResult(plugin.MemoryResponse{Items: []plugin.MemoryItem{{ID: "new", Title: "新记忆"}}})
	snap = svc.Recall(context.Background())
	require.Equal(t, "b", snap.ProviderID)
	require.Len(t, snap.Items, 1)
	require.Equal(t, "new", snap.Items[0].ID)
	require.Equal(t, 2, invoker.callCount())
}

// 诊断只读快照：Peek 不触发 Provider、不写缓存；即使缓存为空也不派发。
func TestExternalMemory_PeekReadOnlyNoInvoke(t *testing.T) {
	source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "nowledge", ID: "default"}}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{Items: []plugin.MemoryItem{{ID: "m1", Title: "量子"}}})}
	svc := newMemorySvc(source, invoker)

	peek := svc.Peek(context.Background())
	require.Empty(t, peek.Items)
	require.Equal(t, 0, invoker.callCount(), "Peek 不应派发 Provider")

	_ = svc.Recall(context.Background())
	require.Equal(t, 1, invoker.callCount())
	peek = svc.Peek(context.Background())
	require.Len(t, peek.Items, 1)
	require.Equal(t, 1, invoker.callCount(), "Peek 读取缓存不派发")
}

// 诊断只读：不触发写缓存。Status 读取已有缓存；诊断路径不 Refresh。
func TestExternalMemory_StatusReadOnly(t *testing.T) {
	source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "nowledge", ID: "default"}}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{Items: []plugin.MemoryItem{{ID: "m1", Title: "量子"}}})}
	svc := newMemorySvc(source, invoker)

	_ = svc.Recall(context.Background())
	require.Equal(t, 1, invoker.callCount())

	status := svc.Status(context.Background())
	require.True(t, status.Configured)
	require.Equal(t, 1, status.ItemCount)
	require.Equal(t, 1, invoker.callCount(), "Status 只读已有缓存，不应再派发")
}

// 外部记忆只读不写回：召回 / Peek / Refresh / Status 前后 DB 行数与内容完全不变（settings/entries/constraints/profile 等）。
func TestExternalMemory_ReadOnlyNoWrites(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	source := &fakeMemorySource{ref: &plugin.ProviderRef{PluginID: "nowledge", ID: "default"}}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{
		Items: []plugin.MemoryItem{{ID: "m1", Title: "量子计算综述", Keywords: []string{"量子"}}},
	})}
	svc := newMemorySvc(source, invoker)

	snapshotTables := func() map[string]int {
		out := map[string]int{}
		for _, table := range []string{"settings", "entries", "recommend_constraints", "profile_learn_runs", "entry_signals", "feeds", "tags", "entry_tags"} {
			var n int
			require.NoError(t, db.QueryRowContext(ctx, "SELECT COUNT(*) FROM "+table).Scan(&n))
			out[table] = n
		}
		return out
	}
	before := snapshotTables()
	_ = svc.Peek(ctx)
	_ = svc.Recall(ctx)
	_ = svc.Status(ctx)
	_ = svc.Refresh(ctx)
	entry := model.Entry{ID: 1, Title: strPtrMem("量子计算最新进展")}
	_ = svc.BonusFor(entry, nil, svc.Recall(ctx))
	after := snapshotTables()
	require.Equal(t, before, after, "外部记忆服务不得写回任何 DB 表")
}

// fakeMemorySourceWithProviders 同时实现 Provider 清单，验证状态里的人话名称。
type fakeMemorySourceWithProviders struct {
	*fakeMemorySource
	infos []ProviderInfo
}

func (f *fakeMemorySourceWithProviders) Providers(_ context.Context, _ string) ([]ProviderInfo, error) {
	return f.infos, nil
}

// Status 的 Provider 标签优先展示 Provider 清单里的声明名称，而不是内部 provider id。
func TestExternalMemory_StatusUsesProviderLabel(t *testing.T) {
	source := &fakeMemorySourceWithProviders{
		fakeMemorySource: &fakeMemorySource{ref: &plugin.ProviderRef{Kind: plugin.ProviderKindMemory, PluginID: "nowledge-mem", ID: "nowledgemem"}},
		infos: []ProviderInfo{{
			Kind: plugin.ProviderKindMemory, PluginID: "nowledge-mem", ID: "nowledgemem", Label: "Nowledge Mem",
		}},
	}
	invoker := &fakeMemoryInvoker{result: memCapabilityResult(plugin.MemoryResponse{Items: []plugin.MemoryItem{{ID: "m1", Title: "记忆"}}})}
	svc := NewExternalMemoryService(source).(*externalMemoryService).WithInvoker(invoker).(*externalMemoryService)

	status := svc.Status(context.Background())
	require.True(t, status.Configured)
	require.NotNil(t, status.Provider)
	require.Equal(t, "Nowledge Mem", status.Provider.Label)
	require.Equal(t, "nowledgemem", status.Provider.ID)
}

// 外部记忆匹配防误报：日期数字、「版本」「系统」「设计」等泛词与短缩写叠加不够时，不能给毫不相干的文章打记忆标签。
func TestExternalMemory_BonusForIgnoresGenericAndDateOverlap(t *testing.T) {
	svc := &externalMemoryService{}
	snap := ExternalMemorySnapshot{Items: []plugin.MemoryItem{
		{ID: "tone", Title: "Tone UI 是建在 Base UI 之上的设计系统", Summary: "Tone UI 是建在 Base UI 之上的设计系统"},
		{ID: "hermes", Title: "Hermes 版本升至 canary v1.1.2（12/29 日报）", Summary: "Hermes 版本升至 canary v1.1.2（12/29 日报）"},
		{ID: "tinyasr", Title: "tinyasr 在 NAS 上的实测性能（zh.tzf 模型）", Summary: "tinyasr 在 NAS 上的实测性能（zh.tzf 模型）"},
	}}
	cases := []struct {
		name    string
		title   string
		content string
	}{
		{name: "早报与日期版本泛词", title: "派早报：大模型与系统设计更新", content: "2026年12月29日版本更新日报，系统设计内容与性能实测。"},
		{name: "基金文章与通用词", title: "跟踪主动偏股基金整体表现", content: "本周市场温度 29°，版本更新与系统设计说明。"},
		{name: "只命中泛词 NAS", title: "NAS 存储体验", content: "家庭 NAS 文件备份与网络设置。"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			entry := model.Entry{ID: 1, Title: strPtrMem(tc.title), Content: strPtrMem(tc.content)}
			hit := svc.BonusFor(entry, nil, snap)
			require.Zero(t, hit.Bonus, "泛词/日期不应触发外部记忆加分")
			require.Empty(t, hit.Label, "泛词/日期不应显示来自外部记忆理由")
		})
	}

	positive := []struct {
		name  string
		title string
		want  string
	}{
		{name: "Tone UI 实体", title: "Tone UI 设计系统介绍", want: "Tone UI 是建在 Base UI 之上的设计系统"},
		{name: "Hermes 实体", title: "Hermes 发布新版本", want: "Hermes 版本升至 canary v1.1.2（12/29 日报）"},
		{name: "tinyasr 实体", title: "tinyasr 发布新版本", want: "tinyasr 在 NAS 上的实测性能（zh.tzf 模型）"},
	}
	for _, tc := range positive {
		t.Run(tc.name, func(t *testing.T) {
			entry := model.Entry{ID: 2, Title: strPtrMem(tc.title)}
			hit := svc.BonusFor(entry, nil, snap)
			require.Greater(t, hit.Bonus, 0.0, "具体实体重合应触发小幅情境加分")
			require.Equal(t, tc.want, hit.Label)
		})
	}
}
