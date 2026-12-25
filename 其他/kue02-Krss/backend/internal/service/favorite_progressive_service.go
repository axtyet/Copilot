package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"krss/backend/internal/model"
)

var (
	// ErrFavoriteCooldown 平台风控后的冷却期内不允许继续同步 / 拉下一页。
	ErrFavoriteCooldown = errors.New("收藏同步冷却中")
	// ErrFavoriteScopeNotFound 分页抓取范围不存在（可能已被清理或账号被删除）。
	ErrFavoriteScopeNotFound = errors.New("收藏夹范围不存在")
)

type favoriteScopeAccess interface {
	List(ctx context.Context) (FavoriteScopeList, error)
	FetchPage(ctx context.Context, scope model.FavoriteScope) (FavoriteScopePage, error)
}

type cookieScopeAccess struct {
	adapter favoriteProgressiveAdapter
	client  *http.Client
	cookie  string
}

func (c cookieScopeAccess) List(ctx context.Context) (FavoriteScopeList, error) {
	return c.adapter.ListFavoriteScopes(ctx, c.client, c.cookie)
}

func (c cookieScopeAccess) FetchPage(ctx context.Context, scope model.FavoriteScope) (FavoriteScopePage, error) {
	return c.adapter.FetchFavoriteScopePage(ctx, c.client, c.cookie, scope)
}

type progressiveRun struct {
	s           *favoriteService
	source      string
	now         time.Time
	existing    map[string]time.Time
	urlToID     map[string]string
	added       int
	updated     int
	fallbackSeq int
}

type progressiveAccountOutcome struct {
	Listed         bool
	Fetched        int
	Incomplete     bool
	Warnings       []string
	Removed        int
	FirstPageError error
}

func favoriteScopeKey(accountKey, kind, externalKey string) string {
	externalKey = strings.TrimSpace(externalKey)
	if externalKey == "" {
		externalKey = kind
	}
	return accountKey + "|" + kind + "|" + externalKey
}

func favoriteScopePageSize(kind string) int {
	if kind == model.FavoriteScopeKindBilibiliSeason {
		return bilibiliSeasonScopePageSize
	}
	return 20
}

func firstScopeCursor(kind string) string {
	switch kind {
	case model.FavoriteScopeKindBilibiliFolder, model.FavoriteScopeKindBilibiliSeason, model.FavoriteScopeKindBilibiliPublic:
		return "1"
	case model.FavoriteScopeKindZhihuCollection:
		return "0"
	default:
		return ""
	}
}

func scopeCursorAfterCount(kind string, count, pageSize int) string {
	if count <= 0 || pageSize <= 0 {
		return firstScopeCursor(kind)
	}
	pages := (count + pageSize - 1) / pageSize
	switch kind {
	case model.FavoriteScopeKindBilibiliFolder, model.FavoriteScopeKindBilibiliSeason, model.FavoriteScopeKindBilibiliPublic:
		return strconv.Itoa(pages + 1)
	case model.FavoriteScopeKindZhihuCollection:
		return strconv.Itoa(pages * pageSize)
	default:
		return firstScopeCursor(kind)
	}
}

func (s *favoriteService) listScopeProgress(ctx context.Context, source, account string) ([]FavoriteScopeProgress, error) {
	scopes, err := s.repo.ListScopes(ctx, source, account)
	if err != nil {
		return nil, err
	}
	now := s.now()
	states := make(map[string]favoriteSyncState)
	cooldownFor := func(src string) *time.Time {
		state, ok := states[src]
		if !ok {
			state = s.getSyncState(ctx, src)
			states[src] = state
		}
		if state.CooldownUntil != nil && state.CooldownUntil.After(now) {
			until := *state.CooldownUntil
			return &until
		}
		return nil
	}
	// 账号（Cookie 或公开主页）被删除后，其名下的范围记录不能继续显示在收藏夹进度里。
	// 这里按当前仍存在的账号过滤，并清掉孤儿范围记录（已同步的收藏条目保留，不随记录一并删）。
	cookieLive := make(map[string]bool)
	cookieKnown := false
	if s.creds != nil {
		cookieKnown = true
		// 列表接口不带 source 时会一次查全部来源；这里始终按所有收藏来源汇总存活账号，
		// 并用「来源 + 账号」组合键，避免空 source 把所有 Cookie 范围误判成孤儿。
		for _, def := range favoriteSourceDefs {
			for _, account := range s.creds.GetCookieAccounts(ctx, def.ID) {
				cookieLive[def.ID+"\x00"+account.ID] = true
			}
		}
	}
	publicLive := make(map[string]bool)
	publicKnown := false
	if accounts, loadErr := s.loadPublicAccounts(ctx); loadErr == nil {
		publicKnown = true
		for _, account := range accounts {
			publicLive[account.Source+"\x00"+account.ID] = true
		}
	}
	result := make([]FavoriteScopeProgress, 0, len(scopes))
	staleIDs := make([]int64, 0)
	for _, scope := range scopes {
		if scope.AccountKey != account && account != "" {
			// 单账号刷新/查询时调用方已经限定了账号，不走孤儿判定。
		} else if isPublicProgressiveScopeKind(scope.Kind) {
			if publicKnown && !publicLive[scope.Source+"\x00"+scope.AccountKey] {
				staleIDs = append(staleIDs, scope.ID)
				continue
			}
		} else if cookieKnown && !cookieLive[scope.Source+"\x00"+scope.AccountKey] {
			staleIDs = append(staleIDs, scope.ID)
			continue
		}
		progress := favoriteScopeProgress(scope, cooldownFor(scope.Source))
		progress.LastError = sanitizeScopeError(progress.LastError)
		result = append(result, progress)
	}
	if len(staleIDs) > 0 {
		_ = s.repo.DeleteScopes(ctx, staleIDs)
	}
	return result, nil
}

func isPublicProgressiveScopeKind(kind string) bool {
	return kind == model.FavoriteScopeKindBilibiliPublic || kind == model.FavoriteScopeKindPublicFeed
}

func sanitizeScopeError(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if strings.Contains(raw, "10 分钟后再试") ||
		strings.Contains(raw, "已暂停请求") ||
		strings.Contains(raw, "平台风控冷却中") ||
		strings.Contains(raw, "风控冷却") {
		return ""
	}
	return raw
}

func favoriteScopeProgress(scope model.FavoriteScope, cooldown *time.Time) FavoriteScopeProgress {
	var updatedAt *time.Time
	if !scope.UpdatedAt.IsZero() {
		t := scope.UpdatedAt
		updatedAt = &t
	}
	return FavoriteScopeProgress{
		ID:            strconv.FormatInt(scope.ID, 10),
		Source:        scope.Source,
		Account:       scope.AccountKey,
		Kind:          scope.Kind,
		Folder:        scope.Folder,
		Title:         scope.Title,
		Loaded:        scope.Loaded,
		Total:         scope.Total,
		HasMore:       scope.HasMore,
		LastError:     scope.LastError,
		CooldownUntil: cooldown,
		UpdatedAt:     updatedAt,
	}
}

func remainingFromScopes(scopes []model.FavoriteScope) int {
	remaining := 0
	for _, scope := range scopes {
		if !scope.HasMore || scope.Total <= 0 || scope.Loaded >= scope.Total {
			continue
		}
		remaining += scope.Total - scope.Loaded
	}
	return remaining
}

