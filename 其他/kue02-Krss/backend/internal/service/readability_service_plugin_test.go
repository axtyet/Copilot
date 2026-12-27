package service_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository/mock"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

// stubExtractorPlugin 测试用：实现 ReadabilityExtractor 的最小插件（认所有 host）。
type stubExtractorPlugin struct {
	content            string
	err                error
	calls              *int
	originalSite       string
	originalErr        error
	originalMatchCalls *int
	readabilityMatch   func(u *url.URL) bool
	originalMatch      func(u *url.URL) bool
}

func (stubExtractorPlugin) Meta() plugin.Meta                          { return plugin.Meta{ID: "stub-extractor"} }
func (stubExtractorPlugin) Actions() []plugin.Action                   { return nil }
func (stubExtractorPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (stubExtractorPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (stubExtractorPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (stubExtractorPlugin) ID() string                                 { return "stub-extractor" }
func (p stubExtractorPlugin) MatchReadability(_ context.Context, u *url.URL) bool {
	if p.readabilityMatch != nil {
		return p.readabilityMatch(u)
	}
	return u != nil
}
func (p stubExtractorPlugin) MatchOriginalSite(_ context.Context, u *url.URL) bool {
	if p.originalMatchCalls != nil {
		*p.originalMatchCalls++
	}
	if p.originalMatch != nil {
		return p.originalMatch(u)
	}
	return u != nil
}
func (p stubExtractorPlugin) RenderOriginalSite(context.Context, *url.URL, []byte) (string, error) {
	return p.originalSite, p.originalErr
}

func (p stubExtractorPlugin) ExtractReadable(context.Context, *url.URL, []byte) (string, error) {
	if p.calls != nil {
		*p.calls++
	}
	return p.content, p.err
}

func TestReadabilityService_UsesPluginExtractor(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("<html><body><article><p>网页原文内容</p></article></body></html>"))
	}))
	defer srv.Close()

	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{content: "<p>插件抽出的正文</p>"}))

	rawURL := srv.URL + "/s?__biz=abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(7)).Return(model.Entry{ID: 7, FeedID: 1, URL: &rawURL}, nil)
	mockEntries.EXPECT().UpdateReadableContent(gomock.Any(), int64(7), "<p>插件抽出的正文</p>").Return(nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).
		WithPlugins(registry)

	got, err := svc.FetchReadableContent(context.Background(), 7)
	require.NoError(t, err)
	require.Equal(t, "<p>插件抽出的正文</p>", got)
}

func TestReadabilityService_FallsBackWhenPluginErrors(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	article := "<html><body><article><h1>回退标题</h1><p>" + strings.Repeat("这是通用抽取的正文。", 30) + "</p></article></body></html>"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(article))
	}))
	defer srv.Close()

	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{err: context.DeadlineExceeded}))

	rawURL := srv.URL + "/s?__biz=abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(8)).Return(model.Entry{ID: 8, FeedID: 1, URL: &rawURL}, nil)
	mockEntries.EXPECT().UpdateReadableContent(gomock.Any(), int64(8), gomock.Any()).DoAndReturn(
		func(_ context.Context, _ int64, content string) error {
			require.Contains(t, content, "这是通用抽取的正文")
			return nil
		})

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).
		WithPlugins(registry)

	got, err := svc.FetchReadableContent(context.Background(), 8)
	require.NoError(t, err)
	require.Contains(t, got, "这是通用抽取的正文")
}

func TestReadabilityService_ForceBypassesCache(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("<html><body>ok</body></html>"))
	}))
	defer srv.Close()

	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{content: "<p>重新抓取的正文</p>"}))

	rawURL := srv.URL + "/s?__biz=abc"
	cached := "<p>旧的缓存正文</p>"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(9)).Return(model.Entry{ID: 9, FeedID: 1, URL: &rawURL, ReadableContent: &cached}, nil)
	mockEntries.EXPECT().UpdateReadableContent(gomock.Any(), int64(9), "<p>重新抓取的正文</p>").Return(nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).WithPlugins(registry)

	got, err := svc.FetchReadableContentForce(context.Background(), 9)
	require.NoError(t, err)
	require.Equal(t, "<p>重新抓取的正文</p>", got)
}

// staticReplaceGate 测试用 Replaces 门禁：固定放行 / 拦截。
type staticReplaceGate struct {
	allow bool
}

func (g staticReplaceGate) ReplaceGranted(context.Context, string, string) bool { return g.allow }

