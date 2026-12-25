package service_test

import (
	"context"
	"testing"

	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

// 设置往返：获取全文后重打分缺省 true（issue #12）。
func TestSettingsService_QualityRescoreDefaults(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	settings, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.True(t, settings.QualityRescoreOnFullText, "重打分缺省应开")
}

// 设置往返：显式关闭重打分后读回一致（issue #12）。
func TestSettingsService_QualityRescoreRoundTrip(t *testing.T) {
	repo := newSettingsRepoStub()
	svc := service.NewSettingsService(repo, ai.NewRateLimiter(0))

	err := svc.SetAISettings(context.Background(), &service.AISettings{
		Provider:                 ai.ProviderOpenAI,
		SummaryLanguage:          "zh-CN",
		RateLimit:                ai.DefaultRateLimit,
		QualityRescoreOnFullText: false,
	})
	require.NoError(t, err)

	got, err := svc.GetAISettings(context.Background())
	require.NoError(t, err)
	require.False(t, got.QualityRescoreOnFullText)
}
