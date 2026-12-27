package service_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// manifestMapFrom 把静态 manifest 字节解析成 map（测试侧构造 feed 快照用，不暴露内部类型）。
func manifestMapFrom(t *testing.T, raw []byte) map[string]any {
	t.Helper()
	var m map[string]any
	require.NoError(t, json.Unmarshal(raw, &m))
	return m
}

func newReview2Svc(client *http.Client, feedURL, apiBase string, opts ...service.UpdateServiceOption) service.UpdateService {
	base := []service.UpdateServiceOption{
		service.WithUpdateSettingsRepo(newSettingsRepoStub()),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
	}
	if feedURL != "" {
		base = append(base, service.WithUpdateFeedURL(feedURL))
	}
	if apiBase != "" {
		base = append(base, service.WithUpdateAPIBase(apiBase))
	}
	base = append(base, opts...)
	return service.NewUpdateService(network.NewClientFactoryForTest(client), base...)
}

// ── N5：feed 候选材料校验走公开入口（Check），不再白盒直调 candidateFromFeedRelease ──

// TestUpdateService_FeedReject_CorruptManifest：manifest 校验失败（sha256 非法）时检查失败。
func TestUpdateService_FeedReject_CorruptManifest(t *testing.T) {
	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	manifest := map[string]any{
		"channel":       "stable",
		"version":       version,
		"commit":        "c1",
		"builtAt":       "2026-12-25T10:00:00Z",
		"schemaVersion": db.SchemaVersion,
		"assets": []map[string]any{{
			"arch": runtime.GOARCH, "name": assetName, "size": 10, "sha256": "too-short",
		}},
	}
	feed := feedDocumentJSON(t, "stable",
		feedReleaseJSON(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version, "<p>x</p>", manifest, nil), nil)

	feedSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/stable.json" {
			_, _ = w.Write(feed)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(feedSrv.Close)
	apiSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	t.Cleanup(apiSrv.Close)

	svc := newReview2Svc(feedSrv.Client(), feedSrv.URL, apiSrv.URL)
	_, err := svc.Check(context.Background())
	require.Error(t, err)
}

// TestUpdateService_FeedReject_ChannelMismatch：manifest 通道与请求通道不符时检查失败。
func TestUpdateService_FeedReject_ChannelMismatch(t *testing.T) {
	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "c1", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	devManifest := staticManifest(t, staticManifestOpts{
		channel: "dev", version: version, commit: "c1",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	feed := feedDocumentJSON(t, "stable",
		feedReleaseJSON(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version, "<p>x</p>", manifestMapFrom(t, devManifest), nil), nil)

	feedSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/stable.json" {
			_, _ = w.Write(feed)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(feedSrv.Close)
	apiSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	t.Cleanup(apiSrv.Close)

	svc := newReview2Svc(feedSrv.Client(), feedSrv.URL, apiSrv.URL)
	_, err := svc.Check(context.Background())
	require.Error(t, err)
}

// TestUpdateService_FeedReject_AssetHostDisallowed：资产地址 host 不在白名单时检查失败。
func TestUpdateService_FeedReject_AssetHostDisallowed(t *testing.T) {
	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "c1", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "c1",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	feed := feedDocumentJSON(t, "stable",
		feedReleaseJSON(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version, "<p>x</p>",
			manifestMapFrom(t, manifest), []map[string]any{{
				"name": assetName, "url": "https://evil.example.com/krss.tar.gz", "size": len(pkg), "arch": runtime.GOARCH,
			}}), nil)

	feedSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/stable.json" {
			_, _ = w.Write(feed)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(feedSrv.Close)
	apiSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	t.Cleanup(apiSrv.Close)

	svc := newReview2Svc(feedSrv.Client(), feedSrv.URL, apiSrv.URL)
	_, err := svc.Check(context.Background())
	require.Error(t, err)
}

// ── N1：feed / 非 API 源 403/429 不写持久化冷却，API 仍可回退 ──

// TestUpdateService_FeedLimited_FallsBackToAPI：feed 返回 403/429 不锁 API 通道，本次检查回退 API 成功；
// 新实例（无内存短缓存）再次检查仍能走 API，没有被持久化冷却挡住。
func TestUpdateService_FeedLimited_FallsBackToAPI(t *testing.T) {
	for _, status := range []int{http.StatusForbidden, http.StatusTooManyRequests} {
		var feedHits, apiHits int32
		apiSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			atomic.AddInt32(&apiHits, 1)
			_, _ = w.Write([]byte(`[{"tag_name":"v1.4.7","name":"v1.4.7","html_url":"https://github.com/x/y/releases/tag/v1.4.7","published_at":"2026-12-25T10:00:00Z","body_html":"<p>api</p>","draft":false,"prerelease":false,"assets":[]}]`))
		}))
		t.Cleanup(apiSrv.Close)
		feedSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			atomic.AddInt32(&feedHits, 1)
			w.Header().Set("Retry-After", "60")
			w.WriteHeader(status)
			_, _ = w.Write([]byte(`{"message":"feed rate limited"}`))
		}))
		t.Cleanup(feedSrv.Close)

		newSvc := func() service.UpdateService {
			return newReview2Svc(feedSrv.Client(), feedSrv.URL, apiSrv.URL)
		}

		info, err := newSvc().Check(context.Background())
		require.NoError(t, err, "status %d", status)
		require.Equal(t, "v1.4.7", info.LatestVersion)
		require.Equal(t, int32(1), atomic.LoadInt32(&feedHits))
		require.Equal(t, int32(1), atomic.LoadInt32(&apiHits))

		// 新实例（模拟重启）：feed 仍被限流，但持久化冷却不应存在，API 再次回退成功。
		info, err = newSvc().Check(context.Background())
		require.NoError(t, err, "status %d", status)
		require.Equal(t, "v1.4.7", info.LatestVersion)
		require.Equal(t, int32(2), atomic.LoadInt32(&feedHits))
		require.Equal(t, int32(2), atomic.LoadInt32(&apiHits))
	}
}

