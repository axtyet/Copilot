package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
)

// 收藏链路里对「插件来源」的分流（与内置 cookie 来源同一份仓储）。
//
// 桥接未装配（pluginExtBridge() == nil）时本文件全部落空：行为与既有版本零变化。
// 插件来源在仓储 source 列值 = `<pluginId>.<sourceId>`（见 plugin_favorite_source.go）。

// pluginExtFavoriteSources 桥接当前可用的插件收藏来源（未装配返回空）。
func (s *favoriteService) pluginExtFavoriteSources(ctx context.Context) []plugin.FavoriteSourceEntry {
	bridge := pluginExtBridge()
	if bridge == nil {
		return nil
	}
	return bridge.FavoriteSources(ctx)
}

// pluginExtEntry 按仓储 source 列值取插件来源条目（未装配 / 未注册返回 ok=false）。
func pluginExtEntry(ctx context.Context, sourceKey string) (plugin.FavoriteSourceEntry, bool) {
	bridge := pluginExtBridge()
	if bridge == nil {
		return plugin.FavoriteSourceEntry{}, false
	}
	for _, entry := range bridge.FavoriteSources(ctx) {
		if pluginFavoriteSourceKey(entry.PluginID, entry.Desc.ID) == sourceKey {
			return entry, true
		}
	}
	return plugin.FavoriteSourceEntry{}, false
}

// pluginExtStatus 追加插件来源的状态行（未装配 / 无插件来源时为空）。
// 账号集合 = 凭证库账号（desc.CredentialSite）+ 已存公开账号；状态来自同步落盘的收藏状态。
// 来源按 descriptor.Order 升序（数值小的靠前）。
func (s *favoriteService) pluginExtStatus(ctx context.Context, counts map[string]int64, accountCounts map[string]int64) []FavoriteSourceStatus {
	bridge := pluginExtBridge()
	if bridge == nil {
		return nil
	}
	entries := bridge.FavoriteSources(ctx)
	sort.SliceStable(entries, func(i, j int) bool {
		if entries[i].Desc.Order != entries[j].Desc.Order {
			return entries[i].Desc.Order < entries[j].Desc.Order
		}
		return entries[i].Desc.ID < entries[j].Desc.ID
	})
	out := make([]FavoriteSourceStatus, 0, len(entries))
	for _, entry := range entries {
		sourceKey := pluginFavoriteSourceKey(entry.PluginID, entry.Desc.ID)
		state := s.getSyncState(ctx, sourceKey)
		accounts := s.pluginExtAccounts(ctx, entry)
		cookieCount, publicCount := 0, 0
		for _, account := range accounts {
			switch account.Kind {
			case "public":
				publicCount++
			default:
				cookieCount++
			}
		}
		out = append(out, FavoriteSourceStatus{
			Source:           sourceKey,
			PluginID:         entry.PluginID,
			SourceID:         entry.Desc.ID,
			Name:             entry.Desc.Label,
			Configured:       len(accounts) > 0,
			Count:            counts[sourceKey],
			LastSyncAt:       state.LastSyncAt,
			LastError:        state.LastError,
			SupportsPublic:   entry.Desc.SupportsPublicAccounts,
			CookieCount:      cookieCount,
			PublicCount:      publicCount,
			CookieHint:       entry.Desc.CookieHint,
			CredentialSite:   entry.Desc.CredentialSite,
			LoginSite:        entry.Desc.LoginSite,
			CredentialInputs: entry.Desc.CredentialInputs,
			CooldownUntil:    state.CooldownUntil,
			Accounts:         accounts,
		})
	}
	return out
}

