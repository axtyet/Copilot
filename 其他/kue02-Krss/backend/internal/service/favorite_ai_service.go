package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
)

// 收藏 AI 译文 / 摘要复用宿主 AI 服务的配置、模型与语言设置；结果按收藏 + 语言落缓存，
// 输入纯文本哈希（source_hash）一致且非 force 时直接返回缓存，原文变化后自动失效重算。

var (
	// ErrFavoriteAINotConfigured 未配置可用 AI 模型（handler 映射 400）。
	ErrFavoriteAINotConfigured = errors.New("AI 未配置可用模型")
	// ErrFavoriteAIUpstream AI 上游调用 / 解析失败（handler 映射 502）。
	ErrFavoriteAIUpstream = errors.New("AI 调用失败")
)

// favoriteAIClient 收藏 AI 依赖的宿主 AI 最小子集（纯文本补全 + 语言 + 模型就绪判断）。
type favoriteAIClient interface {
	Complete(ctx context.Context, systemPrompt, content string) (string, error)
	GetSummaryLanguage(ctx context.Context) string
	ModelName(ctx context.Context) string
}

// FavoriteAITranslationResult 译文接口响应。
type FavoriteAITranslationResult struct {
	TranslatedTitle   string `json:"translatedTitle"`
	TranslatedSummary string `json:"translatedSummary"`
	TranslatedContent string `json:"translatedContent"`
}

// FavoriteAISummaryResult 摘要接口响应。
type FavoriteAISummaryResult struct {
	Summary string `json:"summary"`
}

// FavoriteAIView 收藏 AI 缓存只读视图（GET 接口，不触发生成）。
type FavoriteAIView struct {
	TranslatedTitle   string `json:"translatedTitle"`
	TranslatedSummary string `json:"translatedSummary"`
	TranslatedContent string `json:"translatedContent"`
	Summary           string `json:"summary"`
	SourceHash        string `json:"sourceHash"`
}

// WithAIService 注入宿主 AI 服务。
func (s *favoriteService) WithAIService(ai favoriteAIClient) *favoriteService {
	s.ai = ai
	return s
}

// WithFavoriteAIRepo 注入收藏 AI 缓存仓储。
func (s *favoriteService) WithFavoriteAIRepo(repo repository.FavoriteAIRepository) *favoriteService {
	s.aiRepo = repo
	return s
}

// TranslateFavorite 翻译一条收藏（标题 / 摘要 / 正文）；缓存命中且原文未变直接返回。
func (s *favoriteService) TranslateFavorite(ctx context.Context, favoriteID int64, force bool) (FavoriteAITranslationResult, error) {
	item, err := s.repo.GetByID(ctx, favoriteID)
	if err != nil {
		return FavoriteAITranslationResult{}, ErrFavoriteNotFound
	}
	language := s.aiLanguage(ctx)
	plain := s.favoritePlainText(ctx, item)
	sourceHash := favoriteContentHash(item.Title, item.Summary, plain)

	if !force && s.aiRepo != nil {
		if cached, err := s.aiRepo.GetTranslation(ctx, item.ID, language); err == nil && cached != nil && cached.SourceHash == sourceHash {
			return FavoriteAITranslationResult{
				TranslatedTitle:   cached.Title,
				TranslatedSummary: cached.Summary,
				TranslatedContent: cached.Content,
			}, nil
		}
	}
	if err := s.aiReady(ctx); err != nil {
		return FavoriteAITranslationResult{}, err
	}
	raw, err := s.ai.Complete(ctx, favoriteTranslateSystemPrompt(language), favoriteTranslateUserInput(item.Title, item.Summary, plain))
	if err != nil {
		return FavoriteAITranslationResult{}, fmt.Errorf("%w: %v", ErrFavoriteAIUpstream, err)
	}
	parsed, err := parseFavoriteAIJSON(raw, "title", "summary", "content")
	if err != nil {
		return FavoriteAITranslationResult{}, fmt.Errorf("%w: %v", ErrFavoriteAIUpstream, err)
	}
	if s.aiRepo != nil {
		_ = s.aiRepo.SaveTranslation(ctx, item.ID, language, sourceHash, parsed["title"], parsed["summary"], parsed["content"])
	}
	return FavoriteAITranslationResult{
		TranslatedTitle:   parsed["title"],
		TranslatedSummary: parsed["summary"],
		TranslatedContent: parsed["content"],
	}, nil
}

