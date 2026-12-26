package urlutil

import (
	"html"
	"net/url"
	"path"
	"regexp"
	"strings"
)

// entryImageTagPattern 匹配正文 HTML 里的 <img> 标签正文（属性串），属性由 tagAttrPattern 顺序解析。
var entryImageTagPattern = regexp.MustCompile(`(?is)<img\b([^>]*)>`)

// tagAttrPattern 顺序解析标签属性名 + 值（双引号 / 单引号 / 无引号），
// 先把引号内的值整体吃掉，避免 class="x src=..." 这类属性值文本被误当成 src 属性。
var tagAttrPattern = regexp.MustCompile("(?is)([a-z_:][-a-z0-9_:.]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'=<>`]+))")

// imageSourceAttrNames 是 <img> 上图片地址属性的优先级：src 优先，
// 仅当 src 缺失/为空/非法时才回退到同标签的 data-src、data-lazy-src（懒加载常见写法）。
var imageSourceAttrNames = []string{"src", "data-src", "data-lazy-src"}

// nonImageMediaExts 是明确不属于图片的媒体扩展名（视频/音频/播放列表等），命中即跳过，
// 避免把正文里的视频封面 <img>… 对应的媒体地址误收进缩略图（路径无扩展名的 CDN 地址不在此列）。
var nonImageMediaExts = map[string]struct{}{
	".mp4": {}, ".m4v": {}, ".m4s": {}, ".webm": {}, ".mov": {}, ".mkv": {}, ".ogv": {}, ".avi": {}, ".ts": {}, ".m3u8": {}, ".mpd": {},
	".mp3": {}, ".m4a": {}, ".aac": {}, ".ogg": {}, ".oga": {}, ".opus": {}, ".wav": {}, ".flac": {}, ".weba": {}, ".mka": {},
}

// StripFragment removes URL fragments while keeping scheme/host/path/query.
func StripFragment(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}

	parsed, err := url.Parse(trimmed)
	if err == nil {
		parsed.Fragment = ""
		return parsed.String()
	}

	if idx := strings.Index(trimmed, "#"); idx >= 0 {
		return trimmed[:idx]
	}
	return trimmed
}

// ExtractFirstImageHTML 从正文 HTML 里提取第一张有效图片地址，规范化后返回；取不到返回空串。
// baseURL 是条目链接，用于解析相对路径（可为空）。按 HTML 中 <img> 出现顺序逐个尝试；
// 同一标签内先看 src，src 缺失/为空/非法时再兜底到 data-src、data-lazy-src。
func ExtractFirstImageHTML(raw, baseURL string) string {
	for _, tag := range entryImageTagPattern.FindAllStringSubmatch(raw, -1) {
		if len(tag) < 2 {
			continue
		}
		attrs := make(map[string]string, 4)
		for _, match := range tagAttrPattern.FindAllStringSubmatch(tag[1], -1) {
			name := strings.ToLower(match[1])
			if _, exists := attrs[name]; exists {
				continue
			}
			value := match[2]
			if value == "" {
				value = match[3]
			}
			if value == "" {
				value = match[4]
			}
			attrs[name] = value
		}
		for _, name := range imageSourceAttrNames {
			value, ok := attrs[name]
			if !ok {
				continue
			}
			if img := NormalizeImageURL(value, baseURL); img != "" {
				return img
			}
		}
	}
	return ""
}

// NormalizeImageURL 规范化图片地址：HTML 实体解码、协议相对 //→https:、http://→https://、
// 相对路径（含无前导 / 的 cover.jpg、../a.png）按 baseURL 解析；非法地址（空、data:/javascript: 等、
// 非 http(s) 协议、非图片媒体扩展名）返回空串。
func NormalizeImageURL(raw, baseURL string) string {
	raw = strings.TrimSpace(html.UnescapeString(strings.TrimSpace(raw)))
	if raw == "" {
		return ""
	}
	lower := strings.ToLower(raw)
	if strings.HasPrefix(lower, "data:") || strings.HasPrefix(lower, "javascript:") || strings.HasPrefix(lower, "mailto:") {
		return ""
	}

	switch {
	case strings.HasPrefix(raw, "//"):
		raw = "https:" + raw
	case strings.HasPrefix(lower, "https://"):
		// scheme 大小写归一
		raw = "https://" + raw[len("https://"):]
	case strings.HasPrefix(lower, "http://"):
		raw = "https://" + raw[len("http://"):]
	}

	if !strings.HasPrefix(strings.ToLower(raw), "https://") {
		// 其余按相对地址用条目链接解析；#锚点 / ?查询不是图片地址，直接跳过，
		// 其它协议（ftp:、自定义 scheme 等）会在下面的 scheme 校验被拒。
		if strings.HasPrefix(raw, "#") || strings.HasPrefix(raw, "?") || baseURL == "" {
			return ""
		}
		base, err := url.Parse(strings.TrimSpace(baseURL))
		if err != nil || base.Host == "" {
			return ""
		}
		rel, err := base.Parse(raw)
		if err != nil {
			return ""
		}
		raw = rel.String()
	}

	parsed, err := url.Parse(raw)
	if err != nil || parsed.Host == "" {
		return ""
	}
	if parsed.Scheme == "http" {
		parsed.Scheme = "https"
	}
	if parsed.Scheme != "https" {
		return ""
	}
	if _, ok := nonImageMediaExts[path.Ext(strings.ToLower(parsed.Path))]; ok {
		return ""
	}
	return parsed.String()
}
