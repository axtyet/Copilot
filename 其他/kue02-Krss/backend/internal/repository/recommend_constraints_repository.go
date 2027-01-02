package repository

import (
	"context"
	"database/sql"
	"fmt"
	"time"
)

// RecommendConstraint 一条「少看约束」（tag / author / feed 三维度，软降权 ×0.5）。
type RecommendConstraint struct {
	ID        int64
	Dimension string
	Value     string
	Label     string
	CreatedAt string
	ExpiresAt string
}

// RecommendConstraintRepository 少看约束存储。
type RecommendConstraintRepository interface {
	// ListActive 返回所有生效中约束（未撤销且未过期），按 created_at DESC。
	ListActive(ctx context.Context, now time.Time) ([]RecommendConstraint, error)
	// Upsert 同 dimension+value 存在未撤销记录时刷新 expires_at / label；否则插入新行。
	Upsert(ctx context.Context, c RecommendConstraint, now time.Time, ttl time.Duration) (RecommendConstraint, error)
	// Revoke 撤销指定约束；不存在返回 sql.ErrNoRows 语义由调用方判定。
	Revoke(ctx context.Context, id int64, now time.Time) error
	// ActiveSets 生效中约束按维度聚合成 value → label 映射，供打分链确定性匹配与诊断展示。
	ActiveSets(ctx context.Context, now time.Time) (map[string]map[string]string, error)
}

type recommendConstraintRepository struct {
	db dbtx
}

func NewRecommendConstraintRepository(db dbtx) RecommendConstraintRepository {
	return &recommendConstraintRepository{db: db}
}

func (r *recommendConstraintRepository) ListActive(ctx context.Context, now time.Time) ([]RecommendConstraint, error) {
	rows, err := r.db.QueryContext(ctx,
		`SELECT id, dimension, value, label, created_at, expires_at
		   FROM recommend_constraints
		  WHERE revoked_at IS NULL AND expires_at > ?
		  ORDER BY created_at DESC, id DESC`,
		formatTime(now),
	)
	if err != nil {
		return nil, fmt.Errorf("list active recommend constraints: %w", err)
	}
	defer rows.Close()
	out := make([]RecommendConstraint, 0)
	for rows.Next() {
		var c RecommendConstraint
		if err := rows.Scan(&c.ID, &c.Dimension, &c.Value, &c.Label, &c.CreatedAt, &c.ExpiresAt); err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

func (r *recommendConstraintRepository) Upsert(ctx context.Context, c RecommendConstraint, now time.Time, ttl time.Duration) (RecommendConstraint, error) {
	nowRaw := formatTime(now)
	expiresRaw := formatTime(now.Add(ttl))
	tx, err := beginTx(ctx, r.db)
	if err != nil {
		return RecommendConstraint{}, err
	}
	defer func() { _ = tx.Rollback() }()

	var id int64
	createdAt := nowRaw
	err = tx.QueryRowContext(ctx,
		`SELECT id, created_at FROM recommend_constraints
		  WHERE dimension = ? AND value = ? AND revoked_at IS NULL`,
		c.Dimension, c.Value,
	).Scan(&id, &createdAt)
	switch {
	case err == sql.ErrNoRows:
		res, insErr := tx.ExecContext(ctx,
			`INSERT INTO recommend_constraints (dimension, value, label, created_at, expires_at, revoked_at)
			 VALUES (?, ?, ?, ?, ?, NULL)`,
			c.Dimension, c.Value, c.Label, nowRaw, expiresRaw,
		)
		if insErr != nil {
			return RecommendConstraint{}, fmt.Errorf("insert recommend constraint: %w", insErr)
		}
		newID, idErr := res.LastInsertId()
		if idErr != nil {
			return RecommendConstraint{}, idErr
		}
		id = newID
	case err != nil:
		return RecommendConstraint{}, fmt.Errorf("lookup recommend constraint: %w", err)
	default:
		if _, updErr := tx.ExecContext(ctx,
			`UPDATE recommend_constraints SET label = ?, expires_at = ? WHERE id = ?`,
			c.Label, expiresRaw, id,
		); updErr != nil {
			return RecommendConstraint{}, fmt.Errorf("refresh recommend constraint: %w", updErr)
		}
	}
	if err := tx.Commit(); err != nil {
		return RecommendConstraint{}, err
	}
	return RecommendConstraint{
		ID: id, Dimension: c.Dimension, Value: c.Value, Label: c.Label,
		CreatedAt: createdAt, ExpiresAt: expiresRaw,
	}, nil
}

func (r *recommendConstraintRepository) Revoke(ctx context.Context, id int64, now time.Time) error {
	res, err := r.db.ExecContext(ctx,
		`UPDATE recommend_constraints SET revoked_at = ? WHERE id = ? AND revoked_at IS NULL`,
		formatTime(now), id,
	)
	if err != nil {
		return fmt.Errorf("revoke recommend constraint: %w", err)
	}
	n, err := res.RowsAffected()
	if err != nil {
		return err
	}
	if n == 0 {
		return sql.ErrNoRows
	}
	return nil
}

func (r *recommendConstraintRepository) ActiveSets(ctx context.Context, now time.Time) (map[string]map[string]string, error) {
	rows, err := r.db.QueryContext(ctx,
		`SELECT dimension, value, label FROM recommend_constraints
		  WHERE revoked_at IS NULL AND expires_at > ?`,
		formatTime(now),
	)
	if err != nil {
		return nil, fmt.Errorf("active recommend constraint sets: %w", err)
	}
	defer rows.Close()
	out := map[string]map[string]string{}
	for rows.Next() {
		var dimension, value, label string
		if err := rows.Scan(&dimension, &value, &label); err != nil {
			return nil, err
		}
		if out[dimension] == nil {
			out[dimension] = map[string]string{}
		}
		out[dimension][value] = label
	}
	return out, rows.Err()
}

var _ RecommendConstraintRepository = (*recommendConstraintRepository)(nil)
