package service

import (
	"context"
	"sort"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/pkg/logger"
)

// resolvedFeedBadge 是一枚由通用 FeedBadgeProvider 返回并校验通过的生效徽标。
type resolvedFeedBadge struct {
	Key         string
	Label       string
	Description string
	Revision    string
}

// resolveFeedBadges 询问已启用的通用 FeedBadgeProvider 插件，返回这条订阅命中的徽标（"<pluginId>:<badgeId>"）。
// 只接受插件在 manifest.badges 里声明过的 id；动态 label/description 可选，非空时覆盖 manifest 文案并限长；
// revision 是插件给的内容版本（限长）。返回顺序按插件 id、徽标 id 稳定排序。
// 单个插件出错只记日志并跳过，不影响主流程。
func (s *iconService) resolveFeedBadges(ctx context.Context, feed model.Feed) []resolvedFeedBadge {
	if s.plugins == nil || feed.ID == 0 {
		return nil
	}
	providers := s.plugins.FeedBadgeProviders()
	if len(providers) == 0 {
		return nil
	}
	hitsOut := make([]resolvedFeedBadge, 0)
	seen := make(map[string]struct{})
	for _, np := range providers {
		meta, ok := s.plugins.Meta(np.PluginID)
		if !ok || len(meta.Badges) == 0 {
			continue
		}
		declared := make(map[string]struct{}, len(meta.Badges))
		for _, spec := range meta.Badges {
			declared[spec.ID] = struct{}{}
		}
		pctx, cancel := context.WithTimeout(ctx, providerIconTimeout)
		hits, err := np.Provider.FeedBadges(pctx, feed.BadgeContext())
		cancel()
		if err != nil {
			logger.Debug("feed badge provider failed", "module", "service", "action", "fetch", "resource", "feed_badge", "plugin", np.PluginID, "feed_id", feed.ID, "error", err)
			continue
		}
		for _, hit := range hits {
			id := strings.TrimSpace(hit.ID)
			if _, ok := declared[id]; !ok {
				continue
			}
			key := np.PluginID + ":" + id
			if _, dup := seen[key]; dup {
				continue
			}
			label := strings.TrimSpace(hit.Label)
			description := strings.TrimSpace(hit.Description)
			revision := strings.TrimSpace(hit.Revision)
			if utf8.RuneCountInString(label) > maxPluginBadgeLabelRunes || utf8.RuneCountInString(description) > maxPluginBadgeDescriptionRunes || utf8.RuneCountInString(revision) > maxPluginBadgeRevisionRunes {
				logger.Debug("feed badge hit over limit; skipped", "module", "service", "action", "fetch", "resource", "feed_badge", "plugin", np.PluginID, "feed_id", feed.ID, "badge", key)
				continue
			}
			seen[key] = struct{}{}
			hitsOut = append(hitsOut, resolvedFeedBadge{Key: key, Label: label, Description: description, Revision: revision})
		}
	}
	sort.Slice(hitsOut, func(i, j int) bool { return hitsOut[i].Key < hitsOut[j].Key })
	return hitsOut
}

// updateFeedBadges 解析并持久化这条订阅的通用插件徽标键与动态徽标状态；只在结果变化时写库。
// 插件动态状态交给仓库层按 key 合并：宿主同步源维护的 "sync:<pluginId>" 记录在仓库内重读当前列后保留，
// 不被本次插件重算覆盖；旧插件键的清理与 changedAt 沿用/刷新判定也在仓库合并时完成。
func (s *iconService) updateFeedBadges(ctx context.Context, feed model.Feed) {
	if s.plugins == nil || s.feeds == nil || feed.ID == 0 {
		return
	}
	hasDeclared := false
	for _, np := range s.plugins.FeedBadgeProviders() {
		if meta, ok := s.plugins.Meta(np.PluginID); ok && len(meta.Badges) > 0 {
			hasDeclared = true
			break
		}
	}
	var hits []resolvedFeedBadge
	if hasDeclared {
		hits = s.resolveFeedBadges(ctx, feed)
	}
	keys := make([]string, 0, len(hits))
	pluginStates := make(map[string]model.FeedBadgeState, len(hits))
	for _, hit := range hits {
		// 防御性过滤：宿主同步源状态键由仓库/同步服务维护，插件结果不应写回。
		if strings.HasPrefix(hit.Key, "sync:") {
			continue
		}
		keys = append(keys, hit.Key)
		pluginStates[hit.Key] = model.FeedBadgeState{
			Label:       hit.Label,
			Description: hit.Description,
			Revision:    hit.Revision,
		}
	}

	if !equalStringSlices(keys, feed.PluginBadges) {
		if err := s.feeds.UpdatePluginBadges(ctx, feed.ID, keys); err != nil {
			logger.Warn("update feed plugin badges failed", "module", "service", "action", "update", "resource", "feed_badge", "feed_id", feed.ID, "error", err)
		}
	}

	now := time.Now().UTC().Format(time.RFC3339Nano)
	if _, _, err := s.feeds.MergePluginBadgeStates(ctx, feed.ID, pluginStates, now); err != nil {
		logger.Warn("merge feed badge states failed", "module", "service", "action", "update", "resource", "feed_badge", "feed_id", feed.ID, "error", err)
	}
}

func equalStringSlices(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
