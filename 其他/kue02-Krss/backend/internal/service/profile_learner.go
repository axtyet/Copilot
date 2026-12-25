package service

import (
	"context"
	"fmt"
	"regexp"
	"strings"
	"sync"
	"time"

	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

// 行为偏好归纳（推荐视图 v1 · P）的边界：两类样本各取 ≤20；归纳结果 ≤200 字（learned 设置键 ≤300 字上限）；
// 画像同时包含「想看 / 不想看」两面；learned 超过 24h 且有更新信号才重学；归纳失败不动旧值。
const (
	profileLearnSampleLimit = 20
	profileLearnMaxChars    = 200
	profileLearnMaxLines    = 8
	profileLearnMaxPerSide  = 4
	profileLearnFreshness   = 24 * time.Hour
	profileLearnBgTimeout   = 60 * time.Second
	profileLearnCooldown    = 2 * time.Minute
)

var (
	learnedNegativeHeaderRe = regexp.MustCompile(`^(?:\*\*)?(不想看|不感兴趣|不喜欢|避开|反感|排斥|排除)(?:\*\*)?\s*[:：]\s*(.*)$`)
	learnedPositiveHeaderRe = regexp.MustCompile(`^(?:\*\*)?(想看|感兴趣|兴趣|喜欢看|喜欢的|喜欢|偏好|爱看)(?:\*\*)?\s*[:：]\s*(.*)$`)
	learnedExactNegHeaderRe = regexp.MustCompile(`^(?:\*\*)?(不想看|不感兴趣|不喜欢|避开|反感)(?:\*\*)?$`)
	learnedExactPosHeaderRe = regexp.MustCompile(`^(?:\*\*)?(想看|感兴趣|兴趣|喜欢|偏好)(?:\*\*)?$`)
)

// LearnProfileResult 一次行为偏好归纳的结果。
type LearnProfileResult struct {
	Learned   string
	LearnedAt string
	Positive  int
	Negative  int
}

// ProfileLearner 从阅读行为归纳偏好画像。
type ProfileLearner interface {
	// LearnReadingProfile 带 24h / 新信号门槛（rescore 自动学习 best-effort 用）。
	LearnReadingProfile(ctx context.Context) (*LearnProfileResult, error)
	// LearnReadingProfileNow 绕过门槛强制归纳（手动「重新生成」/ai/reading-profile/learn 用）。
	LearnReadingProfileNow(ctx context.Context) (*LearnProfileResult, error)
	// TriggerLearnIfNeeded 进入推荐视图且无画像但有信号时后台触发一次（带 in-flight / 冷却去重）。
	TriggerLearnIfNeeded(ctx context.Context)
}

// profileStore 画像设置窄接口（只读写自动生成的 learned 段）。
type profileStore interface {
	GetReadingProfile(ctx context.Context) (*ReadingProfile, error)
	SetReadingProfileLearned(ctx context.Context, learned, learnedAt string) error
}

// profileCompleter 聊天模型窄接口（走「推荐 · 画像生成」场景，与自动化/质量打分解耦）。
type profileCompleter interface {
	CompleteRecommendProfile(ctx context.Context, systemPrompt, content string) (string, error)
}

// profileEntryRepository 归纳样本与最新信号的窄接口。
type profileEntryRepository interface {
	ListRecentFeedbackSamples(ctx context.Context, positiveLimit, negativeLimit int) ([]repository.FeedbackSample, error)
	LatestFeedbackSignalAt(ctx context.Context) (*time.Time, error)
}

type profileLearnerService struct {
	store     profileStore
	entries   profileEntryRepository
	completer profileCompleter

	mu          sync.Mutex
	inFlight    bool
	lastAttempt time.Time
}

// NewProfileLearner 建行为偏好归纳器；依赖都用窄接口，便于黑盒单测替身。
func NewProfileLearner(store profileStore, entries profileEntryRepository, completer profileCompleter) ProfileLearner {
	return &profileLearnerService{store: store, entries: entries, completer: completer}
}

// LearnReadingProfile 按门槛判断是否需要重学；不需要重学时原样返回当前 learned；
// 需要则取样本 → 模型归纳 → 落库 learned 段。归纳 / 落库失败返回错误，不动旧值。
func (s *profileLearnerService) LearnReadingProfile(ctx context.Context) (*LearnProfileResult, error) {
	profile, err := s.store.GetReadingProfile(ctx)
	if err != nil {
		return nil, err
	}
	latest, err := s.entries.LatestFeedbackSignalAt(ctx)
	if err != nil {
		return nil, err
	}
	if !profileNeedsLearning(profile, latest) {
		return &LearnProfileResult{Learned: profile.Learned, LearnedAt: profile.LearnedAt}, nil
	}
	return s.runLearn(ctx)
}

// LearnReadingProfileNow 绕过 24h / 新信号门槛，立即取样本归纳并落库。
func (s *profileLearnerService) LearnReadingProfileNow(ctx context.Context) (*LearnProfileResult, error) {
	return s.runLearn(ctx)
}

// TriggerLearnIfNeeded 在进入推荐视图且无画像时后台尝试学习一次；in-flight / 冷却去重，失败只记日志。
func (s *profileLearnerService) TriggerLearnIfNeeded(ctx context.Context) {
	s.mu.Lock()
	if s.inFlight || time.Since(s.lastAttempt) < profileLearnCooldown {
		s.mu.Unlock()
		return
	}
	s.inFlight = true
	s.lastAttempt = time.Now()
	s.mu.Unlock()

	go func() {
		defer func() {
			s.mu.Lock()
			s.inFlight = false
			s.mu.Unlock()
		}()
		bg, cancel := context.WithTimeout(context.WithoutCancel(ctx), profileLearnBgTimeout)
		defer cancel()
		if _, err := s.LearnReadingProfile(bg); err != nil {
			logger.Warn("reading profile auto learn failed", "module", "service", "action", "learn", "resource", "reading_profile", "result", "failed", "error", err)
		}
	}()
}

// runLearn 取样本 → 模型归纳 → 落库 learned 段；无样本返回 ErrInvalid；归纳 / 落库失败不动旧值。
func (s *profileLearnerService) runLearn(ctx context.Context) (*LearnProfileResult, error) {
	samples, err := s.entries.ListRecentFeedbackSamples(ctx, profileLearnSampleLimit, profileLearnSampleLimit)
	if err != nil {
		return nil, err
	}
	var positive, negative []repository.FeedbackSample
	for _, sample := range samples {
		if sample.Positive {
			positive = append(positive, sample)
		} else {
			negative = append(negative, sample)
		}
	}
	if len(positive) == 0 && len(negative) == 0 {
		return nil, ErrInvalid
	}

	learned, err := s.summarize(ctx, positive, negative)
	if err != nil {
		return nil, err
	}
	learnedAt := time.Now().UTC().Format(time.RFC3339)
	if err := s.store.SetReadingProfileLearned(ctx, learned, learnedAt); err != nil {
		return nil, err
	}
	return &LearnProfileResult{Learned: learned, LearnedAt: learnedAt, Positive: len(positive), Negative: len(negative)}, nil
}

// profileNeedsLearning 重学门槛：无任何反馈信号不学；learned_at 为空 / 不可解析直接学；
// 24h 内不学；超过 24h 且最新信号晚于 learned_at 才重学。
func profileNeedsLearning(profile *ReadingProfile, latest *time.Time) bool {
	if latest == nil {
		return false
	}
	if strings.TrimSpace(profile.LearnedAt) == "" {
		return true
	}
	t, err := time.Parse(time.RFC3339, profile.LearnedAt)
	if err != nil {
		return true
	}
	if time.Since(t) < profileLearnFreshness {
		return false
	}
	return latest.After(t)
}

// summarize 把两类样本拼成提示词，调聊天模型归纳「想看 / 不想看」画像；返回规范化后的文本（≤200 字）。
func (s *profileLearnerService) summarize(ctx context.Context, positive, negative []repository.FeedbackSample) (string, error) {
	system := "你是读者阅读画像助手。根据用户最近的正例（星标 / 读完 / 感兴趣）与负例（静音 / 折叠 / 不感兴趣）的文章，" +
		"归纳用户同时包含「想看」与「不想看」两面的中文阅读画像。\n" +
		"严格按以下格式输出：\n" +
		"想看：\n- 2–4 条，每条 ≤20 字，写用户偏好的主题 / 领域 / 内容类型\n" +
		"不想看：\n- 1–3 条，每条 ≤20 字，写用户想避开的内容 / 营销 / 标题党等\n" +
		"总字数 ≤200 字。只输出画像本身，不要解释、不要编号、不要额外标题。"
	content := buildSamplesPrompt(positive, negative)
	raw, err := s.completer.CompleteRecommendProfile(ctx, system, content)
	if err != nil {
		return "", err
	}
	learned := normalizeLearned(raw)
	if learned == "" {
		return "", ErrInvalid
	}
	return learned, nil
}

// buildSamplesPrompt 拼正例 / 负例清单；负例附命中规则名（能拿到 filter_name 就拿）。
func buildSamplesPrompt(positive, negative []repository.FeedbackSample) string {
	var b strings.Builder
	b.WriteString("【正例：星标 / 读完 / 感兴趣】\n")
	if len(positive) == 0 {
		b.WriteString("（无）\n")
	}
	for i, sample := range positive {
		fmt.Fprintf(&b, "%d. 《%s》%s\n", i+1, sample.Title, sample.FeedTitle)
	}
	b.WriteString("\n【负例：静音 / 折叠 / 不感兴趣】\n")
	if len(negative) == 0 {
		b.WriteString("（无）\n")
	}
	for i, sample := range negative {
		fmt.Fprintf(&b, "%d. 《%s》%s", i+1, sample.Title, sample.FeedTitle)
		if strings.TrimSpace(sample.FilterName) != "" {
			fmt.Fprintf(&b, "（规则：%s）", sample.FilterName)
		}
		b.WriteString("\n")
	}
	return b.String()
}

// cleanLearnedLine 去行首编号 / 项目符号与空白。
func cleanLearnedLine(t string) string {
	t = strings.TrimSpace(t)
	t = strings.TrimPrefix(t, "-")
	t = strings.TrimPrefix(t, "•")
	t = listPrefixRe.ReplaceAllString(strings.TrimSpace(t), "")
	t = strings.TrimSpace(t)
	t = strings.TrimPrefix(t, "**")
	t = strings.TrimSuffix(t, "**")
	return strings.TrimSpace(t)
}

func appendLearnedLine(dst []string, seen map[string]struct{}, line string, max int) []string {
	line = cleanLearnedLine(line)
	if line == "" {
		return dst
	}
	if runes := []rune(line); len(runes) > 40 {
		line = string(runes[:40])
	}
	if _, ok := seen[line]; ok {
		return dst
	}
	if len(dst) >= max {
		return dst
	}
	seen[line] = struct{}{}
	return append(dst, line)
}

// parseLearnedSections 解析自动画像的两面：优先识别「想看 / 不想看」分段头；没有分段头的旧纯文本按「想看」处理。
func parseLearnedSections(text string) (positive, negative []string) {
	lines := strings.Split(strings.TrimSpace(text), "\n")
	seenPos := make(map[string]struct{})
	seenNeg := make(map[string]struct{})
	mode := "" // "", "pos", "neg"
	sawHeader := false
	for _, raw := range lines {
		t := strings.TrimSpace(raw)
		if t == "" {
			continue
		}
		headerCore := strings.TrimSpace(strings.Trim(t, "*"))
		if m := learnedExactNegHeaderRe.FindStringSubmatch(headerCore); m != nil {
			mode = "neg"
			sawHeader = true
			continue
		}
		if m := learnedExactPosHeaderRe.FindStringSubmatch(headerCore); m != nil {
			mode = "pos"
			sawHeader = true
			continue
		}
		if m := learnedNegativeHeaderRe.FindStringSubmatch(t); m != nil {
			mode = "neg"
			sawHeader = true
			if inline := strings.TrimSpace(m[2]); inline != "" {
				negative = appendLearnedLine(negative, seenNeg, inline, profileLearnMaxLines)
			}
			continue
		}
		if m := learnedPositiveHeaderRe.FindStringSubmatch(t); m != nil {
			mode = "pos"
			sawHeader = true
			if inline := strings.TrimSpace(m[2]); inline != "" {
				positive = appendLearnedLine(positive, seenPos, inline, profileLearnMaxLines)
			}
			continue
		}
		switch {
		case mode == "neg":
			negative = appendLearnedLine(negative, seenNeg, t, profileLearnMaxLines)
		case mode == "pos" || !sawHeader:
			positive = appendLearnedLine(positive, seenPos, t, profileLearnMaxLines)
		}
	}
	return positive, negative
}

func formatLearnedSections(positive, negative []string) string {
	var b strings.Builder
	if len(positive) > 0 {
		b.WriteString("想看：\n")
		for _, line := range positive {
			b.WriteString("- " + line + "\n")
		}
	}
	if len(negative) > 0 {
		b.WriteString("不想看：\n")
		for _, line := range negative {
			b.WriteString("- " + line + "\n")
		}
	}
	return strings.TrimSpace(b.String())
}

// normalizeLearned 清洗模型输出并规范化成「想看 / 不想看」两段，总字数 ≤200。
func normalizeLearned(raw string) string {
	positive, negative := parseLearnedSections(raw)
	if len(positive) > profileLearnMaxPerSide {
		positive = positive[:profileLearnMaxPerSide]
	}
	if len(negative) > profileLearnMaxPerSide {
		negative = negative[:profileLearnMaxPerSide]
	}
	if len(positive) == 0 && len(negative) == 0 {
		return ""
	}
	// 先按整行裁剪，确保控制在总字数上限内，避免截断半行或分段头。
	for len([]rune(formatLearnedSections(positive, negative))) > profileLearnMaxChars {
		if len(negative) > 0 {
			negative = negative[:len(negative)-1]
			continue
		}
		if len(positive) > 0 {
			positive = positive[:len(positive)-1]
			continue
		}
		break
	}
	out := formatLearnedSections(positive, negative)
	if runes := []rune(out); len(runes) > profileLearnMaxChars {
		out = string(runes[:profileLearnMaxChars])
	}
	return out
}
