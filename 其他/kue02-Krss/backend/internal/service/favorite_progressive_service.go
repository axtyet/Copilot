package service

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
)

var (
	// ErrFavoriteCooldown 平台风控后的冷却期内不允许继续同步 / 拉下一页。
	ErrFavoriteCooldown = errors.New("收藏同步冷却中")
	// ErrFavoriteScopeNotFound 分页抓取范围不存在（可能已被清理或账号被删除）。
	ErrFavoriteScopeNotFound = errors.New("收藏夹范围不存在")
)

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
	// 这里按当前仍存在的公开账号过滤，并清掉孤儿范围记录（已同步的收藏条目保留，不随记录一并删）。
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
		CooldownUntil:  cooldown,
		UpdatedAt:     updatedAt,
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
	// 插件来源：范围续拉派发桥接 scope_page，不进内置渐进适配器。
	if isPluginFavoriteSource(scope.Source) {
		return s.loadMorePluginScope(ctx, scope)
	}
	return FavoriteScopeLoadResult{}, fmt.Errorf("%w: 该范围不支持继续加载", ErrFavoriteScopeNotFound)
}