// pluginExtAccounts 组装一个插件来源下的账号视图（凭证库账号 + 公开账号）。
func (s *favoriteService) pluginExtAccounts(ctx context.Context, entry plugin.FavoriteSourceEntry) []FavoriteAccountInfo {
	sourceKey := pluginFavoriteSourceKey(entry.PluginID, entry.Desc.ID)
	accounts := make([]FavoriteAccountInfo, 0)
	if site := entry.Desc.CredentialSite; site != "" {
		for _, account := range s.creds.ListAccounts(ctx, site) {
			if account.ID == "" {
				continue
			}
			accounts = append(accounts, FavoriteAccountInfo{
				ID:      account.ID,
				Name:    account.Name,
				Avatar:  account.Avatar,
				Kind:    "cookie",
				Primary: account.Primary,
			})
		}
	}
	publicAccounts, _ := s.loadPublicAccounts(ctx)
	for _, account := range publicAccounts {
		if account.Source != sourceKey || account.ID == "" {
			continue
		}
		name := account.Name
		if name == "" {
			name = account.Label
		}
		if name == "" {
			name = account.Input
		}
		accounts = append(accounts, FavoriteAccountInfo{
			ID:     account.ID,
			Name:   name,
			Avatar: account.Avatar,
			Kind:   "public",
		})
	}
	return accounts
}

// pluginAccountPull 一次账号拉取的落库结果（保留条目、截断标记、按范围拆分的保留条目）。
type pluginAccountPull struct {
	accountKey string
	keep       []string
	truncated  bool
	scopeKeep  map[string][]string
}

// syncPluginSource 同步一个插件来源：按账号（凭证库 / 公开主页）分页拉全量 → 入库 → 写账号关联 → 清理本次未返回的旧条目。
// 支持范围分页（desc.SupportsScopes）的来源先列范围再逐范围首面；否则平铺翻页。
// 结构化收藏错误（*plugin.FavoriteError）写入来源状态：风控 / 限流按 RetryAfterSeconds 落冷却截止。
// 任一账号失败、或本轮被截断（Truncated）时不做缺失清理，避免误清。
func (s *favoriteService) syncPluginSource(ctx context.Context, sourceKey string) FavoriteSyncResult {
	result := FavoriteSyncResult{Source: sourceKey}
	bridge := pluginExtBridge()
	if bridge == nil {
		result.Error = "插件收藏扩展未装配"
		return result
	}
	entry, ok := pluginExtEntry(ctx, sourceKey)
	if !ok {
		result.Error = "插件收藏来源未注册"
		return result
	}
	mu := s.sourceSyncMutex(sourceKey)
	mu.Lock()
	defer mu.Unlock()

	state := s.getSyncState(ctx, sourceKey)
	if state.CooldownUntil != nil && state.CooldownUntil.After(s.now()) {
		result.Error = state.LastError
		result.Truncated = true
		return result
	}

	credAccounts := make([]FavoriteCookieAccount, 0)
	if site := entry.Desc.CredentialSite; site != "" {
		credAccounts = s.creds.ListAccounts(ctx, site)
	}
	publicAccounts, _ := s.loadPublicAccounts(ctx)
	publicForSource := make([]FavoritePublicAccount, 0, len(publicAccounts))
	for _, account := range publicAccounts {
		if account.Source == sourceKey {
			publicForSource = append(publicForSource, account)
		}
	}
	// 无账号来源（既未声明凭证站点、也没有公开主页）：单次隐式拉取，账号 ID 留空。
	implicit := len(credAccounts) == 0 && len(publicForSource) == 0

	pulls := make([]pluginAccountPull, 0, len(credAccounts)+len(publicForSource)+1)
	allSucceeded := true
	var errs []string
	var firstErr *plugin.FavoriteError
	fail := func(accountKey string, err error) {
		allSucceeded = false
		errs = append(errs, err.Error())
		if firstErr == nil {
			firstErr = classifyFavoritePullError(err)
		}
	}

	for _, account := range credAccounts {
		pull, err := s.pullPluginAccount(ctx, bridge, sourceKey, entry.Desc, account.ID, "")
		if err != nil {
			fail(account.ID, err)
			continue
		}
		pulls = append(pulls, pull)
	}
	for _, account := range publicForSource {
		// 公开账号先刷新昵称 / 头像（插件 Refresh 并回写 favorites.public_accounts）。
		refreshed := s.refreshPublicAccountProfile(ctx, account)
		pull, err := s.pullPluginPublicAccount(ctx, bridge, sourceKey, refreshed)
		if err != nil {
			fail(account.ID, err)
			continue
		}
		pulls = append(pulls, pull)
	}
	if implicit {
		pull, err := s.pullPluginAccount(ctx, bridge, sourceKey, entry.Desc, "", "")
		if err != nil {
			fail("", err)
		} else {
			pulls = append(pulls, pull)
		}
	}

	if !allSucceeded {
		result.Error = joinPluginErrors(errs)
		savePluginSyncError(ctx, s, sourceKey, result.Error, firstErr)
		return result
	}

	itemAccounts := make(map[string][]string)
	syncedKeys := make([]string, 0, len(pulls))
	truncated := false
	for _, pull := range pulls {
		if pull.truncated {
			truncated = true
		}
		if pull.accountKey == "" {
			continue
		}
		syncedKeys = append(syncedKeys, pull.accountKey)
		for _, id := range pull.keep {
			itemAccounts[id] = append(itemAccounts[id], pull.accountKey)
		}
	}

	added, updated, total := 0, 0, 0
	for _, pull := range pulls {
		added += len(pull.keep)
		total += len(pull.keep)
	}

	// 截断或任一账号未成功：保留旧条目，不做缺失清理。清理基于上一轮的旧关联，先清后重建关联。
	if truncated {
		result.Truncated = true
	} else {
		removed := int64(0)
		for _, pull := range pulls {
			if pull.accountKey == "" {
				// 无账号隐式来源：按整来源清理本轮未返回的旧条目。
				if r, err := s.repo.DeleteMissing(ctx, sourceKey, pull.keep); err == nil {
					removed += r
				}
				continue
			}
			if len(pull.scopeKeep) > 0 {
				for scopeKey, keep := range pull.scopeKeep {
					if r, err := s.repo.DeleteMissingInScope(ctx, sourceKey, pull.accountKey, scopeKey, keep); err == nil {
						removed += r
					}
				}
			} else {
				if r, err := s.repo.DeleteMissingForAccount(ctx, sourceKey, pull.accountKey, pull.keep); err == nil {
					removed += r
				}
			}
		}
		result.Removed = int(removed)
	}

	// 重建账号关联（复用 SyncAccountLinks：先清本账号旧关联，再按本轮到的条目重建）。
	if len(syncedKeys) > 0 {
		_ = s.repo.SyncAccountLinks(ctx, sourceKey, syncedKeys, itemAccounts)
	}

	result.Added, result.Updated, result.Total = added, updated, total
	state.LastError = ""
	state.LastSyncAt = ptrTime(s.now())
	s.saveSyncState(ctx, sourceKey, state)
	return result
}

