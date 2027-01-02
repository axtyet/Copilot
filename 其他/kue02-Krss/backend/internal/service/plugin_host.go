// 外部插件宿主 / 看护（55-7b）。
//
// 一条命令都不重启的即装即用：把插件文件夹丢进 $KRSS_DATA_DIR/plugins/<id>/（manifest + 可执行），
// 宿主在 Catalog 链上扫目录 → 读 manifest → 落库 → spawn 子进程 → 等 /ready → 拉 /meta →
// 把它的能力包成与内置同形的适配器注册进同一个 registry。
//
// 看护：进程意外退出按指数退避重启（1s→2s→4s…→30s 封顶）；连续崩 ≥5 次标 crashed 停看护，
// 清单里带 lastError（UI 显示「已崩溃」）。停用 = SIGTERM → 5s 宽限 → SIGKILL，并清 socket 文件。
//
// 安全面：只听本机 Unix socket（0600，krss 单用户进程拥有）；不开 TCP、不监听局域网；
// token 每次 spawn 新生成，插件拿不到 DB、拿不到别人的设置键。
package service

import (
	"archive/zip"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

const (
	pluginManifestFile   = "plugin.json" // plugins/<id>/plugin.json
	pluginSocketFile     = "plugin.sock" // 宿主与插件之间的 Unix socket
	pluginLogFile        = "plugin.log"  // 插件自己 stdout/stderr 落在插件目录
	maxPluginCrashes     = 5             // 连续崩这么多次就不再拉起
	archivedPluginMarker = ".removed-"   // 卸载归档目录名后缀标记（scanLocked 跳过）
	pluginReadyPoll      = 50 * time.Millisecond
	pluginKillWait       = 2 * time.Second
	// 插件包上传（56-36）：限制 zip 文件大小、解压总大小与文件数，挡住 zip 炸弹。
	pluginPackageMaxBytes  int64 = 64 << 20
	pluginPackageMaxExpand int64 = 256 << 20
	pluginPackageMaxFiles        = 2000
)

// pluginPackageIDPattern 插件包 id 允许的字符集：落盘前会拼进 <plugins>/<id>，不能带路径分隔符。
var pluginPackageIDPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*$`)

// 默认值（测试用 Option 调小，生产按计划书：10s 就绪、1s 起退避、30s 封顶、5s 停用宽限）。
const (
	defaultPluginReadyTimeout = 10 * time.Second
	defaultPluginBackoffBase  = time.Second
	defaultPluginBackoffMax   = 30 * time.Second
	defaultPluginStopGrace    = 5 * time.Second
)

// pluginManifest 外部插件 manifest（plugins/<id>/plugin.json）。
type pluginManifest struct {
	ID           string   `json:"id"`
	Name         string   `json:"name"`
	Description  string   `json:"description,omitempty"`
	Version      string   `json:"version"`
	Icon         string   `json:"icon,omitempty"`
	Transport    string   `json:"transport"`
	Entrypoint   string   `json:"entrypoint"`
	Autostart    bool     `json:"autostart"`
	Capabilities []string `json:"capabilities"`
	// Badges 通用订阅图标角标声明（SDK 0.1.9）：每项含 id/label/icon；读取时把 icon 解析成公开图标地址。
	Badges []plugin.FeedBadgeSpec `json:"badges,omitempty"`
	// 56-31：界面贡献 / 视图 / 权限以 manifest 为准（宿主信任边界在磁盘文件上，
	// 不信插件进程自报的 /meta）；内置轨用代码声明，外部轨用这份声明。
	Permissions []string `json:"permissions"`
	// Provides 声明对外派发的能力 key（内置词或本插件命名空间的自定义 key）；加载时校验。
	Provides []string `json:"provides,omitempty"`
	// Replaces 插件申请接管的宿主核心设施（如 ["core.readability"]）。磁盘 manifest 是信任边界：
	// 不信插件进程自报的 /meta；声明后仍需用户在授权页显式同意才生效。
	Replaces      []string              `json:"replaces,omitempty"`
	Contributions []plugin.Contribution `json:"contributions"`
	Views         []plugin.View         `json:"views"`
	// Network 出网策略（inherit/direct/proxy/smart）；未知值按 inherit 处理。
	Network *plugin.NetworkConfig `json:"network,omitempty"`
	// CredentialSites 显式凭证站点声明（如 ["cloudflare.com"]、["bilibili"]）；
	// 声明后只使用这里列出的站点，不再从 network.hosts 自动推导。
	CredentialSites []string `json:"credentialSites,omitempty"`
	// CredentialSiteFrom 自托管插件填写实例地址的设置项 key（如 "serverUrl"）。
	CredentialSiteFrom string `json:"credentialSiteFrom,omitempty"`
	// PublicRoutes 匿名公开只读路由前缀（声明后仍需 public:http 授权；宿主会校验合法性/保留前缀/冲突）。
	PublicRoutes []plugin.PublicRoute `json:"publicRoutes,omitempty"`
	// APIRoutes 需鉴权的对外 API 路由前缀（声明后仍需 api:http 授权；宿主会校验合法性/保留前缀/冲突）。
	APIRoutes []plugin.APIRoute `json:"apiRoutes,omitempty"`
	// Sections 设置弹窗里渲染的设置分区（label/options 等 UI 文案以此为准，
	// 不信插件进程 /meta 自报，避免插件往宿主设置界面注入任意字段）。
	Sections []plugin.SettingsSection `json:"sections,omitempty"`
	// Settings 原生设置 schema（契约 v2 §3.2）；有它前端走通用 SettingsSchemaForm，
	// 否则退回 legacy Sections。同样以 manifest 为准。
	Settings *plugin.SettingsSchema `json:"settings,omitempty"`
	// Areas 统一形状的界面贡献（K0 · F1）：宿主渲染，插件只声明结构。
	// 与 Contributions / Views 一样以磁盘上的 plugin.json 为准，不信插件进程自报。
	Areas []plugin.AreaContribution `json:"areas,omitempty"`
	// Sync 同步源通用订阅能力声明（manifest "sync" 段）：订阅写操作、额外字段、文件夹约束、
	// 新增订阅路由。宿主只按声明通用路由/渲染/校验，不解释字段语义。
	Sync *plugin.SyncCapabilities `json:"sync,omitempty"`
	// Events 插件订阅的宿主事件名（events.go）；缺省 = 不订阅，向后兼容。
	Events []string `json:"events,omitempty"`
	// I18n 插件自带字典：lang → key → 文案（K0 · F1）。宿主下发，贡献里用 {"$t":"key"} 引用。
	I18n map[string]map[string]string `json:"i18n,omitempty"`
	// Title 插件卡片标题的可选文本引用（审查 P2-10）：`{"$t":"key"}` 或普通字符串。
	// 缺省 ⇒ 前端回落 Name。同样以磁盘上的 plugin.json 为准。
	Title json.RawMessage `json:"title,omitempty"`
	// SDKVersion / MinHostVersion 兼容声明（plugin.json）：缺省 = 旧插件，不拦截；
	// 显式声明后安装时由 checkPluginCompat 校验。
	SDKVersion     string `json:"sdkVersion,omitempty"`
	MinHostVersion string `json:"minHostVersion,omitempty"`
	// Dependencies 插件声明的依赖（manifest "dependencies"）：宿主据此做启用/停用/卸载门禁与启动排序。
	Dependencies []plugin.PluginDependency `json:"dependencies,omitempty"`
	// CLI 声明式 CLI 运行时（transport = "cli-json"）的命令声明；其它传输形态忽略。
	CLI *plugin.CliJSONSpec `json:"cli,omitempty"`
}

// PluginHostState 一个外部插件的运行时状态（排障 / 测试 / 未来 UI 用）。
type PluginHostState struct {
	ID        string    `json:"id"`
	PID       int       `json:"pid"`
	Restarts  int       `json:"restarts"`
	Crashed   bool      `json:"crashed"`
	LastError string    `json:"lastError,omitempty"`
	StartedAt time.Time `json:"startedAt"`
}

// externalPluginProcess 一个正在（或被看护的）外部插件进程。
type externalPluginProcess struct {
	id         string
	dir        string
	manifest   pluginManifest
	socketPath string
	token      string
	client     *plugin.RemoteClient

	cmd      *exec.Cmd
	exited   chan error // cmd.Wait 的结果（每次 spawn 重建）
	logFile  *os.File
	pid      int
	pgid     int         // 插件进程组 ID（Unix：Setpgid 后 = 子进程 pid；Windows 为 0）
	stopping atomic.Bool // 主动停止：看护看到它就收手

	watchdogCancel context.CancelFunc // 内存 RSS watchdog 取消函数（Darwin）
	jobHandle      uintptr            //nolint:unused // Windows Job Object 句柄（仅 windows 文件读写，其余平台为 0）

	restarts  int
	ready     bool // 曾经真就绪过（注册的是真适配器，不是占位空壳）
	crashed   bool
	lastError string
	startedAt time.Time
}

// PluginHost 外部插件宿主。零值不可用；用 NewPluginHost 构造。
// 方法都对 nil 接收者安全（service 里 host 可为 nil ⇒ 老测试/纯内置部署不受影响）。
type PluginHost struct {
	registry *plugin.Registry
	plugins  repository.PluginRepository
	dir      string

	mu    sync.Mutex // 护 procs + registry 注册/摘除的先后顺序
	procs map[string]*externalPluginProcess
	// cliJSON 已启用的 cli-json 适配器（无常驻进程；每次调用短生命周期拉起命令）。
	cliJSON map[string]*cliJSONAdapter
	// cliJSONFails 启动 / 注册失败的最近一次错误（诊断用；不含设置值 / 凭证）。
	cliJSONFails map[string]string

	readyTimeout time.Duration
	backoffBase  time.Duration
	// apiBase 宿主 HTTP 的基址（如 http://127.0.0.1:8082），注入给插件用来自查自己的 data。
	apiBase    string
	backoffMax time.Duration
	stopGrace  time.Duration

	// wrapperBin 包装进程二进制路径（测试注入；默认 os.Executable()）。
	wrapperBin string
	// grants 授权仓储（K0 · F3 声明 ≠ 授权）；nil 时沿用「声明即放行」既有口径。
	grants repository.PluginGrantRepository
	// dataDir 宿主数据目录（沙箱 profile 拒绝清单用；缺省取插件根目录上级）。
	dataDir string
	// memoryWatchdogBytes RSS watchdog 阈值（字节）；0 = 关闭。Darwin 专用，其它平台由 rlimit / Job 承接。
	memoryWatchdogBytes    int64
	memoryWatchdogInterval time.Duration
}

// PluginHostOption 宿主可调参数（默认值即计划书口径，测试调小以免等 30s）。
type PluginHostOption func(*PluginHost)

// WithPluginReadyTimeout 就绪探针总超时（默认 10s）。
func WithPluginReadyTimeout(d time.Duration) PluginHostOption {
	return func(h *PluginHost) {
		if d > 0 {
			h.readyTimeout = d
		}
	}
}

// WithPluginBackoff 崩溃重启的退避区间（默认 1s 起、30s 封顶）。
func WithPluginBackoff(base, max time.Duration) PluginHostOption {
	return func(h *PluginHost) {
		if base > 0 {
			h.backoffBase = base
		}
		if max > 0 {
			h.backoffMax = max
		}
	}
}

// WithPluginStopGrace 停用时的 SIGTERM→SIGKILL 宽限（默认 5s）。
// WithPluginAPIBase 告诉宿主「自己的 HTTP 基址」，spawn 时以 KRSS_PLUGIN_API 注入给插件。
// 插件进程靠它 + 自己的 token 读写自己那份 data（单库，56-32）。
func WithPluginAPIBase(base string) PluginHostOption {
	return func(h *PluginHost) { h.apiBase = strings.TrimRight(strings.TrimSpace(base), "/") }
}

func WithPluginStopGrace(d time.Duration) PluginHostOption {
	return func(h *PluginHost) {
		if d > 0 {
			h.stopGrace = d
		}
	}
}

// WithPluginWrapperBinary 注入包装进程用的二进制路径（测试用；缺省取 os.Executable()）。
func WithPluginWrapperBinary(path string) PluginHostOption {
	return func(h *PluginHost) { h.wrapperBin = strings.TrimSpace(path) }
}

// WithPluginDataDir 宿主数据目录（沙箱 profile 拒绝清单用；缺省取插件根目录的上级）。
func WithPluginDataDir(dir string) PluginHostOption {
	return func(h *PluginHost) { h.dataDir = strings.TrimSpace(dir) }
}

// WithHostGrantRepo 接入授权仓储：remote.access 等权限词的「声明 ≠ 授权」门禁在 spawn
// 前再过一道，未授权的远程访问插件不会以放松后的沙箱 / rlimit 启动。nil 沿用旧口径。
func WithHostGrantRepo(grants repository.PluginGrantRepository) PluginHostOption {
	return func(h *PluginHost) { h.grants = grants }
}

// WithPluginMemoryWatchdog 配置内存 RSS 采样 watchdog（阈值字节、采样间隔）；≤0 关闭。
// Darwin 上 rlimit 收不住内存（见 plugin_limits_darwin.go 实测），由它兜底；其余平台不启用。
func WithPluginMemoryWatchdog(rssBytes int64, interval time.Duration) PluginHostOption {
	return func(h *PluginHost) {
		h.memoryWatchdogBytes = rssBytes
		if interval > 0 {
			h.memoryWatchdogInterval = interval
		}
	}
}

// NewPluginHost 造宿主。dir = $KRSS_DATA_DIR/plugins（不存在会自动建）。
// 目录一律转绝对路径：entrypoint 是相对插件目录的，而子进程会 chdir 到插件目录，
// 相对路径在 exec 时会按**新**工作目录解析 ⇒ KRSS_DATA_DIR 写成相对路径就会 fork/exec ENOENT。
func NewPluginHost(registry *plugin.Registry, plugins repository.PluginRepository, dir string, opts ...PluginHostOption) *PluginHost {
	if abs, err := filepath.Abs(dir); err == nil {
		dir = abs
	}
	watchdogBytes, watchdogInterval := defaultMemoryWatchdog()
	h := &PluginHost{
		registry:               registry,
		plugins:                plugins,
		dir:                    dir,
		procs:                  make(map[string]*externalPluginProcess),
		cliJSON:                make(map[string]*cliJSONAdapter),
		cliJSONFails:           make(map[string]string),
		readyTimeout:           defaultPluginReadyTimeout,
		backoffBase:            defaultPluginBackoffBase,
		backoffMax:             defaultPluginBackoffMax,
		stopGrace:              defaultPluginStopGrace,
		memoryWatchdogBytes:    watchdogBytes,
		memoryWatchdogInterval: watchdogInterval,
	}
	for _, opt := range opts {
		opt(h)
	}
	return h
}

// Dir 插件根目录（设置页展示 / 排障用）。
func (h *PluginHost) Dir() string {
	if h == nil {
		return ""
	}
	return h.dir
}

// Watch 每 interval 跑一次 Ensure（默认 5s）。即装即用的发现延迟 = 这么久：
// 不上 fsnotify（本地磁盘 + 单用户，5s 足够；要更快要用户点「重新扫描插件目录」）。
func (h *PluginHost) Watch(ctx context.Context, interval time.Duration) {
	if h == nil {
		return
	}
	if interval <= 0 {
		interval = 5 * time.Second
	}
	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if err := h.Ensure(ctx); err != nil {
					logger.Warn("external plugin scan failed",
						"module", "service", "action", "watch", "resource", "plugin", "result", "failed",
						"error", err)
				}
			}
		}
	}()
}

// Ensure 扫插件目录并让运行态收敛到「目录 + DB 启停」描述的样子：
// 新发现的插件落库为**停用**（等用户在设置页启用后才拉起）；目录没了的停掉摘除；DB 停用的不拉起。
// 幂等，Catalog 链上每次都跑（设置页「重新扫描插件目录」= 再跑一次）。
func (h *PluginHost) Ensure(ctx context.Context) error {
	if h == nil {
		return nil
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.syncLocked(ctx)
}

func (h *PluginHost) syncLocked(ctx context.Context) error {
	manifests, err := h.scanLocked()
	if err != nil {
		return err
	}
	// 卸载：目录没了 ⇒ 停掉并摘除（规则里的引用按「插件未安装」处理）。
	for id := range h.procs {
		if _, ok := manifests[id]; !ok {
			h.stopLocked(id)
		}
	}
	for id := range h.cliJSON {
		if _, ok := manifests[id]; !ok {
			h.stopLocked(id)
		}
	}

	states, err := h.plugins.List(ctx)
	if err != nil {
		return err
	}
	enabled := make(map[string]bool, len(states))
	for _, st := range states {
		enabled[st.ID] = st.Enabled
	}
	// 首次发现才落库，且**一律停用**：新插件必须由用户在设置页明确启用后才执行。
	// manifest.autostart 只保留在结构里（兼容老 manifest），不再作为自动执行的依据——
	// 已存在的 DB 行是用户的选择，不许被覆盖。
	for id := range manifests {
		if _, ok := enabled[id]; ok {
			continue
		}
		if err := h.plugins.Upsert(ctx, id, false); err != nil {
			return err
		}
		enabled[id] = false
		logger.Info("发现新插件，等待用户启用",
			"module", "service", "action", "discover", "resource", "plugin", "result", "ok",
			"plugin_id", id)
	}
	// 停用态：收走正在跑的进程，并注册 manifest 空壳（无扩展点），保证清单里看得见、勾得回来。
	for id, manifest := range manifests {
		if enabled[id] {
			continue
		}
		if _, running := h.procs[id]; running {
			h.stopLocked(id)
		}
		// 停用 ≠ 消失：注册一个 manifest 空壳（无扩展点），保证清单里看得见、勾得回来。
		// 真身（/meta 拿到的名字/动作/字段）在启用时由 registerLocked 摘壳换上。
		// 壳没有动作 ⇒ 规则编辑器不会列出它的动作（停用的插件本就不该被引用）。
		h.registerShellLocked(manifest)
	}
	// 启用态：按依赖拓扑序启动（依赖先启），只拉还没在跑/没判死的；成环/缺依赖时按 id 兜底。
	for _, id := range orderManifestIDsByDependencies(manifests, enabled) {
		manifest := manifests[id]
		if p, running := h.procs[id]; running {
			_ = p // 在跑或已判死（crashed）都交给看护/人工，别在这儿反复拉
			continue
		}
		if _, registered := h.cliJSON[id]; registered {
			continue
		}
		if err := h.startLocked(ctx, manifest); err != nil {
			logger.Error("external plugin start failed",
				"module", "service", "action", "start", "resource", "plugin", "result", "failed",
				"plugin_id", id, "error", err)
		}
	}
	// registry 的启停位以库为准（发现的插件也要按库里的位，而不是 DefaultEnabled）。
	h.registry.LoadEnabled(enabled)
	return nil
}

// scanLocked 读一遍插件目录（读不动的目录跳过并记日志，不拖垮整个清单）。
func (h *PluginHost) scanLocked() (map[string]pluginManifest, error) {
	if err := os.MkdirAll(h.dir, 0o755); err != nil {
		return nil, fmt.Errorf("建插件目录 %s 失败: %w", h.dir, err)
	}
	entries, err := os.ReadDir(h.dir)
	if err != nil {
		return nil, fmt.Errorf("扫插件目录 %s 失败: %w", h.dir, err)
	}
	out := make(map[string]pluginManifest, len(entries))
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		// 卸载归档目录（<id>.removed-<UTC>）不是在用插件：跳过，不要每轮扫描都当成
		// 「id 与目录名不一致」的坏插件记一条 warn。
		if strings.Contains(entry.Name(), archivedPluginMarker) {
			continue
		}
		manifest, err := h.readManifestLocked(entry.Name())
		if err != nil {
			logger.Warn("external plugin skipped",
				"module", "service", "action", "scan", "resource", "plugin", "result", "skipped",
				"plugin_id", entry.Name(), "error", err)
			continue
		}
		out[manifest.ID] = manifest
	}
	return out, nil
}

// readManifestLocked 读 plugins/<id>/plugin.json（id 必须与目录名一致：它是全局唯一键）。
func (h *PluginHost) readManifestLocked(dirName string) (pluginManifest, error) {
	path := filepath.Join(h.dir, dirName, pluginManifestFile)
	raw, err := os.ReadFile(path)
	if err != nil {
		return pluginManifest{}, fmt.Errorf("读 %s 失败: %w", path, err)
	}
	var manifest pluginManifest
	if err := json.Unmarshal(raw, &manifest); err != nil {
		return pluginManifest{}, fmt.Errorf("解析 %s 失败: %w", path, err)
	}
	manifest.ID = strings.TrimSpace(manifest.ID)
	if manifest.ID == "" {
		manifest.ID = dirName
	}
	if manifest.ID != dirName {
		return pluginManifest{}, fmt.Errorf("%s 的 id=%q 与目录名 %q 不一致", path, manifest.ID, dirName)
	}
	if manifest.Transport == "" {
		manifest.Transport = plugin.TransportHTTP
	}
	switch manifest.Transport {
	case plugin.TransportHTTP, plugin.TransportCLIJSON:
	default:
		return pluginManifest{}, fmt.Errorf("插件 %s 的 transport=%q 不支持（仅 http / cli-json）", manifest.ID, manifest.Transport)
	}
	if manifest.Transport == plugin.TransportCLIJSON {
		spec, err := plugin.NormalizeCliJSONSpec(manifest.CLI)
		if err != nil {
			return pluginManifest{}, fmt.Errorf("插件 %s 的 cli 段无效: %w", manifest.ID, err)
		}
		manifest.CLI = spec
	}
	manifest.Network = plugin.NormalizeNetworkConfig(manifest.Network)
	// 图标是插件作者声明的资源：manifest.icon 可为包内相对路径或外部 https 网址，
	// 都解析成宿主公开图标地址；没写 / 来源非法 ⇒ 空图标，前端统一渲染默认图标（绝不因图标跳过插件）。
	rawIcon := strings.TrimSpace(manifest.Icon)
	manifest.Icon = ""
	if _, extOK := pluginIconExternalURL(rawIcon); extOK {
		manifest.Icon = pluginIconURL(dirName)
	} else if _, err := pluginIconAssetPath(filepath.Join(h.dir, dirName), rawIcon); err == nil {
		manifest.Icon = pluginIconURL(dirName)
	}
	// 通用订阅图标角标（SDK 0.1.9）：id 非法/重复视为 manifest 错误；图标文件缺失按空图标回落插件自身图标。
	normalizedBadges, err := normalizePluginBadges(dirName, filepath.Join(h.dir, dirName), manifest.Badges)
	if err != nil {
		return pluginManifest{}, fmt.Errorf("插件 %s 的 badges 无效: %w", manifest.ID, err)
	}
	manifest.Badges = normalizedBadges
	for i := range manifest.PublicRoutes {
		prefix, err := plugin.NormalizePublicPrefix(manifest.PublicRoutes[i].Prefix)
		if err != nil {
			return pluginManifest{}, fmt.Errorf("插件 %s 的 publicRoutes 无效: %w", manifest.ID, err)
		}
		manifest.PublicRoutes[i].Prefix = prefix
	}
	if err := plugin.ValidatePublicRoutes(manifest.PublicRoutes); err != nil {
		return pluginManifest{}, fmt.Errorf("插件 %s 的 publicRoutes 无效: %w", manifest.ID, err)
	}
	if len(manifest.PublicRoutes) > 0 && !manifestHasPermission(manifest.Permissions, plugin.PermissionPublicHTTP) {
		return pluginManifest{}, fmt.Errorf("插件 %s 的 publicRoutes 无效: 声明 publicRoutes 必须同时声明 public:http 权限", manifest.ID)
	}
	for i := range manifest.APIRoutes {
		prefix, err := plugin.NormalizeAPIPrefix(manifest.APIRoutes[i].Prefix)
		if err != nil {
			return pluginManifest{}, fmt.Errorf("插件 %s 的 apiRoutes 无效: %w", manifest.ID, err)
		}
		manifest.APIRoutes[i].Prefix = prefix
	}
	if err := plugin.ValidateAPIRoutes(manifest.APIRoutes); err != nil {
		return pluginManifest{}, fmt.Errorf("插件 %s 的 apiRoutes 无效: %w", manifest.ID, err)
	}
	if len(manifest.APIRoutes) > 0 && !manifestHasPermission(manifest.Permissions, plugin.PermissionAPIHTTP) {
		return pluginManifest{}, fmt.Errorf("插件 %s 的 apiRoutes 无效: 声明 apiRoutes 必须同时声明 api:http 权限", manifest.ID)
	}
	if err := validateManifestProvides(manifest.ID, manifest.Provides); err != nil {
		return pluginManifest{}, err
	}
	if err := plugin.ValidatePublicAPIRouteSet(
		map[string][]plugin.PublicRoute{manifest.ID: manifest.PublicRoutes},
		map[string][]plugin.APIRoute{manifest.ID: manifest.APIRoutes},
	); err != nil {
		return pluginManifest{}, fmt.Errorf("插件 %s 的路由声明无效: %w", manifest.ID, err)
	}
	deps, err := NormalizePluginDependencies(manifest.ID, manifest.Dependencies)
	if err != nil {
		return pluginManifest{}, fmt.Errorf("插件 %s 的 dependencies 无效: %w", manifest.ID, err)
	}
	manifest.Dependencies = deps
	return manifest, nil
}

// validateManifestProvides 校验 manifest.provides：内置词直接放行；自定义 key 必须格式合法且归属本插件命名空间；
// 其余一律拒装（与 publicRoutes / apiRoutes 的既有校验口径一致，不在加载期放宽）。
func validateManifestProvides(pluginID string, provides []string) error {
	for _, raw := range provides {
		key := strings.TrimSpace(raw)
		if key == "" {
			continue
		}
		switch {
		case plugin.IsBuiltinCapabilityKey(key):
			// 内置词：是否出现在 Permissions 里由授权链路判。
		case plugin.IsCustomCapabilityKey(key):
			if !plugin.CustomCapabilityOwnedBy(pluginID, key) {
				return fmt.Errorf("插件 %s 的 provides 无效: 自定义能力 key %q 不属于本插件命名空间 %q", pluginID, key, pluginID)
			}
		default:
			return fmt.Errorf("插件 %s 的 provides 无效: 能力 key %q 不是宿主内置词，也不是合法自定义 key（<pluginId>.<name>）", pluginID, key)
		}
	}
	return nil
}

func manifestHasPermission(perms []string, want string) bool {
	for _, perm := range perms {
		if strings.TrimSpace(perm) == want {
			return true
		}
	}
	return false
}

// orderManifestIDsByDependencies 返回启用集合的启动顺序：被依赖的插件先启（Kahn 拓扑）。
// 只考虑必选依赖；依赖不在启用集合 / 不存在的当作无约束；成环的剩余部分按 id 升序兜底（不阻断启动）。
func orderManifestIDsByDependencies(manifests map[string]pluginManifest, enabled map[string]bool) []string {
	ids := make([]string, 0, len(manifests))
	for id := range manifests {
		if enabled[id] {
			ids = append(ids, id)
		}
	}
	sort.Strings(ids)
	inSet := make(map[string]bool, len(ids))
	for _, id := range ids {
		inSet[id] = true
	}
	inDegree := make(map[string]int, len(ids))
	dependents := make(map[string][]string, len(ids))
	for _, id := range ids {
		for _, dep := range manifests[id].Dependencies {
			if dep.Optional || !inSet[dep.ID] || dep.ID == id {
				continue
			}
			inDegree[id]++
			dependents[dep.ID] = append(dependents[dep.ID], id)
		}
	}
	ready := make([]string, 0, len(ids))
	for _, id := range ids {
		if inDegree[id] == 0 {
			ready = append(ready, id)
		}
	}
	out := make([]string, 0, len(ids))
	for len(ready) > 0 {
		id := ready[0]
		ready = ready[1:]
		out = append(out, id)
		for _, child := range dependents[id] {
			inDegree[child]--
			if inDegree[child] == 0 {
				ready = append(ready, child)
			}
		}
	}
	if len(out) < len(ids) {
		done := make(map[string]bool, len(out))
		for _, id := range out {
			done[id] = true
		}
		for _, id := range ids {
			if !done[id] {
				out = append(out, id)
			}
		}
	}
	return out
}

// DataDir 插件持久数据目录：<dataDir>/plugin-data/<id>/。
// 位于插件安装目录之外 —— 市场更新会归档重装安装目录，数据目录原样保留；卸载时由服务层清理。
// id 不合法 / 宿主未配目录时返回空串（调用方不得拼路径）。
func (h *PluginHost) DataDir(id string) string {
	if h == nil || !pluginPackageIDPattern.MatchString(id) {
		return ""
	}
	base := h.dataDir
	if base == "" {
		base = filepath.Dir(h.dir)
	}
	return filepath.Join(base, "plugin-data", id)
}

// DeclaredManifests 磁盘上全部外部插件的 manifest（不管启停、不管进程在不在），按 id 升序。
// K0 · F3 的升级播种用它照抄「manifest 当时声明的内容」——磁盘文件是信任边界，
// 停用的插件（注册表里只有不带 permissions 的 shell）也读得到。
func (h *PluginHost) DeclaredManifests() []pluginManifest {
	h.mu.Lock()
	defer h.mu.Unlock()
	manifests, err := h.scanLocked()
	if err != nil {
		logger.Warn("external plugin manifests scan failed",
			"module", "service", "action", "declared_manifests", "resource", "plugin", "result", "degraded", "error", err)
		return nil
	}
	out := make([]pluginManifest, 0, len(manifests))
	for _, manifest := range manifests {
		out = append(out, manifest)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out
}

// Has 这个 id 是不是磁盘上的外部插件（或正被宿主看护）。
func (h *PluginHost) Has(id string) bool {
	if h == nil || strings.TrimSpace(id) == "" {
		return false
	}
	if _, err := os.Stat(filepath.Join(h.dir, id, pluginManifestFile)); err == nil {
		return true
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	_, ok := h.procs[id]
	return ok
}

// State 读一个外部插件的运行时状态；ok=false = 宿主不管这个 id。
func (h *PluginHost) State(id string) (PluginHostState, bool) {
	if h == nil {
		return PluginHostState{}, false
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	p, ok := h.procs[id]
	if !ok {
		return PluginHostState{}, false
	}
	return PluginHostState{
		ID:        p.id,
		PID:       p.pid,
		Restarts:  p.restarts,
		Crashed:   p.crashed,
		LastError: p.lastError,
		StartedAt: p.startedAt,
	}, true
}

// CLIJSONState 取 cli-json 适配器的最近调用快照；不是 cli-json 插件 / 未调用过返回 ok=false。
func (h *PluginHost) CLIJSONState(id string) (cliJSONRuntimeState, bool) {
	if h == nil {
		return cliJSONRuntimeState{}, false
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if a, ok := h.cliJSON[id]; ok {
		return a.lastState(), true
	}
	if fail, ok := h.cliJSONFails[id]; ok {
		return cliJSONRuntimeState{LastOK: false, LastError: fail}, true
	}
	return cliJSONRuntimeState{}, false
}

// Start 拉起（或重新拉起）一个外部插件。已就绪的幂等返回 nil；crashed 的会清状态重试。
func (h *PluginHost) Start(ctx context.Context, id string) error {
	if h == nil {
		return ErrPluginNotFound
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	manifest, err := h.readManifestLocked(id)
	if err != nil {
		return ErrPluginNotFound
	}
	if p, ok := h.procs[id]; ok {
		if !p.crashed && !pidGone(p.pid) {
			return nil // 已经在跑（或正在退避重启）
		}
		h.killLocked(p)
		delete(h.procs, id)
	}
	return h.startLocked(ctx, manifest)
}

// shellPlugin 停用的外部插件在清单里的占位：只有 manifest 元信息，没有任何扩展点。
// 存在意义 = 「停用 ≠ 消失」：用户在设置页看得见它、勾得回来；启用时 registerLocked
// 会摘掉这个壳、换上 /meta 问出来的真身。壳没有动作 ⇒ 规则编辑器不会列出它。
type shellPlugin struct {
	meta plugin.Meta
}

func newShellPlugin(manifest pluginManifest) plugin.Plugin {
	name := strings.TrimSpace(manifest.Name)
	if name == "" {
		name = manifest.ID
	}
	description := strings.TrimSpace(manifest.Description)
	if description == "" {
		description = "外部插件（已停用）——启用后才加载它的能力。"
	}
	return shellPlugin{meta: plugin.Meta{
		ID:             manifest.ID,
		Name:           name,
		Description:    description,
		Version:        manifest.Version,
		Icon:           manifest.Icon,
		SDKVersion:     manifest.SDKVersion,
		MinHostVersion: manifest.MinHostVersion,
		Builtin:        false,
		Transport:      manifest.Transport,
		Permissions:    manifest.Permissions,
		Provides:       manifest.Provides,
		Network:        manifest.Network,
		// 停用壳也带 manifest 里的设置 schema / 字典 / 标题：停用态下设置页仍能渲染表单
		// （勾回来之前先填好配置，比如远程访问插件的 token），而不是整块消失。
		Settings:     manifest.Settings,
		I18n:         manifest.I18n,
		Title:        manifest.Title,
		Sync:         manifest.Sync,
		Badges:       manifest.Badges,
		PublicRoutes: manifest.PublicRoutes,
		Dependencies: manifest.Dependencies,
		APIRoutes:    manifest.APIRoutes,
		CLI:          manifest.CLI,
	}}
}

func (p shellPlugin) Meta() plugin.Meta                          { return p.meta }
func (p shellPlugin) Actions() []plugin.Action                   { return nil }
func (p shellPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p shellPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p shellPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

// startLocked spawn + 等就绪 + 注册 + 叫上看护。失败时也留 state（lastError 给 UI 看）。
func (h *PluginHost) startLocked(ctx context.Context, manifest pluginManifest) error {
	if existing, ok := h.registry.Meta(manifest.ID); ok && existing.Builtin {
		return fmt.Errorf("插件 id %q 与内置插件冲突，拒绝启动", manifest.ID)
	}
	if manifest.Transport == plugin.TransportCLIJSON {
		return h.startCliJSONLocked(manifest)
	}
	p := &externalPluginProcess{
		id:         manifest.ID,
		dir:        filepath.Join(h.dir, manifest.ID),
		manifest:   manifest,
		socketPath: filepath.Join(h.dir, manifest.ID, pluginSocketFile),
		token:      newPluginToken(),
		startedAt:  time.Now(),
	}
	p.client = plugin.NewRemoteClient(p.socketPath, p.token)

	err := h.spawnLocked(ctx, p)
	if err == nil {
		err = h.registerLocked(p)
	}
	if err != nil {
		return h.failStartLocked(p, manifest.ID, err)
	}
	p.lastError = ""
	p.ready = true
	h.procs[manifest.ID] = p
	logger.Info("external plugin started",
		"module", "service", "action", "start", "resource", "plugin", "result", "ok",
		"plugin_id", manifest.ID, "pid", p.pid, "transport", plugin.TransportHTTP, "socket", p.socketPath)
	go h.supervise(p, nil)
	return nil
}

// startCliJSONLocked 注册 cli-json 适配器（无常驻进程；命令在每次调用时短生命周期拉起）。
func (h *PluginHost) startCliJSONLocked(manifest pluginManifest) error {
	dir := filepath.Join(h.dir, manifest.ID)
	dataDir := h.DataDir(manifest.ID)
	if dataDir != "" {
		if err := os.MkdirAll(dataDir, 0o700); err != nil {
			h.cliJSONFails[manifest.ID] = err.Error()
			return fmt.Errorf("创建插件数据目录失败: %w", err)
		}
	}
	adapter := newCliJSONAdapter(cliJSONAdapterMeta(manifest), *manifest.CLI, dir, dataDir)
	h.registry.Unregister(manifest.ID)
	if err := h.registry.Register(adapter); err != nil {
		h.cliJSONFails[manifest.ID] = err.Error()
		h.registerShellLocked(manifest)
		return fmt.Errorf("注册 cli-json 插件失败: %w", err)
	}
	delete(h.cliJSONFails, manifest.ID)
	h.cliJSON[manifest.ID] = adapter
	logger.Info("cli-json plugin registered",
		"module", "service", "action", "start", "resource", "plugin", "result", "ok",
		"plugin_id", manifest.ID, "transport", plugin.TransportCLIJSON)
	return nil
}

// registerShellLocked 注册停用占位壳。
//
// 已有在册条目时：只有旧的停用壳才用磁盘上的新 manifest 重刷（升级 / 重装后，壳里的版本、
// 权限、域名、替换声明不能继续留旧值，权限面板 / 诊断读到的必须是当前磁盘包的 meta）；
// 在跑的进程适配器、cli-json 适配器、判死占位都保持不动。
func (h *PluginHost) registerShellLocked(manifest pluginManifest) {
	if existing, ok := h.registry.Lookup(manifest.ID); ok {
		if _, isShell := existing.(shellPlugin); !isShell {
			return
		}
		h.registry.Unregister(manifest.ID)
		if err := h.registry.Register(newShellPlugin(manifest)); err != nil {
			logger.Warn("refresh disabled plugin shell failed",
				"module", "service", "action", "register", "resource", "plugin", "result", "failed",
				"plugin_id", manifest.ID, "error", err)
		}
		return
	}
	if err := h.registry.Register(newShellPlugin(manifest)); err != nil {
		logger.Warn("register disabled plugin shell failed",
			"module", "service", "action", "register", "resource", "plugin", "result", "failed",
			"plugin_id", manifest.ID, "error", err)
	}
}

// cliJSONAdapterMeta 构造 cli-json 适配器进注册表的 Meta（权限 / 网络 / 设置声明与 http 轨同源）。
func cliJSONAdapterMeta(manifest pluginManifest) plugin.Meta {
	name := strings.TrimSpace(manifest.Name)
	if name == "" {
		name = manifest.ID
	}
	description := strings.TrimSpace(manifest.Description)
	if description == "" {
		description = "CLI 插件（声明式外部命令）。"
	}
	return plugin.Meta{
		ID:             manifest.ID,
		Name:           name,
		Description:    description,
		Version:        manifest.Version,
		Icon:           manifest.Icon,
		SDKVersion:     manifest.SDKVersion,
		MinHostVersion: manifest.MinHostVersion,
		Builtin:        false,
		Transport:      plugin.TransportCLIJSON,
		Permissions:    manifest.Permissions,
		Network:        manifest.Network,
		Settings:       manifest.Settings,
		I18n:           manifest.I18n,
		Title:          manifest.Title,
		Sync:           manifest.Sync,
		Badges:         manifest.Badges,
		PublicRoutes:   manifest.PublicRoutes,
		Dependencies:   manifest.Dependencies,
		APIRoutes:      manifest.APIRoutes,
		CLI:            manifest.CLI,
	}
}

// failStartLocked 统一处理「spawn / register 失败」：记录 lastError、摘注册表，再决定是否看护。
// 协议版本不兼容属于永久错误（重试也必然失败），直接收走进程、留占位壳，不进看护循环（审查 MEDIUM-3）。
func (h *PluginHost) failStartLocked(p *externalPluginProcess, id string, err error) error {
	p.lastError = err.Error()
	h.procs[id] = p
	h.registry.Unregister(id)
	if errors.Is(err, ErrPluginProtocolIncompatible) {
		h.killLocked(p)
		h.registerPlaceholderLocked(p)
		return err
	}
	// 其余起不来的情况交给看护：按退避重试，连崩到上限才判死。
	go h.supervise(p, err)
	return err
}

// pluginLogMaxBytes plugin.log 的轮转阈值：超过它就把旧文件改名为 plugin.log.1。
// 包级 var 便于测试改小（生产固定 5MB）。
var pluginLogMaxBytes int64 = 5 << 20

// pluginChildEnv 返回外部插件子进程的**最小环境变量白名单**（绝不继承宿主其余环境）。
//
// 安全边界：宿主进程里可能有数据库密码、第三方 key、代理口令等敏感变量，
// 直接 os.Environ() 会把它们一并泄漏给插件。这里只放行运行插件所必需的基础变量，
// 再加四个由宿主注入的 KRSS_PLUGIN_*。代理变量大小写两种都带上（不同程序认不同写法），
// 并剥掉 URL 里内嵌的 user:pass（插件不直连出网，出网走宿主 /net 代抓，不需要代理口令）。
//
// 文件系统隔离（可移植缓解）：HOME / TMPDIR / TMP / TEMP / XDG_* 一律指到插件专属目录
// （0700），不继承真实用户 HOME，避免插件凭环境变量定位到用户配置 / 缓存目录。
func pluginChildEnv(pluginDir, socketPath, token, id, apiBase string, remoteAccess bool, pluginDataDir string) []string {
	homeDir := filepath.Join(pluginDir, ".home")
	tmpDir := filepath.Join(pluginDir, "tmp")
	_ = os.MkdirAll(filepath.Join(homeDir, ".config"), 0o700)
	_ = os.MkdirAll(filepath.Join(homeDir, ".local", "share"), 0o700)
	_ = os.MkdirAll(filepath.Join(tmpDir, "xdg-cache"), 0o700)

	allow := []string{
		"PATH", "LANG", "LC_ALL", "TZ",
		"SSL_CERT_FILE", "SSL_CERT_DIR",
		"HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY",
		"http_proxy", "https_proxy", "no_proxy", "all_proxy",
		// 评论插件的本地调试上游（仅本地预览 / 端到端测试用；默认不设置，设置后插件直连
		// 该 base 替代官方地址，不改变正常链路由宿主 /net 代抓）。
		"KRSS_BILICOMMENTS_API_BASE", "KRSS_ZHIHUCOMMENTS_API_BASE", "KRSS_YOUTUBECOMMENTS_API_BASE",
	}
	proxyKeys := map[string]bool{
		"HTTP_PROXY": true, "HTTPS_PROXY": true, "ALL_PROXY": true,
		"http_proxy": true, "https_proxy": true, "all_proxy": true,
	}
	env := make([]string, 0, len(allow)+12)
	for _, key := range allow {
		value, ok := os.LookupEnv(key)
		if !ok {
			continue
		}
		if proxyKeys[key] {
			value = stripProxyUserinfo(value)
		}
		env = append(env, key+"="+value)
	}
	// 插件专属 HOME / 临时目录 / XDG 基址，全部落在插件目录内。
	env = append(env,
		"HOME="+homeDir,
		"TMPDIR="+tmpDir,
		"TMP="+tmpDir,
		"TEMP="+tmpDir,
		"XDG_CONFIG_HOME="+filepath.Join(homeDir, ".config"),
		"XDG_DATA_HOME="+filepath.Join(homeDir, ".local", "share"),
		"XDG_CACHE_HOME="+filepath.Join(tmpDir, "xdg-cache"),
		"KRSS_PLUGIN_SOCKET="+socketPath,
		"KRSS_PLUGIN_TOKEN="+token,
		"KRSS_PLUGIN_ID="+id,
		"KRSS_PLUGIN_API="+apiBase,
	)
	// 持久数据目录（跨更新保留；卸载时宿主清理）。目录不可用时省略变量，插件用 plugin.DataDir() 判空回落。
	if pluginDataDir != "" {
		env = append(env, plugin.DataDirEnv+"="+pluginDataDir)
	}
	// 远程访问插件（已授权）：长驻隧道进程，SDK 据此跳过 CPU / 地址空间自限；
	// 与沙箱 profile 放宽同一份门禁判断（declared && granted）。未授权不注入。
	if remoteAccess {
		env = append(env, "KRSS_PLUGIN_REMOTE_ACCESS=1")
	}
	return env
}

// declaresPermission 判断权限切片是否含某权限（去空白规范化、大小写敏感；口径同
// plugin.DeclaresPermission）。空权限词返回 false。
func declaresPermission(permissions []string, want string) bool {
	want = strings.TrimSpace(want)
	if want == "" {
		return false
	}
	for _, item := range permissions {
		if strings.TrimSpace(item) == want {
			return true
		}
	}
	return false
}

// remoteAccessGranted 判断该外部插件是否已获 remote.access 授权：
//   - 无授权仓储（h.grants == nil）：沿用既有「声明即放行」口径，返回 true；
//   - 仓储在读：plugin_grants 里有 capability=remote.access 授权行才算已授权；
//     读仓储失败按未授权保守处理（不放松沙箱 / rlimit）。
func (h *PluginHost) remoteAccessGranted(ctx context.Context, pluginID string) bool {
	if h.grants == nil {
		return true
	}
	rows, err := h.grants.List(ctx, pluginID)
	if err != nil {
		logger.Warn("读插件授权失败，remote.access 按未授权保守处理",
			"module", "service", "action", "spawn", "resource", "plugin", "plugin_id", pluginID, "error", err)
		return false
	}
	for _, row := range rows {
		if row.Kind == repository.PluginGrantKindCapability &&
			strings.TrimSpace(row.Value) == plugin.PermissionRemoteAccess {
			return true
		}
	}
	return false
}

// localNetworkGranted 判断该外部插件是否已获 local.network 授权（规则同 remoteAccessGranted：
// 无授权仓储时声明即放行；有仓储时必须有 capability=local.network 的授权行，读失败保守拒绝）。
func (h *PluginHost) localNetworkGranted(ctx context.Context, pluginID string) bool {
	if h.grants == nil {
		return true
	}
	rows, err := h.grants.List(ctx, pluginID)
	if err != nil {
		logger.Warn("读插件授权失败，local.network 按未授权保守处理",
			"module", "service", "action", "spawn", "resource", "plugin", "plugin_id", pluginID, "error", err)
		return false
	}
	for _, row := range rows {
		if row.Kind == repository.PluginGrantKindCapability &&
			strings.TrimSpace(row.Value) == plugin.PermissionLocalNetwork {
			return true
		}
	}
	return false
}

// stripProxyUserinfo 剥掉代理 URL 里内嵌的账号口令（user:pass@host），避免把宿主代理
// 凭据随环境变量泄漏给插件。解析失败 / 没有 userinfo 时原样返回。
func stripProxyUserinfo(raw string) string {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.User == nil {
		return raw
	}
	u.User = nil
	return u.String()
}

// openPluginLog 打开插件日志（追加写）。超过 pluginLogMaxBytes 时先轮转：
// 已有 plugin.log.1 先删掉（只保留一代），再把 plugin.log 改名为 .1，最后新建空文件。
func openPluginLog(dir string) (*os.File, error) {
	path := filepath.Join(dir, pluginLogFile)
	if info, err := os.Stat(path); err == nil && info.Size() > pluginLogMaxBytes {
		backup := path + ".1"
		_ = os.Remove(backup)
		if err := os.Rename(path, backup); err != nil {
			return nil, err
		}
	}
	return os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
}

// resolvePluginEntry 把 manifest entrypoint 解析为插件目录内的绝对路径。
//
// 安全：① 一律转绝对路径再 exec，避免按宿主 PATH 查找可执行文件（PATH 劫持）；
// ② 拒绝解析后逃逸出插件目录的路径（.. / 拼接越界），与安装包解压时的路径校验互为纵深。
// dir 是插件目录（已转绝对），id 用于缺省 entrypoint 兜底。
func resolvePluginEntry(dir, entrypoint, id string) (string, error) {
	entry := strings.TrimSpace(entrypoint)
	if entry == "" {
		entry = "./" + id
	}
	entry = filepath.Join(dir, strings.TrimPrefix(entry, "./"))
	abs, err := filepath.Abs(entry)
	if err != nil {
		return "", fmt.Errorf("解析 entrypoint 失败: %w", err)
	}
	if abs != dir && !strings.HasPrefix(abs, dir+string(filepath.Separator)) {
		return "", fmt.Errorf("entrypoint 越出插件目录: %q", entrypoint)
	}
	return abs, nil
}

// spawnLocked 起进程 + 轮询 /ready（进程先退出算一次崩溃，不用等满超时）。
// remoteAccess = 声明了 remote.access 且已获授权：放松沙箱 profile、注入放宽 rlimit 的环境变量。
func (h *PluginHost) spawnLocked(ctx context.Context, p *externalPluginProcess) error {
	entry, err := resolvePluginEntry(p.dir, p.manifest.Entrypoint, p.id)
	if err != nil {
		return err
	}
	remoteAccess := declaresPermission(p.manifest.Permissions, plugin.PermissionRemoteAccess) &&
		h.remoteAccessGranted(ctx, p.id)
	localNetwork := declaresPermission(p.manifest.Permissions, plugin.PermissionLocalNetwork) &&
		h.localNetworkGranted(ctx, p.id)
	// 持久数据目录（跨更新保留）：先建好（0700）再生成沙箱 profile / 注入环境变量。
	pluginDataDir := h.DataDir(p.id)
	if pluginDataDir != "" {
		if err := os.MkdirAll(pluginDataDir, 0o700); err != nil {
			return fmt.Errorf("创建插件数据目录失败: %w", err)
		}
	}
	cmd, err := h.buildPluginCommand(p, entry, remoteAccess, localNetwork)
	if err != nil {
		return err
	}
	cmd.Dir = p.dir
	env := pluginChildEnv(p.dir, p.socketPath, p.token, p.id, h.apiBase, remoteAccess, pluginDataDir)
	// 走包装进程时打上标记 + 目标路径；包装进程据此先收紧 rlimit 再 exec 成插件。
	if wrapper := h.resolveWrapperBinary(); wrapper != "" {
		env = append(env, envPluginWrap+"=1", envPluginTarget+"="+entry)
	}
	cmd.Env = env
	// 独立进程组（Unix）：停用 / 强杀按整组收，派生孙进程一并退出。
	applyChildProcAttr(cmd)
	// 插件自己的 stdout/stderr 落插件目录（宿主不吞，排障能看）。
	var logFile *os.File
	if f, err := openPluginLog(p.dir); err == nil {
		logFile = f
		cmd.Stdout = f
		cmd.Stderr = f
	}
	if err := cmd.Start(); err != nil {
		if logFile != nil {
			_ = logFile.Close()
		}
		return fmt.Errorf("启动 %s 失败: %w", entry, err)
	}
	attachPluginJob(p, cmd)
	exited := make(chan error, 1)
	p.cmd = cmd
	p.pid = cmd.Process.Pid
	// Setpgid 且 Pgid=0 ⇒ 新进程组 ID 等于子进程 pid。
	p.pgid = cmd.Process.Pid
	p.logFile = logFile
	p.exited = exited
	p.startedAt = time.Now()
	go func() { exited <- cmd.Wait() }()

	deadline := time.Now().Add(h.readyTimeout)
	var lastErr error
	for {
		select {
		case werr := <-exited:
			exited <- werr // 放回去，看护还要读退出原因
			if werr == nil {
				werr = fmt.Errorf("进程已退出")
			}
			return fmt.Errorf("插件进程启动后立即退出: %w", werr)
		default:
		}
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		lastErr = p.client.Ready(ctx)
		cancel()
		if lastErr == nil {
			// 目录 / socket 收紧到 owner 权限（同机其他本地用户不可读）；SDK 侧已 chmod 0600，
			// 这里是宿主侧纵深兜底。
			_ = os.Chmod(p.dir, 0o700)
			_ = os.Chmod(p.socketPath, 0o600)
			h.startMemoryWatchdog(p)
			return nil
		}
		if time.Now().After(deadline) {
			_ = cmd.Process.Kill()
			return fmt.Errorf("%s 内没就绪: %w", h.readyTimeout, lastErr)
		}
		time.Sleep(pluginReadyPoll)
	}
}

// pluginAPIVersion 读外部插件适配器自报的协议版本。没实现 APIVersion() 的（旧适配器 / 非外部）
// 返回 0，按「不兼容」处理，提示用新 SDK 重编。
func pluginAPIVersion(p plugin.Plugin) int {
	if a, ok := p.(interface{ APIVersion() int }); ok {
		return a.APIVersion()
	}
	return 0
}

// registerLocked 拉 /meta 并注册（重启用/崩溃重启后要重新注册，meta 可能变了）。
func (h *PluginHost) registerLocked(p *externalPluginProcess) error {
	ctx, cancel := context.WithTimeout(context.Background(), h.readyTimeout)
	defer cancel()
	remote, err := p.client.Plugin(ctx)
	if err != nil {
		return fmt.Errorf("读 /meta 失败: %w", err)
	}
	// 协议版本校验：插件自报的 apiVersion 必须与宿主一致；缺省 0（旧 SDK）也按不兼容处理。
	if got := pluginAPIVersion(remote); got != plugin.ProtocolVersion {
		return fmt.Errorf("%w：需要 v%d，插件报 v%d（插件需用新 SDK 重新编译）", ErrPluginProtocolIncompatible, plugin.ProtocolVersion, got)
	}
	remote = plugin.AttachManifest(remote, p.manifest.Contributions, p.manifest.Views, p.manifest.Permissions, p.manifest.Network, p.manifest.CredentialSites, p.manifest.Sections, p.manifest.Settings)
	remote = plugin.AttachCredentialSiteFrom(remote, p.manifest.CredentialSiteFrom)
	remote = plugin.AttachSyncManifest(remote, p.manifest.Sync)
	remote = plugin.AttachAreaManifest(remote, p.manifest.Areas, p.manifest.I18n)
	remote = plugin.AttachTitle(remote, p.manifest.Title)
	remote = plugin.AttachIcon(remote, p.manifest.Icon)
	remote = plugin.AttachPublicRoutes(remote, p.manifest.PublicRoutes)
	remote = plugin.AttachAPIRoutes(remote, p.manifest.APIRoutes)
	remote = plugin.AttachEvents(remote, p.manifest.Events)
	remote = plugin.AttachDependencies(remote, p.manifest.Dependencies)
	remote = plugin.AttachBadges(remote, p.manifest.Badges)
	remote = plugin.AttachProvides(remote, p.manifest.Provides)
	h.registry.Unregister(p.id) // 幂等：换一份适配器（旧 client 可能已死）
	if err := h.registry.Register(remote); err != nil {
		return fmt.Errorf("注册外部插件失败: %w", err)
	}
	return nil
}

// supervise 看护一个插件进程：退出 → 指数退避重启；连崩满 maxPluginCrashes 判死停手。
// initialErr 非 nil 表示「第一次就没起来」（进程可能根本没在跑）。
func (h *PluginHost) supervise(p *externalPluginProcess, initialErr error) {
	err := initialErr
	for {
		if err == nil {
			err = <-p.exited // 等真退出（spawn 成功时才有）
		}
		if p.stopping.Load() {
			return
		}

		h.mu.Lock()
		p.restarts++
		attempt := p.restarts
		p.lastError = fmt.Sprintf("第 %d 次崩溃: %v", attempt, err)
		crashOut := attempt >= maxPluginCrashes
		if crashOut {
			p.crashed = true
			// 判死的插件也要在清单里露脸（否则用户只看到它「凭空消失」），带 lastError 显示「已崩溃」。
			// 放在同一把锁里：观测到 crashed 的同时清单已经能查到它。
			h.registerPlaceholderLocked(p)
		}
		h.mu.Unlock()

		logger.Warn("external plugin exited",
			"module", "service", "action", "supervise", "resource", "plugin", "result", "exited",
			"plugin_id", p.id, "restarts", attempt, "crashed", crashOut, "error", err)

		if crashOut {
			h.killLocked(p)
			return
		}
		if !h.sleepBackoff(p, attempt) {
			return
		}

		h.mu.Lock()
		h.killLocked(p) // 收拾上一轮残留（/meta 失败那种：进程可能还在）
		spawnErr := h.spawnLocked(context.Background(), p)
		if spawnErr == nil {
			spawnErr = h.registerLocked(p)
		}
		if spawnErr == nil {
			p.lastError = ""
			p.ready = true
		} else {
			p.lastError = spawnErr.Error()
		}
		h.mu.Unlock()
		err = spawnErr
	}
}

// sleepBackoff 指数退避（1s→2s→4s…封顶）；被停用打断返回 false。
func (h *PluginHost) sleepBackoff(p *externalPluginProcess, attempt int) bool {
	delay := h.backoffBase
	for i := 1; i < attempt; i++ {
		delay *= 2
		if delay >= h.backoffMax {
			break
		}
	}
	if delay > h.backoffMax {
		delay = h.backoffMax
	}
	deadline := time.Now().Add(delay)
	for time.Now().Before(deadline) {
		if p.stopping.Load() {
			return false
		}
		time.Sleep(pluginReadyPoll)
	}
	return !p.stopping.Load()
}

// StopPlugin 停用一个外部插件（SIGTERM → 宽限 → SIGKILL），清 socket、摘注册表。
func (h *PluginHost) StopPlugin(id string) {
	if h == nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	h.stopLocked(id)
}

// Stop 停掉全部外部插件（main.go 关停流程调；测试 t.Cleanup 也调）。
func (h *PluginHost) Stop() {
	if h == nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for id := range h.procs {
		h.stopLocked(id)
	}
}

// Archive 把一个外部插件的目录改名留底：进程在跑先停，插件目录改名为 <id>.removed-<UTC 时间戳>
// （不真删，可人工恢复），从 procs 移除并摘注册表，返回归档后的目录路径。
// 注意：这只给「市场更新」用（装新版本前把旧目录留下作回滚余量），**不再用于卸载**——
// 卸载走 Remove 彻底删除。改名后目录已不叫 <id>，Ensure/scanLocked 不会立刻把它重新扫成「新发现的插件」。
// 目录本来就不在时返回空串（仅摘注册表），仍算成功（幂等）。
func (h *PluginHost) Archive(id string) (string, error) {
	if h == nil {
		return "", ErrPluginNotFound
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	// 进程在跑先收走（stopLocked 会删 procs[id] 并摘注册表；目录此时还在）。
	if _, ok := h.procs[id]; ok {
		h.stopLocked(id)
	}
	dir := filepath.Join(h.dir, id)
	archivePath := ""
	if _, err := os.Stat(dir); err == nil {
		archivePath = dir + archivedPluginMarker + time.Now().UTC().Format("20060102T150405Z")
		if err := os.Rename(dir, archivePath); err != nil {
			return "", fmt.Errorf("归档插件目录 %s 失败: %w", dir, err)
		}
	} else if !os.IsNotExist(err) {
		return "", fmt.Errorf("检查插件目录 %s 失败: %w", dir, err)
	}
	// 停用态下没有进程，但注册表里可能有 manifest 空壳；统一摘一次（对已摘的幂等）。
	delete(h.procs, id)
	h.registry.Unregister(id)
	return archivePath, nil
}

// Remove 直接删除一个插件目录（不保留归档）。两处用：① 卸载外部插件（用户明确要清干净）；
// ② 「刚解压出来、还没交给用户」的安装失败半成品清理（留底只会变垃圾）。
// 与 Archive 的区别：Archive 改名留底供市场更新回滚；Remove 是 os.RemoveAll 真删。
// 停进程（若有）→ 删目录 → 摘注册表，删目录失败只返回错误不 panic。
func (h *PluginHost) Remove(id string) error {
	if h == nil {
		return ErrPluginNotFound
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if _, ok := h.procs[id]; ok {
		h.stopLocked(id)
	}
	dir := filepath.Join(h.dir, id)
	if err := os.RemoveAll(dir); err != nil {
		return fmt.Errorf("删除插件目录 %s 失败: %w", dir, err)
	}
	delete(h.procs, id)
	h.registry.Unregister(id)
	return nil
}

// CleanupArchives 清理某个插件自己的旧归档目录（<id>.removed-*），只保留最近 keep 份。
// 更新成功后调用：scanLocked 会跳过归档目录所以功能无碍，但反复更新会把完整旧版本一直攒在
// plugins/ 下占盘。只按 <id>.removed- 前缀精确匹配，不碰别的插件的归档，也不碰在用的 <id>。
// 归档名里的时间戳是 UTC、定长（20060102T150405Z），字典序即时间序，排序后留末 keep 个。
func (h *PluginHost) CleanupArchives(id string, keep int) error {
	if h == nil || strings.TrimSpace(id) == "" {
		return nil
	}
	if keep < 0 {
		keep = 0
	}
	entries, err := os.ReadDir(h.dir)
	if err != nil {
		return fmt.Errorf("扫插件目录 %s 失败: %w", h.dir, err)
	}
	prefix := id + archivedPluginMarker
	names := make([]string, 0, 4)
	for _, e := range entries {
		if e.IsDir() && strings.HasPrefix(e.Name(), prefix) {
			names = append(names, e.Name())
		}
	}
	if len(names) <= keep {
		return nil
	}
	sort.Sort(sort.Reverse(sort.StringSlice(names)))
	var firstErr error
	for _, name := range names[keep:] {
		if err := os.RemoveAll(filepath.Join(h.dir, name)); err != nil {
			if firstErr == nil {
				firstErr = err
			}
			logger.Warn("external plugin: 清理旧归档失败",
				"module", "service", "action", "cleanup", "resource", "plugin", "result", "failed",
				"plugin_id", id, "archive", name, "error", err)
		}
	}
	return firstErr
}

// InstallPackage 安装一个 zip 插件包（设置页「添加插件」用）。
//
// 包结构：zip 根目录直接放 plugin.json，或只有一个顶层目录、plugin.json 在其中。
// 解压前逐项校验路径（拒绝绝对路径 / .. / 符号链接）与总量（防 zip 炸弹），
// 校验 manifest.id 与 entrypoint 后才整体落到 <plugins>/<id>；同名目录已存在则回
// ErrPluginPackageExists。新插件沿用宿主既有安全策略：首次发现一律停用，由用户显式启用。
func (h *PluginHost) InstallPackage(ctx context.Context, filename string, r io.ReaderAt, size int64) (string, error) {
	if h == nil {
		return "", ErrPluginPackageInvalid
	}
	if !strings.EqualFold(filepath.Ext(filename), ".zip") {
		return "", fmt.Errorf("%w：只支持 .zip 插件包", ErrPluginPackageInvalid)
	}
	if size <= 0 || size > pluginPackageMaxBytes {
		return "", fmt.Errorf("%w：插件包大小需在 1 字节到 %d MB 之间", ErrPluginPackageInvalid, pluginPackageMaxBytes>>20)
	}
	zr, err := zip.NewReader(r, size)
	if err != nil {
		return "", fmt.Errorf("%w：zip 解析失败：%v", ErrPluginPackageInvalid, err)
	}
	if len(zr.File) > pluginPackageMaxFiles {
		return "", fmt.Errorf("%w：文件数超过 %d", ErrPluginPackageInvalid, pluginPackageMaxFiles)
	}

	// 解压到 <data>/../.plugin-upload-*，与最终目录同一文件系统，最后 rename 原子落位。
	parent := filepath.Dir(h.dir)
	if err := os.MkdirAll(parent, 0o755); err != nil {
		return "", fmt.Errorf("创建临时目录失败：%w", err)
	}
	tmp, err := os.MkdirTemp(parent, ".plugin-upload-")
	if err != nil {
		return "", fmt.Errorf("创建临时目录失败：%w", err)
	}
	defer os.RemoveAll(tmp)

	var expanded int64
	for _, zf := range zr.File {
		name := filepath.Clean(strings.ReplaceAll(zf.Name, "\\", "/"))
		if name == "." || name == "" {
			continue
		}
		if isArchiveMetadataPath(name) {
			// Finder 压缩会带 __MACOSX/ 与 ._* 元数据；不是插件文件，跳过。
			continue
		}
		if filepath.IsAbs(name) || name == ".." || strings.HasPrefix(name, ".."+string(filepath.Separator)) {
			return "", fmt.Errorf("%w：包内路径越界：%s", ErrPluginPackageInvalid, zf.Name)
		}
		target := filepath.Join(tmp, name)
		if target != tmp && !strings.HasPrefix(target, tmp+string(filepath.Separator)) {
			return "", fmt.Errorf("%w：包内路径越界：%s", ErrPluginPackageInvalid, zf.Name)
		}
		if zf.FileInfo().IsDir() {
			if err := os.MkdirAll(target, 0o755); err != nil {
				return "", fmt.Errorf("创建目录失败：%w", err)
			}
			continue
		}
		if zf.Mode()&os.ModeSymlink != 0 {
			return "", fmt.Errorf("%w：不允许符号链接：%s", ErrPluginPackageInvalid, zf.Name)
		}
		if zf.UncompressedSize64 > uint64(pluginPackageMaxExpand) {
			return "", fmt.Errorf("%w：单文件解压后超过 %d MB", ErrPluginPackageInvalid, pluginPackageMaxExpand>>20)
		}
		expanded += int64(zf.UncompressedSize64)
		if expanded > pluginPackageMaxExpand {
			return "", fmt.Errorf("%w：解压后总大小超过 %d MB", ErrPluginPackageInvalid, pluginPackageMaxExpand>>20)
		}
		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return "", fmt.Errorf("创建目录失败：%w", err)
		}
		mode := zf.Mode().Perm()
		if mode == 0 {
			mode = 0o644
		}
		dst, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
		if err != nil {
			return "", fmt.Errorf("写入文件失败：%w", err)
		}
		src, err := zf.Open()
		if err != nil {
			dst.Close()
			return "", fmt.Errorf("%w：读取包内文件失败：%v", ErrPluginPackageInvalid, err)
		}
		_, copyErr := io.CopyN(dst, src, int64(zf.UncompressedSize64)+1)
		closeErr := src.Close()
		dst.Close()
		if copyErr != nil && copyErr != io.EOF {
			return "", fmt.Errorf("%w：解压文件失败：%v", ErrPluginPackageInvalid, copyErr)
		}
		if closeErr != nil {
			return "", fmt.Errorf("读取包内文件失败：%w", closeErr)
		}
	}

	root := tmp
	if _, err := os.Stat(filepath.Join(root, pluginManifestFile)); err != nil {
		entries, readErr := os.ReadDir(tmp)
		if readErr != nil {
			return "", fmt.Errorf("%w：读取临时目录失败：%v", ErrPluginPackageInvalid, readErr)
		}
		var dirs []string
		for _, e := range entries {
			if e.IsDir() && !isArchiveMetadataPath(e.Name()) {
				dirs = append(dirs, e.Name())
			}
		}
		if len(dirs) != 1 {
			return "", fmt.Errorf("%w：plugin.json 需在包根目录，或唯一顶层目录内", ErrPluginPackageInvalid)
		}
		root = filepath.Join(tmp, dirs[0])
	}
	manifestBytes, err := os.ReadFile(filepath.Join(root, pluginManifestFile))
	if err != nil {
		return "", fmt.Errorf("%w：缺少 plugin.json", ErrPluginPackageInvalid)
	}
	var manifest pluginManifest
	if err := json.Unmarshal(manifestBytes, &manifest); err != nil {
		return "", fmt.Errorf("%w：plugin.json 不是合法 JSON：%v", ErrPluginPackageInvalid, err)
	}
	manifest.ID = strings.TrimSpace(manifest.ID)
	if manifest.ID == "" || !pluginPackageIDPattern.MatchString(manifest.ID) || strings.Contains(manifest.ID, archivedPluginMarker) {
		return "", fmt.Errorf("%w：plugin.json 的 id 不合法（只允许字母数字 . _ -，且不能含 %s）", ErrPluginPackageInvalid, archivedPluginMarker)
	}
	manifest.Name = strings.TrimSpace(manifest.Name)
	manifest.Version = strings.TrimSpace(manifest.Version)
	if manifest.Name == "" || manifest.Version == "" {
		return "", fmt.Errorf("%w：plugin.json 的 name/version 不能为空", ErrPluginPackageInvalid)
	}
	if err := ValidateStrictSemVer(manifest.Version); err != nil {
		return "", fmt.Errorf("%w: version %v", ErrPluginPackageInvalid, err)
	}
	// 图标不做白名单/路径校验拒收：icon 可为包内相对路径或外部 https 网址，安装后由
	// host 解析；没提供或来源非法时前端统一显示默认图标，不影响安装。
	manifest.Icon = strings.TrimSpace(manifest.Icon)
	// 通用角标声明：只校验 id 合法且不重复；图标文件缺失在加载时回落插件图标，不阻塞安装。
	if err := validatePluginBadges(manifest.Badges); err != nil {
		return "", fmt.Errorf("%w：badges 无效：%v", ErrPluginPackageInvalid, err)
	}
	if manifest.Transport == "" {
		manifest.Transport = plugin.TransportHTTP
	}
	switch manifest.Transport {
	case plugin.TransportHTTP, plugin.TransportCLIJSON:
	default:
		return "", fmt.Errorf("%w：transport=%q 不支持（仅 http / cli-json）", ErrPluginPackageInvalid, manifest.Transport)
	}
	if manifest.Transport == plugin.TransportCLIJSON {
		spec, err := plugin.NormalizeCliJSONSpec(manifest.CLI)
		if err != nil {
			return "", fmt.Errorf("%w：cli 段无效：%v", ErrPluginPackageInvalid, err)
		}
		manifest.CLI = spec
	}
	// 兼容声明形状校验：sdkVersion / minHostVersion 必须是严格 SemVer（缺省放行旧插件）；
	// 非法形状在安装前就拒收并给出明确错误，而不是静默通过或走到分段比较时崩。
	if err := ValidateStrictSemVer(manifest.SDKVersion); err != nil {
		return "", fmt.Errorf("%w: sdkVersion %v", ErrPluginPackageInvalid, err)
	}
	if err := ValidateStrictSemVer(manifest.MinHostVersion); err != nil {
		return "", fmt.Errorf("%w: minHostVersion %v", ErrPluginPackageInvalid, err)
	}
	// 兼容校验：SDK 版本 / 最低宿主版本不满足直接拒收（字段缺省的旧插件放行）。
	if err := checkPluginCompat(manifest.SDKVersion, manifest.MinHostVersion); err != nil {
		return "", err
	}
	// 权限词不再作为安装门槛：未知词可能是新宿主的能力词，旧宿主放行安装后由授权链路
	// （declaredPluginGrants）归类到 UnknownCapabilities 并禁止授权，不绕过任何能力门控。
	// publicRoutes 是匿名公开路由声明，仍须校验前缀合法且同时声明 public:http 权限。
	for i := range manifest.PublicRoutes {
		prefix, err := plugin.NormalizePublicPrefix(manifest.PublicRoutes[i].Prefix)
		if err != nil {
			return "", fmt.Errorf("%w：publicRoutes 无效：%v", ErrPluginPackageInvalid, err)
		}
		manifest.PublicRoutes[i].Prefix = prefix
	}
	if err := plugin.ValidatePublicRoutes(manifest.PublicRoutes); err != nil {
		return "", fmt.Errorf("%w：publicRoutes 无效：%v", ErrPluginPackageInvalid, err)
	}
	if len(manifest.PublicRoutes) > 0 && !manifestHasPermission(manifest.Permissions, plugin.PermissionPublicHTTP) {
		return "", fmt.Errorf("%w：声明 publicRoutes 必须同时声明 public:http 权限", ErrPluginPackageInvalid)
	}
	for i := range manifest.APIRoutes {
		prefix, err := plugin.NormalizeAPIPrefix(manifest.APIRoutes[i].Prefix)
		if err != nil {
			return "", fmt.Errorf("%w：apiRoutes 无效：%v", ErrPluginPackageInvalid, err)
		}
		manifest.APIRoutes[i].Prefix = prefix
	}
	if err := plugin.ValidateAPIRoutes(manifest.APIRoutes); err != nil {
		return "", fmt.Errorf("%w：apiRoutes 无效：%v", ErrPluginPackageInvalid, err)
	}
	if len(manifest.APIRoutes) > 0 && !manifestHasPermission(manifest.Permissions, plugin.PermissionAPIHTTP) {
		return "", fmt.Errorf("%w：声明 apiRoutes 必须同时声明 api:http 权限", ErrPluginPackageInvalid)
	}
	if err := plugin.ValidatePublicAPIRouteSet(
		map[string][]plugin.PublicRoute{manifest.ID: manifest.PublicRoutes},
		map[string][]plugin.APIRoute{manifest.ID: manifest.APIRoutes},
	); err != nil {
		return "", fmt.Errorf("%w：%v", ErrPluginPackageInvalid, err)
	}
	deps, depErr := NormalizePluginDependencies(manifest.ID, manifest.Dependencies)
	if depErr != nil {
		return "", fmt.Errorf("%w：dependencies 无效：%v", ErrPluginPackageInvalid, depErr)
	}
	manifest.Dependencies = deps
	if meta, ok := h.registry.Meta(manifest.ID); ok && meta.Builtin {
		return "", fmt.Errorf("%w：id %s 是内置插件，不能覆盖", ErrPluginPackageExists, manifest.ID)
	}
	if manifest.Transport == plugin.TransportCLIJSON {
		cleanCmd, err := plugin.SafePluginRelPath(manifest.CLI.Command)
		if err != nil {
			return "", fmt.Errorf("%w：cli.command 非法: %v", ErrPluginPackageInvalid, err)
		}
		cmdPath := filepath.Join(root, cleanCmd)
		cmdInfo, err := os.Stat(cmdPath)
		if err != nil || cmdInfo.IsDir() {
			return "", fmt.Errorf("%w：cli.command 必须是存在的普通文件：%s", ErrPluginPackageInvalid, manifest.CLI.Command)
		}
		// 打包常丢可执行位；至少给 owner 执行权限，否则拉起命令会 permission denied。
		if cmdInfo.Mode().Perm()&0o111 == 0 {
			if err := os.Chmod(cmdPath, cmdInfo.Mode().Perm()|0o111); err != nil {
				return "", fmt.Errorf("设置 cli.command 可执行权限失败：%w", err)
			}
		}
	} else {
		entrypoint := strings.TrimSpace(manifest.Entrypoint)
		cleanEntrypoint := filepath.Clean(entrypoint)
		if entrypoint == "" || filepath.IsAbs(entrypoint) || cleanEntrypoint == ".." || strings.HasPrefix(cleanEntrypoint, ".."+string(filepath.Separator)) {
			return "", fmt.Errorf("%w：entrypoint 必须是插件目录内的相对路径", ErrPluginPackageInvalid)
		}
		entryPath := filepath.Join(root, cleanEntrypoint)
		entryInfo, err := os.Stat(entryPath)
		if err != nil || entryInfo.IsDir() {
			return "", fmt.Errorf("%w：entrypoint 必须是存在的普通文件：%s", ErrPluginPackageInvalid, entrypoint)
		}
		// Windows 打的 zip 常丢可执行位；插件入口至少要给 owner 执行权限，否则 spawn 会 permission denied。
		if entryInfo.Mode().Perm()&0o111 == 0 {
			if err := os.Chmod(entryPath, entryInfo.Mode().Perm()|0o111); err != nil {
				return "", fmt.Errorf("设置 entrypoint 可执行权限失败：%w", err)
			}
		}
	}

	// 存在性检查与 rename 放在同一把锁里：两个并发同 id 上传只有一个能落位，另一个得到 409。
	h.mu.Lock()
	defer h.mu.Unlock()
	targetDir := filepath.Join(h.dir, manifest.ID)
	if manifests, err := h.scanLocked(); err == nil {
		existingRoutes := make(map[string][]plugin.PublicRoute, len(manifests))
		existingAPIRoutes := make(map[string][]plugin.APIRoute, len(manifests))
		for id, existing := range manifests {
			if id != manifest.ID {
				existingRoutes[id] = existing.PublicRoutes
				existingAPIRoutes[id] = existing.APIRoutes
			}
		}
		if err := plugin.PublicRouteConflictWith(manifest.ID, existingRoutes, manifest.PublicRoutes); err != nil {
			return "", fmt.Errorf("%w：%v", ErrPluginPackageInvalid, err)
		}
		if err := plugin.APIRouteConflictWith(manifest.ID, existingAPIRoutes, manifest.APIRoutes); err != nil {
			return "", fmt.Errorf("%w：%v", ErrPluginPackageInvalid, err)
		}
		if err := plugin.APIRouteCrossConflictWith(manifest.ID, existingRoutes, existingAPIRoutes, manifest.PublicRoutes, manifest.APIRoutes); err != nil {
			return "", fmt.Errorf("%w：%v", ErrPluginPackageInvalid, err)
		}
	}
	if _, err := os.Stat(targetDir); err == nil {
		return "", fmt.Errorf("%w：%s 已存在，请先卸载旧版本", ErrPluginPackageExists, manifest.ID)
	} else if !os.IsNotExist(err) {
		return "", fmt.Errorf("检查目标目录失败：%w", err)
	}
	if err := os.MkdirAll(h.dir, 0o755); err != nil {
		return "", fmt.Errorf("创建插件目录失败：%w", err)
	}
	if err := os.Rename(root, targetDir); err != nil {
		return "", fmt.Errorf("安装插件目录失败：%w", err)
	}
	// 新装插件一律先停用；即使 plugins 表里有同 id 的历史残留行（如上次卸载失败）也不继承旧启用位。
	if err := h.plugins.Upsert(ctx, manifest.ID, false); err != nil {
		return manifest.ID, err
	}
	if err := h.syncLocked(ctx); err != nil {
		return manifest.ID, err
	}
	return manifest.ID, nil
}

// isArchiveMetadataPath 判断 zip 内是否为 Finder/Windows 压缩工具附带的元数据，不是插件文件。
func isArchiveMetadataPath(name string) bool {
	clean := filepath.ToSlash(filepath.Clean(name))
	base := filepath.Base(clean)
	return clean == "__MACOSX" || strings.HasPrefix(clean, "__MACOSX/") || base == ".DS_Store" || strings.HasPrefix(base, "._")
}

func (h *PluginHost) stopLocked(id string) {
	if _, ok := h.cliJSON[id]; ok {
		delete(h.cliJSON, id)
		h.registry.Unregister(id)
		logger.Info("cli-json plugin stopped",
			"module", "service", "action", "stop", "resource", "plugin", "result", "ok",
			"plugin_id", id)
		return
	}
	p, ok := h.procs[id]
	if !ok {
		return
	}
	p.stopping.Store(true)
	if p.cmd != nil && p.cmd.Process != nil {
		signalPlugin(p, pluginSigTerm)
		deadline := time.Now().Add(h.stopGrace)
		for time.Now().Before(deadline) && processAlive(p.pid) {
			time.Sleep(pluginReadyPoll)
		}
		if processAlive(p.pid) {
			killPlugin(p)
			killDeadline := time.Now().Add(pluginKillWait)
			for time.Now().Before(killDeadline) && processAlive(p.pid) {
				time.Sleep(pluginReadyPoll)
			}
		}
	}
	cleanupPluginProc(p)
	if p.logFile != nil {
		_ = p.logFile.Close()
	}
	if p.client != nil {
		p.client.Close()
	}
	_ = os.Remove(p.socketPath)
	delete(h.procs, id)
	h.registry.Unregister(id)

	logger.Info("external plugin stopped",
		"module", "service", "action", "stop", "resource", "plugin", "result", "ok",
		"plugin_id", id, "pid", p.pid)
}

// registerPlaceholderLocked 判死的插件在清单里留一个空壳（无扩展点），让 LastError 有地方挂。
func (h *PluginHost) registerPlaceholderLocked(p *externalPluginProcess) {
	if existing, ok := h.registry.Meta(p.id); ok && existing.Transport == plugin.TransportHTTP && p.ready {
		return // 它曾经真起来过：注册的是真适配器，留着（调用会报连接失败，比消失更诚实）
	}
	h.registry.Unregister(p.id)
	if err := h.registry.Register(placeholderPlugin{manifest: p.manifest}); err != nil {
		logger.Warn("external plugin placeholder skipped",
			"module", "service", "action", "register", "resource", "plugin", "result", "skipped",
			"plugin_id", p.id, "error", err)
	}
}

// placeholderPlugin 起不来 / 判死的插件在清单里的占位（一个扩展点都没有，只有 Meta + lastError）。
type placeholderPlugin struct {
	manifest pluginManifest
}

func (p placeholderPlugin) Meta() plugin.Meta {
	return plugin.Meta{
		ID:                 p.manifest.ID,
		Name:               p.manifest.Name,
		Description:        "外部插件（未能启动，详见 lastError）",
		Version:            p.manifest.Version,
		Icon:               p.manifest.Icon,
		SDKVersion:         p.manifest.SDKVersion,
		MinHostVersion:     p.manifest.MinHostVersion,
		Builtin:            false,
		Transport:          p.manifest.Transport,
		Permissions:        p.manifest.Permissions,
		Network:            p.manifest.Network,
		CredentialSites:    p.manifest.CredentialSites,
		CredentialSiteFrom: p.manifest.CredentialSiteFrom,
		// 与停用壳同理：起不来的插件也保留 manifest 设置 schema，排障时能看到并修改配置。
		Settings:     p.manifest.Settings,
		I18n:         p.manifest.I18n,
		Title:        p.manifest.Title,
		Badges:       p.manifest.Badges,
		PublicRoutes: p.manifest.PublicRoutes,
		Dependencies: p.manifest.Dependencies,
		APIRoutes:    p.manifest.APIRoutes,
		CLI:          p.manifest.CLI,
	}
}
func (placeholderPlugin) Actions() []plugin.Action                   { return nil }
func (placeholderPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (placeholderPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (placeholderPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

// killLocked 强杀一个残留进程（崩溃重启前 / 判死后收尾）。不摘注册表。
func (h *PluginHost) killLocked(p *externalPluginProcess) {
	if p == nil || p.cmd == nil || p.cmd.Process == nil {
		return
	}
	if !processAlive(p.pid) {
		cleanupPluginProc(p)
		return
	}
	killPlugin(p)
	deadline := time.Now().Add(pluginKillWait)
	for time.Now().Before(deadline) && processAlive(p.pid) {
		time.Sleep(pluginReadyPoll)
	}
	cleanupPluginProc(p)
}

// Decorate 把运行时故障与磁盘 manifest 的兼容声明填进清单（Catalog 末尾调；crashed/起不来的插件因此对 UI 可见）。
func (h *PluginHost) Decorate(items []plugin.CatalogItem) {
	if h == nil || len(items) == 0 {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for i := range items {
		// 兼容声明以磁盘 manifest 为信任边界：运行中的插件 /meta 可能来自旧 SDK，不能拿来判版本。
		if !items[i].Builtin {
			if manifest, err := h.readManifestLocked(items[i].ID); err == nil {
				items[i].SDKVersion = manifest.SDKVersion
				items[i].MinHostVersion = manifest.MinHostVersion
				// 版本号同属信任边界：依赖门禁 / 诊断 / upgrade 生命周期统一以磁盘 manifest 为准，
				// 不采信运行中进程 /meta 自报（可能来自旧二进制或与磁盘不一致）。
				if v := strings.TrimSpace(manifest.Version); v != "" {
					items[i].Version = v
				}
			}
		}
		p, ok := h.procs[items[i].ID]
		if !ok || p.lastError == "" {
			continue
		}
		if p.crashed {
			items[i].LastError = fmt.Sprintf("已崩溃（连续 %d 次）: %s", p.restarts, p.lastError)
			continue
		}
		items[i].LastError = p.lastError
	}
}

// clientFor 拿一个在跑插件的客户端（设置 / 动作测试路由用）。
func (h *PluginHost) clientFor(id string) (*plugin.RemoteClient, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	p, ok := h.procs[id]
	if !ok || p.crashed || pidGone(p.pid) {
		return nil, ErrPluginNotFound
	}
	return p.client, nil
}

// GetSettings 读外部插件设置（裸键；掩码由 service 层统一做）。
func (h *PluginHost) GetSettings(ctx context.Context, id string) (map[string]string, error) {
	client, err := h.clientFor(id)
	if err != nil {
		return nil, err
	}
	return client.GetSettings(ctx)
}

// readSettingsFile 直接读磁盘上外部插件目录下的 settings.json（裸键）。
// 不走在跑进程：停用/崩溃/尚未拉起的插件也能读到上次落盘的设置；文件缺失或 JSON 坏 ⇒ 返回 nil。
func (h *PluginHost) readSettingsFile(id string) map[string]string {
	if h == nil || strings.TrimSpace(id) == "" {
		return nil
	}
	path := filepath.Join(h.dir, id, "settings.json")
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var values map[string]string
	if err := json.Unmarshal(raw, &values); err != nil {
		return nil
	}
	return values
}

// PutSettings 写外部插件设置，返回写完的值。
func (h *PluginHost) PutSettings(ctx context.Context, id string, values map[string]string) (map[string]string, error) {
	client, err := h.clientFor(id)
	if err != nil {
		return nil, err
	}
	return client.PutSettings(ctx, values)
}

// writeSettingsFile 在插件进程不可用/未启动时直接落盘 settings.json（原子替换）。
// 仅宿主内部的凭证反向同步使用；正常设置保存仍走插件 RPC，让插件进程自己感知变更。
func (h *PluginHost) writeSettingsFile(id string, values map[string]string) error {
	if h == nil || strings.TrimSpace(id) == "" {
		return errors.New("plugin host unavailable")
	}
	dir := filepath.Join(h.dir, id)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(values, "", "  ")
	if err != nil {
		return err
	}
	path := filepath.Join(dir, "settings.json")
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// TestAction 让外部插件的动作自己发一条测试。
func (h *PluginHost) TestAction(ctx context.Context, id, actionID string) error {
	client, err := h.clientFor(id)
	if err != nil {
		return err
	}
	return client.TestAction(ctx, actionID)
}

// UIAsset 取外部插件自带的界面资源（56-24）：宿主把 /api/plugins/:id/ui/* 转成插件的 GET /ui/<rest>。
// 外部插件不实现 plugin.UIAssets（那是内置插件 embed.FS 的路），资源一定在插件进程这边。
func (h *PluginHost) UIAsset(ctx context.Context, id, subpath string) (plugin.UIAssetFile, error) {
	client, err := h.clientFor(id)
	if err != nil {
		return plugin.UIAssetFile{}, err
	}
	return client.UIAsset(ctx, subpath)
}

// newPluginToken 每次 spawn 新生成的共享密钥（16 字节随机 → hex）。
func newPluginToken() string {
	buf := make([]byte, 16)
	if _, err := rand.Read(buf); err != nil {
		// crypto/rand 正常不会失败；真失败也不能退化成可猜的 token。
		panic("plugin: 生成 token 失败: " + err.Error())
	}
	return hex.EncodeToString(buf)
}

// pidGone 进程是否已经不在（ESRCH = 没有这个进程；Windows 探测见 processAlive）。
// 注意：只用来判断「有没有这个进程」，不发信号。
func pidGone(pid int) bool {
	return !processAlive(pid)
}

// PluginIDByToken 用「插件进程带来的 token」换它的插件 id（56-32 单库数据通道）。
//
// 语义：插件进程没有登录态，但需要读写**自己**的 data（标注、缓存……）。宿主 spawn 时
// 已经给它一枚随机 token，这里把它认回来；调用方必须再校验「id 与请求路径一致」，
// 所以一枚 token 只能碰自己那一行数据。
// 只有正在跑（未主动停止）的进程的 token 有效：停用/崩溃的插件拿旧 token 也进不来。
func (h *PluginHost) PluginIDByToken(token string) (string, bool) {
	if h == nil || len(token) < 16 {
		return "", false
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for id, p := range h.procs {
		if p == nil || p.stopping.Load() || p.token == "" {
			continue
		}
		if subtle.ConstantTimeCompare([]byte(p.token), []byte(token)) == 1 {
			return id, true
		}
	}
	return "", false
}
