//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package repository

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/pkg/snowflake"
)

// 域名级代理规则（迁移 45）。
//
// 读取端**每轮现读**（与代理设置一致，改完立刻生效），因此不给它做缓存；
// 规则数量按量级只有几十条，一次 ListEnabled 的开销可忽略。
type ProxyRuleRepository interface {
	List(ctx context.Context) ([]model.ProxyRule, error)
	// ListEnabled 只取启用的规则，供出网路径按 host 匹配。
	ListEnabled(ctx context.Context) ([]model.ProxyRule, error)
	GetByID(ctx context.Context, id int64) (model.ProxyRule, error)
	Create(ctx context.Context, rule model.ProxyRule) (model.ProxyRule, error)
	Update(ctx context.Context, id int64, rule model.ProxyRule) (model.ProxyRule, error)
	Delete(ctx context.Context, id int64) error
}

// ErrRulePatternExists 同一 pattern（大小写不敏感）已存在；service 把它翻成 409。
var ErrRulePatternExists = errors.New("proxy rule pattern already exists")

type proxyRuleRepository struct {
	db dbtx
}

func NewProxyRuleRepository(db dbtx) ProxyRuleRepository {
	return &proxyRuleRepository{db: db}
}

func (r *proxyRuleRepository) List(ctx context.Context) ([]model.ProxyRule, error) {
	return r.list(ctx, false)
}

func (r *proxyRuleRepository) ListEnabled(ctx context.Context) ([]model.ProxyRule, error) {
	return r.list(ctx, true)
}

func (r *proxyRuleRepository) list(ctx context.Context, enabledOnly bool) ([]model.ProxyRule, error) {
	query := `SELECT id, pattern, mode, proxy_config, enabled, sort_order, created_at, updated_at FROM proxy_rules`
	if enabledOnly {
		query += ` WHERE enabled = 1`
	}
	query += ` ORDER BY sort_order ASC, id ASC`
	rows, err := r.db.QueryContext(ctx, query)
	if err != nil {
		return nil, fmt.Errorf("list proxy rules: %w", err)
	}
	defer rows.Close()

	var out []model.ProxyRule
	for rows.Next() {
		rule, err := scanProxyRule(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, rule)
	}
	return out, rows.Err()
}

func (r *proxyRuleRepository) GetByID(ctx context.Context, id int64) (model.ProxyRule, error) {
	row := r.db.QueryRowContext(ctx, `SELECT id, pattern, mode, proxy_config, enabled, sort_order, created_at, updated_at FROM proxy_rules WHERE id = ?`, id)
	rule, err := scanProxyRule(row)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.ProxyRule{}, ErrNotFound
		}
		return model.ProxyRule{}, fmt.Errorf("get proxy rule: %w", err)
	}
	return rule, nil
}

func (r *proxyRuleRepository) Create(ctx context.Context, rule model.ProxyRule) (model.ProxyRule, error) {
	id := snowflake.NextID()
	now := time.Now().UTC()
	cfg, err := marshalProxyConfig(rule.Config)
	if err != nil {
		return model.ProxyRule{}, fmt.Errorf("marshal proxy rule config: %w", err)
	}
	if _, err := r.db.ExecContext(ctx, `
		INSERT INTO proxy_rules (id, pattern, mode, proxy_config, enabled, sort_order, created_at, updated_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)
	`, id, rule.Pattern, rule.Mode, cfg, ruleBoolToInt(rule.Enabled), rule.SortOrder, formatTime(now), formatTime(now)); err != nil {
		if isUniqueConstraintError(err) {
			return model.ProxyRule{}, ErrRulePatternExists
		}
		return model.ProxyRule{}, fmt.Errorf("create proxy rule: %w", err)
	}
	return model.ProxyRule{
		ID:        id,
		Pattern:   rule.Pattern,
		Mode:      rule.Mode,
		Config:    rule.Config,
		Enabled:   rule.Enabled,
		SortOrder: rule.SortOrder,
		CreatedAt: now,
		UpdatedAt: now,
	}, nil
}

