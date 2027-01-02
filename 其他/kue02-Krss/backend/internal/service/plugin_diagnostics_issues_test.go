package service

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"
)

// TestDiagnosticIssues_EmptyArrayIsSerializedAsEmpty 无问题时 Issues 序列化为 []，不是 null。
func TestDiagnosticIssues_EmptyArrayIsSerializedAsEmpty(t *testing.T) {
	diag := &PluginDiagnostics{Issues: []PluginDiagnosticIssue{}}
	raw, err := json.Marshal(diag)
	require.NoError(t, err)
	require.Contains(t, string(raw), `"issues":[]`)
}

// TestBuildDiagnosticIssues_CoverMajorCodes 覆盖主要 code 路径：权限 / 接管 / 兼容 / 依赖 / area / 图标。
// 数据来源全部来自磁盘 manifest 与既有解析结果；Params 不含文件系统绝对路径。
func TestBuildDiagnosticIssues_CoverMajorCodes(t *testing.T) {
	dir, err := os.MkdirTemp("", "krss-diag-issues-*")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })

	pluginID := "demo.plugin"
	pluginDir := filepath.Join(dir, pluginID)
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))

	manifest := map[string]any{
		"id":   pluginID,
		"name": "Demo",
		"icon": "icons/missing.svg",
		"badges": []any{
			map[string]any{"id": "v", "icon": "icons/also-missing.png"},
		},
		"areas": []any{
			map[string]any{"area": "nope.place"}, // 目录里没有的 area → unsupported
			map[string]any{"area": "views"},      // 旧轨位置 → not_unified
			map[string]any{"area": "settings.general", "id": "", "title": map[string]any{"text": "x"}}, // 归一失败 → dropped
		},
	}
	raw, err := json.Marshal(manifest)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, pluginManifestFile), raw, 0o644))

	reg := plugin.NewRegistry()
	host := NewPluginHost(reg, nil, dir)
	svc := &pluginService{registry: reg, host: host}

	diag := &PluginDiagnostics{
		Permissions: PluginDiagnosticsPermission{
			Missing:      []string{"network"},
			Unknown:      []string{"comments.read"},
			HostsMissing: []string{"example.com"},
		},
		Replaces: PluginDiagnosticsReplaces{Unknown: []string{"old-panel"}},
		Compatibility: PluginCompatibility{Issues: []PluginCompatIssue{
			{Code: PluginCompatHostTooOld, RequiredVersion: "1.5.0", CurrentVersion: "1.4.9"},
			{Code: PluginCompatSDKMajor, RequiredVersion: "0.2.0", CurrentVersion: "0.1.7"},
		}},
		Dependencies: []PluginDependencyStatus{
			{ID: "dep-a", Code: PluginDependencyMissing, Satisfied: false},
			{ID: "dep-b", Code: PluginDependencyDisabled, Satisfied: false},
			{ID: "dep-c", Code: PluginDependencyVersion, Satisfied: false}, // 版本不足不记 issue
		},
	}

	issues := svc.buildDiagnosticIssues(plugin.CatalogItem{Meta: plugin.Meta{ID: pluginID}}, diag)

	codes := map[string]int{}
	for _, iss := range issues {
		codes[iss.Code]++
	}

	expected := []string{
		DiagnosticPermissionMissing,
		DiagnosticPermissionUnknown,
		DiagnosticPermissionHostMissing,
		DiagnosticReplacesUnknown,
		DiagnosticCompatHostOlder,
		DiagnosticCompatSDKNewer,
		DiagnosticDependencyMissing,
		DiagnosticDependencyDisabled,
		DiagnosticAreaUnsupported,
		DiagnosticAreaNotUnified,
		DiagnosticAreaDropped,
		DiagnosticIconMissing,
	}
	for _, code := range expected {
		require.GreaterOrEqual(t, codes[code], 1, "缺少诊断 code: %s", code)
	}
	require.Zero(t, codes[DiagnosticCapabilityMismatch], "运行态自报拿不到，不应造假")

	// 图标问题两条：manifest.icon + badge icon。
	require.Equal(t, 2, codes[DiagnosticIconMissing])

	// 隐私红线：Params 不放绝对路径 / 凭证。
	for _, iss := range issues {
		for k, v := range iss.Params {
			require.NotContains(t, v, dir, "参数 %s 不能含文件系统路径", k)
		}
	}

	// area.dropped 带 detail 原因。
	var dropped *PluginDiagnosticIssue
	for i := range issues {
		if issues[i].Code == DiagnosticAreaDropped {
			dropped = &issues[i]
		}
	}
	require.NotNil(t, dropped)
	require.Equal(t, "settings.general", dropped.Params["area"])
	require.NotEmpty(t, dropped.Params["detail"])
}

