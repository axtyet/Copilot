package service

import (
	"context"
	"errors"
	"net/url"
	"strings"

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

type httpSiteProfileResolver struct{}

// NewHTTPSiteProfileResolver 默认实现：站点资料由插件来源自行解析，宿主不再内置站点直连。
func NewHTTPSiteProfileResolver(_ *network.ClientFactory) SiteProfileResolver {
	return &httpSiteProfileResolver{}
}

func (r *httpSiteProfileResolver) Resolve(_ context.Context, _, _ string) (SiteProfile, error) {
	return SiteProfile{}, errors.New("不支持的站点")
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
