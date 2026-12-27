//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/pkg/snowflake"
)

type FolderRepository interface {
	Create(ctx context.Context, name string, parentID *int64, folderType string) (model.Folder, error)
	GetByID(ctx context.Context, id int64) (model.Folder, error)
	FindByName(ctx context.Context, name string, parentID *int64) (*model.Folder, error)
	List(ctx context.Context) ([]model.Folder, error)
	Update(ctx context.Context, id int64, name string, parentID *int64) (model.Folder, error)
	// UpdateSortOrder 只更新单条文件夹的拖动排序值（迁移 39），不碰名称/父级/类型。
	UpdateSortOrder(ctx context.Context, id int64, sortOrder int64) error
	UpdateType(ctx context.Context, id int64, folderType string) error
	// UpdateProxyOverride 只写代理覆盖两列（迁移 26）：mode nil = 跟随父级文件夹链 → 全局。
	UpdateProxyOverride(ctx context.Context, id int64, mode *model.ProxyMode, cfg *model.ProxyOverrideConfig) error
	Delete(ctx context.Context, id int64) error
}

type folderRepository struct {
	db dbtx
}

func NewFolderRepository(db dbtx) FolderRepository {
	return &folderRepository{db: db}
}

func (r *folderRepository) Create(ctx context.Context, name string, parentID *int64, folderType string) (model.Folder, error) {
	id := snowflake.NextID()
	now := time.Now().UTC()
	if folderType == "" {
		folderType = "article"
	}
	// sort_order 取同父容器最大值 +1，新文件夹排到末尾（而不是恒为 0 挤到最前）。
	_, err := r.db.ExecContext(
		ctx,
		`INSERT INTO folders (id, name, parent_id, type, created_at, updated_at, sort_order)
		 VALUES (?, ?, ?, ?, ?, ?, COALESCE((SELECT MAX(sort_order) + 1 FROM folders WHERE parent_id IS ?), 0))`,
		id,
		name,
		nullableInt64(parentID),
		folderType,
		formatTime(now),
		formatTime(now),
		nullableInt64(parentID),
	)
	if err != nil {
		return model.Folder{}, fmt.Errorf("create folder: %w", err)
	}

	var sortOrder int
	if err := r.db.QueryRowContext(ctx, `SELECT sort_order FROM folders WHERE id = ?`, id).Scan(&sortOrder); err != nil {
		return model.Folder{}, fmt.Errorf("read folder sort order: %w", err)
	}

	return model.Folder{
		ID:        id,
		Name:      name,
		ParentID:  parentID,
		Type:      folderType,
		CreatedAt: now,
		UpdatedAt: now,
		SortOrder: sortOrder,
	}, nil
}

func (r *folderRepository) GetByID(ctx context.Context, id int64) (model.Folder, error) {
	row := r.db.QueryRowContext(ctx, `SELECT id, name, parent_id, type, created_at, updated_at, proxy_mode, proxy_config, sort_order FROM folders WHERE id = ?`, id)

	var folder model.Folder
	var parentID sql.NullInt64
	var folderType sql.NullString
	var createdAt string
	var updatedAt string
	var proxyMode sql.NullInt64
	var proxyConfig sql.NullString
	if err := row.Scan(&folder.ID, &folder.Name, &parentID, &folderType, &createdAt, &updatedAt, &proxyMode, &proxyConfig, &folder.SortOrder); err != nil {
		return model.Folder{}, fmt.Errorf("get folder: %w", err)
	}
	if parentID.Valid {
		folder.ParentID = &parentID.Int64
	}
	if folderType.Valid {
		folder.Type = folderType.String
	} else {
		folder.Type = "article"
	}
	folder.ProxyMode = parseProxyMode(proxyMode)
	folder.ProxyConfig = parseProxyConfig(proxyConfig)
	var err error
	folder.CreatedAt, err = parseTime(createdAt)
	if err != nil {
		return model.Folder{}, fmt.Errorf("parse folder created_at: %w", err)
	}
	folder.UpdatedAt, err = parseTime(updatedAt)
	if err != nil {
		return model.Folder{}, fmt.Errorf("parse folder updated_at: %w", err)
	}

	return folder, nil
}