func progressiveCooldownError(until time.Time, now time.Time) error {
	minutes := int(until.Sub(now).Minutes())
	if minutes < 1 {
		minutes = 1
	}
	return fmt.Errorf("%w：平台风控冷却中，约 %d 分钟后可重试", ErrFavoriteCooldown, minutes)
}

func (s *favoriteService) markRiskCooldown(ctx context.Context, source string, now time.Time) time.Time {
	state := s.getSyncState(ctx, source)
	until := now.Add(s.cooldownDuration)
	state.CooldownUntil = &until
	s.saveSyncState(ctx, source, state)
	return until
}

func (s *favoriteService) clearExpiredCooldown(ctx context.Context, source string) {
	state := s.getSyncState(ctx, source)
	if state.CooldownUntil == nil {
		return
	}
	if state.CooldownUntil.After(s.now()) {
		return
	}
	state.CooldownUntil = nil
	s.saveSyncState(ctx, source, state)
}

// syncAccountsProgressive 是 B站/知乎 的渐进式同步入口：
// 首次发现全部范围后先拉每个范围首页，剩余页交给后台补齐任务自动、限速、可断点续拉；
// 已经完整缓存的收藏夹后续同步只刷新首页，按新增/总数变化决定是否只重扫这个发生变化的收藏夹。
// 所有拉到的条目元数据、正文与范围进度都落库，后续同步直接复用本地缓存。
func (s *favoriteService) syncAccountsProgressive(ctx context.Context, source, targetAccountID string, cookieAccounts []SiteCookieAccount, publicForSource []FavoritePublicAccount, adapter favoriteProgressiveAdapter) FavoriteSyncResult {
	defer s.triggerAutoBackfill()
	result := FavoriteSyncResult{Source: source}
	state := s.getSyncState(ctx, source)
	persistState := targetAccountID == ""
	now := s.now()
	fail := func(err error) FavoriteSyncResult {
		result.Error = err.Error()
		if persistState {
			latest := s.getSyncState(ctx, source)
			latest.LastError = err.Error()
			latest.LastSyncAt = &now
			s.saveSyncState(ctx, source, latest)
		}
		return result
	}
	if len(cookieAccounts) == 0 && len(publicForSource) == 0 {
		return fail(fmt.Errorf("%w: 请先登录 / 配置 %s Cookie 或添加公开主页", ErrFavoriteLoginRequired, source))
	}
	if state.CooldownUntil != nil && state.CooldownUntil.After(now) {
		return fail(progressiveCooldownError(*state.CooldownUntil, now))
	}
	existing, err := s.repo.ListSavedAt(ctx, source)
	if err != nil {
		return fail(fmt.Errorf("读取本收藏失败: %w", err))
	}
	existingURLIndex, err := s.repo.ListURLIndex(ctx, source)
	if err != nil {
		return fail(fmt.Errorf("读取本收藏链接索引失败: %w", err))
	}
	urlToID := make(map[string]string, len(existingURLIndex))
	for rawURL, itemID := range existingURLIndex {
		urlToID[rawURL] = itemID
	}
	run := &progressiveRun{
		s:        s,
		source:   source,
		now:      now,
		existing: existing,
		urlToID:  urlToID,
	}
	warnings := make([]string, 0)
	successCount := 0
	removed := 0
	truncated := false
	fatalRisk := error(nil)

	// 整来源同步时记录待删除检查的公开账号（目标公开账号在单账号刷新时单独检查）。
	isPublicTarget := targetAccountID != "" && len(cookieAccounts) == 0 && len(publicForSource) > 0
	livePublic := map[string]bool{}
	if len(publicForSource) > 0 {
		accounts, loadErr := s.loadPublicAccounts(ctx)
		if loadErr != nil {
			return fail(fmt.Errorf("读取公开来源失败: %w", loadErr))
		}
		for _, account := range accounts {
			if account.Source == source {
				livePublic[account.ID] = true
			}
		}
		if isPublicTarget && !livePublic[targetAccountID] {
			result.Error = ErrFavoritePublicAccountNotFound.Error()
			return result
		}
	}

	for _, account := range cookieAccounts {
		label := favoriteAccountDisplayName(source, account)
		access := cookieScopeAccess{adapter: adapter, client: s.httpClient(ctx), cookie: account.Cookie}
		addedBefore, updatedBefore := run.added, run.updated
		outcome := s.syncAccountScopes(ctx, run, account.ID, access, now)
		warnings = append(warnings, outcome.Warnings...)
		removed += outcome.Removed
		if outcome.Incomplete {
			truncated = true
		}
		if outcome.FirstPageError != nil && errors.Is(outcome.FirstPageError, ErrFavoriteRiskControl) {
			fatalRisk = outcome.FirstPageError
			run.added, run.updated = addedBefore, updatedBefore
			break
		}
		if !outcome.Listed {
			if outcome.FirstPageError != nil {
				warnings = append(warnings, label+"："+outcome.FirstPageError.Error())
			}
			continue
		}
		successCount++
	}

	if fatalRisk == nil {
		for _, account := range publicForSource {
			label := strings.TrimSpace(account.Label)
			if label == "" {
				label = strings.TrimSpace(account.Input)
			}
			if label == "" {
				label = account.ID
			}
			addedBefore, updatedBefore := run.added, run.updated
			accountWarnings, ok, truncatedAccount, removedAccount, accountErr, riskErr := s.syncPublicAccountProgressive(ctx, run, source, account, now)
			warnings = append(warnings, accountWarnings...)
			removed += removedAccount
			if truncatedAccount {
				truncated = true
			}
			if riskErr != nil {
				fatalRisk = riskErr
				run.added, run.updated = addedBefore, updatedBefore
				break
			}
			if ok {
				successCount++
			} else if accountErr != nil {
				warnings = append(warnings, "公开来源「"+label+"」："+accountErr.Error())
			}
			// 再检查一次公开账号是否仍在（抓取期间可能被用户删除）：删除后不保留刚写入的条目/范围。
			accounts, loadErr := s.loadPublicAccounts(ctx)
			if loadErr == nil {
				stillLive := false
				for _, live := range accounts {
					if live.Source == source && live.ID == account.ID {
						stillLive = true
						break
					}
				}
				if !stillLive {
					run.added, run.updated = addedBefore, updatedBefore
					if ok && successCount > 0 {
						successCount--
					}
					_, _ = s.repo.DeleteAccountData(ctx, source, account.ID)
					warnings = append(warnings, "公开来源「"+label+"」在同步期间被删除，本次已跳过清理")
					if successCount == 0 && targetAccountID == "" {
						result.Error = ErrFavoritePublicAccountNotFound.Error()
						if persistState {
							latest := s.getSyncState(ctx, source)
							latest.LastError = result.Error
							s.saveSyncState(ctx, source, latest)
						}
						result.Warnings = warnings
						return result
					}
				}
			}
		}
	}

	if fatalRisk != nil {
		until := s.markRiskCooldown(ctx, source, now)
		err := fmt.Errorf("%w: %v", progressiveCooldownError(until, now), fatalRisk)
		result.Error = err.Error()
		result.Warnings = warnings
		if persistState {
			latest := s.getSyncState(ctx, source)
			latest.LastError = err.Error()
			latest.LastSyncAt = &now
			s.saveSyncState(ctx, source, latest)
		}
		return result
	}
	if successCount == 0 {
		message := strings.Join(warnings, "；")
		if message == "" {
			message = "同步失败"
		}
		return fail(errors.New(message))
	}
	s.clearExpiredCooldown(ctx, source)
	scopeAccount := ""
	if targetAccountID != "" {
		// 单账号刷新只汇报该账号名下的未加载数量，不能把同来源别的账号也算进去。
		scopeAccount = targetAccountID
	}
	scopes, _ := s.repo.ListScopes(ctx, source, scopeAccount)
	result.Warnings = warnings
	result.Truncated = truncated
	result.Removed = removed
	result.Added = run.added
	result.Updated = run.updated
	result.Total = len(run.existing)
	result.Remaining = remainingFromScopes(scopes)
	if persistState {
		latest := s.getSyncState(ctx, source)
		latest.LastSyncAt = &now
		if len(warnings) > 0 {
			latest.LastError = strings.Join(warnings, "；")
		} else {
			latest.LastError = ""
		}
		latest.CooldownUntil = nil
		s.saveSyncState(ctx, source, latest)
	}
	return result
}

