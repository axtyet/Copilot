package service

import (
	"context"
	"fmt"
	"strings"
)

// 收藏模块对外的站点凭证库适配层。
//
// 账号列表、主账号标记、昵称头像、来源标签与共享 cookie 已统一收进站点凭证层
// （site_credential_accounts.go）；收藏侧保留这些方法名只是为了兼容旧接口与
// 现有调用方（收藏弹窗 / 收藏同步 / 站点凭证 handler），不再另存一份数据。

// SaveCookieAccount 保存/更新一个站点账号（同值去重；新保存的账号成为该站点默认账号）。
func (s *favoriteService) SaveCookieAccount(ctx context.Context, site, label, cookie, source string) (FavoriteCookieAccount, error) {
	if s.creds == nil {
		return FavoriteCookieAccount{}, fmt.Errorf("设置存储不可用")
	}
	return s.creds.SaveAccount(ctx, site, label, cookie, source)
}

// DeleteCookieAccount 删除指定站点账号（默认账号顺延、共享 cookie 联动），并清理名下收藏数据。
func (s *favoriteService) DeleteCookieAccount(ctx context.Context, site, accountID string) error {
	if s.creds == nil {
		return fmt.Errorf("cookie 账号不存在")
	}
	if err := s.creds.DeleteAccount(ctx, site, accountID); err != nil {
		return err
	}
	// 清理该账号名下的收藏数据（范围与专属条目）。
	if _, err := s.DeleteAccountData(ctx, site, accountID); err != nil {
		return fmt.Errorf("账号已删除，但清理收藏数据失败: %w", err)
	}
	return nil
}

// LogoutCookieAccounts 退出某站点全部登录账号（清空凭证库该站点账号与共享 cookie），
// 并清掉各自名下的收藏数据。
func (s *favoriteService) LogoutCookieAccounts(ctx context.Context, site string) error {
	if s.creds == nil {
		return nil
	}
	accounts := s.creds.ListAccounts(ctx, site)
	accountIDs := make([]string, 0, len(accounts))
	for _, account := range accounts {
		if account.ID != "" {
			accountIDs = append(accountIDs, account.ID)
		}
	}
	if err := s.creds.ClearAccounts(ctx, site); err != nil {
		return err
	}
	for _, accountID := range accountIDs {
		if _, err := s.DeleteAccountData(ctx, site, accountID); err != nil {
			return err
		}
	}
	return nil
}

// GetCredentialView 收藏弹窗用的站点账号视图（账号与字段都来自同一份站点凭证库）。
func (s *favoriteService) GetCredentialView(ctx context.Context, site string) (FavoriteCredentialView, error) {
	var accounts []FavoriteCookieAccount
	fields := map[string]string{}
	cookie := ""
	if s.creds != nil {
		accounts = s.creds.ListAccounts(ctx, site)
		fields = s.creds.GetFields(ctx, site)
		if fields == nil {
			fields = map[string]string{}
		}
		cookie = fields["cookie"]
	}
	return FavoriteCredentialView{
		Site:       site,
		Cookie:     cookie,
		Fields:     fields,
		Configured: cookie != "" || len(accounts) > 0,
		Accounts:   accounts,
	}, nil
}

// ListCredentialLibrary 设置 → 凭证库页的站点分组视图。
func (s *favoriteService) ListCredentialLibrary(ctx context.Context) (CredentialLibraryView, error) {
	if s.creds == nil {
		return CredentialLibraryView{Sites: []CredentialLibrarySite{}}, nil
	}
	return s.creds.ListCredentialLibrary(ctx)
}

// SetPrimaryCredentialAccount 切换某站点的默认账号（共享 cookie 跟随切换）。
func (s *favoriteService) SetPrimaryCredentialAccount(ctx context.Context, site, accountID string) error {
	if s.creds == nil {
		return fmt.Errorf("设置存储不可用")
	}
	return s.creds.SetPrimaryAccount(ctx, site, strings.TrimSpace(accountID))
}

// UpdateSiteCredentialAccountFields 凭证库页按字段替换/清除：非空覆盖，空值清除，清空最后一个字段删除账号。
func (s *favoriteService) UpdateSiteCredentialAccountFields(ctx context.Context, site, accountID string, values map[string]string) (FavoriteCookieAccount, error) {
	if s.creds == nil {
		return FavoriteCookieAccount{}, fmt.Errorf("设置存储不可用")
	}
	return s.creds.UpdateAccountFields(ctx, site, strings.TrimSpace(accountID), values)
}

// SaveCredentialFields 按通用凭证字段表保存/更新一个站点账号（新保存的账号设为默认）。
// 过滤掉空白字段后若没有任何非空字段，等价退出该站点账号（清空账号与共享 cookie）。
// source 可空，用于标注账号来源插件。
func (s *favoriteService) SaveCredentialFields(ctx context.Context, site, label, source string, fields map[string]string) (FavoriteCookieAccount, error) {
	if s.creds == nil {
		return FavoriteCookieAccount{}, fmt.Errorf("设置存储不可用")
	}
	clean := normalizeCredentialFields(fields)
	if len(clean) == 0 {
		if err := s.creds.ClearAccounts(ctx, site); err != nil {
			return FavoriteCookieAccount{}, err
		}
		return FavoriteCookieAccount{}, nil
	}
	return s.creds.SaveAccountFields(ctx, site, strings.TrimSpace(label), source, clean, true)
}

// WithSiteProfileResolver 接上昵称/头像补全（收藏侧测试/启动装配入口，实际补全在凭证层）。
func (s *favoriteService) WithSiteProfileResolver(resolver SiteProfileResolver) *favoriteService {
	s.profileResolver = resolver
	if setter, ok := s.creds.(interface{ SetProfileResolver(SiteProfileResolver) }); ok {
		setter.SetProfileResolver(resolver)
	}
	return s
}
