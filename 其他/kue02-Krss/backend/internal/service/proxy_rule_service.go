//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"context"
	"errors"
	"strings"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
)

var (
	ErrInvalidRulePattern = errors.New("invalid rule pattern")
	ErrInvalidRuleMode    = errors.New("invalid rule mode")
	ErrInvalidRuleConfig  = errors.New("invalid rule config")
)

// 域名级代理规则的管理（代理作用域 · 迁移 45）。
//
// 出网路径的匹配由 ProxySourceService.ProxyURLForHost 完成（每轮现读、不缓存）；
// 这一层只管增删改查与入参校验。
type ProxyRuleService interface {
	List(ctx context.Context) ([]model.ProxyRule, error)
	Create(ctx context.Context, input ProxyRuleInput) (model.ProxyRule, error)
	Update(ctx context.Context, id int64, input ProxyRuleInput) (model.ProxyRule, error)
	Delete(ctx context.Context, id int64) error
}

// ProxyRuleInput 新增/修改规则的入参（整条覆盖，不做局部 PATCH）。
type ProxyRuleInput struct {
	Pattern   string                     `json:"pattern"`
	Mode      string                     `json:"mode"`
	Config    *model.ProxyOverrideConfig `json:"config"`
	Enabled   *bool                      `json:"enabled"`
	SortOrder *int64                     `json:"sortOrder"`
}

type proxyRuleService struct {
	rules repository.ProxyRuleRepository
}

func NewProxyRuleService(rules repository.ProxyRuleRepository) ProxyRuleService {
	return &proxyRuleService{rules: rules}
}

func (s *proxyRuleService) List(ctx context.Context) ([]model.ProxyRule, error) {
	return s.rules.List(ctx)
}

func (s *proxyRuleService) Create(ctx context.Context, input ProxyRuleInput) (model.ProxyRule, error) {
	rule, err := s.normalize(input)
	if err != nil {
		return model.ProxyRule{}, err
	}
	created, err := s.rules.Create(ctx, rule)
	if errors.Is(err, repository.ErrRulePatternExists) {
		return model.ProxyRule{}, ErrConflict
	}
	return created, err
}

func (s *proxyRuleService) Update(ctx context.Context, id int64, input ProxyRuleInput) (model.ProxyRule, error) {
	// 前端拿到的是掩码密码（••••），原样回传时要把库里的真实密码接回去，
	// 否则「改个开关」就把密码冲成掩码串。
	if input.Config != nil && input.Config.Password != "" && isMaskedKey(input.Config.Password) {
		existing, err := s.rules.GetByID(ctx, id)
		if err != nil {
			// 不能静默吞掉：否则读库失败时会把「••••」当成真实密码写回。
			return model.ProxyRule{}, err
		}
		if existing.Config != nil {
			input.Config.Password = existing.Config.Password
		}
	}
	rule, err := s.normalize(input)
	if err != nil {
		return model.ProxyRule{}, err
	}
	updated, err := s.rules.Update(ctx, id, rule)
	if errors.Is(err, repository.ErrRulePatternExists) {
		return model.ProxyRule{}, ErrConflict
	}
	return updated, err
}

func (s *proxyRuleService) Delete(ctx context.Context, id int64) error {
	return s.rules.Delete(ctx, id)
}

func (s *proxyRuleService) normalize(input ProxyRuleInput) (model.ProxyRule, error) {
	pattern, err := NormalizeRulePattern(input.Pattern)
	if err != nil {
		return model.ProxyRule{}, err
	}
	mode := strings.ToLower(strings.TrimSpace(input.Mode))
	switch mode {
	case model.ProxyRuleModeDirect, model.ProxyRuleModeProxy, model.ProxyRuleModeSmart:
	default:
		return model.ProxyRule{}, ErrInvalidRuleMode
	}
	cfg := input.Config
	if cfg != nil {
		if err := normalizeProxyConfig(cfg); err != nil {
			return model.ProxyRule{}, err
		}
		// direct 模式不需要单独节点；带了也忽略，避免界面留下无意义数据。
		if mode == model.ProxyRuleModeDirect {
			cfg = nil
		}
	}
	enabled := true
	if input.Enabled != nil {
		enabled = *input.Enabled
	}
	var sortOrder int64
	if input.SortOrder != nil {
		sortOrder = *input.SortOrder
	}
	return model.ProxyRule{
		Pattern:   pattern,
		Mode:      mode,
		Config:    cfg,
		Enabled:   enabled,
		SortOrder: sortOrder,
	}, nil
}

// NormalizeRulePattern 校验并归一化规则写法：
//   - "api.example.com" → 精确匹配
//   - "*.example.com"、".example.com" → 通配（含 example.com 本身）
//
// 不接受协议、端口、路径 —— 规则只按主机名匹配。
func NormalizeRulePattern(raw string) (string, error) {
	pattern := strings.ToLower(strings.TrimSpace(raw))
	pattern = strings.TrimRight(pattern, ".")
	if pattern == "" {
		return "", ErrInvalidRulePattern
	}
	if strings.ContainsAny(pattern, " \t\r\n") {
		return "", ErrInvalidRulePattern
	}
	// 请求侧 Hostname() 是 punycode；这里只接受 ASCII 主机名，避免存进「永不匹配」的 Unicode 规则。
	for _, r := range pattern {
		if r > 127 {
			return "", ErrInvalidRulePattern
		}
	}
	if strings.HasPrefix(pattern, ".") {
		pattern = "*" + pattern
	}
	if strings.HasPrefix(pattern, "*.") {
		base := strings.TrimPrefix(pattern, "*.")
		// 通配必须落在真实域名上：拒绝 `*.com` 这类 TLD 级规则（会误伤整个后缀），
		// 也拒绝空、路径、端口、嵌套通配。
		if base == "" || !model.IsAllowedWildcardBase(base) || strings.ContainsAny(base, "/:@*") {
			return "", ErrInvalidRulePattern
		}
		return "*." + base, nil
	}
	// 精确主机：不接受协议、端口、路径、通配。
	if strings.ContainsAny(pattern, "/:@*") {
		return "", ErrInvalidRulePattern
	}
	return pattern, nil
}

// normalizeProxyConfig 与订阅/文件夹覆盖同一套形状校验（只校验形状，不试连通性）。
func normalizeProxyConfig(cfg *model.ProxyOverrideConfig) error {
	cfg.Type = strings.ToLower(strings.TrimSpace(cfg.Type))
	if cfg.Type == "" {
		cfg.Type = "http"
	}
	if cfg.Type != "http" && cfg.Type != "socks5" {
		return ErrInvalidRuleConfig
	}
	cfg.Host = strings.TrimSpace(cfg.Host)
	if cfg.Host == "" {
		return ErrInvalidRuleConfig
	}
	if cfg.Port <= 0 || cfg.Port > 65535 {
		return ErrInvalidRuleConfig
	}
	return nil
}
