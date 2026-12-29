package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

// ---- fakes ----

type fakeTaskRepo struct {
	mu   sync.Mutex
	rows map[string]*repository.PluginTask
}

func newFakeTaskRepo() *fakeTaskRepo {
	return &fakeTaskRepo{rows: make(map[string]*repository.PluginTask)}
}

func (r *fakeTaskRepo) Create(_ context.Context, t *repository.PluginTask) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	cp := *t
	r.rows[t.ID] = &cp
	return nil
}
func (r *fakeTaskRepo) Get(_ context.Context, id string) (*repository.PluginTask, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	t, ok := r.rows[id]
	if !ok {
		return nil, repository.ErrNotFound
	}
	cp := *t
	return &cp, nil
}
func (r *fakeTaskRepo) Update(_ context.Context, t *repository.PluginTask) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	cp := *t
	r.rows[t.ID] = &cp
	return nil
}
func (r *fakeTaskRepo) ListByPlugin(_ context.Context, pluginID string) ([]repository.PluginTask, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []repository.PluginTask
	for _, t := range r.rows {
		if t.PluginID == pluginID {
			out = append(out, *t)
		}
	}
	return out, nil
}
func (r *fakeTaskRepo) ListActive(_ context.Context) ([]repository.PluginTask, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []repository.PluginTask
	for _, t := range r.rows {
		if t.Status == plugin.TaskQueued || t.Status == plugin.TaskRunning {
			out = append(out, *t)
		}
	}
	return out, nil
}
func (r *fakeTaskRepo) DeleteByPlugin(_ context.Context, pluginID string) (int64, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	n := int64(0)
	for id, t := range r.rows {
		if t.PluginID == pluginID {
			delete(r.rows, id)
			n++
		}
	}
	return n, nil
}

type fakeTaskPlugin struct {
	meta     plugin.Meta
	handlers []plugin.TaskHandler
}

func (p *fakeTaskPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *fakeTaskPlugin) Actions() []plugin.Action                   { return nil }
func (p *fakeTaskPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *fakeTaskPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *fakeTaskPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *fakeTaskPlugin) TaskHandlers() []plugin.TaskHandler         { return p.handlers }

type fakeHandler struct {
	id  string
	run func(ctx context.Context, req plugin.TaskRequest) (plugin.TaskResult, error)
}

func (h *fakeHandler) HandlerID() string { return h.id }
func (h *fakeHandler) Run(ctx context.Context, req plugin.TaskRequest) (plugin.TaskResult, error) {
	return h.run(ctx, req)
}

func newTaskRegistry(t *testing.T, p plugin.Plugin) *plugin.Registry {
	r := plugin.NewRegistry()
	if p != nil {
		require.NoError(t, r.Register(p))
	}
	return r
}

// waitTerminal 轮询直到任务终态或超时。
func waitTerminal(t *testing.T, m *service.TaskManager, pluginID, taskID string) *service.PluginTaskState {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	for {
		st, err := m.GetTask(ctx, pluginID, taskID)
		require.NoError(t, err)
		if plugin.TerminalTaskState(st.Status) {
			return st
		}
		select {
		case <-ctx.Done():
			t.Fatal("任务未在超时内到达终态")
		case <-time.After(5 * time.Millisecond):
		}
	}
}

func TestTaskManager_SubmitDone(t *testing.T) {
	repo := newFakeTaskRepo()
	handler := &fakeHandler{id: "echo", run: func(_ context.Context, req plugin.TaskRequest) (plugin.TaskResult, error) {
		return plugin.TaskResult{Output: json.RawMessage(`{"echo":"ok"}`), Progress: 100}, nil
	}}
	reg := newTaskRegistry(t, &fakeTaskPlugin{
		meta:     plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{handler},
	})
	m := service.NewTaskManager(reg, repo, service.WithTaskWorkers(2))
	defer m.Stop()

	st, err := m.SubmitTask(context.Background(), "p1", "echo", json.RawMessage(`{"a":1}`))
	require.NoError(t, err)
	require.Equal(t, plugin.TaskQueued, st.Status)

	done := waitTerminal(t, m, "p1", st.ID)
	require.Equal(t, plugin.TaskDone, done.Status)
	require.JSONEq(t, `{"echo":"ok"}`, string(done.Output))
}

