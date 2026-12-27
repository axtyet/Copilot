package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"sync"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/snowflake"
)

// 异步任务管理（P4-3）：宿主把插件可能耗时的工作丢到后台 worker 执行，请求线程不阻塞；
// 任务记录持久化到 plugin_tasks 表，前端轮询状态 / 取消 / 读结果。
//
// 并发上限、单任务超时、取消传播、panic 隔离、宿主重启孤儿收口都在这里收口。

// 默认任务预算。
const (
	defaultTaskTimeout = 60 * time.Second
	defaultTaskWorkers = 4
	maxTaskTimeout     = 10 * time.Minute
	maxTaskInputBytes  = 64 * 1024
	maxTaskOutputBytes = 256 * 1024
)

// PluginTaskState 对外（清单 / 前端）的任务状态。
type PluginTaskState struct {
	ID        string          `json:"id"`
	PluginID  string          `json:"pluginId"`
	Handler   string          `json:"handler"`
	Status    string          `json:"status"`
	Progress  int             `json:"progress"`
	Output    json.RawMessage `json:"output,omitempty"`
	Error     string          `json:"error,omitempty"`
	CreatedAt string          `json:"createdAt"`
	UpdatedAt string          `json:"updatedAt"`
}

// TaskManager 后台任务调度器。nil 仓储时所有方法回 ErrTaskStorageUnavailable（与插件数据同一取舍）。
type TaskManager struct {
	registry *plugin.Registry
	repo     repository.PluginTaskRepository

	mu      sync.Mutex
	cancels map[string]context.CancelFunc

	sem        chan struct{}
	wg         sync.WaitGroup
	timeout    time.Duration
	maxWorkers int

	baseCtx    context.Context
	cancelBase context.CancelFunc
}

// TaskManagerOption 可选装配。
type TaskManagerOption func(*TaskManager)

// WithTaskTimeout 覆盖单任务超时（默认 60s；上限 10min）。
func WithTaskTimeout(d time.Duration) TaskManagerOption {
	return func(m *TaskManager) {
		if d > 0 && d <= maxTaskTimeout {
			m.timeout = d
		}
	}
}

// WithTaskWorkers 覆盖并发上限（默认 4）。
func WithTaskWorkers(n int) TaskManagerOption {
	return func(m *TaskManager) {
		if n > 0 {
			m.maxWorkers = n
		}
	}
}

// NewTaskManager 造任务调度器。repo 可为 nil（该部署不接任务存储）。
func NewTaskManager(registry *plugin.Registry, repo repository.PluginTaskRepository, opts ...TaskManagerOption) *TaskManager {
	base, cancel := context.WithCancel(context.Background())
	m := &TaskManager{
		registry:   registry,
		repo:       repo,
		cancels:    make(map[string]context.CancelFunc),
		timeout:    defaultTaskTimeout,
		maxWorkers: defaultTaskWorkers,
		baseCtx:    base,
		cancelBase: cancel,
	}
	for _, opt := range opts {
		opt(m)
	}
	m.sem = make(chan struct{}, m.maxWorkers)
	return m
}

// DeletePluginTasks 卸载插件时清掉该插件的全部任务记录（plugin_tasks 残留会让重装同名
// 插件看到旧任务）。仓储未接线时静默跳过（与其它可选能力一致）。
func (m *TaskManager) DeletePluginTasks(ctx context.Context, pluginID string) error {
	if m == nil || m.repo == nil {
		return nil
	}
	// 先尽力取消仍在跑/排队的任务，再删记录，避免任务结束后又写回一行。
	if tasks, err := m.ListTasks(ctx, pluginID); err == nil {
		for _, t := range tasks {
			if t.Status == "running" || t.Status == "queued" {
				_ = m.CancelTask(ctx, pluginID, t.ID)
			}
		}
	}
	_, err := m.repo.DeleteByPlugin(ctx, pluginID)
	return err
}

