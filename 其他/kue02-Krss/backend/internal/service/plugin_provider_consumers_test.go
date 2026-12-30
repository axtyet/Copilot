package service

import (
	"context"
	"encoding/json"
	"errors"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"
)

// 扩展 Provider 消费封装（classify / asr / notify / theme）单测：
// 选中走插件、未选 / 失败 / 超时回落；权限门禁由 InvokeCapability 统一负责。

type fakeProviderInvoker struct {
	selected map[string]bool
	calls    []fakeProviderCall
	result   plugin.CapabilityResult
	err      error
}

type fakeProviderCall struct {
	kind    string
	payload any
}

func (f *fakeProviderInvoker) HasSelected(_ context.Context, kind string) bool {
	return f.selected[kind]
}

func (f *fakeProviderInvoker) Invoke(_ context.Context, kind string, payload any) (plugin.CapabilityResult, error) {
	f.calls = append(f.calls, fakeProviderCall{kind: kind, payload: payload})
	return f.result, f.err
}

func installFakeInvoker(t *testing.T, f *fakeProviderInvoker) {
	t.Helper()
	SetProviderInvoker(f)
	t.Cleanup(func() { SetProviderInvoker(nil) })
}

func TestClassifyConsumer_选中走插件(t *testing.T) {
	f := &fakeProviderInvoker{selected: map[string]bool{plugin.ProviderKindClassify: true}}
	f.result = plugin.CapabilityResult{Payload: json.RawMessage(`{"tags":["科技","AI"],"keep":true}`)}
	installFakeInvoker(t, f)

	res, ok := classifyEntryWithProvider(context.Background(), model.Feed{ID: 1}, model.Entry{ID: 9})
	require.True(t, ok)
	require.Equal(t, []string{"科技", "AI"}, res.Tags)
	require.NotNil(t, res.Keep)
	require.True(t, *res.Keep)
	require.Len(t, f.calls, 1)
	require.Equal(t, plugin.ProviderKindClassify, f.calls[0].kind)
}

func TestClassifyConsumer_未选回落(t *testing.T) {
	f := &fakeProviderInvoker{selected: map[string]bool{}}
	installFakeInvoker(t, f)

	res, ok := classifyEntryWithProvider(context.Background(), model.Feed{}, model.Entry{ID: 1})
	require.False(t, ok)
	require.Empty(t, res.Tags)
	require.Empty(t, f.calls)
}

func TestClassifyConsumer_插件失败回落(t *testing.T) {
	f := &fakeProviderInvoker{
		selected: map[string]bool{plugin.ProviderKindClassify: true},
		err:      errors.New("boom"),
	}
	installFakeInvoker(t, f)

	res, ok := classifyEntryWithProvider(context.Background(), model.Feed{}, model.Entry{ID: 1})
	require.False(t, ok)
	require.Empty(t, res.Tags)
}

func TestClassifyConsumer_响应错误字段回落(t *testing.T) {
	f := &fakeProviderInvoker{
		selected: map[string]bool{plugin.ProviderKindClassify: true},
		result:   plugin.CapabilityResult{Payload: json.RawMessage(`{"error":"不想分类"}`)},
	}
	installFakeInvoker(t, f)

	_, ok := classifyEntryWithProvider(context.Background(), model.Feed{}, model.Entry{ID: 1})
	require.False(t, ok)
}

func TestASRConsumer_选中走插件(t *testing.T) {
	f := &fakeProviderInvoker{selected: map[string]bool{plugin.ProviderKindASR: true}}
	f.result = plugin.CapabilityResult{Payload: json.RawMessage(`{"transcript":"转写文本","language":"zh"}`)}
	installFakeInvoker(t, f)

	res, ok := transcribeWithProvider(context.Background(), "https://x/a.mp3", "auto")
	require.True(t, ok)
	require.Equal(t, "转写文本", res.Transcript)
	require.Equal(t, "zh", res.Language)
	require.Len(t, f.calls, 1)
	var req plugin.ASRRequest
	require.NoError(t, json.Unmarshal(mustMarshal(t, f.calls[0].payload), &req))
	require.Equal(t, "https://x/a.mp3", req.AudioURL)
}

func TestASRConsumer_未选回落(t *testing.T) {
	f := &fakeProviderInvoker{selected: map[string]bool{}}
	installFakeInvoker(t, f)

	_, ok := transcribeWithProvider(context.Background(), "https://x/a.mp3", "auto")
	require.False(t, ok)
	require.Empty(t, f.calls)
}

func TestASRConsumer_空转写回落(t *testing.T) {
	f := &fakeProviderInvoker{
		selected: map[string]bool{plugin.ProviderKindASR: true},
		result:   plugin.CapabilityResult{Payload: json.RawMessage(`{"transcript":"  "}`)},
	}
	installFakeInvoker(t, f)

	_, ok := transcribeWithProvider(context.Background(), "https://x/a.mp3", "auto")
	require.False(t, ok)
}

func TestNotifyConsumer_选中送达(t *testing.T) {
	f := &fakeProviderInvoker{selected: map[string]bool{plugin.ProviderKindNotify: true}}
	f.result = plugin.CapabilityResult{Payload: json.RawMessage(`{"delivered":true}`)}
	installFakeInvoker(t, f)

	require.True(t, notifyWithProvider(context.Background(), "标题", "正文", 42))
	require.Len(t, f.calls, 1)
	var req plugin.NotifyRequest
	require.NoError(t, json.Unmarshal(mustMarshal(t, f.calls[0].payload), &req))
	require.Equal(t, int64(42), req.EntryID)
	require.Equal(t, "标题", req.Title)
}

func TestNotifyConsumer_未选不调用(t *testing.T) {
	f := &fakeProviderInvoker{selected: map[string]bool{}}
	installFakeInvoker(t, f)

	require.False(t, notifyWithProvider(context.Background(), "标题", "正文", 1))
	require.Empty(t, f.calls)
}

func TestNotifyConsumer_失败未送达(t *testing.T) {
	f := &fakeProviderInvoker{
		selected: map[string]bool{plugin.ProviderKindNotify: true},
		err:      errors.New("unreachable"),
	}
	installFakeInvoker(t, f)

	require.False(t, notifyWithProvider(context.Background(), "标题", "正文", 1))
}

func TestThemeConsumer_选中应用(t *testing.T) {
	f := &fakeProviderInvoker{selected: map[string]bool{plugin.ProviderKindTheme: true}}
	f.result = plugin.CapabilityResult{Payload: json.RawMessage(`{"applied":true,"themeId":"vsc-foo"}`)}
	installFakeInvoker(t, f)

	resp, ok := themeWithProvider(context.Background(), plugin.ThemeRequest{Name: "夜色"})
	require.True(t, ok)
	require.True(t, resp.Applied)
	require.Equal(t, "vsc-foo", resp.ThemeID)
	require.Len(t, f.calls, 1)
}

func TestThemeConsumer_未选回落(t *testing.T) {
	f := &fakeProviderInvoker{selected: map[string]bool{}}
	installFakeInvoker(t, f)

	_, ok := themeWithProvider(context.Background(), plugin.ThemeRequest{})
	require.False(t, ok)
	require.Empty(t, f.calls)
}

func mustMarshal(t *testing.T, v any) []byte {
	t.Helper()
	raw, err := json.Marshal(v)
	require.NoError(t, err)
	return raw
}
