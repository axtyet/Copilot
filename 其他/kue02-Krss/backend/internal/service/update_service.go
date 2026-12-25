//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"runtime"
	"strings"
	"sync"
	"time"

	"golang.org/x/sync/singleflight"

	"krss/backend/internal/config"
	"krss/backend/internal/repository"
	"krss/backend/internal/selfupdate"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

const (
	// defaultUpdateAPIBase GitHub API 根地址；测试可用 WithUpdateAPIBase 换成 httptest。
	defaultUpdateAPIBase = "https://api.github.com"
	// updateCacheTTL 检查结果缓存时长：GitHub 匿名接口每小时 60 次，
	// 前端「打开关于页自动检查 + 手动按钮」很容易打满，服务端兜一层缓存。
	updateCacheTTL = 10 * time.Minute
	// updateCheckTimeout 单次请求 GitHub 的超时。
	updateCheckTimeout = 10 * time.Second
	// updateMaxResponseBytes 发布说明 body_html 可能很长，限一个上限防止异常体量。
	// 列表接口一次最多带回 updateMaxReleases 条，每条的说明都可能很长，故留 8MiB。
	// 实测 Krss 自己 per_page=50 的响应约 96KB（19 条、body_html 合计 29KB），余量充足。
	updateMaxResponseBytes = 8 << 20
	// updateMaxReleases 一次最多取多少个 Release。GitHub 列表接口按发布时间倒序，
	// 一次请求就能拿到「当前版本之后的全部更新」，不必按页翻。
	// 上限 50：落后超过 50 个版本时只会列出最新 50 条（标题按实际条数显示，不谎报）。
	updateMaxReleases = 50
)

// UpdateAsset 一个发布附件（可下载文件）。
// Arch / SHA256 来自 manifest.json（旧 Release 没有这两个字段，omitempty 保持兼容）。
type UpdateAsset struct {
	Name   string `json:"name"`
	URL    string `json:"url"`
	Size   int64  `json:"size"`
	Arch   string `json:"arch,omitempty"`
	SHA256 string `json:"sha256,omitempty"`
}

// UpdateRelease 一个比当前版本新的 Release。
type UpdateRelease struct {
	Version     string        `json:"version"`
	Name        string        `json:"name"`
	URL         string        `json:"url"`
	PublishedAt string        `json:"publishedAt"`
	NotesHTML   string        `json:"notesHtml"`
	Assets      []UpdateAsset `json:"assets"`
}

// UpdateInfo 一次「检查更新」的结果，直接作为 /api/update/check 的响应体。
type UpdateInfo struct {
	CurrentVersion   string        `json:"currentVersion"`
	LatestVersion    string        `json:"latestVersion"`
	HasUpdate        bool          `json:"hasUpdate"`
	ReleaseName      string        `json:"releaseName"`
	ReleaseURL       string        `json:"releaseUrl"`
	PublishedAt      string        `json:"publishedAt"`
	ReleaseNotesHTML string        `json:"releaseNotesHtml"`
	Assets           []UpdateAsset `json:"assets"`
	// Releases 当前版本之后的全部 Release，按版本从新到旧。
	// 顶上的 Release* 字段是最新那一版，保留给只关心「有没有更新」的调用方。
	Releases []UpdateRelease `json:"releases"`
	// CurrentRelease 与当前运行版本完全对应的那个 Release（找不到为 nil）。
	// 用于「已是最新版也想看看这版更新了什么」：更新详情弹窗在无新版本时展示它。
	CurrentRelease *UpdateRelease `json:"currentRelease,omitempty"`

	// ── 更新通道 / 容器内自更新（设计稿 docs/dev/design-更新通道-v1.md §3.1 / §7）──
	// Channel 用户选择的更新通道（stable | dev，settings 键 update.channel，未设置取构建通道）。
	Channel string `json:"channel"`
	// CurrentChannel 当前运行二进制自身的构建通道（ldflags 注入的 AppChannel）。
	CurrentChannel string `json:"currentChannel"`
	// CurrentCommit / CurrentBuiltAt 当前运行二进制的提交与构建时间（ldflags 注入）。
	CurrentCommit  string `json:"currentCommit"`
	CurrentBuiltAt string `json:"currentBuiltAt"`
	// LatestCommit / LatestBuiltAt 目标版本 manifest 里的提交与构建时间。
	LatestCommit  string `json:"latestCommit"`
	LatestBuiltAt string `json:"latestBuiltAt"`
	// TargetVersion 当前通道的最新版本（去掉 v 前缀）；只有比当前新时才可安装。
	TargetVersion string `json:"targetVersion"`
	// CurrentAheadOfChannel 当前运行版本比当前通道最新版本更新（如开发版切回稳定版、稳定版尚未发新版）；
	// 只用于界面提示等待下一个稳定版，不代表可降级。
	CurrentAheadOfChannel bool `json:"currentAheadOfChannel"`
	// TargetSchemaVersion 目标版本 manifest 声明的 schema 版本（没有 manifest 时为 0）。
	TargetSchemaVersion int `json:"targetSchemaVersion"`
	// AssetAvailable 当前架构有没有对应的运行包资产。
	AssetAvailable bool `json:"assetAvailable"`
	// CanSelfUpdate 现在能否软件内安装（容器引导器托管 + manifest 齐全 + 架构有包 + schema 允许）。
	CanSelfUpdate bool `json:"canSelfUpdate"`
	// BlockedReason 不能自更新的原因码：not_managed / no_manifest / no_asset / schema_too_new / channel_mismatch；
	// 空串表示可更新。
	BlockedReason string `json:"blockedReason"`
	// VersionSource 当前运行版本的来源：seed（镜像种子）| self（软件内更新）| local（非容器）。
	VersionSource string `json:"versionSource"`
	// LastResult 上次更新/回滚结果（data/update-result.env），没有则为 nil。
	LastResult *UpdateResult `json:"lastResult,omitempty"`
}

