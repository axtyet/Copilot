//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"time"

	"github.com/kue02/krss/sdk/model"
)

// 阅读判定仓储的批量/列表上限（阅读判定层 v1 §1.2）。
const (
	decisionBatchLimit    = 200
	decisionListMaxLimit  = 2000
)

// EntryAIDecisionRepository 条目阅读判定结果（迁移 50）。
type EntryAIDecisionRepository interface {
	// Save 写入/覆盖一条判定（entry_id 主键，ON CONFLICT 覆盖）。
	Save(ctx context.Context, decision model.EntryAIDecision) error
	// GetByEntryIDs 批量取已落库的判定；去重 + 200 条上限，没有记录的条目不出现在结果里。
	GetByEntryIDs(ctx context.Context, entryIDs []int64) (map[int64]model.EntryAIDecision, error)
	// ListUndecidedOrStale 取「没有判定记录 或 profile_hash != 当前 hash」的条目 id，
	// 按 published_at DESC, id DESC；limit<=0 返回空，超过上限按上限截断。
	ListUndecidedOrStale(ctx context.Context, profileHash string, limit int) ([]int64, error)
	// CountByHash 统计当前画像 hash 下已有判定记录的条数。
	CountByHash(ctx context.Context, profileHash string) (int, error)
}

type entryAIDecisionRepository struct {
	db dbtx
}

func NewEntryAIDecisionRepository(db dbtx) EntryAIDecisionRepository {
	return &entryAIDecisionRepository{db: db}
}

func (r *entryAIDecisionRepository) Save(ctx context.Context, d model.EntryAIDecision) error {
	now := formatTime(time.Now())
	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO entry_ai_decision
			(entry_id, want, skip_prob, confidence, model, profile_hash, topic, decided_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?)
		 ON CONFLICT(entry_id) DO UPDATE SET
		   want = excluded.want,
		   skip_prob = excluded.skip_prob,
		   confidence = excluded.confidence,
		   model = excluded.model,
		   profile_hash = excluded.profile_hash,
		   topic = excluded.topic,
		   decided_at = excluded.decided_at`,
		d.EntryID, d.Want, d.SkipProb, d.Confidence, d.Model, d.ProfileHash, d.Topic, now,
	)
	return err
}

func (r *entryAIDecisionRepository) GetByEntryIDs(ctx context.Context, entryIDs []int64) (map[int64]model.EntryAIDecision, error) {
	result := make(map[int64]model.EntryAIDecision)
	if len(entryIDs) == 0 {
		return result, nil
	}
	seen := make(map[int64]struct{}, len(entryIDs))
	ids := make([]int64, 0, len(entryIDs))
	for _, id := range entryIDs {
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
		if len(ids) >= decisionBatchLimit {
			break
		}
	}

	query := `SELECT entry_id, want, skip_prob, confidence, model, profile_hash, topic, decided_at
		          FROM entry_ai_decision WHERE entry_id IN (`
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
		return nil, err
	}
	defer rows.Close()

	for rows.Next() {
		var (
			d                 model.EntryAIDecision
			decidedAtStr      string
		)
		if err := rows.Scan(
			&d.EntryID, &d.Want, &d.SkipProb, &d.Confidence,
			&d.Model, &d.ProfileHash, &d.Topic, &decidedAtStr,
		); err != nil {
			return nil, err
		}
		d.DecidedAt, _ = parseTime(decidedAtStr)
		result[d.EntryID] = d
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return result, nil
}

// ListUndecidedOrStale 未判定（LEFT JOIN 不到）或画像 hash 与当前不一致的条目；
// 已判定且 hash 相同的视为最新，不再重复判定。
func (r *entryAIDecisionRepository) ListUndecidedOrStale(ctx context.Context, profileHash string, limit int) ([]int64, error) {
	if limit <= 0 {
		return []int64{}, nil
	}
	if limit > decisionListMaxLimit {
		limit = decisionListMaxLimit
	}
	rows, err := r.db.QueryContext(ctx,
		`SELECT e.id
		   FROM entries e
		   LEFT JOIN entry_ai_decision d ON d.entry_id = e.id
		  WHERE d.entry_id IS NULL OR d.profile_hash <> ?
		  ORDER BY e.published_at DESC, e.id DESC
		  LIMIT ?`,
		profileHash, limit,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	result := make([]int64, 0, limit)
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		result = append(result, id)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return result, nil
}

func (r *entryAIDecisionRepository) CountByHash(ctx context.Context, profileHash string) (int, error) {
	var count int
	err := r.db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM entry_ai_decision WHERE profile_hash = ?`,
		profileHash,
	).Scan(&count)
	return count, err
}
