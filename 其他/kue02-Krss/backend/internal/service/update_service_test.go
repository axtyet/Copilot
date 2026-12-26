package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// newGitHubStub 起一个假的 GitHub API；releases 列表接口返回给定 JSON，
// 并记录命中次数与收到的请求头。
func newGitHubStub(t *testing.T, status int, body string) (*httptest.Server, *int32, *http.Header) {
	t.Helper()
	var hits int32
	var lastHeader http.Header
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		lastHeader = r.Header.Clone()
		require.Contains(t, r.URL.Path, "/repos/")
		require.True(t, strings.HasSuffix(r.URL.Path, "/releases"), "unexpected path: %s", r.URL.Path)
		require.Equal(t, "50", r.URL.Query().Get("per_page"), "要一次取满 50 条，否则会少列版本")
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		_, _ = w.Write([]byte(body))
	}))
	t.Cleanup(srv.Close)
	return srv, &hits, &lastHeader
}

func newUpdateService(t *testing.T, srv *httptest.Server, current string) service.UpdateService {
	t.Helper()
	return service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateCurrentVersion(current),
	)
}

// releaseJSON 造一条 GitHub release（列表接口返回的数组元素）。
func releaseJSON(tag, name, publishedAt, bodyHTML string) string {
	return fmt.Sprintf(`{
  "tag_name": %q,
  "name": %q,
  "html_url": "https://github.com/kue02/krss/releases/tag/%s",
  "published_at": %q,
  "body_html": %q,
  "draft": false,
  "prerelease": false,
  "assets": []
}`, tag, name, tag, publishedAt, bodyHTML)
}

// releasesJSON 把若干条 release 拼成列表接口返回的数组。
func releasesJSON(items ...string) string {
	return "[" + strings.Join(items, ",") + "]"
}

func simpleRelease(tag, bodyHTML string) string {
	return releaseJSON(tag, tag, "2026-12-01T10:00:00Z", bodyHTML)
}

const sampleReleaseJSON = `[{
  "tag_name": "v9.9.9",
  "name": "v9.9.9",
  "html_url": "https://github.com/kue02/krss/releases/tag/v9.9.9",
  "published_at": "2026-12-01T10:00:00Z",
  "body_html": "<h2>9.9.9</h2><ul><li>新功能</li></ul>",
  "draft": false,
  "prerelease": false,
  "assets": [
    {"name": "krss-linux-amd64", "browser_download_url": "https://example.com/dl/krss-linux-amd64", "size": 12345678}
  ]
}]`

func TestUpdateService_Check_UpdateAvailable(t *testing.T) {
	srv, hits, lastHeader := newGitHubStub(t, http.StatusOK, sampleReleaseJSON)
	svc := newUpdateService(t, srv, "1.4.0")

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.NotNil(t, info)

	require.Equal(t, "1.4.0", info.CurrentVersion)
	require.Equal(t, "v9.9.9", info.LatestVersion)
	require.True(t, info.HasUpdate)
	require.Equal(t, "v9.9.9", info.ReleaseName)
	require.Equal(t, "https://github.com/kue02/krss/releases/tag/v9.9.9", info.ReleaseURL)
	require.Equal(t, "2026-12-01T10:00:00Z", info.PublishedAt)
	require.Contains(t, info.ReleaseNotesHTML, "新功能")
	require.Len(t, info.Assets, 1)
	require.Equal(t, "krss-linux-amd64", info.Assets[0].Name)
	require.Equal(t, "https://example.com/dl/krss-linux-amd64", info.Assets[0].URL)
	require.Equal(t, int64(12345678), info.Assets[0].Size)

	// 详情页要「自当前版本之后的全部更新」，所以同样一版也要出现在列表里
	require.Len(t, info.Releases, 1)
	require.Equal(t, "v9.9.9", info.Releases[0].Version)
	require.Equal(t, "https://github.com/kue02/krss/releases/tag/v9.9.9", info.Releases[0].URL)
	require.Contains(t, info.Releases[0].NotesHTML, "新功能")

	// 必须用 html 媒体类型，才能拿到渲染好的 body_html
	require.Equal(t, "application/vnd.github.html+json", lastHeader.Get("Accept"))
	require.Equal(t, int32(1), atomic.LoadInt32(hits))
}