func TestTaskManager_HandlerFailed(t *testing.T) {
	repo := newFakeTaskRepo()
	handler := &fakeHandler{id: "boom", run: func(context.Context, plugin.TaskRequest) (plugin.TaskResult, error) {
		return plugin.TaskResult{}, errors.New("boom")
	}}
	reg := newTaskRegistry(t, &fakeTaskPlugin{
		meta:     plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{handler},
	})
	m := service.NewTaskManager(reg, repo)
	defer m.Stop()

	st, err := m.SubmitTask(context.Background(), "p1", "boom", nil)
	require.NoError(t, err)
	done := waitTerminal(t, m, "p1", st.ID)
	require.Equal(t, plugin.TaskFailed, done.Status)
	require.Contains(t, done.Error, "boom")
}

func TestTaskManager_PanicIsolated(t *testing.T) {
	repo := newFakeTaskRepo()
	handler := &fakeHandler{id: "panic", run: func(context.Context, plugin.TaskRequest) (plugin.TaskResult, error) {
		panic("kaboom")
	}}
	reg := newTaskRegistry(t, &fakeTaskPlugin{
		meta:     plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{handler},
	})
	m := service.NewTaskManager(reg, repo)
	defer m.Stop()

	st, err := m.SubmitTask(context.Background(), "p1", "panic", nil)
	require.NoError(t, err)
	done := waitTerminal(t, m, "p1", st.ID)
	require.Equal(t, plugin.TaskFailed, done.Status)
	require.Contains(t, done.Error, "kaboom")
}

func TestTaskManager_Cancel(t *testing.T) {
	blocked := make(chan struct{})
	handler := &fakeHandler{id: "block", run: func(ctx context.Context, _ plugin.TaskRequest) (plugin.TaskResult, error) {
		close(blocked)
		<-ctx.Done()
		return plugin.TaskResult{}, ctx.Err()
	}}
	reg := newTaskRegistry(t, &fakeTaskPlugin{
		meta:     plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{handler},
	})
	repo := newFakeTaskRepo()
	m := service.NewTaskManager(reg, repo, service.WithTaskTimeout(5*time.Second))
	defer m.Stop()

	st, err := m.SubmitTask(context.Background(), "p1", "block", nil)
	require.NoError(t, err)
	<-blocked
	require.NoError(t, m.CancelTask(context.Background(), "p1", st.ID))

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	for {
		cur, err := m.GetTask(ctx, "p1", st.ID)
		require.NoError(t, err)
		if cur.Status == plugin.TaskCancelled {
			break
		}
		select {
		case <-ctx.Done():
			t.Fatal("未取消")
		case <-time.After(5 * time.Millisecond):
		}
	}
}

