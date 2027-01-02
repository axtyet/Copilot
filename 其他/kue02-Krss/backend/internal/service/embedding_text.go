package service

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/textutil"
)

// 语义检索（issue #23）的「条目 → 嵌入文本」构造与内容哈希。
//
// 文本组成：标题 + 摘要（有 AI 摘要时）+ 正文（优先阅读模式正文，没有就用 feed 正文）纯文本。
// 超长按「头 + 中 + 尾」等分采样到 maxRunes（默认 3000）：避免只截头丢掉结论段
// （借鉴 Horizon 的 head-middle-tail 采样）。空正文只嵌入标题。
//
// 内容哈希 = sha256(嵌入文本)：标题 / 摘要 / 正文变化（刷新更新、抓全文成功、生成摘要）后哈希变化才重算。

// DefaultEmbeddingTextChars 默认单条嵌入文本的最大 rune 数。
// 3000 runes 约 1–2k tokens，足够标题 + 摘要 + 正文要点，远低于主流 embedding 模型 8k 上限。
const DefaultEmbeddingTextChars = 3000

// BuildEmbeddingText 把条目拼成用于向量化的纯文本（无摘要版本，保留给既有调用与测试）。
func BuildEmbeddingText(entry model.Entry, maxRunes int) string {
	return BuildEmbeddingTextWithSummary(entry, "", maxRunes)
}

// BuildEmbeddingTextWithSummary 把条目（标题 + AI 摘要 + 正文）拼成用于向量化的纯文本。
func BuildEmbeddingTextWithSummary(entry model.Entry, summary string, maxRunes int) string {
	if maxRunes <= 0 {
		maxRunes = DefaultEmbeddingTextChars
	}
	title := normalizeEmbeddingText(textutil.PlainText(derefEmbeddingString(entry.Title)))

	body := ""
	if entry.ReadableContent != nil {
		body = normalizeEmbeddingText(textutil.PlainText(*entry.ReadableContent))
	}
	if body == "" && entry.Content != nil {
		body = normalizeEmbeddingText(textutil.PlainText(*entry.Content))
	}
	// 阅读模式正文有时只是全文的一小段摘录：feed 正文更长时优先用更长的那个，
	// 让「头中尾」采样拿到完整行文结构。
	if entry.Content != nil {
		raw := normalizeEmbeddingText(textutil.PlainText(*entry.Content))
		if len([]rune(raw)) > len([]rune(body)) {
			body = raw
		}
	}

	summary = normalizeEmbeddingText(textutil.PlainText(summary))
	if summary != "" {
		if body != "" {
			body = summary + "\n" + body
		} else {
			body = summary
		}
	}
	if title == "" && body == "" {
		return ""
	}
	if body == "" {
		return truncateEmbeddingRunes(title, maxRunes)
	}
	if title != "" {
		maxBody := maxRunes - len([]rune(title)) - 1
		if maxBody < 120 {
			// 标题异常长时至少给正文留 120 runes，标题自身也按预算截断。
			title = truncateEmbeddingRunes(title, max(maxRunes/3, 1))
			maxBody = max(maxRunes-len([]rune(title))-1, 1)
		}
		return title + "\n" + sampleHeadMiddleTail(body, maxBody)
	}
	return sampleHeadMiddleTail(body, maxRunes)
}

// normalizeEmbeddingText 清洗控制字符（设计 §8）：C0/C1 控制符与孤立代理对（Go 解码为 U+FFFD）
// 一律换成空格，保留换行与制表；孤立代理对解码出的 U+FFFD 也清掉，避免脏文本干扰向量。
func normalizeEmbeddingText(raw string) string {
	var b strings.Builder
	b.Grow(len(raw))
	for _, r := range raw {
		switch {
		case r == '\n' || r == '\t':
			b.WriteRune(r)
		case r == '\r':
			// 统一换行，避免 \r\n 产生重复空行
		case r < 0x20 || (r >= 0x7f && r <= 0x9f) || r == '\uFFFD':
			b.WriteByte(' ')
		default:
			b.WriteRune(r)
		}
	}
	return strings.TrimSpace(b.String())
}

// hashEmbeddingText sha256(嵌入文本) 十六进制串。
func hashEmbeddingText(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:])
}

// sampleHeadMiddleTail 文本超过 maxRunes 时按 头 / 中 / 尾 三等分采样，用省略号连接；
// 未超过时原样返回。
func sampleHeadMiddleTail(text string, maxRunes int) string {
	runes := []rune(text)
	if maxRunes <= 0 {
		return ""
	}
	if len(runes) <= maxRunes {
		return text
	}
	if maxRunes < 30 {
		return string(runes[:maxRunes])
	}
	const marker = " … "
	markerLen := len([]rune(marker)) * 2
	budget := maxRunes - markerLen
	if budget < 12 {
		return string(runes[:maxRunes])
	}
	head := budget / 2
	tail := budget - head
	// 中段在样本较小时取消，避免三截都只剩几个字。
	middle := 0
	if budget >= 120 {
		head = budget / 3
		tail = budget / 3
		middle = budget - head - tail
	}
	midStart := len(runes)/2 - middle/2
	parts := make([]string, 0, 3)
	parts = append(parts, string(runes[:head]))
	if middle > 0 {
		parts = append(parts, string(runes[midStart:midStart+middle]))
	}
	parts = append(parts, string(runes[len(runes)-tail:]))
	return strings.Join(parts, marker)
}

func truncateEmbeddingRunes(text string, maxRunes int) string {
	runes := []rune(text)
	if maxRunes <= 0 || len(runes) <= maxRunes {
		return text
	}
	return string(runes[:maxRunes])
}

func derefEmbeddingString(value *string) string {
	if value == nil {
		return ""
	}
	return *value
}
