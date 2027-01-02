package repository

import (
	"context"
	"database/sql"
	"fmt"
	"time"
)

// ProfileLearnRun 一次画像学习快照：稳定画像 + 短期变化 + 样本/漂移报告 JSON，支持历史查看与回滚。
type ProfileLearnRun struct {
	ID         int64
	RanAt      string
	Trigger    string // auto / manual / backfill / rollback
	Learned    string
	ShortTerm  string
	ReportJSON string
	CreatedAt  time.Time
}

// ProfileHistoryRepository 画像学习历史存储。
type ProfileHistoryRepository interface {
	SaveProfileLearnRun(ctx context.Context, run ProfileLearnRun) (int64, error)
	ListProfileLearnRuns(ctx context.Context, limit int) ([]ProfileLearnRun, error)
	GetProfileLearnRun(ctx context.Context, id int64) (*ProfileLearnRun, error)
}

type profileHistoryRepository struct {
	db dbtx
}

func NewProfileHistoryRepository(db dbtx) ProfileHistoryRepository {
	return &profileHistoryRepository{db: db}
}

func (r *profileHistoryRepository) SaveProfileLearnRun(ctx context.Context, run ProfileLearnRun) (int64, error) {
	now := time.Now()
	if run.CreatedAt.IsZero() {
		run.CreatedAt = now
	}
	if run.RanAt == "" {
		run.RanAt = now.UTC().Format(time.RFC3339)
	}
	if run.Trigger == "" {
		run.Trigger = "auto"
	}
	if run.ReportJSON == "" {
		run.ReportJSON = "{}"
	}
	res, err := r.db.ExecContext(ctx,
		`INSERT INTO profile_learn_runs (ran_at, trigger, learned, short_term, report, created_at)
		 VALUES (?, ?, ?, ?, ?, ?)`,
		run.RanAt, run.Trigger, run.Learned, run.ShortTerm, run.ReportJSON, formatTime(run.CreatedAt),
	)
	if err != nil {
		return 0, fmt.Errorf("save profile learn run: %w", err)
	}
	id, err := res.LastInsertId()
	if err != nil {
		return 0, fmt.Errorf("profile learn run id: %w", err)
	}
	return id, nil
}

func (r *profileHistoryRepository) ListProfileLearnRuns(ctx context.Context, limit int) ([]ProfileLearnRun, error) {
	if limit <= 0 || limit > 100 {
		limit = 20
	}
	rows, err := r.db.QueryContext(ctx,
		`SELECT id, ran_at, trigger, learned, short_term, report, created_at
		   FROM profile_learn_runs
		  ORDER BY ran_at DESC, id DESC
		  LIMIT ?`, limit,
	)
	if err != nil {
		return nil, fmt.Errorf("list profile learn runs: %w", err)
	}
	defer rows.Close()
	out := make([]ProfileLearnRun, 0, limit)
	for rows.Next() {
		var run ProfileLearnRun
		var createdRaw string
		if err := rows.Scan(&run.ID, &run.RanAt, &run.Trigger, &run.Learned, &run.ShortTerm, &run.ReportJSON, &createdRaw); err != nil {
			return nil, err
		}
		if t, perr := parseTime(createdRaw); perr == nil {
			run.CreatedAt = t
		}
		out = append(out, run)
	}
	return out, rows.Err()
}

func (r *profileHistoryRepository) GetProfileLearnRun(ctx context.Context, id int64) (*ProfileLearnRun, error) {
	var run ProfileLearnRun
	var createdRaw string
	err := r.db.QueryRowContext(ctx,
		`SELECT id, ran_at, trigger, learned, short_term, report, created_at
		   FROM profile_learn_runs WHERE id = ?`, id,
	).Scan(&run.ID, &run.RanAt, &run.Trigger, &run.Learned, &run.ShortTerm, &run.ReportJSON, &createdRaw)
	if err != nil {
		if err == sql.ErrNoRows {
			return nil, nil
		}
		return nil, fmt.Errorf("get profile learn run: %w", err)
	}
	if t, perr := parseTime(createdRaw); perr == nil {
		run.CreatedAt = t
	}
	return &run, nil
}

var _ ProfileHistoryRepository = (*profileHistoryRepository)(nil)
