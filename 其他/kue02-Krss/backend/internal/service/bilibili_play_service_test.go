package service_test

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

func TestExtractBVID(t *testing.T) {
	require.Equal(t, "BV1GJ411x7h7", service.ExtractBVID("https://www.bilibili.com/video/BV1GJ411x7h7/?spm=1"))
	require.Equal(t, "BV1Xf1xzoEiG", service.ExtractBVID("https://player.bilibili.com/player.html?bvid=BV1Xf1xzoEiG&p=1"))
	require.Equal(t, "", service.ExtractBVID("https://example.com/video/1"))
}

func TestBilibiliPlayResolve_WithSavedCookie(t *testing.T) {
	var gotCookie string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/x/web-interface/view":
			require.Equal(t, "BV1GJ411x7h7", r.URL.Query().Get("bvid"))
			require.Equal(t, "SESSDATA=abc", r.Header.Get("Cookie"))
			gotCookie = r.Header.Get("Cookie")
			_, _ = w.Write([]byte(`{"code":0,"data":{"cid":137649199}}`))
		case "/x/player/playurl":
			require.Equal(t, "137649199", r.URL.Query().Get("cid"))
			require.Equal(t, "112", r.URL.Query().Get("qn"))
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"quality":            80,
					"accept_quality":     []int{80, 64, 32},
					"accept_description": []string{"1080P 高清", "720P 高清", "480P 清晰"},
					"durl":               []map[string]any{{"url": "https://cdn.example.com/v.mp4"}},
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "plugin.bilicomments.bili_cookie", "SESSDATA=abc"))

	svc := service.NewBilibiliPlayService(settings, network.NewClientFactoryForTest(server.Client())).WithAPIBase(server.URL)
	result, err := svc.Resolve(context.Background(), 7, "https://www.bilibili.com/video/BV1GJ411x7h7/", 112)
	require.NoError(t, err)
	require.Equal(t, "https://cdn.example.com/v.mp4", result.URL)
	require.Equal(t, 80, result.Quality)
	require.Equal(t, "1080P 高清", result.QualityLabel)
	require.Equal(t, []service.BilibiliQualityOption{{QN: 80, Label: "1080P 高清"}, {QN: 64, Label: "720P 高清"}, {QN: 32, Label: "480P 清晰"}}, result.Options)
	require.Equal(t, int64(137649199), result.CID)
	require.True(t, result.CookieUsed)
	require.Equal(t, "SESSDATA=abc", gotCookie)
}

func TestBilibiliPlayResolve_BadURL(t *testing.T) {
	svc := service.NewBilibiliPlayService(newSettingsRepoStub(), nil)
	_, err := svc.Resolve(context.Background(), 0, "https://example.com/nope", 0)
	require.ErrorIs(t, err, service.ErrBilibiliBadURL)
}

