package service

import (
	"context"
	"fmt"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/pkg/logger"
)

// 搜索扩展点宿主侧（search.provider）。
//
// 宿主 FTS5 本地搜索之外，插件可以补充结果 / 建议。这里聚合各已启用且已授权插件来源的命中；
// 单个插件失败 / 超时 / panic 只跳过它并 warn，不影响本地搜索（降级不报错）。

// pluginSearchProviderTimeout 单个插件搜索调用预算（与正文装饰的 300ms 不同：搜索可能要出网）。
const pluginSearchProviderTimeout = 3 * time.Second

// SearchProviders 已启用且已获 search.provider 授权的搜索来源。
func (s *pluginService) SearchProviders(ctx context.Context) []plugin.SearchProviderEntry {
	out := make([]plugin.SearchProviderEntry, 0)
	for _, entry := range s.registry.SearchProviders() {
		if !s.registry.Enabled(entry.PluginID) {
			continue
		}
		meta, ok := s.registry.Meta(entry.PluginID)
		if !ok {
			continue
		}
		if !permissionAllowed(s.effectivePermissions(ctx, meta), plugin.PermissionSearchProvider) {
			continue
		}
		out = append(out, entry)
	}
	return out
}

// SearchQuery 聚合各插件来源的补充命中；失败 / 超时 / panic 的插件只跳过。
func (s *pluginService) SearchQuery(ctx context.Context, query string) ([]plugin.SearchHit, error) {
	entries := s.SearchProviders(ctx)
	out := make([]plugin.SearchHit, 0)
	for _, entry := range entries {
		provider, info, ok := s.registry.LookupSearchProvider(entry.PluginID, entry.Info.ID)
		if !ok {
			continue
		}
		providerCtx, cancel := context.WithTimeout(ctx, pluginSearchProviderTimeout)
		hits, err := callSearchProviderSafe(providerCtx, provider, query)
		cancel()
		if err != nil {
			logger.Warn("plugin search provider failed",
				"module", "plugin", "action", "search", "resource", "search-provider",
				"result", "skipped", "plugin_id", entry.PluginID, "error", err)
			continue
		}
		for _, hit := range hits {
			if hit.SourceLabel == "" {
				hit.SourceLabel = info.Label
			}
			out = append(out, hit)
		}
	}
	return out, nil
}

// callSearchProviderSafe 调插件搜索来源并隔离 panic（内置插件 panic 不能拖垮本地搜索）。
func callSearchProviderSafe(ctx context.Context, provider plugin.SearchProvider, query string) (hits []plugin.SearchHit, err error) {
	defer func() {
		if r := recover(); r != nil {
			hits = nil
			err = fmt.Errorf("plugin search provider panic: %v", r)
		}
	}()
	return provider.Search(ctx, query)
}