// ── N2：LastBody 超限不存 body 并清 ETag，304 回放不会拿到截断 JSON ──

// TestUpdateService_OversizedListBody_DropsETag：列表响应体超过持久化上限时不落 body、
// 同时清掉 ETag；下次请求不带 If-None-Match，避免 304 回放截断后的半截 JSON。
func TestUpdateService_OversizedListBody_DropsETag(t *testing.T) {
	big := strings.Repeat("x", (1<<20)+1024)
	list := []byte(`[{"tag_name":"v1.4.7","name":"v1.4.7","html_url":"https://github.com/x/y/releases/tag/v1.4.7","published_at":"2026-12-25T10:00:00Z","body_html":"<p>` + big + `</p>","draft":false,"prerelease":false,"assets":[]}]`)

	var listHits int32
	ifNoneMatch := "unset"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&listHits, 1)
		ifNoneMatch = r.Header.Get("If-None-Match")
		if ifNoneMatch != "" {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		w.Header().Set("ETag", `"etag-big"`)
		_, _ = w.Write(list)
	}))
	t.Cleanup(srv.Close)

	newSvc := func() service.UpdateService {
		return newReview2Svc(srv.Client(), "", srv.URL)
	}

	_, err := newSvc().Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, int32(1), atomic.LoadInt32(&listHits))

	// 新实例：超限 body 已被丢弃，ETag 也已清除，本次请求不得带 If-None-Match。
	_, err = newSvc().Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, int32(2), atomic.LoadInt32(&listHits))
	require.Equal(t, "", ifNoneMatch, "超限后 ETag 必须清除，不能再发条件请求")
}

// ── N3：atom link 里的 %2B 解码后再匹配 dev 版本 ──