// pullPluginAccount 拉一个凭证库账号的收藏（范围分支 / 平铺分支），返回落库结果。
func (s *favoriteService) pullPluginAccount(ctx context.Context, bridge PluginExtensionBridge, sourceKey string, desc plugin.FavoriteSourceDescriptor, accountID, scopeMeta string) (pluginAccountPull, error) {
	pull := pluginAccountPull{accountKey: accountID, scopeKeep: map[string][]string{}}
	if desc.SupportsScopes {
		scopes, err := bridge.FavoriteScopes(ctx, sourceKey, accountID)
		if err != nil && !errors.Is(err, ErrPluginCapabilityUnknown) {
			return pull, err
		}
		for _, scope := range scopes.Scopes {
			scopeKey := strings.TrimSpace(scope.ScopeKey)
			if scopeKey == "" {
				continue
			}
			// 首轮：范围列表落 favorite_scopes，只拉第一面（不翻页；续拉走 LoadMoreScope）。
			s.persistPluginScope(ctx, sourceKey, accountID, scope)
			page, err := bridge.FavoriteScopePage(ctx, sourceKey, accountID, scopeKey, scope.NextCursor, scope.Meta)
			if err != nil {
				return pull, err
			}
			keep := s.upsertPluginItems(ctx, sourceKey, page.Items, scopeKey)
			pull.keep = append(pull.keep, keep...)
			pull.scopeKeep[scopeKey] = keep
			_ = s.repo.AddScopeLinks(ctx, sourceKey, scopeKey, keep)
			s.applyScopePageResult(ctx, sourceKey, accountID, scopeKey, page)
		}
		return pull, nil
	}
	keep, truncated, err := s.pullPluginFlat(ctx, bridge, sourceKey, accountID, scopeMeta)
	if err != nil {
		return pull, err
	}
	pull.keep = keep
	pull.truncated = truncated
	return pull, nil
}