func (s *favoriteService) syncAccountScopes(ctx context.Context, run *progressiveRun, accountKey string, access favoriteScopeAccess, now time.Time) progressiveAccountOutcome {
	outcome := progressiveAccountOutcome{}
	prevScopes, err := s.repo.ListScopes(ctx, run.source, accountKey)
	if err != nil {
		outcome.FirstPageError = fmt.Errorf("读取分页状态失败: %w", err)
		return outcome
	}
	prevByKey := make(map[string]model.FavoriteScope, len(prevScopes))
	for _, scope := range prevScopes {
		prevByKey[scope.ScopeKey] = scope
	}
	list, err := access.List(ctx)
	if err != nil {
		if errors.Is(err, ErrFavoriteRiskControl) {
			outcome.FirstPageError = err
			return outcome
		}
		// 直连 B站公开收藏夹「无公开数据」是权威结论，不回退 RSSHub
		if strings.Contains(err.Error(), "该用户没有公开收藏夹") {
			outcome.FirstPageError = err
			return outcome
		}
		outcome.FirstPageError = err
		return outcome
	}
	outcome.Listed = true
	outcome.Warnings = append(outcome.Warnings, list.Warnings...)
	seen := make(map[string]bool, len(list.Scopes))
	cleanupAllowed := list.Complete
	pageFailures := make([]string, 0)
	for idx, scope := range list.Scopes {
		external := strings.TrimSpace(scope.ExternalKey)
		if external == "" {
			external = strings.TrimSpace(scope.ScopeKey)
		}
		scope.ExternalKey = external
		scope.ScopeKey = favoriteScopeKey(accountKey, scope.Kind, external)
		scope.Source = run.source
		scope.AccountKey = accountKey
		seen[scope.ScopeKey] = true
		prev, hasPrev := prevByKey[scope.ScopeKey]
		var pageErr error
		if hasPrev && !prev.HasMore {
			// 已经完整缓存过的范围：只刷新首页核对新增/删除，确实发生变化时才重扫这个收藏夹。
			_, pageErr = s.syncScopeIncremental(ctx, run, access, accountKey, scope, prev, now, 0, seen, prevByKey, &outcome)
		} else {
			// 新范围/首拉尚未补齐的范围：先拉首页并保留持久化游标，剩余页交给后台补齐任务。
			_, pageErr = s.syncScopeHead(ctx, run, access, accountKey, scope, prev, hasPrev, now, 0, seen, prevByKey, &outcome)
		}
		if pageErr != nil {
			if errors.Is(pageErr, ErrFavoriteRiskControl) {
				outcome.FirstPageError = pageErr
				// 风控会中断后续收藏夹的首页抓取，但平台已经返回了完整范围清单；
				// 先把剩余范围落库，第一栏的收藏夹列表才不会缺夹，点开冷却结束后再续拉。
				s.persistUnsyncedScopes(ctx, run.source, accountKey, list.Scopes[idx+1:], seen, prevByKey, now)
				return outcome
			}
			if outcome.FirstPageError == nil {
				outcome.FirstPageError = pageErr
			}
			cleanupAllowed = false
			outcome.Incomplete = true
			name := strings.TrimSpace(scope.Title)
			if name == "" {
				name = strings.TrimSpace(scope.Folder)
			}
			if name == "" {
				name = "收藏夹"
			}
			pageFailures = append(pageFailures, fmt.Sprintf("收藏夹「%s」：%v", name, pageErr))
			continue
		}
		outcome.Fetched++
	}
	if len(pageFailures) > 0 {
		outcome.Warnings = append(outcome.Warnings, "部分收藏夹拉取失败："+strings.Join(pageFailures, "；"))
	}
	if cleanupAllowed {
		removeIDs := make([]int64, 0)
		removedFolders := make(map[string]bool)
		for _, prev := range prevScopes {
			if seen[prev.ScopeKey] {
				continue
			}
			if prev.Kind == model.FavoriteScopeKindBilibiliFolder {
				if folderID := bilibiliScopeFolderID(prev); folderID > 0 {
					removedFolders[fmt.Sprintf("%d", folderID)] = true
				}
			}
		}
		for _, prev := range prevScopes {
			if seen[prev.ScopeKey] {
				continue
			}
			if prev.Kind == model.FavoriteScopeKindBilibiliSeason {
				parentIDs := bilibiliSeasonParentFolderIDs(prev)
				parentAlive := false
				for _, parentID := range parentIDs {
					if !removedFolders[fmt.Sprintf("%d", parentID)] {
						parentAlive = true
						break
					}
				}
				if len(parentIDs) > 0 && parentAlive {
					// 至少一个父收藏夹仍在，只是首页没出现这个合集（被排到第 2 页及以后）。
					// 保留子范围与条目，等用户点开收藏夹 / 续拉时再发现；全部父夹被删才级联清理。
					continue
				}
			}
			deleted, delErr := s.repo.DeleteFavoritesForScope(ctx, run.source, accountKey, prev.ScopeKey)
			if delErr != nil {
				outcome.Warnings = append(outcome.Warnings, fmt.Sprintf("清理已删除收藏夹「%s」失败：%v", prev.Title, delErr))
				continue
			}
			outcome.Removed += int(deleted)
			removeIDs = append(removeIDs, prev.ID)
		}
		if len(removeIDs) > 0 {
			if err := s.repo.DeleteScopes(ctx, removeIDs); err != nil {
				outcome.Warnings = append(outcome.Warnings, fmt.Sprintf("删除收藏夹范围记录失败：%v", err))
			}
		}
	}
	return outcome
}

func (s *favoriteService) persistUnsyncedScopes(ctx context.Context, source, accountKey string, scopes []model.FavoriteScope, seen map[string]bool, prevByKey map[string]model.FavoriteScope, now time.Time) {
	for _, scope := range scopes {
		external := strings.TrimSpace(scope.ExternalKey)
		if external == "" {
			external = strings.TrimSpace(scope.ScopeKey)
		}
		scope.ExternalKey = external
		scope.ScopeKey = favoriteScopeKey(accountKey, scope.Kind, external)
		if seen[scope.ScopeKey] {
			continue
		}
		seen[scope.ScopeKey] = true
		if _, ok := prevByKey[scope.ScopeKey]; ok {
			// 已有范围本轮还没轮到就被风控打断：必须原样保留它的 Total/Meta/游标/同步时间，
			// 不能提前写入平台最新 Total 或覆盖 Meta，否则下次增量同步会以为总数没变而漏掉深层增删。
			// 这里只把范围标进 seen，防止后续清理误删。
			continue
		}
		scope.Source = source
		scope.AccountKey = accountKey
		scope.Loaded = 0
		scope.LastError = ""
		if strings.TrimSpace(scope.NextCursor) == "" {
			scope.NextCursor = firstScopeCursor(scope.Kind)
		}
		// 平台已返回但尚未拉到首页的范围：交给后台补齐任务续拉（即使平台没给总数，
		// 也要从第一页开始判断该范围是否为空）。
		scope.HasMore = true
		if scope.CreatedAt.IsZero() {
			scope.CreatedAt = now
		}
		scope.SyncedAt = &now
		scope.UpdatedAt = now
		_, _ = s.repo.UpsertScope(ctx, scope)
	}
}