// TestUpdateService_NonAPIDevAtom_PercentEncodedTag：atom href 里 + 被编码成 %2B 时，
// 解码后仍能识别为 dev 预发布并选中，manifest 按解码后的 tag 路径下载。
func TestUpdateService_NonAPIDevAtom_PercentEncodedTag(t *testing.T) {
	version := "1.4.8-dev.46+def5678"
	tag := "v" + version
	assetName := "krss-" + version + "-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "def5678", "2026-12-26T03:00:00Z", "dev", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "dev", version: version, commit: "def5678",
		builtAt: "2026-12-26T03:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})

	atom := `<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <title>1.4.8-dev.45+abc1234</title>
    <link rel="alternate" href="/` + nonAPIRepoPath + `/releases/tag/` + `v1.4.8-dev.45%2Babc1234` + `"/>
  </entry>
  <entry>
    <title>` + version + `</title>
    <link rel="alternate" href="/` + nonAPIRepoPath + `/releases/tag/` + `v1.4.8-dev.46%2Bdef5678` + `"/>
  </entry>
</feed>`

	var atomHits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasSuffix(r.URL.Path, "/releases"):
			http.NotFound(w, r)
		case strings.HasSuffix(r.URL.Path, "/releases.atom"):
			atomic.AddInt32(&atomHits, 1)
			_, _ = w.Write([]byte(atom))
		case r.URL.Path == "/"+nonAPIRepoPath+"/releases/download/"+tag+"/manifest.json":
			_, _ = w.Write(manifest)
		case strings.HasSuffix(r.URL.Path, assetName):
			_, _ = w.Write(pkg)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))
	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateNonAPIEnabled(true),
		service.WithUpdateNonAPIBase(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
	)

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "dev", info.Channel)
	require.Equal(t, version, info.LatestVersion)
	require.Equal(t, int32(1), atomic.LoadInt32(&atomHits))
}

// ── N4：dev 无 manifest 分支也把 API 列表 ETag/body 落盘，下次可 304 回放 ──

// TestUpdateService_DevNoManifest_PersistsListETag：dev 通道选中的 release 没有 manifest 时，
// 检查虽失败，但 API 列表 ETag/body 已持久化；新实例再次检查带 If-None-Match。
func TestUpdateService_DevNoManifest_PersistsListETag(t *testing.T) {
	dataDir := t.TempDir()
	list := []byte(`[{"tag_name":"v1.4.8-dev.46+def5678","name":"1.4.8-dev.46","prerelease":true,"html_url":"https://github.com/x/y/releases/tag/v1.4.8-dev.46+def5678","published_at":"2026-12-26T03:00:00Z","assets":[]}]`)

	var listHits int32
	ifNoneMatch := "unset"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&listHits, 1)
		ifNoneMatch = r.Header.Get("If-None-Match")
		if ifNoneMatch != "" {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		w.Header().Set("ETag", `"etag-dev"`)
		_, _ = w.Write(list)
	}))
	t.Cleanup(srv.Close)

	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))
	newSvc := func() service.UpdateService {
		return service.NewUpdateService(
			network.NewClientFactoryForTest(srv.Client()),
			service.WithUpdateAPIBase(srv.URL),
			service.WithUpdateDataDir(dataDir),
			service.WithUpdateSettingsRepo(settings),
			service.WithUpdateMode("managed"),
			service.WithUpdateArch(runtime.GOARCH),
			service.WithUpdateCurrentVersion("1.4.6"),
			service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
		)
	}

	_, err := newSvc().Check(context.Background())
	require.Error(t, err)
	require.ErrorIs(t, err, service.ErrUpdateCheckFailed)
	require.Contains(t, err.Error(), "no manifest")
	require.Equal(t, int32(1), atomic.LoadInt32(&listHits))

	// 新实例：列表 ETag 已落盘，本次请求必须带 If-None-Match。
	_, err = newSvc().Check(context.Background())
	require.Error(t, err)
	require.Equal(t, int32(2), atomic.LoadInt32(&listHits))
	require.Equal(t, `"etag-dev"`, ifNoneMatch)
}

// ── P1-3：stable 通道按版本形态排除 -dev 预发布（标记缺失也不放过） ──

