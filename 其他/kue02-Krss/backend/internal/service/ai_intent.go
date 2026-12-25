package service

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"krss/backend/internal/service/ai"
)

// 意图判定（filters 条件 field=intent）的阈值与截断：质量场景为 TypeSafe 时走 Jev，
// 否则回退普通聊天模型（自动化场景，与 ai_relevance 同源）。
const (
	// intentMatchThreshold noul 电平 ≥ 该值才算「符合意图」（边界值 0.59 不命中 / 0.6 命中，单测锁定）。
	intentMatchThreshold = 0.6
	// intentContentMaxRunes 送给模型的正文截断上限（与设计稿 §2 一致：≤4000 rune）。
	intentContentMaxRunes = 4000
	// intentJudgeTimeout 单次意图判定超时（与 aiJudgeTimeout 同档 20s）。
	intentJudgeTimeout = 20 * time.Second
)

// IntentUsesJev 当前 intent 判定是否走 TypeSafe（Jev）路径：与 JudgeIntent 的分支条件同一口径，
// 供过滤引擎按路径套用不同的正文门槛与额度（Jev 不套 400 字门槛、额度更宽）。
func (s *aiService) IntentUsesJev(ctx context.Context) bool {
	cfg, err := s.getAIConfigForScene(ctx, SceneQuality)
	return err == nil && cfg.Provider == ai.ProviderTypeSafe
}

// JudgeIntent 判定「这篇内容是否符合这段意图描述（含排除边界）」。
// 场景 quality 配 TypeSafe 时走 Jev noul 问题；否则回退普通聊天模型 Complete + YES/NO 解析。
// 失败/超时一律返回 err，规则侧按不命中处理（fail open，绝不误静音）。
func (s *aiService) JudgeIntent(ctx context.Context, title, content, intentText string) (bool, float64, error) {
	intentText = strings.TrimSpace(intentText)
	if intentText == "" {
		return false, 0, errors.New("empty intent")
	}
	// 正文先去标签再截断（与 ai_relevance 的 judgeContent 同口径，避免 HTML 标签噪声干扰判定）。
	plain := strings.TrimSpace(ai.HTMLToText(content))
	// truncateRunes 截断时会追加省略号，留 1 位余量，保证送判正文 ≤4000 rune。
	trimmed := truncateRunes(plain, intentContentMaxRunes-1)
	reqCtx, cancel := context.WithTimeout(ctx, intentJudgeTimeout)
	defer cancel()

	// 质量场景配成 TypeSafe（Jev）时走类型化 noul 判定；否则回退普通聊天模型。
	if cfg, err := s.getAIConfigForScene(ctx, SceneQuality); err == nil && cfg.Provider == ai.ProviderTypeSafe {
		return s.judgeIntentTypeSafe(reqCtx, cfg, title, trimmed, intentText)
	}
	// 回退与 ai_relevance 同源：Chat 补全走自动化场景（SceneAutomation，见 Complete）。
	cfg, err := s.getAIConfigForScene(ctx, SceneAutomation)
	if err != nil {
		return false, 0, err
	}
	return s.judgeIntentModel(reqCtx, cfg, title, trimmed, intentText)
}

// judgeIntentTypeSafe 用 TypeSafe（Jev / System One）判定：一次 Ask 一个 noul 问题。
// state 带标题、正文、意图句；noul 电平越高=越符合意图。confidence 取答案自带的置信度，缺省回落到电平。
func (s *aiService) judgeIntentTypeSafe(ctx context.Context, cfg ai.Config, title, content, intentText string) (bool, float64, error) {
	target := aiTargetURL(cfg)
	httpClient := s.aiHTTPClient(ctx, target, 0)
	provider, err := ai.NewTypeSafeProvider(cfg.APIKey, cfg.BaseURL, cfg.Model, httpClient)
	if err != nil {
		return false, 0, err
	}
	provider.SetProxyLabel(s.aiProxyLabel(ctx, target, 0))

	state := map[string]any{"title": title, "content": content, "intent": intentText}
	questions := map[string]ai.SystemOneQuestion{
		"match": {
			Type: "noul",
			Instructions: "这篇内容是否符合这段意图描述（意图句里写明的排除边界也要遵守）。" +
				"电平越高=越符合；不符合、或命中排除条件给低电平。",
		},
	}
	resp, err := provider.Ask(ctx, state, questions)
	if err != nil {
		return false, 0, err
	}
	if resp == nil {
		return false, 0, fmt.Errorf("TypeSafe 返回空响应")
	}
	answer := resp.Answers["match"]
	level := noulOf(answer)
	confidence := level
	if answer.Confidence != nil {
		confidence = *answer.Confidence
	}
	return level >= intentMatchThreshold, confidence, nil
}

// judgeIntentModel 用普通聊天模型（openai / anthropic / compatible）判定：意图提示词 + YES/NO 解析。
// 解析不出来返回 err（不猜）；聊天模型不给置信度，confidence 回落 0。
func (s *aiService) judgeIntentModel(ctx context.Context, cfg ai.Config, title, content, intentText string) (bool, float64, error) {
	provider, err := s.newAIProvider(ctx, 0, cfg)
	if err != nil {
		return false, 0, err
	}
	systemPrompt := ai.GetIntentJudgePrompt(intentText)
	input := "标题：" + title + "\n正文：\n" + content
	raw, err := provider.Complete(ctx, systemPrompt, input)
	if err != nil {
		return false, 0, err
	}
	matched, ok := parseRelevanceAnswer(raw)
	if !ok {
		return false, 0, fmt.Errorf("intent answer unparseable: %s", truncateRunes(strings.TrimSpace(raw), 40))
	}
	return matched, 0, nil
}
