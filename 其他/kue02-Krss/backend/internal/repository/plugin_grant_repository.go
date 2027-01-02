package repository

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"
)

// PluginGrant 一条「插件被授予了什么」的事实（迁移 51 的 plugin_grants 表）。
//
// 声明 ≠ 授权：manifest 里写的 permissions / network.hosts 只是**申请**，能不能用看这张表。
// 两条维度：
//   - kind = capability：能力词（entries:read / theme.write / network …），按宿主设施命名；
//   - kind = host：逐域名授权（network.hosts 里的具体域名，含 manifest 声明的 "*"）。
//
// source 记来源：migration = 旧版本升级播种留下的历史行，或 MigrateLegacyExternal 对旧内置
// 迁移插件自动落的授权（granted_by=legacy-migration）；user = 用户在插件页明确写过的授权。
// granted_at / granted_by 留痕。
type PluginGrant struct {
	PluginID  string
	Kind      string
	Value     string
	Source    string
	GrantedAt string
	GrantedBy string
}

const (
	// PluginGrantKindCapability 能力词授权。
	PluginGrantKindCapability = "capability"
	// PluginGrantKindHost 逐域名出网授权。
	PluginGrantKindHost = "host"
	// PluginGrantKindReplace 核心设施替换（Replaces）授权：插件接管某条宿主链路前必须显式同意。
	PluginGrantKindReplace = "replace"

	// PluginGrantSourceMigration 旧版本升级播种 / 旧内置插件自动迁移写入。
	PluginGrantSourceMigration = "migration"
	// PluginGrantSourceUser 用户在插件页明确写入。
	PluginGrantSourceUser = "user"
)

// PluginGrantState 一个插件的权限同意态（plugin_grant_state 表，迁移 52 加 consent 列）。
//
// Consent 是「用户已确认过的声明快照」规范化 JSON：
// `{"capabilities":[...],"hosts":[...],"replaces":[...]}`（replaces 缺省时省略）。
// 空串 = 还没确认过（首次启用要弹权限确认）。
type PluginGrantState struct {
	PluginID string
	Consent  string
}

// ErrPluginGrantInvalid 授权项不合规（kind / source 不在词表里，或值为空）。
var ErrPluginGrantInvalid = errors.New("plugin grant: invalid")

// PluginGrantRepository 插件授权的读写。权限边界在 service 层：这里只认 plugin_id 这个隔离位。
type PluginGrantRepository interface {
	// List 某个插件的全部授权行（按 kind、value 升序；插件没有授权返回空切片）。
	List(ctx context.Context, pluginID string) ([]PluginGrant, error)
	// ListAll 全部授权行（诊断用）。
	ListAll(ctx context.Context) ([]PluginGrant, error)
	// Sync 把某个插件的授权同步成 grants 这一份：
	// 不在 grants 里的行删掉（用户关掉的）；在 grants 里的行按调用方给的 source / granted_by 落库。
	Sync(ctx context.Context, pluginID string, grants []PluginGrant) error
	// SyncWithConsent 在同一事务里同步授权行并写同意快照（Sync + SetConsent 的原子版本）：
	// consent 为 nil 时保留既有同意态（部分 / 空保存不覆盖旧快照）；非 nil 时按传入 JSON 落库（空串清空）。
	// 授权行与同意态要么一起生效，要么一起回滚，不会出现授权已写、同意态没写的中间态。
	SyncWithConsent(ctx context.Context, pluginID string, grants []PluginGrant, consent *string) error
	// DeleteAll 删掉某个插件的全部授权行与同意态（卸载清残留；幂等，返回删了多少授权行）。
	DeleteAll(ctx context.Context, pluginID string) (int64, error)
	// SetConsent 写入「已确认声明快照」（规范化 JSON，空串表示清空）。
	SetConsent(ctx context.Context, pluginID, consentJSON string) error
	// GetConsent 读「已确认声明快照」；没有状态行返回空串（不报错）。
	GetConsent(ctx context.Context, pluginID string) (string, error)
	// States 全部同意态行（诊断 / 测试用）。
	States(ctx context.Context) ([]PluginGrantState, error)
}

type pluginGrantRepository struct {
	db *sql.DB
}

// NewPluginGrantRepository 构造插件授权仓储。
func NewPluginGrantRepository(db *sql.DB) PluginGrantRepository {
	return &pluginGrantRepository{db: db}
}

func validPluginGrantKind(kind string) bool {
	return kind == PluginGrantKindCapability || kind == PluginGrantKindHost || kind == PluginGrantKindReplace
}

func validPluginGrantSource(source string) bool {
	return source == PluginGrantSourceMigration || source == PluginGrantSourceUser
}

func validatePluginGrant(g PluginGrant) error {
	if strings.TrimSpace(g.PluginID) == "" || strings.TrimSpace(g.Value) == "" {
		return ErrPluginGrantInvalid
	}
	if !validPluginGrantKind(g.Kind) || !validPluginGrantSource(g.Source) {
		return ErrPluginGrantInvalid
	}
	return nil
}

func (r *pluginGrantRepository) List(ctx context.Context, pluginID string) ([]PluginGrant, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT plugin_id, kind, value, source, granted_at, granted_by
		FROM plugin_grants WHERE plugin_id = ? ORDER BY kind, value
	`, pluginID)
	if err != nil {
		return nil, err
	}
	return scanPluginGrants(rows)
}

func (r *pluginGrantRepository) ListAll(ctx context.Context) ([]PluginGrant, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT plugin_id, kind, value, source, granted_at, granted_by
		FROM plugin_grants ORDER BY plugin_id, kind, value
	`)
	if err != nil {
		return nil, err
	}
	return scanPluginGrants(rows)
}

