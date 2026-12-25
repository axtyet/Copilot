package service

import (
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"krss/backend/internal/repository"
)

// ErrUnsupportedCredentialSite 站点不在内核支持的凭证站点列表里。
var ErrUnsupportedCredentialSite = errors.New("不支持的站点")

// 内核认识的站点凭证（收藏视图的三个来源）。
var supportedCredentialSites = []string{
	"bilibili",
	"zhihu",
	"x",
}

// 统一存储键：site.<site>.cookie 是主账号（兼容旧调用方），
// site.<site>.cookies 是同一站点的多账号列表（JSON 数组）。
func siteCredentialKey(site string) string {
	return "site." + site + ".cookie"
}

func siteCookiesKey(site string) string {
	return "site." + site + ".cookies"
}

// 老的评论插件 Cookie 键：B站/知乎之前把登录态存在插件自己的设置里。
// 系统级凭证是一对多（多个功能共用），插件设置可能是一对一（插件可能用另一个账号）。
// 插件保存非空 Cookie 会同步到系统级；插件清空只清它自己，绝不删除系统级凭证。
var legacySiteCookieKeys = map[string]string{
	"bilibili": "plugin.bilicomments.bili_cookie",
	"zhihu":    "plugin.zhihucomments.zhihu_cookie",
}

// 站点 <-> 评论插件设置键：插件扫码登录写在它自己的设置里（外部插件存在插件进程的
// settings.json，不在 Krss 的 settings 表），所以凭证管理器要能直接读/写插件设置，
// 真正做到「插件里登录一次，收藏同步/播放器也能用；收藏里登录一次，插件也能用」。
type sitePluginBinding struct {
	PluginID string
	Key      string
}

var sitePluginBindings = map[string]sitePluginBinding{
	"bilibili": {PluginID: "bilicomments", Key: "bili_cookie"},
	"zhihu":    {PluginID: "zhihucomments", Key: "zhihu_cookie"},
}

func siteForPluginSetting(pluginID, key string) string {
	for site, b := range sitePluginBindings {
		if b.PluginID == pluginID && b.Key == key {
			return site
		}
	}
	return ""
}

// pluginSettingsHost 外部插件进程的设置读写（PluginHost 满足）。
type pluginSettingsHost interface {
	GetSettings(ctx context.Context, id string) (map[string]string, error)
}

// pluginSettingsWriter 插件设置的统一写入入口（PluginService 满足，外部/内置都走它）。
type pluginSettingsWriter interface {
	PutSettings(ctx context.Context, id string, values map[string]string) (PluginSettingsResult, error)
}

// SiteCredentialOption 站点凭证服务的可选项。
type SiteCredentialOption func(*siteCredentialService)

// WithSiteCredentialPluginHost 让凭证管理器能读到外部插件进程里的 Cookie。
func WithSiteCredentialPluginHost(host pluginSettingsHost) SiteCredentialOption {
	return func(s *siteCredentialService) { s.pluginHost = host }
}

// WithSiteCredentialPluginWriter 让凭证管理器保存/退出时同步写回插件设置。
func WithSiteCredentialPluginWriter(writer pluginSettingsWriter) SiteCredentialOption {
	return func(s *siteCredentialService) { s.pluginWriter = writer }
}

// WithSiteCredentialAccountRemoved 在删除站点账号（或退出全部登录）后清掉该账号的收藏数据。
// 传回调而不是直接依赖 FavoriteService，避免凭证服务与收藏服务循环依赖。
func WithSiteCredentialAccountRemoved(fn func(ctx context.Context, site, accountID string) error) SiteCredentialOption {
	return func(s *siteCredentialService) { s.accountRemoved = fn }
}

// SiteCookieAccount 站点下的一个 Cookie 账号。同一站点可保存多个账号，
// 收藏同步会逐个拉取并合并去重；评论/播放器等只用主账号。
type SiteCookieAccount struct {
	ID      string `json:"id"`
	Label   string `json:"label,omitempty"`
	Name    string `json:"name,omitempty"`   // 平台昵称（用该账号 Cookie 查询）
	Avatar  string `json:"avatar,omitempty"` // 平台头像地址
	Cookie  string `json:"cookie"`
	Primary bool   `json:"primary"`
	Source  string `json:"source,omitempty"` // 空/system = 系统账号；plugin = 从评论插件同步进来的账号
}

type storedSiteCookieAccount struct {
	ID             string `json:"id"`
	Label          string `json:"label,omitempty"`
	Name           string `json:"name,omitempty"`
	Avatar         string `json:"avatar,omitempty"`
	Cookie         string `json:"cookie"`
	Source         string `json:"source,omitempty"`
	ProfileChecked bool   `json:"profileChecked,omitempty"` // 查过一次昵称/头像（失败也不反复打上游）
}

