//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"database/sql"
	"time"

	"github.com/kue02/krss/sdk/model"
)

// AIEntryBriefRepository 条目页「一句话摘要」缓存（迁移 49）。
// 主键 (entry_id, language)：短句按目标语言缓存，跨设备共用。
type AIEntryBriefRepository interface {
	Get(ctx context.Context, entryID int64, language string) (*model.EntryBrief, error)
	// GetBatch 批量读，只返回有记录的条目；去重 + 200 条上限。
	GetBatch(ctx context.Context, entryIDs []int64, language string) (map[int64]model.EntryBrief, error)
	// Save 落盘生成好的一句话（status=ready，清空 error）。
	Save(ctx context.Context, entryID int64, language, brief, provider, modelName string) error
	// UpsertStatus 只写状态与所用模型，不动已有 brief（生成中 / 失败时用）。
	UpsertStatus(ctx context.Context, entryID int64, language, status, errMsg, provider, modelName string) error
	DeleteByEntryID(ctx context.Context, entryID int64) error
	DeleteAll(ctx context.Context) (int64, error)
}

const aiEntryBriefBatchLimit = 200

type aiEntryBriefRepository struct {
	db dbtx
}

func NewAIEntryBriefRepository(db dbtx) AIEntryBriefRepository {
	return &aiEntryBriefRepository{db: db}
}

func (r *aiEntryBriefRepository) Get(ctx context.Context, entryID int64, language string) (*model.EntryBrief, error) {
	row := r.db.QueryRowContext(
		ctx,
		`SELECT entry_id, language, brief, status, error, provider, model, updated_at
		 FROM ai_entry_briefs WHERE entry_id = ? AND language = ?`,
		entryID, language,
	)

	var b model.EntryBrief
	var updatedAt string
	err := row.Scan(&b.EntryID, &b.Language, &b.Brief, &b.Status, &b.Error, &b.Provider, &b.Model, &updatedAt)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	b.UpdatedAt, _ = parseTime(updatedAt)
	return &b, nil
}

func (r *aiEntryBriefRepository) GetBatch(ctx context.Context, entryIDs []int64, language string) (map[int64]model.EntryBrief, error) {
	result := make(map[int64]model.EntryBrief)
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
		if len(ids) >= aiEntryBriefBatchLimit {
			break
		}
	}

	query := `SELECT entry_id, language, brief, status, error, provider, model, updated_at
	          FROM ai_entry_briefs WHERE language = ? AND entry_id IN (`
	args := make([]interface{}, 0, len(ids)+1)
	args = append(args, language)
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
		var b model.EntryBrief
		var updatedAt string
		if err := rows.Scan(&b.EntryID, &b.Language, &b.Brief, &b.Status, &b.Error, &b.Provider, &b.Model, &updatedAt); err != nil {
			return nil, err
		}
		b.UpdatedAt, _ = parseTime(updatedAt)
		result[b.EntryID] = b
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return result, nil
}

func (r *aiEntryBriefRepository) Save(ctx context.Context, entryID int64, language, brief, provider, modelName string) error {
	now := formatTime(time.Now())
	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO ai_entry_briefs (entry_id, language, brief, status, error, provider, model, updated_at)
		 VALUES (?, ?, ?, 'ready', '', ?, ?, ?)
		 ON CONFLICT(entry_id, language) DO UPDATE SET
		   brief = excluded.brief,
		   status = 'ready',
		   error = '',
		   provider = excluded.provider,
		   model = excluded.model,
		   updated_at = excluded.updated_at`,
		entryID, language, brief, provider, modelName, now,
	)
	return err
}

func (r *aiEntryBriefRepository) UpsertStatus(ctx context.Context, entryID int64, language, status, errMsg, provider, modelName string) error {
	now := formatTime(time.Now())
	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO ai_entry_briefs (entry_id, language, brief, status, error, provider, model, updated_at)
		 VALUES (?, ?, '', ?, ?, ?, ?, ?)
		 ON CONFLICT(entry_id, language) DO UPDATE SET
		   status = excluded.status,
		   error = excluded.error,
		   provider = excluded.provider,
		   model = excluded.model,
		   updated_at = excluded.updated_at`,
		entryID, language, status, errMsg, provider, modelName, now,
	)
	return err
}

func (r *aiEntryBriefRepository) DeleteByEntryID(ctx context.Context, entryID int64) error {
	_, err := r.db.ExecContext(ctx, `DELETE FROM ai_entry_briefs WHERE entry_id = ?`, entryID)
	return err
}

func (r *aiEntryBriefRepository) DeleteAll(ctx context.Context) (int64, error) {
	result, err := r.db.ExecContext(ctx, `DELETE FROM ai_entry_briefs`)
	if err != nil {
		return 0, err
	}
	return result.RowsAffected()
}
