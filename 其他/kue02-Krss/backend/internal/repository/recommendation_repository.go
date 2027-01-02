package repository

import (
	"context"
	"database/sql"
	"fmt"
	"sort"
	"time"
)

// EntrySignal 推荐视图的隐式反馈信号（迁移 95）：曝光次数 / 最近曝光时间 / 累计停留毫秒。
type EntrySignal struct {
	EntryID     int64
	ShownCount  int
	LastShownAt *time.Time
	DwellMs     int64
}

// TopicActivityStat 某判定主题的历史互动汇总：用于「回访槽」识别 14 天无互动但此前高互动的主题。
type TopicActivityStat struct {
	Topic             string
	LastInteractionAt *time.Time
	HighInteractions  int
}

// RecommendationRepository 推荐信号与偏好相关查询（entry_signals）。
type RecommendationRepository interface {
	RecordImpressions(ctx context.Context, entryIDs []int64, at time.Time) error
	AddDwell(ctx context.Context, entryID int64, dwellMs int64, at time.Time) error
	GetEntrySignals(ctx context.Context, entryIDs []int64) (map[int64]EntrySignal, error)
	// DwellP75 返回有计时样本（>=3s）的条数与 P75；样本数 < 200 时调用方不启用 P75。
	DwellSampleStats(ctx context.Context) (sampleCount int, p75Ms float64, err error)
	// FeedCreatedAts 各订阅创建时间（新源试用槽用）。
	FeedCreatedAts(ctx context.Context, feedIDs []int64) (map[int64]time.Time, error)
	// TopicActivityStats 每个判定主题最后一次互动时间与高互动（星标/读完/感兴趣）次数。
	TopicActivityStats(ctx context.Context) ([]TopicActivityStat, error)
	// DislikedQualityCategories 被用户标「不感兴趣」的条目的质量分类（探索槽避开）。
	DislikedQualityCategories(ctx context.Context) (map[string]bool, error)
}

type recommendationRepository struct {
	db dbtx
}

func NewRecommendationRepository(db dbtx) RecommendationRepository {
	return &recommendationRepository{db: db}
}

