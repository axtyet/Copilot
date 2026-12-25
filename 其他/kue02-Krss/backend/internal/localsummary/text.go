// Package localsummary 提供不依赖 AI 模型的基础摘要能力：
//   - Summarize：TF-IDF + TextRank 抽取式全文摘要（算法思路参考 MrRSS 的本地摘要）；
//   - Brief：面向条目列表的一句话摘要规则引擎（软件推荐提取名称/用途/功能，其余取关键句）。
//
// 两者都只依赖原文，不做翻译：原文是中文就输出中文，是英文就输出英文。
package localsummary

import (
	"html"
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	// minContentRunes 正文太短时不强行抽句，直接返回清洗后的原文。
	minContentRunes = 120
	// minSentenceRunes 过滤过短碎片句（中文约 8 字、英文约 8 字符）。
	minSentenceRunes = 8
)

var (
	scriptStyleRe = regexp.MustCompile(`(?is)<(script|style)[^>]*>.*?</(script|style)>`)
	htmlTagRe     = regexp.MustCompile(`<[^>]+>`)
	spaceRe       = regexp.MustCompile(`\s+`)

	boilerplateRe = []*regexp.Regexp{
		regexp.MustCompile(`(?i)^(点击|点此|戳|阅读原文|查看全文|关注我们|扫码|长按|订阅我们)`),
		regexp.MustCompile(`(?i)^(read more|click here|subscribe|follow us|sign up for)`),
		regexp.MustCompile(`(?i)the post .+ appeared first on`),
		regexp.MustCompile(`(?i)^(share this|comments?|related:?)`),
		regexp.MustCompile(`请务必在总结开头|你看到的内容可能由第三方|基于.*文章提炼总结|本文由.*(AI|人工智能).*生成`),
		regexp.MustCompile(`^(免责声明|版权声明|本文来源|原文链接|题图来自|封面图来自)`),
		regexp.MustCompile(`^(限免地址|领取地址|官网入口|项目地址|源码地址|下载地址|购买地址)[：:]`),
	}
	urlOnlyRe  = regexp.MustCompile(`(?i)^(https?://\S+|www\.\S+)$`)
	emojiRe    = regexp.MustCompile(`[\x{1F000}-\x{1FAFF}\x{2600}-\x{27BF}\x{FE0E}\x{FE0F}\x{200D}\x{2060}]`)
	cjkSpaceRe = regexp.MustCompile(`(\p{Han})\s+(\p{Han})`)
)

func stripEmoji(s string) string {
	return strings.TrimSpace(spaceRe.ReplaceAllString(emojiRe.ReplaceAllString(s, " "), " "))
}

// CleanText 去掉 HTML 标签/脚本样式、解码实体并压缩空白。
func CleanText(raw string) string {
	if raw == "" {
		return ""
	}
	s := scriptStyleRe.ReplaceAllString(raw, " ")
	s = htmlTagRe.ReplaceAllString(s, " ")
	s = html.UnescapeString(s)
	s = strings.ReplaceAll(s, "\u00a0", " ")
	cleaned := spaceRe.ReplaceAllString(s, " ")
	// 中文换行/HTML 块之间产生的空格直接并掉，避免「顺畅 查」这种破碎感。
	for i := 0; i < 3; i++ {
		next := cjkSpaceRe.ReplaceAllString(cleaned, "$1$2")
		if next == cleaned {
			break
		}
		cleaned = next
	}
	return strings.TrimSpace(cleaned)
}

func runeLen(s string) int { return utf8.RuneCountInString(s) }

func isClosingPunct(r rune) bool {
	switch r {
	case '”', '’', '」', '』', '）', ')', ']', '】', '"', '\'':
		return true
	}
	return false
}

func isSentenceEnd(r rune, next rune) bool {
	switch r {
	case '。', '！', '？', '!', '?', '；', ';':
		return true
	case '.':
		// 小数点 / 省略号 / 版本号不切：3.14、1.2.3、...
		if next != 0 && (unicode.IsDigit(next) || next == '.') {
			return false
		}
		return next == 0 || unicode.IsSpace(next)
	}
	return false
}

