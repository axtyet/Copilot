package repository

import (
	"context"
	"database/sql"
	"sort"
	"time"
)

// MaxPluginNetUserHosts 每插件用户显式放行的主机（完整 origin）条数上限。
// 与 manifest.network.hosts 是两套来源：声明由插件给、用户主机由用户在插件页显式新增。
const MaxPluginNetUserHosts = 50

// PluginNetHostRepository 插件网络代抓的「用户显式放行主机」仓储（迁移 82 的
// plugin_net_user_hosts 表）。origin 是归一化后的完整来源（scheme://host[:port]），
// 归一化 / 校验 / 上限判断在 service 层；仓储只做按主键的幂等读写与级联清理。
type PluginNetHostRepository interface {
	// List 返回某插件的全部用户放行 origin（按字典序升序）。
	List(ctx context.Context, pluginID string) ([]string, error)
	// Add 写入一条用户放行 origin；主键冲突视为已存在（幂等，不报错）。
	Add(ctx context.Context, pluginID, origin string) error
	// Remove 删除一条；目标不存在返回 ErrNotFound。
	Remove(ctx context.Context, pluginID, origin string) error
	// DeleteAll 清掉某插件的全部用户放行主机（卸载插件时级联清理），返回受影响行数。
	DeleteAll(ctx context.Context, pluginID string) (int64, error)
	// Count 某插件当前的用户放行主机条数（上限判断用）。
	Count(ctx context.Context, pluginID string) (int, error)
}

type pluginNetHostRepository struct {
	db *sql.DB
}

// NewPluginNetHostRepository 构造用户放行主机仓储。
func NewPluginNetHostRepository(db *sql.DB) PluginNetHostRepository {
	return &pluginNetHostRepository{db: db}
}

func (r *pluginNetHostRepository) List(ctx context.Context, pluginID string) ([]string, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT origin FROM plugin_net_user_hosts WHERE plugin_id = ? ORDER BY origin ASC
	`, pluginID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	out := make([]string, 0)
	for rows.Next() {
		var origin string
		if err := rows.Scan(&origin); err != nil {
			return nil, err
		}
		out = append(out, origin)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	sort.Strings(out)
	return out, nil
}

func (r *pluginNetHostRepository) Add(ctx context.Context, pluginID, origin string) error {
	now := time.Now().UTC().Format(time.RFC3339)
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO plugin_net_user_hosts (plugin_id, origin, created_at)
		VALUES (?, ?, ?)
		ON CONFLICT(plugin_id, origin) DO NOTHING
	`, pluginID, origin, now)
	return err
}

func (r *pluginNetHostRepository) Remove(ctx context.Context, pluginID, origin string) error {
	result, err := r.db.ExecContext(ctx, `
		DELETE FROM plugin_net_user_hosts WHERE plugin_id = ? AND origin = ?
	`, pluginID, origin)
	if err != nil {
		return err
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return err
	}
	if affected == 0 {
		return ErrNotFound
	}
	return nil
}

func (r *pluginNetHostRepository) DeleteAll(ctx context.Context, pluginID string) (int64, error) {
	result, err := r.db.ExecContext(ctx, `
		DELETE FROM plugin_net_user_hosts WHERE plugin_id = ?
	`, pluginID)
	if err != nil {
		return 0, err
	}
	return result.RowsAffected()
}

func (r *pluginNetHostRepository) Count(ctx context.Context, pluginID string) (int, error) {
	var count int
	err := r.db.QueryRowContext(ctx, `
		SELECT COUNT(*) FROM plugin_net_user_hosts WHERE plugin_id = ?
	`, pluginID).Scan(&count)
	if err != nil {
		return 0, err
	}
	return count, nil
}

