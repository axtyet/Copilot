package textutil

import (
	"bytes"
	"strings"

	"golang.org/x/net/html"
)

// SanitizeHTML 把插件渲染出的原站 HTML 清洗成可安全同源托管的静态文档：
// 去掉脚本 / 内嵌框架 / 表单 / 事件属性 / 危险 URL 协议，只保留文章展示所需标签与属性。
// 这是「插件产物不可信」的兜底：即便插件被攻陷或原站注入，返回给宿主 iframe 的 HTML
// 也不能在 Krss 源上执行脚本或读取宿主凭据。
func SanitizeHTML(input string) string {
	doc, err := html.Parse(strings.NewReader(input))
	if err != nil {
		return ""
	}
	sanitizeNode(doc)
	var buf bytes.Buffer
	if err := html.Render(&buf, doc); err != nil {
		return ""
	}
	return buf.String()
}

var sanitizeDropTags = map[string]bool{
	"script": true, "noscript": true, "iframe": true, "frame": true, "frameset": true,
	"object": true, "embed": true, "applet": true, "param": true,
	"form": true, "input": true, "button": true, "select": true, "option": true,
	"optgroup": true, "textarea": true, "datalist": true, "output": true,
	"link": true, "meta": true, "base": true, "template": true,
	"svg": true, "math": true, "canvas": true,
	"noembed": true, "noframes": true, "plaintext": true, "xmp": true, "listing": true,
}

var sanitizeAllowedTags = map[string]bool{
	"html": true, "head": true, "body": true, "title": true, "style": true,
	"article": true, "section": true, "div": true, "span": true, "p": true,
	"a": true, "img": true, "h1": true, "h2": true, "h3": true, "h4": true, "h5": true, "h6": true,
	"ul": true, "ol": true, "li": true, "dl": true, "dt": true, "dd": true,
	"blockquote": true, "q": true, "pre": true, "code": true, "figure": true, "figcaption": true,
	"table": true, "thead": true, "tbody": true, "tfoot": true, "tr": true, "td": true, "th": true, "caption": true,
	"br": true, "hr": true, "strong": true, "em": true, "b": true, "i": true, "u": true, "s": true,
	"del": true, "ins": true, "sub": true, "sup": true, "small": true, "mark": true,
	"video": true, "audio": true, "source": true, "track": true, "picture": true,
	"details": true, "summary": true, "time": true,
}

var sanitizeGlobalAttrs = map[string]bool{
	"class": true, "id": true, "title": true, "style": true, "lang": true, "dir": true,
}

var sanitizeTagAttrs = map[string]map[string]bool{
	"a":          {"href": true, "target": true, "rel": true},
	"img":        {"src": true, "alt": true, "width": true, "height": true, "loading": true, "decoding": true},
	"video":      {"src": true, "poster": true, "width": true, "height": true, "controls": true, "muted": true, "loop": true, "playsinline": true, "preload": true},
	"audio":      {"src": true, "controls": true, "muted": true, "loop": true, "preload": true},
	"source":     {"src": true, "type": true, "media": true},
	"track":      {"src": true, "kind": true, "srclang": true, "label": true},
	"td":         {"colspan": true, "rowspan": true, "align": true, "valign": true, "width": true, "height": true},
	"th":         {"colspan": true, "rowspan": true, "align": true, "valign": true, "width": true, "height": true},
	"table":      {"border": true, "cellpadding": true, "cellspacing": true, "width": true},
	"ol":         {"start": true, "type": true},
	"li":         {"value": true},
	"blockquote": {"cite": true},
	"q":          {"cite": true},
	"time":       {"datetime": true},
}

func sanitizeNode(n *html.Node) {
	for c := n.FirstChild; c != nil; {
		next := c.NextSibling
		switch c.Type {
		case html.CommentNode:
			n.RemoveChild(c)
		case html.ElementNode:
			tag := strings.ToLower(c.Data)
			if sanitizeDropTags[tag] {
				n.RemoveChild(c)
			} else if !sanitizeAllowedTags[tag] {
				// 未知标签只脱壳，保留可读文本与安全子节点。
				for c.FirstChild != nil {
					child := c.FirstChild
					c.RemoveChild(child)
					n.InsertBefore(child, c)
				}
				n.RemoveChild(c)
			} else {
				if tag == "style" && !safeStyleSheet(nodeText(c)) {
					n.RemoveChild(c)
				} else {
					sanitizeAttrs(c, tag)
					sanitizeNode(c)
				}
			}
		case html.DoctypeNode:
			n.RemoveChild(c)
		default:
			sanitizeNode(c)
		}
		c = next
	}
}