// persistPluginScope 把插件范围描述落 favorite_scopes（首面同步 / 续拉前重建）。
func (s *favoriteService) persistPluginScope(ctx context.Context, sourceKey, accountID string, desc plugin.FavoriteScopeDesc) model.FavoriteScope {
	scope := model.FavoriteScope{
		ScopeKey:   desc.ScopeKey,
		Source:     sourceKey,
		AccountKey: accountID,
		Kind:       desc.Kind,
		Folder:     desc.Folder,
		Title:      desc.Title,
		Total:      desc.Total,
		NextCursor: desc.NextCursor,
		HasMore:    desc.HasMore,
		Meta:       desc.Meta,
	}
	saved, err := s.repo.UpsertScope(ctx, scope)
	if err != nil {
		return scope
	}
	return saved
}

// applyScopePageResult 把首面结果回写范围进度（总数 / 游标 / 标题 / 文件夹 / 元数据 / 已加载数）。
func (s *favoriteService) applyScopePageResult(ctx context.Context, sourceKey, accountID, scopeKey string, page plugin.FavoriteScopePage) {
	scopes, err := s.repo.ListScopes(ctx, sourceKey, accountID)
	if err != nil {
		return
	}
	var target model.FavoriteScope
	found := false
	for _, sc := range scopes {
		if sc.ScopeKey == scopeKey {
			target = sc
			found = true
			break
		}
	}
	if !found {
		return
	}
	if page.Total > 0 {
		target.Total = page.Total
	}
	if strings.TrimSpace(page.Folder) != "" {
		target.Folder = page.Folder
	}
	if strings.TrimSpace(page.Title) != "" {
		target.Title = page.Title
	}
	if strings.TrimSpace(page.Meta) != "" {
		target.Meta = page.Meta
	}
	target.HasMore = page.HasMore
	if strings.TrimSpace(page.NextCursor) != "" {
		target.NextCursor = page.NextCursor
	}
	target.Loaded = len(page.Items)
	_, _ = s.repo.UpsertScope(ctx, target)
}

// pullPluginFlat 平铺翻页拉取（游标循环直到 Done；页数上限保护防无限循环）。
// 返回保留条目 ID 与截断标记。
func (s *favoriteService) pullPluginFlat(ctx context.Context, bridge PluginExtensionBridge, sourceKey, accountID, scopeMeta string) ([]string, bool, error) {
	const maxPages = 200
	keepIDs := make([]string, 0)
	truncated := false
	cursor := ""
	for page := 0; page < maxPages; page++ {
		list, err := bridge.FavoritePullAccount(ctx, sourceKey, accountID, cursor)
		if err != nil {
			return keepIDs, false, err
		}
		keep := s.upsertPluginItems(ctx, sourceKey, list.Items, "")
		keepIDs = append(keepIDs, keep...)
		if list.Truncated {
			truncated = true
		}
		if list.Done || list.NextCursor == "" {
			break
		}
		cursor = list.NextCursor
	}
	return keepIDs, truncated, nil
}

