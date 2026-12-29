package service_test

import (
	"context"
	"encoding/json"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

// ---- fakes ----

type scheduledTestHandler struct {
	id       string
	schedule *plugin.TaskSchedule
}

func (h *scheduledTestHandler) HandlerID() string { return h.id }

func (h *scheduledTestHandler) TaskSchedule() *plugin.TaskSchedule { return h.schedule }

func (h *scheduledTestHandler) Run(_ context.Context, _ plugin.TaskRequest) (plugin.TaskResult, error) {
	return plugin.TaskResult{}, nil
}

type plainTestHandler struct {
	id string
}

func (h *plainTestHandler) HandlerID() string { return h.id }

func (h *plainTestHandler) Run(_ context.Context, _ plugin.TaskRequest) (plugin.TaskResult, error) {
	return plugin.TaskResult{}, nil
}

type scheduledTestPlugin struct {
	meta     plugin.Meta
	handlers []plugin.TaskHandler
}

func (p *scheduledTestPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *scheduledTestPlugin) Actions() []plugin.Action                   { return nil }
func (p *scheduledTestPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *scheduledTestPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *scheduledTestPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *scheduledTestPlugin) TaskHandlers() []plugin.TaskHandler         { return p.handlers }

type scheduledSubmission struct {
	pluginID string
	handler  string
	input    string
}

type fakeTaskSubmitter struct {
	mu          sync.Mutex
	submissions []scheduledSubmission
	err         error
}

func (f *fakeTaskSubmitter) SubmitTask(_ context.Context, pluginID, handler string, input json.RawMessage) (*service.PluginTaskState, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.submissions = append(f.submissions, scheduledSubmission{pluginID: pluginID, handler: handler, input: string(input)})
	if f.err != nil {
		return nil, f.err
	}
	return &service.PluginTaskState{ID: "fake-task", PluginID: pluginID, Handler: handler, Status: plugin.TaskQueued}, nil
}

func (f *fakeTaskSubmitter) count() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.submissions)
}

func (f *fakeTaskSubmitter) last() scheduledSubmission {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.submissions[len(f.submissions)-1]
}

func newSchedulerTestRegistry(t *testing.T, p plugin.Plugin) *plugin.Registry {
	r := plugin.NewRegistry()
	require.NoError(t, r.Register(p))
	return r
}

func newScheduler(t *testing.T, reg *plugin.Registry, submit taskSubmitterShim, repo repository.PluginTaskRepository, clock func() time.Time) *service.PluginTaskScheduler {
	t.Helper()
	return service.NewPluginTaskScheduler(reg, submit, repo, service.WithTaskSchedulerClock(clock), service.WithTaskSchedulerTick(20*time.Millisecond))
}

// taskSubmitterShim 对齐 service.taskSubmitter（测试侧别名，避免直接依赖未导出接口）。
type taskSubmitterShim interface {
	SubmitTask(ctx context.Context, pluginID, handler string, input json.RawMessage) (*service.PluginTaskState, error)
}

const testSchedInterval = 60 * time.Second

func TestTaskScheduler_RunOnStartSubmitsImmediately(t *testing.T) {
	repo := newFakeTaskRepo()
	submitter := &fakeTaskSubmitter{}
	now := time.Now().UTC()
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&scheduledTestHandler{
			id: "tick",
			schedule: &plugin.TaskSchedule{IntervalSeconds: 60, RunOnStart: true},
		}},
	})
	sched := newScheduler(t, reg, submitter, repo, func() time.Time { return now })

	sched.ScanOnce(context.Background())

	require.Equal(t, 1, submitter.count())
	last := submitter.last()
	require.Equal(t, "p1", last.pluginID)
	require.Equal(t, "tick", last.handler)
	require.JSONEq(t, `{}`, last.input)
}

func TestTaskScheduler_NotDueNoSubmit(t *testing.T) {
	repo := newFakeTaskRepo()
	now := time.Now().UTC()
	require.NoError(t, repo.Create(context.Background(), &repository.PluginTask{
		ID: "old", PluginID: "p1", Handler: "tick", Status: plugin.TaskDone, CreatedAt: now.Format(time.RFC3339),
	}))
	submitter := &fakeTaskSubmitter{}
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&scheduledTestHandler{
			id: "tick",
			schedule: &plugin.TaskSchedule{IntervalSeconds: 60, RunOnStart: true},
		}},
	})
	sched := newScheduler(t, reg, submitter, repo, func() time.Time { return now })

	sched.ScanOnce(context.Background())
	require.Equal(t, 0, submitter.count())
}

func TestTaskScheduler_ActiveTaskSkipsOverlap(t *testing.T) {
	repo := newFakeTaskRepo()
	now := time.Now().UTC()
	require.NoError(t, repo.Create(context.Background(), &repository.PluginTask{
		ID: "active", PluginID: "p1", Handler: "tick", Status: plugin.TaskRunning, CreatedAt: now.Add(-time.Minute).Format(time.RFC3339),
	}))
	submitter := &fakeTaskSubmitter{}
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&scheduledTestHandler{
			id: "tick",
			schedule: &plugin.TaskSchedule{IntervalSeconds: 60, RunOnStart: true},
		}},
	})
	sched := newScheduler(t, reg, submitter, repo, func() time.Time { return now })

	sched.ScanOnce(context.Background())
	require.Equal(t, 0, submitter.count())
}