type bilibiliScopeMetaLite struct {
	FolderID        int64   `json:"folderId"`
	SeasonID        int64   `json:"seasonId"`
	OwnerMid        int64   `json:"ownerMid"`
	ParentID        int64   `json:"parentFolderId"`
	ParentFID       int64   `json:"parentFolderID"`
	ParentFolderIDs []int64 `json:"parentFolderIds"`
}

func bilibiliScopeFolderID(scope model.FavoriteScope) int64 {
	if strings.TrimSpace(scope.Meta) != "" {
		var meta bilibiliScopeMetaLite
		if json.Unmarshal([]byte(scope.Meta), &meta) == nil {
			if meta.FolderID > 0 {
				return meta.FolderID
			}
			if meta.ParentID > 0 {
				return meta.ParentID
			}
			if meta.ParentFID > 0 {
				return meta.ParentFID
			}
		}
	}
	if scope.Kind == model.FavoriteScopeKindBilibiliFolder {
		parts := strings.Split(strings.TrimSpace(scope.ExternalKey), ":")
		if len(parts) == 3 && parts[0] == "folder" {
			if fid, err := strconv.ParseInt(parts[2], 10, 64); err == nil {
				return fid
			}
		}
		if len(parts) == 2 {
			if fid, err := strconv.ParseInt(parts[1], 10, 64); err == nil {
				return fid
			}
		}
	}
	return 0
}

func seasonParentIDsFromRawMeta(raw string) []int64 {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil
	}
	var meta bilibiliScopeMetaLite
	if json.Unmarshal([]byte(raw), &meta) != nil {
		return nil
	}
	seen := make(map[int64]bool)
	out := make([]int64, 0, len(meta.ParentFolderIDs)+2)
	add := func(id int64) {
		if id > 0 && !seen[id] {
			seen[id] = true
			out = append(out, id)
		}
	}
	for _, id := range meta.ParentFolderIDs {
		add(id)
	}
	add(meta.ParentID)
	add(meta.ParentFID)
	return out
}

// bilibiliSeasonParentFolderIDs 返回「收藏夹内合集」所属的全部父收藏夹 ID；
// 同一合集可同时出现在多个收藏夹，「收藏的合集」或无法判断父夹时返回空。
// 父夹仍在时整来源同步首页没碰到该合集（被翻到了第 2 页及以后）不代表合集被删，
// 只有全部父夹都被删除才级联清理。
func bilibiliSeasonParentFolderIDs(scope model.FavoriteScope) []int64 {
	if scope.Kind != model.FavoriteScopeKindBilibiliSeason {
		return nil
	}
	if ids := seasonParentIDsFromRawMeta(scope.Meta); len(ids) > 0 {
		return ids
	}
	external := strings.TrimSpace(scope.ExternalKey)
	if strings.HasPrefix(external, "season:") {
		parts := strings.Split(external, ":")
		if len(parts) == 2 {
			if fid, err := strconv.ParseInt(parts[1], 10, 64); err == nil && fid > 0 {
				return []int64{fid}
			}
		}
		if len(parts) == 4 {
			if fid, err := strconv.ParseInt(parts[1], 10, 64); err == nil && fid > 0 {
				return []int64{fid}
			}
		}
	}
	return nil
}

// mergeBilibiliSeasonMeta 合并同一合集从不同收藏夹发现时带来的父夹信息，
// 保留所有父夹 ID 供整来源清理判断，不让后发现的父夹覆盖先前的父夹。
func mergeBilibiliSeasonMeta(prevMeta, nextMeta string) string {
	prev := strings.TrimSpace(prevMeta)
	next := strings.TrimSpace(nextMeta)
	if prev == "" {
		return next
	}
	if next == "" {
		return prev
	}
	nextIDs := seasonParentIDsFromRawMeta(next)
	if len(nextIDs) == 0 {
		return prev
	}
	ids := make([]int64, 0)
	seen := make(map[int64]bool)
	for _, id := range append(seasonParentIDsFromRawMeta(prev), nextIDs...) {
		if id > 0 && !seen[id] {
			seen[id] = true
			ids = append(ids, id)
		}
	}
	if len(ids) == 0 {
		return next
	}
	nextObj := make(map[string]interface{})
	if json.Unmarshal([]byte(next), &nextObj) != nil || nextObj == nil {
		return next
	}
	prevObj := make(map[string]interface{})
	if json.Unmarshal([]byte(prev), &prevObj) == nil {
		for key, value := range prevObj {
			if _, exists := nextObj[key]; !exists {
				nextObj[key] = value
			}
		}
	}
	nextObj["parentFolderIds"] = ids
	if primary, ok := nextObj["parentFolderId"].(float64); !ok || primary <= 0 {
		if primaryAlt, okAlt := nextObj["parentFolderID"].(float64); !okAlt || primaryAlt <= 0 {
			nextObj["parentFolderId"] = ids[len(ids)-1]
		}
	}
	merged, err := json.Marshal(nextObj)
	if err != nil {
		return next
	}
	return string(merged)
}

// mergeSeasonParentScope 把第二个收藏夹里发现的同一个合集父夹合并进已有范围。
func (s *favoriteService) mergeSeasonParentScope(ctx context.Context, source, accountKey string, child model.FavoriteScope, now time.Time) {
	if child.Kind != model.FavoriteScopeKindBilibiliSeason || strings.TrimSpace(child.Meta) == "" {
		return
	}
	if len(seasonParentIDsFromRawMeta(child.Meta)) == 0 {
		return
	}
	scopes, err := s.repo.ListScopes(ctx, source, accountKey)
	if err != nil {
		return
	}
	for _, existing := range scopes {
		if existing.ScopeKey != child.ScopeKey || existing.Kind != model.FavoriteScopeKindBilibiliSeason {
			continue
		}
		merged := mergeBilibiliSeasonMeta(existing.Meta, child.Meta)
		if merged == strings.TrimSpace(existing.Meta) {
			return
		}
		existing.Meta = merged
		existing.UpdatedAt = now
		_, _ = s.repo.UpsertScope(ctx, existing)
		return
	}
}

func bilibiliSeasonID(scope model.FavoriteScope) int64 {
	if scope.Kind != model.FavoriteScopeKindBilibiliSeason {
		return 0
	}
	if strings.TrimSpace(scope.Meta) != "" {
		var meta bilibiliScopeMetaLite
		if json.Unmarshal([]byte(scope.Meta), &meta) == nil && meta.SeasonID > 0 {
			return meta.SeasonID
		}
	}
	external := strings.TrimSpace(scope.ExternalKey)
	if strings.HasPrefix(external, "season:") {
		parts := strings.Split(external, ":")
		if len(parts) == 2 {
			if sid, err := strconv.ParseInt(parts[1], 10, 64); err == nil {
				return sid
			}
		}
		if len(parts) == 3 {
			if sid, err := strconv.ParseInt(parts[2], 10, 64); err == nil {
				return sid
			}
		}
		if len(parts) == 4 {
			if sid, err := strconv.ParseInt(parts[2], 10, 64); err == nil {
				return sid
			}
		}
	}
	return 0
}

