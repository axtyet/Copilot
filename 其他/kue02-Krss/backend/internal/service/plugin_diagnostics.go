package service

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/config"
)

// 插件诊断（GET /api/plugins/:id/diagnostics）：把排障需要的一次性收齐给用户复制/下载。
//
// 隐私红线：**绝不包含插件设置值与凭证**（settings / credentials / cookies / token 一律不进
// 诊断 JSON 与日志尾部之外的结构化字段；日志尾部是插件自己 stdout/stderr 的原样截断，
// 弹窗底部明确提示用户复制/下载前自行检查）。
const (
	pluginDiagnosticsLogTailMaxBytes = 32 * 1024
)

// PluginDiagnostics 一个插件的诊断快照（接口返回形状，与前端「复制诊断 / 下载 JSON」同构）。
type PluginDiagnostics struct {
	GeneratedAt      string                      `json:"generatedAt"`
	HostVersion      string                      `json:"hostVersion"`
	SDKVersion       string                      `json:"sdkVersion"`
	Plugin           PluginDiagnosticsPlugin     `json:"plugin"`
	Runtime          PluginDiagnosticsRuntime    `json:"runtime"`
	Compatibility    PluginCompatibility         `json:"compatibility"`
	Permissions      PluginDiagnosticsPermission `json:"permissions"`
	Replaces         PluginDiagnosticsReplaces   `json:"replaces"`
	Dependencies     []PluginDependencyStatus    `json:"dependencies"`
	Storage          PluginDiagnosticsStorage    `json:"storage"`
	LifecycleVersion string                      `json:"lifecycleVersion,omitempty"`
	LogTail          string                      `json:"logTail"`
	LogTruncated     bool                        `json:"logTruncated"`
}

type PluginDiagnosticsPlugin struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Version    string `json:"version"`
	SDKVersion string `json:"sdkVersion,omitempty"`
	Builtin    bool   `json:"builtin"`
	Enabled    bool   `json:"enabled"`
	Transport  string `json:"transport"`
	Tier       string `json:"tier,omitempty"`
	Source     string `json:"source,omitempty"`
	Repo       string `json:"repo,omitempty"`
	Reviewed   bool   `json:"reviewed"`
}

type PluginDiagnosticsRuntime struct {
	Running   bool   `json:"running"`
	PID       int    `json:"pid,omitempty"`
	Restarts  int    `json:"restarts"`
	Crashed   bool   `json:"crashed"`
	LastError string `json:"lastError,omitempty"`
	StartedAt string `json:"startedAt,omitempty"`
}

type PluginDiagnosticsPermission struct {
	Declared      []string `json:"declared"`
	Granted       []string `json:"granted"`
	Missing       []string `json:"missing"`
	Unknown       []string `json:"unknown"`
	HostsDeclared []string `json:"hostsDeclared"`
	HostsGranted  []string `json:"hostsGranted"`
	HostsMissing  []string `json:"hostsMissing"`
}

type PluginDiagnosticsReplaces struct {
	Declared []string `json:"declared"`
	Granted  []string `json:"granted"`
	Unknown  []string `json:"unknown"`
}

type PluginDiagnosticsStorage struct {
	InstallSizeBytes int64 `json:"installSizeBytes"`
	DataDirBytes     int64 `json:"dataDirBytes"`
}

