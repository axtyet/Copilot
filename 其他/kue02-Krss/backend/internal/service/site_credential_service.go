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

// WithSiteCredentialProfileResolver 接上账号昵称/头像补全（评论插件/凭证库保存账号时使用）。
func WithSiteCredentialProfileResolver(resolver SiteProfileResolver) SiteCredentialOption {
	return func(s *siteCredentialService) { s.profileResolver = resolver }
}

// WithSiteCredentialAccountsChanged 在站点账号增删改/切换默认账号后回调（main 用来把变化
// 按插件当前选择反向同步回插件设置里的 secret 字段；不要在这里回写账号，避免递归）。
func WithSiteCredentialAccountsChanged(fn func(ctx context.Context, site string)) SiteCredentialOption {
	return func(s *siteCredentialService) { s.accountsChanged = fn }
}

// WithSiteCredentialBeforeLibraryList 打开凭证库前回调（main 用来把现有插件设置里的 secret
// 字段补扫进账号池，用户无需先点一次插件设置）。
func WithSiteCredentialBeforeLibraryList(fn func(ctx context.Context)) SiteCredentialOption {
	return func(s *siteCredentialService) { s.beforeLibraryList = fn }
}

// SiteCredentialService 站点凭证库：site → 字段 map + 站点一对多账号。
//
// 账号列表（含昵称头像、来源标签、默认账号标记）与站点共享 cookie 统一存这里；
// 收藏同步、评论插件、应用内播放器、设置→凭证库都读写同一份数据——任意入口保存的
// 站点 Cookie 都会进入凭证库，默认账号切换/删除时共享 cookie 跟随联动。
type SiteCredentialService interface {
	// GetFields 返回站点下全部字段（旧键作为回退来源合并进来）；没有配置返回空 map。
	GetFields(ctx context.Context, site string) map[string]string
	// GetField 读单个字段；未配置返回空串。
	GetField(ctx context.Context, site, field string) string
	// SetField 写一个字段；空值删除该字段（站点下字段清空后删除整键）。
	// cookie 字段非空 → 保存/更新为站点账号并设为默认；空 → 清空站点全部账号与共享 cookie。
	SetField(ctx context.Context, site, field, value string) error
	// SetFields 批量写字段；空值字段删除；cookie 字段规则同 SetField。
	SetFields(ctx context.Context, site string, values map[string]string) error
	// GetCookie 兼容旧调用：读 cookie 字段。
	GetCookie(ctx context.Context, site string) string

	// ListAccounts 列出某站点保存的账号（站点一对多，默认账号在最前）。
	ListAccounts(ctx context.Context, site string) []FavoriteCookieAccount
	// ListCredentialLibrary 凭证库页视图：按站点分组（固定含 B站/知乎/X 分区），不含明文 cookie。
	ListCredentialLibrary(ctx context.Context) (CredentialLibraryView, error)
	// SaveAccount 保存/更新一个站点账号（同值去重；保存的账号成为该站点默认账号并同步共享 cookie）。
	SaveAccount(ctx context.Context, site, label, cookie, source string) (FavoriteCookieAccount, error)
	// SaveAccountFields 按任意字段表保存/更新一个站点账号；makePrimary=false 时仅在该站点没有
	// 默认账号时设为默认，避免插件保存自己的 API Key 时影响其它插件。
	SaveAccountFields(ctx context.Context, site, label, source string, fields map[string]string, makePrimary bool) (FavoriteCookieAccount, error)
	// UpdateAccountFields 修改账号字段（空值清除）；清空最后字段会删除该账号。
	UpdateAccountFields(ctx context.Context, site, accountID string, values map[string]string) (FavoriteCookieAccount, error)
	// DeleteAccount 删除站点账号；默认账号顺延，共享 cookie 跟随新默认账号（没有则清空）。
	DeleteAccount(ctx context.Context, site, accountID string) error
	// SetPrimaryAccount 切换站点默认账号，并同步共享 cookie。
	SetPrimaryAccount(ctx context.Context, site, accountID string) error
	// ClearAccounts 清除站点全部账号与共享 cookie（保留同站点非 cookie 字段）。
	ClearAccounts(ctx context.Context, site string) error
}