func (s *favoriteService) syncScopeHead(
	ctx context.Context,
	run *progressiveRun,
	access favoriteScopeAccess,
	accountKey string,
	scope model.FavoriteScope,
	prev model.FavoriteScope,
	hasPrev bool,
	now time.Time,
	depth int,
	seen map[string]bool,
	prevByKey map[string]model.FavoriteScope,
	outcome *progressiveAccountOutcome,
) (model.FavoriteScope, error) {
	stored := scope
	stored.Source = run.source
	stored.AccountKey = accountKey
	stored.UpdatedAt = now
	if hasPrev {
		stored.ID = prev.ID
		stored.CreatedAt = prev.CreatedAt
		if strings.TrimSpace(prev.Meta) != "" {
			stored.Meta = prev.Meta
		}
		if stored.Kind == model.FavoriteScopeKindBilibiliSeason && strings.TrimSpace(scope.Meta) != "" {
			if len(seasonParentIDsFromRawMeta(scope.Meta)) > 0 {
				// 合集同时被多个收藏夹内页发现时合并父夹信息，供整来源清理判断父夹是否还在。
				stored.Meta = mergeBilibiliSeasonMeta(prev.Meta, scope.Meta)
			}
		}
		if stored.Total == 0 {
			stored.Total = prev.Total
		}
		stored.Loaded = prev.Loaded
		stored.NextCursor = prev.NextCursor
		stored.HasMore = prev.HasMore
		stored.LoadedAt = prev.LoadedAt
		if strings.TrimSpace(stored.Folder) == "" {
			stored.Folder = prev.Folder
		}
		if strings.TrimSpace(stored.Title) == "" {
			stored.Title = prev.Title
		}
		if strings.TrimSpace(stored.NextCursor) == "" {
			stored.NextCursor = firstScopeCursor(stored.Kind)
		}
	} else {
		// 升级兼容：旧版本没有 scope 记录，先按收藏夹名/前缀/合集条目 ID 把无 scope_key 的
		// 历史条目关联进来，再决定从第几页继续：
		//   - 平台总数已知且已关联条数够数：视为该范围已完整（只需刷新首页）；
		//   - 否则保守地从首页重新开始（不按本地条目数反推游标，避免旧收藏夹含合集时页数错位漏条）。
		linked := 0
		folder := strings.TrimSpace(stored.Folder)
		prefix := stored.Kind == model.FavoriteScopeKindZhihuVoted
		itemPrefix := ""
		if sid := bilibiliSeasonID(stored); sid > 0 {
			itemPrefix = fmt.Sprintf("season:%d:", sid)
			// 合集范围与父收藏夹共用同一个收藏夹名；只能按合集条目 ID 前缀回填旧合集条目，
			// 不能按父夹名把普通收藏夹条目误算进合集范围（否则会跳过合集首页并在清理时误删该条目）。
			folder = ""
		}
		if folder != "" || itemPrefix != "" {
			if n, err := s.repo.LinkLegacyItemsToScope(ctx, run.source, accountKey, stored.ScopeKey, folder, prefix, itemPrefix); err == nil {
				linked = int(n)
			}
		}
		boot := 0
		if stored.Total > 0 && linked >= stored.Total {
			boot = stored.Total
		}
		stored.Loaded = boot
		stored.NextCursor = scopeCursorAfterCount(stored.Kind, boot, favoriteScopePageSize(stored.Kind))
		stored.HasMore = stored.Total <= 0 || boot < stored.Total
	}
	if stored.CreatedAt.IsZero() {
		stored.CreatedAt = now
	}
	// 已知空收藏夹（如 B站公开收藏夹 media_count=0）：不打上游，直接记录空范围。
	if !hasPrev && !stored.HasMore && stored.Total == 0 {
		stored.SyncedAt = &now
		stored.LastError = ""
		return s.repo.UpsertScope(ctx, stored)
	}
	baseLoaded := stored.Loaded
	resumeCursor := stored.NextCursor
	resumeHasMore := stored.HasMore

	pageScope := stored
	pageScope.NextCursor = firstScopeCursor(stored.Kind)
	page, err := access.FetchPage(ctx, pageScope)
	if err != nil {
		stored.LastError = err.Error()
		if _, saveErr := s.repo.UpsertScope(ctx, stored); saveErr != nil {
			return stored, saveErr
		}
		return stored, err
	}
	fresh, keptIDs, err := run.upsertScopeItems(ctx, &stored, page.Items)
	if err != nil {
		return stored, fmt.Errorf("保存收藏失败: %w", err)
	}
	if page.Folder != "" {
		stored.Folder = page.Folder
		if strings.TrimSpace(stored.Title) == "" {
			stored.Title = page.Folder
		}
	}
	if page.Title != "" {
		stored.Title = page.Title
	} else if strings.TrimSpace(stored.Title) == "" {
		stored.Title = stored.Folder
	}
	if page.Total > 0 {
		stored.Total = page.Total
	}
	if page.Meta != "" {
		stored.Meta = page.Meta
	}
	// 首页本身已是该范围的全部内容（接口确认没有更多）：即使之前还在按游标续拉，
	// 此刻这一页就是权威全量，不能再拿旧游标 / 旧 loaded 拼出虚高进度。
	completeSinglePage := !page.HasMore
	if baseLoaded > 0 && page.HasMore {
		loaded := baseLoaded + fresh
		if stored.Total > 0 && loaded > stored.Total {
			loaded = stored.Total
		}
		stored.Loaded = loaded
		stored.NextCursor = resumeCursor
		if strings.TrimSpace(stored.NextCursor) == "" {
			stored.NextCursor = page.NextCursor
		}
		stored.HasMore = resumeHasMore
		if !resumeHasMore {
			// 已经完整加载过的范围刷新首页：只有首页确实带回了新增条目、且加载数仍
			// 落后于平台总数（新条目把旧分页往后挤了）时才重新进入有更多状态；
			// 不能仅凭 loaded<total 就重开，B站收藏夹 total 包含合集而 loaded 只算视频。
			if fresh > 0 {
				if stored.Total > 0 {
					stored.HasMore = stored.Loaded < stored.Total
				} else {
					stored.HasMore = true
				}
			}
		}
	} else if baseLoaded == 0 && page.HasMore {
		loaded := len(keptIDs)
		if stored.Total > 0 && loaded > stored.Total {
			loaded = stored.Total
		}
		stored.Loaded = loaded
		stored.HasMore = true
		stored.NextCursor = page.NextCursor
		if strings.TrimSpace(stored.NextCursor) == "" {
			stored.NextCursor = firstScopeCursor(stored.Kind)
		}
	} else if completeSinglePage {
		// 以实际去重后写入本范围的条目数为准：赞同列表里与收藏夹重复的条目会被跳过，不能算作已加载。
		loaded := len(keptIDs)
		if stored.Total > 0 && loaded > stored.Total {
			loaded = stored.Total
		}
		stored.Loaded = loaded
		stored.HasMore = false
		stored.NextCursor = page.NextCursor
		if strings.TrimSpace(stored.NextCursor) == "" {
			stored.NextCursor = firstScopeCursor(stored.Kind)
		}
		if baseLoaded > 0 {
			if deleted, delErr := s.repo.DeleteMissingInScope(ctx, run.source, accountKey, stored.ScopeKey, keptIDs); delErr == nil {
				if outcome != nil {
					outcome.Removed += int(deleted)
				}
			} else if outcome != nil {
				outcome.Warnings = append(outcome.Warnings, fmt.Sprintf("清理「%s」已取消收藏失败：%v", stored.Title, delErr))
			}
			stored.Loaded = len(keptIDs)
		}
		// 首页返回全量条目数与平台总数不必强求一致：记录实际拿到的条数，避免进度条虚高。
		if stored.Total <= 0 || stored.Loaded < stored.Total {
			if len(keptIDs) > 0 || stored.Total <= 0 {
				stored.Total = len(keptIDs)
			}
		}
	}
	if baseLoaded > 0 && !page.HasMore {
		stored.HasMore = false
	}
	if stored.HasMore && stored.Total > 0 && stored.Loaded >= stored.Total {
		stored.HasMore = false
		stored.Loaded = stored.Total
	}
	if baseLoaded == 0 || fresh > 0 {
		stored.LoadedAt = &now
	}
	stored.SyncedAt = &now
	stored.LastError = ""
	saved, err := s.repo.UpsertScope(ctx, stored)
	if err != nil {
		return stored, err
	}
	if depth < 2 {
		for _, child := range page.Children {
			external := strings.TrimSpace(child.ExternalKey)
			if external == "" {
				external = strings.TrimSpace(child.ScopeKey)
			}
			child.ExternalKey = external
			child.ScopeKey = favoriteScopeKey(accountKey, child.Kind, external)
			if seen[child.ScopeKey] {
				s.mergeSeasonParentScope(ctx, run.source, accountKey, child, now)
				continue
			}
			seen[child.ScopeKey] = true
			child.Source = run.source
			child.AccountKey = accountKey
			if strings.TrimSpace(child.Folder) == "" {
				child.Folder = saved.Folder
			}
			if strings.TrimSpace(child.Title) == "" {
				child.Title = child.Folder
			}
			if strings.TrimSpace(child.NextCursor) == "" {
				child.NextCursor = firstScopeCursor(child.Kind)
			}
			prevChild, hasPrevChild := prevByKey[child.ScopeKey]
			var childErr error
			if hasPrevChild && !prevChild.HasMore {
				// 父夹尚未补齐（或重新走 head）时，已完整缓存的子合集同样走增量核对，避免只补首页不清理取消项。
				_, childErr = s.syncScopeIncremental(ctx, run, access, accountKey, child, prevChild, now, depth+1, seen, prevByKey, outcome)
			} else {
				_, childErr = s.syncScopeHead(ctx, run, access, accountKey, child, prevChild, hasPrevChild, now, depth+1, seen, prevByKey, outcome)
			}
			if childErr != nil {
				if errors.Is(childErr, ErrFavoriteRiskControl) {
					return saved, childErr
				}
				if outcome != nil {
					outcome.Warnings = append(outcome.Warnings, fmt.Sprintf("合集「%s」：%v", child.Title, childErr))
				}
			} else if outcome != nil {
				outcome.Fetched++
			}
		}
	}
	return saved, nil
}

