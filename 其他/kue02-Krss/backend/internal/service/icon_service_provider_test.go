package service_test

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// fakeFeedIconPlugin test-only 假插件：实现 plugin.FeedIconProvider，固定返回一个 URL。
type fakeFeedIconPlugin struct {
	id  string
	url string
}

func (p fakeFeedIconPlugin) Meta() plugin.Meta {
	return plugin.Meta{ID: p.id, Name: p.id, Builtin: true}
}
func (p fakeFeedIconPlugin) Actions() []plugin.Action                   { return nil }
func (p fakeFeedIconPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p fakeFeedIconPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p fakeFeedIconPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p fakeFeedIconPlugin) ID() string                                 { return p.id }
func (p fakeFeedIconPlugin) FeedIcon(_ context.Context, _ model.Feed) (string, error) {
	return p.url, nil
}

// fakeFeedIconBadgePlugin 实现增强扩展点 FeedIconWithBadgeProvider：主头像 + 小徽标各一个 URL。
type fakeFeedIconBadgePlugin struct {
	fakeFeedIconPlugin
	badge string
}

func (p fakeFeedIconBadgePlugin) FeedIconWithBadge(_ context.Context, _ model.Feed) (plugin.FeedIconResult, error) {
	return plugin.FeedIconResult{Icon: p.url, BadgeIcon: p.badge}, nil
}

// providerHashName 是插件头像 URL 期望落盘的 hash 文件名（16 位 hex + .png）。
func providerHashName(t *testing.T, iconURL string) string {
	t.Helper()
	sum := sha256.Sum256([]byte(iconURL))
	return hex.EncodeToString(sum[:8]) + ".png"
}

// TestIconService_FetchAndSaveIconForFeed_UsesProvider 插件提供的头像 URL 优先，并按 hash 命名落盘。
func TestIconService_FetchAndSaveIconForFeed_UsesProvider(t *testing.T) {
	iconData := pngBytes(t, 3, 3)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(iconData)
	}))
	defer server.Close()

	iconURL := server.URL + "/avatar.png"
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakeFeedIconPlugin{id: "githubavatar", url: iconURL}))

	repo := &feedRepoStub{
		getByIDFn: func(_ context.Context, id int64) (model.Feed, error) {
			return model.Feed{ID: id, URL: "https://github.com/alice.atom"}, nil
		},
	}
	dataDir := t.TempDir()
	svc := service.NewIconService(dataDir, repo, network.NewClientFactoryForTest(&http.Client{}), nil,
		service.WithPluginRegistry(reg))

	got, badge, err := svc.FetchAndSaveIconForFeed(context.Background(), 7, "", "")
	require.NoError(t, err)

	expected := providerHashName(t, iconURL)
	require.Equal(t, expected, got, "插件头像应存成 URL hash 文件名")
	require.Empty(t, badge, "旧式 FeedIconProvider 没有小徽标")
	_, err = os.Stat(filepath.Join(dataDir, "icons", expected))
	require.NoError(t, err, "图标文件应真实落盘")
}

// TestIconService_FetchAndSaveIconForFeed_ProviderFailureDoesNotFallBackToFavicon
// 插件给了头像 URL 时，下载失败不能退回站点 favicon，否则会把错误图标固化下来，用户刷新也换不回头像。
func TestIconService_FetchAndSaveIconForFeed_ProviderFailureDoesNotFallBackToFavicon(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "avatar unavailable", http.StatusInternalServerError)
	}))
	defer server.Close()

	iconURL := server.URL + "/avatar.png"
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakeFeedIconPlugin{id: "githubavatar", url: iconURL}))

	repo := &feedRepoStub{
		getByIDFn: func(_ context.Context, id int64) (model.Feed, error) {
			return model.Feed{ID: id, URL: "https://github.com/alice.atom"}, nil
		},
	}
	dataDir := t.TempDir()
	svc := service.NewIconService(dataDir, repo, network.NewClientFactoryForTest(&http.Client{}), nil,
		service.WithPluginRegistry(reg))

	got, badge, err := svc.FetchAndSaveIconForFeed(context.Background(), 8, "", "")
	require.Error(t, err, "插件头像下载失败时应返回错误，而不是退回 favicon")
	require.Contains(t, err.Error(), "plugin icon download failed")
	require.Empty(t, got)
	require.Empty(t, badge)
	entries, statErr := os.ReadDir(filepath.Join(dataDir, "icons"))
	if statErr == nil {
		require.Empty(t, entries, "失败时不应写入任何 favicon 文件")
	}
}

