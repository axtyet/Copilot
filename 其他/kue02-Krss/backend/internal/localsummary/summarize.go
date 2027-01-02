package localsummary

import (
	"math"
	"regexp"
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	targetZhUnits   = 110 // 中文摘要目标字数（约 2–3 句）
	targetEnWords   = 65  // 英文摘要目标词数
	maxSummarySents = 4

	// mmrLambda MMR 相关性/多样性权衡系数（0.6–0.7 是新闻摘要常用取值）。
	mmrLambda = 0.70
	// nearDuplicateSim 与已选句相似度达到该值视为近重复，跳过。
	nearDuplicateSim = 0.82
)

var (
	// transitionLeadRe 转折/承接词开头：多为补充句而非中心句，适度降权。
	transitionLeadRe = regexp.MustCompile(`(?i)^(?:甚至|另外|此外|而且|同时|不过|然而|但是|但|所以|因此|于是|最后|总之|总的来说|其实|当然|还有|以及|反而|then\b|also\b|however\b|but\b|finally\b|overall\b)`)
	// anaphoraLeadRe 指代/指示词开头：缺少独立主语，适度降权。
	anaphoraLeadRe = regexp.MustCompile(`(?i)^(?:这|那|它|其|该|此|这种|这些|这样|它们|they\b|this\b|that\b|these\b|those\b|it\b|such\b)`)
	// cueRe 定义/解释/结论/功能/事实线索词：小幅加分。
	cueRe = regexp.MustCompile(`(?i)(是指|指的是|意味着|本质|核心|关键|主要|重点|包括|包含|通过|用来|用于|支持|提供|实现|能够|可以|帮助|允许|结果|原因|因为|由于|最终|总之|总结|结论|定义|特点|特色|功能|新增|修复|改进|优化|发布|推出|相比|例如|比如|数据显示|研究|报告|发现|announce|release|supports?|provides?|enables?|allows?|includes?|means|refers to|key|main|because|result|conclusion|feature|improve|fix|add)`)
)

// docAnalysis 一次文档分析的全部确定性特征。
type docAnalysis struct {
	sentences []string
	zh        bool
	scores    []float64 // 归一化到 [0,1] 的综合分
	sim       [][]float64
}

// Summarize 从正文里抽取关键句，按原文顺序拼成一段基础摘要。
// 流程：统一清洗 → 分句（去噪/去重）→ 打分（TF-IDF + TextRank + 文档质心/标题相关，
// 配合位置先验、线索词与长短句惩罚）→ MMR 去冗余选句 → 按原文顺序输出。
// title 可为空；原文语言即输出语言。
func Summarize(text, title string) string {
	cleaned := CleanText(text)
	if cleaned == "" {
		return ""
	}
	zh := isChineseText(cleaned)
	sentences := splitSentences(cleaned)
	if len(sentences) == 0 {
		if isURLOnly(cleaned) || isEntirelyNoise(cleaned) {
			return ""
		}
		return capShortText(cleaned)
	}
	// 极短文本：直接返回清洗去噪后的完整句子。
	if runeLen(cleaned) < minContentRunes || len(sentences) < 3 {
		return capShortText(joinSentences(sentences, zh))
	}

	titleClean := cleanTitle(title)
	target := targetEnWords
	if zh {
		target = targetZhUnits
	}
	doc := analyzeDocument(sentences, tokenize(titleClean), normalizeCompare(titleClean), zh)
	selected := selectSummarySentences(doc, target, zh)
	if len(selected) == 0 {
		return capShortText(joinSentences(sentences, zh))
	}
	parts := make([]string, 0, len(selected))
	for _, idx := range selected {
		parts = append(parts, strings.TrimSpace(doc.sentences[idx]))
	}
	out := strings.TrimSpace(joinSentences(parts, zh))
	if out == "" {
		return capShortText(joinSentences(sentences, zh))
	}
	return out
}

// capShortText 极短正文直接展示原文，但避免把超长单句整段塞进摘要框。
func capShortText(s string) string {
	if runeLen(s) <= 160 {
		return s
	}
	return trimAtClause(s, 160)
}

