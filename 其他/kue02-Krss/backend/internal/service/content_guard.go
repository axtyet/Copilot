package service

import (
	"strings"
	"unicode/utf8"
)

// 统一的「错误页 / 空正文」守卫：Jev 质量打分、阅读判定、受控标签都先过这一处，
// 避免给 404 / 验证码 / 空壳页面打质量分或生成标签（Karakeep / Readwise 借鉴）。
var contentErrorMarkers = []string{
	"404 not found", "page not found", "access denied", "403 forbidden",
	"502 bad gateway", "503 service unavailable", "just a moment...",
	"enable javascript", "checking your browser", "captcha", "verify you are human",
	"验证码", "页面不存在", "内容不存在", "访问受限", "请登录后查看", "登录后查看全文",
}

var errorPageTitles = map[string]bool{
	"404": true, "404 not found": true, "page not found": true,
	"access denied": true, "403 forbidden": true, "just a moment...": true,
	"错误": true, "页面不存在": true, "内容不存在": true, "访问受限": true,
}

// IsErrorOrEmptyContent 判断条目是否应先跳过 AI 处理：
//   - 去标签后正文为空；
//   - 正文很短（<120 字）且含错误/验证码/登录拦截标记；
//   - 标题本身就是错误页标题且正文 <500 字（避免误伤正常讨论 404 的长文）。
func IsErrorOrEmptyContent(title, content string) bool {
	text := strings.TrimSpace(htmlToPlain(content))
	runes := utf8.RuneCountInString(text)
	if runes == 0 {
		return true
	}
	titleTrim := strings.TrimSpace(title)
	titleLower := strings.ToLower(titleTrim)
	if errorPageTitles[titleLower] && runes < 500 {
		return true
	}
	if runes < 120 {
		lower := strings.ToLower(titleTrim + " " + text)
		for _, marker := range contentErrorMarkers {
			if strings.Contains(lower, marker) {
				return true
			}
		}
	}
	return false
}
