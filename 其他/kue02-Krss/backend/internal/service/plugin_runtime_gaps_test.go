package service_test

import (
	"context"
	"encoding/json"
	"sync"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

// P4-5 / P4-4 / 事件总线：补齐的宿主 ↔ SDK 契约黑盒测试。
// 纪律：单阶段超时 / panic / 错误隔离，无插件时行为与现状完全一致。

// ---- 假插件与阶段 ----

type gapStage struct {
	name string
	fn   func(ctx context.Context, req plugin.PipelineContext) (plugin.PipelineContext, error)
}

func (f gapStage) StageName() string { return f.name }

func (f gapStage) Process(ctx context.Context, req plugin.PipelineContext) (plugin.PipelineContext, error) {
	if f.fn != nil {
		return f.fn(ctx, req)
	}
	return req, nil
}

type gapPipelinePlugin struct {
	meta     plugin.Meta
	stages   []plugin.PipelineStage
	events   []string
	handler  func(ctx context.Context, ev plugin.Event) error
	mu       sync.Mutex // 事件总线在独立 goroutine 投递，测试读取 received 必须走锁
	received []plugin.Event
}

// receivedEvents 返回已收到事件的快照（并发安全）。
func (p *gapPipelinePlugin) receivedEvents() []plugin.Event {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]plugin.Event(nil), p.received...)
}

func (p *gapPipelinePlugin) Meta() plugin.Meta { return p.meta }