// joinSentences 按语言拼接句子：中文直接相连（英文词相接时补空格），英文用空格。
func joinSentences(parts []string, zh bool) string {
	if len(parts) == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString(strings.TrimSpace(parts[0]))
	for _, p := range parts[1:] {
		p = strings.TrimSpace(p)
		if p == "" {
			continue
		}
		cur := b.String()
		if !zh {
			if endsWithClausePunct(cur) {
				b.WriteString(" ")
			} else {
				b.WriteString("; ")
			}
		} else if n := len(cur); n > 0 {
			prev, _ := utf8.DecodeLastRuneInString(cur)
			first, _ := utf8.DecodeRuneInString(p)
			if !endsWithClausePunct(cur) {
				b.WriteString("；")
			} else if prev < 128 && first < 128 && isASCIIAlnum(prev) && isASCIIAlnum(first) {
				b.WriteString(" ")
			}
		}
		b.WriteString(p)
	}
	return b.String()
}

// endsWithClausePunct 判断句子是否已有句末/子句标点，避免拼接无标点的标题行时粘连。
func endsWithClausePunct(s string) bool {
	s = strings.TrimSpace(s)
	if s == "" {
		return true
	}
	runes := []rune(s)
	i := len(runes) - 1
	for i >= 0 && isClosingPunct(runes[i]) {
		i--
	}
	if i < 0 {
		return false
	}
	switch runes[i] {
	case '。', '！', '？', '.', '!', '?', '；', ';', '…', '：', ':', '，', ',', '、':
		return true
	}
	return false
}

func isASCIIAlnum(r rune) bool {
	return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9')
}

