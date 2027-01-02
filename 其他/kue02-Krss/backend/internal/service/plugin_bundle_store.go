package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"sort"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
)

// 插件包的持久化集合模型：安装记录（清单快照 + 来源）与来源解耦，
// 已装记录在来源失效/移除后仍保留；不再有内置默认包与首启自动安装。
const (
	// installedBundlesSettingKey 已安装插件包记录列表（JSON 数组）的 settings 键。
	installedBundlesSettingKey = "market.installed_bundles"
	// legacyDefaultBundleID 旧版本内置默认包的稳定 id（builtin: 命名空间），仅用于升级兼容清理。
	legacyDefaultBundleID = "builtin:starter"
	// legacyDefaultBundleHandledKey 旧版本「默认包已处理」设置键，升级时一并清除。
	legacyDefaultBundleHandledKey = "plugin.default_bundle.handled"
)

// installedBundleRecord 一条本地插件包安装记录：展示快照 + 来源 + 成员清单快照。
type installedBundleRecord struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
	Author      string `json:"author,omitempty"`
	Icon        string `json:"icon,omitempty"`
	Homepage    string `json:"homepage,omitempty"`
	Tier        string `json:"tier,omitempty"`
	Source      string `json:"source,omitempty"`
	// BundleID 清单自报的原始包 id（命名空间化前），审核匹配与记录回溯用。
	BundleID    string         `json:"bundleId,omitempty"`
	Members     []BundleMember `json:"members"`
	InstalledAt string         `json:"installedAt,omitempty"`
}

// BundleMemberFailure 卸载插件包时单个成员插件卸载失败的原因（不阻断其它成员）。
type BundleMemberFailure struct {
	ID    string `json:"id"`
	Name  string `json:"name,omitempty"`
	Error string `json:"error"`
}

// BundleRemoveResult 移除已安装插件包后的结果（仍保持已装状态的插件清单 + 成员卸载失败项）。
type BundleRemoveResult struct {
	Plugins []plugin.CatalogItem  `json:"plugins"`
	Failed  []BundleMemberFailure `json:"failed,omitempty"`
}

// copyBundleMembers 深拷贝成员切片，避免调用方改动共享快照。
func copyBundleMembers(members []BundleMember) []BundleMember {
	if len(members) == 0 {
		return []BundleMember{}
	}
	return append([]BundleMember(nil), members...)
}

// mergeBundleMembers 合并两份成员清单（primary 优先，按链接去重；保留 primary 顺序，再拼 extra 独有成员）。
func mergeBundleMembers(primary, extra []BundleMember) []BundleMember {
	out := make([]BundleMember, 0, len(primary)+len(extra))
	seen := make(map[string]bool, len(primary)+len(extra))
	for _, m := range append(copyBundleMembers(primary), copyBundleMembers(extra)...) {
		key := strings.TrimSpace(m.URL)
		if key == "" || seen[key] {
			continue
		}
		seen[key] = true
		out = append(out, m)
	}
	return out
}

func installedBundleRecordFromItem(item MarketItem, installedAt string) installedBundleRecord {
	if installedAt == "" {
		installedAt = time.Now().UTC().Format(time.RFC3339)
	}
	return installedBundleRecord{
		ID:          item.ID,
		BundleID:    item.BundleID,
		Name:        item.Name,
		Description: item.Description,
		Author:      item.Author,
		Icon:        item.Icon,
		Homepage:    item.Homepage,
		Tier:        item.Tier,
		Source:      item.Source,
		Members:     copyBundleMembers(item.Plugins),
		InstalledAt: installedAt,
	}
}

// applyBundleRecord 把安装记录合到来源条目上：标记已有本地记录，并用快照补齐成员（来源新增成员保留在前）。
func applyBundleRecord(item *MarketItem, rec installedBundleRecord) {
	item.Plugins = mergeBundleMembers(item.Plugins, rec.Members)
	item.BundleInstalled = true
	if item.Imported && item.Source != "" {
		item.SourceRemovable = true
	}
}

