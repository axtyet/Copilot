//go:build smoke

// 站点凭证 e2e 只读冒烟（环境变量门控，默认不进常规 `go test ./...`）。
//
// 运行前提：
//   - `KRSS_SMOKE=1`：开启本文件内全部用例；未设置则全部跳过。
//   - `KRSS_SMOKE_BILIBILI_COOKIE` / `KRSS_SMOKE_ZHIHU_COOKIE` / `KRSS_SMOKE_X_COOKIE`：
//     可选，提供真实站点 Cookie 后才跑登录态解析冒烟；未提供时只记录「未执行」，绝不伪造成功。
//
// 只读约束：本文件只做 GET 上游只读接口与本地库读写；不收藏、不点赞、不写评论。
// Cookie 只输出长度与指纹，绝不回显原文。

package service_test

import (
	"context"
	"crypto/sha1"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

const smokeTestUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

func smokeEnabled(t *testing.T) bool {
	t.Helper()
	if os.Getenv("KRSS_SMOKE") == "" {
		t.Skip("未设置 KRSS_SMOKE=1，跳过站点凭证冒烟")
		return false
	}
	return true
}

// maskCookie 只暴露长度与指纹，日志/失败信息里绝不出现原始 Cookie。
func maskCookie(cookie string) string {
	if strings.TrimSpace(cookie) == "" {
		return "<empty>"
	}
	sum := sha1.Sum([]byte(cookie))
	return fmt.Sprintf("len=%d, sha1-8=%x", len(cookie), sum[:4])
}

// TestSiteCredentialSmoke_ServiceRoundTrip 服务层凭证读写往返：
// 收藏账号保存 → 统一凭证层共享 → 视图读回 → 退出清理。
// 用的是明确标记为假的 Cookie，只验证本地链路，不构成任何真实站点登录态断言。
func TestSiteCredentialSmoke_ServiceRoundTrip(t *testing.T) {
	if !smokeEnabled(t) {
		return
	}
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	creds := service.NewSiteCredentialService(settingsRepo)
	fav := service.NewFavoriteService(favRepo, settingsRepo, creds, nil)

	const site = "bilibili"
	// 明确标记为假 Cookie：仅用于本地读写链路验证，不得当作真实凭证。
	fakeCookie := "smoke-fake-cookie-do-not-send-to-real-site"

	acc, err := fav.SaveSiteCookie(ctx, site, "smoke", fakeCookie)
	require.NoError(t, err)
	require.True(t, acc.Primary)

	view, err := fav.GetCredentialView(ctx, site)
	require.NoError(t, err)
	require.True(t, view.Configured)
	require.Len(t, view.Accounts, 1)
	require.Equal(t, fakeCookie, creds.GetCookie(ctx, site), "收藏保存的 cookie 应同步进统一凭证层")

	// 通用字段表：cookie 之外的任意字段（token / apiKey 等）读写往返。
	require.NoError(t, creds.SetField(ctx, site, "apiKey", "smoke-key-1"))
	require.Equal(t, "smoke-key-1", creds.GetField(ctx, site, "apiKey"))

	// 退出后收藏模型清空；统一凭证层按现有语义只清 cookie 字段，其它非 cookie 字段不动。
	require.NoError(t, fav.LogoutSiteCookieAccounts(ctx, site))
	view, err = fav.GetCredentialView(ctx, site)
	require.NoError(t, err)
	require.False(t, view.Configured)
	require.Empty(t, view.Accounts)
	require.Empty(t, creds.GetCookie(ctx, site))
	require.Equal(t, "smoke-key-1", creds.GetField(ctx, site, "apiKey"), "退出不清非 cookie 字段（现有语义）")

	// 通用字段删除：空值删除该字段，整表清空后规范键一并删除。
	require.NoError(t, creds.SetField(ctx, site, "apiKey", ""))
	require.Empty(t, creds.GetFields(ctx, site))
}

// TestSiteCredentialSmoke_RealLoginResolver 真实登录态解析冒烟：
// 仅当对应环境变量提供真实 Cookie 时才调用上游只读「自身信息」接口；
// 解析失败（过期/风控/格式错误）按失败处理，不得误报成功。
func TestSiteCredentialSmoke_RealLoginResolver(t *testing.T) {
	if !smokeEnabled(t) {
		return
	}
	resolver := service.NewHTTPSiteProfileResolver(nil)

	cases := []struct {
		site string
		env  string
	}{
		{"bilibili", "KRSS_SMOKE_BILIBILI_COOKIE"},
		{"zhihu", "KRSS_SMOKE_ZHIHU_COOKIE"},
		{"x", "KRSS_SMOKE_X_COOKIE"},
	}

	ranAny := false
	for _, tc := range cases {
		cookie := strings.TrimSpace(os.Getenv(tc.env))
		if cookie == "" {
			t.Logf("站点 %s：未提供 %s，跳过真实登录态冒烟（不伪造成功）", tc.site, tc.env)
			continue
		}
		ranAny = true
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		profile, err := resolver.Resolve(ctx, tc.site, cookie)
		cancel()
		require.NoError(t, err, "站点 %s 真实 Cookie 解析失败；若已过期/被风控请更新凭证，不得误报成功（cookie=%s）", tc.site, maskCookie(cookie))
		require.NotEmpty(t, strings.TrimSpace(profile.Name), "解析出的昵称为空，按未登录处理")
		t.Logf("站点 %s 登录态有效：昵称=%s 头像=%s（cookie=%s）", tc.site, profile.Name, profile.Avatar, maskCookie(cookie))
	}

	if !ranAny {
		t.Log("本次未提供任何真实站点 Cookie：未执行真实登录态冒烟（边界与补做方式见 docs/plugins/凭证-e2e-烟测.md）")
	}
}

// TestSiteCredentialSmoke_PublicReadOnlyReachability 公开只读接口可达性：
// 不携带 Cookie 访问各站点自身信息接口，验证网络可达且未登录被正确拒绝。
// 这些接口本身只读；X 在本机网络环境超时属已知边界，不计失败。
func TestSiteCredentialSmoke_PublicReadOnlyReachability(t *testing.T) {
	if !smokeEnabled(t) {
		return
	}
	client := &http.Client{Timeout: 8 * time.Second}

	// B站 nav：无 Cookie 预期 code=-101 / isLogin=false（未登录被拒绝）。
	biliReq, err := http.NewRequestWithContext(context.Background(), http.MethodGet,
		"https://api.bilibili.com/x/web-interface/nav", nil)
	require.NoError(t, err)
	biliReq.Header.Set("User-Agent", smokeTestUserAgent)
	biliReq.Header.Set("Referer", "https://www.bilibili.com/")
	biliResp, err := client.Do(biliReq)
	require.NoError(t, err, "B站 nav 不可达")
	defer biliResp.Body.Close()
	biliBody, _ := io.ReadAll(io.LimitReader(biliResp.Body, 1<<20))
	require.Equal(t, http.StatusOK, biliResp.StatusCode)
	var nav struct {
		Code int `json:"code"`
		Data struct {
			IsLogin bool `json:"isLogin"`
		} `json:"data"`
	}
	require.NoError(t, json.Unmarshal(biliBody, &nav))
	require.False(t, nav.Data.IsLogin, "未携带 Cookie 时不应判定为已登录")
	t.Logf("B站公开只读可达：code=%d isLogin=false（未登录被正确拒绝）", nav.Code)

	// 知乎 /me：无 Cookie 预期 401/403（可达但未登录拒绝）；其它状态码只记录不断言失败。
	zhReq, err := http.NewRequestWithContext(context.Background(), http.MethodGet,
		"https://www.zhihu.com/api/v4/me", nil)
	require.NoError(t, err)
	zhReq.Header.Set("User-Agent", smokeTestUserAgent)
	zhReq.Header.Set("Accept", "application/json")
	zhResp, err := client.Do(zhReq)
	if err != nil {
		t.Logf("知乎 /me 不可达（网络限制）：%v", err)
	} else {
		defer zhResp.Body.Close()
		t.Logf("知乎 /me 可达：HTTP %d（无 Cookie 未登录拒绝为预期）", zhResp.StatusCode)
		require.NotEqual(t, http.StatusOK, zhResp.StatusCode, "无 Cookie 不应返回登录态资料")
	}

	// X：本机网络环境历史上连接超时，属已知边界；仅探测、不计失败。
	xReq, err := http.NewRequestWithContext(context.Background(), http.MethodGet,
		"https://x.com/i/api/1.1/account/settings.json", nil)
	require.NoError(t, err)
	xResp, err := client.Do(xReq)
	if err != nil {
		t.Logf("X account/settings 不可达（已知网络边界，不计失败）：%v", err)
	} else {
		defer xResp.Body.Close()
		t.Logf("X account/settings 可达：HTTP %d（无 Cookie 未登录拒绝为预期）", xResp.StatusCode)
	}
}