// analyzeDocument 计算每个句子的综合分与句子间相似度（全部确定性、无随机数）。
//
// 综合分公式（同一信号只计一次）：
//
//	base = 0.50*TF-IDF + 0.35*TextRank + 0.15*(0.5*文档质心 + 0.5*标题相关)
//	score = base * 位置先验(1 + 0.10*exp(-i/3)) + 线索词加分 + 数字事实加分
//	再乘：长怪句/超短句惩罚、转折/指代开头降权、与标题完全重复降权
func analyzeDocument(sentences []string, titleTokens []string, titleNorm string, zh bool) docAnalysis {
	n := len(sentences)
	doc := docAnalysis{sentences: sentences, zh: zh}
	if n == 0 {
		doc.scores = nil
		return doc
	}
	tokenLists := make([][]string, n)
	terms := make([]map[string]int, n)
	docFreq := make(map[string]int)
	for i, s := range sentences {
		toks := tokenize(s)
		tokenLists[i] = toks
		m := make(map[string]int, len(toks))
		seen := make(map[string]struct{}, len(toks))
		for _, tk := range toks {
			m[tk]++
			if _, ok := seen[tk]; !ok {
				seen[tk] = struct{}{}
				docFreq[tk]++
			}
		}
		terms[i] = m
	}

	// 句子两两余弦相似度（TextRank 图与 MMR 去冗余共用）。
	sim := make([][]float64, n)
	for i := range sim {
		sim[i] = make([]float64, n)
	}
	for i := 0; i < n; i++ {
		for j := i + 1; j < n; j++ {
			v := cosineSimilarity(terms[i], terms[j])
			sim[i][j] = v
			sim[j][i] = v
		}
	}
	doc.sim = sim

	tfidf := tfidfScores(tokenLists, terms, docFreq, n)
	textrank := textRankScores(sim)

	// 文档质心：全体句子词项向量的平均方向。
	centroid := make(map[string]float64)
	for i := range terms {
		norm := vectorNorm(terms[i])
		if norm == 0 {
			continue
		}
		for t, c := range terms[i] {
			centroid[t] += float64(c) / norm
		}
	}
	centroidSim := make([]float64, n)
	for i := range terms {
		centroidSim[i] = cosineWithVector(terms[i], centroid)
	}
	normalize(centroidSim)

	// 标题相关：标题词被句子命中的比例（标题词集合口径，避免长短句偏置）。
	titleSet := make(map[string]struct{}, len(titleTokens))
	for _, t := range titleTokens {
		titleSet[t] = struct{}{}
	}
	titleOverlap := make([]float64, n)
	if len(titleSet) > 0 {
		for i := range terms {
			hit := 0
			for t := range titleSet {
				if terms[i][t] > 0 {
					hit++
				}
			}
			titleOverlap[i] = float64(hit) / float64(len(titleSet))
		}
		normalize(titleOverlap)
	}
	rel := make([]float64, n)
	for i := range sentences {
		if len(titleSet) > 0 {
			// 文档质心与标题相关在同一个 0.15 槽位内融合，不重复加权。
			rel[i] = 0.5*centroidSim[i] + 0.5*titleOverlap[i]
		} else {
			rel[i] = centroidSim[i]
		}
	}
	normalize(rel)

	totalLen := 0
	for _, s := range sentences {
		totalLen += runeLen(s)
	}
	avgLen := float64(totalLen) / float64(n)

	result := make([]float64, n)
	for i, sentence := range sentences {
		base := 0.50*tfidf[i] + 0.35*textrank[i] + 0.15*rel[i]
		posPrior := 1 + 0.10*math.Exp(-float64(i)/3.0)
		score := base * posPrior
		if hits := len(cueRe.FindAllString(sentence, -1)); hits > 0 {
			if hits > 2 {
				hits = 2
			}
			score += 0.04 * float64(hits)
		}
		if hasDigit(sentence) {
			score += 0.02
		}
		l := float64(runeLen(sentence))
		if avgLen > 0 {
			if l > avgLen*2 {
				score *= (avgLen * 2) / l
			} else if l < avgLen*0.3 {
				score *= 0.85
			}
		}
		if transitionLeadRe.MatchString(sentence) {
			score *= 0.85
		}
		if anaphoraLeadRe.MatchString(sentence) {
			score *= 0.92
		}
		if titleNorm != "" && normalizeCompare(sentence) == titleNorm {
			score *= 0.4
		}
		// 没有句末标点的短行多为小标题/导航；短疑问句多为设问小标题，不当摘要主句。
		if !endsWithClausePunct(sentence) && runeLen(sentence) <= 24 {
			score *= 0.55
		}
		if (strings.HasSuffix(sentence, "？") || strings.HasSuffix(sentence, "?")) && runeLen(sentence) <= 14 {
			score *= 0.5
		}
		result[i] = score
	}
	normalize(result)
	doc.scores = result
	return doc
}

// selectSummarySentences 用 MMR 选句：λ*相关度 - (1-λ)*与已选句最大相似度，
// 跳过与已选句相似度 ≥ nearDuplicateSim 的近重复句；预算见 target。
// 返回按原文顺序排列的句子下标。
func selectSummarySentences(doc docAnalysis, target int, zh bool) []int {
	n := len(doc.sentences)
	if n == 0 {
		return nil
	}
	used := make([]bool, n)
	unitsList := make([]int, n)
	for i, s := range doc.sentences {
		unitsList[i] = countUnits(s, zh)
	}
	selected := make([]int, 0, maxSummarySents)
	units := 0
	for len(selected) < maxSummarySents {
		if len(selected) > 0 && units >= target {
			break
		}
		best := -1
		bestVal := math.Inf(-1)
		for i := 0; i < n; i++ {
			if used[i] || unitsList[i] <= 0 {
				continue
			}
			maxSim := 0.0
			nearDup := false
			for _, j := range selected {
				sv := doc.sim[i][j]
				if sv > maxSim {
					maxSim = sv
				}
				if sv >= nearDuplicateSim {
					nearDup = true
					break
				}
			}
			if nearDup {
				continue
			}
			// 预算：已有选中句时，不再加入会超出目标的句子（首句允许超一点，避免摘要为空）。
			if len(selected) > 0 && units+unitsList[i] > target {
				continue
			}
			val := mmrLambda*doc.scores[i] - (1-mmrLambda)*maxSim
			if val > bestVal {
				bestVal = val
				best = i
			}
		}
		if best < 0 {
			break
		}
		used[best] = true
		selected = append(selected, best)
		units += unitsList[best]
	}
	sort.Ints(selected)
	return selected
}

