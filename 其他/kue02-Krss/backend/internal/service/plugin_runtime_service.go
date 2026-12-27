package service

import (
	"context"
	"encoding/json"

	"github.com/kue02/krss/sdk/plugin"
)

// 运行时扩展（P4-3 异步任务 / P4-4 Provider / P4-5 流水线）委托到子服务。
// 与既有 net / data 能力同一取舍：不往 PluginService 大接口加方法，handler 用类型断言取。

// WithTaskManager 挂上异步任务调度器（P4-3）。
func WithTaskManager(m *TaskManager) PluginServiceOption {
	return func(s *pluginService) { s.tasks = m }
}

// WithProviderService 挂上 Provider 注册表宿主侧（P4-4）。
func WithProviderService(p ProviderService) PluginServiceOption {
	return func(s *pluginService) { s.providers = p }
}

// WithPipelineRunner 挂上流水线编排器（P4-5）。
func WithPipelineRunner(p *PipelineRunner) PluginServiceOption {
	return func(s *pluginService) { s.pipeline = p }
}

// ---- 异步任务（P4-3）----

// SubmitTask 提交后台任务。
func (s *pluginService) SubmitTask(ctx context.Context, pluginID, handler string, input json.RawMessage) (*PluginTaskState, error) {
	if s.tasks == nil {
		return nil, ErrTaskStorageUnavailable
	}
	return s.tasks.SubmitTask(ctx, pluginID, handler, input)
}

// GetTask 查任务状态（归属校验在任务服务内）。
func (s *pluginService) GetTask(ctx context.Context, pluginID, taskID string) (*PluginTaskState, error) {
	if s.tasks == nil {
		return nil, ErrTaskStorageUnavailable
	}
	return s.tasks.GetTask(ctx, pluginID, taskID)
}

// ListTasks 列一个插件的任务。
func (s *pluginService) ListTasks(ctx context.Context, pluginID string) ([]PluginTaskState, error) {
	if s.tasks == nil {
		return nil, ErrTaskStorageUnavailable
	}
	return s.tasks.ListTasks(ctx, pluginID)
}

// CancelTask 取消任务。
func (s *pluginService) CancelTask(ctx context.Context, pluginID, taskID string) error {
	if s.tasks == nil {
		return ErrTaskStorageUnavailable
	}
	return s.tasks.CancelTask(ctx, pluginID, taskID)
}

// ---- Provider 注册表（P4-4）----

// Providers 列出当前可用 Provider（可按 kind 过滤）。
func (s *pluginService) Providers(ctx context.Context, kind string) ([]ProviderInfo, error) {
	if s.providers == nil {
		return []ProviderInfo{}, nil
	}
	return s.providers.Providers(ctx, kind)
}

// SelectProvider 选择某类生效的 Provider。
func (s *pluginService) SelectProvider(ctx context.Context, kind, pluginID, id string) error {
	if s.providers == nil {
		return ErrInvalid
	}
	return s.providers.SelectProvider(ctx, kind, pluginID, id)
}

// SelectedProvider 解析当前生效的 Provider（消失则回落 nil）。
func (s *pluginService) SelectedProvider(ctx context.Context, kind string) (*plugin.ProviderRef, error) {
	if s.providers == nil {
		return nil, nil
	}
	return s.providers.SelectedProvider(ctx, kind)
}

// PipelineRunner 暴露流水线编排器给入库 / 阅读链路复用（P4-5）。
func (s *pluginService) PipelineRunner() *PipelineRunner { return s.pipeline }
