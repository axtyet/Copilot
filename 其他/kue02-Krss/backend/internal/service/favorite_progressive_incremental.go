package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
)

// 知乎赞同/划线没有平台总数，无法通过「总数变化」感知取消赞同/取消划线；
// 每隔该间隔在增量同步里做一次完整重扫兜底（期间仍只刷新首页）。
const zhihuUntotaledReconcileInterval = 24 * time.Hour

// syncScopeIncremental 处理一个已经完整缓存过的收藏夹/列表：
// 后续同步只先刷新首页，用「首页出现新条目 / 平台总数变化 / 上次增量未完成」判断是否有变化；
// 没有变化就只花 1 次首页请求；发生变化才重扫这个收藏夹的全部页，精确补齐新增并清理已取消的条目。
func (s *favoriteService) syncScopeIncremental(
	ctx context.Context,
	run *progressiveRun,
	access favoriteScopeAccess,
	accountKey string,
	listed model.FavoriteScope,
	prev model.FavoriteScope,
	now time.Time,
	depth int,
	seen map[string]bool,
	prevByKey map[string]model.FavoriteScope,
	outcome *progressiveAccountOutcome,
) (model.FavoriteScope, error) {
	working := prev
	working.Source = run.source
	working.AccountKey = accountKey
	working.UpdatedAt = now
	if folder := strings.TrimSpace(listed.Folder); folder != "" {
		working.Folder = folder
	}
	if title := strings.TrimSpace(listed.Title); title != "" {
		working.Title = title
	}
	if listed.Total > 0 {
		working.Total = listed.Total
	}
	if listed.Kind == model.FavoriteScopeKindBilibiliSeason && strings.TrimSpace(listed.Meta) != "" {
		if len(seasonParentIDsFromRawMeta(listed.Meta)) > 0 {
			working.Meta = mergeBilibiliSeasonMeta(prev.Meta, listed.Meta)
		}
	} else if strings.TrimSpace(working.Meta) == "" && strings.TrimSpace(listed.Meta) != "" {
		working.Meta = listed.Meta
	}
	if strings.TrimSpace(working.NextCursor) == "" {
		working.NextCursor = firstScopeCursor(working.Kind)
	}

	previousTotal := prev.Total
	listedTotalChanged := listed.Total > 0 && previousTotal > 0 && listed.Total != previousTotal
	previousFailed := strings.TrimSpace(prev.LastError) != ""

	pageScope := working
	pageScope.NextCursor = firstScopeCursor(working.Kind)
	page, err := access.FetchPage(ctx, pageScope)
	if err != nil {
		working.LastError = err.Error()
		if _, saveErr := s.repo.UpsertScope(ctx, working); saveErr != nil {
			return working, saveErr
		}
		return working, err
	}
	fresh, headIDs, err := run.upsertScopeItems(ctx, &working, page.Items)
	if err != nil {
		return working, fmt.Errorf("保存收藏失败: %w", err)
	}
	if page.Folder != "" {
		working.Folder = page.Folder
		if strings.TrimSpace(working.Title) == "" {
			working.Title = working.Folder
		}
	}
	if page.Title != "" {
		working.Title = page.Title
	} else if strings.TrimSpace(working.Title) == "" {
		working.Title = working.Folder
	}
	if page.Total > 0 {
		working.Total = page.Total
	}
	if page.Meta != "" {
		working.Meta = page.Meta
	}
	pageTotalChanged := page.Total > 0 && previousTotal > 0 && page.Total != previousTotal
	reconcileDue := false
	if page.HasMore && scopeNeedsPeriodicReconcile(working.Kind) {
		lastScan := scopeMetaTime(working.Meta, "lastFullScanAt")
		reconcileDue = lastScan.IsZero() || now.Sub(lastScan) >= zhihuUntotaledReconcileInterval
	}
	changed := previousFailed || fresh > 0 || listedTotalChanged || pageTotalChanged || reconcileDue

	// 首页已返回全部内容：这一页就是权威全量，直接按实际条目清理缺失项。
	if !page.HasMore {
		uniqueIDs := uniqueScopeItemIDs(headIDs)
		working.Loaded = len(uniqueIDs)
		working.HasMore = false
		working.NextCursor = page.NextCursor
		if strings.TrimSpace(working.NextCursor) == "" {
			working.NextCursor = firstScopeCursor(working.Kind)
		}
		if working.Total <= 0 {
			working.Total = len(uniqueIDs)
		}
		working.SyncedAt = &now
		working.LoadedAt = &now
		working.LastError = ""
		working.Meta = markScopeFullScan(working, now)
		if deleted, delErr := s.repo.DeleteMissingInScope(ctx, run.source, accountKey, working.ScopeKey, uniqueIDs); delErr != nil {
			working.LastError = fmt.Sprintf("清理已取消收藏失败：%v", delErr)
			if outcome != nil {
				outcome.Warnings = append(outcome.Warnings, fmt.Sprintf("清理「%s」已取消收藏失败：%v", working.Title, delErr))
			}
		} else if outcome != nil {
			outcome.Removed += int(deleted)
		}
		saved, saveErr := s.repo.UpsertScope(ctx, working)
		if saveErr != nil {
			return working, saveErr
		}
		if childErr := s.syncDiscoveredChildScopes(ctx, run, access, accountKey, saved, page.Children, now, depth, seen, prevByKey, outcome); childErr != nil {
			return saved, childErr
		}
		return saved, nil
	}

	// 多页范围但首页完全没变：跳过后续页面，保持已完整缓存状态。
	if !changed {
		working.SyncedAt = &now
		working.LastError = ""
		working.HasMore = false
		saved, saveErr := s.repo.UpsertScope(ctx, working)
		if saveErr != nil {
			return working, saveErr
		}
		if childErr := s.syncDiscoveredChildScopes(ctx, run, access, accountKey, saved, page.Children, now, depth, seen, prevByKey, outcome); childErr != nil {
			return saved, childErr
		}
		return saved, nil
	}

	// 有增删：只重扫这个变化了的收藏夹（首页已取，从下一页继续），收集当前完整条目集用于补齐/清理。
	cursor := strings.TrimSpace(page.NextCursor)
	if cursor == "" {
		return s.rollbackIncrementalScope(ctx, prev, working, now, fmt.Errorf("收藏夹「%s」缺少下一页游标", working.Title))
	}
	lastCursor := cursor
	ids := uniqueScopeItemIDs(headIDs)
	seenItemIDs := make(map[string]bool, len(ids))
	for _, id := range ids {
		seenItemIDs[id] = true
	}
	children := append([]model.FavoriteScope(nil), page.Children...)
	scanScope := working
	hasMore := page.HasMore
	for hasMore {
		scanScope.NextCursor = cursor
		nextPage, fetchErr := access.FetchPage(ctx, scanScope)
		if fetchErr != nil {
			return s.rollbackIncrementalScope(ctx, prev, working, now, fetchErr)
		}
		_, pageIDs, upsertErr := run.upsertScopeItems(ctx, &working, nextPage.Items)
		if upsertErr != nil {
			return working, fmt.Errorf("保存收藏失败: %w", upsertErr)
		}
		for _, id := range pageIDs {
			if !seenItemIDs[id] {
				seenItemIDs[id] = true
				ids = append(ids, id)
			}
		}
		if nextPage.Folder != "" {
			working.Folder = nextPage.Folder
		}
		if nextPage.Title != "" {
			working.Title = nextPage.Title
		}
		if nextPage.Total > 0 {
			working.Total = nextPage.Total
		}
		if nextPage.Meta != "" {
			working.Meta = nextPage.Meta
		}
		children = append(children, nextPage.Children...)
		if nextPage.NextCursor != "" {
			lastCursor = nextPage.NextCursor
		}
		if !nextPage.HasMore {
			break
		}
		next := strings.TrimSpace(nextPage.NextCursor)
		if next == "" || next == cursor {
			return s.rollbackIncrementalScope(ctx, prev, working, now, fmt.Errorf("收藏夹「%s」缺少下一页游标", working.Title))
		}
		cursor = next
	}
	working.Loaded = len(ids)
	working.HasMore = false
	working.NextCursor = lastCursor
	if working.Total <= 0 {
		working.Total = len(ids)
	}
	working.SyncedAt = &now
	working.LoadedAt = &now
	working.LastError = ""
	working.Meta = markScopeFullScan(working, now)
	if deleted, delErr := s.repo.DeleteMissingInScope(ctx, run.source, accountKey, working.ScopeKey, ids); delErr != nil {
		working.LastError = fmt.Sprintf("清理已取消收藏失败：%v", delErr)
		if outcome != nil {
			outcome.Warnings = append(outcome.Warnings, fmt.Sprintf("清理「%s」已取消收藏失败：%v", working.Title, delErr))
		}
	} else if outcome != nil {
		outcome.Removed += int(deleted)
	}
	saved, saveErr := s.repo.UpsertScope(ctx, working)
	if saveErr != nil {
		return working, saveErr
	}
	if childErr := s.syncDiscoveredChildScopes(ctx, run, access, accountKey, saved, children, now, depth, seen, prevByKey, outcome); childErr != nil {
		return saved, childErr
	}
	return saved, nil
}

