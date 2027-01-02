// Package localsummary 提供不依赖 AI 模型的基础摘要能力：
//   - Summarize：TF-IDF + TextRank + 文档质心/标题相关打分，再用 MMR 去冗余抽取关键句；
//   - Brief：面向条目列表的一句话摘要规则引擎（软件推荐提取名称/用途/功能，其余取关键句）。
//
// 两者都只依赖原文，不做翻译：原文是中文就输出中文，是英文就输出英文。
// 全包只用 Go 标准库，零模型、零网络、结果确定。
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
	spaceRe   = regexp.MustCompile(`\s+`)
	inlineRe  = regexp.MustCompile(`[ \t\f\v]+`)
	htmlTagRe = regexp.MustCompile(`<[^>]+>`)
	// blockTagRe 把 HTML 块级标签换成换行，保留段落/列表边界。
	blockTagRe         = regexp.MustCompile(`(?i)</?(?:p|div|section|article|main|li|ul|ol|dl|dt|dd|h[1-6]|tr|table|thead|tbody|blockquote|pre|figure|figcaption|hr|br)(?:\s[^>]*)?/?>`)
	htmlCommentRe      = regexp.MustCompile(`(?s)<!--.*?-->`)
	invisibleRe        = regexp.MustCompile("[\u200b\u200c\u200d\u2060\ufeff\u00ad]")
	mdFenceRe          = regexp.MustCompile("(?s)```.*?```|~~~.*?~~~")
	mdImageRe          = regexp.MustCompile(`!\[[^\]]*\]\([^)]*\)`)
	mdLinkRe           = regexp.MustCompile(`\[([^\[\]]+)\]\([^)]*\)`)
	mdRefLinkRe        = regexp.MustCompile(`\[([^\[\]]+)\]\[[^\]]*\]`)
	mdWikiLinkRe       = regexp.MustCompile(`\[\[([^\[\]|]+)(?:\|([^\[\]]+))?\]\]`)
	emojiRe            = regexp.MustCompile(`[\x{1F000}-\x{1FAFF}\x{2300}-\x{23FF}\x{2600}-\x{27BF}\x{2B00}-\x{2BFF}\x{FE0E}\x{FE0F}\x{200D}\x{2060}]`)
	cjkSpaceRe         = regexp.MustCompile(`(\p{Han})\s+(\p{Han})`)
	hashtagRe          = regexp.MustCompile(`(?:^|\s)#[^\s#]+`)
	spaceBeforePunctRe = regexp.MustCompile(`\s+([.,;:!?，。；：！？、])`)
)

// nonContentBlockRes 明显非正文的 HTML 块（脚本、样式、导航、页眉页脚、侧栏等）整块丢弃。
// Go 的 RE2 不支持反向引用，按标签逐个生成。
var nonContentBlockRes = func() []*regexp.Regexp {
	tags := []string{"script", "style", "noscript", "template", "nav", "header", "footer", "aside", "svg"}
	res := make([]*regexp.Regexp, 0, len(tags))
	for _, tag := range tags {
		res = append(res, regexp.MustCompile(`(?is)<`+tag+`\b[^>]*>.*?</`+tag+`\s*>`))
	}
	return res
}()

func stripEmoji(s string) string {
	return strings.TrimSpace(spaceRe.ReplaceAllString(emojiRe.ReplaceAllString(s, " "), " "))
}

func joinCJKSpaces(s string) string {
	for i := 0; i < 3; i++ {
		next := cjkSpaceRe.ReplaceAllString(s, "$1$2")
		if next == s {
			break
		}
		s = next
	}
	return s
}

func cleanMarkdownLinks(s string) string {
	s = mdImageRe.ReplaceAllString(s, "")
	s = mdLinkRe.ReplaceAllString(s, "$1")
	s = mdRefLinkRe.ReplaceAllString(s, "$1")
	s = mdWikiLinkRe.ReplaceAllStringFunc(s, func(m string) string {
		inner := strings.TrimSuffix(strings.TrimPrefix(m, "[["), "]]")
		if i := strings.Index(inner, "|"); i >= 0 {
			return inner[i+1:]
		}
		return inner
	})
	return s
}