func (r *proxyRuleRepository) Update(ctx context.Context, id int64, rule model.ProxyRule) (model.ProxyRule, error) {
	cfg, err := marshalProxyConfig(rule.Config)
	if err != nil {
		return model.ProxyRule{}, fmt.Errorf("marshal proxy rule config: %w", err)
	}
	now := time.Now().UTC()
	res, err := r.db.ExecContext(ctx, `
		UPDATE proxy_rules SET pattern = ?, mode = ?, proxy_config = ?, enabled = ?, sort_order = ?, updated_at = ?
		WHERE id = ?
	`, rule.Pattern, rule.Mode, cfg, ruleBoolToInt(rule.Enabled), rule.SortOrder, formatTime(now), id)
	if err != nil {
		if isUniqueConstraintError(err) {
			return model.ProxyRule{}, ErrRulePatternExists
		}
		return model.ProxyRule{}, fmt.Errorf("update proxy rule: %w", err)
	}
	if affected, err := res.RowsAffected(); err == nil && affected == 0 {
		return model.ProxyRule{}, ErrNotFound
	}
	return r.GetByID(ctx, id)
}

func (r *proxyRuleRepository) Delete(ctx context.Context, id int64) error {
	res, err := r.db.ExecContext(ctx, `DELETE FROM proxy_rules WHERE id = ?`, id)
	if err != nil {
		return fmt.Errorf("delete proxy rule: %w", err)
	}
	if affected, err := res.RowsAffected(); err == nil && affected == 0 {
		return ErrNotFound
	}
	return nil
}

// isUniqueConstraintError 识别 SQLite 唯一约束冲突（modernc 驱动错误文本稳定含该串）。
func isUniqueConstraintError(err error) bool {
	return err != nil && strings.Contains(err.Error(), "UNIQUE constraint failed")
}

type rowScanner interface {
	Scan(dest ...any) error
}

func scanProxyRule(row rowScanner) (model.ProxyRule, error) {
	var rule model.ProxyRule
	var rawConfig sql.NullString
	var enabled int
	var createdAt, updatedAt string
	if err := row.Scan(&rule.ID, &rule.Pattern, &rule.Mode, &rawConfig, &enabled, &rule.SortOrder, &createdAt, &updatedAt); err != nil {
		return model.ProxyRule{}, err
	}
	rule.Config = parseProxyConfig(rawConfig)
	rule.Enabled = enabled != 0
	if t, err := time.Parse(time.RFC3339, createdAt); err == nil {
		rule.CreatedAt = t
	}
	if t, err := time.Parse(time.RFC3339, updatedAt); err == nil {
		rule.UpdatedAt = t
	}
	return rule, nil
}

// MatchProxyRule 从启用规则里挑出最匹配 host 的一条。
//
// 优先级：精确规则永远高于通配；同为通配时后缀越长越优先（*.a.example.com 胜 *.example.com）；
// 仍打平则按 sort_order、id 升序。只做字符串匹配，不做网络探测。
func MatchProxyRule(rules []model.ProxyRule, host string) (model.ProxyRule, bool) {
	host = normalizeRuleHost(host)
	if host == "" {
		return model.ProxyRule{}, false
	}
	type candidate struct {
		rule  model.ProxyRule
		score int
	}
	var best *candidate
	for _, rule := range rules {
		if !rule.Enabled {
			continue
		}
		pattern := strings.ToLower(strings.TrimSpace(rule.Pattern))
		var score int
		if strings.HasPrefix(pattern, "*.") {
			base := strings.TrimSuffix(strings.TrimPrefix(pattern, "*."), ".")
			// 防御历史/直插的 `*.com` 这类脏规则：匹配层也拒绝，不只靠写入校验。
			if base == "" || !model.IsAllowedWildcardBase(base) {
				continue
			}
			if host == base || strings.HasSuffix(host, "."+base) {
				score = len(base)
			} else {
				continue
			}
		} else {
			if host != pattern {
				continue
			}
			// 精确匹配直接给一个不可能被通配超过的分值
			score = 1_000_000 + len(pattern)
		}
		if best == nil || score > best.score ||
			(score == best.score && (rule.SortOrder < best.rule.SortOrder ||
				(rule.SortOrder == best.rule.SortOrder && rule.ID < best.rule.ID))) {
			cp := rule
			best = &candidate{rule: cp, score: score}
		}
	}
	if best == nil {
		return model.ProxyRule{}, false
	}
	return best.rule, true
}

func normalizeRuleHost(host string) string {
	host = strings.ToLower(strings.TrimSpace(host))
	host = strings.TrimSuffix(host, ".")
	// 带端口时只取主机名部分；SplitHostPort 失败（没带端口）就原样用。
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	return host
}

func ruleBoolToInt(v bool) int {
	if v {
		return 1
	}
	return 0
}