func scopeNeedsPeriodicReconcile(kind string) bool {
	return kind == model.FavoriteScopeKindZhihuVoted || kind == model.FavoriteScopeKindZhihuSegments
}

// markScopeFullScan 在无平台总数的范围完成一次全量确认后记录时间，供下次增量判断是否到期。
func markScopeFullScan(scope model.FavoriteScope, now time.Time) string {
	if !scopeNeedsPeriodicReconcile(scope.Kind) {
		return scope.Meta
	}
	return setScopeMetaField(scope.Meta, "lastFullScanAt", now.UTC().Format(time.RFC3339))
}

func scopeMetaTime(raw, key string) time.Time {
	value := scopeMetaString(raw, key)
	if value == "" {
		return time.Time{}
	}
	parsed, err := time.Parse(time.RFC3339, value)
	if err != nil {
		return time.Time{}
	}
	return parsed
}

func scopeMetaString(raw, key string) string {
	if strings.TrimSpace(raw) == "" {
		return ""
	}
	var fields map[string]any
	if err := json.Unmarshal([]byte(raw), &fields); err != nil {
		return ""
	}
	if value, ok := fields[key].(string); ok {
		return value
	}
	return ""
}

func setScopeMetaField(raw, key, value string) string {
	fields := make(map[string]any)
	if strings.TrimSpace(raw) != "" {
		_ = json.Unmarshal([]byte(raw), &fields)
	}
	if fields == nil {
		fields = make(map[string]any)
	}
	fields[key] = value
	data, err := json.Marshal(fields)
	if err != nil {
		return raw
	}
	return string(data)
}