type siteCredentialService struct {
	settings          repository.SettingsRepository
	pluginHost        pluginSettingsHost
	pluginWriter      pluginSettingsWriter
	profileResolver   SiteProfileResolver
	accountsChanged   func(ctx context.Context, site string)
	beforeLibraryList func(ctx context.Context)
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
	site = canonicalCredentialSite(site)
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
	site = canonicalCredentialSite(site)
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
	// 凭证库账号是站点字段的权威来源：只要该站点有账号，默认账号保存的全部字段
	// （cookie / apiKey / token …）覆盖站点级同名字段；账号没有的字段保留站点级兼容值。
	if accounts, err := s.loadAccounts(ctx); err == nil {
		if siteAccounts := listSiteAccounts(accounts, site); len(siteAccounts) > 0 {
			for k, v := range accountFieldsMap(siteAccounts[0]) {
				fields[k] = v
			}
		}
	}
	return fields
}

// readLegacyCookiesArray 读旧 site.<site>.cookies JSON 数组的第一个非空 cookie。
func (s *siteCredentialService) readLegacyCookiesArray(ctx context.Context, site string) string {
	site = canonicalCredentialSite(site)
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
	site = canonicalCredentialSite(site)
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
	site = canonicalCredentialSite(site)
	if s.settings == nil {
		return nil
	}
	clean := make(map[string]string, len(fields))
	for key, value := range fields {
		key = strings.TrimSpace(key)
		if key == "" {
			continue
		}
		value = normalizeCredentialValue(key, value)
		if value == "" {
			continue
		}
		clean[key] = value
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
	site = canonicalCredentialSite(site)
	if site == "" {
		return map[string]string{}
	}
	return s.loadFields(ctx, site)
}

func (s *siteCredentialService) GetField(ctx context.Context, site, field string) string {
	return s.GetFields(ctx, site)[field]
}

func (s *siteCredentialService) SetField(ctx context.Context, site, field, value string) error {
	field = strings.TrimSpace(field)
	site = canonicalCredentialSite(site)
	if field == "" || site == "" {
		return ErrUnsupportedCredentialSite
	}
	value = normalizeCredentialValue(field, value)
	if field == "cookie" {
		if value == "" {
			return s.ClearAccounts(ctx, site)
		}
		_, err := s.SaveAccount(ctx, site, "", value, "")
		return err
	}
	fields := s.loadCanonicalFields(ctx, site)
	if value == "" {
		delete(fields, field)
	} else {
		fields[field] = value
	}
	return s.writeCanonicalFields(ctx, site, fields)
}

func (s *siteCredentialService) SetFields(ctx context.Context, site string, values map[string]string) error {
	site = canonicalCredentialSite(site)
	if site == "" {
		return ErrUnsupportedCredentialSite
	}
	fields := s.loadCanonicalFields(ctx, site)
	hasCookie := false
	cookieValue := ""
	for field, value := range values {
		field = strings.TrimSpace(field)
		if field == "" {
			continue
		}
		value = normalizeCredentialValue(field, value)
		if field == "cookie" {
			hasCookie = true
			cookieValue = value
			continue
		}
		if value == "" {
			delete(fields, field)
		} else {
			fields[field] = value
		}
	}
	if !hasCookie && len(values) > 0 {
		// 非 cookie 字段直接写规范字段表（不动账号与共享 cookie）。
		return s.writeCanonicalFields(ctx, site, fields)
	}
	if err := s.writeCanonicalFields(ctx, site, fields); err != nil {
		return err
	}
	if !hasCookie {
		return nil
	}
	if cookieValue == "" {
		// 显式清空 cookie：连同站点全部账号一起清掉（其它字段保留）。
		return s.ClearAccounts(ctx, site)
	}
	// cookie 非空：进入凭证库账号并设为该站点默认账号，共享 cookie 同步跟随。
	_, err := s.SaveAccount(ctx, site, "", cookieValue, "")
	return err
}

// mirrorCookieToPlugin 把 cookie 字段镜像给旧评论插件进程；空值不主动清插件自己的登录态。
func (s *siteCredentialService) mirrorCookieToPlugin(ctx context.Context, site, cookie string) {
	if s.pluginWriter == nil {
		return
	}
	site = canonicalCredentialSite(site)
	binding, ok := legacySitePluginBindings[site]
	if !ok {
		return
	}
	_, _ = s.pluginWriter.PutSettings(ctx, binding.PluginID, map[string]string{binding.Key: cookie})
}

func (s *siteCredentialService) GetCookie(ctx context.Context, site string) string {
	return s.GetField(ctx, site, "cookie")
}
