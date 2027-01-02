package service

import (
	"context"
	"encoding/json"
	"errors"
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
	Issues           []PluginDiagnosticIssue     `json:"issues"`
	LifecycleVersion string                      `json:"lifecycleVersion,omitempty"`
	LogTail          string                      `json:"logTail"`
	LogTruncated     bool                        `json:"logTruncated"`
}

// 诊断问题 Code 集合（前端按 code 映射中英原因文案；Params 只放公开标识，不放设置值 / 凭证）。
const (
	DiagnosticAreaUnsupported       = "area.unsupported"
	DiagnosticAreaNotUnified        = "area.not_unified"
	DiagnosticAreaDropped           = "area.dropped"
	DiagnosticPermissionMissing     = "permission.missing"
	DiagnosticPermissionUnknown     = "permission.unknown"
	DiagnosticPermissionHostMissing = "permission.host_missing"
	DiagnosticReplacesUnknown       = "replaces.unknown"
	DiagnosticCompatSDKNewer        = "compatibility.sdk_newer"
	DiagnosticCompatHostOlder       = "compatibility.host_older"
	DiagnosticDependencyMissing     = "dependency.missing"
	DiagnosticDependencyDisabled    = "dependency.disabled"
	DiagnosticCapabilityMismatch    = "capability.mismatch"
	DiagnosticIconMissing           = "icon.missing"
	// DiagnosticPermissionNetworkWithoutHosts 声明了 network 权限却没声明任何 network.hosts。
	DiagnosticPermissionNetworkWithoutHosts = "permission.network_without_hosts"
	// DiagnosticCliChildUnmanaged cli-json 子进程的出网不由宿主代抓 / 拦截：network + hosts 只是
	// 声明与授权口径，宿主无法阻止子进程自行连接（残留边界，info 级提示，不构成失败）。
	DiagnosticCliChildUnmanaged = "permission.cli_child_unmanaged"
)

// 问题严重级。
const (
	DiagnosticSeverityError   = "error"
	DiagnosticSeverityWarning = "warning"
	DiagnosticSeverityInfo    = "info"
)

