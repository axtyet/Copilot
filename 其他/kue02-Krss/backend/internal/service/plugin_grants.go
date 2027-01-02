package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"sort"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

// K0 · F3：能力注册表 + 声明不等于授权。
//
// manifest 里的 permissions / network.hosts / replaces 只是**申请**；能不能用看 plugin_grants 表（迁移 51）：
//   - 能力词（kind=capability）：按宿主设施命名（entries:read / network / theme.write …），逐个授权；
//   - 域名（kind=host）：逐域名授权（含 manifest 自己声明的 "*" 通配主机）；
//   - 替换设施（kind=replace）：逐设施授权（接管宿主内置链路）。
//
// 启用门禁（迁移 52）：非内置插件首次启用 / 市场更新新增声明权限时，必须先在权限确认弹窗里
// 明确同意，把 manifest 声明的全部能力词、域名与替换设施一次性授权；同意快照记在 plugin_grant_state.consent。

// pluginConsentSnapshot 已确认声明快照的持久化形状（规范化 JSON）。
type pluginConsentSnapshot struct {
	Capabilities []string `json:"capabilities"`
	Hosts        []string `json:"hosts"`
	Replaces     []string `json:"replaces,omitempty"`
}

// PluginGrants 一个插件的「声明 vs 已授权」对照（插件页逐条开关的数据源）。
type PluginGrants struct {
	PluginID string `json:"pluginId"`
	// Builtin 内置插件随二进制分发，视为已授予其声明的全部能力（不做逐条授权）。
	Builtin bool `json:"builtin"`
	// Capabilities 宿主能力词表（可授予的词，全量，供展示）。
	Capabilities []string `json:"capabilities"`
	// Declared 插件 manifest 声明的已知能力词（申请；不含内部词 settings 与未知词）。
	Declared []string `json:"declared"`
	// Granted 已授权的能力词。
	Granted []string `json:"granted"`
	// HostsDeclared manifest network.hosts 声明的域名（申请）。
	HostsDeclared []string `json:"hostsDeclared"`
	// HostsGranted 已授权的域名。
	HostsGranted []string `json:"hostsGranted"`
	// Sources 每条授权的来源：key = "capability:<词>" / "host:<域名>"，值 = migration | user。
	Sources map[string]string `json:"sources"`
	// Descriptions 全量宿主词表的中英人话说明（词 → {zh, en}），由宿主下发，插件不可覆盖。
	Descriptions map[string]plugin.PermissionText `json:"descriptions"`
	// UnknownCapabilities 声明里既不在宿主词表内、也不是内部词 settings 的能力词（面板标「未知能力」，禁授权）。
	UnknownCapabilities []string `json:"unknownCapabilities"`
	// ReplacesDeclared 声明的可替换核心设施（已知词，申请；未授权不生效）。
	ReplacesDeclared []string `json:"replacesDeclared"`
	// ReplacesGranted 已授权的可替换核心设施。
	ReplacesGranted []string `json:"replacesGranted"`
	// UnknownReplaces 声明里不在宿主可替换设施词表内的词（面板提示，禁授权）。
	UnknownReplaces []string `json:"unknownReplaces"`
	// ReplacesConflicts 可替换设施 → 声明它的插件 id 列表（含本插件）；同一目标被多个插件声明时前端标冲突。
	ReplacesConflicts map[string][]string `json:"replacesConflicts"`
	// ConsentRequired 当前声明还有未被已确认快照覆盖的项（内置插件恒 false）。
	ConsentRequired bool `json:"consentRequired"`
}

// PluginAreasResult 宿主渲染用的统一形状贡献（K0 · F1）。
type PluginAreasResult struct {
	// Areas 全部已启用插件的贡献（已按 area→order→id 排序；未授权能力的贡献已剔除）。
	Areas []plugin.AreaContribution `json:"areas"`
	// I18n 插件自带字典：pluginID → lang → key → 文案。
	I18n map[string]map[string]map[string]string `json:"i18n"`
	// Capabilities 宿主能力词表（与 PluginGrants.Capabilities 同一份）。
	Capabilities []string `json:"capabilities"`
}

// PluginGrantsService 授权与能力的可选能力（handler 用类型断言取，不往 PluginService 接口上加方法）。
type PluginGrantsService interface {
	PluginGrants(ctx context.Context, pluginID string) (PluginGrants, error)
	SetPluginGrants(ctx context.Context, pluginID string, capabilities, hosts, replaces []string, grantedBy string) (PluginGrants, error)
	InvokeCapability(ctx context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error)
	// InvokePluginCapabilityFrom 跨插件调用：caller 调用 target 对外派发的能力。
	// 调用方权限、目标启用 / 声明 / 授权、命名空间门禁 + 链路深度 / 成环守卫 + 超时都在这条轨上。
	InvokePluginCapabilityFrom(ctx context.Context, callerID, targetID, key string, payload json.RawMessage) (plugin.CapabilityResult, error)
	AreaContributions(ctx context.Context) PluginAreasResult
	// LoginActions 全部已启用、且动作所需能力已授权插件提供的扫码登录动作（收藏页来源登录入口发现用）。
	LoginActions(ctx context.Context) []LoginAction
}

// WithPluginGrantRepo 接上插件授权仓储（迁移 51 的 plugin_grants 表）。
// 不接 = 退回「声明即放行」的旧行为（老测试、纯内置部署不受影响）。
func WithPluginGrantRepo(repo repository.PluginGrantRepository) PluginServiceOption {
	return func(s *pluginService) {
		s.grants = repo
	}
}

// WithPluginNetHostRepo 接上用户显式放行主机仓储（迁移 82 的 plugin_net_user_hosts 表）。
// 不接 = 用户主机读写回 ErrPluginNetHostStoreUnavailable（受控私网放行不可用）。
func WithPluginNetHostRepo(repo repository.PluginNetHostRepository) PluginServiceOption {
	return func(s *pluginService) {
		s.netHosts = repo
	}
}