// PluginDiagnostics 汇总一个插件的诊断信息：只读取状态、不写设置/凭证、不主动调用插件；
// 为与清单接口口径一致会先确保内置/外部插件清单已同步（外部扫描可能启动已启用但尚未运行的插件）。
func (s *pluginService) PluginDiagnostics(ctx context.Context, id string) (*PluginDiagnostics, error) {
	// 走 Catalog 同一口径：确保内置/外部清单同步、以磁盘 manifest 覆盖版本/SDK，
	// 并补齐来源分级（tier/source/repo/reviewed）——此前直接读 registry.Catalog 会把来源漏成空。
	items, err := s.Catalog(ctx)
	if err != nil {
		return nil, err
	}
	item, ok := findCatalogItem(items, id)
	if !ok {
		return nil, ErrPluginNotFound
	}
	diag := &PluginDiagnostics{
		GeneratedAt: time.Now().UTC().Format(time.RFC3339),
		HostVersion: config.AppVersion,
		SDKVersion:  plugin.SDKVersion,
		Plugin: PluginDiagnosticsPlugin{
			ID:         item.ID,
			Name:       item.Name,
			Version:    item.Version,
			SDKVersion: item.SDKVersion,
			Builtin:    item.Builtin,
			Enabled:    item.Enabled,
			Transport:  item.Transport,
			Tier:       item.Tier,
			Source:     item.Source,
			Repo:       item.Repo,
			Reviewed:   item.Reviewed,
		},
		Runtime:          PluginDiagnosticsRuntime{},
		Compatibility:    CheckPluginCompatibility(item.SDKVersion, item.MinHostVersion),
		Dependencies:     ResolvePluginDependencies(item.Meta, items),
		LifecycleVersion: s.lifecycleVersion(ctx, id),
	}
	if diag.Dependencies == nil {
		diag.Dependencies = []PluginDependencyStatus{}
	}
	if s.host != nil {
		if st, ok := s.host.State(id); ok {
			diag.Runtime = PluginDiagnosticsRuntime{
				Running:   st.PID > 0 && !st.Crashed,
				PID:       st.PID,
				Restarts:  st.Restarts,
				Crashed:   st.Crashed,
				LastError: st.LastError,
			}
			if !st.StartedAt.IsZero() {
				diag.Runtime.StartedAt = st.StartedAt.UTC().Format(time.RFC3339)
			}
		}
	}
	if s.grants != nil {
		g, err := s.PluginGrants(ctx, id)
		if err != nil {
			// 不把「授权读取失败」伪装成「未声明任何权限」，让调用方看到真实错误。
			return nil, fmt.Errorf("load plugin grants: %w", err)
		}
		diag.Permissions = PluginDiagnosticsPermission{
			Declared:      nonNilStrings(g.Declared),
			Granted:       nonNilStrings(g.Granted),
			Missing:       nonNilStrings(missingStrings(g.Declared, g.Granted)),
			Unknown:       nonNilStrings(g.UnknownCapabilities),
			HostsDeclared: nonNilStrings(g.HostsDeclared),
			HostsGranted:  nonNilStrings(g.HostsGranted),
			HostsMissing:  nonNilStrings(missingStrings(g.HostsDeclared, g.HostsGranted)),
		}
		diag.Replaces = PluginDiagnosticsReplaces{
			Declared: nonNilStrings(g.ReplacesDeclared),
			Granted:  nonNilStrings(g.ReplacesGranted),
			Unknown:  nonNilStrings(g.UnknownReplaces),
		}
	}
	if !item.Builtin {
		diag.Storage.InstallSizeBytes = s.PluginSizeBytes(id)
	}
	if s.host != nil {
		if dataDir := s.host.DataDir(id); dataDir != "" {
			diag.Storage.DataDirBytes = pluginDirSize(dataDir)
		}
		diag.LogTail, diag.LogTruncated = readPluginLogTail(filepath.Join(s.host.Dir(), id, pluginLogFile), pluginDiagnosticsLogTailMaxBytes)
	}
	return diag, nil
}

func nonNilStrings(in []string) []string {
	if in == nil {
		return []string{}
	}
	return in
}

// missingStrings 返回 declared 里有、granted 里没有的项（保持 declared 顺序，去重）。
func missingStrings(declared, granted []string) []string {
	have := make(map[string]bool, len(granted))
	for _, g := range granted {
		have[g] = true
	}
	seen := make(map[string]bool, len(declared))
	out := make([]string, 0)
	for _, d := range declared {
		if have[d] || seen[d] {
			continue
		}
		seen[d] = true
		out = append(out, d)
	}
	return out
}

// readPluginLogTail 读日志文件末尾最多 maxBytes 字节；文件不存在返回空；文件大于 maxBytes 时截断并标记。
func readPluginLogTail(path string, maxBytes int64) (tail string, truncated bool) {
	if path == "" || maxBytes <= 0 {
		return "", false
	}
	f, err := os.Open(path)
	if err != nil {
		return "", false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || info.IsDir() {
		return "", false
	}
	size := info.Size()
	offset := int64(0)
	if size > maxBytes {
		offset = size - maxBytes
		truncated = true
	}
	if _, err := f.Seek(offset, io.SeekStart); err != nil {
		return "", false
	}
	buf, err := io.ReadAll(io.LimitReader(f, maxBytes))
	if err != nil || len(buf) == 0 {
		return "", truncated
	}
	return strings.ToValidUTF8(string(buf), "\uFFFD"), truncated
}
