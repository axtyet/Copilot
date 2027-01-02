package service

import (
	"context"
	"encoding/json"
	"errors"
	"sync"

	"github.com/kue02/krss/sdk/plugin"
)

// 通用「选中 Provider」派发器（P4-4 扩展类别：summary / quality / classify / asr / theme / notify）。
//
// 与 translate.text 同一套模型：宿主在业务点拿到选中 Provider → 经能力派发入口调插件；
// 未选中 / 描述符消失 / 插件失败或超时时回落内置逻辑（零回归）。本派发器只负责「解析选中引用
// → 校验描述符 → 派发」，不解释各类别的业务语义。

// ErrNoProviderSelected 当前类别没有生效的选中 Provider（调用方按回落内置处理）。
var ErrNoProviderSelected = errors.New("no provider selected")

// providerKindPermission kind → 能力权限词（与 capabilityWords / permissionTable 同源）。
func providerKindPermission(kind string) string {
	switch kind {
	case plugin.ProviderKindSummary:
		return plugin.PermissionSummaryGenerate
	case plugin.ProviderKindQuality:
		return plugin.PermissionQualityJudge
	case plugin.ProviderKindClassify:
		return plugin.PermissionClassifyTag
	case plugin.ProviderKindASR:
		return plugin.PermissionASRTranscribe
	case plugin.ProviderKindTheme:
		return plugin.PermissionThemeWrite
	case plugin.ProviderKindNotify:
		return plugin.PermissionNotifySend
	case plugin.ProviderKindEmbedding:
		return plugin.PermissionEmbeddingGenerate
	case plugin.ProviderKindMemory:
		return plugin.PermissionMemoryContext
	}
	return ""
}

// ProviderInvoker 选中 Provider 的通用派发接口。
type ProviderInvoker interface {
	// Invoke 派发一次请求；payload 会被序列化成 JSON 交给插件。未选中 / 描述符消失返回
	// ErrNoProviderSelected；插件侧错误原样上抛，由调用方决定回落策略。
	Invoke(ctx context.Context, kind string, payload any) (plugin.CapabilityResult, error)
	// HasSelected 该类别是否有生效的选中 Provider（只读判断，便于调用方决定是否走插件路径）。
	HasSelected(ctx context.Context, kind string) bool
}

type providerInvoker struct {
	providers ProviderService
	// invoke 能力派发（宿主侧带权限门禁 + 错误隔离），通常接 pluginService.InvokeCapability。
	invoke func(ctx context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error)
}

// NewProviderInvoker 造派发器；providers / invoke 为 nil 时返回恒空派发器（零回归）。
func NewProviderInvoker(providers ProviderService, invoke func(ctx context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error)) ProviderInvoker {
	return &providerInvoker{providers: providers, invoke: invoke}
}

func (p *providerInvoker) SelectedRef(ctx context.Context, kind string) (*plugin.ProviderRef, error) {
	if p == nil || p.providers == nil {
		return nil, ErrNoProviderSelected
	}
	ref, err := p.providers.SelectedProvider(ctx, kind)
	if err != nil || ref == nil {
		return nil, ErrNoProviderSelected
	}
	if providerKindPermission(kind) == "" {
		return nil, ErrNoProviderSelected
	}
	return ref, nil
}

func (p *providerInvoker) HasSelected(ctx context.Context, kind string) bool {
	if p == nil || p.providers == nil {
		return false
	}
	ref, err := p.providers.SelectedProvider(ctx, kind)
	return err == nil && ref != nil && providerKindPermission(kind) != ""
}

func (p *providerInvoker) Invoke(ctx context.Context, kind string, payload any) (plugin.CapabilityResult, error) {
	if p == nil || p.invoke == nil {
		return plugin.CapabilityResult{}, ErrNoProviderSelected
	}
	ref, err := p.SelectedRef(ctx, kind)
	if err != nil {
		return plugin.CapabilityResult{}, err
	}
	perm := providerKindPermission(kind)
	raw, err := json.Marshal(payload)
	if err != nil {
		return plugin.CapabilityResult{}, err
	}
	return p.invoke(ctx, ref.PluginID, perm, raw)
}

// ---- 包级装配（main.go 启动时调一次；传 nil 复位，供测试用）----

var (
	providerInvokerMu sync.RWMutex
	providerInvokerFn ProviderInvoker
)

// SetProviderInvoker 装配宿主侧通用 Provider 派发器（main.go 调用；传 nil 复位）。
func SetProviderInvoker(fn ProviderInvoker) {
	providerInvokerMu.Lock()
	providerInvokerFn = fn
	providerInvokerMu.Unlock()
}

// ProviderInvokerFn 取当前装配的派发器；未装配返回恒空派发器（调用方零回归）。
func ProviderInvokerFn() ProviderInvoker {
	providerInvokerMu.RLock()
	fn := providerInvokerFn
	providerInvokerMu.RUnlock()
	if fn == nil {
		return NewProviderInvoker(nil, nil)
	}
	return fn
}