// pluginPermissionWords 宿主能力词表（可授予的词）。按宿主设施命名，不按插件功能命名。
// 词表与 SDK 同源（sdk/plugin.PermissionWords）：加词只在 SDK 加一行，宿主不另抄一份。
func pluginPermissionWords() []string {
	return plugin.PermissionWords()
}

// capabilityPermission 一个注册能力 key 需要哪个能力词。
// 词表与授权存储是通用机制；这里只是宿主对「自己注册的能力」定的门。
// 未知 key 一律要求「它自己就是一个合法的能力词」，否则拒绝（不默认放行）。
//
// key 先裁空白再认：与 area 门禁（areaPermitted / permissionsSatisfied）同一口径 —— 宿主归一化
// （sdk/plugin/area.go 的 validateAreaContribution）认带空白的词合法，授权链路
// （declaredPluginGrants / SetPluginGrants / effectivePermissions）存的又全是裁过的词，
// 这里不裁的话，登记成 " theme.write " 的能力会「授权页显示正常、area 贡献能渲染、
// 按 key 派发却永远被判没有这个能力」，且没有任何提示。
// 裁完是空串 / 仍不是能力词的 key 照旧返回 ("", false)（不放宽）；注册表按 key 精确匹配
// （HasCapability / DispatchCapability）不在本次改动范围内，派发仍用调用方给的原样 key。
func capabilityPermission(key string) (string, bool) {
	key = strings.TrimSpace(key)
	switch key {
	case plugin.CapabilityKeyEntryProcess, plugin.CapabilityKeyRenderDecorate:
		return plugin.PermissionEntriesRead, true
	}
	if plugin.IsValidPermission(key) {
		return key, true
	}
	return "", false
}

// declaredPluginGrants 一个插件在 manifest 里声明的申请（已知能力词 + 未知词 + 域名），照抄、不放大。
// 磁盘 manifest 是信任边界（与 registry 的 shell / 远端 meta 同一口径）：停用的插件也读得到。
//
// 内部词 settings（PermissionSettings）是插件读写自身设置用的，不是可向用户授予的能力，
// 不进授权项，也不标成未知词。
func (s *pluginService) declaredPluginGrants(ctx context.Context, pluginID string) (knownPerms, unknownPerms, hosts, replaces, unknownReplaces []string, builtin bool, ok bool) {
	read := func(permissions []string) ([]string, []string) {
		var known, unknown []string
		seen := map[string]bool{}
		for _, perm := range permissions {
			perm = strings.TrimSpace(perm)
			if perm == "" || seen[perm] {
				continue
			}
			seen[perm] = true
			if perm == plugin.PermissionSettings {
				continue
			}
			if plugin.IsValidPermission(perm) {
				known = append(known, perm)
			} else {
				unknown = append(unknown, perm)
			}
		}
		sort.Strings(known)
		sort.Strings(unknown)
		return known, unknown
	}
	splitReplaces := func(raw []string) (valid, unknown []string) {
		valid, unknown = plugin.SplitReplaces(raw)
		sort.Strings(valid)
		sort.Strings(unknown)
		return valid, unknown
	}
	readProvides := func(owner string, provides []string) []string {
		var out []string
		seen := map[string]bool{}
		for _, raw := range provides {
			key := strings.TrimSpace(raw)
			if key == "" || seen[key] {
				continue
			}
			seen[key] = true
			switch {
			case plugin.IsBuiltinCapabilityKey(key):
				// 内置词已在 Permissions 轨里列出，不重复进授权项。
			case plugin.IsCustomCapabilityKey(key) && plugin.CustomCapabilityOwnedBy(owner, key):
				out = append(out, key)
			}
		}
		sort.Strings(out)
		return out
	}
	if s.host != nil {
		for _, manifest := range s.host.DeclaredManifests() {
			if manifest.ID != pluginID {
				continue
			}
			known, unknown := read(manifest.Permissions)
			known = append(known, readProvides(manifest.ID, manifest.Provides)...)
			hosts = []string(nil)
			if manifest.Network != nil {
				hosts = plugin.NormalizeHosts(manifest.Network.Hosts)
			}
			repl, unknownRepl := splitReplaces(manifest.Replaces)
			return known, unknown, hosts, repl, unknownRepl, false, true
		}
	}
	meta, found := s.registry.Meta(pluginID)
	if !found {
		return nil, nil, nil, nil, nil, false, false
	}
	known, unknown := read(meta.Permissions)
	known = append(known, readProvides(meta.ID, meta.Provides)...)
	hosts = []string(nil)
	if meta.Network != nil {
		hosts = plugin.NormalizeHosts(meta.Network.Hosts)
	}
	repl, unknownRepl := splitReplaces(meta.Replaces)
	return known, unknown, hosts, repl, unknownRepl, meta.Builtin, true
}

// grantRows 某个插件当前已授权的行（按 kind 分组）。仓储没接时返回 nil。
func (s *pluginService) grantRows(ctx context.Context, pluginID string) (capabilities, hosts, replaces []string, sources map[string]string, err error) {
	sources = map[string]string{}
	if s.grants == nil {
		return nil, nil, nil, sources, nil
	}
	rows, err := s.grants.List(ctx, pluginID)
	if err != nil {
		return nil, nil, nil, sources, err
	}
	for _, row := range rows {
		switch row.Kind {
		case repository.PluginGrantKindCapability:
			capabilities = append(capabilities, row.Value)
			sources["capability:"+row.Value] = row.Source
		case repository.PluginGrantKindHost:
			hosts = append(hosts, row.Value)
			sources["host:"+row.Value] = row.Source
		case repository.PluginGrantKindReplace:
			replaces = append(replaces, row.Value)
			sources["replace:"+row.Value] = row.Source
		}
	}
	sort.Strings(capabilities)
	sort.Strings(hosts)
	sort.Strings(replaces)
	return capabilities, hosts, replaces, sources, nil
}