// SubmitTask 提交一个后台任务。校验插件启用与处理器存在后落库，立刻返回（不阻塞请求线程）。
func (m *TaskManager) SubmitTask(ctx context.Context, pluginID, handler string, input json.RawMessage) (*PluginTaskState, error) {
	if m.repo == nil {
		return nil, ErrTaskStorageUnavailable
	}
	if handler == "" {
		return nil, ErrTaskHandlerNotFound
	}
	if _, ok := m.registry.Meta(pluginID); !ok {
		return nil, ErrPluginNotFound
	}
	if !m.registry.Enabled(pluginID) {
		return nil, ErrPluginDisabled
	}
	if _, ok := m.registry.LookupTaskHandler(pluginID, handler); !ok {
		return nil, ErrTaskHandlerNotFound
	}
	if len(input) > maxTaskInputBytes {
		return nil, ErrInvalid
	}

	rec := &repository.PluginTask{
		ID:       "t" + snowflakeNextID(),
		PluginID: pluginID,
		Handler:  handler,
		Status:   plugin.TaskQueued,
		Input:    string(input),
	}
	if err := m.repo.Create(ctx, rec); err != nil {
		return nil, err
	}
	m.enqueue(rec.ID)
	return m.toState(rec), nil
}

// GetTask 查一个任务状态；归属校验：只认属于 pluginID 的任务。
func (m *TaskManager) GetTask(ctx context.Context, pluginID, taskID string) (*PluginTaskState, error) {
	if m.repo == nil {
		return nil, ErrTaskStorageUnavailable
	}
	rec, err := m.repo.Get(ctx, taskID)
	if errors.Is(err, repository.ErrNotFound) {
		return nil, ErrTaskNotFound
	}
	if err != nil {
		return nil, err
	}
	if rec.PluginID != pluginID {
		return nil, ErrTaskNotFound
	}
	return m.toState(rec), nil
}

// ListTasks 列一个插件的全部任务（归属插件本人）。
// 插件不存在回 ErrPluginNotFound（与 /grants、/data/* 口径一致）；停用插件仍可看历史任务。
func (m *TaskManager) ListTasks(ctx context.Context, pluginID string) ([]PluginTaskState, error) {
	if m.repo == nil {
		return nil, ErrTaskStorageUnavailable
	}
	if _, ok := m.registry.Meta(pluginID); !ok {
		return nil, ErrPluginNotFound
	}
	recs, err := m.repo.ListByPlugin(ctx, pluginID)
	if err != nil {
		return nil, err
	}
	out := make([]PluginTaskState, 0, len(recs))
	for i := range recs {
		out = append(out, *m.toState(&recs[i]))
	}
	return out, nil
}

// CancelTask 取消一个任务；已终态不可再取消。
func (m *TaskManager) CancelTask(ctx context.Context, pluginID, taskID string) error {
	if m.repo == nil {
		return ErrTaskStorageUnavailable
	}
	rec, err := m.repo.Get(ctx, taskID)
	if errors.Is(err, repository.ErrNotFound) {
		return ErrTaskNotFound
	}
	if err != nil {
		return err
	}
	if rec.PluginID != pluginID {
		return ErrTaskNotFound
	}
	if plugin.TerminalTaskState(rec.Status) {
		return ErrTaskAlreadyFinished
	}

	m.mu.Lock()
	cancel, ok := m.cancels[taskID]
	m.mu.Unlock()
	if ok {
		cancel()
	}

	rec.Status = plugin.TaskCancelled
	rec.FinishedAt = time.Now().UTC().Format(time.RFC3339)
	return m.repo.Update(ctx, rec)
}

// RecoverOrphans 宿主启动时收口残留的 queued/running 任务：上一进程已不在，它们永远不会跑完，
// 统一标记为 failed（孤儿），避免前端看到一个永远 running 的任务。
func (m *TaskManager) RecoverOrphans(ctx context.Context) {
	if m.repo == nil {
		return
	}
	recs, err := m.repo.ListActive(ctx)
	if err != nil {
		logger.Warn("recover orphan plugin tasks failed", "module", "service", "action", "recover", "error", err)
		return
	}
	now := time.Now().UTC().Format(time.RFC3339)
	for i := range recs {
		recs[i].Status = plugin.TaskFailed
		recs[i].Error = "宿主重启，任务中断"
		recs[i].FinishedAt = now
		if err := m.repo.Update(ctx, &recs[i]); err != nil {
			logger.Warn("mark orphan task failed", "module", "service", "action", "recover", "task", recs[i].ID, "error", err)
		}
	}
}