// TestIconService_BackfillIcons_SyncsProviderIcon 已有通用图标的 feed 会被改成插件头像路径；
// 头像文件已存在时只改 DB，不再重复下载。
func TestIconService_BackfillIcons_SyncsProviderIcon(t *testing.T) {
	iconURL := "https://github.com/alice.png?size=120"
	expected := providerHashName(t, iconURL)

	dataDir := t.TempDir()
	iconsDir := filepath.Join(dataDir, "icons")
	require.NoError(t, os.MkdirAll(iconsDir, 0o755))
	// 预置头像文件（模拟之前已下载过），BackfillIcons 只应改 DB。
	require.NoError(t, os.WriteFile(filepath.Join(iconsDir, expected), pngBytes(t, 4, 4), 0o644))

	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakeFeedIconPlugin{id: "githubavatar", url: iconURL}))

	generic := "github.com.png"
	feed := model.Feed{ID: 42, URL: "https://github.com/alice.atom", IconPath: &generic}

	var mu sync.Mutex
	updates := map[int64]string{}
	repo := &feedRepoStub{
		listWithoutIconFn: func(context.Context) ([]model.Feed, error) { return nil, nil },
		listFn: func(context.Context, *int64) ([]model.Feed, error) {
			return []model.Feed{feed}, nil
		},
		getByIDFn: func(_ context.Context, id int64) (model.Feed, error) {
			return feed, nil
		},
		updateIconPathFn: func(_ context.Context, id int64, iconPath string) error {
			mu.Lock()
			defer mu.Unlock()
			updates[id] = iconPath
			return nil
		},
	}

	svc := service.NewIconService(dataDir, repo, network.NewClientFactoryForTest(&http.Client{}), nil,
		service.WithPluginRegistry(reg))

	require.NoError(t, svc.BackfillIcons(context.Background()))

	mu.Lock()
	defer mu.Unlock()
	require.Equal(t, expected, updates[42], "应把通用图标改成插件头像的 hash 文件名")
}

// TestIconService_FetchAndSaveIconForFeed_BadgeProvider 增强插件同时返回主头像与小徽标时，
// 两个 URL 分别按 hash 命名落盘并一并返回。
func TestIconService_FetchAndSaveIconForFeed_BadgeProvider(t *testing.T) {
	iconData := pngBytes(t, 5, 5)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(iconData)
	}))
	defer server.Close()

	iconURL := server.URL + "/project-logo.png"
	badgeURL := server.URL + "/author.png"
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakeFeedIconBadgePlugin{
		fakeFeedIconPlugin: fakeFeedIconPlugin{id: "githubavatar", url: iconURL},
		badge:              badgeURL,
	}))
	repo := &feedRepoStub{
		getByIDFn: func(_ context.Context, id int64) (model.Feed, error) {
			return model.Feed{ID: id, URL: "https://github.com/alice/demo/releases.atom"}, nil
		},
	}
	dataDir := t.TempDir()
	svc := service.NewIconService(dataDir, repo, network.NewClientFactoryForTest(&http.Client{}), nil,
		service.WithPluginRegistry(reg))

	gotIcon, gotBadge, err := svc.FetchAndSaveIconForFeed(context.Background(), 7, "", "")
	require.NoError(t, err)
	require.Equal(t, providerHashName(t, iconURL), gotIcon)
	require.Equal(t, providerHashName(t, badgeURL), gotBadge)
	_, err = os.Stat(filepath.Join(dataDir, "icons", gotIcon))
	require.NoError(t, err)
	_, err = os.Stat(filepath.Join(dataDir, "icons", gotBadge))
	require.NoError(t, err)

	// 主图标文件已存在（缓存命中早退）时仍要返回徽标路径。
	gotIcon2, gotBadge2, err := svc.FetchAndSaveIconForFeed(context.Background(), 7, "", "")
	require.NoError(t, err)
	require.Equal(t, gotIcon, gotIcon2)
	require.Equal(t, gotBadge, gotBadge2)
}

