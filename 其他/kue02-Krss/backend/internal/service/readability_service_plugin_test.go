package service_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"krss/backend/internal/model"
	"krss/backend/internal/plugin"
	"krss/backend/internal/repository/mock"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

// stubExtractorPlugin 测试用：实现 ReadabilityExtractor 的最小插件（认所有 host）。
type stubExtractorPlugin struct {
	content      string
	err          error
	calls        *int
	originalSite string
	originalErr  error
}

func (stubExtractorPlugin) Meta() plugin.Meta                          { return plugin.Meta{ID: "stub-extractor"} }
func (stubExtractorPlugin) Actions() []plugin.Action                   { return nil }
func (stubExtractorPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (stubExtractorPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (stubExtractorPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (stubExtractorPlugin) ID() string                                 { return "stub-extractor" }
func (stubExtractorPlugin) MatchReadability(u *url.URL) bool           { return u != nil }
func (stubExtractorPlugin) MatchOriginalSite(u *url.URL) bool          { return u != nil }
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