// CleanText 清洗原始内容：去脚本/样式/导航等非正文块、去掉 HTML 标签、解码实体、
// 处理 Markdown 语法（图片丢弃、链接保留文字、代码围栏丢弃）、去掉零宽字符与裸 URL，
// 并保留段落/列表边界（换行）。连续空白压成单个空格，中文之间的空白并掉。
func CleanText(raw string) string {
	if raw == "" {
		return ""
	}
	s := strings.ReplaceAll(raw, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	s = invisibleRe.ReplaceAllString(s, "")
	s = htmlCommentRe.ReplaceAllString(s, "\n")
	for _, re := range nonContentBlockRes {
		s = re.ReplaceAllString(s, "\n")
	}
	s = mdFenceRe.ReplaceAllString(s, "\n")
	s = cleanMarkdownLinks(s)
	s = blockTagRe.ReplaceAllString(s, "\n")
	s = htmlTagRe.ReplaceAllString(s, " ")
	s = html.UnescapeString(s)
	s = strings.ReplaceAll(s, "\u00a0", " ")
	s = strings.ReplaceAll(s, "\u3000", " ")
	s = strings.ReplaceAll(s, "**", "")
	s = inlineURLRe.ReplaceAllString(s, " ")

	lines := strings.Split(s, "\n")
	out := make([]string, 0, len(lines))
	for _, line := range lines {
		line = strings.TrimSpace(inlineRe.ReplaceAllString(line, " "))
		if line == "" || isDecorativeLine(line) {
			continue
		}
		line = joinCJKSpaces(line)
		line = spaceBeforePunctRe.ReplaceAllString(line, "$1")
		out = append(out, line)
	}
	return strings.Join(out, "\n")
}

// isDecorativeLine 整行只有符号/装饰（分隔线、表格线、纯 emoji），没有可读字符。
func isDecorativeLine(line string) bool {
	for _, r := range line {
		if unicode.IsLetter(r) || unicode.IsDigit(r) || unicode.Is(unicode.Han, r) {
			return false
		}
	}
	return true
}

func runeLen(s string) int { return utf8.RuneCountInString(s) }

func isClosingPunct(r rune) bool {
	switch r {
	case '”', '’', '」', '』', '）', ')', ']', '】', '"', '\'':
		return true
	}
	return false
}

// isAbbrevBefore 判断 runes[i] 处的 '.' 是否属于缩写/首字母/版本号（不应切句）。
func isAbbrevBefore(runes []rune, i int) bool {
	j := i - 1
	for j >= 0 {
		r := runes[j]
		if unicode.IsLetter(r) || unicode.IsDigit(r) || r == '.' || r == '_' || r == '-' {
			j--
			continue
		}
		break
	}
	word := string(runes[j+1 : i])
	if word == "" {
		return false
	}
	lower := strings.ToLower(word)
	next := i + 1
	for next < len(runes) && unicode.IsSpace(runes[next]) {
		next++
	}
	var nextRune rune
	if next < len(runes) {
		nextRune = runes[next]
	}
	if strings.Contains(lower, ".") {
		// 版本号（v1.2.3）/ 小数
		if strings.ContainsAny(lower, "0123456789") {
			return true
		}
		// 首字母缩写（U.S / e.g / i.e / a.m）
		if isInitialsWord(lower) {
			return true
		}
		if _, ok := abbrevWords[lower]; ok {
			return true
		}
		return false
	}
	if runeLen(word) == 1 && unicode.IsUpper(runes[i-1]) {
		// 人名首字母 J. K.
		return true
	}
	if lower == "no" || lower == "nos" {
		// 「No. 5」才按缩写处理
		return unicode.IsDigit(nextRune)
	}
	if _, ok := abbrevWords[lower]; ok {
		return true
	}
	return false
}

// isInitialsWord 判断是否形如 "u.s"、"e.g"、"a.m" 的逐字母缩写。
func isInitialsWord(lower string) bool {
	if lower == "" || strings.HasSuffix(lower, ".") {
		return false
	}
	expectLetter := true
	for _, r := range lower {
		if expectLetter {
			if r < 'a' || r > 'z' {
				return false
			}
		} else if r != '.' {
			return false
		}
		expectLetter = !expectLetter
	}
	return !expectLetter // 以字母结尾
}

var abbrevWords = map[string]struct{}{
	"mr": {}, "mrs": {}, "ms": {}, "dr": {}, "prof": {}, "sr": {}, "jr": {}, "st": {}, "vs": {}, "etc": {},
	"eg": {}, "ie": {}, "al": {}, "fig": {}, "vol": {}, "pp": {}, "approx": {}, "inc": {}, "ltd": {}, "co": {},
	"corp": {}, "dept": {}, "univ": {}, "jan": {}, "feb": {}, "mar": {}, "apr": {}, "jun": {}, "jul": {},
	"aug": {}, "sep": {}, "sept": {}, "oct": {}, "nov": {}, "dec": {}, "mon": {}, "tue": {}, "tues": {}, "wed": {},
	"thu": {}, "thur": {}, "thurs": {}, "fri": {}, "sat": {}, "sun": {},
}

// isSentenceEnd 判断 runes[i] 是否为句末标点：分号/冒号是子句分隔不切句；
// 句点避开小数、版本号、省略号、缩写与首字母。
func isSentenceEnd(runes []rune, i int) bool {
	r := runes[i]
	var next rune
	if i+1 < len(runes) {
		next = runes[i+1]
	}
	switch r {
	case '。', '！', '？', '!', '?':
		return true
	case '；', ';':
		return false
	case '.':
		if next != 0 && (unicode.IsDigit(next) || next == '.') {
			return false
		}
		if next != 0 && !unicode.IsSpace(next) && !isClosingPunct(next) {
			return false
		}
		return !isAbbrevBefore(runes, i)
	}
	return false
}

// splitSentences 按中英文句末标点与换行/列表边界切句；清洗、去噪声、去重。
func splitSentences(text string) []string {
	text = strings.TrimSpace(text)
	if text == "" {
		return nil
	}
	var out []string
	seen := make(map[string]struct{})
	add := func(raw string) {
		s := normalizeSentence(raw)
		if s == "" || runeLen(s) < minSentenceRunes {
			return
		}
		if isNoiseSentence(s) {
			return
		}
		key := normalizeCompare(s)
		if key == "" {
			return
		}
		if _, ok := seen[key]; ok {
			return
		}
		seen[key] = struct{}{}
		out = append(out, s)
	}
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		runes := []rune(line)
		start := 0
		for i := 0; i < len(runes); i++ {
			if !isSentenceEnd(runes, i) {
				continue
			}
			end := i + 1
			for end < len(runes) && (isClosingPunct(runes[end]) || (runes[end] == '.' && runes[end-1] == '.')) {
				end++
			}
			add(string(runes[start:end]))
			start = end
			i = end - 1
		}
		if start < len(runes) {
			add(string(runes[start:]))
		}
	}
	return out
}