// UpdateResult 上次更新结果（对应 data/update-result.env）。
type UpdateResult struct {
	Result    string `json:"result"`
	From      string `json:"from"`
	To        string `json:"to"`
	Reason    string `json:"reason"`
	Backup    string `json:"backup"`
	UpdatedAt string `json:"updatedAt"`
}

// UpdateStatus 更新器当前阶段（GET /api/update/status），UI 轮询显示进度/错误/上次结果。
type UpdateStatus struct {
	// Channel 当前选择且已持久化的更新通道（stable | dev），与检查是否成功无关。
	Channel         string        `json:"channel"`
	State           string        `json:"state"`
	Progress        int           `json:"progress"`
	DownloadedBytes int64         `json:"downloadedBytes"`
	TotalBytes      int64         `json:"totalBytes"`
	TargetVersion   string        `json:"targetVersion"`
	Error           string        `json:"error"`
	UpdatedAt       string        `json:"updatedAt"`
	LastResult      *UpdateResult `json:"lastResult,omitempty"`
}

// UpdateService 检查 Krss 自身是否有新版本，并负责通道选择与容器内自更新。
type UpdateService interface {
	// Check 请求当前通道的版本信息，与当前运行版本比较，返回最新一版
	// 以及当前版本之后的全部 Release。
	// 结果按 updateCacheTTL 缓存；失败不缓存。
	Check(ctx context.Context) (*UpdateInfo, error)
	// SetChannel 切换更新通道（stable | dev），写 settings 并清空检查缓存。
	SetChannel(ctx context.Context, channel string) error
	// Apply 按当前通道最新版本开始安装（只允许新版本，不提供降级）；
	// 异步执行：下载 → 校验 → 解包 → 自检 → 备份 → 切换 → 重启，进度见 Status。
	Apply(ctx context.Context) error
	// Status 返回更新器当前阶段、进度与上次结果。
	Status(ctx context.Context) (*UpdateStatus, error)
}

// UpdateServiceOption 构造选项（主要用于测试）。
type UpdateServiceOption func(*updateService)

// WithUpdateAPIBase 覆盖 GitHub API 根地址（测试指向 httptest）。
func WithUpdateAPIBase(base string) UpdateServiceOption {
	return func(s *updateService) {
		s.apiBase = strings.TrimRight(base, "/")
	}
}

// WithUpdateCurrentVersion 覆盖「当前版本」（测试模拟旧/新版本）。
func WithUpdateCurrentVersion(v string) UpdateServiceOption {
	return func(s *updateService) {
		s.currentVersion = v
	}
}

// WithUpdateCurrentBuild 覆盖当前二进制的构建信息（提交 / 构建时间 / 构建通道）。
func WithUpdateCurrentBuild(commit, builtAt, channel string) UpdateServiceOption {
	return func(s *updateService) {
		s.currentCommit = commit
		s.currentBuiltAt = builtAt
		if channel != "" {
			s.currentChannel = channel
		}
	}
}

