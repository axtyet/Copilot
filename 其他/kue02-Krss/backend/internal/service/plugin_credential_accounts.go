package service

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
)

const pluginCredentialSelectionKeyPrefix = "credential.plugin_selection."

// pluginCredentialSelectionNone 标记「该插件明确清除了该站点凭证，不要回退站点默认账号」。
// 账号 ID 由 ck_/fa_ 前缀哈希生成，不会与这个内部哨兵值冲突。
const pluginCredentialSelectionNone = "__none__"

// requireCredentialAccess 插件使用站点凭证库的能力门：
//   - 内置插件随宿主分发，视为已获全部能力；
//   - 外部插件必须先在 manifest.permissions 申请 credentials，并在 plugin_grants 里被用户授权。
func (s *pluginService) requireCredentialAccess(ctx context.Context, meta plugin.Meta) error {
	if meta.Builtin {
		return nil
	}
	if !plugin.DeclaresPermission(meta, plugin.PermissionCredentials) {
		return ErrPluginCredentialPermissionUndeclared
	}
	if s.grants != nil && !permissionsSatisfiedBy(s.effectivePermissions(ctx, meta), []string{plugin.PermissionCredentials}) {
		return fmt.Errorf("%w: %s", ErrPluginCapabilityNotGranted, plugin.PermissionCredentials)
	}
	return nil
}

// PluginCredentialAccessGranted 判断某插件当前是否可用站点凭证库（供内嵌登录验证等宿主内部路径复用）。
func (s *pluginService) PluginCredentialAccessGranted(ctx context.Context, pluginID string) error {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return err
	}
	return s.requireCredentialAccess(ctx, meta)
}

// pluginCredentialSelection 读取某插件按站点记住的账号选择（site → accountID）。
func (s *pluginService) pluginCredentialSelection(ctx context.Context, pluginID string) map[string]string {
	out := map[string]string{}
	if s.settings == nil {
		return out
	}
	setting, err := s.settings.Get(ctx, pluginCredentialSelectionKeyPrefix+pluginID)
	if err != nil || setting == nil || strings.TrimSpace(setting.Value) == "" {
		return out
	}
	if err := json.Unmarshal([]byte(setting.Value), &out); err != nil || out == nil {
		return map[string]string{}
	}
	normalized := make(map[string]string, len(out))
	for site, accountID := range out {
		site = canonicalCredentialSite(site)
		accountID = strings.TrimSpace(accountID)
		if site != "" && accountID != "" {
			normalized[site] = accountID
		}
	}
	return normalized
}

func (s *pluginService) savePluginCredentialSelection(ctx context.Context, pluginID string, selection map[string]string) error {
	if s.settings == nil {
		return ErrPluginCredentialStoreUnavailable
	}
	clean := make(map[string]string, len(selection))
	for site, accountID := range selection {
		site = canonicalCredentialSite(site)
		accountID = strings.TrimSpace(accountID)
		if site != "" && accountID != "" {
			clean[site] = accountID
		}
	}
	key := pluginCredentialSelectionKeyPrefix + pluginID
	if len(clean) == 0 {
		return s.settings.Delete(ctx, key)
	}
	data, err := json.Marshal(clean)
	if err != nil {
		return err
	}
	return s.settings.Set(ctx, key, string(data))
}

// PluginCredentialAccounts 返回插件声明站点的已保存账号（不含 cookie）与当前选择。
func (s *pluginService) PluginCredentialAccounts(ctx context.Context, pluginID string) (map[string][]CredentialLibraryAccount, map[string]string, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return nil, nil, err
	}
	if err := s.requireCredentialAccess(ctx, meta); err != nil {
		return nil, nil, err
	}
	creds := s.siteCredentials()
	accountsBySite := map[string][]CredentialLibraryAccount{}
	selectionOut := map[string]string{}
	selection := s.pluginCredentialSelection(ctx, pluginID)
	for _, site := range s.pluginCredentialSites(ctx, meta) {
		site = canonicalCredentialSite(site)
		if site == "" {
			continue
		}
		items := []CredentialLibraryAccount{}
		if creds != nil {
			for _, account := range creds.ListAccounts(ctx, site) {
				items = append(items, credentialLibraryAccount(account))
				if selection[site] == account.ID {
					selectionOut[site] = account.ID
				}
			}
		}
		if selection[site] == pluginCredentialSelectionNone {
			selectionOut[site] = pluginCredentialSelectionNone
		}
		accountsBySite[site] = items
	}
	return accountsBySite, selectionOut, nil
}

// SetPluginCredentialAccount 为插件某站点选择要使用的已保存账号；accountID 为空 = 用站点默认账号。
// 只保存选择，不改共享凭证库里的默认账号。
func (s *pluginService) SetPluginCredentialAccount(ctx context.Context, pluginID, site, accountID string) (map[string]map[string]string, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return nil, err
	}
	if err := s.requireCredentialAccess(ctx, meta); err != nil {
		return nil, err
	}
	site, err = s.pluginCredentialSite(ctx, meta, site)
	if err != nil {
		return nil, err
	}
	accountID = strings.TrimSpace(accountID)
	creds := s.siteCredentials()
	if creds == nil {
		return nil, ErrPluginCredentialStoreUnavailable
	}
	selection := s.pluginCredentialSelection(ctx, pluginID)
	if accountID == "" {
		delete(selection, site)
	} else {
		found := false
		for _, account := range creds.ListAccounts(ctx, site) {
			if account.ID == accountID {
				found = true
				break
			}
		}
		if !found {
			return nil, ErrPluginCredentialAccountNotFound
		}
		selection[site] = accountID
	}
	if err := s.savePluginCredentialSelection(ctx, pluginID, selection); err != nil {
		return nil, err
	}
	// 切换选择后，把该插件设置里的敏感字段回写成所选账号的对应字段（只影响这个插件）。
	s.SyncPluginSettingsFromSiteCredentials(ctx, site)
	return s.siteCredentialValues(ctx, meta)
}

// applyPluginSelection 按插件选择的账号覆盖站点字段里的 cookie；账号被删时静默退回默认账号。
func applyPluginSelection(ctx context.Context, fields map[string]string, site, accountID string, creds SiteCredentialService) map[string]string {
	if fields == nil {
		fields = map[string]string{}
	}
	accountID = strings.TrimSpace(accountID)
	if accountID == "" || creds == nil {
		return fields
	}
	for _, account := range creds.ListAccounts(ctx, site) {
		if account.ID == accountID {
			accountFields := accountFieldsMap(account)
			for k, v := range accountFields {
				fields[k] = v
			}
			// 所选账号没有 Cookie 时不能继续沿用默认账号的 Cookie。
			if _, ok := accountFields["cookie"]; !ok {
				delete(fields, "cookie")
			}
			return fields
		}
	}
	return fields
}
