package service

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"krss/backend/internal/repository"
)

const (
	// recommendationImpressionsMaxIDs 单次曝光上报最多条数（一屏一次批量上报）。
	recommendationImpressionsMaxIDs = 200
	// recommendationDwellMaxMs 单次停留累计上限（10 分钟），挡住异常长挂机数据污染 P75。
	recommendationDwellMaxMs = 10 * 60 * 1000
)

// RecommendationSignalService 推荐隐式反馈：曝光批量上报与条目停留时长累计。
type RecommendationSignalService interface {
	RecordImpressions(ctx context.Context, entryIDs []int64) (int, error)
	AddDwell(ctx context.Context, entryID int64, dwellMs int64) error
}

type recommendationSignalService struct {
	signals repository.RecommendationRepository
	entries repository.EntryRepository
	now     func() time.Time
}

func NewRecommendationSignalService(signals repository.RecommendationRepository, entries repository.EntryRepository) RecommendationSignalService {
	return &recommendationSignalService{signals: signals, entries: entries, now: time.Now}
}

func (s *recommendationSignalService) RecordImpressions(ctx context.Context, entryIDs []int64) (int, error) {
	seen := make(map[int64]bool, len(entryIDs))
	ids := make([]int64, 0, len(entryIDs))
	for _, id := range entryIDs {
		if id <= 0 {
			return 0, ErrInvalid
		}
		if seen[id] {
			continue
		}
		seen[id] = true
		ids = append(ids, id)
	}
	if len(ids) == 0 {
		return 0, ErrInvalid
	}
	if len(ids) > recommendationImpressionsMaxIDs {
		ids = ids[:recommendationImpressionsMaxIDs]
	}
	if err := s.signals.RecordImpressions(ctx, ids, s.now()); err != nil {
		return 0, err
	}
	return len(ids), nil
}

func (s *recommendationSignalService) AddDwell(ctx context.Context, entryID int64, dwellMs int64) error {
	if entryID <= 0 || dwellMs <= 0 || dwellMs > recommendationDwellMaxMs {
		return ErrInvalid
	}
	if s.entries != nil {
		if _, err := s.entries.GetByID(ctx, entryID); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrNotFound
			}
			return err
		}
	}
	return s.signals.AddDwell(ctx, entryID, dwellMs, s.now())
}