type SiteCredential struct {
	Site       string              `json:"site"`
	Cookie     string              `json:"cookie"`
	Configured bool                `json:"configured"`
	Accounts   []SiteCookieAccount `json:"accounts"`
}

// SiteCredentialService 跨功能共享的站点凭证（Cookie，支持同一站点多账号）。
//
// B站：收藏夹同步 / 评论插件 / 播放器直链；知乎：收藏夹同步 / 评论插件；X：书签同步。
// 系统级凭证是「一对多」的共享默认值：任意入口保存的非空 Cookie 都可写入；
// 评论插件自己的设置是「一对一」的，清空插件 Cookie 只影响插件自己，不清系统级凭证。
type SiteCredentialService interface {
	Get(ctx context.Context, site string) (SiteCredential, error)
	// SetCookie 兼容旧调用：把 cookie 作为账号 upsert 并设为主账号（空串 = 清空全部）。
	SetCookie(ctx context.Context, site, cookie string) error
	// AddCookie 向站点追加一个 Cookie 账号（同值去重；新账号成为主账号）。
	AddCookie(ctx context.Context, site, label, cookie string) (SiteCookieAccount, error)
	// DeleteCookie 清空该站点全部账号与旧插件键（显式「退出全部登录」）。
	DeleteCookie(ctx context.Context, site string) error
	// DeleteCookieAccount 只删除指定账号；若删的是主账号则顺延到下一个账号。
	DeleteCookieAccount(ctx context.Context, site, accountID string) error
	// GetCookie 给后端服务用：返回主账号 Cookie，读不到或站点不支持都返回空串。
	GetCookie(ctx context.Context, site string) string
	// GetCookies 返回该站点全部账号的 Cookie（主账号优先，已去重）。
	GetCookies(ctx context.Context, site string) []string
	// GetCookieAccounts 返回账号列表（含从插件同步/旧键兜底的账号）。
	GetCookieAccounts(ctx context.Context, site string) []SiteCookieAccount
}

type siteCredentialService struct {
	settings        repository.SettingsRepository
	pluginHost      pluginSettingsHost
	pluginWriter    pluginSettingsWriter
	profileResolver SiteProfileResolver
	accountRemoved  func(ctx context.Context, site, accountID string) error
}

func NewSiteCredentialService(settings repository.SettingsRepository, opts ...SiteCredentialOption) SiteCredentialService {
	s := &siteCredentialService{settings: settings}
	for _, opt := range opts {
		if opt != nil {
			opt(s)
		}
	}
	return s
}

func isSupportedCredentialSite(site string) bool {
	for _, s := range supportedCredentialSites {
		if s == site {
			return true
		}
	}
	return false
}

func cookieAccountID(cookie string) string {
	sum := sha1.Sum([]byte(cookie))
	return "ck_" + hex.EncodeToString(sum[:6])
}

func (s *siteCredentialService) readPluginCookie(ctx context.Context, site string) string {
	if s.pluginHost == nil {
		return ""
	}
	binding, ok := sitePluginBindings[site]
	if !ok {
		return ""
	}
	values, err := s.pluginHost.GetSettings(ctx, binding.PluginID)
	if err != nil {
		return ""
	}
	raw, exists := values[binding.Key]
	if !exists {
		return ""
	}
	return normalizeCookie(raw)
}

func (s *siteCredentialService) readSetting(ctx context.Context, key string) string {
	if s.settings == nil {
		return ""
	}
	setting, err := s.settings.Get(ctx, key)
	if err != nil || setting == nil {
		return ""
	}
	return normalizeCookie(setting.Value)
}

func (s *siteCredentialService) writePluginCookie(ctx context.Context, site, cookie string) {
	if s.pluginWriter == nil {
		return
	}
	if binding, ok := sitePluginBindings[site]; ok {
		// 插件没装/没启不阻塞系统级凭证保存（错过后读路径仍能从统一键兜底）。
		_, _ = s.pluginWriter.PutSettings(ctx, binding.PluginID, map[string]string{binding.Key: cookie})
	}
}