func TestBilibiliPlayResolveDash_BuildsMPD(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/x/web-interface/view":
			_, _ = w.Write([]byte(`{"code":0,"data":{"cid":43916333048}}`))
		case "/x/player/playurl":
			require.Equal(t, "16", r.URL.Query().Get("fnval"))
			require.Equal(t, "pc", r.URL.Query().Get("platform"))
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"quality":            80,
					"accept_quality":     []int{112, 80, 64, 32},
					"accept_description": []string{"1080P 高码率", "1080P 高清", "720P 高清", "480P 清晰"},
					"timelength":         973184,
					"dash": map[string]any{
						"video": []map[string]any{
							{"id": 80, "baseUrl": "https://cdn.example.com/v80-hvc.mp4", "codecs": "hvc1.1.6", "width": 1920, "height": 1080, "bandwidth": 900000, "SegmentBase": map[string]string{"Initialization": "0-100", "indexRange": "101-200"}},
							{"id": 80, "baseUrl": "https://cdn.example.com/v80-avc.mp4", "codecs": "avc1.640033", "width": 1920, "height": 1080, "bandwidth": 1614645, "SegmentBase": map[string]string{"Initialization": "0-917", "indexRange": "918-3321"}},
							{"id": 64, "baseUrl": "https://cdn.example.com/v64.mp4", "codecs": "avc1.4d401f", "width": 1280, "height": 720, "bandwidth": 800000, "SegmentBase": map[string]string{"Initialization": "0-10", "indexRange": "11-20"}},
						},
						"audio": []map[string]any{
							{"id": 30216, "baseUrl": "https://cdn.example.com/a16.m4s", "codecs": "mp4a.40.2", "bandwidth": 65684, "SegmentBase": map[string]string{"Initialization": "0-836", "indexRange": "837-3216"}},
							{"id": 30280, "baseUrl": "https://cdn.example.com/a80.m4s", "codecs": "mp4a.40.2", "bandwidth": 92418, "SegmentBase": map[string]string{"Initialization": "0-836", "indexRange": "837-3216"}},
						},
					},
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "plugin.bilicomments.bili_cookie", "SESSDATA=abc"))
	svc := service.NewBilibiliPlayService(settings, network.NewClientFactoryForTest(server.Client())).WithAPIBase(server.URL)

	result, err := svc.ResolveDash(context.Background(), 7, "https://www.bilibili.com/video/BV18Jy6zoEFf", 112)
	require.NoError(t, err)
	require.Equal(t, 80, result.Quality)
	require.Equal(t, "1080P 高清", result.QualityLabel)
	require.True(t, result.CookieUsed)
	require.InDelta(t, 973.184, result.Duration, 0.001)
	require.Equal(t, []service.BilibiliQualityOption{{QN: 80, Label: "1080P 高清"}, {QN: 64, Label: "720P 高清"}}, result.Options)

	mpd := result.MPD
	// 选中的是 avc1 那档 80（不是 hvc1），分辨率为 1920x1080。
	require.Contains(t, mpd, `codecs="avc1.640033"`)
	require.Contains(t, mpd, `width="1920" height="1080"`)
	require.Contains(t, mpd, `indexRange="918-3321"`)
	require.Contains(t, mpd, `<Initialization range="0-917"/>`)
	// 音频选码率最高的 30280。
	require.Contains(t, mpd, `id="30280"`)
	require.Contains(t, mpd, `mediaPresentationDuration="PT973.184S"`)
	// BaseURL 已改写成站内媒体代理（Base64 URL-safe，带 = padding）。
	encV := base64.URLEncoding.EncodeToString([]byte("https://cdn.example.com/v80-avc.mp4"))
	require.Contains(t, mpd, "/api/proxy/image/"+encV)
	encA := base64.URLEncoding.EncodeToString([]byte("https://cdn.example.com/a80.m4s"))
	require.Contains(t, mpd, "/api/proxy/image/"+encA)
}

func TestBilibiliPlayResolveDash_FallbackToAvcAndSkipEmptyAudio(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/x/web-interface/view":
			_, _ = w.Write([]byte(`{"code":0,"data":{"cid":43916333048}}`))
		case "/x/player/playurl":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"quality":            112,
					"accept_quality":     []int{112, 80, 64},
					"accept_description": []string{"1080P 高码率", "1080P 高清", "720P 高清"},
					"timelength":         60000,
					"dash": map[string]any{
						"video": []map[string]any{
							{"id": 112, "baseUrl": "https://cdn.example.com/v112-hvc.mp4", "codecs": "hvc1.1.6", "width": 1920, "height": 1080, "bandwidth": 3000000, "SegmentBase": map[string]string{"Initialization": "0-100", "indexRange": "101-200"}},
							{"id": 80, "baseUrl": "https://cdn.example.com/v80-avc.mp4", "codecs": "avc1.640033", "width": 1920, "height": 1080, "bandwidth": 1600000, "SegmentBase": map[string]string{"Initialization": "0-917", "indexRange": "918-3321"}},
							{"id": 64, "baseUrl": "https://cdn.example.com/v64-avc.mp4", "codecs": "avc1.4d401f", "width": 1280, "height": 720, "bandwidth": 800000, "SegmentBase": map[string]string{"Initialization": "0-10", "indexRange": "11-20"}},
						},
						"audio": []map[string]any{
							{"id": 30216, "baseUrl": "", "codecs": "mp4a.40.2", "bandwidth": 999999},
							{"id": 30280, "baseUrl": "https://cdn.example.com/a80.m4s", "codecs": "mp4a.40.2", "bandwidth": 92418, "SegmentBase": map[string]string{"Initialization": "0-836", "indexRange": "837-3216"}},
						},
					},
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "plugin.bilicomments.bili_cookie", "SESSDATA=abc"))
	svc := service.NewBilibiliPlayService(settings, network.NewClientFactoryForTest(server.Client())).WithAPIBase(server.URL)

	result, err := svc.ResolveDash(context.Background(), 7, "https://www.bilibili.com/video/BV18Jy6zoEFf", 112)
	require.NoError(t, err)
	// 112 档只有 hvc1，回退到最高的 avc1 档 80。
	require.Equal(t, 80, result.Quality)
	require.Contains(t, result.MPD, `codecs="avc1.640033"`)
	// 第一路音频 baseUrl 为空应被跳过，选 30280。
	require.Contains(t, result.MPD, `id="30280"`)
}

