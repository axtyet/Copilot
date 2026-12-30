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