func TestUpdateService_Check_UpToDate(t *testing.T) {
	body := releasesJSON(simpleRelease("v1.4.0", ""))
	srv, _, _ := newGitHubStub(t, http.StatusOK, body)
	svc := newUpdateService(t, srv, "1.4.0")

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.False(t, info.HasUpdate)
	require.Equal(t, "v1.4.0", info.LatestVersion)
	require.Empty(t, info.Releases, "当前版本自身不算更新")
	require.NotNil(t, info.CurrentRelease, "已是最新时也要能回看当前版本的说明")
	require.Equal(t, "v1.4.0", info.CurrentRelease.Version)
}

func TestUpdateService_Check_CurrentReleaseIncludesNotes(t *testing.T) {
	// 已是最新时前端要展示「当前版本自身」的发布说明：CurrentRelease 得带上正文。
	body := releasesJSON(
		simpleRelease("v1.5.0", "<p>new</p>"),
		simpleRelease("v1.4.0", "<p>current notes</p>"),
		simpleRelease("v1.3.0", "<p>old</p>"),
	)
	srv, _, _ := newGitHubStub(t, http.StatusOK, body)
	svc := newUpdateService(t, srv, "1.4.0")

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.True(t, info.HasUpdate)
	require.Len(t, info.Releases, 1, "当前版本自身不进 releases")
	require.NotNil(t, info.CurrentRelease)
	require.Equal(t, "v1.4.0", info.CurrentRelease.Version)
	require.Contains(t, info.CurrentRelease.NotesHTML, "current notes")
}

func TestUpdateService_Check_CurrentReleaseNilWhenNotListed(t *testing.T) {
	// 仓库里没有当前版本这一条时（当前版本号可能来自别处），CurrentRelease 为 nil。
	body := releasesJSON(simpleRelease("v1.5.0", "<p>new</p>"))
	srv, _, _ := newGitHubStub(t, http.StatusOK, body)
	svc := newUpdateService(t, srv, "1.4.0")

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Nil(t, info.CurrentRelease)
}

func TestUpdateService_Check_OlderLatestIsNotUpdate(t *testing.T) {
	body := releasesJSON(releaseJSON("v1.3.0", "", "2026-01-01T00:00:00Z", ""))
	srv, _, _ := newGitHubStub(t, http.StatusOK, body)
	svc := newUpdateService(t, srv, "1.4.0")

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.False(t, info.HasUpdate)
	// name 为空时回退到 tag
	require.Equal(t, "v1.3.0", info.ReleaseName)
	require.Empty(t, info.Releases)
	require.Nil(t, info.CurrentRelease, "列表里没有当前版本这一条时为空")
}

func TestUpdateService_Check_FourSegmentVersions(t *testing.T) {
	cases := []struct {
		current string
		latest  string
		want    bool
	}{
		{"1.1.9.1", "1.1.9.2", true},
		{"1.1.9.1", "1.1.9.1", false},
		{"1.1.9.1", "1.1.9", false},
		{"1.10.0", "1.9.9", false},
	}
	for _, tc := range cases {
		body := releasesJSON(simpleRelease(tc.latest, ""))
		srv, _, _ := newGitHubStub(t, http.StatusOK, body)
		svc := newUpdateService(t, srv, tc.current)
		info, err := svc.Check(context.Background())
		require.NoError(t, err)
		require.Equal(t, tc.want, info.HasUpdate, "current=%s latest=%s", tc.current, tc.latest)
	}
}