// loadStoredAccounts 读取系统级多账号列表；没有列表时把单值主键/旧键折叠成一个账号。
func (s *siteCredentialService) loadStoredAccounts(ctx context.Context, site string) []storedSiteCookieAccount {
	var accounts []storedSiteCookieAccount
	if raw := s.readSetting(ctx, siteCookiesKey(site)); raw != "" {
		_ = json.Unmarshal([]byte(raw), &accounts)
	}
	accounts = compactStoredAccounts(accounts)
	if len(accounts) > 0 {
		return accounts
	}
	if primary := s.readSetting(ctx, siteCredentialKey(site)); primary != "" {
		return []storedSiteCookieAccount{{ID: cookieAccountID(primary), Cookie: primary}}
	}
	if legacyKey, ok := legacySiteCookieKeys[site]; ok {
		if legacy := s.readSetting(ctx, legacyKey); legacy != "" {
			return []storedSiteCookieAccount{{ID: cookieAccountID(legacy), Cookie: legacy}}
		}
	}
	return nil
}

func compactStoredAccounts(accounts []storedSiteCookieAccount) []storedSiteCookieAccount {
	out := make([]storedSiteCookieAccount, 0, len(accounts))
	seen := make(map[string]bool, len(accounts))
	for _, account := range accounts {
		account.Cookie = normalizeCookie(account.Cookie)
		if account.Cookie == "" {
			continue
		}
		if account.ID == "" {
			account.ID = cookieAccountID(account.Cookie)
		}
		if seen[account.Cookie] {
			continue
		}
		seen[account.Cookie] = true
		out = append(out, account)
	}
	return out
}

func (s *siteCredentialService) saveStoredAccounts(ctx context.Context, site string, accounts []storedSiteCookieAccount) error {
	if s.settings == nil {
		return nil
	}
	accounts = compactStoredAccounts(accounts)
	if len(accounts) == 0 {
		return s.settings.Delete(ctx, siteCookiesKey(site))
	}
	data, err := json.Marshal(accounts)
	if err != nil {
		return err
	}
	return s.settings.Set(ctx, siteCookiesKey(site), string(data))
}

// cacheSiteCookie 把从插件读到的非空 Cookie 同步进系统账号列表和主账号键（best-effort）。
// 空值永远不在这里删除系统级凭证（清空插件只清插件自己）。
func (s *siteCredentialService) cacheSiteCookie(ctx context.Context, site, cookie string) {
	if cookie == "" || s.settings == nil {
		return
	}
	accounts := s.loadStoredAccounts(ctx, site)
	found := false
	for i := range accounts {
		if normalizeCookie(accounts[i].Cookie) == cookie {
			// 已存在的账号（手动保存或之前从插件同步）不改来源；
			// 只有插件里新出现的 Cookie 才标成 plugin 来源。
			found = true
			break
		}
	}
	if !found {
		accounts = append(accounts, storedSiteCookieAccount{
			ID:     cookieAccountID(cookie),
			Cookie: cookie,
			Source: "plugin",
		})
	}
	_ = s.saveStoredAccounts(ctx, site, accounts)
	if s.readSetting(ctx, siteCredentialKey(site)) != cookie {
		_ = s.settings.Set(ctx, siteCredentialKey(site), cookie)
	}
}

func (s *siteCredentialService) GetCookie(ctx context.Context, site string) string {
	if s.settings == nil || !isSupportedCredentialSite(site) {
		return ""
	}
	// ① 外部评论插件里有非空 Cookie：插件扫码/粘贴后同步进系统级凭证，并顺手缓存，
	// 插件停掉时系统级仍可用。注意：插件里为空只代表插件自己没登录（或退出了），
	// 不能反过来清掉系统级凭证——系统级是一对多共享的，插件可能只是用另一个账号。
	if pluginCookie := s.readPluginCookie(ctx, site); pluginCookie != "" {
		s.cacheSiteCookie(ctx, site, pluginCookie)
		return pluginCookie
	}
	// ② 系统级主账号
	if primary := s.readSetting(ctx, siteCredentialKey(site)); primary != "" {
		return primary
	}
	// ③ 多账号列表里的第一个
	accounts := s.loadStoredAccounts(ctx, site)
	if len(accounts) > 0 {
		return accounts[0].Cookie
	}
	return ""
}

// enrichAccountProfile 用账号自己的 Cookie 补全昵称/头像；失败只记已查过，不阻塞凭证读写。
func (s *siteCredentialService) enrichAccountProfile(ctx context.Context, site string, account *storedSiteCookieAccount) {
	if account == nil || account.ProfileChecked || s.profileResolver == nil {
		return
	}
	profileCtx, cancel := context.WithTimeout(ctx, 7*time.Second)
	defer cancel()
	profile, err := s.profileResolver.Resolve(profileCtx, site, account.Cookie)
	account.ProfileChecked = true
	if err != nil {
		return
	}
	if name := strings.TrimSpace(profile.Name); name != "" {
		account.Name = name
		account.Avatar = cleanProfileAvatar(profile.Avatar)
	}
}