// upsertPluginItems 把插件条目投影入库，返回本批条目 ID；scopeKey 非空时写到对应范围。
func (s *favoriteService) upsertPluginItems(ctx context.Context, sourceKey string, items []plugin.FavoriteItem, scopeKey string) []string {
	if len(items) == 0 {
		return nil
	}
	existing, err := s.repo.ListSavedAt(ctx, sourceKey)
	if err != nil {
		existing = map[string]time.Time{}
	}
	now := s.now().UTC()
	fallbackSeq := 0
	models := make([]model.Favorite, 0, len(items))
	keep := make([]string, 0, len(items))
	for _, item := range items {
		m := pluginFavoriteToModel(sourceKey, item)
		// 插件没给收藏时间时：已有条目保留原 saved_at；新条目按 sync 时间递减 1s 兜底，
		// 保持列表倒序稳定，绝不写入 0001-01-01。
		if m.SavedAt.IsZero() {
			if prev, ok := existing[item.ID]; ok && !prev.IsZero() {
				m.SavedAt = prev
			} else {
				m.SavedAt = now.Add(-time.Duration(fallbackSeq) * time.Second)
				fallbackSeq++
			}
		}
		existing[item.ID] = m.SavedAt
		if scopeKey != "" {
			m.ScopeKey = scopeKey
		}
		models = append(models, m)
		keep = append(keep, item.ID)
	}
	_ = s.repo.UpsertMany(ctx, models)
	return keep
}

// pullPluginPublicAccount 经公开主页 provider 拉取某公开账号条目。
func (s *favoriteService) pullPluginPublicAccount(ctx context.Context, bridge PluginExtensionBridge, sourceKey string, account FavoritePublicAccount) (pluginAccountPull, error) {
	pull := pluginAccountPull{accountKey: account.ID}
	spec := plugin.FavoritePublicAccountSpec{
		ID: account.ID, Source: account.Source, Input: account.Input, Label: account.Label,
		Name: account.Name, Avatar: account.Avatar, UID: account.UID, Routes: account.Routes,
	}
	list, err := bridge.FetchPublicAccount(ctx, sourceKey, spec)
	if err != nil {
		return pull, err
	}
	keep := s.upsertPluginItems(ctx, sourceKey, list.Items, "")
	pull.keep = keep
	pull.truncated = list.Truncated
	return pull, nil
}

// syncPluginAccount 单账号刷新一个插件来源：凭证库账号或公开主页账号都支持。
// 公开账号先刷新昵称 / 头像再拉条目；不做跨账号清理，只清本账号名下缺失项。
func (s *favoriteService) syncPluginAccount(ctx context.Context, sourceKey, accountID string) FavoriteSyncResult {
	result := FavoriteSyncResult{Source: sourceKey}
	bridge := pluginExtBridge()
	if bridge == nil {
		result.Error = "插件收藏扩展未装配"
		return result
	}
	entry, ok := pluginExtEntry(ctx, sourceKey)
	if !ok {
		result.Error = "插件收藏来源未注册"
		return result
	}
	mu := s.sourceSyncMutex(sourceKey)
	mu.Lock()
	defer mu.Unlock()

	if accountID == "" {
		result.Error = "账号不存在"
		return result
	}
	state := s.getSyncState(ctx, sourceKey)
	if state.CooldownUntil != nil && state.CooldownUntil.After(s.now()) {
		result.Error = state.LastError
		result.Truncated = true
		return result
	}

	// 公开账号：先刷新资料，再走 FetchPublicAccount。
	if public := s.findPublicAccount(ctx, sourceKey, accountID); public != nil {
		refreshed := s.refreshPublicAccountProfile(ctx, *public)
		pull, err := s.pullPluginPublicAccount(ctx, bridge, sourceKey, refreshed)
		if err != nil {
			result.Error = err.Error()
			savePluginSyncError(ctx, s, sourceKey, result.Error, classifyFavoritePullError(err))
			return result
		}
		s.cleanupSingleAccount(ctx, sourceKey, pull)
		s.applySingleAccountLinks(ctx, sourceKey, pull)
		result.Added, result.Total = len(pull.keep), len(pull.keep)
		return result
	}

	pull, err := s.pullPluginAccount(ctx, bridge, sourceKey, entry.Desc, accountID, "")
	if err != nil {
		result.Error = err.Error()
		savePluginSyncError(ctx, s, sourceKey, result.Error, classifyFavoritePullError(err))
		return result
	}
	s.cleanupSingleAccount(ctx, sourceKey, pull)
	s.applySingleAccountLinks(ctx, sourceKey, pull)
	result.Added, result.Total = len(pull.keep), len(pull.keep)
	return result
}