// WithUpdateSettingsRepo 注入 settings 仓储：读写 update.channel 与默认通道。
func WithUpdateSettingsRepo(repo repository.SettingsRepository) UpdateServiceOption {
	return func(s *updateService) {
		s.settingsRepo = repo
	}
}

// WithUpdateDataDir 数据卷目录（versions/current/pending/state/backups 都在它下面）。
func WithUpdateDataDir(dir string) UpdateServiceOption {
	return func(s *updateService) {
		s.dataDir = dir
	}
}

// WithUpdateDB 注入数据库连接：VACUUM INTO 备份、PRAGMA user_version 检查用。
func WithUpdateDB(db *sql.DB) UpdateServiceOption {
	return func(s *updateService) {
		s.db = db
	}
}

// WithUpdateDBPath 数据库文件路径（写进 update-pending.env 的 DB，供引导器恢复备份用）。
func WithUpdateDBPath(path string) UpdateServiceOption {
	return func(s *updateService) {
		s.dbPath = path
	}
}

// WithUpdateMode 更新运行模式：只有容器引导器注入的 "managed" 才允许软件内自更新。
func WithUpdateMode(mode string) UpdateServiceOption {
	return func(s *updateService) {
		s.updateMode = strings.TrimSpace(mode)
	}
}

// WithUpdateBaseURL 静态更新源根地址（{base}/{channel}/manifest.json 与同目录资产）；
// 为空走 GitHub Release。本地模拟演练与自建镜像源都用它。
func WithUpdateBaseURL(base string) UpdateServiceOption {
	return func(s *updateService) {
		s.baseURL = strings.TrimRight(strings.TrimSpace(base), "/")
	}
}

// WithUpdateArch 覆盖运行架构（测试用；默认 runtime.GOARCH）。
func WithUpdateArch(arch string) UpdateServiceOption {
	return func(s *updateService) {
		s.arch = arch
	}
}

// WithUpdateRestart 覆盖「触发进程优雅退出」的动作（测试注入空函数，避免给测试进程发信号）。
func WithUpdateRestart(fn func()) UpdateServiceOption {
	return func(s *updateService) {
		s.restartFn = fn
	}
}

const (
	// 更新通道默认域名（GitHub 模式下载白名单）：Release 资产地址与 302 后的实际下载域。
	githubDownloadHost              = "github.com"
	githubAPIHost                   = "api.github.com"
	githubObjectsHost               = "objects.githubusercontent.com"
	githubReleaseAssetsHost         = "release-assets.githubusercontent.com"
	githubReleasesContentHostLegacy = "github-releases.githubusercontent.com"
)

type updateService struct {
	clientFactory  *network.ClientFactory
	apiBase        string
	repo           string
	currentVersion string

	// 构建信息（版本戳由 ldflags 注入；测试可用选项覆盖）。
	currentCommit  string
	currentBuiltAt string
	currentChannel string

	// 自更新相关（容器内 managed 模式才有意义）。
	settingsRepo repository.SettingsRepository
	dataDir      string
	dbPath       string
	db           *sql.DB
	updateMode   string
	baseURL      string
	arch         string
	restartFn    func()
	allowedHosts []string
	allowHTTP    bool

	installer *selfupdate.Installer

	mu       sync.Mutex
	cached   *UpdateInfo
	cachedAt time.Time
	// cachedCandidate 最近一次检查解析出的 manifest 与各架构资产 URL（Apply 用，不暴露到 JSON）。
	cachedCandidate *updateCandidate

	// group 合并并发的冷缓存请求：GitHub 匿名接口每小时只有 60 次，
	// 多端同时打开「关于」页时不能让每个请求都真打一次（审查 P1 实测 10 并发 = 10 次出网）。
	group singleflight.Group
}