func (*gapPipelinePlugin) Actions() []plugin.Action                   { return nil }
func (*gapPipelinePlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (*gapPipelinePlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (*gapPipelinePlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func (p *gapPipelinePlugin) PipelineStages() []plugin.PipelineStage { return p.stages }

func (p *gapPipelinePlugin) SubscribedEvents() []string { return p.events }

func (p *gapPipelinePlugin) HandleEvent(_ context.Context, ev plugin.Event) error {
	p.mu.Lock()
	if p.received != nil {
		p.received = append(p.received, ev)
	}
	p.mu.Unlock()
	if p.handler != nil {
		return p.handler(context.Background(), ev)
	}
	return nil
}

func gapRegistry(t *testing.T, plugins ...*gapPipelinePlugin) *plugin.Registry {
	t.Helper()
	registry := plugin.NewRegistry()
	for _, p := range plugins {
		require.NoError(t, registry.Register(p))
	}
	return registry
}

func strPtrGap(s string) *string { return &s }

// ---- 流水线阶段接线 ----

func TestPipelineFetchRequest_改写URL与跳过(t *testing.T) {
	stage := gapStage{name: plugin.StageFetchRequest, fn: func(_ context.Context, req plugin.PipelineContext) (plugin.PipelineContext, error) {
		req.FetchRequest = &plugin.FetchRequestOverride{
			URL:     "https://example.com/feed.xml",
			Headers: map[string]string{"X-Test": "1"},
			Skip:    true,
		}
		return req, nil
	}}
	p := &gapPipelinePlugin{
		meta:   plugin.Meta{ID: "fake-fetch-req", Name: "fetch-request"},
		stages: []plugin.PipelineStage{stage},
	}
	runner := service.NewPipelineRunner(gapRegistry(t, p))

	override, skip := runner.RunFetchRequest(context.Background(), model.Feed{ID: 1})
	require.True(t, skip)
	require.Equal(t, "https://example.com/feed.xml", override.URL)
	require.Equal(t, "1", override.Headers["X-Test"])
}

func TestPipelineFetchResponse_拒绝与原因(t *testing.T) {
	accept := false
	stage := gapStage{name: plugin.StageFetchResponse, fn: func(_ context.Context, req plugin.PipelineContext) (plugin.PipelineContext, error) {
		req.FetchResponse = &plugin.FetchResponseDecision{Accept: &accept, RejectReason: "403 被拒"}
		return req, nil
	}}
	p := &gapPipelinePlugin{
		meta:   plugin.Meta{ID: "fake-fetch-resp", Name: "fetch-response"},
		stages: []plugin.PipelineStage{stage},
	}
	runner := service.NewPipelineRunner(gapRegistry(t, p))

	got, reason := runner.RunFetchResponse(context.Background(), model.Feed{ID: 1}, model.Entry{}, 403, "body")
	require.NotNil(t, got)
	require.False(t, *got)
	require.Equal(t, "403 被拒", reason)
}

func TestPipelineExtract_改写正文(t *testing.T) {
	stage := gapStage{name: plugin.StageExtract, fn: func(_ context.Context, req plugin.PipelineContext) (plugin.PipelineContext, error) {
		clean := "<p>清洗后的正文</p>"
		req.Entry.Content = &clean
		return req, nil
	}}
	p := &gapPipelinePlugin{
		meta:   plugin.Meta{ID: "fake-extract", Name: "extract"},
		stages: []plugin.PipelineStage{stage},
	}
	runner := service.NewPipelineRunner(gapRegistry(t, p))

	in := model.Entry{ID: 9, Content: strPtrGap("原始正文")}
	out := runner.RunExtract(context.Background(), model.Feed{ID: 1}, in)
	require.NotNil(t, out.Content)
	require.Equal(t, "<p>清洗后的正文</p>", *out.Content)
}

func TestPipelineRank_按权重稳定排序(t *testing.T) {
	stage := gapStage{name: plugin.StageRank, fn: func(_ context.Context, req plugin.PipelineContext) (plugin.PipelineContext, error) {
		w := 1.0
		if req.Entry.ID == 2 {
			w = 5.0
		}
		req.RankWeight = &w
		return req, nil
	}}
	p := &gapPipelinePlugin{
		meta:   plugin.Meta{ID: "fake-rank", Name: "rank"},
		stages: []plugin.PipelineStage{stage},
	}
	runner := service.NewPipelineRunner(gapRegistry(t, p))

	entries := []model.Entry{{ID: 1}, {ID: 2}, {ID: 3}}
	out := runner.RankEntries(context.Background(), model.Feed{}, entries)
	require.Len(t, out, 3)
	require.Equal(t, int64(2), out[0].ID, "权重 5 的条目排最前")
	require.Equal(t, int64(1), out[1].ID, "未表态条目保持原相对顺序")
	require.Equal(t, int64(3), out[2].ID)
}

func TestPipeline_Panic与超时隔离(t *testing.T) {
	boom := gapStage{name: plugin.StageExtract, fn: func(_ context.Context, _ plugin.PipelineContext) (plugin.PipelineContext, error) {
		panic("stage boom")
	}}
	slow := gapStage{name: plugin.StageRank, fn: func(ctx context.Context, _ plugin.PipelineContext) (plugin.PipelineContext, error) {
		select {
		case <-time.After(500 * time.Millisecond):
			return plugin.PipelineContext{}, nil
		case <-ctx.Done():
			return plugin.PipelineContext{}, ctx.Err()
		}
	}}
	p := &gapPipelinePlugin{
		meta:   plugin.Meta{ID: "fake-boom", Name: "boom"},
		stages: []plugin.PipelineStage{boom, slow},
	}
	runner := service.NewPipelineRunner(gapRegistry(t, p), service.WithPipelineStageTimeout(30*time.Millisecond))

	in := model.Entry{ID: 5, Content: strPtrGap("原样")}
	out := runner.RunExtract(context.Background(), model.Feed{}, in)
	require.Equal(t, "原样", *out.Content, "panic 阶段被隔离，条目保持原样")

	start := time.Now()
	ranked := runner.RankEntries(context.Background(), model.Feed{}, []model.Entry{in})
	require.Less(t, time.Since(start), 300*time.Millisecond, "慢阶段超时后快速返回")
	require.Len(t, ranked, 1)
}

func TestPipeline_NilRegistry零回归(t *testing.T) {
	runner := service.NewPipelineRunner(nil)
	in := model.Entry{ID: 7, Content: strPtrGap("x")}
	require.Equal(t, in, runner.RunExtract(context.Background(), model.Feed{}, in))
	require.Equal(t, in, runner.RunEntry(context.Background(), plugin.StageEntryClassify, model.Feed{}, in))

	override, skip := runner.RunFetchRequest(context.Background(), model.Feed{})
	require.False(t, skip)
	require.Empty(t, override.URL)
	accept, reason := runner.RunFetchResponse(context.Background(), model.Feed{}, in, 200, "")
	require.Nil(t, accept)
	require.Empty(t, reason)
}

// ---- 事件总线 ----

func TestEventBus_订阅收到未订阅不收(t *testing.T) {
	sub := &gapPipelinePlugin{
		meta:     plugin.Meta{ID: "fake-sub", Name: "sub"},
		events:   []string{plugin.EventEntryCreated},
		received: []plugin.Event{},
	}
	other := &gapPipelinePlugin{
		meta:     plugin.Meta{ID: "fake-other", Name: "other"},
		events:   []string{plugin.EventRefreshDone},
		received: []plugin.Event{},
	}
	registry := gapRegistry(t, sub, other)
	bus := service.NewPluginEventBus(registry, service.WithEventTimeout(time.Second))
	bus.Start()
	defer bus.Close()

	bus.Publish(plugin.EventEntryCreated, plugin.EventEntryCreatedPayload{
		Feed:  model.Feed{ID: 1},
		Entry: model.Entry{ID: 42},
	})

	require.Eventually(t, func() bool { return len(sub.receivedEvents()) == 1 }, time.Second, 10*time.Millisecond)
	got := sub.receivedEvents()
	require.Empty(t, other.receivedEvents(), "未订阅 entry.created 的插件不应收到")
	require.Equal(t, plugin.EventEntryCreated, got[0].Name)
	require.Equal(t, "fake-sub", got[0].PluginID)
}

func TestEventBus_Panic隔离不影响其他插件(t *testing.T) {
	boom := &gapPipelinePlugin{
		meta:   plugin.Meta{ID: "fake-bus-boom", Name: "boom"},
		events: []string{plugin.EventFilterMatched},
		handler: func(_ context.Context, _ plugin.Event) error {
			panic("event boom")
		},
	}
	ok := &gapPipelinePlugin{
		meta:     plugin.Meta{ID: "fake-bus-ok", Name: "ok"},
		events:   []string{plugin.EventFilterMatched},
		received: []plugin.Event{},
	}
	registry := gapRegistry(t, boom, ok)
	bus := service.NewPluginEventBus(registry, service.WithEventTimeout(time.Second))
	bus.Start()
	defer bus.Close()

	bus.Publish(plugin.EventFilterMatched, plugin.EventFilterMatchedPayload{Entry: model.Entry{ID: 1}})

	require.Eventually(t, func() bool { return len(ok.receivedEvents()) == 1 }, time.Second, 10*time.Millisecond)
}

func TestEventBus_队列满丢弃不阻塞(t *testing.T) {
	p := &gapPipelinePlugin{
		meta:     plugin.Meta{ID: "fake-drain", Name: "drain"},
		events:   []string{plugin.EventRefreshDone},
		received: []plugin.Event{},
		handler: func(ctx context.Context, _ plugin.Event) error {
			select {
			case <-time.After(100 * time.Millisecond):
				return nil
			case <-ctx.Done():
				return ctx.Err()
			}
		},
	}
	registry := gapRegistry(t, p)
	bus := service.NewPluginEventBus(registry, service.WithEventQueueSize(2), service.WithEventTimeout(time.Second))
	bus.Start()
	defer bus.Close()

	// 队列容量 2、消费很慢：连续发 10 条必须不阻塞，多余的被丢弃。
	for i := 0; i < 10; i++ {
		bus.Publish(plugin.EventRefreshDone, plugin.EventRefreshDonePayload{OK: true})
	}
	require.Eventually(t, func() bool { return len(p.receivedEvents()) > 0 }, time.Second, 10*time.Millisecond)
}

// ---- Provider 派发器 ----

type gapProviderService struct {
	ref *plugin.ProviderRef
}

func (f *gapProviderService) Providers(_ context.Context, _ string) ([]service.ProviderInfo, error) {
	return nil, nil
}
func (f *gapProviderService) SelectProvider(_ context.Context, _, _, _ string) error { return nil }
func (f *gapProviderService) SelectedProvider(_ context.Context, _ string) (*plugin.ProviderRef, error) {
	if f.ref == nil {
		return nil, nil
	}
	return f.ref, nil
}
func (f *gapProviderService) ClearProviderByKind(_ context.Context, _ string) error { return nil }

func TestProviderInvoker_选中派发与回落(t *testing.T) {
	var (
		gotPluginID string
		gotKey      string
		gotPayload  json.RawMessage
	)
	invoke := func(_ context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error) {
		gotPluginID, gotKey, gotPayload = pluginID, key, payload
		return plugin.CapabilityResult{Payload: json.RawMessage(`{"score":0.8}`)}, nil
	}
	providers := &gapProviderService{ref: &plugin.ProviderRef{PluginID: "p1", ID: "quality"}}
	invoker := service.NewProviderInvoker(providers, invoke)

	require.True(t, invoker.HasSelected(context.Background(), plugin.ProviderKindQuality))
	res, err := invoker.Invoke(context.Background(), plugin.ProviderKindQuality, plugin.QualityRequest{Title: "T", Content: "C"})
	require.NoError(t, err)
	require.Equal(t, "p1", gotPluginID)
	require.Equal(t, plugin.PermissionQualityJudge, gotKey)
	require.JSONEq(t, `{"title":"T","content":"C"}`, string(gotPayload))
	require.JSONEq(t, `{"score":0.8}`, string(res.Payload))

	// 未选中：回落标记，不调用派发。
	providers.ref = nil
	require.False(t, invoker.HasSelected(context.Background(), plugin.ProviderKindQuality))
	_, err = invoker.Invoke(context.Background(), plugin.ProviderKindQuality, nil)
	require.ErrorIs(t, err, service.ErrNoProviderSelected)
}

func TestProviderInvoker_未知类别回落(t *testing.T) {
	invoker := service.NewProviderInvoker(&gapProviderService{ref: &plugin.ProviderRef{PluginID: "x", ID: "y"}}, nil)
	_, err := invoker.Invoke(context.Background(), "unknown.kind", nil)
	require.ErrorIs(t, err, service.ErrNoProviderSelected)
}