func TestTaskScheduler_DisabledPluginSkipped(t *testing.T) {
	repo := newFakeTaskRepo()
	submitter := &fakeTaskSubmitter{}
	now := time.Now().UTC()
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&scheduledTestHandler{
			id: "tick",
			schedule: &plugin.TaskSchedule{IntervalSeconds: 60, RunOnStart: true},
		}},
	})
	require.True(t, reg.SetEnabled("p1", false))
	sched := newScheduler(t, reg, submitter, repo, func() time.Time { return now })

	sched.ScanOnce(context.Background())
	require.Equal(t, 0, submitter.count())
}

func TestTaskScheduler_PlainHandlerWithoutScheduleIgnored(t *testing.T) {
	repo := newFakeTaskRepo()
	submitter := &fakeTaskSubmitter{}
	now := time.Now().UTC()
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta:     plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&plainTestHandler{id: "manual"}},
	})
	sched := newScheduler(t, reg, submitter, repo, func() time.Time { return now })

	sched.ScanOnce(context.Background())
	require.Equal(t, 0, submitter.count())
}

func TestTaskScheduler_InvalidScheduleIgnored(t *testing.T) {
	repo := newFakeTaskRepo()
	submitter := &fakeTaskSubmitter{}
	now := time.Now().UTC()
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&scheduledTestHandler{
			id: "tick",
			schedule: &plugin.TaskSchedule{IntervalSeconds: 30, RunOnStart: true},
		}},
	})
	sched := newScheduler(t, reg, submitter, repo, func() time.Time { return now })

	sched.ScanOnce(context.Background())
	require.Equal(t, 0, submitter.count())
}

func TestTaskScheduler_RestoreFromDBDoesNotRunEarly(t *testing.T) {
	repo := newFakeTaskRepo()
	now := time.Now().UTC()
	// 上次任务 10 秒前：进程重启后按 DB 时间恢复节奏，不提前补跑。
	require.NoError(t, repo.Create(context.Background(), &repository.PluginTask{
		ID: "last", PluginID: "p1", Handler: "tick", Status: plugin.TaskDone, CreatedAt: now.Add(-10 * time.Second).Format(time.RFC3339),
	}))
	submitter := &fakeTaskSubmitter{}
	clockNow := now
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&scheduledTestHandler{
			id: "tick",
			schedule: &plugin.TaskSchedule{IntervalSeconds: 60},
		}},
	})
	sched := newScheduler(t, reg, submitter, repo, func() time.Time { return clockNow })

	sched.ScanOnce(context.Background())
	require.Equal(t, 0, submitter.count())

	// 推进到间隔之外：到期提交一次。
	clockNow = now.Add(testSchedInterval + time.Second)
	sched.ScanOnce(context.Background())
	require.Equal(t, 1, submitter.count())
}

func TestTaskScheduler_NonRunOnStartWaitsFirstSeenInterval(t *testing.T) {
	repo := newFakeTaskRepo()
	submitter := &fakeTaskSubmitter{}
	clockNow := time.Now().UTC()
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&scheduledTestHandler{
			id: "tick",
			schedule: &plugin.TaskSchedule{IntervalSeconds: 60},
		}},
	})
	sched := newScheduler(t, reg, submitter, repo, func() time.Time { return clockNow })

	// 首次见到：未到一个 interval，不提交。
	sched.ScanOnce(context.Background())
	require.Equal(t, 0, submitter.count())

	clockNow = clockNow.Add(30 * time.Second)
	sched.ScanOnce(context.Background())
	require.Equal(t, 0, submitter.count())

	clockNow = clockNow.Add(35 * time.Second)
	sched.ScanOnce(context.Background())
	require.Equal(t, 1, submitter.count())
}

func TestTaskScheduler_SubmitFailureDoesNotCrash(t *testing.T) {
	repo := newFakeTaskRepo()
	submitter := &fakeTaskSubmitter{err: service.ErrTaskHandlerNotFound}
	now := time.Now().UTC()
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&scheduledTestHandler{
			id: "tick",
			schedule: &plugin.TaskSchedule{IntervalSeconds: 60, RunOnStart: true},
		}},
	})
	sched := newScheduler(t, reg, submitter, repo, func() time.Time { return now })

	// 提交失败只记日志，不 panic、不中断后续扫描。
	require.NotPanics(t, func() { sched.ScanOnce(context.Background()) })
	require.Equal(t, 1, submitter.count())
	require.NotPanics(t, func() { sched.ScanOnce(context.Background()) })
}

func TestTaskScheduler_StartStopLifecycle(t *testing.T) {
	repo := newFakeTaskRepo()
	submitter := &fakeTaskSubmitter{}
	now := time.Now().UTC()
	reg := newSchedulerTestRegistry(t, &scheduledTestPlugin{
		meta: plugin.Meta{ID: "p1", Name: "P1", Version: "1.0.0"},
		handlers: []plugin.TaskHandler{&scheduledTestHandler{
			id: "tick",
			schedule: &plugin.TaskSchedule{IntervalSeconds: 60, RunOnStart: true},
		}},
	})
	sched := service.NewPluginTaskScheduler(reg, submitter, repo,
		service.WithTaskSchedulerClock(func() time.Time { return now }),
		service.WithTaskSchedulerTick(20*time.Millisecond))

	sched.Start()
	require.Eventually(t, func() bool { return submitter.count() >= 1 }, 2*time.Second, 10*time.Millisecond)
	sched.Stop()

	// Stop 后循环退出，不再新增提交。
	before := submitter.count()
	time.Sleep(60 * time.Millisecond)
	require.Equal(t, before, submitter.count())
}