func TestBilibiliPlayResolveAudio_UsesSystemCredential(t *testing.T) {
	var gotCookie string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotCookie = r.Header.Get("Cookie")
		switch r.URL.Path {
		case "/x/web-interface/view":
			_, _ = w.Write([]byte(`{"code":0,"data":{"cid":43916333048}}`))
		case "/x/player/playurl":
			require.Equal(t, "16", r.URL.Query().Get("fnval"))
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"timelength": 973184,
					"dash": map[string]any{
						"audio": []map[string]any{
							{"id": 30216, "baseUrl": "https://cdn.example.com/a16.m4s", "codecs": "mp4a.40.2", "bandwidth": 65684},
							{"id": 30280, "baseUrl": "https://cdn.example.com/a80.m4s", "codecs": "mp4a.40.2", "bandwidth": 92418},
						},
					},
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	settings := newSettingsRepoStub()
	// 把系统级凭证和旧插件键设成不同值：系统级应该优先
	require.NoError(t, settings.Set(context.Background(), "site.bilibili.cookie", "SESSDATA=system"))
	require.NoError(t, settings.Set(context.Background(), "plugin.bilicomments.bili_cookie", "SESSDATA=plugin-old"))

	svc := service.NewBilibiliPlayService(settings, network.NewClientFactoryForTest(server.Client())).
		SetSiteCredential(service.NewSiteCredentialService(settings)).
		WithAPIBase(server.URL)
	result, err := svc.ResolveAudio(context.Background(), 1, "https://www.bilibili.com/video/BV18Jy6zoEFf")
	require.NoError(t, err)
	require.Equal(t, "https://cdn.example.com/a80.m4s", result.URL)
	require.InDelta(t, 973.184, result.DurationSeconds, 0.001)
	require.True(t, result.CookieUsed)
	require.Equal(t, "SESSDATA=system", gotCookie)
}

// TestBilibiliPlayResolve_UsesSiteCredentialCookie 契约 v2：B 站登录态按站点共享存，
// 播放器直接读 site.bilibili.cookie；旧插件键此时不该再被用到。
func TestBilibiliPlayResolve_UsesSiteCredentialCookie(t *testing.T) {
	var gotCookie string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/x/web-interface/view":
			gotCookie = r.Header.Get("Cookie")
			_, _ = w.Write([]byte(`{"code":0,"data":{"cid":137649199}}`))
		case "/x/player/playurl":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"quality":            80,
					"accept_quality":     []int{80},
					"accept_description": []string{"1080P 高清"},
					"durl":               []map[string]any{{"url": "https://cdn.example.com/v.mp4"}},
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	settings := newSettingsRepoStub()
	// 站点共享键有值，旧插件键也留着且值不同 —— 必须优先用站点键。
	require.NoError(t, settings.Set(context.Background(), "site.bilibili.cookie", "SESSDATA=site"))
	require.NoError(t, settings.Set(context.Background(), "plugin.bilicomments.bili_cookie", "SESSDATA=old"))

	svc := service.NewBilibiliPlayService(settings, network.NewClientFactoryForTest(server.Client())).
		WithAPIBase(server.URL).
		SetSiteCredential(service.NewSiteCredentialService(settings))

	result, err := svc.Resolve(context.Background(), 7, "https://www.bilibili.com/video/BV1GJ411x7h7/", 112)
	require.NoError(t, err)
	require.True(t, result.CookieUsed)
	require.Equal(t, "SESSDATA=site", gotCookie, "站点共享凭证优先于旧插件键")
}