func sanitizeAttrs(n *html.Node, tag string) {
	allowed := sanitizeTagAttrs[tag]
	kept := n.Attr[:0]
	for _, a := range n.Attr {
		name := strings.ToLower(a.Key)
		if strings.HasPrefix(name, "on") || name == "srcdoc" || name == "formaction" || name == "xlink:href" {
			continue
		}
		if !sanitizeGlobalAttrs[name] && (allowed == nil || !allowed[name]) {
			continue
		}
		switch name {
		case "style":
			if !safeStyleSheet(a.Val) {
				continue
			}
		case "href":
			if !safeURL(a.Val, true) {
				continue
			}
		case "src", "poster", "cite":
			if !safeURL(a.Val, false) {
				continue
			}
		}
		a.Key = name
		kept = append(kept, a)
	}
	n.Attr = kept
	if tag == "a" {
		hasHref := false
		for i := range n.Attr {
			if n.Attr[i].Key == "href" {
				hasHref = true
			}
		}
		if hasHref {
			n.Attr = setAttr(n.Attr, "rel", "noopener noreferrer")
		} else {
			n.Attr = removeAttr(n.Attr, "target")
		}
	}
}

func setAttr(attrs []html.Attribute, key, val string) []html.Attribute {
	for i := range attrs {
		if attrs[i].Key == key {
			attrs[i].Val = val
			return attrs
		}
	}
	return append(attrs, html.Attribute{Key: key, Val: val})
}

func removeAttr(attrs []html.Attribute, key string) []html.Attribute {
	out := attrs[:0]
	for _, a := range attrs {
		if a.Key != key {
			out = append(out, a)
		}
	}
	return out
}

func nodeText(n *html.Node) string {
	var b strings.Builder
	var walk func(*html.Node)
	walk = func(x *html.Node) {
		if x.Type == html.TextNode {
			b.WriteString(x.Data)
		}
		for c := x.FirstChild; c != nil; c = c.NextSibling {
			walk(c)
		}
	}
	walk(n)
	return b.String()
}

// safeURL 只允许 http/https/mailto(链接)/站内相对地址；图片媒体额外允许位图 data URL。
// 通过剥离控制字符与空白后再判前缀，挡住 "java\tscript:" 之类的协议混淆。
func safeURL(raw string, allowMailto bool) bool {
	s := strings.TrimSpace(raw)
	if s == "" {
		return false
	}
	compact := strings.Map(func(r rune) rune {
		if r <= 0x20 || r == 0x7f {
			return -1
		}
		return r
	}, strings.ToLower(s))
	if strings.HasPrefix(compact, "javascript:") || strings.HasPrefix(compact, "vbscript:") ||
		strings.HasPrefix(compact, "data:text/html") || strings.HasPrefix(compact, "file:") ||
		strings.HasPrefix(compact, "blob:") {
		return false
	}
	if strings.HasPrefix(compact, "http://") || strings.HasPrefix(compact, "https://") ||
		strings.HasPrefix(compact, "//") {
		return true
	}
	if allowMailto && strings.HasPrefix(compact, "mailto:") {
		return true
	}
	if strings.HasPrefix(compact, "data:image/") {
		return !strings.Contains(compact, "svg")
	}
	// 相对地址：不含协议分隔符（冒号出现在路径前）即放行。
	if idx := strings.IndexAny(compact, ":/?#"); idx == -1 || compact[idx] != ':' {
		return true
	}
	return false
}

func safeStyleSheet(css string) bool {
	// 先剥 CSS 注释（behav/**/ior 这类注释拆分在解析时等价于 behavior，必须先合并再判）。
	for {
		start := strings.Index(css, "/*")
		if start < 0 {
			break
		}
		end := strings.Index(css[start+2:], "*/")
		if end < 0 {
			css = css[:start]
			break
		}
		css = css[:start] + css[start+2+end+2:]
	}
	lower := strings.ToLower(strings.Map(func(r rune) rune {
		if r <= 0x20 || r == 0x7f {
			return -1
		}
		return r
	}, css))
	for _, bad := range []string{"javascript:", "vbscript:", "expression(", "-moz-binding", "behavior:", "@import", "data:text/html"} {
		if strings.Contains(lower, bad) {
			return false
		}
	}
	return true
}