func TestTaskManager_OwnershipAndUnknown(t *testing.T) {
	repo := newFakeTaskRepo()
	reg := newTaskRegistry(t, &fakeTaskPlugin{meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"}})
	m := service.NewTaskManager(reg, repo)
	defer m.Stop()

	_, err := m.SubmitTask(context.Background(), "p1", "nope", nil)
	require.ErrorIs(t, err, service.ErrTaskHandlerNotFound)
	_, err = m.SubmitTask(context.Background(), "missing", "x", nil)
	require.ErrorIs(t, err, service.ErrPluginNotFound)

	// 造一条属于 p1 的任务，再用 p2 视角查 → 404。
	h := &fakeHandler{id: "h", run: func(context.Context, plugin.TaskRequest) (plugin.TaskResult, error) {
		return plugin.TaskResult{}, nil
	}}
	reg2 := newTaskRegistry(t, &fakeTaskPlugin{
		meta:     plugin.Meta{ID: "p2", Name: "P2", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{h},
	})
	reg2.Register(&fakeTaskPlugin{meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"}})
	m2 := service.NewTaskManager(reg2, repo)
	defer m2.Stop()
	st, err := m2.SubmitTask(context.Background(), "p2", "h", nil)
	require.NoError(t, err)
	_, err = m2.GetTask(context.Background(), "p1", st.ID)
	require.ErrorIs(t, err, service.ErrTaskNotFound)
}

func TestTaskManager_ListTasksPluginNotFound(t *testing.T) {
	repo := newFakeTaskRepo()
	reg := newTaskRegistry(t, &fakeTaskPlugin{meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"}})
	m := service.NewTaskManager(reg, repo)
	defer m.Stop()

	// 不存在的插件：与 /grants、/data/* 同口径回 404，不静默返回空数组。
	_, err := m.ListTasks(context.Background(), "missing")
	require.ErrorIs(t, err, service.ErrPluginNotFound)

	// 存在的插件：无任务时返回空列表，不报错。
	list, err := m.ListTasks(context.Background(), "p1")
	require.NoError(t, err)
	require.Empty(t, list)
}

func TestTaskManager_RecoverOrphans(t *testing.T) {
	repo := newFakeTaskRepo()
	repo.Create(context.Background(), &repository.PluginTask{ID: "t1", PluginID: "p1", Handler: "h", Status: plugin.TaskRunning})
	repo.Create(context.Background(), &repository.PluginTask{ID: "t2", PluginID: "p1", Handler: "h", Status: plugin.TaskQueued})
	repo.Create(context.Background(), &repository.PluginTask{ID: "t3", PluginID: "p1", Handler: "h", Status: plugin.TaskDone})

	m := service.NewTaskManager(newTaskRegistry(t, nil), repo)
	m.RecoverOrphans(context.Background())

	t1, _ := repo.Get(context.Background(), "t1")
	t2, _ := repo.Get(context.Background(), "t2")
	t3, _ := repo.Get(context.Background(), "t3")
	require.Equal(t, plugin.TaskFailed, t1.Status)
	require.Equal(t, plugin.TaskFailed, t2.Status)
	require.Equal(t, plugin.TaskDone, t3.Status)
}

// ---- Provider ----

type fakeProviderPlugin struct {
	meta      plugin.Meta
	providers []plugin.ProviderDescriptor
}

func (p *fakeProviderPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *fakeProviderPlugin) Actions() []plugin.Action                   { return nil }
func (p *fakeProviderPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *fakeProviderPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *fakeProviderPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *fakeProviderPlugin) Providers() []plugin.ProviderDescriptor     { return p.providers }

func TestProviderService_SelectAndFallback(t *testing.T) {
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(&fakeProviderPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		providers: []plugin.ProviderDescriptor{
			{Kind: "readability", ID: "extractor-a", Label: "A"},
			{Kind: "readability", ID: "extractor-b", Label: "B"},
		},
	}))
	settings := newFakeSettingsRepo()
	svc := service.NewProviderService(reg, settings)

	list, err := svc.Providers(context.Background(), "readability")
	require.NoError(t, err)
	require.Len(t, list, 2)
	require.False(t, list[0].Selected)

	require.NoError(t, svc.SelectProvider(context.Background(), "readability", "p1", "extractor-a"))
	ref, err := svc.SelectedProvider(context.Background(), "readability")
	require.NoError(t, err)
	require.Equal(t, "p1", ref.PluginID)
	require.Equal(t, "extractor-a", ref.ID)

	list, _ = svc.Providers(context.Background(), "readability")
	require.True(t, list[0].Selected)

	// 停用插件后选择消失 → 回落 nil。
	require.True(t, reg.SetEnabled("p1", false))
	ref, err = svc.SelectedProvider(context.Background(), "readability")
	require.NoError(t, err)
	require.Nil(t, ref)
}

func TestProviderService_SoleProviderAutoSelectedAndIcon(t *testing.T) {
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(&fakeProviderPlugin{
		meta: plugin.Meta{ID: "miniflux", Name: "Miniflux 同步", Version: "0.1.1", Icon: "miniflux"},
		providers: []plugin.ProviderDescriptor{
			{Kind: "sync.source", ID: "default", Label: "Miniflux"},
		},
	}))
	svc := service.NewProviderService(reg, newFakeSettingsRepo())

	// 单 Provider 无需显式选择即生效，并带出插件图标与显示名。
	ref, err := svc.SelectedProvider(context.Background(), "sync.source")
	require.NoError(t, err)
	require.NotNil(t, ref)
	require.Equal(t, "miniflux", ref.PluginID)
	require.Equal(t, "default", ref.ID)

	list, err := svc.Providers(context.Background(), "sync.source")
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.True(t, list[0].Selected)
	require.Equal(t, "miniflux", list[0].Icon)
	require.Equal(t, "Miniflux", list[0].Label)
}

func TestProviderService_SelectUnknownRejected(t *testing.T) {
	reg := plugin.NewRegistry()
	svc := service.NewProviderService(reg, newFakeSettingsRepo())
	err := svc.SelectProvider(context.Background(), "readability", "nope", "x")
	require.ErrorIs(t, err, service.ErrPluginCapabilityUnknown)
}

// ---- Pipeline ----

type fakeStage struct {
	name   string
	modify func(entry model.Entry) model.Entry
	fail   bool
	panic  bool
}

func (s *fakeStage) StageName() string { return s.name }
func (s *fakeStage) Process(_ context.Context, req plugin.PipelineContext) (plugin.PipelineContext, error) {
	if s.panic {
		panic("stage boom")
	}
	if s.fail {
		return req, errors.New("stage failed")
	}
	req.Entry = s.modify(req.Entry)
	return req, nil
}

type fakePipelinePlugin struct {
	meta   plugin.Meta
	stages []plugin.PipelineStage
}

func (p *fakePipelinePlugin) Meta() plugin.Meta                          { return p.meta }
func (p *fakePipelinePlugin) Actions() []plugin.Action                   { return nil }
func (p *fakePipelinePlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *fakePipelinePlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *fakePipelinePlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *fakePipelinePlugin) PipelineStages() []plugin.PipelineStage     { return p.stages }

func TestPipelineRunner_EnrichAndIsolation(t *testing.T) {
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(&fakePipelinePlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		stages: []plugin.PipelineStage{
			&fakeStage{name: plugin.StageEntryEnrich, modify: func(e model.Entry) model.Entry {
				t := "enriched"
				e.Title = &t
				return e
			}},
			&fakeStage{name: plugin.StageEntryClassify, fail: true},
			&fakeStage{name: plugin.StageEntryClassify, panic: true},
		},
	}))
	runner := service.NewPipelineRunner(reg, service.WithPipelineStageTimeout(time.Second))

	title := func(e model.Entry) string {
		if e.Title == nil {
			return ""
		}
		return *e.Title
	}

	entry := runner.RunEntry(context.Background(), plugin.StageEntryEnrich, model.Feed{}, model.Entry{})
	require.Equal(t, "enriched", title(entry))

	// classify 阶段：失败与 panic 都隔离，不影响返回（原样条目）。
	keep := "keep"
	base := model.Entry{Title: &keep}
	out := runner.RunEntry(context.Background(), plugin.StageEntryClassify, model.Feed{}, base)
	require.Equal(t, "keep", title(out))
}

// fakeSettingsRepo 内存版设置仓储（Provider 选择持久化用例）。
type fakeSettingsRepo struct {
	mu sync.Mutex
	m  map[string]string
}

func newFakeSettingsRepo() *fakeSettingsRepo {
	return &fakeSettingsRepo{m: map[string]string{}}
}

func (r *fakeSettingsRepo) Get(_ context.Context, key string) (*model.Setting, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	v, ok := r.m[key]
	if !ok {
		return nil, nil
	}
	return &model.Setting{Key: key, Value: v}, nil
}

func (r *fakeSettingsRepo) Set(_ context.Context, key, value string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.m[key] = value
	return nil
}

func (r *fakeSettingsRepo) SetMany(_ context.Context, values map[string]string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	for k, v := range values {
		r.m[k] = v
	}
	return nil
}

func (r *fakeSettingsRepo) GetByPrefix(_ context.Context, prefix string) ([]model.Setting, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []model.Setting
	for k, v := range r.m {
		if len(k) >= len(prefix) && k[:len(prefix)] == prefix {
			out = append(out, model.Setting{Key: k, Value: v})
		}
	}
	return out, nil
}

func (r *fakeSettingsRepo) Delete(_ context.Context, key string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	delete(r.m, key)
	return nil
}

func (r *fakeSettingsRepo) DeleteByPrefix(_ context.Context, prefix string) (int64, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	n := int64(0)
	for k := range r.m {
		if len(k) >= len(prefix) && k[:len(prefix)] == prefix {
			delete(r.m, k)
			n++
		}
	}
	return n, nil
}
