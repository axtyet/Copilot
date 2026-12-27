package service_test

import (
	"strings"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/require"
)

// intent 条件配对校验：intent 只能配 matches，matches 只能配 intent，value 非空且 ≤200 rune。
func TestValidate_IntentOperatorPairing(t *testing.T) {
	base := service.FilterWriteParams{
		Kind:       model.FilterKindRule,
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{},
		Actions:    model.FilterActions{Mute: true},
	}

	// intent + matches + 合法 value → 通过
	ok := base
	ok.Conditions = []model.FilterCondition{{
		Field: model.FilterFieldIntent, Operator: model.FilterOpMatches, Value: "关于天气，不含广告",
	}}
	require.NoError(t, service.ValidateFilterParamsBody(ok))

	// intent 配 contains → 拦
	badOp := base
	badOp.Conditions = []model.FilterCondition{{
		Field: model.FilterFieldIntent, Operator: model.FilterOpContains, Value: "天气",
	}}
	require.ErrorIs(t, service.ValidateFilterParamsBody(badOp), service.ErrInvalidFilter)

	// 普通字段配 matches → 拦
	badField := base
	badField.Conditions = []model.FilterCondition{{
		Field: model.FilterFieldTitle, Operator: model.FilterOpMatches, Value: "天气",
	}}
	require.ErrorIs(t, service.ValidateFilterParamsBody(badField), service.ErrInvalidFilter)

	// intent 空 value → 拦
	empty := base
	empty.Conditions = []model.FilterCondition{{
		Field: model.FilterFieldIntent, Operator: model.FilterOpMatches, Value: "   ",
	}}
	require.ErrorIs(t, service.ValidateFilterParamsBody(empty), service.ErrInvalidFilter)

	// intent 201 rune → 拦；200 rune → 通过
	tooLong := base
	tooLong.Conditions = []model.FilterCondition{{
		Field: model.FilterFieldIntent, Operator: model.FilterOpMatches, Value: strings.Repeat("a", 201),
	}}
	require.ErrorIs(t, service.ValidateFilterParamsBody(tooLong), service.ErrInvalidFilter)

	boundary := base
	boundary.Conditions = []model.FilterCondition{{
		Field: model.FilterFieldIntent, Operator: model.FilterOpMatches, Value: strings.Repeat("a", 200),
	}}
	require.NoError(t, service.ValidateFilterParamsBody(boundary))
}

// hasAICondition 必须把 intent 算作 AI 条件（决定要不要把判定结果写回规则）。
func TestHasAICondition_IncludesIntent(t *testing.T) {
	require.True(t, service.HasAIConditionForTest([]model.FilterCondition{
		{Field: model.FilterFieldIntent, Operator: model.FilterOpMatches, Value: "天气"},
	}))
	require.True(t, service.HasAIConditionForTest([]model.FilterCondition{
		{Field: model.FilterFieldAIRelevance, Operator: model.FilterOpIsRelevant, Value: "主题"},
	}))
	require.False(t, service.HasAIConditionForTest([]model.FilterCondition{
		{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "x"},
	}))
}