// localBundleItem 来源失效/移除后仅剩本地快照的插件包条目：来源徽标「本地」，仍可在发现与已安装页查看管理。
func localBundleItem(rec installedBundleRecord, importedURLs map[string]bool) MarketItem {
	item := MarketItem{
		ID:              rec.ID,
		BundleID:        rec.BundleID,
		Kind:            "bundle",
		Name:            rec.Name,
		Description:     rec.Description,
		Author:          rec.Author,
		Icon:            rec.Icon,
		Homepage:        rec.Homepage,
		Tier:            "local",
		Plugins:         copyBundleMembers(rec.Members),
		Platforms:       map[string]MarketPlatform{},
		BundleInstalled: true,
	}
	if rec.Tier == "imported" && rec.Source != "" && importedURLs[rec.Source] {
		item.Source = rec.Source
		item.SourceRemovable = true
	}
	return item
}

// loadInstalledBundleRecords 读已安装插件包记录（不加锁，调用方保证串行或只读切片拷贝）。
func (s *pluginService) loadInstalledBundleRecords(ctx context.Context) []installedBundleRecord {
	if s.settings == nil {
		return nil
	}
	st, err := s.settings.Get(ctx, installedBundlesSettingKey)
	if err != nil || st == nil || strings.TrimSpace(st.Value) == "" {
		return nil
	}
	var records []installedBundleRecord
	if err := json.Unmarshal([]byte(st.Value), &records); err != nil {
		slog.Warn("plugin bundle: 已安装记录损坏，忽略", "err", err)
		return nil
	}
	out := make([]installedBundleRecord, 0, len(records))
	seen := make(map[string]bool, len(records))
	for _, rec := range records {
		rec.ID = strings.TrimSpace(rec.ID)
		if rec.ID == "" || seen[rec.ID] {
			continue
		}
		seen[rec.ID] = true
		rec.Members = copyBundleMembers(rec.Members)
		rec.Tier = strings.TrimSpace(rec.Tier)
		rec.Source = strings.TrimSpace(rec.Source)
		out = append(out, rec)
	}
	return out
}

func (s *pluginService) listInstalledBundleRecords(ctx context.Context) []installedBundleRecord {
	s.bundlesMu.Lock()
	defer s.bundlesMu.Unlock()
	return s.loadInstalledBundleRecords(ctx)
}

func (s *pluginService) saveInstalledBundleRecords(ctx context.Context, records []installedBundleRecord) error {
	if s.settings == nil {
		return fmt.Errorf("%w: 当前部署不支持保存已安装插件包", ErrPluginBundleUnavailable)
	}
	if records == nil {
		records = []installedBundleRecord{}
	}
	body, err := json.Marshal(records)
	if err != nil {
		return fmt.Errorf("%w: %v", ErrPluginBundleUnavailable, err)
	}
	if err := s.settings.Set(ctx, installedBundlesSettingKey, string(body)); err != nil {
		return fmt.Errorf("%w: 保存已安装插件包失败: %v", ErrPluginBundleUnavailable, err)
	}
	return nil
}

// updateInstalledBundleRecords 串行读改写已安装记录；fn 返回错误时不落盘。
func (s *pluginService) updateInstalledBundleRecords(ctx context.Context, fn func(records *[]installedBundleRecord) error) error {
	s.bundlesMu.Lock()
	defer s.bundlesMu.Unlock()
	records := s.loadInstalledBundleRecords(ctx)
	if records == nil {
		records = []installedBundleRecord{}
	}
	if err := fn(&records); err != nil {
		return err
	}
	return s.saveInstalledBundleRecords(ctx, records)
}

