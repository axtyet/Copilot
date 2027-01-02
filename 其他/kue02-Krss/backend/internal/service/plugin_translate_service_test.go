package service

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"
	"krss/backend/internal/service/ai"
)

func TestTranslateChannelParsing(t *testing.T) {
	pluginID, providerID, ok := ai.ParsePluginTranslateChannel("plugin:deepl.deepl")
	require.True(t, ok)
	require.Equal(t, "deepl", pluginID)
	require.Equal(t, "deepl", providerID)

	for _, bad := range []string{"", "deepl", "plugin:", "plugin:.deepl", "plugin:deepl.", "plugin:a.b.c", "google", "youdao", "microsoft", "bilibili"} {
		require.False(t, ai.IsPluginTranslateChannel(bad), "bad channel %q", bad)
	}
	require.False(t, ai.IsTranslateChannel("google"), "内置裸名不再是合法通道")
	require.True(t, ai.IsTranslateChannel("plugin:deepl.deepl"))
	require.Equal(t,
		[]string{"plugin:deepl.deepl"},
		ai.NormalizeTranslateChannels([]string{"google", " plugin:deepl.deepl ", "bogus", "google"}),
	)
}

func TestLegacyTranslateChannelMigration(t *testing.T) {
	require.Equal(t, "plugin:google-translate.google", ai.LegacyTranslateChannelMigration("google"))
	require.Equal(t, "plugin:youdao-translate.youdao", ai.LegacyTranslateChannelMigration("youdao"))
	require.Equal(t, "plugin:microsoft-translate.microsoft", ai.LegacyTranslateChannelMigration("microsoft"))
	require.Equal(t, "plugin:bilibili-translate.bilibili", ai.LegacyTranslateChannelMigration("bilibili"))
	require.Equal(t, "plugin:deepl.deepl", ai.LegacyTranslateChannelMigration(" plugin:deepl.deepl "))
	require.Empty(t, ai.LegacyTranslateChannelMigration("bogus"))
	require.Empty(t, ai.LegacyTranslateChannelMigration(""))
}

func TestTranslateFreeTextChannelsMixed_PluginOnly(t *testing.T) {
	var got plugin.TranslateRequest
	var gotPluginID, gotProviderID string
	SetPluginTextTranslator(func(_ context.Context, pluginID, providerID string, req plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		gotPluginID, gotProviderID, got = pluginID, providerID, req
		return plugin.TranslateResponse{Texts: []string{"你好"}}, nil
	})
	t.Cleanup(func() { SetPluginTextTranslator(nil) })

	out, used, err := translateFreeTextChannelsMixed(context.Background(), nil, []string{"plugin:deepl.deepl"}, " hello ", "zh-CN")
	require.NoError(t, err)
	require.Equal(t, "你好", out)
	require.Equal(t, "plugin:deepl.deepl", used)
	require.Equal(t, "deepl", gotPluginID)
	require.Equal(t, "deepl", gotProviderID)
	require.Equal(t, []string{"hello"}, got.Texts, "单段翻译前会 trim")
	require.Equal(t, "zh-CN", got.TargetLang)
}

func TestTranslateFreeTextChannelsMixed_FallsThroughPluginFailure(t *testing.T) {
	var mu sync.Mutex
	var calls []string
	SetPluginTextTranslator(func(_ context.Context, pluginID, _ string, req plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		mu.Lock()
		calls = append(calls, pluginID)
		mu.Unlock()
		if pluginID == "bad" {
			return plugin.TranslateResponse{}, errors.New("boom")
		}
		return plugin.TranslateResponse{Texts: []string{"ok:" + req.Texts[0]}}, nil
	})
	t.Cleanup(func() { SetPluginTextTranslator(nil) })

	out, used, err := translateFreeTextChannelsMixed(context.Background(), nil, []string{"plugin:bad.deepl", "plugin:good.deepl"}, "text", "en")
	require.NoError(t, err)
	require.Equal(t, "ok:text", out)
	require.Equal(t, "plugin:good.deepl", used)
	require.Equal(t, []string{"bad", "good"}, calls)
}

func TestTranslateFreeTextsChannelsMixed_BatchKeepsEmptySlots(t *testing.T) {
	var got []string
	SetPluginTextTranslator(func(_ context.Context, _ string, _ string, req plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		got = append([]string(nil), req.Texts...)
		return plugin.TranslateResponse{Texts: []string{"一", "三"}}, nil
	})
	t.Cleanup(func() { SetPluginTextTranslator(nil) })

	out, used, err := translateFreeTextsChannelsMixed(context.Background(), nil, []string{"plugin:deepl.deepl"}, []string{"one", " ", "three"}, "zh-CN")
	require.NoError(t, err)
	require.Equal(t, "plugin:deepl.deepl", used)
	require.Equal(t, []string{"one", "three"}, got, "空文本不送给插件")
	require.Equal(t, []string{"一", "", "三"}, out)
}

