package service

import (
	"context"
	"errors"
	"fmt"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
)

type credentialSettingsSyncSkipKey struct{}

// withCredentialSettingsSyncSkipped 在自动收池/补扫期间跳过「账号变更 → 回写插件设置」,
// 避免插件刚保存的新值被旧默认账号反向覆盖；调用方随后自己建立选择。
func withCredentialSettingsSyncSkipped(ctx context.Context) context.Context {
	return context.WithValue(ctx, credentialSettingsSyncSkipKey{}, true)
}

func credentialSettingsSyncSkipped(ctx context.Context) bool {
	return ctx != nil && ctx.Value(credentialSettingsSyncSkipKey{}) != nil
}

// PluginCredentialSites 返回宿主为插件推导/兼容 / 显式声明的全部站点身份：
// 显式 credentialSites 优先（用于只取部分域名，如多基础设施域名插件只把主服务作为凭证站点）；
// 否则 network.hosts 归一 + credentialSiteFrom 设置项 URL。
func (s *pluginService) PluginCredentialSites(ctx context.Context, pluginID string) ([]string, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return nil, err
	}
	return s.pluginCredentialSites(ctx, meta), nil
}

func (s *pluginService) pluginCredentialSites(ctx context.Context, meta plugin.Meta) []string {
	out := make([]string, 0, 2)
	seen := map[string]bool{}
	add := func(site string) {
		site = strings.TrimSpace(site)
		if site == "" || seen[site] {
			return
		}
		seen[site] = true
		out = append(out, site)
	}
	// 显式声明优先：network.hosts 现在同时承担「真实出网主机」的展示/审计职责，
	// 多域名插件（Cloudflare 边缘、CDN 等）不能把每个基础设施域名都当成用户凭证站点。
	explicit := make([]string, 0, len(meta.CredentialSites))
	for _, raw := range meta.CredentialSites {
		explicit = append(explicit, canonicalCredentialSite(raw))
	}
	if len(explicit) > 0 {
		for _, site := range explicit {
			add(site)
		}
		return out
	}
	if meta.Network != nil {
		for _, host := range meta.Network.Hosts {
			add(credentialSiteFromHostPattern(host))
		}
	}
	if key := strings.TrimSpace(meta.CredentialSiteFrom); key != "" {
		raw, ok := s.PluginSetting(ctx, meta.ID, key)
		if !ok || strings.TrimSpace(raw) == "" {
			raw = pluginSchemaDefaultSetting(meta, key)
		}
		add(credentialSiteFromURL(raw))
	}
	return out
}

// pluginSchemaDefaultSetting 读 schema 字段声明的默认值（设置尚未落盘时用作
// credentialSiteFrom 的兜底来源）。只处理会出现在 URL 设置里的基本标量。
func pluginSchemaDefaultSetting(meta plugin.Meta, key string) string {
	if meta.Settings == nil {
		return ""
	}
	for _, group := range meta.Settings.Groups {
		for _, field := range group.Fields {
			if strings.TrimSpace(field.Key) != key || field.Default == nil {
				continue
			}
			switch value := field.Default.(type) {
			case string:
				return strings.TrimSpace(value)
			case float64:
				return fmt.Sprintf("%v", value)
			case bool:
				return fmt.Sprintf("%t", value)
			default:
				return strings.TrimSpace(fmt.Sprint(value))
			}
		}
	}
	return ""
}

func pluginCredentialSiteAllowed(sites []string, requested string) (string, bool) {
	requested = strings.TrimSpace(requested)
	if requested == "" {
		return "", false
	}
	candidates := []string{canonicalCredentialSite(requested)}
	if strings.Contains(requested, "://") {
		resolved := credentialSiteFromURL(requested)
		candidates = append([]string{resolved, credentialSiteFromHostPattern(resolved)}, candidates...)
	} else {
		// 兼容插件传完整主机（如 api.deepl.com）：仍可匹配 network.hosts 推导出的注册域站点。
		candidates = append(candidates, credentialSiteFromHostPattern(requested))
	}
	for _, candidate := range candidates {
		if candidate == "" {
			continue
		}
		for _, site := range sites {
			if site == candidate {
				return candidate, true
			}
		}
	}
	return "", false
}

func (s *pluginService) pluginCredentialSite(ctx context.Context, meta plugin.Meta, requested string) (string, error) {
	site, ok := pluginCredentialSiteAllowed(s.pluginCredentialSites(ctx, meta), requested)
	if !ok {
		return "", ErrPluginCredentialSiteUndeclared
	}
	return site, nil
}