func TestUpdateService_Check_ReleasesSinceCurrentVersion(t *testing.T) {
	// 详情页要展示「自当前版本之后的所有更新」：老的版本要被滤掉，新的全留下，
	// 且按版本从新到旧排（列表接口按创建时间倒序，热修版本可能后发却号更小）。
	body := releasesJSON(
		simpleRelease("v1.2.0", "<p>1.2</p>"),
		simpleRelease("v1.4.1", "<p>1.4.1</p>"),
		simpleRelease("v1.3.0", "<p>1.3</p>"),
		simpleRelease("v1.1.0", "<p>1.1</p>"),
	)
	srv, _, _ := newGitHubStub(t, http.StatusOK, body)
	svc := newUpdateService(t, srv, "1.2.0")

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.True(t, info.HasUpdate)
	require.Equal(t, "v1.4.1", info.LatestVersion)

	require.Len(t, info.Releases, 2)
	require.Equal(t, "v1.4.1", info.Releases[0].Version)
	require.Equal(t, "v1.3.0", info.Releases[1].Version)
	require.Contains(t, info.Releases[1].NotesHTML, "1.3")
}

func TestUpdateService_Check_SkipsDraftAndPrerelease(t *testing.T) {
	// 草稿不该被外人看到；预发布版推给所有人会把非 beta 用户带到不稳定的版本上。
	body := `[
  {"tag_name":"v2.0.0","name":"v2.0.0","html_url":"x","published_at":"2026-12-01T00:00:00Z","body_html":"<p>draft</p>","draft":true,"prerelease":false,"assets":[]},
  {"tag_name":"v1.9.0","name":"v1.9.0","html_url":"x","published_at":"2026-12-01T00:00:00Z","body_html":"<p>beta</p>","draft":false,"prerelease":true,"assets":[]},
  {"tag_name":"v1.5.0","name":"v1.5.0","html_url":"x","published_at":"2026-12-01T00:00:00Z","body_html":"<p>stable</p>","draft":false,"prerelease":false,"assets":[]}
]`
	srv, _, _ := newGitHubStub(t, http.StatusOK, body)
	svc := newUpdateService(t, srv, "1.4.0")

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "v1.5.0", info.LatestVersion)
	require.Len(t, info.Releases, 1)
	require.Equal(t, "v1.5.0", info.Releases[0].Version)
}

func TestUpdateService_Check_EmptyReleaseListFails(t *testing.T) {
	// 仓库一个正式 Release 都没有（全被过滤掉）时按「找不到 Release」处理，
	// 而不是报一个笼统的失败。
	srv, _, _ := newGitHubStub(t, http.StatusOK, `[]`)
	svc := newUpdateService(t, srv, "1.4.0")

	_, err := svc.Check(context.Background())
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateReleaseNotFound))
	require.True(t, errors.Is(err, service.ErrUpdateCheckFailed))
}

func TestUpdateService_Check_EmptyTagIsSkipped(t *testing.T) {
	// 没有 tag 的条目算坏数据，直接跳过；只剩坏数据时等同于「找不到 Release」。
	body := releasesJSON(
		releaseJSON("", "", "2026-12-01T00:00:00Z", "<p>bad</p>"),
		simpleRelease("v1.5.0", "<p>ok</p>"),
	)
	srv, _, _ := newGitHubStub(t, http.StatusOK, body)
	svc := newUpdateService(t, srv, "1.4.0")

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "v1.5.0", info.LatestVersion)
	require.Len(t, info.Releases, 1)

	onlyBad := releasesJSON(releaseJSON("", "", "2026-12-01T00:00:00Z", ""))
	srv2, _, _ := newGitHubStub(t, http.StatusOK, onlyBad)
	svc2 := newUpdateService(t, srv2, "1.4.0")
	_, err = svc2.Check(context.Background())
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateReleaseNotFound))
}

func TestUpdateService_Check_CachesWithinTTL(t *testing.T) {
	srv, hits, _ := newGitHubStub(t, http.StatusOK, sampleReleaseJSON)
	svc := newUpdateService(t, srv, "1.4.0")

	_, err := svc.Check(context.Background())
	require.NoError(t, err)
	_, err = svc.Check(context.Background())
	require.NoError(t, err)
	_, err = svc.Check(context.Background())
	require.NoError(t, err)

	require.Equal(t, int32(1), atomic.LoadInt32(hits), "cached result should hit GitHub only once")
}

