package service

import (
	"context"
	"encoding/json"
	"errors"
	"strings"

	"krss/backend/internal/repository"
)

// ErrUnsupportedCredentialSite 保留兼容：收藏侧账号模型收到不属于收藏来源的站点时返回。
// 统一凭证层本身不限制站点：插件能读写哪些站点由 manifest.credentialSites 声明校验。
var ErrUnsupportedCredentialSite = errors.New("不支持的站点")

// 旧评论插件在插件进程 settings.json 里用的 Cookie 键。
// 仅用于兼容读取与最佳努力回写；新凭证统一进 site.<site>.credentials，不再有「主账号」语义。
var legacySitePluginBindings = map[string]legacyPluginBinding{
	"bilibili": {PluginID: "bilicomments", Key: "bili_cookie"},
	"zhihu":    {PluginID: "zhihucomments", Key: "zhihu_cookie"},
}

// 旧 settings 表里的插件 Cookie 键（与上面的绑定同源，迁移前历史数据）。
var legacySettingsCookieKeys = map[string]string{
	"bilibili": "plugin.bilicomments.bili_cookie",
	"zhihu":    "plugin.zhihucomments.zhihu_cookie",
}

type legacyPluginBinding struct {
	PluginID string
	Key      string
}

func siteForLegacyPluginSetting(pluginID, key string) string {
	for site, binding := range legacySitePluginBindings {
		if binding.PluginID == pluginID && binding.Key == key {
			return site
		}
	}
	return ""
}

// pluginSettingsHost 外部插件进程的设置读取（PluginHost 满足）。
type pluginSettingsHost interface {
	GetSettings(ctx context.Context, id string) (map[string]string, error)
}

// pluginSettingsWriter 插件设置的统一写入入口（PluginService 满足，外部/内置都走它）。
type pluginSettingsWriter interface {
	PutSettings(ctx context.Context, id string, values map[string]string) (PluginSettingsResult, error)
}

// SiteCredentialOption 站点凭证服务的可选项。
type SiteCredentialOption func(*siteCredentialService)

// WithSiteCredentialPluginHost 让凭证层能读到外部插件进程里的 Cookie（兼容旧插件登录态）。
func WithSiteCredentialPluginHost(host pluginSettingsHost) SiteCredentialOption {
	return func(s *siteCredentialService) { s.pluginHost = host }
}

// WithSiteCredentialPluginWriter 让凭证层保存 cookie 字段时同步回写旧插件设置（最佳努力）。
func WithSiteCredentialPluginWriter(writer pluginSettingsWriter) SiteCredentialOption {
	return func(s *siteCredentialService) { s.pluginWriter = writer }
}

// SiteCredentialService 跨功能共享的通用站点凭证层：site → 字段 map。
//
// 只做凭证字段的通用读写，不承载账号列表、主账号标记、昵称头像、来源标签等收藏视图模型——
// 那些归收藏模块自有存储（见 favorite_accounts.go）。插件、播放器、收藏同步等任意入口
// 都通过这里共享同一份 site + 字段凭证；多个插件声明同一站点/同一字段时看到的是同一份值。
type SiteCredentialService interface {
	// GetFields 返回站点下全部字段（旧键作为回退来源合并进来）；没有配置返回空 map。
	GetFields(ctx context.Context, site string) map[string]string
	// GetField 读单个字段；未配置返回空串。
	GetField(ctx context.Context, site, field string) string
	// SetField 写一个字段；空值删除该字段（站点下字段清空后删除整键）。
	SetField(ctx context.Context, site, field, value string) error
	// SetFields 批量写字段；空值字段删除。
	SetFields(ctx context.Context, site string, values map[string]string) error
	// GetCookie 兼容旧调用：读 cookie 字段。
	GetCookie(ctx context.Context, site string) string
}

type siteCredentialService struct {
	settings      repository.SettingsRepository
	pluginHost    pluginSettingsHost
	pluginWriter  pluginSettingsWriter
}

// NewSiteCredentialService 构造统一站点凭证层。
func NewSiteCredentialService(settings repository.SettingsRepository, opts ...SiteCredentialOption) SiteCredentialService {
	s := &siteCredentialService{settings: settings}
	for _, opt := range opts {
		if opt != nil {
			opt(s)
		}
	}
	return s
}

func siteCredentialsKey(site string) string {
	return "site." + site + ".credentials"
}

func legacySiteCookieKey(site string) string {
	return "site." + site + ".cookie"
}

func legacySiteCookiesKey(site string) string {
	return "site." + site + ".cookies"
}

func (s *siteCredentialService) readSetting(ctx context.Context, key string) string {
	if s.settings == nil {
		return ""
	}
	setting, err := s.settings.Get(ctx, key)
	if err != nil || setting == nil {
		return ""
	}
	return normalizeCookie(setting.Value)
}

func (s *siteCredentialService) readPluginCookie(ctx context.Context, site string) string {
	if s.pluginHost == nil {
		return ""
	}
	binding, ok := legacySitePluginBindings[site]
	if !ok {
		return ""
	}
	values, err := s.pluginHost.GetSettings(ctx, binding.PluginID)
	if err != nil {
		return ""
	}
	return normalizeCookie(values[binding.Key])
}