// PluginDiagnosticIssue 一条「为什么没显示 / 没生效」的结构化诊断问题。
//
// Privacy：Params 只放 area / permission / host / 依赖 id / 版本号 / 图标路径这类公开标识，
// 绝不包含插件设置值、凭证、Cookie、Token 或文件系统绝对路径。
type PluginDiagnosticIssue struct {
	Scope    string            `json:"scope"`
	Subject  string            `json:"subject,omitempty"`
	Code     string            `json:"code"`
	Severity string            `json:"severity"`
	Params   map[string]string `json:"params,omitempty"`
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
	// CLIJSON 仅 cli-json 传输形态有值：最近一次命令调用的契约 / 命令 / 成败与原因。
	CLIJSON *cliJSONRuntimeState `json:"cliJson,omitempty"`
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
		if cliSt, ok := s.host.CLIJSONState(id); ok {
			diag.Runtime.CLIJSON = &cliSt
			if cliSt.LastError != "" {
				diag.Runtime.LastError = cliSt.LastError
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
	diag.Issues = s.buildDiagnosticIssues(item, diag)
	if s.host != nil {
		if dataDir := s.host.DataDir(id); dataDir != "" {
			diag.Storage.DataDirBytes = pluginDirSize(dataDir)
		}
		diag.LogTail, diag.LogTruncated = readPluginLogTail(filepath.Join(s.host.Dir(), id, pluginLogFile), pluginDiagnosticsLogTailMaxBytes)
	}
	return diag, nil
}

// buildDiagnosticIssues 汇总「为什么没显示 / 没生效」的结构化问题。
//
// 数据来源全部来自磁盘 manifest（信任边界）与既有授权 / 兼容 / 依赖解析结果；不读取设置值与凭证。
// capability.mismatch 比对 manifest.capabilities 声明标签与运行中进程 /meta.capabilities 自报：
// 运行态自报经注册表适配器（ReportedCapabilityLister）可达；插件未运行 / 适配器不实现该接口时跳过比对，
// 不造假。该 issue 仅提示，不构成 conformance 硬失败。
func (s *pluginService) buildDiagnosticIssues(item plugin.CatalogItem, diag *PluginDiagnostics) []PluginDiagnosticIssue {
	issues := make([]PluginDiagnosticIssue, 0)
	add := func(scope, code, severity string, params map[string]string) {
		issues = append(issues, PluginDiagnosticIssue{Scope: scope, Code: code, Severity: severity, Params: params})
	}

	for _, p := range diag.Permissions.Missing {
		add("permission", DiagnosticPermissionMissing, DiagnosticSeverityWarning, map[string]string{"permission": p})
	}
	for _, p := range diag.Permissions.Unknown {
		add("permission", DiagnosticPermissionUnknown, DiagnosticSeverityError, map[string]string{"permission": p})
	}
	for _, h := range diag.Permissions.HostsMissing {
		add("permission", DiagnosticPermissionHostMissing, DiagnosticSeverityWarning, map[string]string{"host": h})
	}

	if !item.Builtin {
		declaresNetwork := false
		for _, p := range diag.Permissions.Declared {
			if p == plugin.PermissionNetwork {
				declaresNetwork = true
			}
		}
		if declaresNetwork && len(diag.Permissions.HostsDeclared) == 0 {
			add("permission", DiagnosticPermissionNetworkWithoutHosts, DiagnosticSeverityWarning, nil)
		}
		// cli-json 子进程的出网宿主拦不住：network / hosts 只是声明 + 授权口径，如实提示残留边界。
		if item.Transport == plugin.TransportCLIJSON {
			add("permission", DiagnosticCliChildUnmanaged, DiagnosticSeverityInfo, nil)
		}
	}
	for _, r := range diag.Replaces.Unknown {
		add("replaces", DiagnosticReplacesUnknown, DiagnosticSeverityError, map[string]string{"key": r})
	}

	for _, iss := range diag.Compatibility.Issues {
		switch iss.Code {
		case PluginCompatSDKMajor, PluginCompatSDKMinor, PluginCompatSDKTooOld:
			add("compatibility", DiagnosticCompatSDKNewer, DiagnosticSeverityError,
				map[string]string{"required": iss.RequiredVersion, "current": iss.CurrentVersion})
		case PluginCompatHostTooOld:
			add("compatibility", DiagnosticCompatHostOlder, DiagnosticSeverityError,
				map[string]string{"required": iss.RequiredVersion, "current": iss.CurrentVersion})
		}
	}

	for _, dep := range diag.Dependencies {
		if dep.Satisfied || dep.Optional {
			continue
		}
		switch dep.Code {
		case PluginDependencyMissing:
			add("dependency", DiagnosticDependencyMissing, DiagnosticSeverityWarning, map[string]string{"dependency": dep.ID})
		case PluginDependencyDisabled:
			add("dependency", DiagnosticDependencyDisabled, DiagnosticSeverityWarning, map[string]string{"dependency": dep.ID})
		}
	}

	if s.host != nil {
		if manifest, err := s.readDiskManifest(item.ID); err == nil {
			dir := filepath.Join(s.host.Dir(), item.ID)
			for _, a := range manifest.Areas {
				switch {
				case !plugin.IsSupportedArea(a.Area):
					add("area", DiagnosticAreaUnsupported, DiagnosticSeverityError, map[string]string{"area": string(a.Area)})
				case !plugin.IsUnifiedArea(a.Area):
					add("area", DiagnosticAreaNotUnified, DiagnosticSeverityWarning, map[string]string{"area": string(a.Area)})
				default:
					if reason := plugin.AreaContributionProblem(a); reason != "" {
						add("area", DiagnosticAreaDropped, DiagnosticSeverityWarning,
							map[string]string{"area": string(a.Area), "detail": reason})
					}
				}
				s.addDiagnosticIconIssues(&issues, dir, a.Icon, "areas."+a.ID+".icon")
				if a.Modal != nil {
					s.addDiagnosticIconIssues(&issues, dir, a.Modal.Icon, "areas."+a.ID+".modal.icon")
				}
				if a.Query != nil {
					for _, row := range a.Query.Actions {
						s.addDiagnosticIconIssues(&issues, dir, row.Icon, "areas."+a.ID+".actions."+row.ID+".icon")
						if row.States != nil {
							if row.States.Pending != nil {
								s.addDiagnosticIconIssues(&issues, dir, row.States.Pending.Icon, "areas."+a.ID+".actions."+row.ID+".states.pending.icon")
							}
							if row.States.Done != nil {
								s.addDiagnosticIconIssues(&issues, dir, row.States.Done.Icon, "areas."+a.ID+".actions."+row.ID+".states.done.icon")
							}
						}
					}
					for name, state := range map[string]*plugin.StateSpec{
						"idle": a.Query.States.Idle, "loading": a.Query.States.Loading,
						"empty": a.Query.States.Empty, "error": a.Query.States.Error,
					} {
						if state != nil {
							s.addDiagnosticIconIssues(&issues, dir, state.Icon, "areas."+a.ID+".states."+name+".icon")
						}
					}
				}
			}
			s.addDiagnosticIconIssues(&issues, dir, manifest.Icon, "manifest.icon")
			for _, badge := range manifest.Badges {
				s.addDiagnosticIconIssues(&issues, dir, badge.Icon, "badges."+badge.ID+".icon")
			}
			// legacy contributions[] 图标：旧轨声明的动作 / 按钮图标同样要核对资产存在性。
			for _, contrib := range manifest.Contributions {
				s.addDiagnosticIconIssues(&issues, dir, contrib.Icon, "contributions."+contrib.ID+".icon")
			}

			// capability.mismatch：manifest.capabilities 声明标签 vs 运行进程 /meta.capabilities 自报。
			if plug, ok := s.registry.Lookup(item.ID); ok {
				if lister, ok := plug.(plugin.ReportedCapabilityLister); ok {
					s.addDiagnosticCapabilityMismatch(&issues, manifest.Capabilities, lister.ReportedCapabilities())
				}
			}
		}
	}

	return issues
}

// addDiagnosticIconIssues 包内资产路径图标文件缺失时记一条 icon.missing；内置图标名 / 空值跳过。
func (s *pluginService) addDiagnosticIconIssues(issues *[]PluginDiagnosticIssue, dir, raw, where string) {
	raw = strings.TrimSpace(raw)
	if raw == "" || !plugin.IsIconAssetPath(raw) {
		return
	}
	if _, err := pluginIconAssetPath(dir, raw); err != nil {
		*issues = append(*issues, PluginDiagnosticIssue{
			Scope:    "icon",
			Code:     DiagnosticIconMissing,
			Severity: DiagnosticSeverityWarning,
			Params:   map[string]string{"icon": raw, "where": where},
		})
	}
}

// addDiagnosticCapabilityMismatch 比对 manifest 声明标签与运行态自报能力：不一致记一条 capability.mismatch。
// missing = manifest 声明了但进程没自报；extra = 进程自报了但 manifest 没声明。两侧都为空不记。
// Params 只含能力名（公开标识），不含设置值 / 凭证。
func (s *pluginService) addDiagnosticCapabilityMismatch(issues *[]PluginDiagnosticIssue, declared, reported []string) {
	missing := missingStrings(declared, reported)
	extra := missingStrings(reported, declared)
	if len(missing) == 0 && len(extra) == 0 {
		return
	}
	params := map[string]string{}
	if len(missing) > 0 {
		params["missing"] = strings.Join(missing, ",")
	}
	if len(extra) > 0 {
		params["extra"] = strings.Join(extra, ",")
	}
	*issues = append(*issues, PluginDiagnosticIssue{
		Scope:    "capability",
		Code:     DiagnosticCapabilityMismatch,
		Severity: DiagnosticSeverityWarning,
		Params:   params,
	})
}

// readDiskManifest 从插件安装目录读回 plugin.json（磁盘是信任边界；不信运行进程 /meta 自报）。
func (s *pluginService) readDiskManifest(id string) (pluginManifest, error) {
	if s.host == nil {
		return pluginManifest{}, errors.New("plugin host unavailable")
	}
	raw, err := os.ReadFile(filepath.Join(s.host.Dir(), id, pluginManifestFile))
	if err != nil {
		return pluginManifest{}, err
	}
	var manifest pluginManifest
	if err := json.Unmarshal(raw, &manifest); err != nil {
		return pluginManifest{}, err
	}
	return manifest, nil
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
