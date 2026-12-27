package service

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
)

// 契约 v2 §3.1 manifest 形状：settings 是 {"version":1,"schema":{"groups":[...]}}。
// 宿主 pluginManifest.Settings 必须能穿透嵌套的 schema 层读到 groups，否则前端会 fallback 到 legacy。
func TestReadManifestLocked_CarriesNestedSettingsSchema(t *testing.T) {
	pluginsDir := t.TempDir()
	dir := filepath.Join(pluginsDir, "rsshub")
	require.NoError(t, os.MkdirAll(dir, 0o755))

	manifestJSON := `{
		"id": "rsshub",
		"name": "RSSHub",
		"version": "1.0.0",
		"transport": "http",
		"settings": {
			"version": 1,
			"schema": {
				"groups": [
					{"id": "connection", "fields": [{"type": "text", "key": "base_url"}]},
					{"id": "interactive", "fields": [{"type": "password", "key": "access_key", "secret": true}],
					 "actions": [{"id": "apply", "label": "换到该实例"}]}
				]
			}
		}
	}`
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifestJSON), 0o644))

	h := NewPluginHost(plugin.NewRegistry(), nil, pluginsDir)
	manifest, err := h.readManifestLocked("rsshub")
	require.NoError(t, err)

	require.NotNil(t, manifest.Settings, "manifest.settings 必须解析出 SettingsSchema")
	require.Len(t, manifest.Settings.Groups, 2, "嵌套 settings.schema.groups 必须被读入")
	require.Equal(t, "connection", manifest.Settings.Groups[0].ID)
	require.Equal(t, "interactive", manifest.Settings.Groups[1].ID)

	// 宿主下游拿到的 groups 也要非空：掩码键 + 动作归一。
	meta := plugin.Meta{ID: "rsshub", Settings: manifest.Settings}
	require.Contains(t, plugin.SchemaSecretKeys(meta), "plugin.rsshub.access_key")
	contribs := plugin.SchemaActionsToContributions("rsshub", manifest.Settings.Groups)
	require.Len(t, contribs, 1)
	require.Equal(t, "settings.interactive.apply", contribs[0].ID)
}
