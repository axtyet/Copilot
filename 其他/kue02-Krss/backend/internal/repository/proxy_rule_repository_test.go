package repository_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func TestProxyRuleCRUD(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	repo := repository.NewProxyRuleRepository(db)

	created, err := repo.Create(ctx, model.ProxyRule{
		Pattern: "*.example.com",
		Mode:    model.ProxyRuleModeDirect,
		Enabled: true,
	})
	require.NoError(t, err)
	require.NotZero(t, created.ID)

	list, err := repo.List(ctx)
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.Equal(t, "*.example.com", list[0].Pattern)
	require.True(t, list[0].Enabled)

	created.Mode = model.ProxyRuleModeSmart
	created.Enabled = false
	created.SortOrder = 3
	updated, err := repo.Update(ctx, created.ID, created)
	require.NoError(t, err)
	require.Equal(t, model.ProxyRuleModeSmart, updated.Mode)
	require.False(t, updated.Enabled)

	enabled, err := repo.ListEnabled(ctx)
	require.NoError(t, err)
	require.Empty(t, enabled)

	require.NoError(t, repo.Delete(ctx, created.ID))
	list, err = repo.List(ctx)
	require.NoError(t, err)
	require.Empty(t, list)
}

func TestMatchProxyRule(t *testing.T) {
	rules := []model.ProxyRule{
		{ID: 1, Pattern: "api.example.com", Mode: model.ProxyRuleModeDirect, Enabled: true},
		{ID: 2, Pattern: "*.example.com", Mode: model.ProxyRuleModeProxy, Enabled: true},
		{ID: 3, Pattern: "*.a.example.com", Mode: model.ProxyRuleModeDirect, Enabled: true},
		{ID: 4, Pattern: "*.disabled.com", Mode: model.ProxyRuleModeProxy, Enabled: false},
		{ID: 5, Pattern: "*.com", Mode: model.ProxyRuleModeProxy, Enabled: true},  // 历史脏规则，匹配层必须忽略
		{ID: 6, Pattern: "*.lan", Mode: model.ProxyRuleModeDirect, Enabled: true}, // 私网单标签后缀允许
	}

	cases := []struct {
		host   string
		wantID int64
		ok     bool
	}{
		{"api.example.com", 1, true},      // 精确优先于通配
		{"API.Example.COM", 1, true},      // 大小写不敏感
		{"www.example.com", 2, true},      // 基础通配
		{"example.com", 2, true},          // 通配含本身
		{"x.a.example.com", 3, true},      // 更长后缀优先
		{"a.b.other.com", 0, false},       // 不匹配
		{"disabled.com", 0, false},        // 禁用不参与
		{"api.example.com:8080", 1, true}, // 带端口
		{"anything.com", 0, false},        // `*.com` 脏规则不生效
		{"nas.lan", 6, true},              // 私网单标签通配
	}
	for _, tc := range cases {
		got, ok := repository.MatchProxyRule(rules, tc.host)
		require.Equalf(t, tc.ok, ok, "host=%s", tc.host)
		if tc.ok {
			require.Equalf(t, tc.wantID, got.ID, "host=%s", tc.host)
		}
	}
}
