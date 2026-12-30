package service

import (
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"
)

// FavoriteCookieAccount 凭证库里的一个站点账号（原收藏账号模型，现为全站共享的站点凭证库）。
//
// 站点下可以保存多个账号，每个账号是一组任意字段（cookie / apiKey / token …）。
// 旧数据只有顶层 Cookie 字段，读取时自动归一成 Fields["cookie"]；写入时保留 Cookie 兼容别名。
type FavoriteCookieAccount struct {
	Site string `json:"site"`
	ID   string `json:"id"`
	// Label 用户给账号起的备注名。
	Label string `json:"label,omitempty"`
	// Name 平台昵称（用该账号 Cookie 查询后缓存）。
	Name string `json:"name,omitempty"`
	// Avatar 平台头像地址。
	Avatar string `json:"avatar,omitempty"`
	// Cookie 兼容旧数据/旧调用点：等价于 Fields["cookie"]；新字段请放 Fields。
	Cookie string `json:"cookie,omitempty"`
	// Fields 账号保存的全部字段（cookie / apiKey / token …）。空值字段不存。
	Fields map[string]string `json:"fields,omitempty"`
	// Source 空/system = 手动保存；plugin:<id> = 从插件同步进来的账号。
	Source string `json:"source,omitempty"`
	// Primary 该站点内的默认账号：没单独选账号的插件与站点共享字段都跟随它。
	Primary bool `json:"primary"`
	// ProfileChecked 查过一次昵称/头像（失败也不反复打上游）。
	ProfileChecked bool `json:"profileChecked,omitempty"`
}

// FavoriteCredentialView 收藏弹窗用的站点账号视图（与旧 /api/site-credentials 响应形状兼容）。
type FavoriteCredentialView struct {
	Site   string `json:"site"`
	Cookie string `json:"cookie"`
	// Fields 统一凭证层该站点的全部字段（cookie/token/extra 等）；旧键回退合并后返回。
	// 顶层 Cookie 只是 cookie 字段的兼容别名，Fields 里同时保留该 cookie。
	Fields     map[string]string       `json:"fields"`
	Configured bool                    `json:"configured"`
	Accounts   []FavoriteCookieAccount `json:"accounts"`
}

// CredentialLibraryAccount 凭证库页/插件设置展示用的账号信息（不含任何凭证明文）。
type CredentialLibraryAccount struct {
	Site    string `json:"site"`
	ID      string `json:"id"`
	Label   string `json:"label,omitempty"`
	Name    string `json:"name,omitempty"`
	Avatar  string `json:"avatar,omitempty"`
	Source  string `json:"source,omitempty"`
	Primary bool   `json:"primary"`
	// Fields 已保存字段的掩码视图：键是字段名（cookie/apiKey/token …），值统一是掩码占位，
	// 让凭证库页可以逐个字段展示「可替换/清除」而不发明文。
	Fields map[string]string `json:"fields,omitempty"`
}

// CredentialLibrarySite 凭证库按站点分组的一段。
type CredentialLibrarySite struct {
	Site     string                     `json:"site"`
	Accounts []CredentialLibraryAccount `json:"accounts"`
}

// CredentialLibraryView 设置 → 凭证库页的数据：站点一对多，已知站点即使没账号也保留分区。
type CredentialLibraryView struct {
	Sites []CredentialLibrarySite `json:"sites"`
}

// credentialAccountsKey 站点账号存储键。沿用旧收藏账号键以兼容已保存的数据。
const credentialAccountsKey = "favorite.cookie_accounts"

// cookieAccountID 由 Cookie 内容生成稳定账号 ID（历史口径不变：ck_ + sha1 前 12 位 hex）。
func cookieAccountID(cookie string) string {
	sum := sha1.Sum([]byte(cookie))
	return "ck_" + hex.EncodeToString(sum[:6])
}

