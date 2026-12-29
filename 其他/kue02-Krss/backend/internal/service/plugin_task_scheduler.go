package service

import (
	"context"
	"encoding/json"
	"sync"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

// 周期任务调度器（§2.6）：宿主遍历已启用、注册了合法 TaskSchedule 的任务处理器，
// 到期复用既有 TaskManager.SubmitTask 提交空 input {} 的后台任务；不新造队列。
//
// 到期条件（同时满足）：
//   - 无同 (plugin, handler) 的 queued/running 任务；
//   - plugin_tasks 表中该 handler 最新一条任务距今 >= interval；
//   - 从未跑过时：RunOnStart=true 立即提交一次，否则从进程内首次见到该 handler 起等一个 interval。
//
// 重启后按 DB 最新任务时间恢复节奏，不提前补跑；提交失败只记日志，不崩主流程。

// defaultTaskSchedulerTick 调度扫描间隔（测试可注入更短的值）。
const defaultTaskSchedulerTick = 5 * time.Second

// taskSubmitter 提交后台任务的最小接口（*TaskManager.SubmitTask 满足）。
type taskSubmitter interface {
	SubmitTask(ctx context.Context, pluginID, handler string, input json.RawMessage) (*PluginTaskState, error)
}

// PluginTaskSchedulerOption 调度器可选装配。
type PluginTaskSchedulerOption func(*PluginTaskScheduler)

// WithTaskSchedulerTick 覆盖扫描间隔（默认 5s；测试注入小值避免等待）。
func WithTaskSchedulerTick(d time.Duration) PluginTaskSchedulerOption {
	return func(s *PluginTaskScheduler) {
		if d > 0 {
			s.tick = d
		}
	}
}

// WithTaskSchedulerClock 注入时钟（测试假时钟；默认 time.Now）。
func WithTaskSchedulerClock(clock func() time.Time) PluginTaskSchedulerOption {
	return func(s *PluginTaskScheduler) {
		if clock != nil {
			s.clock = clock
		}
	}
}

// PluginTaskScheduler 周期任务调度器。
type PluginTaskScheduler struct {
	registry *plugin.Registry
	submit   taskSubmitter
	repo     repository.PluginTaskRepository

	tick  time.Duration
	clock func() time.Time

	mu sync.Mutex
	// seen 进程内首次见到 (plugin|handler) 的时间：RunOnStart=false 且从未跑过时，从这里起算一个 interval。
	seen map[string]time.Time

	baseCtx    context.Context
	cancelBase context.CancelFunc
	wg         sync.WaitGroup
}

// NewPluginTaskScheduler 造调度器。repo/submit 可为 nil（部署不接任务存储时调度器空转）。
func NewPluginTaskScheduler(registry *plugin.Registry, submit taskSubmitter, repo repository.PluginTaskRepository, opts ...PluginTaskSchedulerOption) *PluginTaskScheduler {
	base, cancel := context.WithCancel(context.Background())
	s := &PluginTaskScheduler{
		registry:   registry,
		submit:     submit,
		repo:       repo,
		tick:       defaultTaskSchedulerTick,
		clock:      time.Now,
		seen:       make(map[string]time.Time),
		baseCtx:    base,
		cancelBase: cancel,
	}
	for _, opt := range opts {
		opt(s)
	}
	return s
}

// Start 启动后台扫描循环（非阻塞）。
func (s *PluginTaskScheduler) Start() {
	if s == nil {
		return
	}
	s.wg.Add(1)
	go s.loop()
}

// Stop 退出循环并等待收尾；可重复调用。
func (s *PluginTaskScheduler) Stop() {
	if s == nil {
		return
	}
	if s.cancelBase != nil {
		s.cancelBase()
	}
	s.wg.Wait()
}

// loop 先跑一轮，再按 tick 周期扫描；ctx 取消即退出。
func (s *PluginTaskScheduler) loop() {
	defer s.wg.Done()
	s.ScanOnce(s.baseCtx)
	ticker := time.NewTicker(s.tick)
	defer ticker.Stop()
	for {
		select {
		case <-s.baseCtx.Done():
			return
		case <-ticker.C:
			s.ScanOnce(s.baseCtx)
		}
	}
}

// ScanOnce 单轮扫描：遍历候选处理器并按到期条件提交。导出供测试直接调用。
func (s *PluginTaskScheduler) ScanOnce(ctx context.Context) {
	if s == nil || s.registry == nil || s.submit == nil || s.repo == nil {
		return
	}
	now := s.clock().UTC()
	for _, desc := range s.registry.TaskDescriptors() {
		select {
		case <-ctx.Done():
			return
		default:
		}
		if desc.Schedule == nil || !desc.Schedule.Valid() {
			continue
		}
		// TaskDescriptors 只收已启用插件，这里再兜底一次（启停位在扫描间可能变化）。
		if !s.registry.Enabled(desc.PluginID) {
			continue
		}
		key := desc.PluginID + "|" + desc.ID
		if s.hasActiveTask(ctx, desc.PluginID, desc.ID) {
			continue
		}
		interval := time.Duration(desc.Schedule.IntervalSeconds) * time.Second
		last, ok, err := s.latestTask(ctx, desc.PluginID, desc.ID)
		if err != nil {
			// 仓储查询失败：本轮跳过，不据此判定为从未跑过而重复提交。
			continue
		}
		if !ok {
			// 从未跑过：RunOnStart 立即提交；否则从首次见到起等一个 interval。
			if desc.Schedule.RunOnStart {
				s.submitOne(ctx, desc, "runOnStart")
				s.clearSeen(key)
			} else if seen, hasSeen := s.seenAt(key); !hasSeen {
				s.markSeenOnce(key, now)
			} else if now.Sub(seen) >= interval {
				s.submitOne(ctx, desc, "firstSeen")
				s.clearSeen(key)
			}
			continue
		}
		lastAt := parseTaskCreatedAt(last.CreatedAt)
		if now.Sub(lastAt) >= interval {
			s.submitOne(ctx, desc, "interval")
			s.clearSeen(key)
			continue
		}
		// 有历史任务但未到期：不参与首次见到起算的等待。
		s.clearSeen(key)
	}
}

// hasActiveTask 是否存在同 (plugin, handler) 的 queued/running 任务（避免重叠提交）。
func (s *PluginTaskScheduler) hasActiveTask(ctx context.Context, pluginID, handler string) bool {
	active, err := s.repo.ListActive(ctx)
	if err != nil {
		logger.Warn("list active plugin tasks for scheduler", "module", "service", "action", "task-scheduler", "pluginId", pluginID, "handler", handler, "error", err)
		return true
	}
	for i := range active {
		if active[i].PluginID == pluginID && active[i].Handler == handler {
			return true
		}
	}
	return false
}

// latestTask 取该 handler 最新一条任务（ListByPlugin 已按 created_at 倒序）。
func (s *PluginTaskScheduler) latestTask(ctx context.Context, pluginID, handler string) (*repository.PluginTask, bool, error) {
	tasks, err := s.repo.ListByPlugin(ctx, pluginID)
	if err != nil {
		logger.Warn("list plugin tasks for scheduler", "module", "service", "action", "task-scheduler", "pluginId", pluginID, "handler", handler, "error", err)
		return nil, false, err
	}
	for i := range tasks {
		if tasks[i].Handler == handler {
			return &tasks[i], true, nil
		}
	}
	return nil, false, nil
}

// submitOne 复用既有 SubmitTask 提交空 input {}；失败只记日志，不中断扫描。
func (s *PluginTaskScheduler) submitOne(ctx context.Context, desc plugin.TaskDescriptor, reason string) {
	if _, err := s.submit.SubmitTask(ctx, desc.PluginID, desc.ID, json.RawMessage(`{}`)); err != nil {
		logger.Warn("plugin scheduled task submit failed",
			"module", "service", "action", "task-scheduler", "reason", reason,
			"pluginId", desc.PluginID, "handler", desc.ID, "error", err)
		return
	}
	logger.Info("plugin scheduled task submitted",
		"module", "service", "action", "task-scheduler", "reason", reason,
		"pluginId", desc.PluginID, "handler", desc.ID)
}

func (s *PluginTaskScheduler) markSeenOnce(key string, now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, ok := s.seen[key]; !ok {
		s.seen[key] = now
	}
}

func (s *PluginTaskScheduler) clearSeen(key string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.seen, key)
}

// seenAt 取进程内首次见到时间；第二返回值为 false 表示还没见过。
func (s *PluginTaskScheduler) seenAt(key string) (time.Time, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	t, ok := s.seen[key]
	return t, ok
}

// parseTaskCreatedAt 解析任务创建时间；空串 / 解析失败返回零值（按最早处理，避免时钟异常卡死调度）。
func parseTaskCreatedAt(raw string) time.Time {
	if raw == "" {
		return time.Time{}
	}
	t, err := time.Parse(time.RFC3339, raw)
	if err != nil {
		return time.Time{}
	}
	return t
}