func (r *recommendationRepository) RecordImpressions(ctx context.Context, entryIDs []int64, at time.Time) error {
	ids := uniquePositiveIDs(entryIDs)
	if len(ids) == 0 {
		return nil
	}
	now := formatTime(at)
	tx, err := beginTx(ctx, r.db)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	for _, id := range ids {
		// 只给仍存在的条目记账；外键开启前也不因已删条目报错。
		if _, err := tx.ExecContext(ctx,
			`INSERT INTO entry_signals (entry_id, shown_count, last_shown_at, dwell_ms)
			 SELECT id, 1, ?, 0 FROM entries WHERE id = ?
			 ON CONFLICT(entry_id) DO UPDATE SET
			   shown_count = shown_count + 1,
			   last_shown_at = excluded.last_shown_at`,
			now, id,
		); err != nil {
			return fmt.Errorf("record impression: %w", err)
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	return nil
}

func (r *recommendationRepository) AddDwell(ctx context.Context, entryID int64, dwellMs int64, at time.Time) error {
	if entryID <= 0 || dwellMs <= 0 {
		return nil
	}
	if at.IsZero() {
		at = time.Now()
	}
	_, err := r.db.ExecContext(ctx,
		`INSERT INTO entry_signals (entry_id, shown_count, last_shown_at, dwell_ms, last_dwell_at)
		 SELECT id, 0, NULL, ?, ? FROM entries WHERE id = ?
		 ON CONFLICT(entry_id) DO UPDATE SET
		   dwell_ms = dwell_ms + excluded.dwell_ms,
		   last_dwell_at = CASE
		     WHEN last_dwell_at IS NULL OR julianday(excluded.last_dwell_at) > julianday(last_dwell_at)
		     THEN excluded.last_dwell_at ELSE last_dwell_at END`,
		dwellMs, formatTime(at), entryID,
	)
	if err != nil {
		return fmt.Errorf("add dwell: %w", err)
	}
	return nil
}

func (r *recommendationRepository) GetEntrySignals(ctx context.Context, entryIDs []int64) (map[int64]EntrySignal, error) {
	out := make(map[int64]EntrySignal)
	ids := uniquePositiveIDs(entryIDs)
	if len(ids) == 0 {
		return out, nil
	}
	query := `SELECT entry_id, shown_count, last_shown_at, dwell_ms FROM entry_signals WHERE entry_id IN (`
	args := make([]interface{}, 0, len(ids))
	for i, id := range ids {
		if i > 0 {
			query += ","
		}
		query += "?"
		args = append(args, id)
	}
	query += ")"
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("get entry signals: %w", err)
	}
	defer rows.Close()
	for rows.Next() {
		var (
			sig       EntrySignal
			lastShown sql.NullString
		)
		if err := rows.Scan(&sig.EntryID, &sig.ShownCount, &lastShown, &sig.DwellMs); err != nil {
			return nil, err
		}
		if lastShown.Valid && lastShown.String != "" {
			if t, perr := parseTime(lastShown.String); perr == nil {
				sig.LastShownAt = &t
			}
		}
		out[sig.EntryID] = sig
	}
	return out, rows.Err()
}

func (r *recommendationRepository) DwellSampleStats(ctx context.Context) (int, float64, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT dwell_ms FROM entry_signals WHERE dwell_ms >= 3000 ORDER BY dwell_ms ASC`)
	if err != nil {
		return 0, 0, fmt.Errorf("dwell sample stats: %w", err)
	}
	defer rows.Close()
	values := make([]int64, 0, 256)
	for rows.Next() {
		var v int64
		if err := rows.Scan(&v); err != nil {
			return 0, 0, err
		}
		values = append(values, v)
	}
	if err := rows.Err(); err != nil {
		return 0, 0, err
	}
	n := len(values)
	if n == 0 {
		return 0, 0, nil
	}
	// 最近秩法取 P75：不插值，避免小样本被平均值拖动。
	idx := int(float64(n-1) * 0.75)
	return n, float64(values[idx]), nil
}

func (r *recommendationRepository) FeedCreatedAts(ctx context.Context, feedIDs []int64) (map[int64]time.Time, error) {
	out := make(map[int64]time.Time)
	ids := uniquePositiveIDs(feedIDs)
	if len(ids) == 0 {
		return out, nil
	}
	query := `SELECT id, created_at FROM feeds WHERE id IN (`
	args := make([]interface{}, 0, len(ids))
	for i, id := range ids {
		if i > 0 {
			query += ","
		}
		query += "?"
		args = append(args, id)
	}
	query += ")"
	rows, err := r.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("feed created ats: %w", err)
	}
	defer rows.Close()
	for rows.Next() {
		var (
			id  int64
			raw string
		)
		if err := rows.Scan(&id, &raw); err != nil {
			return nil, err
		}
		if t, perr := parseTime(raw); perr == nil {
			out[id] = t
		}
	}
	return out, rows.Err()
}

func (r *recommendationRepository) TopicActivityStats(ctx context.Context) ([]TopicActivityStat, error) {
	rows, err := r.db.QueryContext(ctx,
		`SELECT TRIM(d.topic),
		        MAX(COALESCE(e.opened_at, e.updated_at, e.created_at)),
		        SUM(CASE WHEN e.starred = 1 OR e.read_completed = 1 OR e.interested = 1 OR e.more_like = 1 THEN 1 ELSE 0 END)
		   FROM entries e
		   INNER JOIN entry_ai_decision d ON d.entry_id = e.id
		  WHERE TRIM(d.topic) != ''
		  GROUP BY TRIM(d.topic)`,
	)
	if err != nil {
		return nil, fmt.Errorf("topic activity stats: %w", err)
	}
	defer rows.Close()
	out := make([]TopicActivityStat, 0)
	for rows.Next() {
		var (
			stat TopicActivityStat
			raw  sql.NullString
			high sql.NullInt64
		)
		if err := rows.Scan(&stat.Topic, &raw, &high); err != nil {
			return nil, err
		}
		if raw.Valid && raw.String != "" {
			if t, perr := parseTime(raw.String); perr == nil {
				stat.LastInteractionAt = &t
			}
		}
		if high.Valid {
			stat.HighInteractions = int(high.Int64)
		}
		out = append(out, stat)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].Topic < out[j].Topic })
	return out, nil
}

func (r *recommendationRepository) DislikedQualityCategories(ctx context.Context) (map[string]bool, error) {
	rows, err := r.db.QueryContext(ctx,
		`SELECT DISTINCT TRIM(q.category)
		   FROM entries e
		   INNER JOIN entry_ai_quality q ON q.entry_id = e.id
		  WHERE e.not_interested = 1 AND TRIM(q.category) != ''`,
	)
	if err != nil {
		return nil, fmt.Errorf("disliked quality categories: %w", err)
	}
	defer rows.Close()
	out := make(map[string]bool)
	for rows.Next() {
		var category string
		if err := rows.Scan(&category); err != nil {
			return nil, err
		}
		out[category] = true
	}
	return out, rows.Err()
}

// beginTx 把可选的 *sql.DB 包成事务；仓库测试里 dbtx 通常是 *sql.DB。
type sqlTxStarter interface {
	BeginTx(ctx context.Context, opts *sql.TxOptions) (*sql.Tx, error)
}

func beginTx(ctx context.Context, db dbtx) (*sql.Tx, error) {
	starter, ok := db.(sqlTxStarter)
	if !ok {
		return nil, fmt.Errorf("repository db does not support transactions")
	}
	return starter.BeginTx(ctx, nil)
}

func uniquePositiveIDs(ids []int64) []int64 {
	seen := make(map[int64]struct{}, len(ids))
	out := make([]int64, 0, len(ids))
	for _, id := range ids {
		if id <= 0 {
			continue
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		out = append(out, id)
	}
	return out
}