// normalizeSentence 单句规范化：去列表符号/话题标签/emoji/URL，截掉句尾站点套话，合并空白。
func normalizeSentence(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	s = stripListMarkers(s)
	if s == "" {
		return ""
	}
	// 话题标签不属于句子内容（保留 C# 这类词内 # 与 #123 这类编号引用）。
	if strings.HasPrefix(s, "#") || strings.Contains(s, " #") {
		s = stripHashtags(s)
	}
	s = strings.TrimSpace(stripEmoji(s))
	s = inlineURLRe.ReplaceAllString(s, " ")
	s = inlineEmailRe.ReplaceAllString(s, " ")
	s = strings.TrimSpace(inlineRe.ReplaceAllString(s, " "))
	if s == "" {
		return ""
	}
	if trimmed, changed := stripSiteChromeTail(s); changed {
		trimmed = strings.TrimSpace(strings.Trim(trimmed, "，,、；;：:"))
		s = trimmed
	}
	if s == "" {
		return ""
	}
	s = strings.TrimSpace(joinCJKSpaces(s))
	s = spaceBeforePunctRe.ReplaceAllString(s, "$1")
	return s
}

// stripHashtags 去掉 #话题 标签，但保留 #123 这类编号引用（GitHub issue 等）。
func stripHashtags(s string) string {
	return hashtagRe.ReplaceAllStringFunc(s, func(m string) string {
		tag := strings.TrimSpace(m)
		if isDigitsOnly(strings.TrimPrefix(tag, "#")) {
			return m
		}
		return " "
	})
}

// stripListMarkers 去掉行首的 Markdown 标题/引用/列表符号与有序列表编号，
// 不误伤版本号（1.5.37）、负数（-5%）与 C++。
func stripListMarkers(s string) string {
	s = strings.TrimSpace(s)
	for {
		orig := s
		s = strings.TrimLeft(s, " \t\u3000")
		// Markdown 标题 / 引用
		if strings.HasPrefix(s, "#") {
			j := 0
			for j < len(s) && s[j] == '#' && j < 6 {
				j++
			}
			if j < len(s) && (s[j] == ' ' || s[j] == '\t') {
				s = strings.TrimLeft(s[j:], " \t")
			}
		}
		if strings.HasPrefix(s, ">") || strings.HasPrefix(s, "＞") {
			s = strings.TrimLeft(s[1:], " >＞")
		}
		// 无序列表符号
		for _, b := range bulletMarkers {
			if !strings.HasPrefix(s, b) {
				continue
			}
			rest := s[len(b):]
			if b == "-" || b == "*" || b == "+" {
				if rest == "" {
					continue
				}
				r, _ := utf8.DecodeRuneInString(rest)
				if !unicode.IsSpace(r) && !unicode.Is(unicode.Han, r) {
					continue
				}
			}
			s = strings.TrimLeft(rest, " \t")
			break
		}
		// 有序列表编号：1. / 1、/ 1) / 1） 后不能紧跟数字（避免切版本号）
		digits := 0
		for digits < len(s) && s[digits] >= '0' && s[digits] <= '9' {
			digits++
		}
		if digits >= 1 && digits <= 3 && digits < len(s) {
			c, cLen := utf8.DecodeRuneInString(s[digits:])
			switch {
			case c == '、' || c == ')' || c == '）':
				s = strings.TrimLeft(s[digits+cLen:], " \t")
			case c == '.' && (digits+1 >= len(s) || s[digits+1] < '0' || s[digits+1] > '9'):
				s = strings.TrimLeft(s[digits+1:], " \t")
			}
		}
		s = strings.TrimLeft(s, " \t\u3000")
		if s == orig {
			break
		}
	}
	return strings.TrimSpace(s)
}

var bulletMarkers = []string{"•", "·", "▪", "▸", "▶", "‣", "◦", "●", "○", "■", "□", "◆", "◇", "★", "☆", "→", "⇒", "»", "▎", "▍", "-", "*", "+"}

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