func fieldsAccountID(site string, fields map[string]string) string {
	keys := make([]string, 0, len(fields))
	for k := range fields {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	b.WriteString(site)
	for _, k := range keys {
		b.WriteString("\x00")
		b.WriteString(k)
		b.WriteString("=")
		b.WriteString(fields[k])
	}
	sum := sha1.Sum([]byte(b.String()))
	return "fa_" + hex.EncodeToString(sum[:6])
}

func normalizeCredentialValue(field, raw string) string {
	if field == "cookie" {
		return normalizeCookie(raw)
	}
	return strings.TrimSpace(raw)
}

func accountFieldsMap(account FavoriteCookieAccount) map[string]string {
	out := make(map[string]string, len(account.Fields)+1)
	for k, v := range account.Fields {
		k = strings.TrimSpace(k)
		v = normalizeCredentialValue(k, v)
		if k != "" && v != "" {
			out[k] = v
		}
	}
	if cookie := normalizeCookie(account.Cookie); cookie != "" {
		out["cookie"] = cookie
	}
	return out
}

func normalizeCredentialFields(values map[string]string) map[string]string {
	out := make(map[string]string, len(values))
	for k, v := range values {
		k = strings.TrimSpace(k)
		v = normalizeCredentialValue(k, v)
		if k != "" && v != "" {
			out[k] = v
		}
	}
	return out
}

func credentialFieldsSignature(fields map[string]string) string {
	keys := make([]string, 0, len(fields))
	for k := range fields {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	for _, k := range keys {
		b.WriteString(k)
		b.WriteString("=")
		b.WriteString(fields[k])
		b.WriteString("\x00")
	}
	return b.String()
}

// normalizeAccount 归一单条账号：站点别名、任意字段、Cookie 兼容别名、稳定 ID。
// 账号至少需要有一个非空字段；没有字段的条目视为脏数据丢弃。
func normalizeAccount(account FavoriteCookieAccount) (FavoriteCookieAccount, bool) {
	account.Site = canonicalCredentialSite(account.Site)
	if account.Site == "" {
		return FavoriteCookieAccount{}, false
	}
	fields := accountFieldsMap(account)
	if len(fields) == 0 {
		return FavoriteCookieAccount{}, false
	}
	account.Fields = fields
	if cookie := fields["cookie"]; cookie != "" {
		account.Cookie = cookie
	} else {
		account.Cookie = ""
	}
	if strings.TrimSpace(account.ID) == "" {
		if account.Cookie != "" {
			account.ID = cookieAccountID(account.Cookie)
		} else {
			account.ID = fieldsAccountID(account.Site, fields)
		}
	}
	return account, true
}

func (s *siteCredentialService) loadAccounts(ctx context.Context) ([]FavoriteCookieAccount, error) {
	if s.settings == nil {
		return nil, nil
	}
	setting, err := s.settings.Get(ctx, credentialAccountsKey)
	if err != nil {
		return nil, err
	}
	if setting == nil || strings.TrimSpace(setting.Value) == "" {
		return nil, nil
	}
	var accounts []FavoriteCookieAccount
	if err := json.Unmarshal([]byte(setting.Value), &accounts); err != nil {
		return nil, fmt.Errorf("解析站点凭证账号失败: %w", err)
	}
	return compactCookieAccounts(accounts), nil
}

func (s *siteCredentialService) saveAccounts(ctx context.Context, accounts []FavoriteCookieAccount) error {
	if s.settings == nil {
		return errors.New("设置存储不可用")
	}
	accounts = compactCookieAccounts(accounts)
	if len(accounts) == 0 {
		return s.settings.Delete(ctx, credentialAccountsKey)
	}
	data, err := json.Marshal(accounts)
	if err != nil {
		return err
	}
	return s.settings.Set(ctx, credentialAccountsKey, string(data))
}

// compactCookieAccounts 归一全部账号：兼容旧 Cookie-only 数据、去重、并保证每个站点恰好一个默认账号。
func compactCookieAccounts(accounts []FavoriteCookieAccount) []FavoriteCookieAccount {
	out := make([]FavoriteCookieAccount, 0, len(accounts))
	seen := make(map[string]bool, len(accounts))
	primarySeen := make(map[string]bool)
	for _, raw := range accounts {
		account, ok := normalizeAccount(raw)
		if !ok {
			continue
		}
		key := account.Site + "\x00" + credentialFieldsSignature(account.Fields)
		if seen[key] {
			continue
		}
		seen[key] = true
		if account.Primary && !primarySeen[account.Site] {
			primarySeen[account.Site] = true
		} else if account.Primary {
			account.Primary = false
		}
		out = append(out, account)
	}
	// 每个站点必须有默认账号：没有显式 Primary 时取该站点保存顺序的第一个。
	for i := range out {
		site := out[i].Site
		if primarySeen[site] {
			continue
		}
		primarySeen[site] = true
		for j := range out {
			if out[j].Site == site {
				out[j].Primary = true
				break
			}
		}
	}
	return out
}

func listSiteAccounts(accounts []FavoriteCookieAccount, site string) []FavoriteCookieAccount {
	site = canonicalCredentialSite(site)
	out := make([]FavoriteCookieAccount, 0)
	for _, account := range accounts {
		if account.Site == site {
			out = append(out, account)
		}
	}
	sort.SliceStable(out, func(i, j int) bool {
		if out[i].Primary == out[j].Primary {
			return false
		}
		return out[i].Primary
	})
	return out
}

func primaryAccountForSite(accounts []FavoriteCookieAccount, site string) *FavoriteCookieAccount {
	siteAccounts := listSiteAccounts(accounts, site)
	if len(siteAccounts) == 0 {
		return nil
	}
	return &siteAccounts[0]
}

func maskedAccountFields(account FavoriteCookieAccount) map[string]string {
	fields := accountFieldsMap(account)
	if len(fields) == 0 {
		return nil
	}
	out := make(map[string]string, len(fields))
	for k := range fields {
		out[k] = PluginMaskedValue
	}
	return out
}

func credentialLibraryAccount(account FavoriteCookieAccount) CredentialLibraryAccount {
	return CredentialLibraryAccount{
		Site:    account.Site,
		ID:      account.ID,
		Label:   account.Label,
		Name:    account.Name,
		Avatar:  account.Avatar,
		Source:  account.Source,
		Primary: account.Primary,
		Fields:  maskedAccountFields(account),
	}
}

func (s *siteCredentialService) ListAccounts(ctx context.Context, site string) []FavoriteCookieAccount {
	site = canonicalCredentialSite(site)
	if site == "" {
		return nil
	}
	all, err := s.loadAccounts(ctx)
	if err != nil {
		return nil
	}
	return listSiteAccounts(all, site)
}

func (s *siteCredentialService) ListCredentialLibrary(ctx context.Context) (CredentialLibraryView, error) {
	if s.beforeLibraryList != nil {
		s.beforeLibraryList(ctx)
	}
	all, err := s.loadAccounts(ctx)
	if err != nil {
		return CredentialLibraryView{}, err
	}
	seen := map[string]bool{}
	sites := make([]CredentialLibrarySite, 0, 4)
	add := func(site string) {
		site = canonicalCredentialSite(site)
		if site == "" || seen[site] {
			return
		}
		seen[site] = true
		accounts := listSiteAccounts(all, site)
		items := make([]CredentialLibraryAccount, 0, len(accounts))
		for _, account := range accounts {
			items = append(items, credentialLibraryAccount(account))
		}
		sites = append(sites, CredentialLibrarySite{Site: site, Accounts: items})
	}
	// 固定顺序：B站 → 知乎 → X；其余站点按字母序追加。
	add("bilibili")
	add("zhihu")
	add("x")
	extra := make([]string, 0)
	for _, account := range all {
		if account.Site != "" && !seen[account.Site] {
			extra = append(extra, account.Site)
		}
	}
	sort.Strings(extra)
	for _, site := range extra {
		add(site)
	}
	return CredentialLibraryView{Sites: sites}, nil
}

// SaveAccount 保存/更新一个站点 Cookie 账号（同值去重；保存的账号成为该站点默认账号）。
// 这是收藏弹窗/评论插件登录沿用的兼容入口；任意字段账号请用 SaveAccountFields。
func (s *siteCredentialService) SaveAccount(ctx context.Context, site, label, cookie, source string) (FavoriteCookieAccount, error) {
	site = canonicalCredentialSite(site)
	cookie = normalizeCookie(cookie)
	if site == "" {
		return FavoriteCookieAccount{}, ErrUnsupportedCredentialSite
	}
	if cookie == "" {
		return FavoriteCookieAccount{}, errors.New("cookie 不能为空")
	}
	return s.SaveAccountFields(ctx, site, label, source, map[string]string{"cookie": cookie}, true)
}

// SaveAccountFields 保存或更新一个站点账号（字段表形式）。
//
// 匹配规则：给定字段中所有非空字段都与某现有账号相同 ⇒ 复用并补充新字段（保留原有其它字段）；
// 否则新建账号。makePrimary=true 或该站点尚无默认账号时，匹配到的账号成为站点默认账号。
func (s *siteCredentialService) SaveAccountFields(ctx context.Context, site, label, source string, values map[string]string, makePrimary bool) (FavoriteCookieAccount, error) {
	site = canonicalCredentialSite(site)
	if site == "" {
		return FavoriteCookieAccount{}, ErrUnsupportedCredentialSite
	}
	if s.settings == nil {
		return FavoriteCookieAccount{}, errors.New("设置存储不可用")
	}
	fields := normalizeCredentialFields(values)
	if len(fields) == 0 {
		return FavoriteCookieAccount{}, errors.New("凭证字段不能为空")
	}
	label = strings.TrimSpace(label)
	all, err := s.loadAccounts(ctx)
	if err != nil {
		return FavoriteCookieAccount{}, err
	}
	previous := append([]FavoriteCookieAccount(nil), all...)
	matchAccount := func(account FavoriteCookieAccount) bool {
		if account.Site != site {
			return false
		}
		existing := accountFieldsMap(account)
		if cookie := fields["cookie"]; cookie != "" {
			// 同一个 Cookie 就是同一个登录账号：补充其它字段不应拆成两个账号。
			return existing["cookie"] == cookie
		}
		for k, v := range fields {
			if existing[k] != v {
				return false
			}
		}
		return true
	}
	var stored *FavoriteCookieAccount
	// 先在同来源里找，再跨来源去重（同一份凭证被收藏/插件/手动保存时不膨胀账号列表）。
	for i := range all {
		if all[i].Source == source && matchAccount(all[i]) {
			stored = &all[i]
			break
		}
	}
	if stored == nil {
		for i := range all {
			if matchAccount(all[i]) {
				stored = &all[i]
				break
			}
		}
	}
	if stored != nil {
		merged := accountFieldsMap(*stored)
		for k, v := range fields {
			merged[k] = v
		}
		stored.Fields = merged
		if cookie := merged["cookie"]; cookie != "" {
			stored.Cookie = cookie
		}
		if label != "" {
			stored.Label = label
		}
		if source != "" {
			stored.Source = source
		}
		if fields["cookie"] != "" {
			// 重新保存同一 Cookie 时重查一次昵称/头像（之前可能因网络失败没查到）。
			stored.ProfileChecked = false
			stored.Name = ""
			stored.Avatar = ""
		}
	} else {
		account := FavoriteCookieAccount{
			Site:   site,
			ID:     fieldsAccountID(site, fields),
			Label:  label,
			Fields: fields,
			Source: source,
		}
		if cookie := fields["cookie"]; cookie != "" {
			account.Cookie = cookie
			account.ID = cookieAccountID(cookie)
		}
		all = append(all, account)
		stored = &all[len(all)-1]
	}
	hasPrimary := false
	for i := range all {
		if all[i].Site == site && all[i].Primary && all[i].ID != stored.ID {
			hasPrimary = true
			break
		}
	}
	if makePrimary || !hasPrimary {
		for i := range all {
			if all[i].Site == site {
				all[i].Primary = all[i].ID == stored.ID
			}
		}
	}
	s.enrichAccountProfile(ctx, site, stored)
	if err := s.saveAccounts(ctx, all); err != nil {
		return FavoriteCookieAccount{}, err
	}
	_ = s.mirrorPrimaryAccount(ctx, site, previous, all)
	s.notifyAccountsChanged(ctx, site)
	return *stored, nil
}

// UpdateAccountFields 修改某账号的字段：非空替换/新增，空值清除；清空最后字段则删除账号。
func (s *siteCredentialService) UpdateAccountFields(ctx context.Context, site, accountID string, values map[string]string) (FavoriteCookieAccount, error) {
	site = canonicalCredentialSite(site)
	accountID = strings.TrimSpace(accountID)
	if site == "" || accountID == "" {
		return FavoriteCookieAccount{}, errors.New("凭证账号不存在")
	}
	if s.settings == nil {
		return FavoriteCookieAccount{}, errors.New("设置存储不可用")
	}
	all, err := s.loadAccounts(ctx)
	if err != nil {
		return FavoriteCookieAccount{}, err
	}
	previous := append([]FavoriteCookieAccount(nil), all...)
	idx := -1
	for i := range all {
		if all[i].Site == site && all[i].ID == accountID {
			idx = i
			break
		}
	}
	if idx < 0 {
		return FavoriteCookieAccount{}, errors.New("凭证账号不存在")
	}
	fields := accountFieldsMap(all[idx])
	for k, v := range values {
		k = strings.TrimSpace(k)
		v = normalizeCredentialValue(k, v)
		if k == "" {
			continue
		}
		if v == "" {
			delete(fields, k)
		} else {
			fields[k] = v
		}
	}
	var updated FavoriteCookieAccount
	if len(fields) == 0 {
		updated = all[idx]
		removedPrimary := all[idx].Primary
		all = append(all[:idx], all[idx+1:]...)
		if removedPrimary {
			for i := range all {
				if all[i].Site == site {
					all[i].Primary = true
					break
				}
			}
		}
		updated.Fields = map[string]string{}
		updated.Cookie = ""
	} else {
		all[idx].Fields = fields
		if cookie := fields["cookie"]; cookie != "" {
			all[idx].Cookie = cookie
		} else {
			all[idx].Cookie = ""
		}
		if normalizeCredentialValue("cookie", values["cookie"]) != "" && values["cookie"] != "" {
			all[idx].ProfileChecked = false
		}
		updated = all[idx]
	}
	if err := s.saveAccounts(ctx, all); err != nil {
		return FavoriteCookieAccount{}, err
	}
	_ = s.mirrorPrimaryAccount(ctx, site, previous, all)
	s.notifyAccountsChanged(ctx, site)
	return updated, nil
}

// DeleteAccount 删除指定站点账号；若删的是默认账号，默认账号顺延到同站点下一个账号。
func (s *siteCredentialService) DeleteAccount(ctx context.Context, site, accountID string) error {
	site = canonicalCredentialSite(site)
	accountID = strings.TrimSpace(accountID)
	if site == "" || accountID == "" {
		return errors.New("凭证账号不存在")
	}
	if s.settings == nil {
		return nil
	}
	all, err := s.loadAccounts(ctx)
	if err != nil {
		return err
	}
	previous := append([]FavoriteCookieAccount(nil), all...)
	kept := make([]FavoriteCookieAccount, 0, len(all))
	removed := FavoriteCookieAccount{}
	found := false
	for _, account := range all {
		if account.Site == site && account.ID == accountID && !found {
			removed = account
			found = true
			continue
		}
		kept = append(kept, account)
	}
	if !found {
		return errors.New("凭证账号不存在")
	}
	if removed.Primary {
		for i := range kept {
			if kept[i].Site == site {
				kept[i].Primary = true
				break
			}
		}
	}
	if err := s.saveAccounts(ctx, kept); err != nil {
		return err
	}
	_ = s.mirrorPrimaryAccount(ctx, site, previous, kept)
	s.notifyAccountsChanged(ctx, site)
	return nil
}

// SetPrimaryAccount 切换某站点的默认账号，并把共享字段同步成该账号的字段。
func (s *siteCredentialService) SetPrimaryAccount(ctx context.Context, site, accountID string) error {
	site = canonicalCredentialSite(site)
	accountID = strings.TrimSpace(accountID)
	if site == "" || accountID == "" {
		return errors.New("凭证账号不存在")
	}
	if s.settings == nil {
		return errors.New("设置存储不可用")
	}
	all, err := s.loadAccounts(ctx)
	if err != nil {
		return err
	}
	previous := append([]FavoriteCookieAccount(nil), all...)
	found := false
	for i := range all {
		if all[i].Site == site && all[i].ID == accountID {
			found = true
			all[i].Primary = true
		} else if all[i].Site == site {
			all[i].Primary = false
		}
	}
	if !found {
		return errors.New("凭证账号不存在")
	}
	if err := s.saveAccounts(ctx, all); err != nil {
		return err
	}
	_ = s.mirrorPrimaryAccount(ctx, site, previous, all)
	s.notifyAccountsChanged(ctx, site)
	return nil
}

// ClearAccounts 清除某站点全部账号与共享 cookie 字段（保留同站点非 cookie 的站点级字段）。
func (s *siteCredentialService) ClearAccounts(ctx context.Context, site string) error {
	site = canonicalCredentialSite(site)
	if site == "" {
		return ErrUnsupportedCredentialSite
	}
	if s.settings == nil {
		return nil
	}
	all, err := s.loadAccounts(ctx)
	if err != nil {
		return err
	}
	kept := make([]FavoriteCookieAccount, 0, len(all))
	for _, account := range all {
		if account.Site != site {
			kept = append(kept, account)
		}
	}
	if len(kept) != len(all) {
		if err := s.saveAccounts(ctx, kept); err != nil {
			return err
		}
	}
	if err := s.setCanonicalCookieMirror(ctx, site, ""); err != nil {
		return err
	}
	s.notifyAccountsChanged(ctx, site)
	return nil
}

// mirrorPrimaryAccount 把站点默认账号的全部字段镜像进规范字段表，并同步旧插件 Cookie。
// 对站点账号管理着的键（本次变更前后任一账号出现过的字段），以当前默认账号为准；
// 默认账号没有的字段会被清掉，避免删除最后一个账号/字段后规范键还残留旧值。
// 账号从未管辖的站点级兼容字段（老数据里的非 cookie 字段）原样保留。
func (s *siteCredentialService) mirrorPrimaryAccount(ctx context.Context, site string, previous, accounts []FavoriteCookieAccount) error {
	fields := s.loadCanonicalFields(ctx, site)
	managed := map[string]bool{}
	for _, list := range [][]FavoriteCookieAccount{previous, accounts} {
		for _, account := range list {
			if account.Site != site {
				continue
			}
			for k := range accountFieldsMap(account) {
				managed[k] = true
			}
		}
	}
	for k := range managed {
		delete(fields, k)
	}
	if len(managed) == 0 {
		// 该站点已没有任何账号：清除共享 cookie 兼容字段（保留非 cookie 的站点级字段）。
		delete(fields, "cookie")
	}
	primary := primaryAccountForSite(accounts, site)
	cookie := ""
	if primary != nil {
		for k, v := range accountFieldsMap(*primary) {
			fields[k] = v
		}
		cookie = primary.Cookie
	}
	if err := s.writeCanonicalFields(ctx, site, fields); err != nil {
		return err
	}
	s.mirrorCookieToPlugin(ctx, site, cookie)
	return nil
}

// setCanonicalCookieMirror 只改规范字段表里的 cookie 字段并镜像旧插件（不碰账号列表，避免递归）。
func (s *siteCredentialService) setCanonicalCookieMirror(ctx context.Context, site, cookie string) error {
	fields := s.loadCanonicalFields(ctx, site)
	cookie = normalizeCookie(cookie)
	if cookie == "" {
		delete(fields, "cookie")
	} else {
		fields["cookie"] = cookie
	}
	if err := s.writeCanonicalFields(ctx, site, fields); err != nil {
		return err
	}
	s.mirrorCookieToPlugin(ctx, site, cookie)
	return nil
}

// enrichAccountProfile 用账号自己的 Cookie 补全昵称/头像；失败只记已查过，不阻塞凭证读写。
func (s *siteCredentialService) enrichAccountProfile(ctx context.Context, site string, account *FavoriteCookieAccount) {
	if account == nil || account.ProfileChecked || s.profileResolver == nil {
		return
	}
	if normalizeCookie(account.Cookie) == "" {
		return
	}
	profileCtx, cancel := context.WithTimeout(ctx, 7*time.Second)
	defer cancel()
	profile, err := s.profileResolver.Resolve(profileCtx, site, account.Cookie)
	account.ProfileChecked = true
	if err != nil {
		return
	}
	if name := strings.TrimSpace(profile.Name); name != "" {
		account.Name = name
		account.Avatar = cleanProfileAvatar(profile.Avatar)
	}
}

// SetProfileResolver 接上昵称/头像补全（测试或启动装配可替换）。
func (s *siteCredentialService) SetProfileResolver(resolver SiteProfileResolver) {
	s.profileResolver = resolver
}

func (s *siteCredentialService) notifyAccountsChanged(ctx context.Context, site string) {
	if s.accountsChanged != nil {
		s.accountsChanged(ctx, site)
	}
}