// pluginSecretBinding 把一个 schema 里的敏感设置字段映射到它所属的凭证站点。
type pluginSecretBinding struct {
	Key  string
	Site string
}

// pluginSecretBindings 找出 schema 中 secret:true / password 字段对应的站点（不含 credential 字段：
// 那类字段本来就不落插件设置）。站点优先取字段自身 site；否则单站点插件直接使用唯一站点；
// 多站点且字段未指定 site 时跳过（不猜测，避免把 A 站点的 Key 存到 B 站点）。
func (s *pluginService) pluginSecretBindings(ctx context.Context, meta plugin.Meta) []pluginSecretBinding {
	if meta.Settings == nil {
		return nil
	}
	sites := s.pluginCredentialSites(ctx, meta)
	if len(sites) == 0 {
		return nil
	}
	out := make([]pluginSecretBinding, 0, 2)
	seen := map[string]bool{}
	for _, group := range meta.Settings.Groups {
		for _, field := range group.Fields {
			key := strings.TrimSpace(field.Key)
			if key == "" || field.Type == "credential" {
				continue
			}
			if !field.Secret && field.Type != "password" {
				continue
			}
			site := ""
			if strings.TrimSpace(field.Site) != "" {
				if resolved, ok := pluginCredentialSiteAllowed(sites, field.Site); ok {
					site = resolved
				}
			}
			if site == "" && len(sites) == 1 {
				site = sites[0]
			}
			if site == "" || seen[key] {
				continue
			}
			seen[key] = true
			out = append(out, pluginSecretBinding{Key: key, Site: site})
		}
	}
	return out
}

func (s *pluginService) pluginAccountLabel(meta plugin.Meta) string {
	name := strings.TrimSpace(meta.Name)
	if name == "" {
		name = meta.ID
	}
	return name
}

// readPluginRawSettings 读插件当前落盘的原始设置（不掩码，不触发任何写/同步）。
func (s *pluginService) readPluginRawSettings(ctx context.Context, id string) map[string]string {
	if s.isExternal(id) {
		return s.host.readSettingsFile(id)
	}
	if s.settings == nil {
		return map[string]string{}
	}
	rows, err := s.settings.GetByPrefix(ctx, settingsPrefix(id))
	if err != nil {
		return map[string]string{}
	}
	out := make(map[string]string, len(rows))
	for _, row := range rows {
		out[strings.TrimPrefix(row.Key, settingsPrefix(id))] = row.Value
	}
	return out
}

// writePluginRawSettings 直接写插件设置，不走 PutSettings，避免「账号变更 → 回写」再次触发自动收池。
func (s *pluginService) writePluginRawSettings(ctx context.Context, id string, updates map[string]string) error {
	if len(updates) == 0 {
		return nil
	}
	if s.isExternal(id) {
		current := s.host.readSettingsFile(id)
		merged := make(map[string]string, len(current)+len(updates))
		for k, v := range current {
			merged[k] = v
		}
		for k, v := range updates {
			merged[k] = v
		}
		if _, err := s.host.PutSettings(ctx, id, merged); err == nil {
			return nil
		} else if writeErr := s.host.writeSettingsFile(id, merged); writeErr != nil {
			return errors.Join(err, writeErr)
		}
		return nil
	}
	if s.settings == nil {
		return nil
	}
	for key, value := range updates {
		if err := s.settings.Set(ctx, settingsPrefix(id)+key, value); err != nil {
			return err
		}
	}
	return nil
}

// ReconcilePluginCredentials 扫描所有已启用、已授权 credentials 的插件，把其 schema 敏感设置值
// 自动补进站点账号池（插件启动/启用、打开凭证库时调用；幂等）。
func (s *pluginService) ReconcilePluginCredentials(ctx context.Context) {
	for _, item := range s.registry.Catalog() {
		if !item.Enabled {
			continue
		}
		s.reconcilePluginCredentialSettings(ctx, item.Meta)
	}
}