// tfidfScores 以句子为文档计算 TF-IDF（平滑 IDF，避免常见词权重为 0）。
func tfidfScores(tokenLists [][]string, terms []map[string]int, docFreq map[string]int, n int) []float64 {
	scores := make([]float64, n)
	for i, toks := range tokenLists {
		if len(toks) == 0 {
			continue
		}
		freq := terms[i]
		var score float64
		for t, c := range freq {
			idf := math.Log(float64(n+1)/float64(docFreq[t]+1)) + 1
			score += float64(c) * idf
		}
		// 除以句长平方根：信息量高的长句得分更高，但不让纯长度取胜。
		scores[i] = score / math.Sqrt(float64(len(toks)))
	}
	normalize(scores)
	return scores
}

// textRankScores 用句子余弦相似度图迭代 30 轮（阻尼 0.85）。
func textRankScores(sim [][]float64) []float64 {
	n := len(sim)
	if n == 0 {
		return nil
	}
	scores := make([]float64, n)
	for i := range scores {
		scores[i] = 1
	}
	const damping = 0.85
	// 每轮先算各节点出度和，避免内层重复求和（原实现是 O(iter*n^3)）。
	denom := make([]float64, n)
	for iter := 0; iter < 30; iter++ {
		for j := 0; j < n; j++ {
			var sum float64
			for k := 0; k < n; k++ {
				if k != j {
					sum += sim[j][k]
				}
			}
			denom[j] = sum
		}
		next := make([]float64, n)
		for i := 0; i < n; i++ {
			var sum float64
			for j := 0; j < n; j++ {
				if i == j || sim[i][j] == 0 || denom[j] == 0 {
					continue
				}
				sum += sim[i][j] / denom[j] * scores[j]
			}
			next[i] = (1 - damping) + damping*sum
		}
		scores = next
	}
	normalize(scores)
	return scores
}

func vectorNorm(m map[string]int) float64 {
	var n float64
	for _, c := range m {
		n += float64(c * c)
	}
	return math.Sqrt(n)
}

func cosineSimilarity(a, b map[string]int) float64 {
	if len(a) == 0 || len(b) == 0 {
		return 0
	}
	var dot float64
	for t, ca := range a {
		if cb, ok := b[t]; ok {
			dot += float64(ca * cb)
		}
	}
	na := vectorNorm(a)
	nb := vectorNorm(b)
	if na == 0 || nb == 0 {
		return 0
	}
	return dot / (na * nb)
}

func cosineWithVector(a map[string]int, b map[string]float64) float64 {
	if len(a) == 0 || len(b) == 0 {
		return 0
	}
	var dot, nb float64
	for t, ca := range a {
		if cb, ok := b[t]; ok {
			dot += float64(ca) * cb
		}
	}
	for _, cb := range b {
		nb += cb * cb
	}
	na := vectorNorm(a)
	if na == 0 || nb == 0 {
		return 0
	}
	return dot / (na * math.Sqrt(nb))
}

func normalize(scores []float64) {
	maxScore := 0.0
	for _, s := range scores {
		if s > maxScore {
			maxScore = s
		}
	}
	if maxScore <= 0 {
		return
	}
	for i := range scores {
		scores[i] /= maxScore
	}
}

func hasDigit(s string) bool {
	for _, r := range s {
		if unicode.IsDigit(r) {
			return true
		}
	}
	return false
}

// countUnits 中文按字数（含标点、不含空白）计数，英文按空格词数计数。
func countUnits(text string, zh bool) int {
	if !zh {
		return len(strings.Fields(text))
	}
	count := 0
	for _, r := range text {
		if !unicode.IsSpace(r) {
			count++
		}
	}
	return count
}
