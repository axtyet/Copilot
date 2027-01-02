package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"sync"
	"time"

	"golang.org/x/sync/singleflight"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/network"
)

type FavoriteListResult struct {
	Items      []model.Favorite                 `json:"items"`
	Total      int64                            `json:"total"`
	Counts     map[string]int64                 `json:"counts"`
	KindCounts map[string]int64                 `json:"kindCounts"`
	Folders    []repository.FavoriteFolderCount `json:"folders"`
	Scopes     []FavoriteScopeProgress          `json:"scopes"`
}

// FavoriteScopeProgress 分页抓取范围的进度：第一栏收藏夹显示「已加载 / 总数」，
// 列表底部据此提供「继续从平台加载」。
type FavoriteScopeProgress struct {
	ID            string     `json:"id"`
	Source        string     `json:"source"`
	Account       string     `json:"account"`
	Kind          string     `json:"kind"`
	Folder        string     `json:"folder"`
	Title         string     `json:"title"`
	Loaded        int        `json:"loaded"`
	Total         int        `json:"total"`
	HasMore       bool       `json:"hasMore"`
	LastError     string     `json:"lastError,omitempty"`
	CooldownUntil *time.Time `json:"cooldownUntil,omitempty"`
	UpdatedAt     *time.Time `json:"updatedAt,omitempty"`
}

// FavoriteScopeLoadResult 继续加载某个收藏夹/列表下一页的结果。
type FavoriteScopeLoadResult struct {
	Scope     FavoriteScopeProgress `json:"scope"`
	Added     int                   `json:"added"`
	Updated   int                   `json:"updated"`
	Remaining int                   `json:"remaining,omitempty"`
	Warnings  []string              `json:"warnings,omitempty"`
}

// FavoriteAccountInfo 来源下的一个账号（系统 Cookie 账号或公开主页来源），
// 第一栏「来源」下做账号下拉与计数用。
type FavoriteAccountInfo struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Avatar  string `json:"avatar,omitempty"`
	Kind    string `json:"kind"` // cookie / public
	Primary bool   `json:"primary,omitempty"`
	Count   int64  `json:"count"`
}

type FavoriteSourceStatus struct {
	Source string `json:"source"`
	// PluginID / SourceID 仅插件收藏来源有值：前端据此识别插件来源（来源键是
	// `<pluginId>.<sourceId>`，pluginId 自身可能含点号，不能靠切字符串猜）。
	PluginID       string     `json:"pluginId,omitempty"`
	SourceID       string     `json:"sourceId,omitempty"`
	Name           string     `json:"name"`
	Configured     bool       `json:"configured"`
	Count          int64      `json:"count"`
	LastSyncAt     *time.Time `json:"lastSyncAt,omitempty"`
	LastError      string     `json:"lastError,omitempty"`
	SupportsPublic bool       `json:"supportsPublic"`
	CookieCount    int        `json:"cookieCount"`
	PublicCount    int        `json:"publicCount"`
	CookieHint     string     `json:"cookieHint,omitempty"`
	// CredentialSite / LoginSite 来源描述符声明的站点凭证与登录动作站点（前端据此找扫码登录入口）。
	CredentialSite string `json:"credentialSite,omitempty"`
	LoginSite      string `json:"loginSite,omitempty"`
	// CredentialInputs 描述符声明的通用凭证字段表（按声明顺序透传）；未声明时宿主按旧 Cookie 多行输入兼容。
	CredentialInputs []plugin.FavoriteCredentialInput `json:"credentialInputs,omitempty"`
	// CooldownUntil 风控 / 限流后的冷却截止时间。
	CooldownUntil *time.Time            `json:"cooldownUntil,omitempty"`
	Accounts      []FavoriteAccountInfo `json:"accounts,omitempty"`
}

type FavoriteSyncResult struct {
	Source    string `json:"source"`
	Added     int    `json:"added"`
	Updated   int    `json:"updated"`
	Removed   int    `json:"removed"`
	Total     int    `json:"total"`
	Truncated bool   `json:"truncated"`
	// Remaining 渐进式同步后，平台侧还有多少条尚未加载（总数已知的范围之和）。
	Remaining int      `json:"remaining,omitempty"`
	Warnings  []string `json:"warnings,omitempty"`
	Error     string   `json:"error,omitempty"`
}