// PutSettings 保存后调用：把插件 schema 里敏感字段的当前值收进站点账号池，并把插件选择切到对应账号。
func (s *pluginService) reconcilePluginCredentialSettings(ctx context.Context, meta plugin.Meta) {
	// 自动收池/反向同步要求插件显式声明 credentials 权限（外部插件还要已授权）；
	// 仅内置插件的旧 API 兼容路径不受此限制。
	if !plugin.DeclaresPermission(meta, plugin.PermissionCredentials) || s.requireCredentialAccess(ctx, meta) != nil {
		return
	}
	bindings := s.pluginSecretBindings(ctx, meta)
	if len(bindings) == 0 {
		return
	}
	creds := s.siteCredentials()
	if creds == nil {
		return
	}
	raw := s.readPluginRawSettings(ctx, meta.ID)
	bySite := map[string]map[string]string{}
	clearedBySite := map[string][]string{}
	for _, binding := range bindings {
		value := normalizeCredentialValue(binding.Key, raw[binding.Key])
		if IsMaskedPluginValue(value) {
			continue
		}
		if value == "" {
			clearedBySite[binding.Site] = append(clearedBySite[binding.Site], binding.Key)
			continue
		}
		if bySite[binding.Site] == nil {
			bySite[binding.Site] = map[string]string{}
		}
		bySite[binding.Site][binding.Key] = value
	}
	selection := s.pluginCredentialSelection(ctx, meta.ID)
	selectionChanged := false
	rctx := withCredentialSettingsSyncSkipped(ctx)
	for site, fields := range bySite {
		account, err := creds.SaveAccountFields(rctx, site, s.pluginAccountLabel(meta), "plugin:"+meta.ID, fields, false)
		if err != nil {
			continue
		}
		if selection[site] != account.ID {
			selection[site] = account.ID
			selectionChanged = true
		}
	}
	for site, keys := range clearedBySite {
		// 只清该插件当前选择（或来源就是该插件）的账号里的字段，不动别的插件/收藏账号。
		for _, account := range creds.ListAccounts(ctx, site) {
			selected := selection[site] != "" && account.ID == selection[site]
			owned := account.Source == "plugin:"+meta.ID
			if !selected && !owned {
				continue
			}
			updates := make(map[string]string, len(keys))
			for _, key := range keys {
				updates[key] = ""
			}
			_, _ = creds.UpdateAccountFields(rctx, site, account.ID, updates)
			if selected && selection[site] != "" {
				// 字段清空后账号可能被删除：随后由 PluginCredentials 的账号不存在兜底；选择先删掉。
				delete(selection, site)
				selectionChanged = true
			}
			break
		}
	}
	if selectionChanged {
		_ = s.savePluginCredentialSelection(ctx, meta.ID, selection)
	}
}

// SyncPluginSettingsFromSiteCredentials 凭证库账号新增/修改/切换默认账号后，按每个插件的
// 当前选择（没选则用站点默认账号）把映射字段回写到该插件的 secret 设置字段。
// 只影响该站点有映射字段的插件；插件单独选过别的账号时不会被默认账号覆盖。
func (s *pluginService) SyncPluginSettingsFromSiteCredentials(ctx context.Context, site string) {
	if credentialSettingsSyncSkipped(ctx) {
		return
	}
	site = canonicalCredentialSite(site)
	if site == "" {
		return
	}
	creds := s.siteCredentials()
	if creds == nil {
		return
	}
	accounts := creds.ListAccounts(ctx, site)
	byID := make(map[string]FavoriteCookieAccount, len(accounts))
	for _, account := range accounts {
		byID[account.ID] = account
	}
	for _, item := range s.registry.Catalog() {
		if !item.Enabled {
			continue
		}
		meta := item.Meta
		if !plugin.DeclaresPermission(meta, plugin.PermissionCredentials) || s.requireCredentialAccess(ctx, meta) != nil {
			continue
		}
		bindings := s.pluginSecretBindings(ctx, meta)
		if len(bindings) == 0 {
			continue
		}
		relevant := make([]pluginSecretBinding, 0, len(bindings))
		for _, binding := range bindings {
			if binding.Site == site {
				relevant = append(relevant, binding)
			}
		}
		if len(relevant) == 0 {
			continue
		}
		effectiveFields := map[string]string{}
		selection := s.pluginCredentialSelection(ctx, meta.ID)
		if account, ok := byID[selection[site]]; ok {
			effectiveFields = accountFieldsMap(account)
		} else if selection[site] != pluginCredentialSelectionNone && len(accounts) > 0 {
			effectiveFields = accountFieldsMap(accounts[0])
		}
		raw := s.readPluginRawSettings(ctx, meta.ID)
		updates := map[string]string{}
		for _, binding := range relevant {
			value := effectiveFields[binding.Key]
			if normalizeCredentialValue(binding.Key, raw[binding.Key]) == value {
				continue
			}
			updates[binding.Key] = value
		}
		_ = s.writePluginRawSettings(ctx, meta.ID, updates)
	}
}