func TestUpdateService_Check_FailureIsCachedBriefly(t *testing.T) {
	// 失败也挡 30s：网络失败/限流后反复点重试不能每次都真打 GitHub 匿名接口；
	// 过期后必须重新尝试（网络恢复后要能恢复正常）。
	srv, hits, _ := newGitHubStub(t, http.StatusInternalServerError, `{"message":"boom"}`)
	now := time.Date(2026, 12, 26, 10, 0, 0, 0, time.UTC)
	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateCurrentVersion("1.4.0"),
		service.WithUpdateNow(func() time.Time { return now }),
	)

	_, err := svc.Check(context.Background())
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateCheckFailed))
	require.Equal(t, int32(1), atomic.LoadInt32(hits))

	_, err = svc.Check(context.Background())
	require.Error(t, err)
	require.Equal(t, int32(1), atomic.LoadInt32(hits), "30s 内的重试应复用失败结果，不重复出网")

	now = now.Add(31 * time.Second)
	_, err = svc.Check(context.Background())
	require.Error(t, err)
	require.Equal(t, int32(2), atomic.LoadInt32(hits), "失败缓存过期后应重新尝试")
}

func TestUpdateService_Check_ConcurrentColdStartHitsGitHubOnce(t *testing.T) {
	// 冷缓存下 10 个并发请求必须只出网一次（GitHub 匿名配额每小时 60 次，
	// 多端同时打开「关于」页不能把配额打穿）。
	var hits int32
	release := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		<-release // 卡住第一次请求，让其余请求都堆在 singleflight 里
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(sampleReleaseJSON))
	}))
	t.Cleanup(srv.Close)

	svc := newUpdateService(t, srv, "1.4.0")

	const n = 10
	var wg sync.WaitGroup
	errs := make([]error, n)
	infos := make([]*service.UpdateInfo, n)
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			infos[i], errs[i] = svc.Check(context.Background())
		}(i)
	}

	// 等所有 goroutine 都进到 Check 里，再放行桩响应。
	require.Eventually(t, func() bool { return atomic.LoadInt32(&hits) == 1 }, 2*time.Second, 5*time.Millisecond)
	time.Sleep(100 * time.Millisecond)
	close(release)
	wg.Wait()

	for i := 0; i < n; i++ {
		require.NoError(t, errs[i])
		require.NotNil(t, infos[i])
		require.Equal(t, "v9.9.9", infos[i].LatestVersion)
	}
	require.Equal(t, int32(1), atomic.LoadInt32(&hits), "concurrent cold-start must collapse into one GitHub call")
}

func TestUpdateService_Check_RateLimited(t *testing.T) {
	// 403 / 429 是「被限流」，要和「连不上」分开：前端提示不同，用户也不会一直重试。
	for _, status := range []int{http.StatusForbidden, http.StatusTooManyRequests} {
		srv, _, _ := newGitHubStub(t, status, `{"message":"API rate limit exceeded"}`)
		svc := newUpdateService(t, srv, "1.4.0")

		_, err := svc.Check(context.Background())
		require.Error(t, err)
		require.True(t, errors.Is(err, service.ErrUpdateRateLimited), "status %d", status)
		// 仍然是 update check 失败的一种，兜底分支也能认
		require.True(t, errors.Is(err, service.ErrUpdateCheckFailed))
	}
}