// SummarizeFavorite 总结一条收藏；优先使用已缓存译文作为输入，否则用原文。
func (s *favoriteService) SummarizeFavorite(ctx context.Context, favoriteID int64, force bool) (FavoriteAISummaryResult, error) {
	item, err := s.repo.GetByID(ctx, favoriteID)
	if err != nil {
		return FavoriteAISummaryResult{}, ErrFavoriteNotFound
	}
	language := s.aiLanguage(ctx)

	var title, summary, plain string
	preferTranslation := false
	if s.aiRepo != nil {
		if cached, err := s.aiRepo.GetTranslation(ctx, item.ID, language); err == nil && cached != nil &&
			(strings.TrimSpace(cached.Title) != "" || strings.TrimSpace(cached.Summary) != "" || strings.TrimSpace(cached.Content) != "") {
			title, summary, plain = cached.Title, cached.Summary, cached.Content
			preferTranslation = true
		}
	}
	if !preferTranslation {
		plain = s.favoritePlainText(ctx, item)
		title, summary = item.Title, item.Summary
	}
	sourceHash := favoriteContentHash(title, summary, plain)

	if !force && s.aiRepo != nil {
		if cached, err := s.aiRepo.GetSummary(ctx, item.ID, language); err == nil && cached != nil && cached.SourceHash == sourceHash {
			return FavoriteAISummaryResult{Summary: cached.Summary}, nil
		}
	}
	if err := s.aiReady(ctx); err != nil {
		return FavoriteAISummaryResult{}, err
	}
	raw, err := s.ai.Complete(ctx, favoriteSummarizeSystemPrompt(language), favoriteSummarizeUserInput(title, summary, plain))
	if err != nil {
		return FavoriteAISummaryResult{}, fmt.Errorf("%w: %v", ErrFavoriteAIUpstream, err)
	}
	parsed, err := parseFavoriteAIJSON(raw, "summary")
	if err != nil {
		return FavoriteAISummaryResult{}, fmt.Errorf("%w: %v", ErrFavoriteAIUpstream, err)
	}
	if s.aiRepo != nil {
		_ = s.aiRepo.SaveSummary(ctx, item.ID, language, sourceHash, parsed["summary"])
	}
	return FavoriteAISummaryResult{Summary: parsed["summary"]}, nil
}

// GetFavoriteAI 只读缓存：不触发生成；无缓存返回空字段。
func (s *favoriteService) GetFavoriteAI(ctx context.Context, favoriteID int64) (FavoriteAIView, error) {
	item, err := s.repo.GetByID(ctx, favoriteID)
	if err != nil {
		return FavoriteAIView{}, ErrFavoriteNotFound
	}
	language := s.aiLanguage(ctx)
	view := FavoriteAIView{}
	if s.aiRepo != nil {
		if tr, err := s.aiRepo.GetTranslation(ctx, item.ID, language); err == nil && tr != nil {
			view.TranslatedTitle, view.TranslatedSummary, view.TranslatedContent = tr.Title, tr.Summary, tr.Content
			view.SourceHash = tr.SourceHash
		}
		if sm, err := s.aiRepo.GetSummary(ctx, item.ID, language); err == nil && sm != nil {
			view.Summary = sm.Summary
			view.SourceHash = sm.SourceHash
		}
	}
	return view, nil
}