// TestUpdateService_FeedStable_FiltersDevMorphologyWithoutFlag：
// feed 快照缺 prerelease 字段、但版本号带 -dev 后缀时，不得作为 stable latest。
func TestUpdateService_FeedStable_FiltersDevMorphologyWithoutFlag(t *testing.T) {
	stablePkg := buildUpdateTarball(t, fakeUpdateBinary("1.4.7", "stable7", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	stableManifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: "1.4.7", commit: "stable7",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz", pkg: stablePkg,
	})
	devManifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: "1.4.9-dev.1", commit: "dev1",
		builtAt: "2026-12-26T03:00:00Z", schema: db.SchemaVersion,
		assetName: "krss-1.4.9-dev.1-linux-" + runtime.GOARCH + ".tar.gz", pkg: stablePkg,
	})

	releases := []map[string]any{
		// prerelease 字段刻意缺省（false），但版本形态是 dev 预发布：必须排除。
		feedReleaseFull("1.4.9-dev.1", "v1.4.9-dev.1", "https://github.com/x/y/releases/tag/v1.4.9-dev.1",
			"<p>dev</p>", manifestMapFrom(t, devManifest), nil, false, false),
		feedReleaseFull("1.4.7", "v1.4.7", "https://github.com/x/y/releases/tag/v1.4.7",
			"<p>ok</p>", manifestMapFrom(t, stableManifest), nil, false, false),
	}
	feed := feedDocumentJSON(t, "stable", releases[0], releases)

	feedSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/stable.json" {
			_, _ = w.Write(feed)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(feedSrv.Close)
	apiSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	t.Cleanup(apiSrv.Close)

	svc := newReview2Svc(feedSrv.Client(), feedSrv.URL, apiSrv.URL)
	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "stable", info.Channel)
	require.Equal(t, "1.4.7", info.LatestVersion, "dev 形态快照必须被过滤，latest 取正式版 1.4.7")
}

// TestUpdateService_GitHubStable_FiltersDevMorphologyWithoutFlag：
// GitHub 列表项 prerelease=false，但 tag 带 -dev 后缀时，stable 通道同样排除。
func TestUpdateService_GitHubStable_FiltersDevMorphologyWithoutFlag(t *testing.T) {
	list := []byte(`[
  {"tag_name":"v1.4.9-dev.1","name":"v1.4.9-dev.1","html_url":"https://github.com/x/y/releases/tag/v1.4.9-dev.1","published_at":"2026-12-26T03:00:00Z","body_html":"<p>dev</p>","draft":false,"prerelease":false,"assets":[]},
  {"tag_name":"v1.4.7","name":"v1.4.7","html_url":"https://github.com/x/y/releases/tag/v1.4.7","published_at":"2026-12-25T10:00:00Z","body_html":"<p>ok</p>","draft":false,"prerelease":false,"assets":[]}
]`)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(list)
	}))
	t.Cleanup(srv.Close)

	svc := newReview2Svc(srv.Client(), "", srv.URL)
	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "v1.4.7", info.LatestVersion, "dev 形态 tag 必须被过滤")
}

// ── #2：manifest 无 id 回退静态源 browser_download_url 时，403/429 不写持久化冷却 ──

// stubReleaseTransport 按请求 host 本地应答：api.github.com 给 API 列表，github.com 给静态源 manifest，
// feed 候选 host 一律 404。不向真实地址出网。
type stubReleaseTransport struct {
	apiHits      int32
	staticHits   int32
	status       int
	manifestBody string
}

func (t *stubReleaseTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	switch req.URL.Hostname() {
	case "api.github.com":
		if strings.HasSuffix(req.URL.Path, "/releases") {
			atomic.AddInt32(&t.apiHits, 1)
			resp := stubReviewResponse(http.StatusOK, []byte(`[
				{"tag_name":"v1.4.8-dev.46+def5678","name":"1.4.8-dev.46","prerelease":true,"draft":false,
				 "html_url":"https://github.com/kue02/Krss/releases/tag/v1.4.8-dev.46+def5678",
				 "published_at":"2026-12-26T03:00:00Z",
				 "assets":[{"name":"manifest.json","browser_download_url":"https://github.com/kue02/Krss/releases/download/v1.4.8-dev.46+def5678/manifest.json","size":128}]}
			]`))
			resp.Request = req
			return resp, nil
		}
	case "github.com":
		if strings.Contains(req.URL.Path, "manifest.json") {
			atomic.AddInt32(&t.staticHits, 1)
			resp := stubReviewResponse(t.status, []byte(t.manifestBody))
			resp.Request = req
			return resp, nil
		}
	}
	resp := stubReviewResponse(http.StatusNotFound, nil)
	resp.Request = req
	return resp, nil
}

func stubReviewResponse(status int, body []byte) *http.Response {
	return &http.Response{
		StatusCode: status,
		Body:       io.NopCloser(bytes.NewReader(body)),
		Header:     http.Header{},
	}
}