func (s *siteCredentialService) GetCookieAccounts(ctx context.Context, site string) []SiteCookieAccount {
	if s.settings == nil || !isSupportedCredentialSite(site) {
		return nil
	}
	if pluginCookie := s.readPluginCookie(ctx, site); pluginCookie != "" {
		s.cacheSiteCookie(ctx, site, pluginCookie)
	}
	stored := s.loadStoredAccounts(ctx, site)
	primary := s.GetCookie(ctx, site)
	// GetCookie 可能刚刚又读了插件，这里确保列表包含主账号。
	if primary != "" {
		found := false
		for _, account := range stored {
			if account.Cookie == primary {
				found = true
				break
			}
		}
		if !found {
			stored = append(stored, storedSiteCookieAccount{ID: cookieAccountID(primary), Cookie: primary})
		}
	}
	profilesChanged := false
	if s.profileResolver != nil {
		for i := range stored {
			if stored[i].ProfileChecked {
				continue
			}
			s.enrichAccountProfile(ctx, site, &stored[i])
			profilesChanged = true
		}
	}
	if profilesChanged {
		_ = s.saveStoredAccounts(ctx, site, stored)
	}
	result := make([]SiteCookieAccount, 0, len(stored))
	for _, account := range stored {
		result = append(result, SiteCookieAccount{
			ID:      account.ID,
			Label:   account.Label,
			Name:    account.Name,
			Avatar:  account.Avatar,
			Cookie:  account.Cookie,
			Primary: account.Cookie == primary,
			Source:  account.Source,
		})
	}
	// 主账号排在最前面，其余保持添加顺序。
	for i := range result {
		if result[i].Primary && i > 0 {
			primaryAccount := result[i]
			copy(result[1:i+1], result[:i])
			result[0] = primaryAccount
			break
		}
	}
	return result
}

func (s *siteCredentialService) GetCookies(ctx context.Context, site string) []string {
	accounts := s.GetCookieAccounts(ctx, site)
	out := make([]string, 0, len(accounts))
	for _, account := range accounts {
		out = append(out, account.Cookie)
	}
	return out
}

func (s *siteCredentialService) Get(ctx context.Context, site string) (SiteCredential, error) {
	if !isSupportedCredentialSite(site) {
		return SiteCredential{}, ErrUnsupportedCredentialSite
	}
	accounts := s.GetCookieAccounts(ctx, site)
	cookie := s.GetCookie(ctx, site)
	return SiteCredential{
		Site:       site,
		Cookie:     cookie,
		Configured: cookie != "" || len(accounts) > 0,
		Accounts:   accounts,
	}, nil
}

func (s *siteCredentialService) AddCookie(ctx context.Context, site, label, cookie string) (SiteCookieAccount, error) {
	if !isSupportedCredentialSite(site) {
		return SiteCookieAccount{}, ErrUnsupportedCredentialSite
	}
	cookie = normalizeCookie(cookie)
	if cookie == "" {
		return SiteCookieAccount{}, errors.New("cookie 不能为空")
	}
	if s.settings == nil {
		return SiteCookieAccount{}, errors.New("凭证存储不可用")
	}
	label = strings.TrimSpace(label)
	accounts := s.loadStoredAccounts(ctx, site)
	found := false
	for i := range accounts {
		if accounts[i].Cookie == cookie {
			if label != "" {
				accounts[i].Label = label
			}
			accounts[i].Source = ""
			// 用户重新保存同一个 Cookie 时重查一次昵称/头像（之前可能因网络失败没查到）。
			accounts[i].ProfileChecked = false
			found = true
			break
		}
	}
	if !found {
		accounts = append(accounts, storedSiteCookieAccount{
			ID:     cookieAccountID(cookie),
			Label:  label,
			Cookie: cookie,
		})
	}
	targetIndex := -1
	for i := range accounts {
		if accounts[i].Cookie == cookie {
			targetIndex = i
			break
		}
	}
	if targetIndex >= 0 {
		s.enrichAccountProfile(ctx, site, &accounts[targetIndex])
	}
	if err := s.saveStoredAccounts(ctx, site, accounts); err != nil {
		return SiteCookieAccount{}, err
	}
	// 新保存/更新的账号成为主账号；旧插件键与评论插件同步到主账号（保持一处登录处处可用）。
	if err := s.settings.Set(ctx, siteCredentialKey(site), cookie); err != nil {
		return SiteCookieAccount{}, err
	}
	if legacyKey, ok := legacySiteCookieKeys[site]; ok {
		_ = s.settings.Set(ctx, legacyKey, cookie)
	}
	s.writePluginCookie(ctx, site, cookie)
	var stored *storedSiteCookieAccount
	for i := range accounts {
		if accounts[i].Cookie == cookie {
			stored = &accounts[i]
			break
		}
	}
	if stored == nil {
		stored = &storedSiteCookieAccount{ID: cookieAccountID(cookie), Label: label, Cookie: cookie}
	}
	return SiteCookieAccount{
		ID:      stored.ID,
		Label:   stored.Label,
		Name:    stored.Name,
		Avatar:  stored.Avatar,
		Cookie:  stored.Cookie,
		Primary: true,
	}, nil
}

