package service

import (
	"context"
	"errors"
	"time"

	"github.com/kue02/krss/sdk/model"
)

// WithAutoBackfill 启用「首次同步后自动后台全量补齐」：
// 同步/刷新结束后由后台任务按持久化游标逐页拉取所有仍有剩余的收藏夹，限速由适配器节流控制；
// 触发平台风控时按来源冷却，冷却结束后自动继续（进程重启时也会从已落库游标续跑）。
// ctx 生命周期应覆盖服务运行期，服务退出时取消即可终止后台任务。
func (s *favoriteService) WithAutoBackfill(ctx context.Context) *favoriteService {
	s.backfillMu.Lock()
	s.autoBackfill = true
	s.backfillCtx = ctx
	s.backfillMu.Unlock()
	s.triggerAutoBackfill()
	return s
}

// WaitAutoBackfill 等待当前后台补齐任务退出（测试收尾/优雅退出用）。
func (s *favoriteService) WaitAutoBackfill() {
	s.backfillWG.Wait()
}

func (s *favoriteService) triggerAutoBackfill() {
	s.backfillMu.Lock()
	if !s.autoBackfill {
		s.backfillMu.Unlock()
		return
	}
	if s.backfillRunning {
		select {
		case s.backfillWake <- struct{}{}:
		default:
		}
		s.backfillMu.Unlock()
		return
	}
	ctx := s.backfillCtx
	if ctx == nil || ctx.Err() != nil {
		s.backfillMu.Unlock()
		return
	}
	s.backfillRunning = true
	s.backfillWG.Add(1)
	s.backfillMu.Unlock()
	go s.runAutoBackfill(ctx)
}

func (s *favoriteService) runAutoBackfill(ctx context.Context) {
	defer s.backfillWG.Done()
	skipped := make(map[int64]bool)
	for {
		if ctx.Err() != nil {
			s.stopAutoBackfill()
			return
		}
		scopeID, wait, ok, err := s.nextAutoBackfillScope(ctx, skipped)
		if err != nil {
			s.stopAutoBackfill()
			return
		}
		if !ok {
			if wait > 0 {
				timer := time.NewTimer(wait)
				select {
				case <-ctx.Done():
					timer.Stop()
					s.stopAutoBackfill()
					return
				case <-timer.C:
				case <-s.backfillWake:
					timer.Stop()
					skipped = make(map[int64]bool)
				}
				continue
			}
			// 没有待补齐范围：在锁内确认没有新的触发信号后再退出，避免「刚决定退出又来了同步」丢唤醒。
			s.backfillMu.Lock()
			select {
			case <-s.backfillWake:
				s.backfillMu.Unlock()
				skipped = make(map[int64]bool)
				continue
			default:
				s.backfillRunning = false
				s.backfillMu.Unlock()
				return
			}
		}
		if _, loadErr := s.loadMoreScope(ctx, scopeID, false); loadErr != nil {
			if ctx.Err() != nil {
				s.stopAutoBackfill()
				return
			}
			if errors.Is(loadErr, ErrFavoriteCooldown) {
				// 来源已进入冷却；下一轮会统一计算最近冷却结束时间并等待。
				continue
			}
			// 非风控错误（登录失效、平台范围消失等）本轮先跳过，交给下一次同步或用户点开重试；
			// 避免同一个坏范围把后台任务卡死。
			skipped[scopeID] = true
			continue
		}
	}
}

func (s *favoriteService) stopAutoBackfill() {
	s.backfillMu.Lock()
	s.backfillRunning = false
	s.backfillMu.Unlock()
}

// nextAutoBackfillScope 选出下一个要补齐的范围：
// 1. 用户刚点开的范围优先（优先加速）；
// 2. 其它按范围和持久化游标顺序推进；
// 3. 只剩冷却中的来源时返回需等待的时长，由后台任务睡眠后自动续跑。
func (s *favoriteService) nextAutoBackfillScope(ctx context.Context, skipped map[int64]bool) (int64, time.Duration, bool, error) {
	now := s.now()
	cooldownWait := func(source string) time.Duration {
		state := s.getSyncState(ctx, source)
		if state.CooldownUntil != nil && state.CooldownUntil.After(now) {
			return state.CooldownUntil.Sub(now)
		}
		return 0
	}
	var earliest time.Time
	noteWait := func(wait time.Duration) {
		if wait <= 0 {
			return
		}
		until := now.Add(wait)
		if earliest.IsZero() || until.Before(earliest) {
			earliest = until
		}
	}
	if priorityID := s.getPriorityScope(); priorityID > 0 && !skipped[priorityID] {
		scope, err := s.repo.GetScopeByID(ctx, priorityID)
		if err != nil {
			s.clearPriorityScope(priorityID)
		} else if scope.HasMore && scope.Kind != model.FavoriteScopeKindPublicFeed {
			if wait := cooldownWait(scope.Source); wait <= 0 {
				return scope.ID, 0, true, nil
			} else {
				noteWait(wait)
			}
		} else {
			s.clearPriorityScope(priorityID)
		}
	}
	scopes, err := s.repo.ListScopes(ctx, "", "")
	if err != nil {
		return 0, 0, false, err
	}
	for _, scope := range scopes {
		if !scope.HasMore || scope.Kind == model.FavoriteScopeKindPublicFeed || skipped[scope.ID] {
			continue
		}
		if wait := cooldownWait(scope.Source); wait > 0 {
			noteWait(wait)
			continue
		}
		return scope.ID, 0, true, nil
	}
	if earliest.IsZero() {
		return 0, 0, false, nil
	}
	wait := earliest.Sub(now)
	if wait < 100*time.Millisecond {
		wait = 100 * time.Millisecond
	}
	return 0, wait, false, nil
}

func (s *favoriteService) setPriorityScope(scopeID int64) {
	s.priorityMu.Lock()
	s.priorityScopeID = scopeID
	s.priorityMu.Unlock()
}

func (s *favoriteService) getPriorityScope() int64 {
	s.priorityMu.Lock()
	defer s.priorityMu.Unlock()
	return s.priorityScopeID
}

func (s *favoriteService) clearPriorityScope(scopeID int64) {
	s.priorityMu.Lock()
	if s.priorityScopeID == scopeID {
		s.priorityScopeID = 0
	}
	s.priorityMu.Unlock()
}