// TestUpdateService_GitHubManifestStaticSource_LimitedDoesNotPersistCooldown：
// Release 资产无 id 时 manifest 回退静态源 browser_download_url（github.com，与 API host api.github.com 不同），
// 静态源的 403/429 是偶发限流，不写持久化冷却；新实例（无内存短缓存）必须重新打 API 列表，
// 不能被上个实例留下的冷却锁死 API 通道。dev 通道把 manifest 限流向上抛出，是可观测冷却是否落盘的路径。
func TestUpdateService_GitHubManifestStaticSource_LimitedDoesNotPersistCooldown(t *testing.T) {
	for _, status := range []int{http.StatusForbidden, http.StatusTooManyRequests} {
		dataDir := t.TempDir()
		tr := &stubReleaseTransport{
			status:       status,
			manifestBody: `{"message":"static source limited"}`,
		}

		settings := newSettingsRepoStub()
		require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))

		newSvc := func() service.UpdateService {
			return service.NewUpdateService(
				network.NewClientFactoryForTest(&http.Client{Transport: tr}),
				service.WithUpdateNonAPIEnabled(false),
				service.WithUpdateDataDir(dataDir),
				service.WithUpdateSettingsRepo(settings),
				service.WithUpdateMode("managed"),
				service.WithUpdateArch(runtime.GOARCH),
				service.WithUpdateCurrentVersion("1.4.6"),
				service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
			)
		}

		// 第一次检查：API 列表成功，manifest 静态源限流；dev 通道把限流向上抛出。
		_, err := newSvc().Check(context.Background())
		require.ErrorIs(t, err, service.ErrUpdateRateLimited, "status %d", status)
		require.Equal(t, int32(1), atomic.LoadInt32(&tr.apiHits), "status %d", status)
		require.Equal(t, int32(1), atomic.LoadInt32(&tr.staticHits), "status %d", status)

		// 新实例（模拟重启）：静态源限流没有写持久化冷却，API 列表必须重新出网。
		_, err = newSvc().Check(context.Background())
		require.ErrorIs(t, err, service.ErrUpdateRateLimited, "status %d", status)
		require.Equal(t, int32(2), atomic.LoadInt32(&tr.apiHits), "静态源限流不得锁 API 通道，重启后必须重试 API 列表")
		require.Equal(t, int32(2), atomic.LoadInt32(&tr.staticHits), "status %d", status)
	}
}

// ── #2 反向：manifest 带 id 走 API origin（apiBase 同源）时，403/429 必须写持久化冷却 ──

// stubAPIManifestTransport 按请求 host/path 本地应答：api.github.com 的列表端点 200；
// API 资产接口（/repos/.../releases/assets/<id>）回限定状态；github.com 静态源一律 404，
// 不应被命中。不向真实地址出网。
type stubAPIManifestTransport struct {
	listHits   int32
	assetHits  int32
	status     int
	manifestID int64
}

func (t *stubAPIManifestTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	switch req.URL.Hostname() {
	case "api.github.com":
		switch {
		case strings.HasSuffix(req.URL.Path, "/releases"):
			atomic.AddInt32(&t.listHits, 1)
			resp := stubReviewResponse(http.StatusOK, []byte(`[
				{"tag_name":"v1.4.8-dev.46+def5678","name":"1.4.8-dev.46","prerelease":true,"draft":false,
				 "html_url":"https://github.com/kue02/Krss/releases/tag/v1.4.8-dev.46+def5678",
				 "published_at":"2026-12-26T03:00:00Z",
				 "assets":[{"id":`+strconv.FormatInt(t.manifestID, 10)+`,"name":"manifest.json","browser_download_url":"https://github.com/kue02/Krss/releases/download/v1.4.8-dev.46+def5678/manifest.json","size":128}]}
			]`))
			resp.Request = req
			return resp, nil
		case strings.HasSuffix(req.URL.Path, "/releases/assets/"+strconv.FormatInt(t.manifestID, 10)):
			atomic.AddInt32(&t.assetHits, 1)
			resp := stubReviewResponse(t.status, []byte(`{"message":"api origin limited"}`))
			resp.Request = req
			return resp, nil
		}
	}
	resp := stubReviewResponse(http.StatusNotFound, nil)
	resp.Request = req
	return resp, nil
}

