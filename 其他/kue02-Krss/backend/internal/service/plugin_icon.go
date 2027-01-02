package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"unicode/utf8"

	"github.com/kue02/krss/sdk/plugin"
)

// 插件图标：manifest.icon 支持两种来源——
//  1. 包内相对路径文件（如 "icon.svg"），宿主从插件目录读盘公开服务；
//  2. 外部 https 网址，宿主代理拉取并按 URL 内存缓存（不 302 把用户 IP 暴露给第三方）。
//
// 解析成的对外契约不变：Meta.Icon / API 响应继续给宿主图标地址 `/api/plugin-icons/<id>`。
// 图标文件不存在 / 路径非法 / 网址非法 / 没声明 icon 时，一律按空图标处理，由前端统一渲染默认图标。

const pluginIconMaxBytes int64 = 2 << 20 // 单张插件图标上限 2 MB

var errPluginIconNotFound = errors.New("plugin icon not found")

var pluginIconContentTypes = map[string]string{
	".svg":  "image/svg+xml",
	".png":  "image/png",
	".jpg":  "image/jpeg",
	".jpeg": "image/jpeg",
	".webp": "image/webp",
	".gif":  "image/gif",
	".ico":  "image/x-icon",
	".avif": "image/avif",
}

// 外部图标 URL 的 host 字符白名单：域名段或字面 IP。
var pluginIconHostPattern = regexp.MustCompile(`^[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$`)

// IconAsset 宿主对外提供的图标字节与 Content-Type（包内文件与外部网址共用同一返回形状）。
type IconAsset struct {
	Data        []byte
	ContentType string
}

// pluginIconURL 插件图标对外地址（公开只读，<img> 可直接加载；实现见 PluginHandler.GetPluginIcon）。
func pluginIconURL(pluginID string) string {
	return "/api/plugin-icons/" + pluginID
}

// pluginBadgeIconURL 通用订阅图标角标（manifest.badges[].icon）对外地址。
func pluginBadgeIconURL(pluginID, badgeID string) string {
	return "/api/plugin-icons/" + pluginID + "/badges/" + badgeID
}

const (
	maxPluginBadges                = 32
	maxPluginBadgeLabelRunes       = 64
	maxPluginBadgeDescriptionRunes = 280
	maxPluginBadgeRevisionRunes    = 128
)

// validatePluginBadges 校验 manifest.badges：id 必须合法且在插件内唯一；
// label（短标题，≤64 字）与 description（悬浮提示里的解释文字，≤280 字）都必须由插件作者提供，缺一/超限拒绝安装或加载。
func validatePluginBadges(badges []plugin.FeedBadgeSpec) error {
	if len(badges) > maxPluginBadges {
		return fmt.Errorf("badges 数量 %d 超过上限 %d", len(badges), maxPluginBadges)
	}
	seen := make(map[string]struct{}, len(badges))
	for i := range badges {
		id := strings.TrimSpace(badges[i].ID)
		if !plugin.IsFeedBadgeID(id) {
			return fmt.Errorf("badges[%d].id=%q 不合法（只允许字母数字 . _ -，且以字母数字开头）", i, badges[i].ID)
		}
		if _, dup := seen[id]; dup {
			return fmt.Errorf("badges id=%q 重复", id)
		}
		label := strings.TrimSpace(badges[i].Label)
		if label == "" {
			return fmt.Errorf("badges[%d] (id=%q) 缺少 label：插件徽标必须提供标题文字", i, id)
		}
		if utf8.RuneCountInString(label) > maxPluginBadgeLabelRunes {
			return fmt.Errorf("badges[%d] (id=%q) label 超过 %d 字", i, id, maxPluginBadgeLabelRunes)
		}
		description := strings.TrimSpace(badges[i].Description)
		if description == "" {
			return fmt.Errorf("badges[%d] (id=%q) 缺少 description：插件徽标必须提供一段解释文字", i, id)
		}
		if utf8.RuneCountInString(description) > maxPluginBadgeDescriptionRunes {
			return fmt.Errorf("badges[%d] (id=%q) description 超过 %d 字", i, id, maxPluginBadgeDescriptionRunes)
		}
		lifecycle := strings.TrimSpace(badges[i].Lifecycle)
		if lifecycle != "" && lifecycle != plugin.FeedBadgeLifecyclePersistent && lifecycle != plugin.FeedBadgeLifecycleOneshot {
			return fmt.Errorf("badges[%d] (id=%q) lifecycle=%q 不合法（只允许 persistent / oneshot）", i, id, badges[i].Lifecycle)
		}
		seen[id] = struct{}{}
	}
	return nil
}