// TestReadabilityService_ReplaceGateDeniesExtractor 门禁未授权时：声明接管正文抽取的插件被跳过，
// 回退通用抽取；授权后才走插件（P4-2 生效门禁）。
func TestReadabilityService_ReplaceGateDeniesExtractor(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	article := "<html><body><article><h1>回退标题</h1><p>" + strings.Repeat("这是通用抽取的正文。", 30) + "</p></article></body></html>"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(article))
	}))
	defer srv.Close()

	var calls int
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{content: "<p>插件抽出的正文</p>", calls: &calls}))

	rawURL := srv.URL + "/s?__biz=abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(11)).Return(model.Entry{ID: 11, FeedID: 1, URL: &rawURL}, nil)
	mockEntries.EXPECT().UpdateReadableContent(gomock.Any(), int64(11), gomock.Any()).DoAndReturn(
		func(_ context.Context, _ int64, content string) error {
			require.Contains(t, content, "这是通用抽取的正文")
			return nil
		})

	// 未授权：插件被门禁跳过（calls 仍为 0）。
	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).
		WithPlugins(registry).WithReplaceGate(staticReplaceGate{allow: false})

	got, err := svc.FetchReadableContent(context.Background(), 11)
	require.NoError(t, err)
	require.Contains(t, got, "这是通用抽取的正文")
	require.Zero(t, calls, "门禁拦截后插件抽取链路不该被调用")
}

// TestReadabilityService_ReplaceGateAllowsExtractor 门禁放行后插件抽取链路正常生效。
func TestReadabilityService_ReplaceGateAllowsExtractor(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("<html><body><article><p>网页原文内容</p></article></body></html>"))
	}))
	defer srv.Close()

	var calls int
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{content: "<p>插件抽出的正文</p>", calls: &calls}))

	rawURL := srv.URL + "/s?__biz=abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(12)).Return(model.Entry{ID: 12, FeedID: 1, URL: &rawURL}, nil)
	mockEntries.EXPECT().UpdateReadableContent(gomock.Any(), int64(12), "<p>插件抽出的正文</p>").Return(nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).
		WithPlugins(registry).WithReplaceGate(staticReplaceGate{allow: true})

	got, err := svc.FetchReadableContent(context.Background(), 12)
	require.NoError(t, err)
	require.Equal(t, "<p>插件抽出的正文</p>", got)
	require.Equal(t, 1, calls)
}

func TestReadabilityService_FetchOriginalSiteUsesPlugin(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("<html><body>page</body></html>"))
	}))
	defer srv.Close()

	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{originalSite: "<!DOCTYPE html><html><body><p>代理正文</p></body></html>"}))

	rawURL := srv.URL + "/s?__biz=abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(10)).Return(model.Entry{ID: 10, FeedID: 1, URL: &rawURL}, nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).WithPlugins(registry)

	got, err := svc.FetchOriginalSite(context.Background(), 10)
	require.NoError(t, err)
	require.Contains(t, got, "代理正文")
}

// TestReadabilityService_FetchOriginalSiteGateDenied 门禁未授权：OriginalSiteRenderer 被跳过，
// 不询问 Match、不抓取，返回 ErrInvalid（前端退回直接 iframe）。
func TestReadabilityService_FetchOriginalSiteGateDenied(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	var matchCalls int
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{
		originalSite:       "<!DOCTYPE html><html><body><p>不该出现</p></body></html>",
		originalMatchCalls: &matchCalls,
	}))

	rawURL := "https://mp.weixin.qq.com/s/abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(13)).Return(model.Entry{ID: 13, FeedID: 1, URL: &rawURL}, nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).
		WithPlugins(registry).WithReplaceGate(staticReplaceGate{allow: false})

	got, err := svc.FetchOriginalSite(context.Background(), 13)
	require.ErrorIs(t, err, service.ErrInvalid)
	require.Empty(t, got)
	require.Zero(t, matchCalls, "门禁拦截后不该询问 MatchOriginalSite")
}

// TestReadabilityService_FetchOriginalSiteGateAllows 门禁放行后，OriginalSiteRenderer 正常接管。
func TestReadabilityService_FetchOriginalSiteGateAllows(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("<html><body>page</body></html>"))
	}))
	defer srv.Close()

	var matchCalls int
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{
		originalSite:       "<!DOCTYPE html><html><body><p>代理正文</p></body></html>",
		originalMatchCalls: &matchCalls,
	}))

	rawURL := srv.URL + "/s?__biz=abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(14)).Return(model.Entry{ID: 14, FeedID: 1, URL: &rawURL}, nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).
		WithPlugins(registry).WithReplaceGate(staticReplaceGate{allow: true})

	got, err := svc.FetchOriginalSite(context.Background(), 14)
	require.NoError(t, err)
	require.Contains(t, got, "代理正文")
	require.Equal(t, 1, matchCalls)
}

// TestReadabilityService_FetchOriginalSite_NoRegistry 未接插件注册表：回退通用语义，
// 返回 ErrInvalid（前端退回直接 iframe 原 URL），不报错崩溃。
func TestReadabilityService_FetchOriginalSite_NoRegistry(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	mockEntries := mock.NewMockEntryRepository(ctrl)
	rawURL := "https://example.com/post/1"
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(20)).Return(model.Entry{ID: 20, FeedID: 1, URL: &rawURL}, nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil)

	_, err := svc.FetchOriginalSite(context.Background(), 20)
	require.ErrorIs(t, err, service.ErrInvalid)
}