func (s *favoriteService) aiReady(ctx context.Context) error {
	if s.ai == nil {
		return ErrFavoriteAINotConfigured
	}
	if strings.TrimSpace(s.ai.ModelName(ctx)) == "" {
		return ErrFavoriteAINotConfigured
	}
	return nil
}

func (s *favoriteService) aiLanguage(ctx context.Context) string {
	if s.ai == nil {
		return "zh-CN"
	}
	if lang := strings.TrimSpace(s.ai.GetSummaryLanguage(ctx)); lang != "" {
		return lang
	}
	return "zh-CN"
}

// favoritePlainText 取收藏正文纯文本：优先条目自带 Content，其次详情解析结果；去掉 HTML 标签并截断。
func (s *favoriteService) favoritePlainText(ctx context.Context, item model.Favorite) string {
	html := strings.TrimSpace(item.Content)
	if html == "" {
		if resolved, err := s.ResolveContent(ctx, item.ID); err == nil {
			html = strings.TrimSpace(resolved.Content)
		}
	}
	plain := structurlessHTMLText(html)
	const maxRunes = 12000
	runes := []rune(plain)
	if len(runes) > maxRunes {
		plain = string(runes[:maxRunes])
	}
	return plain
}

// favoriteContentHash 计算输入纯文本的 sha256，作为缓存失效依据。
func favoriteContentHash(title, summary, content string) string {
	sum := sha256.Sum256([]byte(title + "\x00" + summary + "\x00" + content))
	return hex.EncodeToString(sum[:])
}

func favoriteTranslateSystemPrompt(language string) string {
	return "你是专业翻译。把用户给出的收藏标题、摘要、正文翻译成目标语言「" + language + "」。" +
		"忠实保留原意与原文链接 / 作者信息；不要补充原文没有的内容，不要使用 Markdown 或代码围栏。" +
		"只输出一个 JSON 对象，字段为 title、summary、content，分别对应译文标题、译文摘要、译文正文；" +
		"原文缺失的部分对应字段留空字符串。"
}

func favoriteTranslateUserInput(title, summary, content string) string {
	payload := map[string]string{"title": title, "summary": summary, "content": content}
	raw, _ := json.Marshal(payload)
	return string(raw)
}

func favoriteSummarizeSystemPrompt(language string) string {
	return "你是内容总结助手。根据用户给出的收藏标题、摘要、正文，用目标语言「" + language +
		"」写一段简洁、准确的摘要，保留关键信息，不堆砌原文；不要使用 Markdown。" +
		"只输出一个 JSON 对象，字段为 summary（摘要正文）。"
}

func favoriteSummarizeUserInput(title, summary, content string) string {
	payload := map[string]string{"title": title, "summary": summary, "content": content}
	raw, _ := json.Marshal(payload)
	return string(raw)
}

// parseFavoriteAIJSON 从模型输出里解析指定字段为字符串；容忍代码围栏与前后多余文字。
func parseFavoriteAIJSON(raw string, fields ...string) (map[string]string, error) {
	out := make(map[string]string, len(fields))
	for _, f := range fields {
		out[f] = ""
	}
	raw = strings.TrimSpace(raw)
	// 去掉 ```json ... ``` 围栏。
	if strings.HasPrefix(raw, "```") {
		if idx := strings.Index(raw, "\n"); idx >= 0 {
			raw = raw[idx+1:]
		}
		raw = strings.TrimSuffix(strings.TrimSpace(raw), "```")
	}
	start := strings.Index(raw, "{")
	end := strings.LastIndex(raw, "}")
	if start < 0 || end <= start {
		return nil, errors.New("未返回有效 JSON")
	}
	var decoded map[string]any
	if err := json.Unmarshal([]byte(raw[start:end+1]), &decoded); err != nil {
		return nil, err
	}
	for _, f := range fields {
		if v, ok := decoded[f]; ok {
			if s, ok := v.(string); ok {
				out[f] = strings.TrimSpace(s)
			}
		}
	}
	return out, nil
}
