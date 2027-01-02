package service

import (
	"context"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
)

// 插件令牌域站点凭证读写（K0 · F1 缺口补齐）：
//
//	GET /api/plugins/:id/host/credentials?site=<声明站点>
//	PUT /api/plugins/:id/host/credentials?site=<声明站点>  body: {"values": {field: value}}
//
// 复用既有站点凭证服务（site.<site>.credentials 规范键，跨插件共享），不另写存储；
// 门禁与前端登录态凭证接口一致：插件存在 + 已启用 + 声明并授予 credentials，且站点在
// manifest.credentialSites 声明内。未声明站点读写一律 ErrPluginCredentialSiteUndeclared（403）。

// hostCredentialGate 校验插件存在、已启用、具备 credentials 能力，并返回其 Meta。
func (s *pluginService) hostCredentialGate(ctx context.Context, pluginID string) (plugin.Meta, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return plugin.Meta{}, err
	}
	if !s.registry.Enabled(pluginID) {
		return plugin.Meta{}, ErrPluginDisabled
	}
	if err := s.requireCredentialAccess(ctx, meta); err != nil {
		return plugin.Meta{}, err
	}
	return meta, nil
}

// PluginHostCredentials 读取声明站点的凭证字段表；site 为空时返回全部声明站点。
// 未声明站点返回 ErrPluginCredentialSiteUndeclared（403）；已声明但未配置返回空 map。
func (s *pluginService) PluginHostCredentials(ctx context.Context, pluginID, site string) (map[string]string, error) {
	meta, err := s.hostCredentialGate(ctx, pluginID)
	if err != nil {
		return nil, err
	}
	all, err := s.PluginCredentials(ctx, pluginID)
	if err != nil {
		return nil, err
	}
	site = strings.TrimSpace(site)
	if site == "" {
		out := map[string]string{}
		for _, fields := range all {
			for k, v := range fields {
				out[k] = v
			}
		}
		return out, nil
	}
	resolved, ok := pluginCredentialSiteAllowed(s.pluginCredentialSites(ctx, meta), site)
	if !ok {
		return nil, ErrPluginCredentialSiteUndeclared
	}
	if fields := all[resolved]; fields != nil {
		return fields, nil
	}
	return map[string]string{}, nil
}

// PluginHostSaveCredentials 写入声明站点的凭证字段；空值字段由凭证层删除。
func (s *pluginService) PluginHostSaveCredentials(ctx context.Context, pluginID, site string, values map[string]string) error {
	meta, err := s.hostCredentialGate(ctx, pluginID)
	if err != nil {
		return err
	}
	site = strings.TrimSpace(site)
	if site == "" {
		return ErrInvalid
	}
	resolved, ok := pluginCredentialSiteAllowed(s.pluginCredentialSites(ctx, meta), site)
	if !ok {
		return ErrPluginCredentialSiteUndeclared
	}
	_, err = s.PutPluginCredentials(ctx, pluginID, resolved, values)
	return err
}

// PluginHostCredentialAccounts 列声明站点凭证库账号（只读元信息，不含字段明文；credentials 门禁）。
func (s *pluginService) PluginHostCredentialAccounts(ctx context.Context, pluginID, site string) ([]plugin.HostCredentialAccount, error) {
	meta, err := s.hostCredentialGate(ctx, pluginID)
	if err != nil {
		return nil, err
	}
	site = strings.TrimSpace(site)
	resolved, ok := pluginCredentialSiteAllowed(s.pluginCredentialSites(ctx, meta), site)
	if !ok {
		return nil, ErrPluginCredentialSiteUndeclared
	}
	creds := s.siteCredentials()
	if creds == nil {
		return []plugin.HostCredentialAccount{}, nil
	}
	accounts := creds.ListAccounts(ctx, resolved)
	out := make([]plugin.HostCredentialAccount, 0, len(accounts))
	for _, account := range accounts {
		out = append(out, plugin.HostCredentialAccount{
			ID:      account.ID,
			Name:    account.Name,
			Avatar:  account.Avatar,
			Primary: account.Primary,
		})
	}
	return out, nil
}

// PluginHostCredentialsForAccount 读指定账号凭证字段；accountID 为空 = 当前选中 / 默认账号。
// 账号不存在返回 ErrNotFound（404）；未声明站点 403。
func (s *pluginService) PluginHostCredentialsForAccount(ctx context.Context, pluginID, site, accountID string) (map[string]string, error) {
	meta, err := s.hostCredentialGate(ctx, pluginID)
	if err != nil {
		return nil, err
	}
	site = strings.TrimSpace(site)
	resolved, ok := pluginCredentialSiteAllowed(s.pluginCredentialSites(ctx, meta), site)
	if !ok {
		return nil, ErrPluginCredentialSiteUndeclared
	}
	creds := s.siteCredentials()
	if creds == nil {
		return map[string]string{}, nil
	}
	accountID = strings.TrimSpace(accountID)
	if accountID == "" {
		return s.PluginHostCredentials(ctx, pluginID, resolved)
	}
	for _, account := range creds.ListAccounts(ctx, resolved) {
		if account.ID != accountID {
			continue
		}
		return accountFieldsMap(account), nil
	}
	return nil, ErrNotFound
}

// PluginHostRSSHub 读宿主 RSSHub 实例配置（baseUrl / accessKey）。
// 门禁：credentials 已授权；或 favorites.sync 已授权且插件已声明 network。
func (s *pluginService) PluginHostRSSHub(ctx context.Context, pluginID string) (plugin.RSSHubConfig, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return plugin.RSSHubConfig{}, err
	}
	if !s.registry.Enabled(pluginID) {
		return plugin.RSSHubConfig{}, ErrPluginDisabled
	}
	effective := s.effectivePermissions(ctx, meta)
	hasCreds := permissionAllowed(effective, plugin.PermissionCredentials)
	hasSync := permissionAllowed(effective, plugin.PermissionFavoritesSync)
	granted := hasCreds || (hasSync && plugin.DeclaresPermission(meta, plugin.PermissionNetwork))
	if !granted {
		return plugin.RSSHubConfig{}, ErrPluginCapabilityNotGranted
	}
	out := plugin.RSSHubConfig{BaseURL: "https://rsshub.app"}
	if s.settings != nil {
		if v, ok := s.rsshubSetting(ctx, "plugin.rsshub.base_url"); ok {
			out.BaseURL = strings.TrimSpace(v)
		}
		if v, ok := s.rsshubSetting(ctx, "plugin.rsshub.access_key"); ok {
			out.AccessKey = strings.TrimSpace(v)
		}
	}
	return out, nil
}

// rsshubSetting 读 RSSHub 实例设置键；空串 / 缺失返回 ok=false。
func (s *pluginService) rsshubSetting(ctx context.Context, key string) (string, bool) {
	setting, err := s.settings.Get(ctx, key)
	if err != nil || setting == nil {
		return "", false
	}
	v := strings.TrimSpace(setting.Value)
	return v, v != ""
}
