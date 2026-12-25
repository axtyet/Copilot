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

	"krss/backend/internal/model"
	"krss/backend/internal/repository"
	"krss/backend/pkg/network"
)

type FavoriteListResult struct {
	Items      []model.Favorite `json:"items"`
	Total      int64            `json:"total"`
	Counts     map[string]int64 `json:"counts"`
	KindCounts map[string]int64 `json:"kindCounts"`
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
	Source          string                `json:"source"`
	Name            string                `json:"name"`
	Configured      bool                  `json:"configured"`
	Count           int64                 `json:"count"`
	LastSyncAt      *time.Time            `json:"lastSyncAt,omitempty"`
	LastError       string                `json:"lastError,omitempty"`
	SupportsQRLogin bool                  `json:"supportsQrLogin"`
	SupportsPublic  bool                  `json:"supportsPublic"`
	CookieCount     int                   `json:"cookieCount"`
	PublicCount     int                   `json:"publicCount"`
	CookieHint      string                `json:"cookieHint,omitempty"`
	Accounts        []FavoriteAccountInfo `json:"accounts,omitempty"`
}

type FavoriteSyncResult struct {
	Source    string   `json:"source"`
	Added     int      `json:"added"`
	Updated   int      `json:"updated"`
	Removed   int      `json:"removed"`
	Total     int      `json:"total"`
	Truncated bool     `json:"truncated"`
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
	// Remove 取消收藏：先回原平台取消，成功了再删本地；平台失败时本地保留，避免「看着删了其实还在」。
	Remove(ctx context.Context, favoriteID int64) error
	// SetKind 手动标注内容形态（kind = auto/video/article/picture/podcast/notification/social/other）；
	// auto 会按链接重新自动识别，其它值记为手动标注、同步时不覆盖。
	SetKind(ctx context.Context, favoriteID int64, kind string) (model.Favorite, error)
	// ResolveContent 按当前内容形态解析详情页要加载的正文/音频等（文章抓全文、音乐解析音频）。
	ResolveContent(ctx context.Context, favoriteID int64) (FavoriteContent, error)
	// ListPublicAccounts 列出通过 RSSHub 拉取的公开主页/收藏夹来源。
	ListPublicAccounts(ctx context.Context) ([]FavoritePublicAccount, error)
	// AddPublicAccount 添加公开主页来源（支持 B站/知乎主页链接或 RSSHub 路由）。
	AddPublicAccount(ctx context.Context, source, input, label string) (FavoritePublicAccount, error)
	// DeletePublicAccount 删除公开来源（已同步的收藏条目保留，下次同步按剩余来源清理）。
	DeletePublicAccount(ctx context.Context, accountID string) error
}

type favoriteSourceDef struct {
	ID              string
	Name            string
	SupportsQRLogin bool
	CookieHint      string
}

// 展示顺序固定：B站 → 知乎 → X。
var favoriteSourceDefs = []favoriteSourceDef{
	{ID: model.FavoriteSourceBilibili, Name: "B站", SupportsQRLogin: true},
	{ID: model.FavoriteSourceZhihu, Name: "知乎", SupportsQRLogin: true},
	{ID: model.FavoriteSourceX, Name: "X", SupportsQRLogin: false, CookieHint: "需要浏览器 Cookie 里的 auth_token 与 ct0"},
}

type favoriteSyncState struct {
	LastSyncAt *time.Time `json:"lastSyncAt,omitempty"`
	LastError  string     `json:"lastError,omitempty"`
}

type favoriteService struct {
	repo          repository.FavoriteRepository
	settings      repository.SettingsRepository
	creds         SiteCredentialService
	clientFactory *network.ClientFactory
	testClient    *http.Client
	adapters      map[string]FavoriteSourceAdapter
	readability   favoriteReadability
	audioResolver favoriteAudioResolver
	now           func() time.Time

	syncMu          sync.Mutex
	contentGroup    singleflight.Group
	zhihuContentMu  sync.Mutex
	zhihuContentAPI string
}