// splitSentences 按中英文句末标点切句；中文标点后无须空格。
func splitSentences(text string) []string {
	text = strings.TrimSpace(text)
	if text == "" {
		return nil
	}
	runes := []rune(text)
	var out []string
	start := 0
	flush := func(end int) {
		if end <= start {
			return
		}
		s := strings.TrimSpace(string(runes[start:end]))
		if s == "" {
			return
		}
		s = strings.TrimSpace(strings.TrimLeft(s, "#*>-•· "))
		if runeLen(s) >= minSentenceRunes && !isBoilerplate(s) {
			out = append(out, s)
		}
	}
	for i := 0; i < len(runes); i++ {
		r := runes[i]
		if r == '\n' {
			flush(i)
			start = i + 1
			continue
		}
		next := rune(0)
		if i+1 < len(runes) {
			next = runes[i+1]
		}
		if !isSentenceEnd(r, next) {
			continue
		}
		end := i + 1
		for end < len(runes) && (isClosingPunct(runes[end]) || (runes[end] == '.' && end > 0 && runes[end-1] == '.')) {
			end++
		}
		flush(end)
		start = end
		i = end - 1
	}
	flush(len(runes))
	return out
}

func isBoilerplate(s string) bool {
	if urlOnlyRe.MatchString(strings.TrimSpace(s)) {
		return true
	}
	for _, re := range boilerplateRe {
		if re.MatchString(strings.TrimSpace(s)) {
			return true
		}
	}
	return false
}

// isChineseText 判断文本是否以中文为主（汉字占字母数的 25% 以上）。
func isChineseText(text string) bool {
	han, letters := 0, 0
	for _, r := range text {
		if !unicode.IsLetter(r) {
			continue
		}
		letters++
		if unicode.Is(unicode.Han, r) {
			han++
		}
	}
	return letters > 0 && float64(han)/float64(letters) > 0.25
}

func containsHan(s string) bool {
	for _, r := range s {
		if unicode.Is(unicode.Han, r) {
			return true
		}
	}
	return false
}

// tokenize 用轻量分词：中文按重叠二元组（避免引入大词典依赖），
// 英文/数字按连续词切分并小写；过滤常见停用词。
func tokenize(text string) []string {
	text = strings.ToLower(text)
	if text == "" {
		return nil
	}
	var tokens []string
	var han []rune
	var latin strings.Builder

	flushHan := func() {
		if len(han) == 1 {
			w := string(han[0])
			if !isStopWord(w) {
				tokens = append(tokens, w)
			}
		}
		for i := 0; i+1 < len(han); i++ {
			bg := string(han[i : i+2])
			if !isStopWord(bg) {
				tokens = append(tokens, bg)
			}
		}
		han = han[:0]
	}
	flushLatin := func() {
		w := strings.Trim(latin.String(), "_-+")
		latin.Reset()
		if runeLen(w) >= 2 && !isStopWord(w) && !isDigitsOnly(w) {
			tokens = append(tokens, w)
		}
	}

	for _, r := range text {
		switch {
		case unicode.Is(unicode.Han, r):
			flushLatin()
			han = append(han, r)
		case unicode.IsLetter(r) || unicode.IsDigit(r) || r == '_' || r == '-' || r == '+':
			flushHan()
			latin.WriteRune(r)
		default:
			flushHan()
			flushLatin()
		}
	}
	flushHan()
	flushLatin()
	return tokens
}

func isDigitsOnly(s string) bool {
	for _, r := range s {
		if !unicode.IsDigit(r) {
			return false
		}
	}
	return s != ""
}