// TestReadabilityService_FetchOriginalSite_NoRendererMatched 已接插件但没有任何
// OriginalSiteRenderer 命中：同样回退 ErrInvalid，不被同源代理接管。
func TestReadabilityService_FetchOriginalSite_NoRendererMatched(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("<html><body>page</body></html>"))
	}))
	defer srv.Close()

	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{
		originalMatch: func(u *url.URL) bool { return false },
	}))

	rawURL := srv.URL + "/post/1"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(21)).Return(model.Entry{ID: 21, FeedID: 1, URL: &rawURL}, nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).WithPlugins(registry)

	_, err := svc.FetchOriginalSite(context.Background(), 21)
	require.ErrorIs(t, err, service.ErrInvalid)
}

// TestReadabilityService_FetchOriginalSite_RenderError 插件渲染报错：错误向上抛出，
// 不吞成空 HTML；handler 层据此回 502。
func TestReadabilityService_FetchOriginalSite_RenderError(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("<html><body>page</body></html>"))
	}))
	defer srv.Close()

	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{originalErr: context.DeadlineExceeded}))

	rawURL := srv.URL + "/s?__biz=abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(22)).Return(model.Entry{ID: 22, FeedID: 1, URL: &rawURL}, nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).WithPlugins(registry)

	_, err := svc.FetchOriginalSite(context.Background(), 22)
	require.Error(t, err)
	require.NotErrorIs(t, err, service.ErrInvalid)
}

// TestReadabilityService_FallsBackWhenExtractorDoesNotMatch 插件 MatchReadability 未命中时，
// 不参与正文抽取，回退通用 go-readability，不因插件存在而报错。
func TestReadabilityService_FallsBackWhenExtractorDoesNotMatch(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	article := "<html><body><article><h1>未命中标题</h1><p>" + strings.Repeat("这是通用抽取的正文。", 30) + "</p></article></body></html>"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(article))
	}))
	defer srv.Close()

	var calls int
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{
		content:          "<p>插件抽出的正文</p>",
		calls:            &calls,
		readabilityMatch: func(u *url.URL) bool { return false },
	}))

	rawURL := srv.URL + "/post/1"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(23)).Return(model.Entry{ID: 23, FeedID: 1, URL: &rawURL}, nil)
	mockEntries.EXPECT().UpdateReadableContent(gomock.Any(), int64(23), gomock.Any()).DoAndReturn(
		func(_ context.Context, _ int64, content string) error {
			require.Contains(t, content, "这是通用抽取的正文")
			return nil
		})

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).WithPlugins(registry)

	got, err := svc.FetchReadableContent(context.Background(), 23)
	require.NoError(t, err)
	require.Contains(t, got, "这是通用抽取的正文")
	require.Zero(t, calls, "未命中的插件不该被调用抽取")
}

// TestReadabilityService_FetchOriginalSiteSanitizesHTML（安全审查 B P1-1）：
// 插件渲染出的原站 HTML 必须经宿主净化，脚本 / 事件属性不进 iframe。
func TestReadabilityService_FetchOriginalSiteSanitizesHTML(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("<html><body>page</body></html>"))
	}))
	defer srv.Close()

	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{
		originalSite: `<html><body onload="alert(1)"><script>alert(2)</script><p onclick="alert(3)">代理正文</p></body></html>`,
	}))
	rawURL := srv.URL + "/s?__biz=abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(20)).Return(model.Entry{ID: 20, FeedID: 1, URL: &rawURL}, nil)

	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(&http.Client{}), nil).WithPlugins(registry)
	got, err := svc.FetchOriginalSite(context.Background(), 20)
	require.NoError(t, err)
	require.Contains(t, got, "代理正文")
	require.NotContains(t, strings.ToLower(got), "<script")
	require.NotContains(t, strings.ToLower(got), "onload")
	require.NotContains(t, strings.ToLower(got), "onclick")
}

// TestReadabilityService_FetchOriginalSiteBlocksSSRF（安全审查 B P1-2）：
// 生产出网工厂（无测试 client）下，条目 URL 指向回环/内网必须被 SSRF 守卫拒绝，不发请求。
func TestReadabilityService_FetchOriginalSiteBlocksSSRF(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	hit := false
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hit = true
		_, _ = w.Write([]byte("<html><body>page</body></html>"))
	}))
	defer srv.Close()

	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(stubExtractorPlugin{originalSite: "<html><body>不该拿到</body></html>"}))
	rawURL := srv.URL + "/s?__biz=abc"
	mockEntries := mock.NewMockEntryRepository(ctrl)
	mockEntries.EXPECT().GetByID(gomock.Any(), int64(21)).Return(model.Entry{ID: 21, FeedID: 1, URL: &rawURL}, nil)

	// 传 nil：无 testHTTPClient ⇒ 启用与生产一致的 SSRF 守卫。
	svc := service.NewReadabilityService(mockEntries, network.NewClientFactoryForTest(nil), nil).WithPlugins(registry)
	_, err := svc.FetchOriginalSite(context.Background(), 21)
	require.Error(t, err)
	require.Contains(t, err.Error(), "blocked address range")
	require.False(t, hit, "被 SSRF 守卫拦截后不应真的请求内网服务")
}