// PermissionGranted 该插件当前是否「声明 ∩ 已授权」某个能力词（内置 / 未接授权仓储按声明放行）。
// 给同步源服务等宿主动态消费方做授权门判断用；只认词表内的词。
// 同 PluginNet / DataTokenResolver 的取舍：handler / service 侧用类型断言取，不往共享接口加方法。
func (s *pluginService) PermissionGranted(ctx context.Context, pluginID, perm string) bool {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return false
	}
	return permissionAllowed(s.effectivePermissions(ctx, meta), strings.TrimSpace(perm))
}

// effectivePermissions 该插件**现在能用**的能力词集合 = 声明 ∩ 已授权。
//   - 内置插件：随二进制分发的可信代码，视为已授予其声明的全部能力；
//   - 没接授权仓储：退回「声明即放行」的旧行为；
//   - 其余：逐条查 plugin_grants。
func (s *pluginService) effectivePermissions(ctx context.Context, meta plugin.Meta) map[string]bool {
	out := make(map[string]bool, len(meta.Permissions))
	if meta.Builtin {
		// 内置插件编译在宿主里，本来就是同一份信任域 ⇒ 不裁剪（既有语义，测试「内置插件不裁剪」）。
		// K0 实测：宿主零内置插件（backend/internal/plugin 0 文件），这条只是兼容口径。
		for _, perm := range pluginPermissionWords() {
			out[perm] = true
		}
		return out
	}
	if s.grants == nil {
		for _, perm := range meta.Permissions {
			out[strings.TrimSpace(perm)] = true
		}
		return out
	}
	granted, _, _, _, err := s.grantRows(ctx, meta.ID)
	if err != nil {
		// 读不到授权就按「没授权」处理：宁可少给数据，不越权。
		logger.Warn("plugin grants read failed",
			"module", "service", "action", "effective_permissions", "resource", "plugin",
			"result", "denied", "plugin_id", meta.ID, "error", err)
		return out
	}
	allowed := make(map[string]bool, len(granted))
	for _, perm := range granted {
		allowed[perm] = true
	}
	for _, perm := range meta.Permissions {
		perm = strings.TrimSpace(perm)
		if allowed[perm] {
			out[perm] = true
		}
	}
	return out
}

// permissionAllowed 分层的权限判断：entries:full 天然蕴含 entries:read。
func permissionAllowed(effective map[string]bool, perm string) bool {
	if effective[perm] {
		return true
	}
	return perm == permEntriesRead && effective[permEntriesFull]
}

// permissionsSatisfied 动作级要求的能力词是否逐条都已授权（声明 ≠ 授权）。
func (s *pluginService) permissionsSatisfied(ctx context.Context, meta plugin.Meta, required []string) bool {
	if len(required) == 0 {
		return true
	}
	return permissionsSatisfiedBy(s.effectivePermissions(ctx, meta), required)
}

// permissionsSatisfiedBy permissionsSatisfied 的纯函数变体：按调用方已经算好的 effective 判。
// 聚合接口（Contributions）里一个插件有多条贡献，逐条各查一次授权仓储是白花的 —— 调用方按插件 id
// 缓存一次 effective 再逐条用它判（签名与语义都不变，见 permissionsSatisfied）。
func permissionsSatisfiedBy(effective map[string]bool, required []string) bool {
	for _, perm := range required {
		if !permissionAllowed(effective, strings.TrimSpace(perm)) {
			return false
		}
	}
	return true
}

// grantedPermissionWords 把宿主注入给前端的权限词裁成「声明 ∩ 已授权」的规范词：
// 裁空白、丢空串、按声明顺序去重、蕴含按 permissionAllowed 判（entries:full ⇒ entries:read）；
// 一个词都不剩时返回 nil（不写进 JSON）。
//
// 前端 bridge（frontend/src/plugins/bridge.ts）用 new Set(permissions) 精确匹配：
// 带空白的原样词或没授权的词会让沙箱面板静默 permission denied / 越权。
// Views / AreaContributions / Contributions 三条下发路径共用这一份口径，不再各抄一遍。
func grantedPermissionWords(effective map[string]bool, permissions []string) []string {
	kept := make([]string, 0, len(permissions))
	seen := map[string]bool{}
	for _, perm := range permissions {
		word := strings.TrimSpace(perm)
		if word == "" || seen[word] || !permissionAllowed(effective, word) {
			continue
		}
		seen[word] = true
		kept = append(kept, word)
	}
	if len(kept) == 0 {
		return nil
	}
	return kept
}

// findAreaContribution 统一形状的区域贡献里有没有声明这个动作（K0 · F1）。
// surface = area；命中顺序：入口动作 → 数据源查询动作 → 数据源详情动作 → 行内动作。
// 返回该贡献与「这次调用所需的能力词」（入口/查询 = 贡献级；行内 = 贡献级 ∪ 行内动作级）。
// 能力词按声明顺序去重：贡献级与行内动作级常声明同一个词，不去重的话未授权报错里
// 会把它列两遍（门禁语义不变 —— 重复项本来就逐条校验，去重后仍是逐条校验）。
func findAreaContribution(items []plugin.AreaContribution, surface plugin.Surface, actionID string) (plugin.AreaContribution, []string, bool) {
	for _, item := range items {
		if string(item.Area) != string(surface) {
			continue
		}
		if item.Action != "" && item.Action == actionID {
			return item, dedupePermissions(item.RequirePermissions), true
		}
		if item.Query == nil {
			continue
		}
		if item.Query.Action != "" && item.Query.Action == actionID {
			return item, dedupePermissions(item.RequirePermissions), true
		}
		if item.Query.Detail != nil && item.Query.Detail.Action != "" && item.Query.Detail.Action == actionID {
			return item, dedupePermissions(item.RequirePermissions), true
		}
		for _, row := range item.Query.Actions {
			if row.ID == "" || row.ID != actionID {
				continue
			}
			required := dedupePermissions(append(append([]string(nil), item.RequirePermissions...), row.RequirePermissions...))
			return item, required, true
		}
	}
	return plugin.AreaContribution{}, nil, false
}