// findPublicAccount 在已存公开账号里按来源 + ID 定位。
func (s *favoriteService) findPublicAccount(ctx context.Context, sourceKey, accountID string) *FavoritePublicAccount {
	accounts, _ := s.loadPublicAccounts(ctx)
	for i := range accounts {
		if accounts[i].Source == sourceKey && accounts[i].ID == accountID {
			return &accounts[i]
		}
	}
	return nil
}

// applySingleAccountLinks 写单账号关联（保留条目归属到该账号）。
func (s *favoriteService) applySingleAccountLinks(ctx context.Context, sourceKey string, pull pluginAccountPull) {
	if pull.accountKey == "" || len(pull.keep) == 0 {
		return
	}
	itemAccounts := make(map[string][]string, len(pull.keep))
	for _, id := range pull.keep {
		itemAccounts[id] = []string{pull.accountKey}
	}
	_ = s.repo.SyncAccountLinks(ctx, sourceKey, []string{pull.accountKey}, itemAccounts)
}

// cleanupSingleAccount 单账号缺失清理：范围来源按 scope 清，平铺来源按账号清。
func (s *favoriteService) cleanupSingleAccount(ctx context.Context, sourceKey string, pull pluginAccountPull) {
	if pull.accountKey == "" || pull.truncated {
		return
	}
	if len(pull.scopeKeep) > 0 {
		for scopeKey, keep := range pull.scopeKeep {
			_, _ = s.repo.DeleteMissingInScope(ctx, sourceKey, pull.accountKey, scopeKey, keep)
		}
		return
	}
	_, _ = s.repo.DeleteMissingForAccount(ctx, sourceKey, pull.accountKey, pull.keep)
}

// loadMorePluginScope 插件来源续拉某范围下一页：派发 scope_page，更新进度与范围游标。
func (s *favoriteService) loadMorePluginScope(ctx context.Context, scope model.FavoriteScope) (FavoriteScopeLoadResult, error) {
	bridge := pluginExtBridge()
	if bridge == nil {
		return FavoriteScopeLoadResult{}, ErrPluginFavoriteSourceUnavailable
	}
	now := s.now()
	page, err := bridge.FavoriteScopePage(ctx, scope.Source, scope.AccountKey, scope.ScopeKey, scope.NextCursor, scope.Meta)
	if err != nil {
		scope.LastError = err.Error()
		scope.UpdatedAt = now
		if saved, e := s.repo.UpsertScope(ctx, scope); e == nil {
			scope = saved
		}
		return FavoriteScopeLoadResult{}, err
	}
	keep := s.upsertPluginItems(ctx, scope.Source, page.Items, scope.ScopeKey)
	_ = s.repo.AddScopeLinks(ctx, scope.Source, scope.ScopeKey, keep)
	fresh := len(page.Items)
	scope.Loaded += fresh
	if scope.Total > 0 && scope.Loaded > scope.Total {
		scope.Loaded = scope.Total
	}
	scope.HasMore = page.HasMore
	if strings.TrimSpace(page.NextCursor) != "" {
		scope.NextCursor = page.NextCursor
	}
	if page.Total > 0 {
		scope.Total = page.Total
	}
	if strings.TrimSpace(page.Folder) != "" {
		scope.Folder = page.Folder
	}
	if strings.TrimSpace(page.Title) != "" {
		scope.Title = page.Title
	}
	if strings.TrimSpace(page.Meta) != "" {
		scope.Meta = page.Meta
	}
	scope.LastError = ""
	scope.LoadedAt = &now
	scope.UpdatedAt = now
	saved, err := s.repo.UpsertScope(ctx, scope)
	if err != nil {
		return FavoriteScopeLoadResult{}, fmt.Errorf("保存分页进度失败: %w", err)
	}
	return FavoriteScopeLoadResult{Scope: favoriteScopeProgress(saved, nil), Added: fresh}, nil
}

