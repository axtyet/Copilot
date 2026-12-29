package service_test

import (
	"context"
	"database/sql"
	"errors"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/mock"
	"krss/backend/internal/service"
)

func newFeedServiceForStats(ctrl *gomock.Controller) (service.FeedService, *mock.MockFeedRepository) {
	mockFeeds := mock.NewMockFeedRepository(ctrl)
	svc := service.NewFeedService(
		mockFeeds,
		mock.NewMockFolderRepository(ctrl),
		mock.NewMockEntryRepository(ctrl),
		nil, nil, nil, nil, nil,
	)
	return svc, mockFeeds
}

func TestFeedService_GetStats_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc, mockFeeds := newFeedServiceForStats(ctrl)

	latest := time.Date(2026, 12, 28, 8, 30, 0, 123456789, time.UTC)
	mockFeeds.EXPECT().GetByID(gomock.Any(), int64(42)).Return(model.Feed{ID: 42, Title: "F"}, nil)
	mockFeeds.EXPECT().GetStats(gomock.Any(), int64(42), gomock.Any()).Return(repository.FeedStats{
		LatestEntryAt: &latest,
		RecentCount:   342,
		WeeklyCounts:  [4]int{12, 16, 20, 24},
	}, nil)

	stats, err := svc.GetStats(context.Background(), 42)
	require.NoError(t, err)
	require.NotNil(t, stats.LatestEntryAt)
	require.Equal(t, "2026-12-28T08:30:00Z", *stats.LatestEntryAt)
	// 342 / 28 = 12.214… → 12.2
	require.Equal(t, 12.2, stats.EntriesPerDay)
	require.Equal(t, [4]int{12, 16, 20, 24}, stats.WeeklyCounts)
}

func TestFeedService_GetStats_NoEntries(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc, mockFeeds := newFeedServiceForStats(ctrl)

	mockFeeds.EXPECT().GetByID(gomock.Any(), int64(7)).Return(model.Feed{ID: 7}, nil)
	mockFeeds.EXPECT().GetStats(gomock.Any(), int64(7), gomock.Any()).Return(repository.FeedStats{}, nil)

	stats, err := svc.GetStats(context.Background(), 7)
	require.NoError(t, err)
	require.Nil(t, stats.LatestEntryAt)
	require.Equal(t, 0.0, stats.EntriesPerDay)
	require.Equal(t, [4]int{}, stats.WeeklyCounts)
}

// 日均固定保留 1 位小数（四舍五入）。
func TestFeedService_GetStats_EntriesPerDayRounding(t *testing.T) {
	cases := []struct {
		recent int
		want   float64
	}{
		{0, 0},
		{1, 0},    // 0.0357 → 0.0
		{7, 0.3},  // 0.25 → 0.3
		{14, 0.5}, // 0.5
		{27, 1},   // 0.964 → 1.0
		{342, 12.2},
		{348, 12.4}, // 12.428 → 12.4
	}
	for _, tc := range cases {
		ctrl := gomock.NewController(t)
		svc, mockFeeds := newFeedServiceForStats(ctrl)
		mockFeeds.EXPECT().GetByID(gomock.Any(), int64(1)).Return(model.Feed{ID: 1}, nil)
		mockFeeds.EXPECT().GetStats(gomock.Any(), int64(1), gomock.Any()).Return(repository.FeedStats{
			RecentCount: tc.recent,
		}, nil)
		stats, err := svc.GetStats(context.Background(), 1)
		require.NoError(t, err)
		require.Equal(t, tc.want, stats.EntriesPerDay, "recent=%d", tc.recent)
		ctrl.Finish()
	}
}

func TestFeedService_GetStats_FeedNotFound(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc, mockFeeds := newFeedServiceForStats(ctrl)

	mockFeeds.EXPECT().GetByID(gomock.Any(), int64(404)).Return(model.Feed{}, sql.ErrNoRows)

	_, err := svc.GetStats(context.Background(), 404)
	require.ErrorIs(t, err, service.ErrNotFound)
}

func TestFeedService_GetStats_RepositoryError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	svc, mockFeeds := newFeedServiceForStats(ctrl)

	mockFeeds.EXPECT().GetByID(gomock.Any(), int64(9)).Return(model.Feed{ID: 9}, nil)
	mockFeeds.EXPECT().GetStats(gomock.Any(), int64(9), gomock.Any()).Return(repository.FeedStats{}, errors.New("db down"))

	_, err := svc.GetStats(context.Background(), 9)
	require.Error(t, err)
	require.Contains(t, err.Error(), "db down")
}