func TestNewPluginCapabilityTextTranslator_InvokesTranslateCapability(t *testing.T) {
	var gotPluginID, gotKey string
	var gotReq plugin.TranslateRequest
	tr := NewPluginCapabilityTextTranslator(func(_ context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error) {
		gotPluginID, gotKey = pluginID, key
		require.NoError(t, json.Unmarshal(payload, &gotReq))
		out, err := json.Marshal(plugin.TranslateResponse{Texts: []string{"你好"}})
		require.NoError(t, err)
		return plugin.CapabilityResult{Payload: out}, nil
	})
	res, err := tr(context.Background(), "deepl", "deepl", plugin.TranslateRequest{Texts: []string{"hello"}, TargetLang: "zh-CN"})
	require.NoError(t, err)
	require.Equal(t, []string{"你好"}, res.Texts)
	require.Equal(t, "deepl", gotPluginID)
	require.Equal(t, plugin.PermissionTranslateText, gotKey, "经通用能力派发 translate.text")
	require.Equal(t, "deepl", gotReq.ProviderID, "providerId 由通道解析后注入请求")
	require.Equal(t, []string{"hello"}, gotReq.Texts)
	require.Equal(t, "zh-CN", gotReq.TargetLang)
}

func TestTranslateViaPluginChannel_RejectsLengthMismatch(t *testing.T) {
	SetPluginTextTranslator(func(_ context.Context, _ string, _ string, _ plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		return plugin.TranslateResponse{Texts: []string{"only-one"}}, nil
	})
	t.Cleanup(func() { SetPluginTextTranslator(nil) })

	_, err := translateViaPluginChannel(context.Background(), "deepl", "deepl", []string{"a", "b"}, "zh-CN")
	require.Error(t, err)
	require.Contains(t, err.Error(), "1 results for 2 inputs", "数量不匹配要报错")
}

// 条目上下文：EntryID 直接从 ctx 带过去；FeedID 缺失时由 entryFeedLookup 解析补齐。
func TestTranslateViaPluginChannel_EntryAndFeedContext(t *testing.T) {
	var got plugin.TranslateRequest
	SetPluginTextTranslator(func(_ context.Context, _ string, _ string, req plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		got = req
		return plugin.TranslateResponse{Texts: []string{"译文"}}, nil
	})
	t.Cleanup(func() { SetPluginTextTranslator(nil) })

	SetPluginTranslateEntryFeedLookup(func(_ context.Context, entryID int64) (int64, bool) {
		require.Equal(t, int64(98), entryID)
		return 7, true
	})
	t.Cleanup(func() { SetPluginTranslateEntryFeedLookup(nil) })

	ctx := WithTranslateEntryContext(context.Background(), 98, 0)
	_, _, err := translateFreeTextChannelsMixed(ctx, nil, []string{"plugin:deepl.deepl"}, "hi", "zh-CN")
	require.NoError(t, err)
	require.Equal(t, int64(98), got.EntryID)
	require.Equal(t, int64(7), got.FeedID)
}

// FeedID 已在 ctx 里时不再走 lookup。
func TestTranslateViaPluginChannel_FeedContextAlreadyPresent(t *testing.T) {
	var got plugin.TranslateRequest
	SetPluginTextTranslator(func(_ context.Context, _ string, _ string, req plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		got = req
		return plugin.TranslateResponse{Texts: []string{"译文"}}, nil
	})
	t.Cleanup(func() { SetPluginTextTranslator(nil) })

	lookupCalled := false
	SetPluginTranslateEntryFeedLookup(func(_ context.Context, _ int64) (int64, bool) {
		lookupCalled = true
		return 1, true
	})
	t.Cleanup(func() { SetPluginTranslateEntryFeedLookup(nil) })

	ctx := WithTranslateEntryContext(context.Background(), 98, 55)
	_, _, err := translateFreeTextChannelsMixed(ctx, nil, []string{"plugin:deepl.deepl"}, "hi", "zh-CN")
	require.NoError(t, err)
	require.Equal(t, int64(98), got.EntryID)
	require.Equal(t, int64(55), got.FeedID)
	require.False(t, lookupCalled)
}

// 目录展示名：目录里命中返回 Label；查不到回退原始通道串。
func TestPluginTranslateChannelLabel_FromCatalogOrRaw(t *testing.T) {
	SetPluginTranslateCatalog(localTranslateCatalog{
		providers: []PluginTranslateProvider{
			{PluginID: "deepl", ProviderID: "deepl", Label: "DeepL", Channel: "plugin:deepl.deepl"},
		},
	})
	t.Cleanup(func() { SetPluginTranslateCatalog(nil) })

	require.Equal(t, "DeepL", pluginTranslateChannelLabel("plugin:deepl.deepl"))
	require.Equal(t, "plugin:unknown.unknown", pluginTranslateChannelLabel("plugin:unknown.unknown"))
}

// localTranslateCatalog 包内测试用的翻译通道目录（与 service_test 包里的 fakeTranslateCatalog 互不影响）。
type localTranslateCatalog struct {
	providers []PluginTranslateProvider
}

func (c localTranslateCatalog) PluginTranslateProviders(_ context.Context) []PluginTranslateProvider {
	return c.providers
}