func (r *folderRepository) FindByName(ctx context.Context, name string, parentID *int64) (*model.Folder, error) {
	query := `SELECT id, name, parent_id, type, created_at, updated_at, proxy_mode, proxy_config, sort_order FROM folders WHERE name = ? AND parent_id IS NULL`
	args := []interface{}{name}
	if parentID != nil {
		query = `SELECT id, name, parent_id, type, created_at, updated_at, proxy_mode, proxy_config, sort_order FROM folders WHERE name = ? AND parent_id = ?`
		args = []interface{}{name, *parentID}
	}

	row := r.db.QueryRowContext(ctx, query, args...)
	var folder model.Folder
	var parent sql.NullInt64
	var folderType sql.NullString
	var createdAt string
	var updatedAt string
	var proxyMode sql.NullInt64
	var proxyConfig sql.NullString
	if err := row.Scan(&folder.ID, &folder.Name, &parent, &folderType, &createdAt, &updatedAt, &proxyMode, &proxyConfig, &folder.SortOrder); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("find folder: %w", err)
	}
	if parent.Valid {
		folder.ParentID = &parent.Int64
	}
	if folderType.Valid {
		folder.Type = folderType.String
	} else {
		folder.Type = "article"
	}
	folder.ProxyMode = parseProxyMode(proxyMode)
	folder.ProxyConfig = parseProxyConfig(proxyConfig)
	var err error
	folder.CreatedAt, err = parseTime(createdAt)
	if err != nil {
		return nil, fmt.Errorf("parse folder created_at: %w", err)
	}
	folder.UpdatedAt, err = parseTime(updatedAt)
	if err != nil {
		return nil, fmt.Errorf("parse folder updated_at: %w", err)
	}

	return &folder, nil
}

func (r *folderRepository) List(ctx context.Context) ([]model.Folder, error) {
	rows, err := r.db.QueryContext(ctx, `SELECT id, name, parent_id, type, created_at, updated_at, proxy_mode, proxy_config, sort_order FROM folders ORDER BY sort_order, name`)
	if err != nil {
		return nil, fmt.Errorf("list folders: %w", err)
	}
	defer rows.Close()

	var folders []model.Folder
	for rows.Next() {
		var folder model.Folder
		var parentID sql.NullInt64
		var folderType sql.NullString
		var createdAt string
		var updatedAt string
		var proxyMode sql.NullInt64
		var proxyConfig sql.NullString
		if err := rows.Scan(&folder.ID, &folder.Name, &parentID, &folderType, &createdAt, &updatedAt, &proxyMode, &proxyConfig, &folder.SortOrder); err != nil {
			return nil, fmt.Errorf("scan folder: %w", err)
		}
		if parentID.Valid {
			folder.ParentID = &parentID.Int64
		}
		if folderType.Valid {
			folder.Type = folderType.String
		} else {
			folder.Type = "article"
		}
		folder.ProxyMode = parseProxyMode(proxyMode)
		folder.ProxyConfig = parseProxyConfig(proxyConfig)
		folder.CreatedAt, err = parseTime(createdAt)
		if err != nil {
			return nil, fmt.Errorf("parse folder created_at: %w", err)
		}
		folder.UpdatedAt, err = parseTime(updatedAt)
		if err != nil {
			return nil, fmt.Errorf("parse folder updated_at: %w", err)
		}
		folders = append(folders, folder)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate folders: %w", err)
	}

	return folders, nil
}

func (r *folderRepository) Update(ctx context.Context, id int64, name string, parentID *int64) (model.Folder, error) {
	now := time.Now().UTC()
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE folders SET name = ?, parent_id = ?, updated_at = ? WHERE id = ?`,
		name,
		nullableInt64(parentID),
		formatTime(now),
		id,
	)
	if err != nil {
		return model.Folder{}, fmt.Errorf("update folder: %w", err)
	}

	return r.GetByID(ctx, id)
}

// UpdateSortOrder 只更新单条文件夹的拖动排序值（迁移 39）。
func (r *folderRepository) UpdateSortOrder(ctx context.Context, id int64, sortOrder int64) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE folders SET sort_order = ?, updated_at = ? WHERE id = ?`,
		sortOrder,
		formatTime(time.Now()),
		id,
	)
	if err != nil {
		return fmt.Errorf("update folder sort order: %w", err)
	}
	return nil
}

func (r *folderRepository) UpdateType(ctx context.Context, id int64, folderType string) error {
	_, err := r.db.ExecContext(
		ctx,
		`UPDATE folders SET type = ?, updated_at = ? WHERE id = ?`,
		folderType,
		formatTime(time.Now()),
		id,
	)
	return err
}

// UpdateProxyOverride 只写代理覆盖两列（文件夹级）：mode nil = 跟随父级文件夹链，config nil = 用全局那套。
func (r *folderRepository) UpdateProxyOverride(ctx context.Context, id int64, mode *model.ProxyMode, cfg *model.ProxyOverrideConfig) error {
	proxyConfig, err := marshalProxyConfig(cfg)
	if err != nil {
		return fmt.Errorf("marshal folder proxy config: %w", err)
	}
	_, err = r.db.ExecContext(
		ctx,
		`UPDATE folders SET proxy_mode = ?, proxy_config = ?, updated_at = ? WHERE id = ?`,
		nullableProxyMode(mode),
		proxyConfig,
		formatTime(time.Now()),
		id,
	)
	return err
}

func (r *folderRepository) Delete(ctx context.Context, id int64) error {
	if _, err := r.db.ExecContext(ctx, `DELETE FROM folders WHERE id = ?`, id); err != nil {
		return fmt.Errorf("delete folder: %w", err)
	}
	return nil
}
