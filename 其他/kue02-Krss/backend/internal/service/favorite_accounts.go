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
)

// FavoriteCookieAccount 收藏模块自有的登录账号记录。
//
// 统一站点凭证层只存 site → 字段（cookie 等）的共享值；账号列表、主账号标记、昵称头像、
// 来源标签、资料补全状态等收藏视图模型全部归收藏模块自己的存储承载，不回灌统一凭证层。
type FavoriteCookieAccount struct {
	Site string `json:"site"`
	ID   string `json:"id"`
	// Label 用户给账号起的备注名。
	Label string `json:"label,omitempty"`
	// Name 平台昵称（用该账号 Cookie 查询后缓存）。
	Name string `json:"name,omitempty"`
	// Avatar 平台头像地址。
	Avatar string `json:"avatar,omitempty"`
	Cookie string `json:"cookie"`
	// Source 空/system = 手动保存；plugin = 从评论插件同步进来的账号。
	Source string `json:"source,omitempty"`
	// Primary 收藏模型内的主账号标记：仅收藏视图排序/徽标用，不进统一凭证层。
	Primary bool `json:"primary"`
	// ProfileChecked 查过一次昵称/头像（失败也不反复打上游）。
	ProfileChecked bool `json:"profileChecked,omitempty"`
}

// FavoriteCredentialView 收藏弹窗用的站点账号视图（与旧 /api/site-credentials 响应形状兼容）。
type FavoriteCredentialView struct {
	Site   string `json:"site"`
	Cookie string `json:"cookie"`
	// Fields 统一凭证层该站点的全部字段（cookie/token/extra 等）；旧键回退合并后返回。
	// 顶层 Cookie 只是 cookie 字段的兼容别名，Fields 里同时保留该 cookie。
	Fields     map[string]string       `json:"fields"`
	Configured bool                    `json:"configured"`
	Accounts   []FavoriteCookieAccount `json:"accounts"`
}

const favoriteCookieAccountsKey = "favorite.cookie_accounts"

// cookieAccountID 由 Cookie 内容生成稳定账号 ID（历史口径不变：ck_ + sha1 前 12 位 hex）。
func cookieAccountID(cookie string) string {
	sum := sha1.Sum([]byte(cookie))
	return "ck_" + hex.EncodeToString(sum[:6])
}

func (s *favoriteService) loadCookieAccounts(ctx context.Context) ([]FavoriteCookieAccount, error) {
	if s.settings == nil {
		return nil, nil
	}
	setting, err := s.settings.Get(ctx, favoriteCookieAccountsKey)
	if err != nil {
		return nil, err
	}
	if setting == nil || strings.TrimSpace(setting.Value) == "" {
		return nil, nil
	}
	var accounts []FavoriteCookieAccount
	if err := json.Unmarshal([]byte(setting.Value), &accounts); err != nil {
		return nil, fmt.Errorf("解析收藏登录账号失败: %w", err)
	}
	return compactCookieAccounts(accounts), nil
}

func (s *favoriteService) saveCookieAccounts(ctx context.Context, accounts []FavoriteCookieAccount) error {
	if s.settings == nil {
		return errors.New("设置存储不可用")
	}
	accounts = compactCookieAccounts(accounts)
	if len(accounts) == 0 {
		return s.settings.Delete(ctx, favoriteCookieAccountsKey)
	}
	data, err := json.Marshal(accounts)
	if err != nil {
		return err
	}
	return s.settings.Set(ctx, favoriteCookieAccountsKey, string(data))
}