func NewFavoriteService(
	repo repository.FavoriteRepository,
	settings repository.SettingsRepository,
	creds SiteCredentialService,
	clientFactory *network.ClientFactory,
) *favoriteService {
	s := &favoriteService{
		repo:            repo,
		settings:        settings,
		creds:           creds,
		clientFactory:   clientFactory,
		adapters:        make(map[string]FavoriteSourceAdapter),
		now:             func() time.Time { return time.Now().UTC() },
		zhihuContentAPI: "https://www.zhihu.com",
	}
	for _, adapter := range []FavoriteSourceAdapter{
		NewBilibiliFavoriteAdapter(""),
		NewZhihuFavoriteAdapter(""),
		NewXFavoriteAdapter(""),
	} {
		s.adapters[adapter.ID()] = adapter
	}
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
	return FavoriteListResult{Items: items, Total: total, Counts: counts, KindCounts: kindCounts}, nil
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
func favoriteAccountDisplayName(source string, account SiteCookieAccount) string {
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
		cookieAccounts := s.creds.GetCookieAccounts(ctx, def.ID)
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
			name := strings.TrimSpace(account.Label)
			if name == "" {
				name = account.Input
			}
			accounts = append(accounts, FavoriteAccountInfo{
				ID:    account.ID,
				Name:  name,
				Kind:  "public",
				Count: accountCounts[account.ID],
			})
		}
		result = append(result, FavoriteSourceStatus{
			Source:          def.ID,
			Name:            def.Name,
			Configured:      cookieCount > 0 || publicCount > 0,
			Count:           counts[def.ID],
			LastSyncAt:      state.LastSyncAt,
			LastError:       lastError,
			SupportsQRLogin: def.SupportsQRLogin,
			SupportsPublic:  supportedPublicFavoriteSource(def.ID),
			CookieCount:     cookieCount,
			PublicCount:     publicCount,
			CookieHint:      def.CookieHint,
			Accounts:        accounts,
		})
	}
	return result, nil
}

func (s *favoriteService) Sync(ctx context.Context, source string) ([]FavoriteSyncResult, error) {
	s.syncMu.Lock()
	defer s.syncMu.Unlock()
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
		if s.creds.GetCookie(ctx, def.ID) != "" || publicCounts[def.ID] > 0 {
			sources = append(sources, def.ID)
		}
	}
	results := make([]FavoriteSyncResult, 0, len(sources))
	for _, src := range sources {
		results = append(results, s.syncOne(ctx, src))
	}
	return results, nil
}

func (s *favoriteService) syncOne(ctx context.Context, source string) FavoriteSyncResult {
	result := FavoriteSyncResult{Source: source}
	adapter := s.adapters[source]
	state := s.getSyncState(ctx, source)
	fail := func(err error) FavoriteSyncResult {
		result.Error = err.Error()
		state.LastError = err.Error()
		s.saveSyncState(ctx, source, state)
		return result
	}
	cookieAccounts := s.creds.GetCookieAccounts(ctx, source)
	publicAccounts, _ := s.loadPublicAccounts(ctx)
	publicForSource := make([]FavoritePublicAccount, 0)
	for _, account := range publicAccounts {
		if account.Source == source {
			publicForSource = append(publicForSource, account)
		}
	}
	if len(cookieAccounts) == 0 && len(publicForSource) == 0 {
		return fail(fmt.Errorf("%w: 请先登录 / 配置 %s Cookie 或添加公开主页", ErrFavoriteLoginRequired, source))
	}

	existing, err := s.repo.ListSavedAt(ctx, source)
	if err != nil {
		return fail(fmt.Errorf("读取本收藏失败: %w", err))
	}

	warnings := make([]string, 0)
	allClean := true
	successCount := 0
	merged := make([]model.Favorite, 0, 64)
	seenIDs := make(map[string]bool)
	seenCookieURLs := make(map[string]bool)
	seenPublicURLs := make(map[string]bool)
	syncedAccountKeys := make([]string, 0, len(cookieAccounts)+len(publicForSource))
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
			addAccountLink(item.SourceItemID, account.ID)
			appendItem(item, false)
		}
	}
	for _, account := range publicForSource {
		items, truncated, err := s.fetchPublicAccount(ctx, account)
		if err != nil {
			warnings = append(warnings, "公开来源「"+account.Label+"」："+err.Error())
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
			addAccountLink(item.SourceItemID, account.ID)
			appendItem(item, true)
		}
	}
	if successCount == 0 {
		message := strings.Join(warnings, "；")
		if message == "" {
			message = "同步失败"
		}
		result.Error = message
		state.LastError = message
		s.saveSyncState(ctx, source, state)
		return result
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
	if err := s.repo.SyncAccountLinks(ctx, source, syncedAccountKeys, itemAccounts); err != nil {
		return fail(fmt.Errorf("保存收藏账号归属失败: %w", err))
	}
	removed := int64(0)
	if allClean && !result.Truncated {
		keep := make([]string, 0, len(seenIDs))
		for id := range seenIDs {
			keep = append(keep, id)
		}
		removed, err = s.repo.DeleteMissing(ctx, source, keep)
		if err != nil {
			return fail(fmt.Errorf("清理已取消的收藏失败: %w", err))
		}
	}
	result.Added = added
	result.Updated = updated
	result.Removed = int(removed)
	result.Total = len(cleaned)
	if len(warnings) > 0 {
		result.Warnings = warnings
		state.LastError = strings.Join(warnings, "；")
	} else {
		state.LastError = ""
	}
	state.LastSyncAt = &now
	s.saveSyncState(ctx, source, state)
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
	adapter, ok := s.adapters[fav.Source]
	if !ok {
		return ErrFavoriteSourceUnknown
	}
	cookies := s.creds.GetCookies(ctx, fav.Source)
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