type FavoriteService interface {
	List(ctx context.Context, params repository.FavoriteListParams) (FavoriteListResult, error)
	Get(ctx context.Context, favoriteID int64) (model.Favorite, error)
	Status(ctx context.Context) ([]FavoriteSourceStatus, error)
	Count(ctx context.Context) (int64, error)
	// Sync 同步一个来源（source 为空 = 所有已配置来源）。单个来源失败写在对应结果的 Error 里，
	// 不让一个平台的登录失效挡住另外两个平台。
	Sync(ctx context.Context, source string) ([]FavoriteSyncResult, error)
	// SyncAccount 只同步指定账号（Cookie 账号或公开主页来源）自己的收藏，不影响同来源的其它账号；
	// 公开主页账号还会顺带刷新一次昵称/头像。
	SyncAccount(ctx context.Context, source, accountID string) (FavoriteSyncResult, error)
	// Remove 取消收藏：先回原平台取消，成功了再删本地；平台失败时本地保留，避免「看着删了其实还在」。
	Remove(ctx context.Context, favoriteID int64) error
	// SetKind 手动标注内容形态（kind = auto/video/article/picture/podcast/notification/social/other）；
	// auto 会按链接重新自动识别，其它值记为手动标注、同步时不覆盖。
	SetKind(ctx context.Context, favoriteID int64, kind string) (model.Favorite, error)
	// ResolveContent 按当前内容形态解析详情页要加载的正文/音频等（文章抓全文、音乐解析音频）。
	ResolveContent(ctx context.Context, favoriteID int64) (FavoriteContent, error)
	// LoadMoreScope 从平台继续拉取某个收藏夹/列表范围的下一页并入库（按需加载更多）。
	LoadMoreScope(ctx context.Context, scopeID int64) (FavoriteScopeLoadResult, error)
	// ListPublicAccounts 列出已配置的公开主页/收藏夹来源（由插件解析）。
	ListPublicAccounts(ctx context.Context) ([]FavoritePublicAccount, error)
	// AddPublicAccount 添加公开主页来源（由插件 ParsePublicAccount 解析）。
	AddPublicAccount(ctx context.Context, source, input, label string) (FavoritePublicAccount, error)
	// DeletePublicAccount 删除公开来源，并立即清理它名下的收藏范围与专属条目
	// （同时被其它账号收藏的条目只解除归属）。
	DeletePublicAccount(ctx context.Context, accountID string) error
	// DeleteAccountData 立即清理某个账号名下的收藏数据（删除账号/退出登录时调用）。
	DeleteAccountData(ctx context.Context, source, accountKey string) (int64, error)
	// GetCredentialView 收藏弹窗用的站点登录账号视图（收藏弹窗 / 评论插件 / 播放器共用同一份凭证库）。
	GetCredentialView(ctx context.Context, site string) (FavoriteCredentialView, error)
	// SaveSiteCookie 保存/更新一个站点账号（同值去重；新账号成为该站点默认账号）。
	SaveSiteCookie(ctx context.Context, site, label, cookie string) (FavoriteCookieAccount, error)
	// DeleteSiteCookieAccount 删除指定站点账号；默认账号顺延到下一个账号。
	DeleteSiteCookieAccount(ctx context.Context, site, accountID string) error
	// LogoutSiteCookieAccounts 退出某站点全部登录账号并清掉名下收藏数据。
	LogoutSiteCookieAccounts(ctx context.Context, site string) error
	// ListCredentialLibrary 设置 → 凭证库页的站点分组视图。
	ListCredentialLibrary(ctx context.Context) (CredentialLibraryView, error)
	// SetPrimaryCredentialAccount 切换某站点默认账号（共享 cookie 跟随切换）。
	SetPrimaryCredentialAccount(ctx context.Context, site, accountID string) error
	// UpdateSiteCredentialAccountFields 凭证库页替换/清除某账号的字段（空值清除；不发明文）。
	UpdateSiteCredentialAccountFields(ctx context.Context, site, accountID string, values map[string]string) (FavoriteCookieAccount, error)
	// SaveCredentialFields 按通用凭证字段表保存/更新一个站点账号；过滤后无有效字段等价退出该站点。
	SaveCredentialFields(ctx context.Context, site, label, source string, fields map[string]string) (FavoriteCookieAccount, error)
	// TranslateFavorite 翻译一条收藏（标题/摘要/正文），结果按收藏 + 语言缓存。
	TranslateFavorite(ctx context.Context, favoriteID int64, force bool) (FavoriteAITranslationResult, error)
	// SummarizeFavorite 总结一条收藏；优先以已缓存译文作为输入。
	SummarizeFavorite(ctx context.Context, favoriteID int64, force bool) (FavoriteAISummaryResult, error)
	// GetFavoriteAI 只读 AI 缓存（译文 / 摘要），不触发生成。
	GetFavoriteAI(ctx context.Context, favoriteID int64) (FavoriteAIView, error)
}

