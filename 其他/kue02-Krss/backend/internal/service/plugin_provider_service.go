package service

import (
	"context"
	"encoding/json"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
)

// Provider 注册表宿主侧（P4-4）：收集各插件声明的 Provider，按 kind 持久化用户选择；
// 选中的 Provider 若随插件停用 / 卸载 / 重载消失，选择回落安全值（空），不保留指向死进程的引用。

// ProviderInfo 对外（设置页）的一个 Provider 选项。
type ProviderInfo struct {
	Kind     string         `json:"kind"`
	PluginID string         `json:"pluginId"`
	ID       string         `json:"id"`
	Label    string         `json:"label"`
	Icon     string         `json:"icon,omitempty"`
	Fields   []plugin.Field `json:"fields,omitempty"`
	Caps     []string       `json:"caps,omitempty"`
	Order    int            `json:"order"`
	Selected bool           `json:"selected"`
}

// ProviderService Provider 选择与解析。
type ProviderService interface {
	// Providers 列出某一类（kind 为空 = 全部）当前可用 Provider，附带当前选中项标记。
	Providers(ctx context.Context, kind string) ([]ProviderInfo, error)
	// SelectProvider 选择某一类生效的 Provider（校验它确实存在于当前可用清单）。
	SelectProvider(ctx context.Context, kind, pluginID, id string) error
	// SelectedProvider 解析某一类当前生效的 Provider；选中项已消失 ⇒ 返回 nil（安全回落）。
	SelectedProvider(ctx context.Context, kind string) (*plugin.ProviderRef, error)
	// ClearProviderByKind 清除某一类的显式选择（回到「唯一 Provider 自动生效」的默认回落）。
	ClearProviderByKind(ctx context.Context, kind string) error
}

type providerService struct {
	registry *plugin.Registry
	settings repository.SettingsRepository
}

// NewProviderService 造 Provider 服务。settings 可为 nil（不落选择，只读当前清单）。
func NewProviderService(registry *plugin.Registry, settings repository.SettingsRepository) ProviderService {
	return &providerService{registry: registry, settings: settings}
}

func providerSettingKey(kind string) string {
	return "plugin.provider." + strings.TrimSpace(kind)
}

// Providers 收集当前可用 Provider。
func (s *providerService) Providers(_ context.Context, kind string) ([]ProviderInfo, error) {
	kind = strings.TrimSpace(kind)
	selected, _ := s.SelectedProvider(context.Background(), kind)

	entries := s.registry.Providers()
	out := make([]ProviderInfo, 0, len(entries))
	for _, e := range entries {
		if kind != "" && e.Desc.Kind != kind {
			continue
		}
		icon := ""
		if meta, ok := s.registry.Meta(e.PluginID); ok {
			icon = meta.Icon
		}
		info := ProviderInfo{
			Kind:     e.Desc.Kind,
			PluginID: e.PluginID,
			ID:       e.Desc.ID,
			Label:    e.Desc.Label,
			Icon:     icon,
			Fields:   e.Desc.Fields,
			Caps:     e.Desc.Caps,
			Order:    e.Desc.Order,
		}
		if selected != nil && selected.PluginID == e.PluginID && selected.ID == e.Desc.ID {
			info.Selected = true
		}
		out = append(out, info)
	}
	return out, nil
}

// SelectProvider 校验并落库选择。
func (s *providerService) SelectProvider(ctx context.Context, kind, pluginID, id string) error {
	kind = strings.TrimSpace(kind)
	pluginID = strings.TrimSpace(pluginID)
	id = strings.TrimSpace(id)
	if kind == "" || pluginID == "" || id == "" {
		return ErrInvalid
	}
	found := false
	for _, e := range s.registry.Providers() {
		if e.Desc.Kind == kind && e.PluginID == pluginID && e.Desc.ID == id {
			found = true
			break
		}
	}
	if !found {
		return ErrPluginCapabilityUnknown
	}
	if s.settings == nil {
		return nil
	}
	ref := plugin.ProviderRef{Kind: kind, PluginID: pluginID, ID: id}
	raw, err := json.Marshal(ref)
	if err != nil {
		return err
	}
	return s.settings.Set(ctx, providerSettingKey(kind), string(raw))
}

// ClearProviderByKind 清除某一类的显式选择。
func (s *providerService) ClearProviderByKind(ctx context.Context, kind string) error {
	kind = strings.TrimSpace(kind)
	if kind == "" {
		return ErrInvalid
	}
	if s.settings == nil {
		return nil
	}
	return s.settings.Delete(ctx, providerSettingKey(kind))
}

// SelectedProvider 读已保存的选择并校验仍可用；不可用 / 未保存 ⇒ nil。
func (s *providerService) SelectedProvider(_ context.Context, kind string) (*plugin.ProviderRef, error) {
	kind = strings.TrimSpace(kind)
	if kind == "" || s.settings == nil {
		return nil, nil
	}
	setting, err := s.settings.Get(context.Background(), providerSettingKey(kind))
	if err != nil {
		return nil, err
	}
	if setting == nil || strings.TrimSpace(setting.Value) == "" {
		// 该类目只有一个可用 Provider 时无需用户显式选择，直接生效（如单个同步源插件）。
		return s.soleProvider(kind), nil
	}
	var ref plugin.ProviderRef
	if err := json.Unmarshal([]byte(setting.Value), &ref); err != nil {
		// 旧值坏了：按空处理（安全回落），不阻塞。
		return s.soleProvider(kind), nil
	}
	for _, e := range s.registry.Providers() {
		if e.Desc.Kind == ref.Kind && e.PluginID == ref.PluginID && e.Desc.ID == ref.ID {
			return &ref, nil
		}
	}
	return nil, nil
}

// soleProvider 某一类当前只有一个可用 Provider 时返回它，否则 nil。
func (s *providerService) soleProvider(kind string) *plugin.ProviderRef {
	var sole *plugin.ProviderRef
	for _, e := range s.registry.Providers() {
		if e.Desc.Kind != kind {
			continue
		}
		if sole != nil {
			return nil
		}
		sole = &plugin.ProviderRef{Kind: e.Desc.Kind, PluginID: e.PluginID, ID: e.Desc.ID}
	}
	return sole
}