func (s *siteCredentialService) SetCookie(ctx context.Context, site, cookie string) error {
	if !isSupportedCredentialSite(site) {
		return ErrUnsupportedCredentialSite
	}
	if normalizeCookie(cookie) == "" {
		return s.DeleteCookie(ctx, site)
	}
	_, err := s.AddCookie(ctx, site, "", cookie)
	return err
}

func (s *siteCredentialService) DeleteCookie(ctx context.Context, site string) error {
	if !isSupportedCredentialSite(site) {
		return ErrUnsupportedCredentialSite
	}
	if s.settings == nil {
		return nil
	}
	accountIDs := make([]string, 0)
	if s.accountRemoved != nil {
		for _, account := range s.GetCookieAccounts(ctx, site) {
			if account.ID != "" {
				accountIDs = append(accountIDs, account.ID)
			}
		}
	}
	if err := s.settings.Delete(ctx, siteCredentialKey(site)); err != nil {
		return err
	}
	_ = s.settings.Delete(ctx, siteCookiesKey(site))
	if legacyKey, ok := legacySiteCookieKeys[site]; ok {
		if err := s.settings.Delete(ctx, legacyKey); err != nil {
			return err
		}
	}
	// 显式「退出全部登录」：同步回写插件空串，做到「一处退出，处处退出」。
	s.writePluginCookie(ctx, site, "")
	for _, accountID := range accountIDs {
		if err := s.accountRemoved(ctx, site, accountID); err != nil {
			return err
		}
	}
	return nil
}

func (s *siteCredentialService) DeleteCookieAccount(ctx context.Context, site, accountID string) error {
	if !isSupportedCredentialSite(site) {
		return ErrUnsupportedCredentialSite
	}
	if s.settings == nil {
		return nil
	}
	accounts := s.loadStoredAccounts(ctx, site)
	primaryBefore := s.GetCookie(ctx, site)
	pluginCookieBefore := s.readPluginCookie(ctx, site)
	removed := storedSiteCookieAccount{}
	kept := make([]storedSiteCookieAccount, 0, len(accounts))
	for _, account := range accounts {
		if account.ID == accountID && removed.Cookie == "" {
			removed = account
			continue
		}
		kept = append(kept, account)
	}
	if removed.Cookie == "" {
		return errors.New("cookie 账号不存在")
	}
	if err := s.saveStoredAccounts(ctx, site, kept); err != nil {
		return err
	}
	// 如果删的是主账号（或没有剩余账号），把主账号键顺延到下一个账号。
	newPrimary := ""
	if len(kept) > 0 {
		newPrimary = kept[0].Cookie
	}
	if removed.Cookie == primaryBefore {
		if newPrimary != "" {
			_ = s.settings.Set(ctx, siteCredentialKey(site), newPrimary)
			if legacyKey, ok := legacySiteCookieKeys[site]; ok {
				_ = s.settings.Set(ctx, legacyKey, newPrimary)
			}
		} else {
			_ = s.settings.Delete(ctx, siteCredentialKey(site))
			if legacyKey, ok := legacySiteCookieKeys[site]; ok {
				_ = s.settings.Delete(ctx, legacyKey)
			}
		}
	}
	// 插件里那份正好是刚删的账号时才回写：插件自己的账号被删就清掉插件登录；
	// 系统主账号（保存时会镜像给插件）被删则改成顺延后的新主账号，避免下一次读取又同步回来。
	if pluginCookieBefore != "" && pluginCookieBefore == removed.Cookie {
		if removed.Source == "plugin" {
			s.writePluginCookie(ctx, site, "")
		} else {
			s.writePluginCookie(ctx, site, newPrimary)
		}
	}
	if s.accountRemoved != nil {
		if err := s.accountRemoved(ctx, site, accountID); err != nil {
			return fmt.Errorf("账号已删除，但清理收藏数据失败: %w", err)
		}
	}
	return nil
}
