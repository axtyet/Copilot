package service

import (
	"context"
	"encoding/json"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"

	"krss/backend/internal/service/ai"
)

// 阅读判定（阅读判定层 v1 §1.3）：正文截断 ≤4000 rune，单次调用 30s 超时。
const (
	decisionTruncateRunes = 4000
	decisionCallTimeout   = 30 * time.Second
)

// DecisionTagOption 判定受控标签池的一项（active 标签 + 描述）；Jev 只能从池中选，不自由造词。
type DecisionTagOption struct {
	Name        string
	Description string
}

// ReadingDecisionScore 一次阅读判定的归一结果：want 阅读价值 0..1；skipProb 命中「不想看」概率 0..1；
// Confidence 两次答案里有值的那个；Model 判定所用模型；Topic 命中画像 interests 的主题原文（none/越界存空串）；
// Tag 命中的受控 active 标签名（仅当传入标签池时由 choice 给出，未命中为空串）。
type ReadingDecisionScore struct {
	Want       float64 `json:"want"`
	SkipProb   float64 `json:"skipProb"`
	Confidence float64 `json:"confidence"`
	Model      string  `json:"model"`
	Topic      string  `json:"topic"`
	Tag        string  `json:"tag,omitempty"`
}

// readingDecisionConfig 取「推荐 · 阅读判定」场景配置：场景键为空、值无效或指向已删除的提供商
// 都按未配置处理（不判定，也绝不回落到扁平「当前使用」），与质量打分/自动化完全解耦。
// 只查一次 ai.* 设置；返回 configured=false 表示场景没有指向已保存的提供商。
func (s *aiService) readingDecisionConfig(ctx context.Context) (cfg ai.Config, configured bool, err error) {
	settings, err := s.settingsRepo.GetByPrefix(ctx, "ai.")
	if err != nil {
		return ai.Config{}, false, fmt.Errorf("get AI settings: %w", err)
	}
	settingsMap := make(map[string]string, len(settings))
	for _, item := range settings {
		settingsMap[item.Key] = item.Value
	}
	raw := strings.TrimSpace(settingsMap[sceneSettingKey(SceneRecommendJudge)])
	after, ok := strings.CutPrefix(raw, "provider:")
	if !ok {
		return ai.Config{}, false, nil
	}
	id, _ := splitSceneProvider(after)
	if id == "" {
		return ai.Config{}, false, nil
	}
	var saved []AIProviderConfig
	if list := settingsMap["ai.providers"]; list != "" {
		_ = json.Unmarshal([]byte(list), &saved)
	}
	found := false
	for _, item := range saved {
		if item.ID == id && item.Provider != "" {
			found = true
			break
		}
	}
	if !found {
		return ai.Config{}, false, nil
	}
	cfg, err = getAIConfigForSceneFromMap(settingsMap, SceneRecommendJudge)
	if err != nil {
		return ai.Config{}, true, err
	}
	return cfg, true, nil
}

// JudgeReadingDecision 见接口注释。自动画像 learned 为空、场景未配置或非 TypeSafe 都按 fail open 返回 (nil, nil)，
// 不写表、不报错；只有真正出请求 / 解析响应失败才返回 error。
func (s *aiService) JudgeReadingDecision(ctx context.Context, title, content, learned string) (*ReadingDecisionScore, error) {
	return s.judgeReadingDecisionWithCatalog(ctx, title, content, learned, nil)
}

// JudgeReadingDecisionWithTagCatalog 带受控 active 标签池的判定：标签池非空时多问一个 tag choice，
// Jev 只能从池内选；不挂自由造新词（新标签来自画像 / 手动创建）。
func (s *aiService) JudgeReadingDecisionWithTagCatalog(ctx context.Context, title, content, learned string, tags []DecisionTagOption) (*ReadingDecisionScore, error) {
	return s.judgeReadingDecisionWithCatalog(ctx, title, content, learned, tags)
}