// cleanupLegacyDefaultBundle 升级兼容清理：移除旧版本内置默认包的安装记录（已装插件保留，不卸载），
// 并删除旧的「默认包已处理」设置键。幂等：没有记录 / 没有设置键时直接返回。不再自动安装任何包。
func (s *pluginService) cleanupLegacyDefaultBundle(ctx context.Context) {
	if s.settings == nil {
		return
	}
	// 幂等快速路径：既没有旧默认包记录、也没有旧处理标记时直接返回，
	// 避免每次打开插件页（Market）都无谓地写一遍设置表。
	hasLegacy := false
	for _, rec := range s.loadInstalledBundleRecords(ctx) {
		if rec.ID == legacyDefaultBundleID {
			hasLegacy = true
			break
		}
	}
	hasHandledKey := false
	if st, err := s.settings.Get(ctx, legacyDefaultBundleHandledKey); err == nil && st != nil {
		hasHandledKey = true
	}
	if !hasLegacy && !hasHandledKey {
		return
	}
	if hasLegacy {
		if err := s.updateInstalledBundleRecords(ctx, func(records *[]installedBundleRecord) error {
			kept := (*records)[:0]
			for _, rec := range *records {
				if rec.ID == legacyDefaultBundleID {
					continue
				}
				kept = append(kept, rec)
			}
			*records = kept
			return nil
		}); err != nil {
			slog.Warn("plugin bundle: 清理旧默认包记录失败", "err", err)
		}
	}
	if hasHandledKey {
		if err := s.settings.Delete(ctx, legacyDefaultBundleHandledKey); err != nil {
			slog.Debug("plugin bundle: 旧默认包处理标记不存在或删除失败", "err", err)
		}
	}
}

func (s *pluginService) installedBundleURLSet(ctx context.Context) map[string]bool {
	urls := s.importedBundleURLs(ctx)
	out := make(map[string]bool, len(urls))
	for _, u := range urls {
		out[u] = true
	}
	return out
}

// findCommunityBundle 在 GitHub topic 社区发现结果里按稳定 id（owner/repo）找插件包；topic 关闭或失败返回 nil。
func (s *pluginService) findCommunityBundle(ctx context.Context, id string) *MarketItem {
	if topicURL := s.topicAPIURL(ctx); topicURL != "" {
		client := s.marketHTTPClient(ctx, 20*time.Second)
		base := strings.TrimRight(strings.TrimSpace(s.resolveRawBase()), "/")
		items, err := s.loadCommunityPlugins(ctx, client, topicURL, s.githubToken(ctx), base)
		if err != nil {
			slog.Warn("plugin bundle: 社区包解析失败", "id", id, "err", err)
			return nil
		}
		for i := range items {
			if items[i].Kind == "bundle" && items[i].ID == id {
				copy := items[i]
				return &copy
			}
		}
	}
	return nil
}

// AddInstalledBundle 把一个插件包加入「已安装」：只写本地安装记录与当前成员快照，不安装任何插件。
// 所有成员早已单独装齐但还没有记录时，「添加到已安装」走这里；安装全部 / 补装也会先调它。
func (s *pluginService) AddInstalledBundle(ctx context.Context, id string) (MarketItem, error) {
	id = strings.TrimSpace(id)
	if id == "" {
		return MarketItem{}, fmt.Errorf("%w: 缺少插件包 id", ErrPluginBundleInvalid)
	}
	items, err := s.Market(ctx)
	if err != nil {
		return MarketItem{}, err
	}
	var target *MarketItem
	for i := range items {
		if items[i].Kind == "bundle" && items[i].ID == id {
			copy := items[i]
			target = &copy
			break
		}
	}
	// 社区包只出现在搜索发现结果里，不在常规市场清单中；已安装后常规清单里是本地快照，
	// 补装时也要回社区源拿最新成员清单（拿不到才退回本地快照）。
	if target == nil || target.Tier == "local" {
		if community := s.findCommunityBundle(ctx, id); community != nil {
			if target != nil && target.BundleInstalled {
				applyBundleRecord(community, installedBundleRecord{
					ID: target.ID, Members: target.Plugins, Name: target.Name,
				})
				community.BundleInstalled = true
			}
			target = community
		}
	}
	if target == nil {
		return MarketItem{}, ErrPluginBundleNotFound
	}
	if target.Error != "" || len(target.Plugins) == 0 {
		return MarketItem{}, fmt.Errorf("%w: 插件包内容尚未加载，无法添加到已安装", ErrPluginBundleInvalid)
	}
	if err := s.updateInstalledBundleRecords(ctx, func(records *[]installedBundleRecord) error {
		for i := range *records {
			if (*records)[i].ID == id {
				merged := installedBundleRecordFromItem(*target, (*records)[i].InstalledAt)
				merged.Members = mergeBundleMembers(target.Plugins, (*records)[i].Members)
				(*records)[i] = merged
				return nil
			}
		}
		*records = append(*records, installedBundleRecordFromItem(*target, ""))
		return nil
	}); err != nil {
		return MarketItem{}, err
	}
	out := *target
	out.BundleInstalled = true
	return out, nil
}