// normalizePluginBadges 校验并规范化 manifest.badges：label/description 必填（去掉首尾空白）、
// icon 解析成宿主公开图标地址。图标文件缺失 / 路径非法时保留空 icon（前端回落插件自身图标），不视为 manifest 错误。
func normalizePluginBadges(pluginID, pluginDir string, badges []plugin.FeedBadgeSpec) ([]plugin.FeedBadgeSpec, error) {
	if len(badges) == 0 {
		return nil, nil
	}
	if err := validatePluginBadges(badges); err != nil {
		return nil, err
	}
	out := make([]plugin.FeedBadgeSpec, 0, len(badges))
	for _, badge := range badges {
		id := strings.TrimSpace(badge.ID)
		lifecycle := strings.TrimSpace(badge.Lifecycle)
		if lifecycle == "" {
			lifecycle = plugin.FeedBadgeLifecyclePersistent
		}
		item := plugin.FeedBadgeSpec{
			ID:          id,
			Label:       strings.TrimSpace(badge.Label),
			Description: strings.TrimSpace(badge.Description),
			Lifecycle:   lifecycle,
		}
		rawIcon := strings.TrimSpace(badge.Icon)
		if _, err := pluginIconAssetPath(pluginDir, rawIcon); err == nil {
			item.Icon = pluginBadgeIconURL(pluginID, id)
		}
		out = append(out, item)
	}
	return out, nil
}

// pluginIconAssetPath 把 manifest.icon 解析成插件目录内的图标文件路径。
// 只接受插件包内相对路径；越界 / 符号链接 / 非图片扩展名 / 文件不存在或超大一律视为没提供图标。
func pluginIconAssetPath(pluginDir, raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" || strings.Contains(raw, "://") {
		return "", errPluginIconNotFound
	}
	clean := filepath.Clean(filepath.FromSlash(strings.ReplaceAll(raw, "\\", "/")))
	if clean == "." || clean == ".." || filepath.IsAbs(clean) || strings.HasPrefix(clean, ".."+string(filepath.Separator)) {
		return "", errPluginIconNotFound
	}
	if _, ok := pluginIconContentTypes[strings.ToLower(filepath.Ext(clean))]; !ok {
		return "", errPluginIconNotFound
	}
	full := filepath.Join(pluginDir, clean)
	rel, err := filepath.Rel(pluginDir, full)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", errPluginIconNotFound
	}
	info, err := os.Lstat(full)
	if err != nil || info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > pluginIconMaxBytes {
		return "", errPluginIconNotFound
	}
	return full, nil
}

// pluginIconExternalURL 判定 manifest.icon 是否为合法外部 https 图标网址；
// 合法时返回归一化后的 URL，否则返回 ok=false。
// 仅 https；拒绝 http/data/file/javascript 等其它 scheme；拒绝 userinfo、空白、超长与非法 host。
// 私网 / 回环 / 链路本地地址不在此处判定，由拉取阶段的 SSRF 守卫逐跳复核（见 plugin_icon_remote.go）。
func pluginIconExternalURL(raw string) (string, bool) {
	raw = strings.TrimSpace(raw)
	if raw == "" || len(raw) > 2048 || strings.ContainsAny(raw, " \t\r\n") {
		return "", false
	}
	u, err := url.Parse(raw)
	if err != nil {
		return "", false
	}
	if u.Scheme != "https" {
		return "", false
	}
	if u.User != nil {
		return "", false
	}
	host := strings.ToLower(u.Hostname())
	if host == "" || !pluginIconHostPattern.MatchString(host) {
		return "", false
	}
	return u.String(), true
}

// IconSource 取插件图标的来源：包内文件路径（localPath）或外部 https 地址（externalURL）；
// 都非法 / 插件不存在时返回 errPluginIconNotFound。二者恰有一个非空。
func (h *PluginHost) IconSource(id string) (localPath, externalURL string, err error) {
	id = strings.TrimSpace(id)
	if h == nil || id == "" || !pluginPackageIDPattern.MatchString(id) {
		return "", "", errPluginIconNotFound
	}
	h.mu.Lock()
	raw, readErr := os.ReadFile(filepath.Join(h.dir, id, pluginManifestFile))
	h.mu.Unlock()
	if readErr != nil {
		return "", "", errPluginIconNotFound
	}
	var manifest pluginManifest
	if json.Unmarshal(raw, &manifest) != nil {
		return "", "", errPluginIconNotFound
	}
	rawIcon := strings.TrimSpace(manifest.Icon)
	if ext, ok := pluginIconExternalURL(rawIcon); ok {
		return "", ext, nil
	}
	path, perr := pluginIconAssetPath(filepath.Join(h.dir, id), rawIcon)
	return path, "", perr
}

