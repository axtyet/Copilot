// Package textutil 提供从 HTML 抽取纯文本、以及拼装条目检索字段的工具。
//
// 搜索增强（Issue #10）把「标题 / 正文 / 阅读全文 / 作者 / 链接」压成一份纯文本
// search_text 落库，检索时只 LIKE 这一列。这样被 <br/> 和标签切开的连续句子
// （正文里很常见：`具体方法如下：<br/><br/>1，先…`）也能被整句搜到。
package textutil

import (
	"strings"

	"golang.org/x/net/html"
)

// blockTags 是「边界应补空格」的块级标签。
// 只在块级边界补空格，行内标签（span/b/a/strong/br…）直接拼接，避免把「今<strong>天</strong>」
// 拆成「今 天」，也让被 <br/> 切开的连续句子（`具体方法如下：<br/>1`）能整句搜到。
var blockTags = map[string]bool{
	"address": true, "article": true, "aside": true, "blockquote": true,
	"dd": true, "div": true, "dl": true, "dt": true,
	"fieldset": true, "figcaption": true, "figure": true, "footer": true,
	"form": true, "h1": true, "h2": true, "h3": true, "h4": true, "h5": true,
	"h6": true, "header": true, "hr": true, "li": true, "main": true,
	"nav": true, "ol": true, "p": true, "pre": true, "section": true,
	"table": true, "tbody": true, "td": true, "tfoot": true, "th": true,
	"thead": true, "tr": true, "ul": true,
}

// skipContentTags 的内容整体丢弃（脚本、样式、模板都不算正文）。
var skipContentTags = map[string]bool{
	"script": true, "style": true, "template": true, "noscript": true,
}

// PlainText 用 HTML Tokenizer 把一段 HTML 抽成可检索的纯文本。
//
// 规则：
//   - 用 html.Tokenizer 逐 token 抽取文本，不做完整 DOM 解析（对坏 HTML 也不 panic）；
//   - 实体用 html.UnescapeString 还原（&amp; → &）；
//   - 跳过 script/style 等标签的内容；
//   - 块级标签边界补空格，行内标签直接拼接；
//   - 最后把连续空白压成单空格并 TrimSpace。
func PlainText(input string) string {
	if input == "" {
		return ""
	}

	tokenizer := html.NewTokenizer(strings.NewReader(input))
	var b strings.Builder
	// skipDepth > 0 表示当前处在 script/style 等内容整体跳过的标签内。
	skipDepth := 0

	for {
		tt := tokenizer.Next()
		switch tt {
		case html.ErrorToken:
			// io.EOF 或解析错误：直接把已收集的内容规整后返回，坏 HTML 不 panic。
			return normalizeSpace(html.UnescapeString(b.String()))
		case html.TextToken:
			if skipDepth > 0 {
				continue
			}
			// Text() 返回当前文本 token（对 script/style 是原始内容，但已被 skipDepth 挡住）。
			b.Write(tokenizer.Text())
		case html.StartTagToken, html.SelfClosingTagToken:
			name, _ := tokenizer.TagName()
			if skipContentTags[string(name)] {
				// 只有开始标签才需要进入跳过态；自闭和的 script/style 无内容。
				if tt == html.StartTagToken {
					skipDepth++
				}
				continue
			}
			if skipDepth > 0 {
				continue
			}
			if blockTags[string(name)] {
				b.WriteByte(' ')
			}
		case html.EndTagToken:
			name, _ := tokenizer.TagName()
			if skipContentTags[string(name)] {
				if skipDepth > 0 {
					skipDepth--
				}
				continue
			}
			if skipDepth > 0 {
				continue
			}
			if blockTags[string(name)] {
				b.WriteByte(' ')
			}
		}
	}
}

// BuildSearchText 把条目的各语料字段拼成 search_text（各段用 "\n" 连接，空段跳过）。
//
// title/content/readableContent 可能带 HTML，先走 PlainText；author/url 是纯文本，直接 TrimSpace。
func BuildSearchText(title, content, readableContent, author, url string) string {
	parts := []string{
		PlainText(title),
		PlainText(content),
		PlainText(readableContent),
		strings.TrimSpace(author),
		strings.TrimSpace(url),
	}

	nonEmpty := make([]string, 0, len(parts))
	for _, p := range parts {
		if p != "" {
			nonEmpty = append(nonEmpty, p)
		}
	}
	return strings.Join(nonEmpty, "\n")
}

// normalizeSpace 把连续空白（空格/换行/制表符等）压成单空格并去掉首尾空白。
func normalizeSpace(s string) string {
	return strings.Join(strings.Fields(s), " ")
}