// NewUpdateService 创建更新检查/自更新服务。
// 仓库从 config.AppRepo 派生；版本信息默认取 config.App*（可由选项覆盖，测试用）。
func NewUpdateService(clientFactory *network.ClientFactory, opts ...UpdateServiceOption) UpdateService {
	s := &updateService{
		clientFactory:  clientFactory,
		apiBase:        defaultUpdateAPIBase,
		repo:           repoPathFromConfig(),
		currentVersion: config.AppVersion,
		currentCommit:  config.AppCommit,
		currentBuiltAt: config.AppBuildTime,
		currentChannel: config.AppChannel,
		arch:           runtime.GOARCH,
	}
	for _, opt := range opts {
		opt(s)
	}
	if s.arch == "" {
		s.arch = runtime.GOARCH
	}

	// 下载白名单：静态源只允许源自己的 host（http 仅在源本身是 http 时放行，供本地模拟）；
	// GitHub 模式只允许 GitHub 域名且必须 HTTPS；测试用 httptest 当 API 时按测试服务器 host 放行。
	switch {
	case s.baseURL != "":
		if u, err := url.Parse(s.baseURL); err == nil && u.Hostname() != "" {
			s.allowedHosts = []string{u.Hostname()}
			s.allowHTTP = u.Scheme == "http"
		}
	case s.apiBase != defaultUpdateAPIBase:
		if u, err := url.Parse(s.apiBase); err == nil && u.Hostname() != "" {
			s.allowedHosts = []string{u.Hostname()}
			s.allowHTTP = u.Scheme == "http"
		}
	default:
		s.allowedHosts = []string{
			githubDownloadHost,
			githubAPIHost,
			githubObjectsHost,
			githubReleaseAssetsHost,
			githubReleasesContentHostLegacy,
		}
		s.allowHTTP = false
	}

	if s.dataDir != "" {
		s.installer = selfupdate.NewInstaller(selfupdate.InstallerConfig{
			DataDir:        s.dataDir,
			CurrentVersion: s.currentVersion,
			CurrentCommit:  s.currentCommit,
			CurrentBuiltAt: s.currentBuiltAt,
			DBPath:         s.dbPath,
			DB:             s.db,
			Arch:           s.arch,
			AllowedHosts:   s.allowedHosts,
			AllowHTTP:      s.allowHTTP,
			ClientFactory:  s.clientFactory,
			Restart:        s.restartFn,
		})
	}
	return s
}

// repoPathFromConfig 从 "https://github.com/owner/name" 取出 "owner/name"。
func repoPathFromConfig() string {
	repo := strings.TrimSuffix(strings.TrimSpace(config.AppRepo), "/")
	repo = strings.TrimPrefix(repo, "https://github.com/")
	repo = strings.TrimPrefix(repo, "http://github.com/")
	return repo
}

// githubAsset 列表接口里一个发布附件的原始字段。
type githubAsset struct {
	Name               string `json:"name"`
	BrowserDownloadURL string `json:"browser_download_url"`
	Size               int64  `json:"size"`
}

// githubRelease 只取用得到的字段。
type githubRelease struct {
	TagName     string        `json:"tag_name"`
	Name        string        `json:"name"`
	Draft       bool          `json:"draft"`
	Prerelease  bool          `json:"prerelease"`
	HTMLURL     string        `json:"html_url"`
	PublishedAt string        `json:"published_at"`
	BodyHTML    string        `json:"body_html"`
	Assets      []githubAsset `json:"assets"`
}

func (s *updateService) Check(ctx context.Context) (*UpdateInfo, error) {
	if cached := s.cachedInfo(); cached != nil {
		return cached, nil
	}

	// 按通道分 key：切通道期间旧通道的冷启动请求不会把新通道的请求合并到旧结果上。
	channel := s.resolveChannel(ctx)
	sharedCtx, cancelShared := context.WithTimeout(context.WithoutCancel(ctx), updateCheckTimeout)
	ch := s.group.DoChan("check:"+channel, func() (any, error) {
		defer cancelShared()
		// 双检：排队期间可能已经有别的请求填好了缓存。
		if cached := s.cachedInfo(); cached != nil && cached.Channel == channel {
			return cached, nil
		}
		info, err := s.fetch(sharedCtx)
		if err != nil {
			s.logCheckFailure(err)
			return nil, err
		}
		// 检查期间如果用户又切了通道，不把旧通道结果写进缓存。
		if s.resolveChannel(sharedCtx) == info.Channel {
			s.mu.Lock()
			s.cached = info
			s.cachedAt = time.Now()
			s.mu.Unlock()
		}
		return info, nil
	})

	select {
	case <-ctx.Done():
		return nil, fmt.Errorf("%w: %w", ErrUpdateCheckFailed, ctx.Err())
	case res := <-ch:
		if res.Err != nil {
			return nil, res.Err
		}
		info, ok := res.Val.(*UpdateInfo)
		if !ok || info == nil {
			return nil, fmt.Errorf("%w: unexpected empty result", ErrUpdateCheckFailed)
		}
		return cloneUpdateInfo(info), nil
	}
}

