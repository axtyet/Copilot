package localsummary

import (
	"math"
	"sort"
	"strings"
	"unicode"
)

const (
	targetZhUnits   = 110 // 中文摘要目标字数（约 2–3 句）
	targetEnWords   = 65  // 英文摘要目标词数
	maxSummarySents = 4
)

// scoredSentence 抽取式打分结果。
type scoredSentence struct {
	text     string
	score    float64
	position int
}

// Summarize 用 TF-IDF + TextRank 从正文里抽取关键句，按原文顺序拼成一段基础摘要。
// title 可为空；有标题时轻微提升与标题重合度高的句子。原文语言即输出语言。
func Summarize(text, title string) string {
	cleaned := CleanText(text)
	if cleaned == "" {
		return ""
	}
	sentences := splitSentences(cleaned)
	zh := isChineseText(cleaned)
	if runeLen(cleaned) < minContentRunes || len(sentences) < 3 {
		if len(sentences) > 0 {
			joiner := " "
			if zh {
				joiner = ""
			}
			return capShortText(strings.Join(sentences, joiner))
		}
		return capShortText(cleaned)
	}
	target := targetEnWords
	if zh {
		target = targetZhUnits
	}
	titleTokens := tokenize(CleanText(title))

	scored := scoreSentences(sentences, titleTokens)
	sort.SliceStable(scored, func(i, j int) bool {
		return scored[i].score > scored[j].score
	})

	selected := make([]scoredSentence, 0, maxSummarySents)
	units := 0
	for _, sent := range scored {
		if len(selected) >= maxSummarySents || (len(selected) > 0 && units >= target) {
			break
		}
		n := countUnits(sent.text, zh)
		if n <= 0 {
			continue
		}
		selected = append(selected, sent)
		units += n
	}
	if len(selected) == 0 {
		return capShortText(cleaned)
	}

	sort.SliceStable(selected, func(i, j int) bool {
		return selected[i].position < selected[j].position
	})
	parts := make([]string, 0, len(selected))
	for _, sent := range selected {
		parts = append(parts, strings.TrimSpace(sent.text))
	}
	joiner := " "
	if zh {
		joiner = ""
	}
	out := strings.TrimSpace(strings.Join(parts, joiner))
	if out == "" {
		return capShortText(cleaned)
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

// scoreSentences 计算 0.55*TF-IDF + 0.45*TextRank 综合分。
func scoreSentences(sentences []string, titleTokens []string) []scoredSentence {
	n := len(sentences)
	if n == 0 {
		return nil
	}
	tfidf := calculateTFIDF(sentences)
	textrank := calculateTextRank(sentences)

	totalLen := 0
	for _, s := range sentences {
		totalLen += runeLen(s)
	}
	avgLen := float64(totalLen) / float64(n)

	titleSet := make(map[string]struct{}, len(titleTokens))
	for _, t := range titleTokens {
		titleSet[t] = struct{}{}
	}
	titleCount := len(titleSet)

	result := make([]scoredSentence, n)
	for i, sentence := range sentences {
		score := 0.58*tfidf[i] + 0.42*textrank[i]
		if i == 0 {
			score *= 1.08
		}
		if titleCount > 0 {
			toks := tokenize(sentence)
			if len(toks) > 0 {
				hit := 0
				for _, t := range toks {
					if _, ok := titleSet[t]; ok {
						hit++
					}
				}
				score *= 1 + 0.12*float64(hit)/float64(len(toks))
			}
		}
		l := float64(runeLen(sentence))
		if l > avgLen*2 && avgLen > 0 {
			score *= (avgLen * 2) / l
		} else if l < avgLen*0.3 {
			score *= 0.8
		}
		result[i] = scoredSentence{text: sentence, score: score, position: i}
	}
	return result
}

// calculateTFIDF 以句子为文档计算 TF-IDF（平滑 IDF，避免常见词权重为 0）。
func calculateTFIDF(sentences []string) []float64 {
	n := len(sentences)
	tokenLists := make([][]string, n)
	docFreq := make(map[string]int)
	for i, s := range sentences {
		toks := tokenize(s)
		tokenLists[i] = toks
		seen := make(map[string]struct{}, len(toks))
		for _, t := range toks {
			if _, ok := seen[t]; ok {
				continue
			}
			seen[t] = struct{}{}
			docFreq[t]++
		}
	}
	scores := make([]float64, n)
	for i, toks := range tokenLists {
		if len(toks) == 0 {
			continue
		}
		freq := make(map[string]int, len(toks))
		for _, t := range toks {
			freq[t]++
		}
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

// calculateTextRank 用句子词项余弦相似度构建图，迭代 30 轮。
func calculateTextRank(sentences []string) []float64 {
	n := len(sentences)
	if n == 0 {
		return nil
	}
	terms := make([]map[string]int, n)
	for i, s := range sentences {
		toks := tokenize(s)
		m := make(map[string]int, len(toks))
		for _, t := range toks {
			m[t]++
		}
		terms[i] = m
	}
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
	scores := make([]float64, n)
	for i := range scores {
		scores[i] = 1
	}
	const damping = 0.85
	for iter := 0; iter < 30; iter++ {
		next := make([]float64, n)
		for i := 0; i < n; i++ {
			var sum float64
			for j := 0; j < n; j++ {
				if i == j || sim[i][j] == 0 {
					continue
				}
				var denom float64
				for k := 0; k < n; k++ {
					if k != j {
						denom += sim[j][k]
					}
				}
				if denom > 0 {
					sum += sim[i][j] / denom * scores[j]
				}
			}
			next[i] = (1 - damping) + damping*sum
		}
		scores = next
	}
	normalize(scores)
	return scores
}

func cosineSimilarity(a, b map[string]int) float64 {
	if len(a) == 0 || len(b) == 0 {
		return 0
	}
	var dot, na, nb float64
	for t, ca := range a {
		na += float64(ca * ca)
		if cb, ok := b[t]; ok {
			dot += float64(ca * cb)
		}
	}
	for _, cb := range b {
		nb += float64(cb * cb)
	}
	if na == 0 || nb == 0 {
		return 0
	}
	return dot / math.Sqrt(na*nb)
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

// countUnits 中文按汉字+英文词计数，英文按空格词数计数。
func countUnits(text string, zh bool) int {
	if !zh {
		return len(strings.Fields(text))
	}
	count := 0
	inWord := false
	for _, r := range text {
		if unicode.Is(unicode.Han, r) {
			count++
			inWord = false
		} else if unicode.IsLetter(r) || unicode.IsDigit(r) {
			if !inWord {
				count++
				inWord = true
			}
		} else {
			inWord = false
		}
	}
	return count
}
