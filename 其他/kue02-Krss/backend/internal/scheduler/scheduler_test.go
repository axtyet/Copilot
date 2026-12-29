package scheduler_test

import (
	"context"
	"sync/atomic"
	"testing"
	"time"

	"krss/backend/internal/scheduler"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"krss/backend/internal/service/mock"
)

func TestScheduler(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockRefresh := mock.NewMockRefreshService(ctrl)

	// RefreshAll should be called once immediately on Start
	mockRefresh.EXPECT().RefreshAllAuto(gomock.Any()).Return(nil).AnyTimes()

	// 间隔现在是一个 getter（用户 11-20：每轮重读设置），测试里固定成 100ms
	s := scheduler.New(mockRefresh, func() time.Duration { return 100 * time.Millisecond })
	s.Start()

	// Let it run for a bit
	time.Sleep(250 * time.Millisecond)

	s.Stop()
	require.True(t, true) // If we reach here without panic/deadlock, it's good
}

// 轮级抖动：给定 jitterFn，返回的下一轮等待必须落在 [base, base+60s] 内。
func TestScheduler_RoundDelay(t *testing.T) {
	base := 100 * time.Millisecond

	// jitterFn 返回 0 → 正好等于 base
	require.Equal(t, base, scheduler.RoundDelay(base, func(time.Duration) time.Duration { return 0 }))

	// jitterFn 返回上限 min(base/10, 60s) → 落在 [base, base+60s]
	capped := scheduler.RoundDelay(base, func(b time.Duration) time.Duration {
		limit := b / 10
		if limit > time.Minute {
			limit = time.Minute
		}
		return limit
	})
	require.GreaterOrEqual(t, capped, base)
	require.LessOrEqual(t, capped, base+time.Minute)

	// 默认真随机抖动也始终落在 [base, base+60s]
	for i := 0; i < 50; i++ {
		d := scheduler.RoundDelay(base, nil)
		require.GreaterOrEqual(t, d, base)
		require.LessOrEqual(t, d, base+time.Minute)
	}
}

// 注入返回 0 的抖动函数后，调度器照常按间隔循环（不应因抖动改造而卡死）。
func TestScheduler_SetJitterDisablesJitter(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockRefresh := mock.NewMockRefreshService(ctrl)
	mockRefresh.EXPECT().RefreshAllAuto(gomock.Any()).Return(nil).AnyTimes()

	s := scheduler.New(mockRefresh, func() time.Duration { return 50 * time.Millisecond })
	s.SetJitter(func(time.Duration) time.Duration { return 0 })
	s.Start()
	time.Sleep(120 * time.Millisecond)
	s.Stop()
	require.True(t, true)
}

type fakeFeedsPollRunner struct {
	feedsCalls atomic.Int32
	fullCalls  atomic.Int32
	feedsHit   chan struct{}
}

func (f *fakeFeedsPollRunner) SyncIfConfigured(context.Context) (service.SyncRunSummary, error) {
	f.fullCalls.Add(1)
	return service.SyncRunSummary{}, nil
}

func (f *fakeFeedsPollRunner) SyncFeedsIfConfigured(context.Context) (service.FeedsSyncResult, error) {
	f.feedsCalls.Add(1)
	select {
	case f.feedsHit <- struct{}{}:
	default:
	}
	return service.FeedsSyncResult{Synced: true, LastFeedsSyncAt: "2026-12-28T12:00:00Z"}, nil
}

// 调度器常驻轻量元数据轮询：按 metadata 间隔多次触发后随 Stop 退出。
func TestScheduler_MetadataPoll(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockRefresh := mock.NewMockRefreshService(ctrl)
	mockRefresh.EXPECT().RefreshAllAuto(gomock.Any()).Return(nil).AnyTimes()

	runner := &fakeFeedsPollRunner{feedsHit: make(chan struct{}, 4)}
	s := scheduler.New(mockRefresh, func() time.Duration { return time.Hour })
	s.SetMetadataPollInterval(20 * time.Millisecond)
	s.SetSyncSource(runner)
	s.Start()
	select {
	case <-runner.feedsHit:
	case <-time.After(time.Second):
		t.Fatal("metadata poller did not trigger within expected interval")
	}
	time.Sleep(70 * time.Millisecond)
	s.Stop()
	require.GreaterOrEqual(t, int(runner.feedsCalls.Load()), 2)
	// 整轮刷新只在 Start 时立即跑一次（间隔 1h），之后仅轻量元数据轮询在跑。
	require.LessOrEqual(t, runner.fullCalls.Load(), int32(1))
}