func (r *progressiveRun) upsertScopeItems(ctx context.Context, scope *model.FavoriteScope, items []model.Favorite) (int, []string, error) {
	if len(items) == 0 {
		return 0, nil, nil
	}
	cleaned := make([]model.Favorite, 0, len(items))
	ids := make([]string, 0, len(items))
	fresh := 0
	for _, item := range items {
		item.Source = strings.TrimSpace(item.Source)
		if item.Source == "" {
			item.Source = r.source
		}
		item.SourceItemID = strings.TrimSpace(item.SourceItemID)
		if item.SourceItemID == "" {
			continue
		}
		rawURL := strings.TrimSpace(item.URL)
		// 知乎赞同列表只补收藏夹/划线里没有的内容，避免同一回答在收藏视图里出现两次。
		if scope.Kind == model.FavoriteScopeKindZhihuVoted && rawURL != "" {
			if existingID, ok := r.urlToID[rawURL]; ok && existingID != "" && !strings.HasPrefix(existingID, "vote:") {
				continue
			}
		}
		if rawURL != "" {
			if existingID, ok := r.urlToID[rawURL]; ok && existingID != "" {
				item.SourceItemID = existingID
			} else {
				r.urlToID[rawURL] = item.SourceItemID
			}
		}
		item.ScopeKey = scope.ScopeKey
		item.ID = 0
		item.Kind = model.ClassifyFavoriteKind(item.Source, item.URL, item.Title, item.Summary)
		item.KindSource = model.FavoriteKindSourceAuto
		item.UpdatedAt = r.now
		item.CreatedAt = r.now
		if item.SavedAt.IsZero() {
			if prev, ok := r.existing[item.SourceItemID]; ok {
				item.SavedAt = prev
			} else {
				item.SavedAt = r.now.Add(-time.Duration(r.fallbackSeq) * time.Second)
				r.fallbackSeq++
			}
		}
		if _, ok := r.existing[item.SourceItemID]; ok {
			r.updated++
		} else {
			r.added++
			fresh++
		}
		r.existing[item.SourceItemID] = item.SavedAt
		cleaned = append(cleaned, item)
		ids = append(ids, item.SourceItemID)
	}
	if len(cleaned) == 0 {
		return 0, nil, nil
	}
	if err := r.s.repo.UpsertMany(ctx, cleaned); err != nil {
		return 0, nil, err
	}
	if err := r.s.repo.AddAccountLinks(ctx, r.source, scope.AccountKey, ids); err != nil {
		return 0, nil, err
	}
	if err := r.s.repo.AddScopeLinks(ctx, r.source, scope.ScopeKey, ids); err != nil {
		return 0, nil, err
	}
	return fresh, ids, nil
}