// TestIconService_FetchAndSaveIconForFeed_BadgeFallbackWhenPrimaryFails 插件主头像 URL 下载失败
// （如 README Logo 挂掉），仍要用另一头像（小徽标）顶上主图标，不能整条订阅没有图标。
func TestIconService_FetchAndSaveIconForFeed_BadgeFallbackWhenPrimaryFails(t *testing.T) {
	badgeData := pngBytes(t, 5, 5)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/author.png" {
			_, _ = w.Write(badgeData)
			return
		}
		http.Error(w, "project logo unavailable", http.StatusForbidden)
	}))
	defer server.Close()

	iconURL := server.URL + "/project-logo.png"
	badgeURL := server.URL + "/author.png"
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakeFeedIconBadgePlugin{
		fakeFeedIconPlugin: fakeFeedIconPlugin{id: "githubavatar", url: iconURL},
		badge:              badgeURL,
	}))
	repo := &feedRepoStub{
		getByIDFn: func(_ context.Context, id int64) (model.Feed, error) {
			return model.Feed{ID: id, URL: "https://github.com/DIYgod/RSSHub/releases.atom"}, nil
		},
	}
	dataDir := t.TempDir()
	svc := service.NewIconService(dataDir, repo, network.NewClientFactoryForTest(&http.Client{}), nil,
		service.WithPluginRegistry(reg))

	gotIcon, gotBadge, err := svc.FetchAndSaveIconForFeed(context.Background(), 7, "", "")
	require.NoError(t, err)
	require.Equal(t, providerHashName(t, badgeURL), gotIcon, "主头像失败应由另一头像顶上")
	require.Empty(t, gotBadge, "顶上后没有多余徽标")
	_, err = os.Stat(filepath.Join(dataDir, "icons", gotIcon))
	require.NoError(t, err)
}

// TestIconService_RefreshProviderIcons_UpdatesPrimaryAndBadge 插件设置变更后刷新：
// 新主头像 / 新徽标 hash 与库里旧值不同 → 重新落盘并同时更新两列。
func TestIconService_RefreshProviderIcons_UpdatesPrimaryAndBadge(t *testing.T) {
	iconData := pngBytes(t, 6, 6)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(iconData)
	}))
	defer server.Close()

	projectURL := server.URL + "/project.png"
	authorURL := server.URL + "/author.png"
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakeFeedIconBadgePlugin{
		fakeFeedIconPlugin: fakeFeedIconPlugin{id: "githubavatar", url: projectURL},
		badge:              authorURL,
	}))

	oldGeneric := "github.com.png"
	feed := model.Feed{ID: 51, URL: "https://github.com/alice/demo/releases.atom", IconPath: &oldGeneric}
	var mu sync.Mutex
	var gotIcon, gotBadge *string
	repo := &feedRepoStub{
		listFn:    func(context.Context, *int64) ([]model.Feed, error) { return []model.Feed{feed}, nil },
		getByIDFn: func(_ context.Context, id int64) (model.Feed, error) { return feed, nil },
		updateIconPathFn: func(_ context.Context, id int64, iconPath string) error {
			mu.Lock()
			defer mu.Unlock()
			v := iconPath
			gotIcon = &v
			return nil
		},
		updateBadgePathFn: func(_ context.Context, id int64, badgePath string) error {
			mu.Lock()
			defer mu.Unlock()
			v := badgePath
			gotBadge = &v
			return nil
		},
	}
	dataDir := t.TempDir()
	svc := service.NewIconService(dataDir, repo, network.NewClientFactoryForTest(&http.Client{}), nil,
		service.WithPluginRegistry(reg))

	require.NoError(t, svc.RefreshProviderIcons(context.Background()))
	mu.Lock()
	defer mu.Unlock()
	require.NotNil(t, gotIcon)
	require.NotNil(t, gotBadge)
	require.Equal(t, providerHashName(t, projectURL), *gotIcon)
	require.Equal(t, providerHashName(t, authorURL), *gotBadge)
}