// loadFields 读取站点字段：规范键优先；旧单值键 / 旧多账号数组 / 旧插件设置键 / 外部插件进程
// 设置作为回退来源补齐缺失字段。回退来源里出现的非空 cookie 会最佳努力写回规范键缓存。
func (s *siteCredentialService) loadFields(ctx context.Context, site string) map[string]string {
	fields := map[string]string{}
	if s.settings != nil {
		if setting, err := s.settings.Get(ctx, siteCredentialsKey(site)); err == nil && setting != nil {
			_ = json.Unmarshal([]byte(setting.Value), &fields)
		}
	}
	// 规范键里已有 cookie 字段就不再回退；否则按优先级从旧来源兜底：
	// 外部插件进程设置 → 旧单值键 → 旧多账号数组 → legacy 插件设置键。
	if normalizeCookie(fields["cookie"]) == "" {
		legacyCookie := s.readPluginCookie(ctx, site)
		if legacyCookie == "" {
			legacyCookie = s.readSetting(ctx, legacySiteCookieKey(site))
		}
		if legacyCookie == "" {
			legacyCookie = s.readLegacyCookiesArray(ctx, site)
		}
		if legacyCookie == "" {
			if legacyKey, ok := legacySettingsCookieKeys[site]; ok {
				legacyCookie = s.readSetting(ctx, legacyKey)
			}
		}
		if legacyCookie != "" {
			fields["cookie"] = legacyCookie
			s.cacheLegacyCookie(ctx, site, legacyCookie)
		}
	}
	return fields
}

// readLegacyCookiesArray 读旧 site.<site>.cookies JSON 数组的第一个非空 cookie。
func (s *siteCredentialService) readLegacyCookiesArray(ctx context.Context, site string) string {
	raw := s.readSetting(ctx, legacySiteCookiesKey(site))
	if raw == "" {
		return ""
	}
	var accounts []struct {
		Cookie string `json:"cookie"`
	}
	if err := json.Unmarshal([]byte(raw), &accounts); err != nil {
		return ""
	}
	for _, account := range accounts {
		if cookie := normalizeCookie(account.Cookie); cookie != "" {
			return cookie
		}
	}
	return ""
}

// cacheLegacyCookie 把从旧来源读到的 cookie 写回规范键（最佳努力；失败不影响读取）。
func (s *siteCredentialService) cacheLegacyCookie(ctx context.Context, site, cookie string) {
	if s.settings == nil || cookie == "" {
		return
	}
	fields := s.loadCanonicalFields(ctx, site)
	if normalizeCookie(fields["cookie"]) == cookie {
		return
	}
	fields["cookie"] = cookie
	_ = s.writeCanonicalFields(ctx, site, fields)
}

func (s *siteCredentialService) loadCanonicalFields(ctx context.Context, site string) map[string]string {
	fields := map[string]string{}
	if s.settings == nil {
		return fields
	}
	if setting, err := s.settings.Get(ctx, siteCredentialsKey(site)); err == nil && setting != nil {
		_ = json.Unmarshal([]byte(setting.Value), &fields)
	}
	return fields
}

func (s *siteCredentialService) writeCanonicalFields(ctx context.Context, site string, fields map[string]string) error {
	if s.settings == nil {
		return nil
	}
	clean := make(map[string]string, len(fields))
	for key, value := range fields {
		key = strings.TrimSpace(key)
		if key == "" {
			continue
		}
		if normalizeCookie(value) == "" {
			continue
		}
		clean[key] = normalizeCookie(value)
	}
	if len(clean) == 0 {
		return s.settings.Delete(ctx, siteCredentialsKey(site))
	}
	data, err := json.Marshal(clean)
	if err != nil {
		return err
	}
	return s.settings.Set(ctx, siteCredentialsKey(site), string(data))
}

func (s *siteCredentialService) GetFields(ctx context.Context, site string) map[string]string {
	if strings.TrimSpace(site) == "" {
		return map[string]string{}
	}
	return s.loadFields(ctx, site)
}

func (s *siteCredentialService) GetField(ctx context.Context, site, field string) string {
	return s.GetFields(ctx, site)[field]
}

func (s *siteCredentialService) SetField(ctx context.Context, site, field, value string) error {
	field = strings.TrimSpace(field)
	if field == "" || strings.TrimSpace(site) == "" {
		return ErrUnsupportedCredentialSite
	}
	fields := s.loadCanonicalFields(ctx, site)
	value = normalizeCookie(value)
	if value == "" {
		delete(fields, field)
	} else {
		fields[field] = value
	}
	if err := s.writeCanonicalFields(ctx, site, fields); err != nil {
		return err
	}
	// cookie 字段保留旧插件进程镜像：最佳努力回写，插件没装/没启不阻塞。
	if field == "cookie" {
		s.mirrorCookieToPlugin(ctx, site, value)
	}
	return nil
}

func (s *siteCredentialService) SetFields(ctx context.Context, site string, values map[string]string) error {
	if strings.TrimSpace(site) == "" {
		return ErrUnsupportedCredentialSite
	}
	fields := s.loadCanonicalFields(ctx, site)
	for field, value := range values {
		field = strings.TrimSpace(field)
		if field == "" {
			continue
		}
		value = normalizeCookie(value)
		if value == "" {
			delete(fields, field)
		} else {
			fields[field] = value
		}
	}
	if err := s.writeCanonicalFields(ctx, site, fields); err != nil {
		return err
	}
	if cookie := normalizeCookie(fields["cookie"]); cookie != "" {
		s.mirrorCookieToPlugin(ctx, site, cookie)
	}
	return nil
}

// mirrorCookieToPlugin 把 cookie 字段镜像给旧评论插件进程；空值不主动清插件自己的登录态。
func (s *siteCredentialService) mirrorCookieToPlugin(ctx context.Context, site, cookie string) {
	if s.pluginWriter == nil {
		return
	}
	binding, ok := legacySitePluginBindings[site]
	if !ok {
		return
	}
	_, _ = s.pluginWriter.PutSettings(ctx, binding.PluginID, map[string]string{binding.Key: cookie})
}

func (s *siteCredentialService) GetCookie(ctx context.Context, site string) string {
	return s.GetField(ctx, site, "cookie")
}