// syncPublicAccountProgressive 处理公开来源：
// B站公开收藏夹走直连分页范围（无 50 夹 / 5 页 / 500 条硬上限）；
// 单夹直连失败或知乎公开来源仍由 RSSHub 抓取，抓到的条目也全部写入本地并记一条 synthetic 范围。
func (s *favoriteService) syncPublicAccountProgressive(ctx context.Context, run *progressiveRun, source string, account FavoritePublicAccount, now time.Time) (warnings []string, ok bool, truncated bool, removed int, accountErr error, riskErr error) {
	if source == model.FavoriteSourceBilibili && s.directPublicFetchEnabled() {
		access := publicBilibiliScopeAccess{service: s, account: account}
		outcome := s.syncAccountScopes(ctx, run, account.ID, access, now)
		warnings = append(warnings, outcome.Warnings...)
		removed += outcome.Removed
		if errors.Is(outcome.FirstPageError, ErrFavoriteRiskControl) {
			return warnings, false, false, removed, outcome.FirstPageError, outcome.FirstPageError
		}
		if outcome.Listed && outcome.Fetched > 0 {
			removed += s.pruneLegacyPublicForAccount(ctx, source, account.ID)
			if s.accountScopesAllEmpty(ctx, source, account.ID) {
				warnings = append(warnings, "该收藏夹暂无公开收藏数据，请在 B站空间「收藏」中将收藏夹设为公开后再刷新")
			}
			return warnings, true, outcome.Incomplete, removed, nil, nil
		}
		if outcome.FirstPageError != nil && strings.Contains(outcome.FirstPageError.Error(), "该用户没有公开收藏夹") {
			return warnings, false, false, removed, outcome.FirstPageError, nil
		}
		if outcome.Listed && outcome.FirstPageError == nil {
			// 整主页但没有任何公开收藏夹（List 已拦截）；走到这里按成功 0 条处理。
			removed += s.pruneLegacyPublicForAccount(ctx, source, account.ID)
			return warnings, true, outcome.Incomplete, removed, nil, nil
		}
		if outcome.FirstPageError != nil {
			warnings = append(warnings, "B站公开收藏夹直连失败，回退 RSSHub："+outcome.FirstPageError.Error())
		}
	}
	items, trunc, publicWarnings, err := s.fetchPublicAccount(ctx, account)
	warnings = append(warnings, publicWarnings...)
	if err != nil {
		return warnings, false, false, removed, err, nil
	}
	// RSSHub 公开来源在当前实现里是单条 feed，没有可续拉的游标；抓到多少全部落库并记一条范围。
	scopeKey := favoriteScopeKey(account.ID, model.FavoriteScopeKindPublicFeed, "rsshub")
	prevScopes, _ := s.repo.ListScopes(ctx, source, account.ID)
	var prev *model.FavoriteScope
	for i := range prevScopes {
		if prevScopes[i].ScopeKey == scopeKey {
			prev = &prevScopes[i]
			break
		}
	}
	scope := model.FavoriteScope{
		ScopeKey:    scopeKey,
		Source:      source,
		AccountKey:  account.ID,
		Kind:        model.FavoriteScopeKindPublicFeed,
		ExternalKey: "rsshub",
		Title:       "RSSHub 公开内容",
		Folder:      "",
		Total:       len(items),
		Loaded:      len(items),
		HasMore:     false,
		NextCursor:  "",
		Meta:        "{}",
		SyncedAt:    &now,
		LoadedAt:    &now,
		UpdatedAt:   now,
	}
	if prev != nil {
		scope.ID = prev.ID
		scope.CreatedAt = prev.CreatedAt
		scope.Title = prev.Title
	}
	_, keptIDs, err := run.upsertScopeItems(ctx, &scope, items)
	if err != nil {
		return warnings, false, false, removed, fmt.Errorf("保存收藏失败: %w", err), nil
	}
	scope.Total = len(keptIDs)
	scope.Loaded = len(keptIDs)
	if !trunc {
		// RSSHub feed 非截断时视为该来源的完整列表，回收已从 feed 中消失的旧条目。
		if deleted, delErr := s.repo.DeleteMissingInScope(ctx, source, account.ID, scopeKey, keptIDs); delErr == nil {
			removed += int(deleted)
		} else {
			warnings = append(warnings, fmt.Sprintf("清理公开来源已移除条目失败：%v", delErr))
		}
	}
	if _, err := s.repo.UpsertScope(ctx, scope); err != nil {
		warnings = append(warnings, fmt.Sprintf("保存公开来源进度失败：%v", err))
	}
	removed += s.pruneLegacyPublicForAccount(ctx, source, account.ID)
	return warnings, true, trunc, removed, nil, nil
}

func (s *favoriteService) accountScopesAllEmpty(ctx context.Context, source, accountKey string) bool {
	scopes, err := s.repo.ListScopes(ctx, source, accountKey)
	if err != nil || len(scopes) == 0 {
		return false
	}
	for _, scope := range scopes {
		if scope.Loaded > 0 {
			return false
		}
	}
	return true
}

func (s *favoriteService) pruneLegacyPublicForAccount(ctx context.Context, source, accountKey string) int {
	folders, prefix := legacyPublicOutOfScope(source)
	if len(folders) == 0 && prefix == "" {
		return 0
	}
	pruned, err := s.repo.PruneLegacyPublicOutOfScope(ctx, source, accountKey, folders, prefix)
	if err != nil {
		return 0
	}
	return int(pruned)
}

func (s *favoriteService) findProgressiveAccess(ctx context.Context, scope model.FavoriteScope) (favoriteScopeAccess, error) {
	switch scope.Kind {
	case model.FavoriteScopeKindBilibiliFolder, model.FavoriteScopeKindBilibiliSeason,
		model.FavoriteScopeKindZhihuCollection, model.FavoriteScopeKindZhihuVoted, model.FavoriteScopeKindZhihuSegments:
		if s.creds != nil {
			for _, account := range s.creds.GetCookieAccounts(ctx, scope.Source) {
				if account.ID != scope.AccountKey {
					continue
				}
				adapter, ok := s.adapters[scope.Source].(favoriteProgressiveAdapter)
				if !ok {
					return nil, ErrFavoriteSourceUnknown
				}
				return cookieScopeAccess{adapter: adapter, client: s.httpClient(ctx), cookie: account.Cookie}, nil
			}
		}
		return nil, fmt.Errorf("%w: 对应登录账号已不存在", ErrFavoriteScopeNotFound)
	case model.FavoriteScopeKindBilibiliPublic:
		accounts, err := s.loadPublicAccounts(ctx)
		if err != nil {
			return nil, err
		}
		for _, account := range accounts {
			if account.ID == scope.AccountKey && account.Source == scope.Source {
				if !s.directPublicFetchEnabled() {
					return nil, fmt.Errorf("%w: 当前环境未启用直连公开接口", ErrFavoriteScopeNotFound)
				}
				return publicBilibiliScopeAccess{service: s, account: account}, nil
			}
		}
		return nil, fmt.Errorf("%w: 对应公开账号已不存在", ErrFavoriteScopeNotFound)
	default:
		return nil, fmt.Errorf("%w: 该范围不支持继续加载", ErrFavoriteScopeNotFound)
	}
}

// LoadMoreScope 按持久化游标继续拉取某个收藏夹/列表的下一页并入库。
// 用户主动点开/继续加载某个范围时把它标为后台补齐的优先范围；后台任务随后会优先把该范围补齐。
func (s *favoriteService) LoadMoreScope(ctx context.Context, scopeID int64) (FavoriteScopeLoadResult, error) {
	result, err := s.loadMoreScope(ctx, scopeID, true)
	s.triggerAutoBackfill()
	return result, err
}