// dedupePermissions 按声明顺序去重（不改词本身：门禁与报错都用原词）。
func dedupePermissions(perms []string) []string {
	seen := make(map[string]struct{}, len(perms))
	out := make([]string, 0, len(perms))
	for _, perm := range perms {
		if _, ok := seen[perm]; ok {
			continue
		}
		seen[perm] = struct{}{}
		out = append(out, perm)
	}
	return out
}

// hostGranted 这个域名现在能不能代抓：既要落在 manifest 声明里，也要被用户逐域名授过权。
func (s *pluginService) hostGranted(ctx context.Context, pluginID, host string, declared []string) bool {
	if !hostAllowed(host, declared) {
		return false
	}
	_, granted, _, _, err := s.grantRows(ctx, pluginID)
	if err != nil {
		logger.Warn("plugin host grants read failed",
			"module", "service", "action", "granted_hosts", "resource", "plugin",
			"result", "denied", "plugin_id", pluginID, "error", err)
		return false
	}
	return hostAllowed(host, granted)
}

// ReplaceGranted 插件是否被授权接管某条核心设施链路（Replaces 生效门禁）。
// 兼容口径：
//   - 插件不存在 ⇒ false；
//   - 内置插件 / 没接授权仓储 ⇒ 沿用旧行为（声明即放行，不被新门禁拦）；
//   - 插件没声明这个 target ⇒ 不拦（未声明的既有插件行为不变）；
//   - 已声明且用户授权 ⇒ true；已声明未授权 ⇒ false（不接管该链路）。
func (s *pluginService) ReplaceGranted(ctx context.Context, pluginID, target string) bool {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return false
	}
	if meta.Builtin || s.grants == nil {
		return true
	}
	_, _, _, declaredReplaces, _, _, _ := s.declaredPluginGrants(ctx, pluginID)
	declaredSet := make(map[string]bool, len(declaredReplaces))
	for _, repl := range declaredReplaces {
		declaredSet[repl] = true
	}
	if !declaredSet[target] {
		return true
	}
	_, _, grantedReplaces, _, err := s.grantRows(ctx, pluginID)
	if err != nil {
		logger.Warn("plugin replace grants read failed",
			"module", "service", "action", "replace_granted", "resource", "plugin",
			"result", "denied", "plugin_id", pluginID, "target", target, "error", err)
		return false
	}
	for _, repl := range grantedReplaces {
		if repl == target {
			return true
		}
	}
	return false
}

// consentSnapshotJSON 把当前声明的能力词、域名与替换设施收成规范化同意快照 JSON（排序后序列化）。
func consentSnapshotJSON(capabilities, hosts, replaces []string) string {
	caps := append([]string(nil), capabilities...)
	hs := append([]string(nil), hosts...)
	rp := append([]string(nil), replaces...)
	sort.Strings(caps)
	sort.Strings(hs)
	sort.Strings(rp)
	body, _ := json.Marshal(pluginConsentSnapshot{Capabilities: caps, Hosts: hs, Replaces: rp})
	return string(body)
}

// consentCovers 判断已保存的同意快照是否覆盖了当前声明的全部项。
// 快照缺失 / 解析失败 / 缺任一声明项都算未覆盖（需要重新确认）。
func consentCovers(saved string, declaredCaps, declaredHosts, declaredReplaces []string) bool {
	saved = strings.TrimSpace(saved)
	if saved == "" {
		return false
	}
	var snapshot pluginConsentSnapshot
	if err := json.Unmarshal([]byte(saved), &snapshot); err != nil {
		return false
	}
	capSet := make(map[string]bool, len(snapshot.Capabilities))
	for _, c := range snapshot.Capabilities {
		capSet[strings.TrimSpace(c)] = true
	}
	hostSet := make(map[string]bool, len(snapshot.Hosts))
	for _, h := range snapshot.Hosts {
		hostSet[strings.TrimSpace(h)] = true
	}
	replSet := make(map[string]bool, len(snapshot.Replaces))
	for _, r := range snapshot.Replaces {
		replSet[strings.TrimSpace(r)] = true
	}
	for _, c := range declaredCaps {
		if !capSet[c] {
			return false
		}
	}
	for _, h := range declaredHosts {
		if !hostSet[h] {
			return false
		}
	}
	for _, r := range declaredReplaces {
		if !replSet[r] {
			return false
		}
	}
	return true
}

// descriptionsByWord 全量词表的中英说明（词 → {zh, en}），供界面展示。
func descriptionsByWord() map[string]plugin.PermissionText {
	out := make(map[string]plugin.PermissionText)
	for _, word := range pluginPermissionWords() {
		out[word] = plugin.PermissionDescription(word)
	}
	return out
}

// PluginGrants 一个插件的「声明 vs 已授权」对照。
func (s *pluginService) PluginGrants(ctx context.Context, pluginID string) (PluginGrants, error) {
	s.ensureGrantsReady(ctx)
	declared, unknown, declaredHosts, declaredReplaces, unknownReplaces, builtin, ok := s.declaredPluginGrants(ctx, pluginID)
	if !ok {
		return PluginGrants{}, ErrPluginNotFound
	}
	granted, grantedHosts, grantedReplaces, sources, err := s.grantRows(ctx, pluginID)
	if err != nil {
		return PluginGrants{}, err
	}
	consentRequired := false
	if !builtin && s.grants != nil {
		saved, err := s.grants.GetConsent(ctx, pluginID)
		if err != nil {
			return PluginGrants{}, err
		}
		consentRequired = !consentCovers(saved, declared, declaredHosts, declaredReplaces)
	}
	return PluginGrants{
		PluginID:            pluginID,
		Builtin:             builtin,
		Capabilities:        pluginPermissionWords(),
		Declared:            declared,
		Granted:             granted,
		HostsDeclared:       declaredHosts,
		HostsGranted:        grantedHosts,
		ReplacesDeclared:    declaredReplaces,
		ReplacesGranted:     grantedReplaces,
		UnknownReplaces:     unknownReplaces,
		ReplacesConflicts:   s.replacesConflicts(),
		Sources:             sources,
		Descriptions:        descriptionsByWord(),
		UnknownCapabilities: unknown,
		ConsentRequired:     consentRequired,
	}, nil
}

