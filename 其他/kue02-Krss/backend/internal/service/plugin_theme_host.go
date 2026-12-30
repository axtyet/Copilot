package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"

	"github.com/kue02/krss/sdk/plugin"
)

// 宿主主题库访问（插件 token 域，theme:read / theme.write）。
//
// 主题库存于设置项 `ui.theme_library`（键与上限复用 settings_service 既有常量），
// 形状 `{ "themes": [{id,name,mode,source,tokens,importedAt}, ...] }`。
// 这里复用设置仓储读写，不另起存储；内置主题（light/stone/leaf/dark/nord-dark）不在库里，
// 也禁止经此删除（既有「只删导入主题」语义）。

// pluginBuiltinThemeIDs 内置主题 id（防御性删除保护；库里本就不含它们）。
var pluginBuiltinThemeIDs = map[string]struct{}{
	"light": {}, "stone": {}, "leaf": {}, "dark": {}, "nord-dark": {},
}

// ErrPluginThemeBuiltinProtected 内置主题不可删除。
var ErrPluginThemeBuiltinProtected = errors.New("内置主题不可删除")

// themeLibraryBlob 主题库原始 JSON 形状。
type themeLibraryBlob struct {
	Themes []map[string]any `json:"themes"`
}

// readThemeLibrary 读取并解析主题库；空 / 坏 JSON 回空库（不报错，与既有设置读取口径一致）。
func (s *pluginService) readThemeLibrary(ctx context.Context) (themeLibraryBlob, error) {
	blob := themeLibraryBlob{Themes: []map[string]any{}}
	if s.settings == nil {
		return blob, nil
	}
	setting, err := s.settings.Get(ctx, keyUIThemeLibrary)
	if err != nil {
		return blob, err
	}
	if setting == nil || setting.Value == "" {
		return blob, nil
	}
	if err := json.Unmarshal([]byte(setting.Value), &blob); err != nil {
		// 库里是坏 JSON：按空库处理，不把旧配置读崩。
		blob.Themes = []map[string]any{}
		return blob, nil
	}
	if blob.Themes == nil {
		blob.Themes = []map[string]any{}
	}
	return blob, nil
}

// writeThemeLibrary 回写主题库（大小上限保护）。
func (s *pluginService) writeThemeLibrary(ctx context.Context, blob themeLibraryBlob) error {
	if s.settings == nil {
		return ErrPluginHostDataUnavailable
	}
	encoded, err := json.Marshal(blob)
	if err != nil {
		return fmt.Errorf("marshal theme library: %w", err)
	}
	if len(encoded) > maxUIThemeLibraryBytes {
		return fmt.Errorf("%w: 主题库超出 %d 字节", ErrInvalid, maxUIThemeLibraryBytes)
	}
	return s.settings.Set(ctx, keyUIThemeLibrary, string(encoded))
}

// PluginHostThemes 列出主题库条目（gate theme:read）。
func (s *pluginService) PluginHostThemes(ctx context.Context, pluginID string) ([]plugin.HostTheme, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, plugin.PermissionThemeRead); err != nil {
		return nil, err
	}
	blob, err := s.readThemeLibrary(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]plugin.HostTheme, 0, len(blob.Themes))
	for _, item := range blob.Themes {
		out = append(out, plugin.HostTheme{
			ID:      themeString(item, "id"),
			Name:    themeString(item, "name"),
			Mode:    themeString(item, "mode"),
			Builtin: false,
		})
	}
	return out, nil
}

// PluginHostTheme 读取单条主题详情（gate theme:read）。
func (s *pluginService) PluginHostTheme(ctx context.Context, pluginID, themeID string) (plugin.HostThemeDetail, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, plugin.PermissionThemeRead); err != nil {
		return plugin.HostThemeDetail{}, err
	}
	blob, err := s.readThemeLibrary(ctx)
	if err != nil {
		return plugin.HostThemeDetail{}, err
	}
	for _, item := range blob.Themes {
		if themeString(item, "id") == themeID {
			return plugin.HostThemeDetail{
				HostTheme: plugin.HostTheme{
					ID:      themeString(item, "id"),
					Name:    themeString(item, "name"),
					Mode:    themeString(item, "mode"),
					Builtin: false,
				},
				Detail: item,
			}, nil
		}
	}
	return plugin.HostThemeDetail{}, ErrNotFound
}

// PluginHostDeleteTheme 删除一条导入主题（gate theme.write；内置主题不可删）。
func (s *pluginService) PluginHostDeleteTheme(ctx context.Context, pluginID, themeID string) error {
	if _, _, err := s.hostPermission(ctx, pluginID, plugin.PermissionThemeWrite); err != nil {
		return err
	}
	if _, protected := pluginBuiltinThemeIDs[themeID]; protected {
		return ErrPluginThemeBuiltinProtected
	}
	blob, err := s.readThemeLibrary(ctx)
	if err != nil {
		return err
	}
	kept := blob.Themes[:0:0]
	found := false
	for _, item := range blob.Themes {
		if themeString(item, "id") == themeID {
			found = true
			continue
		}
		kept = append(kept, item)
	}
	if !found {
		return ErrNotFound
	}
	blob.Themes = kept
	return s.writeThemeLibrary(ctx, blob)
}

// themeString 从主题对象里取字符串字段；缺省 / 类型不符回落空串。
func themeString(item map[string]any, key string) string {
	if v, ok := item[key].(string); ok {
		return v
	}
	return ""
}