// removePluginFavorite 经桥接取消插件来源收藏，成功后删本地记录。
func (s *favoriteService) removePluginFavorite(ctx context.Context, fav model.Favorite) error {
	bridge := pluginExtBridge()
	if bridge == nil {
		return ErrPluginFavoriteSourceUnavailable
	}
	ref := plugin.FavoriteRef{
		SourceID: fav.Source,
		ItemID:   fav.SourceItemID,
		URL:      fav.URL,
		Meta:     fav.SourceMeta,
	}
	if err := bridge.FavoriteRemove(ctx, fav.Source, ref); err != nil {
		return err
	}
	return s.repo.Delete(ctx, fav.ID)
}

// savePluginSyncError 把同步失败文案落盘到来源状态；风控 / 限流错误带冷却截止。
func savePluginSyncError(ctx context.Context, s *favoriteService, sourceKey, message string, ferr *plugin.FavoriteError) {
	state := s.getSyncState(ctx, sourceKey)
	state.LastError = message
	state.CooldownUntil = nil
	if ferr != nil && ferr.RetryAfterSeconds > 0 &&
		(ferr.Code == plugin.FavoriteErrorRiskControl || ferr.Code == plugin.FavoriteErrorRateLimited) {
		until := s.now().Add(time.Duration(ferr.RetryAfterSeconds) * time.Second)
		state.CooldownUntil = &until
	}
	s.saveSyncState(ctx, sourceKey, state)
}

// classifyFavoritePullError 从调用错误里还原结构化收藏错误（无结构化错误返回 nil）。
func classifyFavoritePullError(err error) *plugin.FavoriteError {
	var fe *plugin.FavoriteError
	if errors.As(err, &fe) {
		return fe
	}
	return nil
}

func joinPluginErrors(errs []string) string {
	out := ""
	for i, e := range errs {
		if i > 0 {
			out += "；"
		}
		out += e
	}
	return out
}

// pluginFavoriteToModel 把 SDK 收藏条目投影成仓储模型。
func pluginFavoriteToModel(sourceKey string, item plugin.FavoriteItem) model.Favorite {
	kind := model.ClassifyFavoriteKind(sourceKey, item.URL, item.Title, item.Summary)
	if declared := strings.ToLower(strings.TrimSpace(item.Kind)); declared != "" && declared != "auto" && model.IsValidFavoriteKind(declared) {
		kind = declared
	}
	fav := model.Favorite{
		Source:       sourceKey,
		SourceItemID: item.ID,
		Title:        item.Title,
		URL:          item.URL,
		Author:       item.Author,
		AuthorURL:    item.AuthorURL,
		CoverURL:     item.ImageURL,
		Summary:      item.Summary,
		Content:      item.Content,
		Folder:       item.FeedTitle,
		SourceMeta:   item.Meta,
		Stats:        favoriteStatsJSON(item.Stats),
		Kind:         kind,
		KindSource:   model.FavoriteKindSourceAuto,
	}
	if item.PublishedAt != "" {
		if t, err := time.Parse(time.RFC3339, item.PublishedAt); err == nil && !t.IsZero() {
			t = t.UTC()
			fav.PublishedAt = &t
		}
	}
	if item.SavedAt != "" {
		if t, err := time.Parse(time.RFC3339, item.SavedAt); err == nil && !t.IsZero() {
			fav.SavedAt = t.UTC()
		}
	}
	return fav
}

// favoriteStatsJSON 序列化插件返回的统计计数；nil / 空结构返回空串（仓储层保留旧值）。
func favoriteStatsJSON(stats *plugin.FavoriteStats) string {
	if stats == nil {
		return ""
	}
	raw, err := json.Marshal(stats)
	if err != nil {
		return ""
	}
	out := string(raw)
	if out == "{}" {
		return ""
	}
	return out
}

func ptrTime(t time.Time) *time.Time { return &t }