// 没装插件翻译执行器时明确报错，不静默返回空译文。
func TestTranslateViaPluginChannel_NoTranslatorWired(t *testing.T) {
	SetPluginTextTranslator(nil)
	_, err := translateViaPluginChannel(context.Background(), "deepl", "deepl", []string{"hi"}, "zh-CN")
	require.Error(t, err)
	require.Contains(t, err.Error(), "no translator wired")
}

// 单段 8s / 批量 14s 的单次尝试超时要按请求文本数生效，避免某个上游挂起把请求拖死。
func TestTranslateViaPluginChannel_AttemptTimeoutByTextCount(t *testing.T) {
	oldSingle, oldBatch, oldTotal := pluginTranslateAttemptTimeout, pluginTranslateBatchAttemptTimeout, pluginTranslateTotalBudget
	pluginTranslateAttemptTimeout = 80 * time.Millisecond
	pluginTranslateBatchAttemptTimeout = 140 * time.Millisecond
	pluginTranslateTotalBudget = 5 * time.Second
	t.Cleanup(func() {
		pluginTranslateAttemptTimeout, pluginTranslateBatchAttemptTimeout, pluginTranslateTotalBudget = oldSingle, oldBatch, oldTotal
	})

	var mu sync.Mutex
	var remainings []time.Duration
	SetPluginTextTranslator(func(ctx context.Context, _ string, _ string, req plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		deadline, ok := ctx.Deadline()
		require.True(t, ok, "插件翻译调用必须带 deadline")
		mu.Lock()
		remainings = append(remainings, time.Until(deadline))
		mu.Unlock()
		return plugin.TranslateResponse{Texts: req.Texts}, nil
	})
	t.Cleanup(func() { SetPluginTextTranslator(nil) })

	_, err := translateViaPluginChannel(context.Background(), "deepl", "deepl", []string{"one"}, "zh-CN")
	require.NoError(t, err)
	_, err = translateViaPluginChannel(context.Background(), "deepl", "deepl", []string{"one", "two"}, "zh-CN")
	require.NoError(t, err)
	require.Len(t, remainings, 2)
	require.Greater(t, remainings[0], 30*time.Millisecond)
	require.Less(t, remainings[0], 130*time.Millisecond)
	require.Greater(t, remainings[1], 90*time.Millisecond)
	require.Less(t, remainings[1], 200*time.Millisecond)
	require.Greater(t, remainings[1], remainings[0])
}

// 第一个通道超时后继续尝试后续通道，整体仍返回成功。
func TestTranslateFreeTextChannelsMixed_FallsBackAfterAttemptTimeout(t *testing.T) {
	oldSingle, oldTotal := pluginTranslateAttemptTimeout, pluginTranslateTotalBudget
	pluginTranslateAttemptTimeout = 30 * time.Millisecond
	pluginTranslateTotalBudget = 500 * time.Millisecond
	t.Cleanup(func() {
		pluginTranslateAttemptTimeout, pluginTranslateTotalBudget = oldSingle, oldTotal
	})

	SetPluginTextTranslator(func(ctx context.Context, pluginID, _ string, req plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		if pluginID == "slow" {
			<-ctx.Done()
			return plugin.TranslateResponse{}, ctx.Err()
		}
		return plugin.TranslateResponse{Texts: []string{"译文"}}, nil
	})
	t.Cleanup(func() { SetPluginTextTranslator(nil) })

	start := time.Now()
	out, used, err := translateFreeTextChannelsMixed(context.Background(), nil, []string{"plugin:slow.deepl", "plugin:fast.deepl"}, "hello", "zh-CN")
	require.NoError(t, err)
	require.Equal(t, "译文", out)
	require.Equal(t, "plugin:fast.deepl", used)
	require.Less(t, time.Since(start), 400*time.Millisecond)
}

// 所有通道都挂起时，整轮轮询受总预算约束，不能拖满每个通道的单次超时。
func TestTranslateFreeTextChannelsMixed_TotalBudget(t *testing.T) {
	oldSingle, oldTotal := pluginTranslateAttemptTimeout, pluginTranslateTotalBudget
	pluginTranslateAttemptTimeout = 300 * time.Millisecond
	pluginTranslateTotalBudget = 50 * time.Millisecond
	t.Cleanup(func() {
		pluginTranslateAttemptTimeout, pluginTranslateTotalBudget = oldSingle, oldTotal
	})

	var calls int
	SetPluginTextTranslator(func(ctx context.Context, _ string, _ string, _ plugin.TranslateRequest) (plugin.TranslateResponse, error) {
		calls++
		<-ctx.Done()
		return plugin.TranslateResponse{}, ctx.Err()
	})
	t.Cleanup(func() { SetPluginTextTranslator(nil) })

	start := time.Now()
	_, _, err := translateFreeTextChannelsMixed(context.Background(), nil, []string{"plugin:a.deepl", "plugin:b.deepl", "plugin:c.deepl"}, "hello", "zh-CN")
	require.Error(t, err)
	require.Contains(t, err.Error(), "all translate channels failed")
	require.Less(t, time.Since(start), 400*time.Millisecond)
	require.GreaterOrEqual(t, calls, 1)
}
