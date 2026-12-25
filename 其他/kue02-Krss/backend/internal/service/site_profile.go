package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"krss/backend/pkg/network"
)

// SiteProfile 站点账号的展示资料（昵称 + 头像），用于多账号列表里区分是哪个号。
type SiteProfile struct {
	Name   string
	Avatar string
}

// SiteProfileResolver 用某个账号自己的 Cookie 查它的昵称和头像。
type SiteProfileResolver interface {
	Resolve(ctx context.Context, site, cookie string) (SiteProfile, error)
}

// WithSiteProfileResolver 让凭证管理器在保存账号或首次读取时补全昵称/头像。
func WithSiteProfileResolver(resolver SiteProfileResolver) SiteCredentialOption {
	return func(s *siteCredentialService) { s.profileResolver = resolver }
}

type httpSiteProfileResolver struct {
	clientFactory *network.ClientFactory
	bilibiliBase  string
	zhihuBase     string
	xBase         string
}

// NewHTTPSiteProfileResolver 默认实现：B站 nav 接口、知乎 /me、X account/settings + users/show。
func NewHTTPSiteProfileResolver(clientFactory *network.ClientFactory) SiteProfileResolver {
	return &httpSiteProfileResolver{
		clientFactory: clientFactory,
		bilibiliBase:  "https://api.bilibili.com",
		zhihuBase:     "https://www.zhihu.com",
		xBase:         "https://x.com",
	}
}

func (r *httpSiteProfileResolver) client(ctx context.Context) *http.Client {
	if r.clientFactory != nil {
		return r.clientFactory.NewHTTPClientGlobal(ctx, 6*time.Second)
	}
	return &http.Client{Timeout: 6 * time.Second}
}

func (r *httpSiteProfileResolver) Resolve(ctx context.Context, site, cookie string) (SiteProfile, error) {
	switch site {
	case "bilibili":
		return r.resolveBilibili(ctx, cookie)
	case "zhihu":
		return r.resolveZhihu(ctx, cookie)
	case "x":
		return r.resolveX(ctx, cookie)
	default:
		return SiteProfile{}, errors.New("不支持的站点")
	}
}

func cleanProfileAvatar(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if strings.HasPrefix(raw, "//") {
		raw = "https:" + raw
	}
	if strings.HasPrefix(raw, "http://") {
		raw = "https://" + strings.TrimPrefix(raw, "http://")
	}
	parsed, err := url.Parse(raw)
	if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
		return ""
	}
	return raw
}

func doProfileJSON(client *http.Client, req *http.Request, target any) error {
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("上游返回 HTTP %d", resp.StatusCode)
	}
	return json.Unmarshal(body, target)
}

func (r *httpSiteProfileResolver) resolveBilibili(ctx context.Context, cookie string) (SiteProfile, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, r.bilibiliBase+"/x/web-interface/nav", nil)
	if err != nil {
		return SiteProfile{}, err
	}
	req.Header.Set("User-Agent", favoriteUserAgent)
	req.Header.Set("Referer", "https://www.bilibili.com/")
	req.Header.Set("Cookie", cookie)
	var payload struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			IsLogin bool   `json:"isLogin"`
			Uname   string `json:"uname"`
			Face    string `json:"face"`
		} `json:"data"`
	}
	if err := doProfileJSON(r.client(ctx), req, &payload); err != nil {
		return SiteProfile{}, err
	}
	if payload.Code != 0 || !payload.Data.IsLogin || strings.TrimSpace(payload.Data.Uname) == "" {
		return SiteProfile{}, errors.New("哔哩哔哩 Cookie 未登录或已过期")
	}
	return SiteProfile{
		Name:   strings.TrimSpace(payload.Data.Uname),
		Avatar: cleanProfileAvatar(payload.Data.Face),
	}, nil
}

func (r *httpSiteProfileResolver) resolveZhihu(ctx context.Context, cookie string) (SiteProfile, error) {
	// 网页端 v4/me 最稳；不可用时退回 api.zhihu.com/me。
	endpoints := []string{
		r.zhihuBase + "/api/v4/me",
		"https://api.zhihu.com/me",
	}
	for _, endpoint := range endpoints {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
		if err != nil {
			continue
		}
		req.Header.Set("User-Agent", favoriteUserAgent)
		req.Header.Set("Referer", "https://www.zhihu.com/")
		req.Header.Set("Accept", "application/json")
		req.Header.Set("Cookie", cookie)
		var payload struct {
			Name   string `json:"name"`
			Avatar struct {
				URL string `json:"url"`
			} `json:"avatar"`
			AvatarURL         string `json:"avatar_url"`
			AvatarURLTemplate string `json:"avatar_url_template"`
		}
		if err := doProfileJSON(r.client(ctx), req, &payload); err != nil {
			continue
		}
		name := strings.TrimSpace(payload.Name)
		if name == "" {
			continue
		}
		avatar := payload.Avatar.URL
		if avatar == "" {
			avatar = payload.AvatarURL
		}
		if avatar == "" && payload.AvatarURLTemplate != "" {
			avatar = strings.ReplaceAll(payload.AvatarURLTemplate, "{size}", "xl")
		}
		return SiteProfile{Name: name, Avatar: cleanProfileAvatar(avatar)}, nil
	}
	return SiteProfile{}, errors.New("知乎 Cookie 未登录或已过期")
}

func (r *httpSiteProfileResolver) resolveX(ctx context.Context, cookie string) (SiteProfile, error) {
	_, ct0, err := xCookieCredentials(cookie)
	if err != nil {
		return SiteProfile{}, err
	}
	client := r.client(ctx)
	newReq := func(rawURL string) (*http.Request, error) {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
		if err != nil {
			return nil, err
		}
		req.Header.Set("accept", "*/*")
		req.Header.Set("authorization", "Bearer "+xWebBearerToken)
		req.Header.Set("x-csrf-token", ct0)
		req.Header.Set("x-twitter-auth-type", "OAuth2Session")
		req.Header.Set("x-twitter-active-user", "yes")
		req.Header.Set("x-twitter-client-language", "en")
		req.Header.Set("x-client-transaction-id", xTransactionID())
		req.Header.Set("user-agent", favoriteUserAgent)
		req.Header.Set("origin", "https://x.com")
		req.Header.Set("referer", "https://x.com/settings/account")
		req.Header.Set("cookie", cookie)
		return req, nil
	}
	settingsReq, err := newReq(r.xBase + "/i/api/1.1/account/settings.json")
	if err != nil {
		return SiteProfile{}, err
	}
	var settings struct {
		ScreenName string `json:"screen_name"`
		Name       string `json:"name"`
	}
	if err := doProfileJSON(client, settingsReq, &settings); err != nil {
		return SiteProfile{}, err
	}
	screenName := strings.TrimSpace(settings.ScreenName)
	if screenName == "" {
		return SiteProfile{}, errors.New("x Cookie 未登录或已过期")
	}
	profile := SiteProfile{Name: strings.TrimSpace(settings.Name)}
	if profile.Name == "" {
		profile.Name = screenName
	}
	showReq, err := newReq(r.xBase + "/i/api/1.1/users/show.json?screen_name=" + url.QueryEscape(screenName))
	if err == nil {
		var user struct {
			Name                 string `json:"name"`
			ProfileImageURLHTTPS string `json:"profile_image_url_https"`
		}
		if err := doProfileJSON(client, showReq, &user); err == nil {
			if name := strings.TrimSpace(user.Name); name != "" {
				profile.Name = name
			}
			profile.Avatar = cleanProfileAvatar(user.ProfileImageURLHTTPS)
		}
	}
	return profile, nil
}
