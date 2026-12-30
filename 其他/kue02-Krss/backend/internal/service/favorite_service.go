package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"time"

	"golang.org/x/sync/singleflight"

	"github.com/kue02/krss/sdk/model"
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

// FavoriteAccountInfo 来源下的一个账号（系统 Cookie 账号或 RSSHub 公开主页），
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
	PluginID       string                `json:"pluginId,omitempty"`
	SourceID       string                `json:"sourceId,omitempty"`
	Name           string                `json:"name"`
	Configured     bool                  `json:"configured"`
	Count          int64                 `json:"count"`
	LastSyncAt     *time.Time            `json:"lastSyncAt,omitempty"`
	LastError      string                `json:"lastError,omitempty"`
	SupportsPublic bool                  `json:"supportsPublic"`
	CookieCount    int                   `json:"cookieCount"`
	PublicCount    int                   `json:"publicCount"`
	CookieHint     string                `json:"cookieHint,omitempty"`
	Accounts       []FavoriteAccountInfo `json:"accounts,omitempty"`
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
	// ListPublicAccounts 列出通过 RSSHub 拉取的公开主页/收藏夹来源。
	ListPublicAccounts(ctx context.Context) ([]FavoritePublicAccount, error)
	// AddPublicAccount 添加公开主页来源（支持 B站/知乎主页链接或 RSSHub 路由）。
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
}

type favoriteSourceDef struct {
	ID         string
	Name       string
	CookieHint string
}