// Stop 等待在跑的任务收尾（关闭 base ctx，worker 随超时 / 取消退出）。
func (m *TaskManager) Stop() {
	if m.cancelBase != nil {
		m.cancelBase()
	}
	m.wg.Wait()
}

// enqueue 把任务丢进 worker 池；并发上限由 sem 控制。
func (m *TaskManager) enqueue(id string) {
	m.wg.Add(1)
	go func() {
		defer m.wg.Done()
		m.sem <- struct{}{}
		defer func() { <-m.sem }()
		m.run(id)
	}()
}

// run 在 worker 里执行一次任务：超时 / 取消 / panic 全部隔离到本任务，不影响主流程与其他任务。
func (m *TaskManager) run(id string) {
	rec, err := m.repo.Get(m.baseCtx, id)
	if err != nil {
		return
	}
	if plugin.TerminalTaskState(rec.Status) {
		return
	}

	ctx, cancel := context.WithTimeout(m.baseCtx, m.timeout)
	m.mu.Lock()
	m.cancels[id] = cancel
	m.mu.Unlock()
	defer func() {
		m.mu.Lock()
		delete(m.cancels, id)
		m.mu.Unlock()
		cancel()
	}()

	handler, ok := m.registry.LookupTaskHandler(rec.PluginID, rec.Handler)
	if !ok {
		m.finish(rec, plugin.TaskFailed, "", "任务处理器不存在")
		return
	}

	rec.Status = plugin.TaskRunning
	_ = m.repo.Update(m.baseCtx, rec)

	var result plugin.TaskResult
	var runErr error
	defer func() {
		if p := recover(); p != nil {
			logger.Error("plugin task panic recovered", "module", "service", "action", "run", "task", id, "panic", p)
			m.finish(rec, plugin.TaskFailed, "", "任务 panic: "+stringifyPanic(p))
		}
	}()
	result, runErr = handler.Run(ctx, plugin.TaskRequest{Handler: rec.Handler, Input: json.RawMessage(rec.Input)})

	switch {
	case errors.Is(ctx.Err(), context.Canceled):
		// 主动取消：CancelTask 已经把状态写成 cancelled，这里不覆盖。
		return
	case runErr != nil:
		m.finish(rec, plugin.TaskFailed, "", runErr.Error())
	default:
		output := string(result.Output)
		if len(output) > maxTaskOutputBytes {
			output = output[:maxTaskOutputBytes]
		}
		m.finish(rec, plugin.TaskDone, output, "")
	}
}

// finish 回填终态。
func (m *TaskManager) finish(rec *repository.PluginTask, status, output, errMsg string) {
	rec.Status = status
	rec.Output = output
	rec.Error = errMsg
	rec.Progress = 0
	if plugin.TerminalTaskState(status) {
		rec.FinishedAt = time.Now().UTC().Format(time.RFC3339)
	}
	if err := m.repo.Update(m.baseCtx, rec); err != nil {
		logger.Warn("update plugin task state", "module", "service", "action", "finish", "task", rec.ID, "error", err)
	}
}

func (m *TaskManager) toState(rec *repository.PluginTask) *PluginTaskState {
	out := &PluginTaskState{
		ID:        rec.ID,
		PluginID:  rec.PluginID,
		Handler:   rec.Handler,
		Status:    rec.Status,
		Progress:  rec.Progress,
		CreatedAt: rec.CreatedAt,
		UpdatedAt: rec.UpdatedAt,
	}
	if rec.Output != "" {
		out.Output = json.RawMessage(rec.Output)
	}
	if rec.Error != "" {
		out.Error = rec.Error
	}
	return out
}

func stringifyPanic(p any) string {
	return fmt.Sprint(p)
}

// snowflakeNextID 包一层便于测试替换。
func snowflakeNextID() string {
	return strconv.FormatInt(snowflake.NextID(), 10)
}
