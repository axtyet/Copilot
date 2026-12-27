package repository

import (
	"context"
	"database/sql"
	"errors"
	"time"
)

// PluginTaskRepository 异步任务记录仓储（迁移 78 的 plugin_tasks 表，P4-3）。
// 权限边界在 service 层：仓储只认 plugin_id 隔离位，不认识「谁在调」。
type PluginTaskRepository interface {
	// Create 写入一条任务记录（queued）。
	Create(ctx context.Context, task *PluginTask) error
	// Get 按 ID 取一条；不存在返回 ErrNotFound。
	Get(ctx context.Context, id string) (*PluginTask, error)
	// Update 回填状态 / 进度 / 结果 / 错误（终态同时写 finished_at）。
	Update(ctx context.Context, task *PluginTask) error
	// ListByPlugin 列一个插件的全部任务（按创建时间倒序）。
	ListByPlugin(ctx context.Context, pluginID string) ([]PluginTask, error)
	// ListActive 列仍在 queued / running 的任务（启动期孤儿收口用）。
	ListActive(ctx context.Context) ([]PluginTask, error)
	// DeleteByPlugin 删掉一个插件的全部任务（卸载清残留；幂等）。
	DeleteByPlugin(ctx context.Context, pluginID string) (int64, error)
}

// PluginTask 一条异步任务记录。
type PluginTask struct {
	ID         string
	PluginID   string
	Handler    string
	Status     string
	Progress   int
	Input      string
	Output     string
	Error      string
	CreatedAt  string
	UpdatedAt  string
	FinishedAt string
}

type pluginTaskRepository struct {
	db *sql.DB
}

func NewPluginTaskRepository(db *sql.DB) PluginTaskRepository {
	return &pluginTaskRepository{db: db}
}

func (r *pluginTaskRepository) Create(ctx context.Context, t *PluginTask) error {
	now := time.Now().UTC().Format(time.RFC3339)
	t.CreatedAt = now
	t.UpdatedAt = now
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO plugin_tasks (id, plugin_id, handler, status, progress, input, output, error, created_at, updated_at, finished_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '')
	`, t.ID, t.PluginID, t.Handler, t.Status, t.Progress, t.Input, t.Output, t.Error, t.CreatedAt, t.UpdatedAt)
	return err
}

func (r *pluginTaskRepository) Get(ctx context.Context, id string) (*PluginTask, error) {
	row := r.db.QueryRowContext(ctx, `
		SELECT id, plugin_id, handler, status, progress, input, output, error, created_at, updated_at, finished_at
		FROM plugin_tasks WHERE id = ?
	`, id)
	t, err := scanPluginTask(row)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	return t, err
}

func (r *pluginTaskRepository) Update(ctx context.Context, t *PluginTask) error {
	t.UpdatedAt = time.Now().UTC().Format(time.RFC3339)
	_, err := r.db.ExecContext(ctx, `
		UPDATE plugin_tasks
		SET status = ?, progress = ?, output = ?, error = ?, updated_at = ?, finished_at = ?
		WHERE id = ?
	`, t.Status, t.Progress, t.Output, t.Error, t.UpdatedAt, t.FinishedAt, t.ID)
	return err
}

func (r *pluginTaskRepository) ListByPlugin(ctx context.Context, pluginID string) ([]PluginTask, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT id, plugin_id, handler, status, progress, input, output, error, created_at, updated_at, finished_at
		FROM plugin_tasks WHERE plugin_id = ? ORDER BY created_at DESC, id DESC
	`, pluginID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanPluginTaskRows(rows)
}

func (r *pluginTaskRepository) ListActive(ctx context.Context) ([]PluginTask, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT id, plugin_id, handler, status, progress, input, output, error, created_at, updated_at, finished_at
		FROM plugin_tasks WHERE status IN ('queued', 'running')
	`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanPluginTaskRows(rows)
}

func (r *pluginTaskRepository) DeleteByPlugin(ctx context.Context, pluginID string) (int64, error) {
	res, err := r.db.ExecContext(ctx, `DELETE FROM plugin_tasks WHERE plugin_id = ?`, pluginID)
	if err != nil {
		return 0, err
	}
	return res.RowsAffected()
}

type scanner interface {
	Scan(dest ...any) error
}

func scanPluginTask(row scanner) (*PluginTask, error) {
	var t PluginTask
	err := row.Scan(&t.ID, &t.PluginID, &t.Handler, &t.Status, &t.Progress, &t.Input, &t.Output, &t.Error, &t.CreatedAt, &t.UpdatedAt, &t.FinishedAt)
	if err != nil {
		return nil, err
	}
	return &t, nil
}

func scanPluginTaskRows(rows *sql.Rows) ([]PluginTask, error) {
	var out []PluginTask
	for rows.Next() {
		t, err := scanPluginTask(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, *t)
	}
	return out, rows.Err()
}