// 展示顺序固定：B站 → 知乎 → X。扫码登录入口由插件登录动作按站点提供，宿主不再硬编码。
var favoriteSourceDefs = []favoriteSourceDef{
	{ID: model.FavoriteSourceBilibili, Name: "B站"},
	{ID: model.FavoriteSourceZhihu, Name: "知乎"},
	{ID: model.FavoriteSourceX, Name: "X", CookieHint: "需要浏览器 Cookie 里的 auth_token 与 ct0"},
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

func (s favoriteSyncState) accountLinksAuthoritative(accountID string) bool {
	if s.LinksAuthoritative {
		return true
	}
	if accountID == "" {
		return false
	}
	for _, id := range s.AuthoritativeAccounts {
		if id == accountID {
			return true
		}
	}
	return false
}

func (s *favoriteSyncState) markAccountAuthoritative(accountID string) bool {
	accountID = strings.TrimSpace(accountID)
	if accountID == "" || s.accountLinksAuthoritative(accountID) {
		return false
	}
	s.AuthoritativeAccounts = append(s.AuthoritativeAccounts, accountID)
	return true
}

type favoriteService struct {
	repo            repository.FavoriteRepository
	settings        repository.SettingsRepository
	creds           SiteCredentialService
	profileResolver SiteProfileResolver
	clientFactory   *network.ClientFactory
	testClient      *http.Client
	adapters        map[string]FavoriteSourceAdapter
	readability     favoriteReadability
	audioResolver   favoriteAudioResolver
	now             func() time.Time
	// 渐进式同步的请求节流与风控冷却（默认生产 260ms 间隔 / 15 分钟冷却，单测可覆盖）。
	requestDelay     time.Duration
	cooldownDuration time.Duration

	syncLocksMu     sync.Mutex
	syncLocks       map[string]*sync.Mutex
	publicMu        sync.Mutex
	contentGroup    singleflight.Group
	zhihuContentMu  sync.Mutex
	zhihuContentAPI string

	// 首次同步后的后台全量补齐（限速、可断点续拉、冷却后自动续跑），以及用户点开范围时的优先加速。
	autoBackfill    bool
	backfillMu      sync.Mutex
	backfillRunning bool
	backfillCtx     context.Context
	backfillWake    chan struct{}
	backfillWG      sync.WaitGroup
	priorityMu      sync.Mutex
	priorityScopeID int64

	// 公开主页资料 / B站公开收藏夹直连 API 的域名（测试可替换）。
	bilibiliAPIBase string
	zhihuAPIBase    string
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
		adapters:         make(map[string]FavoriteSourceAdapter),
		now:              func() time.Time { return time.Now().UTC() },
		zhihuContentAPI:  "https://www.zhihu.com",
		bilibiliAPIBase:  "https://api.bilibili.com",
		zhihuAPIBase:     "https://www.zhihu.com",
		cooldownDuration: 15 * time.Minute,
		backfillWake:     make(chan struct{}, 1),
	}
	biliAdapter := NewBilibiliFavoriteAdapter("")
	zhihuAdapter := NewZhihuFavoriteAdapter("")
	if clientFactory == nil {
		// 纯 RSSHub / 单测环境不启用默认节流，避免拖慢既有用例；生产配了网络工厂才节流。
		s.requestDelay = 0
		biliAdapter.WithRequestDelay(0)
		zhihuAdapter.WithRequestDelay(0)
	} else {
		s.requestDelay = 200 * time.Millisecond
		biliAdapter.WithRequestDelay(s.requestDelay)
		zhihuAdapter.WithRequestDelay(s.requestDelay)
	}
	for _, adapter := range []FavoriteSourceAdapter{
		biliAdapter,
		zhihuAdapter,
		NewXFavoriteAdapter(""),
	} {
		s.adapters[adapter.ID()] = adapter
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

// WithRequestDelay 测试用：统一覆盖渐进式同步（B站登录/公开、知乎）的请求间隔，传 0 关闭。
func (s *favoriteService) WithRequestDelay(delay time.Duration) *favoriteService {
	s.requestDelay = delay
	for _, adapter := range s.adapters {
		switch a := adapter.(type) {
		case *bilibiliFavoriteAdapter:
			a.WithRequestDelay(delay)
		case *zhihuFavoriteAdapter:
			a.WithRequestDelay(delay)
		}
	}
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

// WithAdapter 测试/扩展用：按 ID 替换某个来源适配器。
func (s *favoriteService) WithAdapter(adapter FavoriteSourceAdapter) *favoriteService {
	s.adapters[adapter.ID()] = adapter
	return s
}

// WithZhihuContentBaseURL 测试用：替换知乎正文接口域名（配合 httptest.Server，避免单测出网）。
func (s *favoriteService) WithZhihuContentBaseURL(base string) *favoriteService {
	s.zhihuContentAPI = strings.TrimRight(strings.TrimSpace(base), "/")
	return s
}

// WithBilibiliAPIBase 测试用：替换 B站公开接口域名（收藏夹直连 / 公开主页资料）。
func (s *favoriteService) WithBilibiliAPIBase(base string) *favoriteService {
	if b := strings.TrimRight(strings.TrimSpace(base), "/"); b != "" {
		s.bilibiliAPIBase = b
	}
	return s
}

// WithZhihuAPIBase 测试用：替换知乎公开接口域名（公开主页资料）。
func (s *favoriteService) WithZhihuAPIBase(base string) *favoriteService {
	if b := strings.TrimRight(strings.TrimSpace(base), "/"); b != "" {
		s.zhihuAPIBase = b
	}
	return s
}

// directPublicFetchEnabled 是否启用直连平台公开 API / 公开资料解析。
// 生产只在配置了统一 ClientFactory（继承代理设置）时启用；单测未显式开启时保持纯 RSSHub 行为，
// 避免既有用例意外出网。
func (s *favoriteService) directPublicFetchEnabled() bool {
	return s.clientFactory != nil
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
	for _, def := range favoriteSourceDefs {
		if _, ok := counts[def.ID]; !ok {
			counts[def.ID] = 0
		}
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

func favoriteSourceDisplayName(source string) string {
	for _, def := range favoriteSourceDefs {
		if def.ID == source {
			return def.Name
		}
	}
	return source
}

// favoriteAccountDisplayName 错误提示里的账号名：优先平台昵称，其次标签，最后「来源账号 · 尾号」，
// 不再出现「Cookie 账号 1 / 账号二」这类无意义序号。
func favoriteAccountDisplayName(source string, account FavoriteCookieAccount) string {
	if name := strings.TrimSpace(account.Name); name != "" {
		return name
	}
	if label := strings.TrimSpace(account.Label); label != "" {
		return label
	}
	return favoriteSourceDisplayName(source) + "账号 · " + favoriteCookieTail(account.Cookie)
}

func favoriteCookieTail(cookie string) string {
	runes := []rune(strings.TrimSpace(cookie))
	if len(runes) <= 6 {
		return "••••••"
	}
	return string(runes[len(runes)-6:])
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
	publicAccounts, _ := s.loadPublicAccounts(ctx)
	publicCounts := make(map[string]int, len(favoriteSourceDefs))
	for _, account := range publicAccounts {
		publicCounts[account.Source]++
	}
	result := make([]FavoriteSourceStatus, 0, len(favoriteSourceDefs))
	for _, def := range favoriteSourceDefs {
		state := s.getSyncState(ctx, def.ID)
		cookieAccounts := s.listCookieAccounts(ctx, def.ID)
		cookieCount := len(cookieAccounts)
		publicCount := publicCounts[def.ID]
		lastError := state.LastError
		// 旧版本落盘的错误文案用了「Cookie 账号 1」序号且把 403 误报成登录失效，
		// 或仍带已移除的「10 分钟冷却」提示；这类历史记录直接丢弃，等下次同步重算。
		if strings.Contains(lastError, "Cookie 账号") ||
			strings.Contains(lastError, "已暂停请求") ||
			strings.Contains(lastError, "10 分钟后再试") {
			lastError = ""
		}
		accounts := make([]FavoriteAccountInfo, 0, cookieCount+publicCount)
		for _, account := range cookieAccounts {
			if strings.TrimSpace(account.ID) == "" {
				continue
			}
			accounts = append(accounts, FavoriteAccountInfo{
				ID:      account.ID,
				Name:    favoriteAccountDisplayName(def.ID, account),
				Avatar:  account.Avatar,
				Kind:    "cookie",
				Primary: account.Primary,
				Count:   accountCounts[account.ID],
			})
		}
		for _, account := range publicAccounts {
			if account.Source != def.ID || strings.TrimSpace(account.ID) == "" {
				continue
			}
			// 优先真实昵称/头像，没有时用 label / input 兜底。
			name := strings.TrimSpace(account.Name)
			if name == "" {
				name = strings.TrimSpace(account.Label)
			}
			if name == "" {
				name = account.Input
			}
			accounts = append(accounts, FavoriteAccountInfo{
				ID:     account.ID,
				Name:   name,
				Avatar: account.Avatar,
				Kind:   "public",
				Count:  accountCounts[account.ID],
			})
		}
		result = append(result, FavoriteSourceStatus{
			Source:         def.ID,
			Name:           def.Name,
			Configured:     cookieCount > 0 || publicCount > 0,
			Count:          counts[def.ID],
			LastSyncAt:     state.LastSyncAt,
			LastError:      lastError,
			SupportsPublic: supportedPublicFavoriteSource(def.ID),
			CookieCount:    cookieCount,
			PublicCount:    publicCount,
			CookieHint:     def.CookieHint,
			Accounts:       accounts,
		})
	}
	// 插件来源（favorites.sync / favorites.write）：与内置来源并列追加，未装配 / 无授权时为空。
	result = append(result, s.pluginExtStatus(ctx, counts)...)
	return result, nil
}

func (s *favoriteService) Sync(ctx context.Context, source string) ([]FavoriteSyncResult, error) {
	source = strings.TrimSpace(source)
	// 插件来源（`<pluginId>.<sourceId>`）走桥接，不进 cookie 账号引擎。
	if isPluginFavoriteSource(source) {
		return []FavoriteSyncResult{s.syncPluginSource(ctx, source)}, nil
	}
	if source != "" {
		if _, ok := s.adapters[source]; !ok {
			return nil, ErrFavoriteSourceUnknown
		}
	}
	publicAccounts, _ := s.loadPublicAccounts(ctx)
	publicCounts := make(map[string]int, len(favoriteSourceDefs))
	for _, account := range publicAccounts {
		publicCounts[account.Source]++
	}
	sources := make([]string, 0, len(favoriteSourceDefs))
	for _, def := range favoriteSourceDefs {
		if source != "" {
			if def.ID == source {
				sources = append(sources, def.ID)
			}
			continue
		}
		// 全部同步：跑已登录 Cookie 或已添加公开主页的来源，没配的跳过（前端另有引导）
		if len(s.listCookieAccounts(ctx, def.ID)) > 0 || publicCounts[def.ID] > 0 {
			sources = append(sources, def.ID)
		}
	}
	results := make([]FavoriteSyncResult, 0, len(sources))
	for _, src := range sources {
		results = append(results, s.syncOne(ctx, src))
	}
	// 全部同步：一并跑已授权的插件来源。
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

func (s *favoriteService) syncOne(ctx context.Context, source string) FavoriteSyncResult {
	mu := s.sourceSyncMutex(source)
	mu.Lock()
	defer mu.Unlock()
	cookieAccounts := s.listCookieAccounts(ctx, source)
	publicAccounts, _ := s.loadPublicAccounts(ctx)
	publicForSource := make([]FavoritePublicAccount, 0)
	for _, account := range publicAccounts {
		if account.Source == source {
			publicForSource = append(publicForSource, account)
		}
	}
	if len(cookieAccounts) == 0 && len(publicForSource) == 0 {
		return s.failSync(ctx, source, fmt.Errorf("%w: 请先登录 / 配置 %s Cookie 或添加公开主页", ErrFavoriteLoginRequired, source))
	}
	if adapter, ok := s.adapters[source].(favoriteProgressiveAdapter); ok && (source == model.FavoriteSourceBilibili || source == model.FavoriteSourceZhihu) {
		return s.syncAccountsProgressive(ctx, source, "", cookieAccounts, publicForSource, adapter)
	}
	return s.syncAccounts(ctx, source, "", cookieAccounts, publicForSource)
}

func (s *favoriteService) failSync(ctx context.Context, source string, cause error) FavoriteSyncResult {
	result := FavoriteSyncResult{Source: source}
	if cause != nil {
		result.Error = cause.Error()
		state := s.getSyncState(ctx, source)
		state.LastError = cause.Error()
		s.saveSyncState(ctx, source, state)
	}
	return result
}

// SyncAccount 只同步指定账号（Cookie 账号或公开主页来源）自己的收藏。
// 只替换该账号的收藏归属并清理它名下已取消的条目，不会误删同来源其他账号的收藏。
func (s *favoriteService) SyncAccount(ctx context.Context, source, accountID string) (FavoriteSyncResult, error) {
	source = strings.TrimSpace(source)
	accountID = strings.TrimSpace(accountID)
	if _, ok := s.adapters[source]; !ok {
		return FavoriteSyncResult{}, ErrFavoriteSourceUnknown
	}
	if accountID == "" {
		return FavoriteSyncResult{}, ErrFavoriteAccountNotFound
	}
	mu := s.sourceSyncMutex(source)
	mu.Lock()
	defer mu.Unlock()
	for _, account := range s.listCookieAccounts(ctx, source) {
		if account.ID == accountID {
			if adapter, ok := s.adapters[source].(favoriteProgressiveAdapter); ok && (source == model.FavoriteSourceBilibili || source == model.FavoriteSourceZhihu) {
				return s.syncAccountsProgressive(ctx, source, accountID, []FavoriteCookieAccount{account}, nil, adapter), nil
			}
			return s.syncAccounts(ctx, source, accountID, []FavoriteCookieAccount{account}, nil), nil
		}
	}
	publicAccounts, err := s.loadPublicAccounts(ctx)
	if err != nil {
		return FavoriteSyncResult{}, err
	}
	for _, account := range publicAccounts {
		if account.ID == accountID && account.Source == source {
			// 公开主页刷新：顺带补一次昵称/头像。
			refreshed := s.refreshPublicAccountProfile(ctx, account)
			if adapter, ok := s.adapters[source].(favoriteProgressiveAdapter); ok && (source == model.FavoriteSourceBilibili || source == model.FavoriteSourceZhihu) {
				return s.syncAccountsProgressive(ctx, source, accountID, nil, []FavoritePublicAccount{refreshed}, adapter), nil
			}
			return s.syncAccounts(ctx, source, accountID, nil, []FavoritePublicAccount{refreshed}), nil
		}
	}
	return FavoriteSyncResult{}, ErrFavoriteAccountNotFound
}

// syncAccounts 是 Sync / SyncAccount 共用的抓取与落库逻辑：
// targetAccountID 为空 = 同步该来源全部账号（按整来源清理缺失项）；
// 非空 = 只同步该账号（只清理它名下且未被其他账号收藏的缺失项）。
func (s *favoriteService) syncAccounts(ctx context.Context, source, targetAccountID string, cookieAccounts []FavoriteCookieAccount, publicForSource []FavoritePublicAccount) FavoriteSyncResult {
	result := FavoriteSyncResult{Source: source}
	adapter := s.adapters[source]
	state := s.getSyncState(ctx, source)
	// 单账号刷新不改写来源级状态（LastSyncAt / LastError），免得一个账号成功把另一个账号的失败覆盖掉；
	// 来源级状态只在整来源同步时维护。
	persistState := targetAccountID == ""
	isPublicTarget := targetAccountID != "" && len(cookieAccounts) == 0 && len(publicForSource) > 0
	fail := func(err error) FavoriteSyncResult {
		result.Error = err.Error()
		if persistState {
			state.LastError = err.Error()
			s.saveSyncState(ctx, source, state)
		}
		return result
	}
	if len(cookieAccounts) == 0 && len(publicForSource) == 0 {
		return fail(fmt.Errorf("%w: 请先登录 / 配置 %s Cookie 或添加公开主页", ErrFavoriteLoginRequired, source))
	}

	existing, err := s.repo.ListSavedAt(ctx, source)
	if err != nil {
		return fail(fmt.Errorf("读取本收藏失败: %w", err))
	}
	existingURLIndex, err := s.repo.ListURLIndex(ctx, source)
	if err != nil {
		return fail(fmt.Errorf("读取本收藏链接索引失败: %w", err))
	}

	warnings := make([]string, 0)
	allClean := true
	successCount := 0
	merged := make([]model.Favorite, 0, 64)
	seenIDs := make(map[string]bool)
	seenCookieURLs := make(map[string]bool)
	seenPublicURLs := make(map[string]bool)
	urlToID := make(map[string]string, len(existingURLIndex))
	for rawURL, itemID := range existingURLIndex {
		urlToID[rawURL] = itemID
	}
	syncedAccountKeys := make([]string, 0, len(cookieAccounts)+len(publicForSource))
	syncedPublicKeys := make([]string, 0, len(publicForSource))
	itemAccounts := make(map[string][]string)
	addAccountLink := func(itemID, accountKey string) {
		itemID = strings.TrimSpace(itemID)
		accountKey = strings.TrimSpace(accountKey)
		if itemID == "" || accountKey == "" {
			return
		}
		for _, existing := range itemAccounts[itemID] {
			if existing == accountKey {
				return
			}
		}
		itemAccounts[itemID] = append(itemAccounts[itemID], accountKey)
	}
	// 跨账号 URL 去重：同来源下 Cookie 与公开主页可能用不同 SourceItemID 指向同一个视频；
	// 统一落到已有条目的 SourceItemID，再按该 ID 建立本次账号关联，避免重复入库与全量同步抖动。
	canonicalizeItem := func(item *model.Favorite) {
		if item == nil || strings.TrimSpace(item.SourceItemID) == "" {
			return
		}
		item.SourceItemID = strings.TrimSpace(item.SourceItemID)
		rawURL := strings.TrimSpace(item.URL)
		if rawURL == "" {
			return
		}
		if existingID, ok := urlToID[rawURL]; ok && existingID != "" {
			item.SourceItemID = existingID
			return
		}
		urlToID[rawURL] = item.SourceItemID
	}
	appendItem := func(item model.Favorite, public bool) {
		if item.SourceItemID == "" {
			return
		}
		if seenIDs[item.SourceItemID] {
			return
		}
		if public && item.URL != "" && (seenCookieURLs[item.URL] || seenPublicURLs[item.URL]) {
			return
		}
		seenIDs[item.SourceItemID] = true
		if public {
			if item.URL != "" {
				seenPublicURLs[item.URL] = true
			}
		} else if item.URL != "" {
			seenCookieURLs[item.URL] = true
		}
		merged = append(merged, item)
	}

	for _, account := range cookieAccounts {
		label := favoriteAccountDisplayName(source, account)
		items, truncated, err := adapter.Fetch(ctx, s.httpClient(ctx), account.Cookie)
		if err != nil {
			warnings = append(warnings, label+"："+err.Error())
			allClean = false
			continue
		}
		successCount++
		syncedAccountKeys = append(syncedAccountKeys, account.ID)
		if truncated {
			result.Truncated = true
			allClean = false
		}
		for _, item := range items {
			canonicalizeItem(&item)
			addAccountLink(item.SourceItemID, account.ID)
			appendItem(item, false)
		}
	}
	for _, account := range publicForSource {
		items, truncated, publicWarnings, err := s.fetchPublicAccount(ctx, account)
		if err != nil {
			warnings = append(warnings, "公开来源「"+account.Label+"」："+err.Error())
			allClean = false
			continue
		}
		successCount++
		syncedAccountKeys = append(syncedAccountKeys, account.ID)
		syncedPublicKeys = append(syncedPublicKeys, account.ID)
		if len(publicWarnings) > 0 {
			warnings = append(warnings, publicWarnings...)
			// 提示性 warning（如无公开数据引导）不阻止清理；是否截断由 fetchPublicAccount 的 truncated 决定。
		}
		if truncated {
			result.Truncated = true
			allClean = false
		}
		for _, item := range items {
			canonicalizeItem(&item)
			addAccountLink(item.SourceItemID, account.ID)
			appendItem(item, true)
		}
	}
	if successCount == 0 {
		message := strings.Join(warnings, "；")
		if message == "" {
			message = "同步失败"
		}
		return fail(errors.New(message))
	}

	// 落库前复查公开账号仍存在（覆盖单账号刷新与整来源同步）：
	// 抓取期间用户可能刚删掉公开来源，不能再把收藏条目/账号归属写回已删除账号。
	if isPublicTarget || len(publicForSource) > 0 {
		s.publicMu.Lock()
		defer s.publicMu.Unlock()
		accounts, loadErr := s.loadPublicAccounts(ctx)
		if loadErr != nil {
			return fail(fmt.Errorf("读取公开来源失败: %w", loadErr))
		}
		livePublic := make(map[string]bool, len(accounts))
		for _, account := range accounts {
			if account.Source == source {
				livePublic[account.ID] = true
			}
		}
		if isPublicTarget {
			if !livePublic[targetAccountID] {
				result.Error = ErrFavoritePublicAccountNotFound.Error()
				return result
			}
		} else {
			deletedPublic := make(map[string]bool)
			for _, account := range publicForSource {
				if account.ID != "" && !livePublic[account.ID] {
					deletedPublic[account.ID] = true
				}
			}
			if len(deletedPublic) > 0 {
				// 已删除公开账号本次抓到的条目不再入库，也不为它建立归属；
				// 仅由这些账号贡献的条目从本次写入集合里剔除（本地旧条目保留，下轮正常清理）。
				filteredKeys := make([]string, 0, len(syncedAccountKeys))
				for _, key := range syncedAccountKeys {
					if !deletedPublic[key] {
						filteredKeys = append(filteredKeys, key)
					}
				}
				syncedAccountKeys = filteredKeys
				keptPublicKeys := make([]string, 0, len(syncedPublicKeys))
				for _, key := range syncedPublicKeys {
					if !deletedPublic[key] {
						keptPublicKeys = append(keptPublicKeys, key)
					}
				}
				syncedPublicKeys = keptPublicKeys
				for itemID, keys := range itemAccounts {
					keptKeys := make([]string, 0, len(keys))
					for _, key := range keys {
						if !deletedPublic[key] {
							keptKeys = append(keptKeys, key)
						}
					}
					if len(keptKeys) == 0 {
						delete(itemAccounts, itemID)
					} else {
						itemAccounts[itemID] = keptKeys
					}
				}
				keptMerged := make([]model.Favorite, 0, len(merged))
				for _, item := range merged {
					if len(itemAccounts[item.SourceItemID]) > 0 {
						keptMerged = append(keptMerged, item)
					}
				}
				merged = keptMerged
				seenIDs = make(map[string]bool, len(merged))
				for _, item := range merged {
					seenIDs[item.SourceItemID] = true
				}
				allClean = false
				successCount = len(syncedAccountKeys)
				if successCount == 0 {
					return fail(ErrFavoritePublicAccountNotFound)
				}
				deletedLabels := make([]string, 0, len(deletedPublic))
				for _, account := range publicForSource {
					if !deletedPublic[account.ID] {
						continue
					}
					label := strings.TrimSpace(account.Label)
					if label == "" {
						label = strings.TrimSpace(account.Input)
					}
					if label == "" {
						label = account.ID
					}
					deletedLabels = append(deletedLabels, label)
				}
				warnings = append(warnings, "公开来源「"+strings.Join(deletedLabels, "、")+"」在同步期间被删除，本次已跳过清理")
			}
		}
	}

	now := s.now()
	added, updated := 0, 0
	cleaned := make([]model.Favorite, 0, len(merged))
	for i := range merged {
		item := merged[i]
		if item.Source == "" {
			item.Source = source
		}
		item.ID = 0 // 由仓储按唯一键决定新增或覆盖，不携带适配器临时 id
		item.Kind = model.ClassifyFavoriteKind(item.Source, item.URL, item.Title, item.Summary)
		item.KindSource = model.FavoriteKindSourceAuto
		item.UpdatedAt = now
		item.CreatedAt = now
		if item.SavedAt.IsZero() {
			if prev, ok := existing[item.SourceItemID]; ok {
				item.SavedAt = prev
			} else {
				// 平台不给收藏时间（X / RSSHub 部分条目）：按接口返回顺序（新→旧）依次错开 1 秒，保证首屏排序稳定
				item.SavedAt = now.Add(-time.Duration(i) * time.Second)
			}
		}
		if _, ok := existing[item.SourceItemID]; ok {
			updated++
		} else {
			added++
		}
		cleaned = append(cleaned, item)
	}
	if err := s.repo.UpsertMany(ctx, cleaned); err != nil {
		return fail(fmt.Errorf("保存收藏失败: %w", err))
	}
	removed := int64(0)
	if allClean && !result.Truncated {
		keep := make([]string, 0, len(seenIDs))
		for id := range seenIDs {
			keep = append(keep, id)
		}
		if targetAccountID != "" {
			// 必须在 SyncAccountLinks 之前按旧关联清理（之后目标账号的旧关联已被清空，就判不出归属了）；
			// 只在整来源曾完整成功、或该账号已靠自己完整成功的刷新重建过关联后才清理，
			// 保护升级迁移回填的历史收藏。
			if state.accountLinksAuthoritative(targetAccountID) {
				removed, err = s.repo.DeleteMissingForAccount(ctx, source, targetAccountID, keep)
				if err != nil {
					return fail(fmt.Errorf("清理已取消的收藏失败: %w", err))
				}
			}
		}
	}
	// 公开账号刷新后清掉旧的越界条目（如 B站公开点赞、知乎公开动态）：即使本次被截断，
	// 这些旧口径产物也已明确不属于收藏范围，不能留在收藏视图里；只清理该公开账号独有条目。
	// 必须在 SyncAccountLinks 之前执行：之后该账号的旧关联已被替换，就判不出归属了。
	if len(syncedPublicKeys) > 0 {
		legacyFolders, legacyIDPrefix := legacyPublicOutOfScope(source)
		for _, accountKey := range syncedPublicKeys {
			pruned, err := s.repo.PruneLegacyPublicOutOfScope(ctx, source, accountKey, legacyFolders, legacyIDPrefix)
			if err != nil {
				return fail(fmt.Errorf("清理旧公开范围收藏失败: %w", err))
			}
			removed += pruned
		}
	}
	if err := s.repo.SyncAccountLinks(ctx, source, syncedAccountKeys, itemAccounts); err != nil {
		return fail(fmt.Errorf("保存收藏账号归属失败: %w", err))
	}
	if targetAccountID == "" && allClean && !result.Truncated {
		keep := make([]string, 0, len(seenIDs))
		for id := range seenIDs {
			keep = append(keep, id)
		}
		missing, err := s.repo.DeleteMissing(ctx, source, keep)
		if err != nil {
			return fail(fmt.Errorf("清理已取消的收藏失败: %w", err))
		}
		removed += missing
	}
	result.Added = added
	result.Updated = updated
	result.Removed = int(removed)
	result.Total = len(cleaned)
	if len(warnings) > 0 {
		result.Warnings = warnings
	}
	linksComplete := allClean && !result.Truncated
	if persistState {
		if len(warnings) > 0 {
			state.LastError = strings.Join(warnings, "；")
		} else {
			state.LastError = ""
		}
		state.LastSyncAt = &now
		// 只有整来源所有账号都完整成功才把全来源关联标记为可信；
		// 部分失败/截断时保留原值（已为 true 的保持 true，false 的不升级）。
		if linksComplete {
			state.LinksAuthoritative = true
		}
		s.saveSyncState(ctx, source, state)
	} else if linksComplete && targetAccountID != "" && !state.LinksAuthoritative {
		// 单账号刷新不改 LastSyncAt/LastError，只把该账号自己的关联可信标记落盘；
		// 新装/新加账号只点行内刷新时，下一次刷新即可按已验证的关联清理。
		if state.markAccountAuthoritative(targetAccountID) {
			s.saveSyncState(ctx, source, state)
		}
	}
	return result
}
func (s *favoriteService) Remove(ctx context.Context, favoriteID int64) error {
	fav, err := s.repo.GetByID(ctx, favoriteID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrFavoriteNotFound
		}
		return err
	}
	// 插件来源收藏：经桥接取消，成功后删本地；不进 cookie 账号引擎。
	if isPluginFavoriteSource(fav.Source) {
		return s.removePluginFavorite(ctx, fav)
	}
	adapter, ok := s.adapters[fav.Source]
	if !ok {
		return ErrFavoriteSourceUnknown
	}
	cookies := s.cookieAccountCookies(ctx, fav.Source)
	if len(cookies) == 0 {
		return fmt.Errorf("%w: 请先登录 %s 再取消收藏", ErrFavoriteLoginRequired, fav.Source)
	}
	var lastErr error
	removed := false
	for _, cookie := range cookies {
		if err := adapter.Remove(ctx, s.httpClient(ctx), cookie, fav); err != nil {
			lastErr = err
			continue
		}
		removed = true
		break
	}
	if !removed {
		if lastErr == nil {
			lastErr = errors.New("取消收藏失败")
		}
		return lastErr
	}
	return s.repo.Delete(ctx, favoriteID)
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