var stopWords = map[string]struct{}{
	// 英文停用词（与 MrRSS 本地摘要保持同一口径的常见集合）
	"the": {}, "a": {}, "an": {}, "and": {}, "or": {}, "but": {}, "in": {}, "on": {}, "at": {}, "to": {},
	"for": {}, "of": {}, "with": {}, "by": {}, "from": {}, "as": {}, "is": {}, "was": {}, "are": {},
	"were": {}, "been": {}, "be": {}, "have": {}, "has": {}, "had": {}, "do": {}, "does": {}, "did": {},
	"will": {}, "would": {}, "could": {}, "should": {}, "may": {}, "might": {}, "must": {}, "shall": {},
	"can": {}, "this": {}, "that": {}, "these": {}, "those": {}, "it": {}, "its": {}, "they": {}, "them": {},
	"their": {}, "what": {}, "which": {}, "who": {}, "whom": {}, "whose": {}, "where": {}, "when": {},
	"why": {}, "how": {}, "all": {}, "each": {}, "every": {}, "both": {}, "few": {}, "more": {}, "most": {},
	"other": {}, "some": {}, "such": {}, "than": {}, "too": {}, "very": {}, "just": {}, "only": {}, "own": {},
	"same": {}, "so": {}, "not": {}, "also": {}, "into": {}, "about": {}, "your": {}, "you": {}, "our": {},
	"his": {}, "her": {}, "my": {}, "we": {}, "he": {}, "she": {}, "over": {}, "out": {}, "up": {}, "down": {},
	"then": {}, "now": {}, "if": {}, "there": {}, "here": {}, "one": {}, "two": {},
	// 中文单字停用词
	"的": {}, "了": {}, "和": {}, "是": {}, "在": {}, "有": {}, "这": {}, "个": {}, "我": {}, "不": {},
	"人": {}, "都": {}, "一": {}, "他": {}, "就": {}, "们": {}, "上": {}, "也": {}, "你": {}, "说": {},
	"着": {}, "对": {}, "为": {}, "与": {}, "而": {}, "等": {}, "被": {}, "把": {}, "让": {}, "给": {},
	"向": {}, "从": {}, "到": {}, "之": {}, "于": {}, "或": {}, "因": {}, "但": {}, "却": {}, "即": {},
	"若": {}, "虽": {}, "所": {}, "以": {}, "如": {}, "则": {}, "其": {}, "它": {}, "她": {}, "更": {},
	"最": {}, "太": {}, "又": {}, "再": {}, "还": {}, "很": {}, "要": {}, "会": {},
	// 常见中文二元停用词
	"我们": {}, "你们": {}, "他们": {}, "它们": {}, "这个": {}, "那个": {}, "这些": {}, "那些": {},
	"什么": {}, "怎么": {}, "为什么": {}, "可以": {}, "能够": {}, "已经": {}, "正在": {}, "可能": {},
	"应该": {}, "必须": {}, "需要": {}, "没有": {}, "因为": {}, "所以": {}, "但是": {}, "而且": {},
	"或者": {}, "如果": {}, "虽然": {}, "自己": {}, "这里": {}, "那里": {}, "任何": {}, "每个": {},
	"一个": {}, "一些": {}, "以及": {}, "还是": {}, "就是": {}, "只是": {}, "这样": {}, "那样": {},
}

func isStopWord(w string) bool {
	_, ok := stopWords[w]
	return ok
}

// trimAtClause 把文本压到 maxRunes 内，优先断在句末标点，其次逗号/顿号/分号。
func trimAtClause(s string, maxRunes int) string {
	s = strings.TrimSpace(s)
	runes := []rune(s)
	if len(runes) <= maxRunes {
		return s
	}
	head := runes[:maxRunes]
	for i := len(head) - 1; i >= maxRunes/2; i-- {
		switch head[i] {
		case '。', '！', '？', '.', '!', '?', '；', ';':
			return strings.TrimSpace(string(head[:i+1]))
		}
	}
	for i := len(head) - 1; i >= maxRunes/2; i-- {
		switch head[i] {
		case '，', ',', '、':
			return strings.TrimRight(strings.TrimSpace(string(head[:i])), "，,、 ")
		}
	}
	return strings.TrimRight(strings.TrimSpace(string(head)), "，,、；;：: ")
}
