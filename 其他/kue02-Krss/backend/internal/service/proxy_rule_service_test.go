package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

func TestNormalizeRulePattern(t *testing.T) {
	cases := map[string]string{
		"API.Example.com": "api.example.com",
		"*.example.com":   "*.example.com",
		".example.com":    "*.example.com",
		" localhost ":     "localhost",
		"example.com.":    "example.com",
		"example.com..":   "example.com",
		"*.Example.com.":  "*.example.com",
		"*.lan":           "*.lan",
		"*.local":         "*.local",
	}
	for in, want := range cases {
		got, err := service.NormalizeRulePattern(in)
		require.NoErrorf(t, err, "in=%s", in)
		require.Equalf(t, want, got, "in=%s", in)
	}
	for _, bad := range []string{"", "http://example.com", "example.com/path", "*", "*.", "*.com", "*.COM", "a*b.com", "exa mple.com", "*.com.", "例子.com"} {
		_, err := service.NormalizeRulePattern(bad)
		require.Errorf(t, err, "bad=%s", bad)
	}
}

func TestProxyURLForHostRulePriority(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	ruleRepo := repository.NewProxyRuleRepository(db)

	settingsService := service.NewSettingsService(repository.NewSettingsRepository(db), nil)
	sources := service.NewProxySourceService(nil, nil, settingsService).WithRules(ruleRepo)

	// 没有规则、没有全局：也是「解析完成的直连」（true + 空 URL），不能报 false
	url, ok := sources.ProxyURLForHost(ctx, "video.example.com", 0)
	require.True(t, ok)
	require.Empty(t, url)

	// 精确直连规则
	_, err := ruleRepo.Create(ctx, model.ProxyRule{Pattern: "video.example.com", Mode: model.ProxyRuleModeDirect, Enabled: true})
	require.NoError(t, err)
	url, ok = sources.ProxyURLForHost(ctx, "video.example.com", 0)
	require.True(t, ok)
	require.Empty(t, url)

	// 通配 + 独立代理节点
	_, err = ruleRepo.Create(ctx, model.ProxyRule{
		Pattern: "*.cdn.example.com",
		Mode:    model.ProxyRuleModeProxy,
		Config:  &model.ProxyOverrideConfig{Type: "http", Host: "10.0.0.2", Port: 7890},
		Enabled: true,
	})
	require.NoError(t, err)
	url, ok = sources.ProxyURLForHost(ctx, "i0.cdn.example.com", 0)
	require.True(t, ok)
	require.Equal(t, "http://10.0.0.2:7890", url)

	// 智能规则编码 smart: 前缀
	_, err = ruleRepo.Create(ctx, model.ProxyRule{
		Pattern: "*.smart.example.com",
		Mode:    model.ProxyRuleModeSmart,
		Config:  &model.ProxyOverrideConfig{Type: "http", Host: "10.0.0.3", Port: 7891},
		Enabled: true,
	})
	require.NoError(t, err)
	url, ok = sources.ProxyURLForHost(ctx, "a.smart.example.com", 0)
	require.True(t, ok)
	require.Equal(t, "smart:http://10.0.0.3:7891", url)
}

func TestProxyRuleServiceValidation(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	repo := repository.NewProxyRuleRepository(db)
	svc := service.NewProxyRuleService(repo)

	enabled := true
	_, err := svc.Create(ctx, service.ProxyRuleInput{Pattern: "bad/path", Mode: "direct", Enabled: &enabled})
	require.ErrorIs(t, err, service.ErrInvalidRulePattern)

	_, err = svc.Create(ctx, service.ProxyRuleInput{Pattern: "ok.example.com", Mode: "nope", Enabled: &enabled})
	require.ErrorIs(t, err, service.ErrInvalidRuleMode)

	_, err = svc.Create(ctx, service.ProxyRuleInput{
		Pattern: "ok.example.com", Mode: "proxy", Enabled: &enabled,
		Config: &model.ProxyOverrideConfig{Type: "ftp", Host: "1.2.3.4", Port: 21},
	})
	require.ErrorIs(t, err, service.ErrInvalidRuleConfig)

	rule, err := svc.Create(ctx, service.ProxyRuleInput{Pattern: "*.OK.example.com", Mode: "direct", Enabled: &enabled})
	require.NoError(t, err)
	require.Equal(t, "*.ok.example.com", rule.Pattern)
	require.True(t, rule.Enabled)
}

func TestProxyRuleService_DuplicateAndMissing(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	svc := service.NewProxyRuleService(repository.NewProxyRuleRepository(db))
	enabled := true

	_, err := svc.Create(ctx, service.ProxyRuleInput{Pattern: "Dup.Example.com", Mode: "direct", Enabled: &enabled})
	require.NoError(t, err)

	// 大小写不同也撞 NOCASE 唯一约束 → 409 语义
	_, err = svc.Create(ctx, service.ProxyRuleInput{Pattern: "dup.example.com", Mode: "direct", Enabled: &enabled})
	require.ErrorIs(t, err, service.ErrConflict)

	// 更新不存在的 id → 404 语义
	_, err = svc.Update(ctx, 999999999, service.ProxyRuleInput{Pattern: "x.example.com", Mode: "direct", Enabled: &enabled})
	require.ErrorIs(t, err, repository.ErrNotFound)

	// 掩码密码回填时 id 不存在：必须报 404，不能把「••••」当密码写进新行
	_, err = svc.Update(ctx, 999999999, service.ProxyRuleInput{
		Pattern: "y.example.com", Mode: "proxy", Enabled: &enabled,
		Config: &model.ProxyOverrideConfig{Type: "http", Host: "10.0.0.1", Port: 8080, Password: "••••"},
	})
	require.ErrorIs(t, err, repository.ErrNotFound)
}