type favoriteSyncState struct {
	LastSyncAt *time.Time `json:"lastSyncAt,omitempty"`
	LastError  string     `json:"lastError,omitempty"`
	// LinksAuthoritative 表示账号-收藏关联已经由一次完整成功的整来源同步重建过
	// （所有账号成功且未截断）。部分失败/截断时不得置真，否则后续单账号刷新可能按
	// 升级迁移回填的粗略关联误删其它账号历史收藏。
	LinksAuthoritative bool `json:"linksAuthoritative,omitempty"`
	// AuthoritativeAccounts 记录已经靠自己完整成功的单账号刷新重建过关联的账号：
	// 新装或新添加账号只点行内刷新、从不点整来源同步时，后续同账号刷新也能正常清理。
	// 升级迁移回填的账号不在此列，首次单账号刷新先跳过清理。
	AuthoritativeAccounts []string `json:"authoritativeAccounts,omitempty"`
	// CooldownUntil 平台返回风控（如 B站 HTTP 412 / 知乎 40352 / 40362）后的冷却截止时间：
	// 冷却期内暂停同步与手动「继续加载」，避免越刷越被风控。
	CooldownUntil *time.Time `json:"cooldownUntil,omitempty"`
}

type favoriteService struct {
	repo            repository.FavoriteRepository
	settings        repository.SettingsRepository
	creds           SiteCredentialService
	profileResolver SiteProfileResolver
	clientFactory   *network.ClientFactory
	testClient      *http.Client
	readability     favoriteReadability
	now             func() time.Time
	// 渐进式同步的请求节流与风控冷却（默认生产 260ms 间隔 / 15 分钟冷却，单测可覆盖）。
	requestDelay     time.Duration
	cooldownDuration time.Duration

	syncLocksMu  sync.Mutex
	syncLocks    map[string]*sync.Mutex
	publicMu     sync.Mutex
	contentGroup singleflight.Group

	// 首次同步后的后台全量补齐（限速、可断点续拉、冷却后自动续跑），以及用户点开范围时的优先加速。
	autoBackfill    bool
	backfillMu      sync.Mutex
	backfillRunning bool
	backfillCtx     context.Context
	backfillWake    chan struct{}
	backfillWG      sync.WaitGroup
	priorityMu      sync.Mutex
	priorityScopeID int64

	// AI 译文 / 摘要：复用宿主 AI 服务（配置 / 模型 / 语言），缓存落在收藏 AI 表。
	ai     favoriteAIClient
	aiRepo repository.FavoriteAIRepository
}

func NewFavoriteService(
	repo repository.FavoriteRepository,
	settings repository.SettingsRepository,
	creds SiteCredentialService,
	clientFactory *network.ClientFactory,
) *favoriteService {
	s := &favoriteService{
		repo:             repo,
		settings:         settings,
		creds:            creds,
		clientFactory:    clientFactory,
		now:              func() time.Time { return time.Now().UTC() },
		cooldownDuration: 15 * time.Minute,
		backfillWake:     make(chan struct{}, 1),
	}
	if clientFactory != nil {
		s.requestDelay = 200 * time.Millisecond
	}
	return s
}

// SaveSiteCookie 保存/更新一个收藏登录账号（账号列表与主账号标记归收藏模型）。
func (s *favoriteService) SaveSiteCookie(ctx context.Context, site, label, cookie string) (FavoriteCookieAccount, error) {
	return s.SaveCookieAccount(ctx, site, label, cookie, "")
}

// DeleteSiteCookieAccount 删除指定收藏账号；主账号顺延到下一个账号。
func (s *favoriteService) DeleteSiteCookieAccount(ctx context.Context, site, accountID string) error {
	return s.DeleteCookieAccount(ctx, site, accountID)
}