func (s *aiService) judgeReadingDecisionWithCatalog(ctx context.Context, title, content, learned string, tags []DecisionTagOption) (*ReadingDecisionScore, error) {
	learned = strings.TrimSpace(learned)
	if learned == "" {
		return nil, nil
	}
	cfg, configured, err := s.readingDecisionConfig(ctx)
	if err != nil {
		return nil, err
	}
	// 场景为空 = 不判定；只接受 TypeSafe（Jev / System One）提供商。
	if !configured || cfg.Provider != ai.ProviderTypeSafe {
		return nil, nil
	}
	// 正文先去标签再截断：避免 HTML 标签噪声挤占 4000 rune 预算、干扰判定。
	// truncateRunes 会在截断时追加省略号，这里留 1 位余量，确保送判正文 ≤4000 rune。
	trimmed := truncateRunes(strings.TrimSpace(ai.HTMLToText(content)), decisionTruncateRunes-1)
	reqCtx, cancel := context.WithTimeout(ctx, decisionCallTimeout)
	defer cancel()

	target := aiTargetURL(cfg)
	httpClient := s.aiHTTPClient(ctx, target, 0)
	provider, err := ai.NewTypeSafeProvider(cfg.APIKey, cfg.BaseURL, cfg.Model, httpClient)
	if err != nil {
		return nil, err
	}
	provider.SetProxyLabel(s.aiProxyLabel(ctx, target, 0))

	// 唯一画像来源 = 自动生成的 learned（想看 / 不想看两面）：并入 state，问题 instructions 再带一遍。
	state := map[string]any{
		"title":   title,
		"content": trimmed,
		"learned": learned,
	}
	topics := SplitInterestTopics(learned)
	questions := buildDecisionTypeSafeQuestionsWithCatalog(learned, topics, tags)
	resp, err := provider.Ask(reqCtx, state, questions)
	if err != nil {
		return nil, err
	}
	if resp == nil {
		return nil, fmt.Errorf("TypeSafe 返回空响应")
	}
	return composeReadingDecisionWithCatalog(resp.Answers, cfg.Model, topics, tags), nil
}

// ReadingDecisionSceneReady 阅读判定场景是否解析得到 TypeSafe 提供商（场景为空视为未就绪，不判定）。
// 画像是否为空由触发侧再判。
func (s *aiService) ReadingDecisionSceneReady(ctx context.Context) bool {
	cfg, configured, err := s.readingDecisionConfig(ctx)
	if err != nil || !configured {
		return false
	}
	return cfg.Provider == ai.ProviderTypeSafe
}

// listPrefixRe 行首列表前缀：数字编号（1. / 12)）或项目符号（- / •）。
var listPrefixRe = regexp.MustCompile(`^\d+\s*[.)]\s*`)

// SplitInterestTopics 从自动画像 learned 的「想看」部分拆主题清单（判定多问一个 choice 用）。
// learned 含「想看 / 不想看」分段时只取想看部分；旧格式无分段头的纯文本按整段想看处理。
// 按行拆：trim、去行首列表前缀（- / • / 数字编号）、每条 ≤40 字、最多 8 条、去空去重。
func SplitInterestTopics(learned string) []string {
	positive, _ := parseLearnedSections(learned)
	topics := make([]string, 0, 8)
	seen := make(map[string]struct{})
	for _, line := range positive {
		t := strings.TrimSpace(line)
		if t == "" {
			continue
		}
		t = strings.TrimPrefix(t, "-")
		t = strings.TrimPrefix(t, "•")
		t = strings.TrimSpace(t)
		t = listPrefixRe.ReplaceAllString(t, "")
		t = strings.TrimSpace(t)
		if t == "" {
			continue
		}
		if runes := []rune(t); len(runes) > 40 {
			t = string(runes[:40])
		}
		if _, ok := seen[t]; ok {
			continue
		}
		seen[t] = struct{}{}
		topics = append(topics, t)
		if len(topics) >= 8 {
			break
		}
	}
	return topics
}

func buildDecisionTypeSafeQuestionsWithCatalog(learned string, topics []string, tags []DecisionTagOption) map[string]ai.SystemOneQuestion {
	profileBlock := strings.TrimSpace(learned)
	questions := map[string]ai.SystemOneQuestion{
		"want": {
			Type: "score",
			Instructions: "结合读者画像判断这篇文章的阅读价值。读者画像（自动从阅读记录归纳，含想看 / 不想看两面）：\n" + profileBlock + "\n" +
				"criteria 从低到高：不想看 / 可有可无 / 想读 / 必读；命中「不想看」部分的内容判低。",
			Criteria: []string{"不想看", "可有可无", "想读", "必读"},
		},
		"skip": {
			Type:         "noul",
			Instructions: "这篇内容是否命中读者画像『不想看』部分描述的内容。电平越高=越命中；命中「不想看」部分的内容判高。",
		},
	}
	if len(topics) >= 2 {
		criteria := make(map[string]string, len(topics)+1)
		for i, topic := range topics {
			criteria[fmt.Sprintf("t%d", i)] = topic
		}
		criteria["none"] = "以上都不是 / 主要是其他内容"
		questions["topic"] = ai.SystemOneQuestion{
			Type:         "choice",
			Instructions: "这篇文章最贴合画像「想看」里的哪一条主题？都不贴合选 none。",
			Criteria:     criteria,
		}
	}
	if len(tags) > 0 {
		criteria := make(map[string]string, len(tags)+1)
		for i, tag := range tags {
			label := tag.Name
			if desc := strings.TrimSpace(tag.Description); desc != "" {
				label += "：" + desc
			}
			criteria[fmt.Sprintf("g%d", i)] = truncateRunes(label, 80)
		}
		criteria["none"] = "都不匹配 / 不确定（不要造新标签）"
		questions["tag"] = ai.SystemOneQuestion{
			Type: "choice",
			Instructions: "若文章主题明确匹配以下已有受控标签中的一个，选最贴切的一个；都不贴切选 none。" +
				"只能从给定标签里选，不要创造新标签。",
			Criteria: criteria,
		}
	}
	return questions
}