// replacesConflicts 全部插件声明的可替换设施：target → 声明它的插件 id（含本插件）。
// 同一目标被多个插件声明时，前端据此标「冲突 / 候选替代」；单个插件声明也照常下发，
// 便于面板说明「本插件将替换某核心设施」。
func (s *pluginService) replacesConflicts() map[string][]string {
	byTarget := map[string]map[string]bool{}
	add := func(pluginID string, raw []string) {
		for _, target := range plugin.NormalizeReplaces(raw) {
			if !plugin.IsValidReplaceTarget(target) {
				continue
			}
			if byTarget[target] == nil {
				byTarget[target] = map[string]bool{}
			}
			byTarget[target][pluginID] = true
		}
	}
	if s.host != nil {
		for _, manifest := range s.host.DeclaredManifests() {
			add(manifest.ID, manifest.Replaces)
		}
	}
	for _, meta := range s.registry.Plugins() {
		add(meta.ID, meta.Replaces)
	}
	out := make(map[string][]string, len(byTarget))
	for target, ids := range byTarget {
		list := make([]string, 0, len(ids))
		for id := range ids {
			list = append(list, id)
		}
		sort.Strings(list)
		out[target] = list
	}
	return out
}

// SetPluginGrants 把一个插件的授权同步成用户给的那一份（逐条开/关）。
// 只能授予 manifest 声明过的内容：请求里出现声明之外的能力词 / 域名 / 替换设施一律 400，绝不放大。
// 只有把当前声明的全部可授予项都授予了，才把当前声明记为「已确认」（同意快照）；
// 部分 / 空保存不写快照，不能用来绕过首次启用的权限确认。
// grantRevocationKeyPrefix 记录用户手工撤销的声明授权项（JSON 数组：kind\x00value）。
// 旧内置插件迁移重试时按此跳过：用户已经明确关掉的能力 / 域名 / 替换设施不得被迁移重新盖回。
const grantRevocationKeyPrefix = "plugin.grant_revocations."

func grantKey(kind, value string) string { return kind + "\x00" + value }

func (s *pluginService) loadGrantRevocations(ctx context.Context, pluginID string) map[string]bool {
	out := map[string]bool{}
	if s.settings == nil {
		return out
	}
	st, err := s.settings.Get(ctx, grantRevocationKeyPrefix+pluginID)
	if err != nil || st == nil || strings.TrimSpace(st.Value) == "" {
		return out
	}
	var keys []string
	if err := json.Unmarshal([]byte(st.Value), &keys); err != nil {
		return out
	}
	for _, k := range keys {
		out[k] = true
	}
	return out
}

// recordGrantRevocations 以用户本次保存的授权集合为准确认「声明了但被撤销」的项：
// 保存里没包含的声明项记入撤销标记；全部重新授予则清掉标记。只在 SetPluginGrants（用户显式保存）调用。
func (s *pluginService) recordGrantRevocations(ctx context.Context, pluginID string, declaredCaps, declaredHosts, declaredReplaces []string, rows []repository.PluginGrant) {
	if s.settings == nil {
		return
	}
	granted := make(map[string]bool, len(rows))
	for _, r := range rows {
		granted[grantKey(r.Kind, r.Value)] = true
	}
	revoked := make([]string, 0, len(declaredCaps)+len(declaredHosts)+len(declaredReplaces))
	add := func(kind, value string) {
		if key := grantKey(kind, value); !granted[key] {
			revoked = append(revoked, key)
		}
	}
	for _, v := range declaredCaps {
		add(repository.PluginGrantKindCapability, v)
	}
	for _, v := range declaredHosts {
		add(repository.PluginGrantKindHost, v)
	}
	for _, v := range declaredReplaces {
		add(repository.PluginGrantKindReplace, v)
	}
	key := grantRevocationKeyPrefix + pluginID
	if len(revoked) == 0 {
		if err := s.settings.Delete(ctx, key); err != nil {
			slog.Warn("plugin grants: 清理撤销标记失败", "plugin", pluginID, "err", err)
		}
		return
	}
	sort.Strings(revoked)
	body, _ := json.Marshal(revoked)
	if err := s.settings.Set(ctx, key, string(body)); err != nil {
		slog.Warn("plugin grants: 记录撤销标记失败", "plugin", pluginID, "err", err)
	}
}