// RemoveInstalledBundle 移除本地安装记录；uninstallMembers=true 时按现有卸载流程逐个卸载包内已装成员，
// 单成员失败不阻断其它成员，失败项保留为已装并返回原因。
func (s *pluginService) RemoveInstalledBundle(ctx context.Context, id string, uninstallMembers bool) (BundleRemoveResult, error) {
	id = strings.TrimSpace(id)
	if id == "" {
		return BundleRemoveResult{}, fmt.Errorf("%w: 缺少插件包 id", ErrPluginBundleInvalid)
	}
	// 卸载成员前尽力取一次合并后的成员清单（来源新增成员 + 本地快照），
	// 弹窗里按当前合并成员展示的计数才能和实际卸载一致；市场不可用时退回记录快照。
	uninstallMemberIDs := map[string]bool{}
	if uninstallMembers {
		if items, err := s.Market(ctx); err == nil {
			for i := range items {
				if items[i].Kind == "bundle" && items[i].ID == id {
					for _, member := range items[i].Plugins {
						if _, fragment, merr := memberFragmentID(member.URL); merr == nil {
							uninstallMemberIDs[fragment] = true
						}
					}
					break
				}
			}
		}
	}
	var removed installedBundleRecord
	found := false
	if err := s.updateInstalledBundleRecords(ctx, func(records *[]installedBundleRecord) error {
		for i := range *records {
			if (*records)[i].ID == id {
				removed = (*records)[i]
				found = true
				*records = append((*records)[:i], (*records)[i+1:]...)
				return nil
			}
		}
		return ErrPluginBundleRecordNotFound
	}); err != nil {
		return BundleRemoveResult{}, err
	}
	if !found {
		return BundleRemoveResult{}, ErrPluginBundleRecordNotFound
	}
	result := BundleRemoveResult{}
	if uninstallMembers {
		names := map[string]string{}
		installed := map[string]bool{}
		if catalog, err := s.Catalog(ctx); err == nil {
			for _, it := range catalog {
				// 只处理已装的外部（http / cli-json）插件；内置插件不可卸载，与弹窗计数口径一致。
				if it.Transport != plugin.TransportHTTP && it.Transport != plugin.TransportCLIJSON {
					continue
				}
				installed[it.ID] = true
				names[it.ID] = it.Name
			}
		}
		ids := make([]string, 0, len(uninstallMemberIDs)+len(removed.Members))
		seenID := map[string]bool{}
		for _, member := range removed.Members {
			if _, fragment, merr := memberFragmentID(member.URL); merr == nil {
				if !seenID[fragment] {
					seenID[fragment] = true
					ids = append(ids, fragment)
				}
			}
		}
		extraIDs := make([]string, 0, len(uninstallMemberIDs))
		for memberID := range uninstallMemberIDs {
			if !seenID[memberID] {
				extraIDs = append(extraIDs, memberID)
			}
		}
		sort.Strings(extraIDs)
		ids = append(ids, extraIDs...)
		for _, memberID := range ids {
			if !installed[memberID] {
				continue
			}
			if _, err := s.Uninstall(ctx, memberID); err != nil {
				if errors.Is(err, ErrPluginNotFound) {
					delete(installed, memberID)
					continue
				}
				name := names[memberID]
				if name == "" {
					name = memberID
				}
				result.Failed = append(result.Failed, BundleMemberFailure{
					ID:    memberID,
					Name:  name,
					Error: err.Error(),
				})
				continue
			}
			delete(installed, memberID)
		}
	}
	catalog, err := s.Catalog(ctx)
	if err != nil {
		return result, err
	}
	if catalog == nil {
		catalog = []plugin.CatalogItem{}
	}
	result.Plugins = catalog
	return result, nil
}