// LogoutSiteCookieAccounts 退出某站点全部收藏登录账号并清掉名下收藏数据。
func (s *favoriteService) LogoutSiteCookieAccounts(ctx context.Context, site string) error {
	return s.LogoutCookieAccounts(ctx, site)
}

// WithRequestDelay 测试用：覆盖渐进式同步的请求间隔，传 0 关闭。
func (s *favoriteService) WithRequestDelay(delay time.Duration) *favoriteService {
	s.requestDelay = delay
	return s
}

// WithCooldownDuration 测试用：覆盖触发平台风控后的冷却时长。
func (s *favoriteService) WithCooldownDuration(d time.Duration) *favoriteService {
	s.cooldownDuration = d
	return s
}

// WithHTTPClient 测试用：替换出网客户端（配 httptest.Server）。
func (s *favoriteService) WithHTTPClient(client *http.Client) *favoriteService {
	s.testClient = client
	return s
}

func (s *favoriteService) httpClient(ctx context.Context) *http.Client {
	if s.testClient != nil {
		return s.testClient
	}
	if s.clientFactory != nil {
		return s.clientFactory.NewHTTPClientGlobal(ctx, 45*time.Second)
	}
	return &http.Client{Timeout: 45 * time.Second}
}

func (s *favoriteService) List(ctx context.Context, params repository.FavoriteListParams) (FavoriteListResult, error) {
	items, total, err := s.repo.List(ctx, params)
	if err != nil {
		return FavoriteListResult{}, err
	}
	counts, err := s.repo.CountBySource(ctx)
	if err != nil {
		return FavoriteListResult{}, err
	}
	kindCounts, err := s.repo.CountByKind(ctx)
	if err != nil {
		return FavoriteListResult{}, err
	}
	for _, kind := range []string{model.FavoriteKindVideo, model.FavoriteKindArticle, model.FavoriteKindPicture, model.FavoriteKindPodcast, model.FavoriteKindNotification, model.FavoriteKindSocial, model.FavoriteKindOther} {
		if _, ok := kindCounts[kind]; !ok {
			kindCounts[kind] = 0
		}
	}
	folders, err := s.repo.ListFolders(ctx, params.Source, params.Account)
	if err != nil {
		return FavoriteListResult{}, err
	}
	if folders == nil {
		folders = []repository.FavoriteFolderCount{}
	}
	scopes, err := s.listScopeProgress(ctx, params.Source, params.Account)
	if err != nil {
		return FavoriteListResult{}, err
	}
	return FavoriteListResult{Items: items, Total: total, Counts: counts, KindCounts: kindCounts, Folders: folders, Scopes: scopes}, nil
}

func (s *favoriteService) Get(ctx context.Context, favoriteID int64) (model.Favorite, error) {
	item, err := s.repo.GetByID(ctx, favoriteID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Favorite{}, ErrFavoriteNotFound
		}
		return model.Favorite{}, err
	}
	return item, nil
}

func (s *favoriteService) Count(ctx context.Context) (int64, error) {
	counts, err := s.repo.CountBySource(ctx)
	if err != nil {
		return 0, err
	}
	var total int64
	for _, count := range counts {
		total += count
	}
	return total, nil
}

func (s *favoriteService) syncStateKey(source string) string {
	return "favorites.sync." + source
}

func (s *favoriteService) getSyncState(ctx context.Context, source string) favoriteSyncState {
	if s.settings == nil {
		return favoriteSyncState{}
	}
	setting, err := s.settings.Get(ctx, s.syncStateKey(source))
	if err != nil || setting == nil || setting.Value == "" {
		return favoriteSyncState{}
	}
	var state favoriteSyncState
	if err := json.Unmarshal([]byte(setting.Value), &state); err != nil {
		return favoriteSyncState{}
	}
	return state
}

func (s *favoriteService) saveSyncState(ctx context.Context, source string, state favoriteSyncState) {
	if s.settings == nil {
		return
	}
	data, err := json.Marshal(state)
	if err != nil {
		return
	}
	_ = s.settings.Set(ctx, s.syncStateKey(source), string(data))
}

