package service_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

// 清空 AI 条件判定缓存：只删 entry_ai_judgements（intent / ai_relevance），返回删除条数；
// 再查同条目同问题必须是未命中（下次预览重新调用模型），重复清空返回 0。
func TestFilterService_ClearAIJudgements_ClearsOnlyJudgementCache(t *testing.T) {
	fixture := newGuardFixture(t, nil)
	ctx := context.Background()
	now := time.Now()

	require.NoError(t, fixture.filters.SaveAIJudgement(ctx, 101, "intent:abc", true, "guard-model", now))
	require.NoError(t, fixture.filters.SaveAIJudgement(ctx, 102, "relevance:def", false, "guard-model", now))

	deleted, err := fixture.service.ClearAIJudgements(ctx)
	require.NoError(t, err)
	require.EqualValues(t, 2, deleted)

	for _, tc := range []struct {
		entryID int64
		hash    string
	}{
		{101, "intent:abc"},
		{102, "relevance:def"},
	} {
		_, found, getErr := fixture.filters.GetAIJudgement(ctx, tc.entryID, tc.hash)
		require.NoError(t, getErr)
		require.False(t, found, "清空后不应再命中缓存：%d/%s", tc.entryID, tc.hash)
	}

	again, err := fixture.service.ClearAIJudgements(ctx)
	require.NoError(t, err)
	require.EqualValues(t, 0, again, "已清空后再次清空返回 0")
}