func compactCookieAccounts(accounts []FavoriteCookieAccount) []FavoriteCookieAccount {
	out := make([]FavoriteCookieAccount, 0, len(accounts))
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

// listCookieAccounts 列出某站点的收藏登录账号（保持保存顺序，主账号在最前）。
func (s *favoriteService) listCookieAccounts(ctx context.Context, site string) []FavoriteCookieAccount {
	accounts, err := s.loadCookieAccounts(ctx)
	if err != nil {
		return nil
	}
	out := make([]FavoriteCookieAccount, 0, len(accounts))
	for _, account := range accounts {
		if account.Site == site {
			out = append(out, account)
		}
	}
	for i := range out {
		if out[i].Primary && i > 0 {
			primary := out[i]
			copy(out[1:i+1], out[:i])
			out[0] = primary
			break
		}
	}
	return out
}

// cookieAccountCookies 返回某站点全部账号的 Cookie（取消收藏回原平台时逐个尝试）。
func (s *favoriteService) cookieAccountCookies(ctx context.Context, site string) []string {
	accounts := s.listCookieAccounts(ctx, site)
	out := make([]string, 0, len(accounts))
	for _, account := range accounts {
		out = append(out, account.Cookie)
	}
	return out
}

// SaveCookieAccount 保存/更新一个收藏登录账号（同值去重；新保存的账号成为主账号）。
// 同时把 cookie 写入统一凭证层，供插件/播放器等共享；主账号标记只留在收藏模型。
func (s *favoriteService) SaveCookieAccount(ctx context.Context, site, label, cookie, source string) (FavoriteCookieAccount, error) {
	cookie = normalizeCookie(cookie)
	if cookie == "" {
		return FavoriteCookieAccount{}, errors.New("cookie 不能为空")
	}
	if s.settings == nil {
		return FavoriteCookieAccount{}, errors.New("设置存储不可用")
	}
	label = strings.TrimSpace(label)
	accounts, err := s.loadCookieAccounts(ctx)
	if err != nil {
		return FavoriteCookieAccount{}, err
	}
	var stored *FavoriteCookieAccount
	for i := range accounts {
		if accounts[i].Cookie == cookie {
			if label != "" {
				accounts[i].Label = label
			}
			accounts[i].Source = source
			// 重新保存同一 Cookie 时重查一次昵称/头像（之前可能因网络失败没查到）。
			accounts[i].ProfileChecked = false
			stored = &accounts[i]
			break
		}
	}
	if stored == nil {
		accounts = append(accounts, FavoriteCookieAccount{
			Site:   site,
			ID:     cookieAccountID(cookie),
			Label:  label,
			Cookie: cookie,
			Source: source,
		})
		stored = &accounts[len(accounts)-1]
	}
	for i := range accounts {
		accounts[i].Primary = accounts[i].ID == stored.ID
	}
	s.enrichCookieAccountProfile(ctx, site, stored)
	if err := s.saveCookieAccounts(ctx, accounts); err != nil {
		return FavoriteCookieAccount{}, err
	}
	// 共享凭证：写统一凭证层的 cookie 字段（供评论插件/播放器/收藏同步共用）。
	if s.creds != nil {
		_ = s.creds.SetField(ctx, site, "cookie", cookie)
	}
	return *stored, nil
}

// DeleteCookieAccount 删除指定收藏账号；主账号顺延到下一个账号。
// 只操作收藏模型与该账号名下收藏数据，不回写统一凭证层的主账号语义（统一层已无 primary）。
func (s *favoriteService) DeleteCookieAccount(ctx context.Context, site, accountID string) error {
	accountID = strings.TrimSpace(accountID)
	if accountID == "" {
		return errors.New("cookie 账号不存在")
	}
	if s.settings == nil {
		return nil
	}
	accounts, err := s.loadCookieAccounts(ctx)
	if err != nil {
		return err
	}
	kept := make([]FavoriteCookieAccount, 0, len(accounts))
	removed := FavoriteCookieAccount{}
	for _, account := range accounts {
		if account.Site == site && account.ID == accountID && removed.Cookie == "" {
			removed = account
			continue
		}
		kept = append(kept, account)
	}
	if removed.Cookie == "" {
		return errors.New("cookie 账号不存在")
	}
	// 主账号只在同站点内顺延；其它站点账号的 primary 标记保持原样。
	for i := range kept {
		if kept[i].Site == site {
			kept[i].Primary = false
		}
	}
	for i := range kept {
		if kept[i].Site == site {
			kept[i].Primary = true
			break
		}
	}
	if err := s.saveCookieAccounts(ctx, kept); err != nil {
		return err
	}
	// 清理该账号名下的收藏数据（范围与专属条目）。
	if _, err := s.DeleteAccountData(ctx, site, removed.ID); err != nil {
		return fmt.Errorf("账号已删除，但清理收藏数据失败: %w", err)
	}
	return nil
}

// LogoutCookieAccounts 退出某站点全部收藏登录账号，并清掉各自名下的收藏数据。
// 同时清空统一凭证层该站点的 cookie 字段（共享凭证随显式退出一并失效）。
func (s *favoriteService) LogoutCookieAccounts(ctx context.Context, site string) error {
	if s.settings == nil {
		return nil
	}
	accounts := s.listCookieAccounts(ctx, site)
	accountIDs := make([]string, 0, len(accounts))
	for _, account := range accounts {
		if account.ID != "" {
			accountIDs = append(accountIDs, account.ID)
		}
	}
	if err := s.saveCookieAccounts(ctx, nil); err != nil {
		return err
	}
	if s.creds != nil {
		_ = s.creds.SetField(ctx, site, "cookie", "")
	}
	for _, accountID := range accountIDs {
		if _, err := s.DeleteAccountData(ctx, site, accountID); err != nil {
			return err
		}
	}
	return nil
}

// GetCredentialView 收藏弹窗用的站点账号视图。
func (s *favoriteService) GetCredentialView(ctx context.Context, site string) (FavoriteCredentialView, error) {
	accounts := s.listCookieAccounts(ctx, site)
	fields := map[string]string{}
	cookie := ""
	if s.creds != nil {
		fields = s.creds.GetFields(ctx, site)
		cookie = s.creds.GetCookie(ctx, site)
	}
	if fields == nil {
		fields = map[string]string{}
	}
	return FavoriteCredentialView{
		Site:       site,
		Cookie:     cookie,
		Fields:     fields,
		Configured: cookie != "" || len(accounts) > 0,
		Accounts:   accounts,
	}, nil
}

// enrichCookieAccountProfile 用账号自己的 Cookie 补全昵称/头像；失败只记已查过，不阻塞凭证读写。
func (s *favoriteService) enrichCookieAccountProfile(ctx context.Context, site string, account *FavoriteCookieAccount) {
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

// WithSiteProfileResolver 接上昵称/头像补全（测试可替换）。
func (s *favoriteService) WithSiteProfileResolver(resolver SiteProfileResolver) *favoriteService {
	s.profileResolver = resolver
	return s
}