// composeReadingDecision 从 System One 答案归一出 want / skipProb / confidence / model / topic（旧签名，无标签池）。
func composeReadingDecision(answers map[string]ai.SystemOneAnswer, model string, topics []string) *ReadingDecisionScore {
	return composeReadingDecisionWithCatalog(answers, model, topics, nil)
}

func composeReadingDecisionWithCatalog(answers map[string]ai.SystemOneAnswer, model string, topics []string, tags []DecisionTagOption) *ReadingDecisionScore {
	wantAns := answers["want"]
	skipAns := answers["skip"]
	topicAns := answers["topic"]
	tagAns := answers["tag"]
	tagName := ""
	if len(tags) > 0 {
		tagName = parseTagChoice(tags, tagAns.Choice)
	}
	return &ReadingDecisionScore{
		Want:       clamp01(wantFromAnswer(wantAns)),
		SkipProb:   clamp01(noulOf(skipAns)),
		Confidence: decisionConfidence(wantAns, skipAns),
		Model:      model,
		Topic:      parseTopicChoice(topics, topicAns.Choice),
		Tag:        tagName,
	}
}

func parseTagChoice(tags []DecisionTagOption, choice string) string {
	choice = strings.TrimSpace(choice)
	if choice == "" || choice == "none" || !strings.HasPrefix(choice, "g") {
		return ""
	}
	idx, err := strconv.Atoi(strings.TrimPrefix(choice, "g"))
	if err != nil || idx < 0 || idx >= len(tags) {
		return ""
	}
	return strings.TrimSpace(tags[idx].Name)
}

// parseTopicChoice 解析 topic choice 答案：none / 越界 / 非法 key 都返回空串。
func parseTopicChoice(topics []string, choice string) string {
	choice = strings.TrimSpace(choice)
	if choice == "" || choice == "none" {
		return ""
	}
	if !strings.HasPrefix(choice, "t") {
		return ""
	}
	idx, err := strconv.Atoi(strings.TrimPrefix(choice, "t"))
	if err != nil || idx < 0 || idx >= len(topics) {
		return ""
	}
	return topics[idx]
}

// wantFromAnswer 取 want 分值：
//  1. 有 probabilities 时按 Σ p_i·i/(n-1) 概率加权（再按概率和归一）；
//  2. 取不到分布时按 score 归一兜底（score/(n-1)，n 取 legend 档位数，缺省 4）。
func wantFromAnswer(ans ai.SystemOneAnswer) float64 {
	if len(ans.Probabilities) > 0 {
		n := decisionCriteriaCount(ans)
		if n > 1 {
			var sum, weighted float64
			for k, p := range ans.Probabilities {
				idx, err := strconv.Atoi(k)
				if err != nil {
					continue
				}
				sum += p
				weighted += p * float64(idx) / float64(n-1)
			}
			if sum > 0 {
				return weighted / sum
			}
		}
	}
	if ans.Score != nil {
		n := decisionCriteriaCount(ans)
		if n > 1 {
			return clamp01(*ans.Score / float64(n-1))
		}
		return clamp01(*ans.Score)
	}
	return 0
}

// decisionCriteriaCount 从 legend 档位键推断档位数；legend 缺失按 want 问题的 4 档兜底。
func decisionCriteriaCount(ans ai.SystemOneAnswer) int {
	if len(ans.Legend) > 0 {
		n := 0
		for k := range ans.Legend {
			if idx, err := strconv.Atoi(k); err == nil && idx+1 > n {
				n = idx + 1
			}
		}
		if n > 1 {
			return n
		}
	}
	return 4
}

// decisionConfidence 取两次答案里有值的那个置信度：优先 want，其次 skip。
func decisionConfidence(want, skip ai.SystemOneAnswer) float64 {
	if want.Confidence != nil {
		return *want.Confidence
	}
	if skip.Confidence != nil {
		return *skip.Confidence
	}
	return 0
}

// clamp01 把概率/分值夹到 0..1。
func clamp01(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}
