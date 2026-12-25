package service

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"time"

	"github.com/skip2/go-qrcode"

	"krss/backend/pkg/network"
)

// BilibiliLoginService 用 B 站网页端扫码登录换取 Cookie。
//
// 只做二维码（web qrcode）这一条：短信/密码登录需要极验验证码，服务端很难稳；
// 二维码登录只需用户用 B 站 App 扫一下，成功后返回 SESSDATA/bili_jct 等 Cookie，
// 由前端保存到评论插件设置（plugin.bilicomments.bili_cookie），评论与播放器共用。
type BilibiliLoginService struct {
	client       *network.ClientFactory
	passportBase string
}

func NewBilibiliLoginService(client *network.ClientFactory) *BilibiliLoginService {
	return &BilibiliLoginService{client: client, passportBase: "https://passport.bilibili.com"}
}

// WithPassportBase 只给单测用。
func (s *BilibiliLoginService) WithPassportBase(base string) *BilibiliLoginService {
	s.passportBase = strings.TrimRight(base, "/")
	return s
}

var (
	ErrBilibiliLoginFailed = errors.New("bilibili login service failed")
	ErrBilibiliQRExpired   = errors.New("bilibili qrcode expired")
)

type BilibiliLoginQRCode struct {
	URL   string `json:"url"`
	Key   string `json:"qrcodeKey"`
	Image string `json:"image"`
}

type BilibiliLoginStatus struct {
	Status  string `json:"status"` // not_scanned | scanned | success | expired
	Cookie  string `json:"cookie,omitempty"`
	Message string `json:"message,omitempty"`
}

func (s *BilibiliLoginService) clientFor(ctx context.Context) *http.Client {
	if s.client != nil {
		return s.client.NewHTTPClientGlobal(ctx, 15*time.Second)
	}
	return &http.Client{Timeout: 15 * time.Second}
}

func (s *BilibiliLoginService) getJSON(ctx context.Context, endpoint string, out interface{}) error {
	_, err := s.doJSON(ctx, endpoint, out)
	return err
}

// doJSON 请求并解析 JSON，同时回传响应里 Set-Cookie 的键值对。
//
// 扫码成功时 B 站不一定把 SESSDATA/bili_jct 放进 data.url 的 query，有些情况只在响应头
// Set-Cookie 里下发；只解 body 会误判成「登录成功但没拿到 Cookie」，进而返回 502，
// 前端就表现为「扫码后状态获取失败」。所以两处都要取，merge 成完整 Cookie。
func (s *BilibiliLoginService) doJSON(ctx context.Context, endpoint string, out interface{}) (map[string]string, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36")
	req.Header.Set("Referer", "https://www.bilibili.com/")
	req.Header.Set("Accept", "application/json, text/plain, */*")
	resp, err := s.clientFor(ctx).Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, fmt.Errorf("bilibili login http status %d", resp.StatusCode)
	}
	if err := json.NewDecoder(resp.Body).Decode(out); err != nil {
		return nil, err
	}
	setCookies := make(map[string]string)
	for _, c := range resp.Cookies() {
		if c.Name != "" && c.Value != "" {
			setCookies[c.Name] = c.Value
		}
	}
	return setCookies, nil
}

// CreateQRCode 生成 web 端登录二维码（PNG data URL）。
func (s *BilibiliLoginService) CreateQRCode(ctx context.Context) (*BilibiliLoginQRCode, error) {
	var payload struct {
		Code int `json:"code"`
		Data struct {
			URL       string `json:"url"`
			QRCodeKey string `json:"qrcode_key"`
		} `json:"data"`
	}
	endpoint := s.passportBase + "/x/passport-login/web/qrcode/generate?source=main-fe-header"
	if err := s.getJSON(ctx, endpoint, &payload); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrBilibiliLoginFailed, err)
	}
	if payload.Code != 0 || payload.Data.URL == "" || payload.Data.QRCodeKey == "" {
		return nil, fmt.Errorf("%w: code=%d", ErrBilibiliLoginFailed, payload.Code)
	}
	png, err := qrcode.Encode(payload.Data.URL, qrcode.Medium, 320)
	if err != nil {
		return nil, fmt.Errorf("%w: qr encode: %v", ErrBilibiliLoginFailed, err)
	}
	return &BilibiliLoginQRCode{
		URL:   payload.Data.URL,
		Key:   payload.Data.QRCodeKey,
		Image: "data:image/png;base64," + base64.StdEncoding.EncodeToString(png),
	}, nil
}

// PollQRCode 轮询扫码状态；成功时把登录 URL 里的 Cookie 拼成请求头格式返回。
func (s *BilibiliLoginService) PollQRCode(ctx context.Context, key string) (*BilibiliLoginStatus, error) {
	key = strings.TrimSpace(key)
	if key == "" {
		return nil, fmt.Errorf("%w: empty qrcode key", ErrBilibiliLoginFailed)
	}
	var payload struct {
		Code int `json:"code"`
		Data struct {
			Code    int    `json:"code"`
			Message string `json:"message"`
			URL     string `json:"url"`
		} `json:"data"`
	}
	endpoint := s.passportBase + "/x/passport-login/web/qrcode/poll?qrcode_key=" + url.QueryEscape(key) + "&source=main-fe-header"
	setCookies, err := s.doJSON(ctx, endpoint, &payload)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrBilibiliLoginFailed, err)
	}
	if payload.Code != 0 {
		return nil, fmt.Errorf("%w: code=%d", ErrBilibiliLoginFailed, payload.Code)
	}
	switch payload.Data.Code {
	case 0:
		cookie := buildCookie(payload.Data.URL, setCookies)
		if cookie == "" {
			return nil, fmt.Errorf("%w: login succeeded but no cookie (set-cookie keys=%v)", ErrBilibiliLoginFailed, cookieNames(setCookies))
		}
		return &BilibiliLoginStatus{Status: "success", Cookie: cookie}, nil
	case 86090:
		return &BilibiliLoginStatus{Status: "scanned"}, nil
	case 86038:
		return &BilibiliLoginStatus{Status: "expired", Message: payload.Data.Message}, nil
	case 86101:
		return &BilibiliLoginStatus{Status: "not_scanned"}, nil
	default:
		return &BilibiliLoginStatus{Status: "not_scanned", Message: payload.Data.Message}, nil
	}
}

// biliCookieKeys 是 B 站登录后前端需要的最小 Cookie 集合，顺序即拼接头格式的顺序。
var biliCookieKeys = []string{"SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid"}

// buildCookie 合并 data.url 里的 query 参数与响应 Set-Cookie，拼成请求头格式的 Cookie。
// url 优先，Set-Cookie 补缺（部分登录成功只在 Set-Cookie 里给 SESSDATA）。
func buildCookie(rawURL string, setCookies map[string]string) string {
	fromURL := make(map[string]string)
	if parsed, err := url.Parse(rawURL); err == nil {
		query := parsed.Query()
		for _, key := range biliCookieKeys {
			if value := query.Get(key); value != "" {
				fromURL[key] = value
			}
		}
	}
	parts := make([]string, 0, len(biliCookieKeys))
	for _, key := range biliCookieKeys {
		value := fromURL[key]
		if value == "" && setCookies != nil {
			value = setCookies[key]
		}
		if value != "" {
			parts = append(parts, key+"="+value)
		}
	}
	return strings.Join(parts, "; ")
}

// cookieNames 只用于错误信息里提示拿到了哪些 Set-Cookie 键（不含值），帮助定位风控/接口变更。
func cookieNames(setCookies map[string]string) []string {
	names := make([]string, 0, len(setCookies))
	for name := range setCookies {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}