func scanPluginGrants(rows *sql.Rows) ([]PluginGrant, error) {
	defer rows.Close()
	out := make([]PluginGrant, 0, 8)
	for rows.Next() {
		var g PluginGrant
		if err := rows.Scan(&g.PluginID, &g.Kind, &g.Value, &g.Source, &g.GrantedAt, &g.GrantedBy); err != nil {
			return nil, err
		}
		out = append(out, g)
	}
	return out, rows.Err()
}

func (r *pluginGrantRepository) Sync(ctx context.Context, pluginID string, grants []PluginGrant) error {
	if strings.TrimSpace(pluginID) == "" {
		return ErrPluginGrantInvalid
	}
	for _, g := range grants {
		if err := validatePluginGrant(g); err != nil {
			return err
		}
		if g.PluginID != pluginID {
			return ErrPluginGrantInvalid
		}
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	if err := syncGrantsTx(ctx, tx, pluginID, grants); err != nil {
		return err
	}
	return tx.Commit()
}

// syncGrantsTx 在调用方给的事务里同步授权行：删掉不在 grants 里的旧行，补齐 / 更新 grants 里的行。
func syncGrantsTx(ctx context.Context, tx *sql.Tx, pluginID string, grants []PluginGrant) error {
	keep := make(map[string]bool, len(grants))
	for _, g := range grants {
		keep[g.Kind+"\x00"+g.Value] = true
	}
	rows, err := tx.QueryContext(ctx, `SELECT kind, value FROM plugin_grants WHERE plugin_id = ?`, pluginID)
	if err != nil {
		return err
	}
	type kv struct{ kind, value string }
	var stale []kv
	for rows.Next() {
		var item kv
		if err := rows.Scan(&item.kind, &item.value); err != nil {
			rows.Close()
			return err
		}
		if !keep[item.kind+"\x00"+item.value] {
			stale = append(stale, item)
		}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return err
	}
	rows.Close()

	for _, item := range stale {
		if _, err := tx.ExecContext(ctx,
			`DELETE FROM plugin_grants WHERE plugin_id = ? AND kind = ? AND value = ?`,
			pluginID, item.kind, item.value); err != nil {
			return err
		}
	}
	now := time.Now().UTC().Format(time.RFC3339)
	for _, g := range grants {
		if _, err := tx.ExecContext(ctx, `
			INSERT INTO plugin_grants (plugin_id, kind, value, source, granted_at, granted_by)
			VALUES (?, ?, ?, ?, ?, ?)
			ON CONFLICT(plugin_id, kind, value) DO UPDATE SET
				source = excluded.source, granted_at = excluded.granted_at, granted_by = excluded.granted_by
		`, pluginID, g.Kind, g.Value, g.Source, now, g.GrantedBy); err != nil {
			return err
		}
	}
	return nil
}

func (r *pluginGrantRepository) SyncWithConsent(ctx context.Context, pluginID string, grants []PluginGrant, consent *string) error {
	if strings.TrimSpace(pluginID) == "" {
		return ErrPluginGrantInvalid
	}
	for _, g := range grants {
		if err := validatePluginGrant(g); err != nil {
			return err
		}
		if g.PluginID != pluginID {
			return ErrPluginGrantInvalid
		}
	}
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	if err := syncGrantsTx(ctx, tx, pluginID, grants); err != nil {
		return err
	}
	if consent != nil {
		if _, err := tx.ExecContext(ctx, `
			INSERT INTO plugin_grant_state (plugin_id, consent) VALUES (?, ?)
			ON CONFLICT(plugin_id) DO UPDATE SET consent = excluded.consent
		`, pluginID, *consent); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func (r *pluginGrantRepository) DeleteAll(ctx context.Context, pluginID string) (int64, error) {
	tx, err := r.db.BeginTx(ctx, nil)
	if err != nil {
		return 0, err
	}
	defer func() { _ = tx.Rollback() }()
	result, err := tx.ExecContext(ctx, `DELETE FROM plugin_grants WHERE plugin_id = ?`, pluginID)
	if err != nil {
		return 0, err
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return 0, err
	}
	// 同意态一起清：卸载后不留任何痕迹（重新安装 = 首次启用，要重新确认）。
	if _, err := tx.ExecContext(ctx, `DELETE FROM plugin_grant_state WHERE plugin_id = ?`, pluginID); err != nil {
		return 0, err
	}
	if err := tx.Commit(); err != nil {
		return 0, err
	}
	return affected, nil
}

func (r *pluginGrantRepository) SetConsent(ctx context.Context, pluginID, consentJSON string) error {
	if strings.TrimSpace(pluginID) == "" {
		return ErrPluginGrantInvalid
	}
	_, err := r.db.ExecContext(ctx, `
		INSERT INTO plugin_grant_state (plugin_id, consent) VALUES (?, ?)
		ON CONFLICT(plugin_id) DO UPDATE SET consent = excluded.consent
	`, pluginID, consentJSON)
	return err
}

func (r *pluginGrantRepository) GetConsent(ctx context.Context, pluginID string) (string, error) {
	var consent string
	err := r.db.QueryRowContext(ctx, `
		SELECT consent FROM plugin_grant_state WHERE plugin_id = ?
	`, pluginID).Scan(&consent)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	return consent, nil
}

func (r *pluginGrantRepository) States(ctx context.Context) ([]PluginGrantState, error) {
	rows, err := r.db.QueryContext(ctx, `
		SELECT plugin_id, consent FROM plugin_grant_state ORDER BY plugin_id
	`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]PluginGrantState, 0, 8)
	for rows.Next() {
		var st PluginGrantState
		if err := rows.Scan(&st.PluginID, &st.Consent); err != nil {
			return nil, err
		}
		out = append(out, st)
	}
	return out, rows.Err()
}