// rollbackIncrementalScope 在增量重扫（已取首页之后）失败时回滚进度字段，
// 保留旧游标与旧总数并写入 LastError；下一次同步看到 LastError 会再次重扫，不会把失败当成功。
func (s *favoriteService) rollbackIncrementalScope(
	ctx context.Context,
	prev model.FavoriteScope,
	working model.FavoriteScope,
	now time.Time,
	cause error,
) (model.FavoriteScope, error) {
	rollback := prev
	rollback.Folder = working.Folder
	rollback.Title = working.Title
	rollback.Meta = working.Meta
	rollback.UpdatedAt = now
	rollback.LastError = cause.Error()
	if saved, saveErr := s.repo.UpsertScope(ctx, rollback); saveErr == nil {
		return saved, cause
	} else {
		return rollback, saveErr
	}
}

func uniqueScopeItemIDs(ids []string) []string {
	if len(ids) == 0 {
		return []string{}
	}
	seen := make(map[string]bool, len(ids))
	result := make([]string, 0, len(ids))
	for _, raw := range ids {
		id := strings.TrimSpace(raw)
		if id == "" || seen[id] {
			continue
		}
		seen[id] = true
		result = append(result, id)
	}
	return result
}

// syncDiscoveredChildScopes 处理分页中发现的子范围（如 B站收藏夹内页里的合集）。
// 与顶层范围一样：新子范围先拉首页并落库，剩余页由后台补齐任务自动续拉。
func (s *favoriteService) syncDiscoveredChildScopes(
	ctx context.Context,
	run *progressiveRun,
	access favoriteScopeAccess,
	accountKey string,
	parent model.FavoriteScope,
	children []model.FavoriteScope,
	now time.Time,
	depth int,
	seen map[string]bool,
	prevByKey map[string]model.FavoriteScope,
	outcome *progressiveAccountOutcome,
) error {
	if depth >= 2 {
		return nil
	}
	for _, child := range children {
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
			child.Folder = parent.Folder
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
			// 已完整缓存的子合集同样只刷新首页核对变化，变了才重扫该合集。
			_, childErr = s.syncScopeIncremental(ctx, run, access, accountKey, child, prevChild, now, depth+1, seen, prevByKey, outcome)
		} else {
			_, childErr = s.syncScopeHead(ctx, run, access, accountKey, child, prevChild, hasPrevChild, now, depth+1, seen, prevByKey, outcome)
		}
		if childErr != nil {
			if errors.Is(childErr, ErrFavoriteRiskControl) {
				return childErr
			}
			if outcome != nil {
				outcome.Warnings = append(outcome.Warnings, fmt.Sprintf("合集「%s」：%v", child.Title, childErr))
			}
		} else if outcome != nil {
			outcome.Fetched++
		}
	}
	return nil
}