func (s *pluginService) SetPluginGrants(ctx context.Context, pluginID string, capabilities, hosts, replaces []string, grantedBy string) (PluginGrants, error) {
	if s.grants == nil {
		return PluginGrants{}, ErrPluginHostOpsUnavailable
	}
	s.ensureGrantsReady(ctx)
	declared, unknown, declaredHosts, declaredReplaces, unknownReplaces, builtin, ok := s.declaredPluginGrants(ctx, pluginID)
	if !ok {
		return PluginGrants{}, ErrPluginNotFound
	}
	if builtin {
		return PluginGrants{}, fmt.Errorf("%w: 内置插件不做逐条授权", ErrInvalid)
	}
	declaredSet := make(map[string]bool, len(declared))
	for _, perm := range declared {
		declaredSet[perm] = true
	}
	declaredHostSet := make(map[string]bool, len(declaredHosts))
	for _, host := range declaredHosts {
		declaredHostSet[host] = true
	}
	declaredReplSet := make(map[string]bool, len(declaredReplaces))
	for _, repl := range declaredReplaces {
		declaredReplSet[repl] = true
	}
	// 声明里的未知能力词 / 未知替换词不允许授权（400）；它们只在面板上标「未知」。
	unknownSet := make(map[string]bool, len(unknown))
	for _, perm := range unknown {
		unknownSet[perm] = true
	}
	unknownReplSet := make(map[string]bool, len(unknownReplaces))
	for _, repl := range unknownReplaces {
		unknownReplSet[repl] = true
	}
	now := time.Now().UTC().Format(time.RFC3339)
	by := strings.TrimSpace(grantedBy)
	if by == "" {
		by = "user"
	}
	rows := make([]repository.PluginGrant, 0, len(capabilities)+len(hosts)+len(replaces))
	seen := make(map[string]bool, len(capabilities)+len(hosts)+len(replaces))
	for _, perm := range capabilities {
		perm = strings.TrimSpace(perm)
		if perm == "" {
			continue
		}
		if unknownSet[perm] {
			return PluginGrants{}, fmt.Errorf("%w: 未知能力词 %s", ErrInvalid, perm)
		}
		if !declaredSet[perm] {
			return PluginGrants{}, fmt.Errorf("%w: 能力 %s 不是该插件声明的内容", ErrInvalid, perm)
		}
		key := repository.PluginGrantKindCapability + ":" + perm
		if seen[key] {
			continue
		}
		seen[key] = true
		rows = append(rows, repository.PluginGrant{
			PluginID: pluginID, Kind: repository.PluginGrantKindCapability, Value: perm,
			Source: repository.PluginGrantSourceUser, GrantedAt: now, GrantedBy: by,
		})
	}
	for _, host := range hosts {
		host = strings.ToLower(strings.TrimSpace(host))
		if host == "" {
			continue
		}
		if !declaredHostSet[host] {
			return PluginGrants{}, fmt.Errorf("%w: 域名 %s 不是该插件声明的内容", ErrInvalid, host)
		}
		key := repository.PluginGrantKindHost + ":" + host
		if seen[key] {
			continue
		}
		seen[key] = true
		rows = append(rows, repository.PluginGrant{
			PluginID: pluginID, Kind: repository.PluginGrantKindHost, Value: host,
			Source: repository.PluginGrantSourceUser, GrantedAt: now, GrantedBy: by,
		})
	}
	for _, repl := range replaces {
		repl = strings.TrimSpace(repl)
		if repl == "" {
			continue
		}
		if unknownReplSet[repl] {
			return PluginGrants{}, fmt.Errorf("%w: 未知替换设施 %s", ErrInvalid, repl)
		}
		if !declaredReplSet[repl] {
			return PluginGrants{}, fmt.Errorf("%w: 替换设施 %s 不是该插件声明的内容", ErrInvalid, repl)
		}
		key := repository.PluginGrantKindReplace + ":" + repl
		if seen[key] {
			continue
		}
		seen[key] = true
		rows = append(rows, repository.PluginGrant{
			PluginID: pluginID, Kind: repository.PluginGrantKindReplace, Value: repl,
			Source: repository.PluginGrantSourceUser, GrantedAt: now, GrantedBy: by,
		})
	}
	// 只有把当前声明的全部能力词、域名与替换设施都授予了（点「允许」/ 逐项全开），才记为「已确认」。
	// 部分 / 空保存不写同意快照：首次安装时这样保存仍过不了启用门禁（确认后必须全开）；
	// 已确认过的插件之后在面板关掉单项，旧快照仍覆盖当前声明，停用再启用不重复弹。
	var consentSnapshot *string
	if allDeclaredGranted(declared, grantedValues(rows, repository.PluginGrantKindCapability),
		declaredHosts, grantedValues(rows, repository.PluginGrantKindHost),
		declaredReplaces, grantedValues(rows, repository.PluginGrantKindReplace)) {
		snap := consentSnapshotJSON(declared, declaredHosts, declaredReplaces)
		consentSnapshot = &snap
	}
	// 授权行与同意态在同一事务里落库：要么一起生效，要么一起回滚，不会出现授权已写、同意态没写。
	if err := s.grants.SyncWithConsent(ctx, pluginID, rows, consentSnapshot); err != nil {
		return PluginGrants{}, err
	}
	// 记录用户手工撤销的声明项：旧内置插件迁移重试时不得把它们重新授予。
	s.recordGrantRevocations(ctx, pluginID, declared, declaredHosts, declaredReplaces, rows)
	return s.PluginGrants(ctx, pluginID)
}

// ReconcileDeclaredGrants 新 manifest 落位后对账：裁剪掉新版已删除声明项对应的残留授权行，
// 同意快照同步裁掉已不存在的项；仍在声明内的授权行原样保留，不补授新声明项（市场更新不自动放权）。
// 只影响本插件，读不到声明 / 内置插件不动。
func (s *pluginService) ReconcileDeclaredGrants(ctx context.Context, pluginID string) error {
	if s.grants == nil {
		return nil
	}
	declared, _, declaredHosts, declaredReplaces, _, builtin, ok := s.declaredPluginGrants(ctx, pluginID)
	if !ok || builtin {
		return nil
	}
	existing, err := s.grants.List(ctx, pluginID)
	if err != nil {
		return err
	}
	keep := make(map[string]bool, len(declared)+len(declaredHosts)+len(declaredReplaces))
	for _, perm := range declared {
		keep[grantKey(repository.PluginGrantKindCapability, perm)] = true
	}
	for _, host := range declaredHosts {
		keep[grantKey(repository.PluginGrantKindHost, host)] = true
	}
	for _, repl := range declaredReplaces {
		keep[grantKey(repository.PluginGrantKindReplace, repl)] = true
	}
	trimmed := make([]repository.PluginGrant, 0, len(existing))
	for _, row := range existing {
		if keep[grantKey(row.Kind, row.Value)] {
			trimmed = append(trimmed, row)
		}
	}
	snap := trimmedConsentSnapshot(s.grants, ctx, pluginID, declared, declaredHosts, declaredReplaces)
	return s.grants.SyncWithConsent(ctx, pluginID, trimmed, snap)
}

