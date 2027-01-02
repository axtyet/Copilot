//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"database/sql"
	"encoding/json"
	"time"

	"github.com/kue02/krss/sdk/model"
)

// FavoriteAIRepository 收藏 AI 译文 / 摘要缓存的读写。
type FavoriteAIRepository interface {
	// GetTranslation 取某语言的译文缓存；无缓存返回 (nil, nil)。
	GetTranslation(ctx context.Context, favoriteID int64, language string) (*model.FavoriteAITranslation, error)
	// SaveTranslation 覆盖写入某语言译文。
	SaveTranslation(ctx context.Context, favoriteID int64, language, sourceHash, title, summary, content string) error
	// GetSummary 取某语言的摘要缓存；无缓存返回 (nil, nil)。
	GetSummary(ctx context.Context, favoriteID int64, language string) (*model.FavoriteAISummary, error)
	// SaveSummary 覆盖写入某语言摘要。
	SaveSummary(ctx context.Context, favoriteID int64, language, sourceHash, summary string) error
	// DeleteByFavoriteIDs 删除指定收藏的 AI 缓存（单条删除 / 批量删除路径调用）。
	DeleteByFavoriteIDs(ctx context.Context, ids []int64) error
}

type favoriteAIRepository struct {
	db dbtx
}

func NewFavoriteAIRepository(db dbtx) FavoriteAIRepository {
	return &favoriteAIRepository{db: db}
}

func (r *favoriteAIRepository) GetTranslation(ctx context.Context, favoriteID int64, language string) (*model.FavoriteAITranslation, error) {
	row := r.db.QueryRowContext(ctx,
		`SELECT favorite_id, language, source_hash, title, summary, content, updated_at
		 FROM favorite_ai_translations WHERE favorite_id = ? AND language = ?`,
		favoriteID, language,
	)
	var out model.FavoriteAITranslation
	if err := row.Scan(&out.FavoriteID, &out.Language, &out.SourceHash, &out.Title, &out.Summary, &out.Content, &out.UpdatedAt); err == sql.ErrNoRows {
		return nil, nil
	} else if err != nil {
		return nil, err
	}
	return &out, nil
}

func (r *favoriteAIRepository) SaveTranslation(ctx context.Context, favoriteID int64, language, sourceHash, title, summary, content string) error {
	updatedAt := formatTime(time.Now().UTC())
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO favorite_ai_translations (favorite_id, language, source_hash, title, summary, content, updated_at)
		VALUES (?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(favorite_id, language) DO UPDATE SET
			source_hash = excluded.source_hash,
			title       = excluded.title,
			summary     = excluded.summary,
			content     = excluded.content,
			updated_at  = excluded.updated_at
	`, favoriteID, language, sourceHash, title, summary, content, updatedAt)
	return err
}

func (r *favoriteAIRepository) GetSummary(ctx context.Context, favoriteID int64, language string) (*model.FavoriteAISummary, error) {
	row := r.db.QueryRowContext(ctx,
		`SELECT favorite_id, language, source_hash, summary, updated_at
		 FROM favorite_ai_summaries WHERE favorite_id = ? AND language = ?`,
		favoriteID, language,
	)
	var out model.FavoriteAISummary
	if err := row.Scan(&out.FavoriteID, &out.Language, &out.SourceHash, &out.Summary, &out.UpdatedAt); err == sql.ErrNoRows {
		return nil, nil
	} else if err != nil {
		return nil, err
	}
	return &out, nil
}

func (r *favoriteAIRepository) SaveSummary(ctx context.Context, favoriteID int64, language, sourceHash, summary string) error {
	updatedAt := formatTime(time.Now().UTC())
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO favorite_ai_summaries (favorite_id, language, source_hash, summary, updated_at)
		VALUES (?, ?, ?, ?, ?)
		ON CONFLICT(favorite_id, language) DO UPDATE SET
			source_hash = excluded.source_hash,
			summary     = excluded.summary,
			updated_at  = excluded.updated_at
	`, favoriteID, language, sourceHash, summary, updatedAt)
	return err
}

func (r *favoriteAIRepository) DeleteByFavoriteIDs(ctx context.Context, ids []int64) error {
	if len(ids) == 0 {
		return nil
	}
	payload, err := json.Marshal(ids)
	if err != nil {
		return err
	}
	if _, err := r.db.ExecContext(ctx, `
		DELETE FROM favorite_ai_translations WHERE favorite_id IN (SELECT value FROM json_each(?))
	`, payload); err != nil {
		return err
	}
	_, err = r.db.ExecContext(ctx, `
		DELETE FROM favorite_ai_summaries WHERE favorite_id IN (SELECT value FROM json_each(?))
	`, payload)
	return err
}