func TestUpdateService_Check_RateLimitedResetTimeAndCached(t *testing.T) {
	// 限流响应头里的重置时间要带到错误类型（handler 会回给前端显示）；
	// 并且 30s 内重复检查不能继续打 GitHub（限流期间越重试越糟）。
	reset := time.Now().UTC().Add(20 * time.Minute).Truncate(time.Second)
	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		w.Header().Set("X-RateLimit-Reset", fmt.Sprintf("%d", reset.Unix()))
		w.WriteHeader(http.StatusForbidden)
		_, _ = w.Write([]byte(`{"message":"API rate limit exceeded"}`))
	}))
	t.Cleanup(srv.Close)

	svc := newUpdateService(t, srv, "1.4.0")
	for i := 0; i < 2; i++ {
		_, err := svc.Check(context.Background())
		require.Error(t, err)
		require.True(t, errors.Is(err, service.ErrUpdateRateLimited))
		var rateLimited *service.UpdateRateLimitedError
		require.True(t, errors.As(err, &rateLimited))
		require.Equal(t, reset, rateLimited.ResetAt.UTC())
	}
	require.Equal(t, int32(1), atomic.LoadInt32(&hits), "限流失败应被短缓存挡住重复出网")

	// Retry-After 秒数（次级限流）也能解析
	srvRetry := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Retry-After", "120")
		w.WriteHeader(http.StatusTooManyRequests)
		_, _ = w.Write([]byte(`{"message":"secondary rate limit"}`))
	}))
	t.Cleanup(srvRetry.Close)
	svcRetry := newUpdateService(t, srvRetry, "1.4.0")
	before := time.Now()
	_, err := svcRetry.Check(context.Background())
	require.Error(t, err)
	var rateLimited *service.UpdateRateLimitedError
	require.True(t, errors.As(err, &rateLimited))
	require.WithinDuration(t, before.Add(120*time.Second), rateLimited.ResetAt, 5*time.Second)
}

func TestUpdateService_Check_ReleaseNotFound(t *testing.T) {
	srv, _, _ := newGitHubStub(t, http.StatusNotFound, `{"message":"Not Found"}`)
	svc := newUpdateService(t, srv, "1.4.0")

	_, err := svc.Check(context.Background())
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateReleaseNotFound))
	require.True(t, errors.Is(err, service.ErrUpdateCheckFailed))
}

func TestUpdateService_Check_OtherStatusIsGenericFailure(t *testing.T) {
	srv, _, _ := newGitHubStub(t, http.StatusInternalServerError, `{"message":"boom"}`)
	svc := newUpdateService(t, srv, "1.4.0")

	_, err := svc.Check(context.Background())
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateCheckFailed))
	require.False(t, errors.Is(err, service.ErrUpdateRateLimited))
	require.False(t, errors.Is(err, service.ErrUpdateReleaseNotFound))
}

func TestUpdateService_Check_NonJSONBodyFails(t *testing.T) {
	srv, _, _ := newGitHubStub(t, http.StatusOK, `<html>not json</html>`)
	svc := newUpdateService(t, srv, "1.4.0")

	_, err := svc.Check(context.Background())
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateCheckFailed))
}

func TestUpdateService_Check_OversizedResponseFails(t *testing.T) {
	// 超过 updateMaxResponseBytes（8MiB）要明确报「响应过大」，不能塌缩成 decode 错误。
	big := strings.Repeat("x", (8<<20)+1024)
	body := `[{"tag_name":"v9.9.9","body_html":"` + big + `"}]`
	srv, _, _ := newGitHubStub(t, http.StatusOK, body)
	svc := newUpdateService(t, srv, "1.4.0")

	_, err := svc.Check(context.Background())
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateCheckFailed))
	require.Contains(t, err.Error(), "too large")
}

func TestUpdateService_Check_ContextCanceled(t *testing.T) {
	srv, _, _ := newGitHubStub(t, http.StatusOK, sampleReleaseJSON)
	svc := newUpdateService(t, srv, "1.4.0")

	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	_, err := svc.Check(ctx)
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateCheckFailed))
	require.True(t, errors.Is(err, context.Canceled), "canceled 要能被 errors.Is 认出来")
}