// cachedInfo 返回缓存副本；未命中返回 nil。
func (s *updateService) cachedInfo() *UpdateInfo {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.cached == nil || time.Since(s.cachedAt) >= updateCacheTTL {
		return nil
	}
	return cloneUpdateInfo(s.cached)
}

// cloneUpdateInfo 深拷贝（Assets 切片不能与缓存共享底层数组，
// 否则调用方一排序/截断就把缓存改脏）。
func cloneUpdateInfo(info *UpdateInfo) *UpdateInfo {
	if info == nil {
		return nil
	}
	out := *info
	// make 而不是 append 到 nil：空切片要序列化成 []，不能是 null，
	// 前端拿到 null 会当成「没有这个字段」直接读 length 崩掉。
	out.Assets = make([]UpdateAsset, len(info.Assets))
	copy(out.Assets, info.Assets)
	out.Releases = make([]UpdateRelease, len(info.Releases))
	for i, rel := range info.Releases {
		cloned := rel
		cloned.Assets = make([]UpdateAsset, len(rel.Assets))
		copy(cloned.Assets, rel.Assets)
		out.Releases[i] = cloned
	}
	if info.LastResult != nil {
		lr := *info.LastResult
		out.LastResult = &lr
	}
	if info.CurrentRelease != nil {
		cr := *info.CurrentRelease
		cr.Assets = make([]UpdateAsset, len(info.CurrentRelease.Assets))
		copy(cr.Assets, info.CurrentRelease.Assets)
		out.CurrentRelease = &cr
	}
	return &out
}

// logCheckFailure 记录失败：限流/仓库不存在属预期内状况，降为 warn，免得污染错误日志与告警。
func (s *updateService) logCheckFailure(err error) {
	fields := []any{"module", "service", "action", "check", "resource", "update", "result", "failed", "error", err}
	if errors.Is(err, ErrUpdateRateLimited) || errors.Is(err, ErrUpdateReleaseNotFound) {
		logger.Warn("update check failed", fields...)
		return
	}
	logger.Error("update check failed", fields...)
}

// fetch 按当前通道拉取最新版本信息：静态源（KRSS_UPDATE_BASE_URL）优先，否则 GitHub Release。
func (s *updateService) fetch(ctx context.Context) (*UpdateInfo, error) {
	channel := s.resolveChannel(ctx)
	var (
		info *UpdateInfo
		cand *updateCandidate
		err  error
	)
	switch {
	case s.baseURL != "":
		info, cand, err = s.fetchStatic(ctx, channel)
	case channel == updateChannelDev:
		info, cand, err = s.fetchGitHubDev(ctx)
	default:
		info, cand, err = s.fetchGitHubStable(ctx)
	}
	if err != nil {
		return nil, err
	}
	s.setCachedCandidate(cand)
	return info, nil
}

// toUpdateRelease 把 GitHub 列表项转成对外结构（版本号/名称兜底、附件字段改名）。
func toUpdateRelease(rel githubRelease) UpdateRelease {
	tag := strings.TrimSpace(rel.TagName)
	name := strings.TrimSpace(rel.Name)
	if name == "" {
		name = tag
	}
	return UpdateRelease{
		Version:     tag,
		Name:        name,
		URL:         rel.HTMLURL,
		PublishedAt: rel.PublishedAt,
		NotesHTML:   rel.BodyHTML,
		Assets:      toUpdateAssets(rel.Assets),
	}
}

// toUpdateAssets 把 GitHub 附件转成 UpdateAsset 切片；空切片序列化成 []（不是 null）。
func toUpdateAssets(src []githubAsset) []UpdateAsset {
	assets := make([]UpdateAsset, 0, len(src))
	for _, a := range src {
		assets = append(assets, UpdateAsset{
			Name: a.Name,
			URL:  a.BrowserDownloadURL,
			Size: a.Size,
		})
	}
	return assets
}

// compareVersions 按 SemVer 2.0 比较两个版本号（实现见 selfupdate.CompareVersions）：
// 支持 v 前缀、预发布标识（1.4.7-dev.9 < 1.4.7）、构建元数据忽略、兼容历史四段版本（1.1.9.1）。
// 返回 1 表示 a 比 b 新，-1 表示更旧，0 表示相同。
func compareVersions(a, b string) int {
	return selfupdate.CompareVersions(a, b)
}