// trimmedConsentSnapshot 把既有同意快照与新声明取交集：已从 manifest 删掉的项从快照里裁掉；
// 快照缺失 / 解析失败 / 无既有快照时返回 nil（保留原快照不动）。
func trimmedConsentSnapshot(repo repository.PluginGrantRepository, ctx context.Context, pluginID string, declaredCaps, declaredHosts, declaredReplaces []string) *string {
	if repo == nil {
		return nil
	}
	saved, err := repo.GetConsent(ctx, pluginID)
	if err != nil || strings.TrimSpace(saved) == "" {
		return nil
	}
	var snap pluginConsentSnapshot
	if json.Unmarshal([]byte(saved), &snap) != nil {
		return nil
	}
	intersect := func(old, declared []string) []string {
		keep := make(map[string]bool, len(declared))
		for _, d := range declared {
			keep[d] = true
		}
		out := make([]string, 0, len(old))
		for _, v := range old {
			if keep[strings.TrimSpace(v)] {
				out = append(out, v)
			}
		}
		return out
	}
	out := consentSnapshotJSON(intersect(snap.Capabilities, declaredCaps),
		intersect(snap.Hosts, declaredHosts), intersect(snap.Replaces, declaredReplaces))
	return &out
}

// allDeclaredGranted 这次保存是否覆盖了当前声明的全部可授予能力词、域名与替换设施。
func allDeclaredGranted(declaredCaps, grantedCaps, declaredHosts, grantedHosts, declaredReplaces, grantedReplaces []string) bool {
	capSet := make(map[string]bool, len(grantedCaps))
	for _, c := range grantedCaps {
		capSet[c] = true
	}
	for _, c := range declaredCaps {
		if !capSet[c] {
			return false
		}
	}
	hostSet := make(map[string]bool, len(grantedHosts))
	for _, h := range grantedHosts {
		hostSet[h] = true
	}
	for _, h := range declaredHosts {
		if !hostSet[h] {
			return false
		}
	}
	replSet := make(map[string]bool, len(grantedReplaces))
	for _, r := range grantedReplaces {
		replSet[r] = true
	}
	for _, r := range declaredReplaces {
		if !replSet[r] {
			return false
		}
	}
	return true
}

// grantedValues 从待写入的授权行里挑出某一 kind 的值（用于判断这次保存是否覆盖了全部声明）。
func grantedValues(rows []repository.PluginGrant, kind string) []string {
	out := make([]string, 0, len(rows))
	for _, row := range rows {
		if row.Kind == kind {
			out = append(out, row.Value)
		}
	}
	return out
}

// InvokeCapability 宿主按 key 派发一个插件主动注册的能力（K0 · F3）。
// 跨进程走 RPC 方法白名单（sdk/plugin/remote.go 的 capability 通道），对象不直传：载荷是 JSON。
//
// 两条轨，门禁互不影响：
//   - 内置词（含 entry.process / render.decorate 内部时机 key）：按既有权限词门禁，行为不变；
//   - 自定义命名空间 key（`<pluginId>.<name>`）：必须归属本插件命名空间、写进 manifest.provides 声明，
//     再与内置词同口径过声明 ∩ 授权门禁。
func (s *pluginService) InvokeCapability(ctx context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error) {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return plugin.CapabilityResult{}, ErrPluginNotFound
	}
	if !s.registry.Enabled(pluginID) {
		return plugin.CapabilityResult{}, ErrPluginDisabled
	}
	if !s.registry.HasCapability(pluginID, key) {
		return plugin.CapabilityResult{}, ErrPluginCapabilityUnknown
	}

	trimmed := strings.TrimSpace(key)
	switch {
	case plugin.IsBuiltinCapabilityKey(trimmed):
		required, known := capabilityPermission(trimmed)
		if !known {
			return plugin.CapabilityResult{}, ErrPluginCapabilityUnknown
		}
		if !meta.Builtin && s.grants != nil {
			if !permissionAllowed(s.effectivePermissions(ctx, meta), required) {
				return plugin.CapabilityResult{}, fmt.Errorf("%w: %s（需要 %s）", ErrPluginCapabilityNotGranted, key, required)
			}
		}
	case plugin.IsCustomCapabilityKey(trimmed):
		if !plugin.CustomCapabilityOwnedBy(meta.ID, trimmed) {
			// 挂在别人命名空间下的 key，本插件不认（跨命名空间拒绝）。
			return plugin.CapabilityResult{}, ErrPluginCapabilityUnknown
		}
		if !declaredInList(meta.Provides, trimmed) {
			return plugin.CapabilityResult{}, ErrPluginCapabilityUndeclared
		}
		if !meta.Builtin && s.grants != nil && !s.customCapabilityGranted(ctx, meta, trimmed) {
			return plugin.CapabilityResult{}, fmt.Errorf("%w: %s（需要自定义能力授权）", ErrPluginCapabilityNotGranted, key)
		}
	default:
		return plugin.CapabilityResult{}, ErrPluginCapabilityUnknown
	}

	result, err := s.registry.DispatchCapability(ctx, pluginID, key, payload)
	if err != nil {
		if errors.Is(err, plugin.ErrCapabilityUnknown) {
			return plugin.CapabilityResult{}, ErrPluginCapabilityUnknown
		}
		if errors.Is(err, plugin.ErrTransport) {
			return plugin.CapabilityResult{}, fmt.Errorf("%w: %s", ErrPluginUnreachable, err.Error())
		}
		return plugin.CapabilityResult{}, err
	}
	return result, nil
}

// customCapabilityGranted 自定义能力 key 是否已授权（读取授权仓储；调用方已保证非内置、仓储已接）。
func (s *pluginService) customCapabilityGranted(ctx context.Context, meta plugin.Meta, key string) bool {
	granted, _, _, _, err := s.grantRows(ctx, meta.ID)
	if err != nil {
		return false
	}
	return containsString(granted, key)
}