func TestUpdateService_Check_CallerCancelDoesNotFailOtherWaiters(t *testing.T) {
	// 共享的那次出网不能绑在第一个调用方的 ctx 上：
	// 一个人关掉标签页，排队等同一份结果的其他人不该跟着收到取消错误。
	var hits int32
	release := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		<-release
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(sampleReleaseJSON))
	}))
	t.Cleanup(srv.Close)

	svc := newUpdateService(t, srv, "1.4.0")

	ctx, cancel := context.WithCancel(context.Background())
	canceled := make(chan error, 1)
	go func() {
		_, err := svc.Check(ctx)
		canceled <- err
	}()

	require.Eventually(t, func() bool { return atomic.LoadInt32(&hits) == 1 }, 2*time.Second, 5*time.Millisecond)

	// 第一个调用方放弃
	cancel()
	select {
	case err := <-canceled:
		require.Error(t, err)
		require.True(t, errors.Is(err, context.Canceled))
	case <-time.After(2 * time.Second):
		t.Fatal("canceled caller should return promptly")
	}

	// 第二个调用方此时加入同一个 singleflight，应能拿到结果
	type result struct {
		info *service.UpdateInfo
		err  error
	}
	other := make(chan result, 1)
	go func() {
		info, err := svc.Check(context.Background())
		other <- result{info, err}
	}()

	time.Sleep(100 * time.Millisecond)
	close(release)

	select {
	case got := <-other:
		require.NoError(t, got.err, "另一个等待者不该被第一个调用方的取消牵连")
		require.NotNil(t, got.info)
		require.Equal(t, "v9.9.9", got.info.LatestVersion)
	case <-time.After(5 * time.Second):
		t.Fatal("waiter never got a result")
	}
}

func TestUpdateService_Check_CachedResultIsIndependent(t *testing.T) {
	// 缓存返回的 Assets / Releases 不能和内部缓存共享底层数组，
	// 否则调用方一改就污染后续请求。
	body := `[{
  "tag_name": "v9.9.9",
  "name": "v9.9.9",
  "html_url": "x",
  "published_at": "2026-12-01T10:00:00Z",
  "body_html": "<p>notes</p>",
  "draft": false,
  "prerelease": false,
  "assets": [{"name":"krss-linux-amd64","browser_download_url":"https://example.com/dl","size":1}]
}]`
	srv, _, _ := newGitHubStub(t, http.StatusOK, body)
	svc := newUpdateService(t, srv, "1.4.0")

	first, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Len(t, first.Assets, 1)
	require.Len(t, first.Releases, 1)
	first.Assets[0].Name = "mutated"
	first.Releases[0].Version = "mutated"
	first.Releases[0].Assets[0].Name = "mutated"

	second, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "krss-linux-amd64", second.Assets[0].Name)
	require.Equal(t, "v9.9.9", second.Releases[0].Version)
	require.Equal(t, "krss-linux-amd64", second.Releases[0].Assets[0].Name)
}

func TestUpdateService_Check_EmptyAssetsStaysEmptySlice(t *testing.T) {
	// Release 没有附件时（当前 release.yml 就是只发 Release 不传二进制），
	// Assets 必须序列化成 []，不能是 null——前端拿到 null 读 .length 会直接崩。
	srv, _, _ := newGitHubStub(t, http.StatusOK, `[{
  "tag_name": "v9.9.9",
  "name": "v9.9.9",
  "html_url": "https://github.com/kue02/krss/releases/tag/v9.9.9",
  "body_html": "<h2>9.9.9</h2>",
  "draft": false,
  "prerelease": false,
  "assets": []
}]`)
	svc := newUpdateService(t, srv, "1.4.0")

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.NotNil(t, info.Assets)
	require.Empty(t, info.Assets)
	require.NotNil(t, info.Releases)
	require.NotNil(t, info.Releases[0].Assets)

	// 走缓存克隆的那条路径同样不能变成 nil
	cached, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.NotNil(t, cached.Assets)
	require.NotNil(t, cached.Releases)

	raw, err := json.Marshal(cached)
	require.NoError(t, err)
	require.Contains(t, string(raw), `"assets":[]`)
	require.NotContains(t, string(raw), `"assets":null`)
	require.NotContains(t, string(raw), `"releases":null`)
}