// IconFile 取外部插件包内图标文件路径；外部网址图标 / 没声明 / 非法时返回 errPluginIconNotFound。
// 保留给旧调用方（上传安装链路）取包内文件路径；对外图标字节统一走 PluginIconAsset。
func (h *PluginHost) IconFile(id string) (string, error) {
	localPath, _, err := h.IconSource(id)
	return localPath, err
}

// PluginIconFile 插件服务侧取包内图标文件路径的入口（handler 走可选接口，不扩 PluginService 总接口）。
func (s *pluginService) PluginIconFile(id string) (string, error) {
	if s == nil || s.host == nil {
		return "", errPluginIconNotFound
	}
	return s.host.IconFile(id)
}

// PluginIconAsset 取插件图标字节：包内文件直接读盘；外部 https 图标走宿主代理缓存。
// 没声明 / 非法 / 拉取失败返回 errPluginIconNotFound，handler 回 404，前端回落默认图标。
func (s *pluginService) PluginIconAsset(ctx context.Context, id string) (IconAsset, error) {
	if s == nil || s.host == nil {
		return IconAsset{}, errPluginIconNotFound
	}
	localPath, external, err := s.host.IconSource(id)
	if err != nil {
		return IconAsset{}, err
	}
	if external != "" {
		return s.FetchRemotePluginIcon(ctx, external)
	}
	info, statErr := os.Lstat(localPath)
	if statErr != nil || info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() ||
		info.Size() <= 0 || info.Size() > pluginIconMaxBytes {
		return IconAsset{}, errPluginIconNotFound
	}
	data, err := os.ReadFile(localPath)
	if err != nil {
		return IconAsset{}, errPluginIconNotFound
	}
	contentType, ok := pluginIconContentTypes[strings.ToLower(filepath.Ext(localPath))]
	if !ok {
		return IconAsset{}, errPluginIconNotFound
	}
	return IconAsset{Data: data, ContentType: contentType}, nil
}

// BadgeIconFile 取外部插件包内某枚通用角标声明的图标文件路径；没声明、文件缺失或非法时返回 errPluginIconNotFound。
func (h *PluginHost) BadgeIconFile(id, badgeID string) (string, error) {
	id = strings.TrimSpace(id)
	badgeID = strings.TrimSpace(badgeID)
	if h == nil || id == "" || badgeID == "" || !pluginPackageIDPattern.MatchString(id) || !plugin.IsFeedBadgeID(badgeID) {
		return "", errPluginIconNotFound
	}
	dir := filepath.Join(h.dir, id)
	h.mu.Lock()
	raw, err := os.ReadFile(filepath.Join(dir, pluginManifestFile))
	h.mu.Unlock()
	if err != nil {
		return "", errPluginIconNotFound
	}
	var manifest pluginManifest
	if err := json.Unmarshal(raw, &manifest); err != nil {
		return "", errPluginIconNotFound
	}
	for _, badge := range manifest.Badges {
		if strings.TrimSpace(badge.ID) != badgeID {
			continue
		}
		return pluginIconAssetPath(dir, badge.Icon)
	}
	return "", errPluginIconNotFound
}

// PluginBadgeIconFile 插件服务侧取某枚角标图标文件的入口（handler 走可选接口）。
func (s *pluginService) PluginBadgeIconFile(id, badgeID string) (string, error) {
	if s == nil || s.host == nil {
		return "", errPluginIconNotFound
	}
	return s.host.BadgeIconFile(id, badgeID)
}

// AssetFile 取已安装插件包内任意一个图标资产文件（area / modal / 动作等贡献引用的包内相对路径）。
// 复用 pluginIconAssetPath 同一套校验：插件 id 合法、相对路径、拒绝 `..` / 绝对路径 / 反斜杠逃逸、
// 拒绝 symlink、只允许图片扩展名、1B..2MB；任何失败统一返回 errPluginIconNotFound，不泄漏路径。
func (h *PluginHost) AssetFile(id, relPath string) (string, error) {
	id = strings.TrimSpace(id)
	relPath = strings.TrimSpace(relPath)
	if h == nil || id == "" || relPath == "" || !pluginPackageIDPattern.MatchString(id) {
		return "", errPluginIconNotFound
	}
	return pluginIconAssetPath(filepath.Join(h.dir, id), relPath)
}

// PluginIconAssetFile 插件服务侧取包内图标资产文件的入口（handler 走可选接口）。
func (s *pluginService) PluginIconAssetFile(id, relPath string) (string, error) {
	if s == nil || s.host == nil {
		return "", errPluginIconNotFound
	}
	return s.host.AssetFile(id, relPath)
}