// diagReportedPlugin 最小注册表插件：只暴露运行态自报能力清单（供 capability.mismatch 比对）。
type diagReportedPlugin struct {
	meta     plugin.Meta
	reported []string
}

func (p *diagReportedPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *diagReportedPlugin) Actions() []plugin.Action                   { return nil }
func (p *diagReportedPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *diagReportedPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *diagReportedPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *diagReportedPlugin) ReportedCapabilities() []string             { return p.reported }

// writeDiagManifest 在临时插件目录写一份 plugin.json。
func writeDiagManifest(t *testing.T, dir, pluginID string, manifest map[string]any) {
	t.Helper()
	pluginDir := filepath.Join(dir, pluginID)
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))
	raw, err := json.Marshal(manifest)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(pluginDir, pluginManifestFile), raw, 0o644))
}

// TestBuildDiagnosticIssues_CapabilityMismatch manifest.capabilities 与运行态自报不一致 ⇒ 一条 capability.mismatch。
func TestBuildDiagnosticIssues_CapabilityMismatch(t *testing.T) {
	dir, err := os.MkdirTemp("", "krss-diag-mismatch-*")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })

	pluginID := "demo.plugin"
	writeDiagManifest(t, dir, pluginID, map[string]any{
		"id":           pluginID,
		"name":         "Demo",
		"capabilities": []string{"feed-icon", "readability"},
	})

	reg := plugin.NewRegistry()
	reported := &diagReportedPlugin{
		meta:     plugin.Meta{ID: pluginID},
		reported: []string{"feed-icon", "extra-cap"},
	}
	require.NoError(t, reg.Register(reported))
	svc := &pluginService{registry: reg, host: NewPluginHost(reg, nil, dir)}

	issues := svc.buildDiagnosticIssues(plugin.CatalogItem{Meta: plugin.Meta{ID: pluginID}}, &PluginDiagnostics{})

	var mismatch *PluginDiagnosticIssue
	for i := range issues {
		if issues[i].Code == DiagnosticCapabilityMismatch {
			mismatch = &issues[i]
		}
	}
	require.NotNil(t, mismatch, "应生成 capability.mismatch")
	require.Equal(t, "readability", mismatch.Params["missing"], "manifest 声明了但进程没自报")
	require.Equal(t, "extra-cap", mismatch.Params["extra"], "进程自报了但 manifest 没声明")
	require.Equal(t, DiagnosticSeverityWarning, mismatch.Severity)
}

// TestBuildDiagnosticIssues_CapabilitiesMatch 两侧一致 ⇒ 不生成 capability.mismatch。
func TestBuildDiagnosticIssues_CapabilitiesMatch(t *testing.T) {
	dir, err := os.MkdirTemp("", "krss-diag-match-*")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })

	pluginID := "demo.plugin"
	writeDiagManifest(t, dir, pluginID, map[string]any{
		"id":           pluginID,
		"name":         "Demo",
		"capabilities": []string{"feed-icon"},
	})

	reg := plugin.NewRegistry()
	reported := &diagReportedPlugin{
		meta:     plugin.Meta{ID: pluginID},
		reported: []string{"feed-icon"},
	}
	require.NoError(t, reg.Register(reported))
	svc := &pluginService{registry: reg, host: NewPluginHost(reg, nil, dir)}

	issues := svc.buildDiagnosticIssues(plugin.CatalogItem{Meta: plugin.Meta{ID: pluginID}}, &PluginDiagnostics{})
	for _, iss := range issues {
		require.NotEqual(t, DiagnosticCapabilityMismatch, iss.Code)
	}
}

// TestBuildDiagnosticIssues_LegacyContributionIconMissing legacy contributions[].icon 资产缺失 ⇒ icon.missing。
func TestBuildDiagnosticIssues_LegacyContributionIconMissing(t *testing.T) {
	dir, err := os.MkdirTemp("", "krss-diag-legacy-icon-*")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })

	pluginID := "demo.plugin"
	writeDiagManifest(t, dir, pluginID, map[string]any{
		"id":   pluginID,
		"name": "Demo",
		"contributions": []any{
			map[string]any{"id": "open", "icon": "icons/missing.svg"},
		},
	})

	reg := plugin.NewRegistry()
	svc := &pluginService{registry: reg, host: NewPluginHost(reg, nil, dir)}

	issues := svc.buildDiagnosticIssues(plugin.CatalogItem{Meta: plugin.Meta{ID: pluginID}}, &PluginDiagnostics{})

	var iconIssue *PluginDiagnosticIssue
	for i := range issues {
		if issues[i].Code == DiagnosticIconMissing && issues[i].Params["where"] == "contributions.open.icon" {
			iconIssue = &issues[i]
		}
	}
	require.NotNil(t, iconIssue, "legacy contribution 图标缺失应记 icon.missing")
	require.Equal(t, "icons/missing.svg", iconIssue.Params["icon"])
}