// TestUpdateService_GitHubManifestAPISource_LimitedPersistsCooldown：
// Release 资产带 id 时 manifest 走 apiBase 同源的 API 资产接口（同 origin），API origin 上的
// 403/429 必须写持久化冷却；新实例（无内存短缓存）冷却期 0 出网，不得再打 API 列表或资产接口。
func TestUpdateService_GitHubManifestAPISource_LimitedPersistsCooldown(t *testing.T) {
	for _, status := range []int{http.StatusForbidden, http.StatusTooManyRequests} {
		dataDir := t.TempDir()
		tr := &stubAPIManifestTransport{status: status, manifestID: 101}

		settings := newSettingsRepoStub()
		require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))

		newSvc := func() service.UpdateService {
			return service.NewUpdateService(
				network.NewClientFactoryForTest(&http.Client{Transport: tr}),
				service.WithUpdateNonAPIEnabled(false),
				service.WithUpdateDataDir(dataDir),
				service.WithUpdateSettingsRepo(settings),
				service.WithUpdateMode("managed"),
				service.WithUpdateArch(runtime.GOARCH),
				service.WithUpdateCurrentVersion("1.4.6"),
				service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
			)
		}

		// 第一次检查：API 列表成功，manifest 走 API origin 被限流；dev 通道把限流向上抛出。
		_, err := newSvc().Check(context.Background())
		require.ErrorIs(t, err, service.ErrUpdateRateLimited, "status %d", status)
		require.Equal(t, int32(1), atomic.LoadInt32(&tr.listHits), "status %d", status)
		require.Equal(t, int32(1), atomic.LoadInt32(&tr.assetHits), "status %d", status)

		// 新实例（模拟重启）：API origin 限流已写持久化冷却，冷却期 0 出网，列表/资产都不再打。
		_, err = newSvc().Check(context.Background())
		require.ErrorIs(t, err, service.ErrUpdateRateLimited, "status %d", status)
		require.Equal(t, int32(1), atomic.LoadInt32(&tr.listHits), "API origin 冷却期不得再打 API 列表")
		require.Equal(t, int32(1), atomic.LoadInt32(&tr.assetHits), "API origin 冷却期不得再打资产接口")
	}
}

// ── #5/#6：同 host 异 scheme/异端口不写持久冷却；显式默认端口（:443/:80）与省略端口归为同 origin ──

// stubOriginTransport 按请求路径本地应答：列表端点 200（资产无 id，manifest 回退到
// browser_download_url 指向的自定义地址），manifest 地址回限定状态；不向真实地址出网。
type stubOriginTransport struct {
	listHits     int32
	manifestHits int32
	status       int
	manifestURL  string
}

func (t *stubOriginTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	switch {
	case strings.HasSuffix(req.URL.Path, "/releases"):
		atomic.AddInt32(&t.listHits, 1)
		list := `[
			{"tag_name":"v1.4.8-dev.46+def5678","name":"1.4.8-dev.46","prerelease":true,"draft":false,
			 "html_url":"https://github.com/kue02/Krss/releases/tag/v1.4.8-dev.46+def5678",
			 "published_at":"2026-12-26T03:00:00Z",
			 "assets":[{"name":"manifest.json","browser_download_url":"` + t.manifestURL + `","size":128}]}
		]`
		resp := stubReviewResponse(http.StatusOK, []byte(list))
		resp.Request = req
		return resp, nil
	case strings.Contains(req.URL.Path, "manifest.json"):
		atomic.AddInt32(&t.manifestHits, 1)
		resp := stubReviewResponse(t.status, []byte(`{"message":"origin limited"}`))
		resp.Request = req
		return resp, nil
	}
	resp := stubReviewResponse(http.StatusNotFound, nil)
	resp.Request = req
	return resp, nil
}

