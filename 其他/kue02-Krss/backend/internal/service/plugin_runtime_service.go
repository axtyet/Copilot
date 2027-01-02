package service

import (
	"context"
	"encoding/json"
	"slices"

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
//
// 外部插件声明的 Provider 还过一道通用授权门（不针对具体插件写特判）：
//   - Provider.Caps 里的能力词（以及 kind=translate 隐含的 translate.text）必须已授权；
//   - manifest 声明了 network.hosts 时，声明域名必须全部已授权（没接授权仓储的老部署沿用声明即放行）。
//
// 未过门的 Provider 不下发给前端：AI 设置等消费方只会看到「已安装且已授权」的插件通道。
func (s *pluginService) Providers(ctx context.Context, kind string) ([]ProviderInfo, error) {
	if s.providers == nil {
		return []ProviderInfo{}, nil
	}
	list, err := s.providers.Providers(ctx, kind)
	if err != nil {
		return nil, err
	}
	out := make([]ProviderInfo, 0, len(list))
	for _, info := range list {
		if s.providerAuthorized(ctx, info) {
			out = append(out, info)
		}
	}
	return out, nil
}

// providerKindPermission 各类 Provider 必须持有的权限词（描述符 Caps 漏写时补齐检查；
// 与 sdk/plugin providers_extra.go / translate.go 同源）。
var providerKindRequiredPermission = map[string]string{
	plugin.ProviderKindTranslate: plugin.PermissionTranslateText,
	plugin.ProviderKindSummary:   plugin.PermissionSummaryGenerate,
	plugin.ProviderKindQuality:   plugin.PermissionQualityJudge,
	plugin.ProviderKindClassify:  plugin.PermissionClassifyTag,
	plugin.ProviderKindASR:       plugin.PermissionASRTranscribe,
	plugin.ProviderKindTheme:     plugin.PermissionThemeWrite,
	plugin.ProviderKindNotify:    plugin.PermissionNotifySend,
	plugin.ProviderKindEmbedding: plugin.PermissionEmbeddingGenerate,
}

// providerAuthorized 判断一个 Provider 当前是否满足授权前提（通用规则，不给任何插件开特例）。
func (s *pluginService) providerAuthorized(ctx context.Context, info ProviderInfo) bool {
	required := info.Caps
	if perm, ok := providerKindRequiredPermission[info.Kind]; ok && !slices.Contains(required, perm) {
		required = append(append([]string(nil), required...), perm)
	}
	for _, capWord := range required {
		if !plugin.IsValidPermission(capWord) {
			continue
		}
		if !s.PermissionGranted(ctx, info.PluginID, capWord) {
			return false
		}
	}
	if s.grants == nil {
		return true
	}
	_, _, declaredHosts, _, _, builtin, ok := s.declaredPluginGrants(ctx, info.PluginID)
	if !ok {
		// 注册表里找不到声明（已卸载 / 停用的残留）→ 不下发，避免展示点不通的通道。
		return false
	}
	if builtin || len(declaredHosts) == 0 {
		return true
	}
	_, grantedHosts, _, _, err := s.grantRows(ctx, info.PluginID)
	if err != nil {
		return false
	}
	for _, host := range declaredHosts {
		if !slices.Contains(grantedHosts, host) {
			return false
		}
	}
	return true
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