func (s *favoriteService) Status(ctx context.Context) ([]FavoriteSourceStatus, error) {
	counts, err := s.repo.CountBySource(ctx)
	if err != nil {
		return nil, err
	}
	accountCounts, err := s.repo.CountByAccount(ctx)
	if err != nil {
		return nil, err
	}
	// 收藏来源全部由插件提供；未装配 / 无授权时返回空。
	return s.pluginExtStatus(ctx, counts, accountCounts), nil
}

func (s *favoriteService) Sync(ctx context.Context, source string) ([]FavoriteSyncResult, error) {
	source = strings.TrimSpace(source)
	// 非插件来源（旧内置 id 不含点号）一律视为不支持。
	if source != "" && !isPluginFavoriteSource(source) {
		return nil, ErrFavoriteSourceUnknown
	}
	// 插件来源（`<pluginId>.<sourceId>`）走桥接。
	if source != "" {
		return []FavoriteSyncResult{s.syncPluginSource(ctx, source)}, nil
	}
	results := make([]FavoriteSyncResult, 0)
	// 全部同步：跑已授权的插件来源。
	for _, entry := range s.pluginExtFavoriteSources(ctx) {
		results = append(results, s.syncPluginSource(ctx, pluginFavoriteSourceKey(entry.PluginID, entry.Desc.ID)))
	}
	return results, nil
}

// sourceSyncMutex 返回按来源粒度的同步锁：同一来源的整来源同步与账号刷新必须串行，
// 不同来源之间互不阻塞（B站公开收藏夹拉取较慢时，知乎/X 的刷新与同步照常进行）。
func (s *favoriteService) sourceSyncMutex(source string) *sync.Mutex {
	s.syncLocksMu.Lock()
	defer s.syncLocksMu.Unlock()
	if s.syncLocks == nil {
		s.syncLocks = make(map[string]*sync.Mutex)
	}
	mu := s.syncLocks[source]
	if mu == nil {
		mu = &sync.Mutex{}
		s.syncLocks[source] = mu
	}
	return mu
}

// SyncAccount 只同步指定账号（Cookie 账号或公开主页来源）自己的收藏。
// 只替换该账号的收藏归属并清理它名下已取消的条目，不会误删同来源其他账号的收藏。
func (s *favoriteService) SyncAccount(ctx context.Context, source, accountID string) (FavoriteSyncResult, error) {
	source = strings.TrimSpace(source)
	accountID = strings.TrimSpace(accountID)
	// 非插件来源一律视为不支持。
	if !isPluginFavoriteSource(source) {
		return FavoriteSyncResult{}, ErrFavoriteSourceUnknown
	}
	// 插件来源：走桥接单账号刷新。
	return s.syncPluginAccount(ctx, source, accountID), nil
}

// syncAccounts 是 Sync / SyncAccount 共用的抓取与落库逻辑：
// targetAccountID 为空 = 同步该来源全部账号（按整来源清理缺失项）；
// 非空 = 只同步该账号（只清理它名下且未被其他账号收藏的缺失项）。
func (s *favoriteService) Remove(ctx context.Context, favoriteID int64) error {
	fav, err := s.repo.GetByID(ctx, favoriteID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrFavoriteNotFound
		}
		return err
	}
	// 插件来源收藏：经桥接取消，成功后删本地。
	if isPluginFavoriteSource(fav.Source) {
		return s.removePluginFavorite(ctx, fav)
	}
	return ErrFavoriteSourceUnknown
}

// SetKind 手动标注收藏的内容形态；kind = "auto" 时恢复自动识别。
func (s *favoriteService) SetKind(ctx context.Context, favoriteID int64, kind string) (model.Favorite, error) {
	item, err := s.Get(ctx, favoriteID)
	if err != nil {
		return model.Favorite{}, err
	}
	kind = strings.TrimSpace(strings.ToLower(kind))
	if kind == "" || kind == "auto" {
		kind = model.ClassifyFavoriteKind(item.Source, item.URL, item.Title, item.Summary)
		if err := s.repo.UpdateKind(ctx, item.ID, kind, model.FavoriteKindSourceAuto); err != nil {
			return model.Favorite{}, err
		}
		return s.Get(ctx, favoriteID)
	}
	if !model.IsValidFavoriteKind(kind) {
		return model.Favorite{}, ErrFavoriteInvalidKind
	}
	if err := s.repo.UpdateKind(ctx, item.ID, kind, model.FavoriteKindSourceManual); err != nil {
		return model.Favorite{}, err
	}
	return s.Get(ctx, favoriteID)
}