func (s *favoriteService) loadMoreScope(ctx context.Context, scopeID int64, prioritize bool) (FavoriteScopeLoadResult, error) {
	initial, err := s.repo.GetScopeByID(ctx, scopeID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return FavoriteScopeLoadResult{}, ErrFavoriteScopeNotFound
		}
		return FavoriteScopeLoadResult{}, err
	}
	if initial.Kind == model.FavoriteScopeKindPublicFeed {
		return FavoriteScopeLoadResult{}, fmt.Errorf("%w: 公开来源没有可继续翻页的游标", ErrFavoriteScopeNotFound)
	}
	mu := s.sourceSyncMutex(initial.Source)
	mu.Lock()
	defer mu.Unlock()
	// 同来源的续拉按来源串行；拿到锁后必须重读范围，否则并发请求会拿着锁前的旧游标
	// 重复拉同一页，并把后一次保存的 loaded 写回旧值。
	scope, err := s.repo.GetScopeByID(ctx, scopeID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return FavoriteScopeLoadResult{}, ErrFavoriteScopeNotFound
		}
		return FavoriteScopeLoadResult{}, err
	}
	if scope.Kind == model.FavoriteScopeKindPublicFeed {
		return FavoriteScopeLoadResult{}, fmt.Errorf("%w: 公开来源没有可继续翻页的游标", ErrFavoriteScopeNotFound)
	}
	if scope.HasMore && prioritize {
		s.setPriorityScope(scopeID)
	}
	now := s.now()
	state := s.getSyncState(ctx, scope.Source)
	if state.CooldownUntil != nil && state.CooldownUntil.After(now) {
		return FavoriteScopeLoadResult{}, progressiveCooldownError(*state.CooldownUntil, now)
	}
	if !scope.HasMore {
		s.clearPriorityScope(scopeID)
		progress := favoriteScopeProgress(scope, nil)
		return FavoriteScopeLoadResult{Scope: progress}, nil
	}
	access, err := s.findProgressiveAccess(ctx, scope)
	if err != nil {
		// 账号已删除/未配置等早期错误也要落到范围状态里：界面据此展示错误并停止轮询，
		// 后台任务下一轮也会跳过该坏范围。
		s.clearPriorityScope(scopeID)
		scope.LastError = err.Error()
		scope.UpdatedAt = now
		if saved, saveErr := s.repo.UpsertScope(ctx, scope); saveErr == nil {
			scope = saved
		}
		return FavoriteScopeLoadResult{}, err
	}
	existing, err := s.repo.ListSavedAt(ctx, scope.Source)
	if err != nil {
		scope.LastError = err.Error()
		scope.UpdatedAt = now
		_, _ = s.repo.UpsertScope(ctx, scope)
		return FavoriteScopeLoadResult{}, fmt.Errorf("读取本收藏失败: %w", err)
	}
	existingURLIndex, err := s.repo.ListURLIndex(ctx, scope.Source)
	if err != nil {
		scope.LastError = err.Error()
		scope.UpdatedAt = now
		_, _ = s.repo.UpsertScope(ctx, scope)
		return FavoriteScopeLoadResult{}, fmt.Errorf("读取本收藏链接索引失败: %w", err)
	}
	urlToID := make(map[string]string, len(existingURLIndex))
	for rawURL, itemID := range existingURLIndex {
		urlToID[rawURL] = itemID
	}
	run := &progressiveRun{
		s:        s,
		source:   scope.Source,
		now:      now,
		existing: existing,
		urlToID:  urlToID,
	}
	pageScope := scope
	if strings.TrimSpace(pageScope.NextCursor) == "" {
		pageScope.NextCursor = firstScopeCursor(scope.Kind)
	}
	page, err := access.FetchPage(ctx, pageScope)
	if err != nil {
		scope.LastError = err.Error()
		scope.UpdatedAt = now
		if saved, saveErr := s.repo.UpsertScope(ctx, scope); saveErr == nil {
			scope = saved
		}
		if errors.Is(err, ErrFavoriteRiskControl) {
			until := s.markRiskCooldown(ctx, scope.Source, now)
			return FavoriteScopeLoadResult{}, fmt.Errorf("%w: %v", progressiveCooldownError(until, now), err)
		}
		return FavoriteScopeLoadResult{}, err
	}
	fresh, _, err := run.upsertScopeItems(ctx, &scope, page.Items)
	if err != nil {
		return FavoriteScopeLoadResult{}, fmt.Errorf("保存收藏失败: %w", err)
	}
	if page.Folder != "" {
		scope.Folder = page.Folder
		if strings.TrimSpace(scope.Title) == "" {
			scope.Title = page.Folder
		}
	}
	if page.Title != "" {
		scope.Title = page.Title
	}
	if page.Total > 0 {
		scope.Total = page.Total
	}
	if page.Meta != "" {
		scope.Meta = page.Meta
	}
	// 与首页去重口径保持一致：只累计实际写入本范围的新条目（赞同列表重复项不算），
	// 总数只作为上限夹取，不在结束时强行补成平台 total 造成虚高。
	scope.Loaded += fresh
	if scope.Total > 0 && scope.Loaded > scope.Total {
		scope.Loaded = scope.Total
	}
	scope.HasMore = page.HasMore
	if strings.TrimSpace(page.NextCursor) != "" {
		scope.NextCursor = page.NextCursor
	}
	scope.LastError = ""
	scope.LoadedAt = &now
	scope.UpdatedAt = now
	saved, err := s.repo.UpsertScope(ctx, scope)
	if err != nil {
		return FavoriteScopeLoadResult{}, fmt.Errorf("保存分页进度失败: %w", err)
	}
	childWarnings := make([]string, 0)
	// H1：收藏夹翻到第 2 页及以后才出现的合集（B站 media.type=21 被 Host 适配器剔进 Children）
	// 也要在这里创建/同步子范围，并让其后继承的条目归属到子范围。
	if len(page.Children) > 0 {
		prevScopes, listErr := s.repo.ListScopes(ctx, scope.Source, scope.AccountKey)
		if listErr == nil {
			prevByKey := make(map[string]model.FavoriteScope, len(prevScopes))
			for _, item := range prevScopes {
				prevByKey[item.ScopeKey] = item
			}
			seen := map[string]bool{scope.ScopeKey: true}
			childOutcome := &progressiveAccountOutcome{}
			for _, child := range page.Children {
				external := strings.TrimSpace(child.ExternalKey)
				if external == "" {
					external = strings.TrimSpace(child.ScopeKey)
				}
				child.ExternalKey = external
				child.ScopeKey = favoriteScopeKey(scope.AccountKey, child.Kind, external)
				if seen[child.ScopeKey] {
					s.mergeSeasonParentScope(ctx, run.source, scope.AccountKey, child, now)
					continue
				}
				seen[child.ScopeKey] = true
				child.Source = scope.Source
				child.AccountKey = scope.AccountKey
				if strings.TrimSpace(child.Folder) == "" {
					child.Folder = saved.Folder
				}
				if strings.TrimSpace(child.Title) == "" {
					child.Title = child.Folder
				}
				if strings.TrimSpace(child.NextCursor) == "" {
					child.NextCursor = firstScopeCursor(child.Kind)
				}
				prevChild, hasPrevChild := prevByKey[child.ScopeKey]
				var childErr error
				if hasPrevChild && !prevChild.HasMore {
					// 已经完整缓存的子合集只刷新首页核对变化，变了才重扫该合集。
					_, childErr = s.syncScopeIncremental(ctx, run, access, scope.AccountKey, child, prevChild, now, 1, seen, prevByKey, childOutcome)
				} else {
					_, childErr = s.syncScopeHead(ctx, run, access, scope.AccountKey, child, prevChild, hasPrevChild, now, 1, seen, prevByKey, childOutcome)
				}
				if childErr != nil {
					if errors.Is(childErr, ErrFavoriteRiskControl) {
						until := s.markRiskCooldown(ctx, scope.Source, now)
						return FavoriteScopeLoadResult{}, fmt.Errorf("%w: %v", progressiveCooldownError(until, now), childErr)
					}
					childOutcome.Warnings = append(childOutcome.Warnings, fmt.Sprintf("合集「%s」：%v", child.Title, childErr))
				}
			}
			childWarnings = append(childWarnings, childOutcome.Warnings...)
		}
	}
	s.clearExpiredCooldown(ctx, scope.Source)
	allScopes, _ := s.repo.ListScopes(ctx, scope.Source, "")
	nextState := s.getSyncState(ctx, scope.Source)
	var cooldown *time.Time
	if nextState.CooldownUntil != nil && nextState.CooldownUntil.After(now) {
		until := *nextState.CooldownUntil
		cooldown = &until
	}
	if !saved.HasMore {
		s.clearPriorityScope(scopeID)
	}
	return FavoriteScopeLoadResult{
		Scope:     favoriteScopeProgress(saved, cooldown),
		Added:     run.added,
		Updated:   run.updated,
		Remaining: remainingFromScopes(allScopes),
		Warnings:  childWarnings,
	}, nil
}