// declaredInList 列表里是否有裁空白后相等的项。
func declaredInList(list []string, want string) bool {
	for _, item := range list {
		if strings.TrimSpace(item) == want {
			return true
		}
	}
	return false
}

// AreaContributions 宿主渲染用的统一形状贡献（K0 · F1）+ 插件自带字典。
// 没授权所需能力的贡献不渲染（声明 ≠ 授权）；插件停用 ⇒ 一条都不在这里（零残留）。
func (s *pluginService) AreaContributions(ctx context.Context) PluginAreasResult {
	s.ensureGrantsReady(ctx)
	items := s.registry.AllAreaContributions()
	out := make([]plugin.AreaContribution, 0, len(items))
	// 一次聚合里每个插件只查一次授权仓储：effectivePermissions 每调一次就是一次 s.grants.List，
	// 逐条贡献各算一次（门禁一次 + 裁词一次）等于把同一个插件的授权读 N 遍。
	effectives := make(map[string]map[string]bool, len(items))
	for _, item := range items {
		meta, ok := s.registry.Meta(item.Plugin)
		if !ok {
			continue
		}
		if meta.Builtin {
			// 内置插件随二进制分发：贡献原样下发（注册表已归一化）。
			// 不能拿 builtin 的 effective 去裁：它只有词表里的词，声明了内部权限
			// （sdk/plugin/ui.go 的 PermissionSettings，故意不在词表里）的内置插件会被误裁掉，
			// 沙箱面板静默 permission denied。
			out = append(out, item)
			continue
		}
		effective, cached := effectives[meta.ID]
		if !cached {
			effective = s.effectivePermissions(ctx, meta)
			effectives[meta.ID] = effective
		}
		if s.grants != nil && !areaPermittedBy(effective, item) {
			continue
		}
		// 注入给前端的权限词必须是「声明 ∩ 已授权」的规范词（见 grantedPermissionWords）。
		item.Permissions = grantedPermissionWords(effective, item.Permissions)
		out = append(out, item)
	}
	return PluginAreasResult{
		Areas:        out,
		I18n:         s.registry.AllI18n(),
		Capabilities: pluginPermissionWords(),
	}
}

// areaPermitted 一个区域贡献所需的全部能力是否都已授权（入口 + 行内动作逐条算）。
// 能力词先裁空白再比（与 permissionsSatisfied 同一口径）：宿主归一化（sdk/plugin/area.go 的
// validateAreaContribution）认带空白的词合法，授权链路（declaredPluginGrants / SetPluginGrants /
// effectivePermissions）存的又全是裁过的词 —— 这里不裁的话，manifest 里写了 " theme.write "
// 的贡献会「授权页显示正常、用户勾了也永远不渲染」，且没有任何提示。
// 裁完是空串的词仍然按「没授权」处理（permissionAllowed 对空词返回 false），不放宽。
func (s *pluginService) areaPermitted(ctx context.Context, meta plugin.Meta, item plugin.AreaContribution) bool {
	return areaPermittedBy(s.effectivePermissions(ctx, meta), item)
}

// areaPermittedBy areaPermitted 的纯函数变体：按调用方已经算好的 effective 判
// （聚合接口按插件 id 缓存一次 effective，见 AreaContributions）。
func areaPermittedBy(effective map[string]bool, item plugin.AreaContribution) bool {
	for _, perm := range item.RequirePermissions {
		if !permissionAllowed(effective, strings.TrimSpace(perm)) {
			return false
		}
	}
	if item.Query != nil {
		for _, action := range item.Query.Actions {
			for _, perm := range action.RequirePermissions {
				if !permissionAllowed(effective, strings.TrimSpace(perm)) {
					return false
				}
			}
		}
	}
	return true
}

// authorizePluginNet 出网授权门（K0 · F2）：能力词 network + 逐域名授权，两道都要过。
// 没接授权仓储 / 内置插件 = 沿用 manifest 声明即放行。
func (s *pluginService) authorizePluginNet(ctx context.Context, pluginID, host, origin string) error {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return ErrPluginNotFound
	}
	if meta.Builtin || s.grants == nil {
		return nil
	}
	if !permissionAllowed(s.effectivePermissions(ctx, meta), plugin.PermissionNetwork) {
		return fmt.Errorf("%w: network", ErrPluginCapabilityNotGranted)
	}
	declared := []string(nil)
	if meta.Network != nil {
		declared = plugin.NormalizeHosts(meta.Network.Hosts)
	}
	// 逐域名授权：manifest 声明主机在 plugin_grants 授过；用户显式新增的 origin（迁移 82 表）
	// 本身就是用户在插件页点的放行，不再要求出现在 plugin_grants 的 host 行里。
	if s.hostGranted(ctx, pluginID, host, declared) || pluginNetOriginExactMatch(origin, s.listUserHostsForNet(ctx, pluginID)) {
		return nil
	}
	return fmt.Errorf("%w: %s", ErrPluginHostNotGranted, host)
}

// listUserHostsForNet 代抓服务读取用户显式放行主机；仓储未接或读失败返回 nil（fail-closed）。
func (s *pluginService) listUserHostsForNet(ctx context.Context, pluginID string) []string {
	if s.netHosts == nil {
		return nil
	}
	hosts, err := s.netHosts.List(ctx, pluginID)
	if err != nil {
		logger.Warn("plugin net user hosts read failed",
			"module", "service", "action", "net_user_hosts", "resource", "plugin",
			"result", "denied", "plugin_id", pluginID, "error", err)
		return nil
	}
	return hosts
}

// permissionGranted 判断某插件是否已授予某能力词（限速放宽分支探测用）。
// 内置插件 / 未接授权仓储沿用「声明即放行」。
func (s *pluginService) permissionGranted(ctx context.Context, pluginID, perm string) bool {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return false
	}
	if meta.Builtin || s.grants == nil {
		return plugin.DeclaresPermission(meta, perm)
	}
	return permissionAllowed(s.effectivePermissions(ctx, meta), perm)
}