// TestUpdateService_ManifestOriginCooldown：按 origin（scheme + hostname + 归一化端口）判定是否写
// 持久冷却。同 host 异 scheme/异端口属异 origin，限流只走 30s 短缓存、重启后必须重试 API 列表；
// 显式默认端口（https:443 / http:80）与省略端口归一为同 origin，限流写持久冷却、冷却期 0 出网。
// scheme 大小写不敏感（HTTPS:// 与 https:// 同 origin），IPv6 字面量（[::1]）按 host + 端口比对。
func TestUpdateService_ManifestOriginCooldown(t *testing.T) {
	manifestPath := "/kue02/Krss/releases/download/v1.4.8-dev.46+def5678/manifest.json"
	cases := []struct {
		name        string
		apiBase     string
		manifestURL string
		persist     bool
	}{
		{
			name:        "same host different port does not persist",
			apiBase:     "https://api.github.com",
			manifestURL: "https://api.github.com:8443" + manifestPath,
			persist:     false,
		},
		{
			name:        "same host different scheme does not persist",
			apiBase:     "http://api.github.com",
			manifestURL: "https://api.github.com" + manifestPath,
			persist:     false,
		},
		{
			name:        "https explicit 443 equals omitted port",
			apiBase:     "https://api.github.com:443",
			manifestURL: "https://api.github.com" + manifestPath,
			persist:     true,
		},
		{
			name:        "https omitted port equals explicit 443",
			apiBase:     "https://api.github.com",
			manifestURL: "https://api.github.com:443" + manifestPath,
			persist:     true,
		},
		{
			name:        "http explicit 80 equals omitted port",
			apiBase:     "http://api.github.com:80",
			manifestURL: "http://api.github.com" + manifestPath,
			persist:     true,
		},
		{
			name:        "uppercase scheme same origin persists",
			apiBase:     "https://api.github.com",
			manifestURL: "HTTPS://api.github.com" + manifestPath,
			persist:     true,
		},
		{
			name:        "IPv6 same host and port same origin persists",
			apiBase:     "http://[::1]:8080",
			manifestURL: "http://[::1]:8080" + manifestPath,
			persist:     true,
		},
		{
			name:        "IPv6 different port does not persist",
			apiBase:     "http://[::1]:8080",
			manifestURL: "http://[::1]:8081" + manifestPath,
			persist:     false,
		},
	}

	for _, status := range []int{http.StatusForbidden, http.StatusTooManyRequests} {
		for _, tc := range cases {
			t.Run(fmt.Sprintf("%s/status=%d", tc.name, status), func(t *testing.T) {
				dataDir := t.TempDir()
				tr := &stubOriginTransport{status: status, manifestURL: tc.manifestURL}

				settings := newSettingsRepoStub()
				require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))

				newSvc := func() service.UpdateService {
					return service.NewUpdateService(
						network.NewClientFactoryForTest(&http.Client{Transport: tr}),
						service.WithUpdateAPIBase(tc.apiBase),
						service.WithUpdateNonAPIEnabled(false),
						service.WithUpdateDataDir(dataDir),
						service.WithUpdateSettingsRepo(settings),
						service.WithUpdateMode("managed"),
						service.WithUpdateArch(runtime.GOARCH),
						service.WithUpdateCurrentVersion("1.4.6"),
						service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
					)
				}

				// 第一次检查：列表成功，manifest 被限流；dev 通道把限流向上抛出。
				_, err := newSvc().Check(context.Background())
				require.ErrorIs(t, err, service.ErrUpdateRateLimited, "status %d", status)
				require.Equal(t, int32(1), atomic.LoadInt32(&tr.listHits), "status %d", status)
				require.Equal(t, int32(1), atomic.LoadInt32(&tr.manifestHits), "status %d", status)

				// 新实例（模拟重启）：同 origin 限流写持久冷却，冷却期 0 出网；异 origin 不持久锁通道，必须重试列表/资产。
				_, err = newSvc().Check(context.Background())
				require.ErrorIs(t, err, service.ErrUpdateRateLimited, "status %d", status)
				if tc.persist {
					require.Equal(t, int32(1), atomic.LoadInt32(&tr.listHits), "同 origin 冷却期不得再打 API 列表")
					require.Equal(t, int32(1), atomic.LoadInt32(&tr.manifestHits), "同 origin 冷却期不得再打资产接口")
				} else {
					require.Equal(t, int32(2), atomic.LoadInt32(&tr.listHits), "异 origin 不得持久锁 API 通道，重启后必须重试列表")
					require.Equal(t, int32(2), atomic.LoadInt32(&tr.manifestHits), "异 origin 不得持久锁 API 通道，重启后必须重试资产")
				}
			})
		}
	}
}
