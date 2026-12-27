package service

import (
	"context"
	"errors"
	"fmt"
	"html"
	"regexp"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

// TranscriptTranslationRequest 是启动字幕翻译的参数。
type TranscriptTranslationRequest struct {
	TargetLang string `json:"targetLang"` // 目标语言，默认 zh-CN
	Mode       string `json:"mode"`       // fast（翻译 / 免费极速或单遍）或 polished（AI 语境精翻）
}

const (
	translationStepPrepare   = "prepare_context"
	translationStepTranslate = "translate"
	translationStepPolish    = "polish"
	translationStepSave      = "save"
)

var translationTargetLangRe = regexp.MustCompile(`^[a-z]{2,3}(-[a-z0-9]{2,8})?$`)
var htmlTagRe = regexp.MustCompile(`<[^>]+>`)

func normalizeTranslationTargetLang(raw string) (string, error) {
	lang := strings.TrimSpace(strings.ToLower(strings.ReplaceAll(raw, "_", "-")))
	if lang == "" {
		lang = "zh-cn"
	}
	if !translationTargetLangRe.MatchString(lang) {
		return "", fmt.Errorf("%w: invalid target language", ErrInvalid)
	}
	switch lang {
	case "zh", "zh-cn", "zh-hans":
		return "zh-CN", nil
	case "zh-tw", "zh-hk", "zh-hant":
		return "zh-TW", nil
	}
	return lang, nil
}

func normalizeTranslationMode(raw string) string {
	mode := strings.ToLower(strings.TrimSpace(raw))
	if mode == "" {
		return PodcastTranslationModeFast
	}
	return mode
}

func (s *podcastTranscriptService) registerRunningTranslation(entryID int64, token string, cancel context.CancelFunc) {
	s.runningMu.Lock()
	defer s.runningMu.Unlock()
	if s.runningTranslations == nil {
		s.runningTranslations = make(map[int64]runningTranscriptJob)
	}
	s.runningTranslations[entryID] = runningTranscriptJob{token: token, cancel: cancel}
}

func (s *podcastTranscriptService) unregisterRunningTranslation(entryID int64, token string) {
	s.runningMu.Lock()
	defer s.runningMu.Unlock()
	if current, ok := s.runningTranslations[entryID]; ok && current.token == token {
		delete(s.runningTranslations, entryID)
	}
}

func (s *podcastTranscriptService) cancelRunningTranslation(entryID int64) bool {
	s.runningMu.Lock()
	current, ok := s.runningTranslations[entryID]
	if ok {
		delete(s.runningTranslations, entryID)
	}
	s.runningMu.Unlock()
	if ok && current.cancel != nil {
		current.cancel()
	}
	return ok
}

func (s *podcastTranscriptService) StartTranslation(ctx context.Context, entryID int64, req TranscriptTranslationRequest) (*model.PodcastTranscriptTranslationJob, error) {
	if entryID <= 0 {
		return nil, ErrInvalid
	}
	entry, err := s.getEntry(ctx, entryID)
	if err != nil {
		return nil, err
	}
	mode := normalizeTranslationMode(req.Mode)
	if mode != PodcastTranslationModeFast && mode != PodcastTranslationModePolished {
		return nil, fmt.Errorf("%w: mode must be fast or polished", ErrInvalid)
	}
	targetLang, err := normalizeTranslationTargetLang(req.TargetLang)
	if err != nil {
		return nil, err
	}
	transcripts, err := s.transcripts.ListTranscripts(ctx, entryID)
	if err != nil {
		return nil, err
	}
	active, _ := selectActiveTranscript(ctx, s.transcripts, entryID, transcripts)
	if active == nil || len(active.Segments) == 0 {
		return nil, fmt.Errorf("%w: episode has no transcript to translate", ErrTranscriptUnavailable)
	}
	if s.ai == nil {
		return nil, fmt.Errorf("%w: AI service is not configured", ErrTranscriptUnavailable)
	}
	fastReady, aiReady, modelName := s.ai.PodcastTranslationCapabilities(ctx)
	if mode == PodcastTranslationModePolished && !aiReady {
		return nil, fmt.Errorf("%w: AI model is not configured for polished translation", ErrTranscriptUnavailable)
	}
	if mode == PodcastTranslationModeFast && !fastReady && !aiReady {
		return nil, fmt.Errorf("%w: no free translate channel or AI model configured", ErrTranscriptUnavailable)
	}

	texts := make([]string, len(active.Segments))
	for i, seg := range active.Segments {
		texts[i] = strings.TrimSpace(seg.Text)
	}
	existing := make([]string, len(texts))
	// 取消保存的未完成译文（以及上一次失败任务留下的进度）作为续翻起点：非空句跳过不重译。
	if saved, serr := s.transcripts.GetTranslation(ctx, entryID, active.Source, targetLang, mode); serr == nil && saved != nil && !saved.Complete && len(saved.Segments) == len(texts) {
		for i, line := range saved.Segments {
			existing[i] = strings.TrimSpace(line)
		}
	}
	if previous, perr := s.transcripts.GetTranslationJob(ctx, entryID); perr == nil && previous != nil && previous.Status == "failed" &&
		previous.Source == active.Source && previous.TargetLang == targetLang && previous.Mode == mode && len(previous.Segments) == len(texts) {
		for i, line := range previous.Segments {
			if trimmed := strings.TrimSpace(line); trimmed != "" {
				existing[i] = trimmed
			}
		}
	}

	initialStep := translationStepTranslate
	if mode == PodcastTranslationModePolished {
		initialStep = translationStepPrepare
	}
	job := model.PodcastTranscriptTranslationJob{
		EntryID:    entryID,
		Status:     "processing",
		Source:     active.Source,
		TargetLang: targetLang,
		Mode:       mode,
		Step:       initialStep,
		Progress:   1,
		Model:      modelName,
		Segments:   existing,
		Token:      newTranscriptJobToken(),
	}
	claimed, err := s.transcripts.ClaimTranslationJob(ctx, job)
	if err != nil {
		return nil, err
	}
	if !claimed {
		return nil, ErrTranscriptBusy
	}
	now := time.Now()
	job.StartedAt = now
	job.UpdatedAt = now

	feedTitle := ""
	if entry.FeedID > 0 {
		if f, ferr := s.feeds.GetByID(ctx, entry.FeedID); ferr == nil {
			feedTitle = f.Title
		}
	}
	title := ""
	if entry.Title != nil {
		title = *entry.Title
	}
	description := podcastEntryDescription(entry)
	aiReq := PodcastSubtitleTranslationRequest{
		EntryID:        entryID,
		Title:          title,
		Show:           feedTitle,
		Description:    description,
		SourceLanguage: active.Language,
		TargetLang:     targetLang,
		Mode:           mode,
		Segments:       texts,
		Existing:       existing,
	}

	jobCtx, cancel := context.WithTimeout(context.Background(), transcriptJobTimeout)
	s.registerRunningTranslation(entryID, job.Token, cancel)
	go func() {
		defer cancel()
		defer s.unregisterRunningTranslation(entryID, job.Token)
		defer func() {
			if r := recover(); r != nil {
				logger.Error("podcast subtitle translation panic", "module", "service", "action", "translate_podcast", "resource", "transcript", "entry_id", entryID, "error", r)
				_ = s.transcripts.FailTranslationJob(context.Background(), entryID, job.Token, "subtitle translation panic")
			}
		}()
		s.runTranslation(jobCtx, entryID, job.Token, active.Source, targetLang, mode, aiReq)
	}()
	return &job, nil
}

func (s *podcastTranscriptService) runTranslation(
	ctx context.Context,
	entryID int64,
	token, source, targetLang, mode string,
	req PodcastSubtitleTranslationRequest,
) {
	lastStep := ""
	lastProgress := -1
	lastWriteAt := time.Time{}
	segments := make([]string, len(req.Segments))
	for i := range req.Existing {
		if i < len(segments) {
			segments[i] = strings.TrimSpace(req.Existing[i])
		}
	}
	onProgress := func(update PodcastSubtitleTranslationProgress) {
		if len(update.Segments) > 0 {
			segments = append(segments[:0], update.Segments...)
		}
		progress := progressForTranslationStep(update.Step, update.Done, update.Total)
		now := time.Now()
		changedStep := update.Step != lastStep
		changedProgress := progress > lastProgress || progress >= 100
		finishedStep := update.Total > 0 && update.Done >= update.Total
		// 译文快照不需要每次逐句回调都写库：步骤/百分比变化、本步收尾或超过 500ms 才落一次。
		if !changedStep && !changedProgress && !finishedStep && now.Sub(lastWriteAt) < 500*time.Millisecond {
			return
		}
		lastStep = update.Step
		lastProgress = progress
		lastWriteAt = now
		snapshot := append([]string(nil), segments...)
		_ = s.transcripts.UpdateTranslationJob(context.Background(), entryID, token, update.Step, progress, snapshot)
	}
	result, err := s.ai.TranslatePodcastSubtitles(ctx, req, onProgress)
	if err != nil {
		if ctx.Err() != nil {
			// 用户取消时仓库行已被标 cancelled（按 token 更新不会再动它）；超时则按本任务 token
			// 标 failed。不能不带 token 调 CancelTranslationJob，否则旧协程可能误取消刚续上的新任务。
			_ = s.transcripts.FailTranslationJob(context.Background(), entryID, token, "subtitle translation cancelled")
			return
		}
		_ = s.transcripts.FailTranslationJob(context.Background(), entryID, token, err.Error())
		return
	}
	lines := make([]string, len(req.Segments))
	for i := range req.Segments {
		if i < len(result.Segments) {
			lines[i] = strings.TrimSpace(result.Segments[i])
		}
		if lines[i] == "" {
			lines[i] = strings.TrimSpace(req.Segments[i])
		}
	}
	_ = s.transcripts.UpdateTranslationJob(context.Background(), entryID, token, translationStepSave, 96, lines)
	translation := model.PodcastTranscriptTranslation{
		EntryID:    entryID,
		Source:     source,
		TargetLang: targetLang,
		Mode:       mode,
		Segments:   lines,
		Text:       strings.Join(lines, "\n"),
		Provider:   result.Provider,
		Model:      result.Model,
		Complete:   true,
		UpdatedAt:  time.Now(),
	}
	if err := s.transcripts.CompleteTranslationJob(context.Background(), translation, token); err != nil {
		if errors.Is(err, repository.ErrTranscriptJobNotActive) {
			return
		}
		_ = s.transcripts.FailTranslationJob(context.Background(), entryID, token, err.Error())
		return
	}
	logger.Info("podcast subtitle translated", "module", "service", "action", "translate_podcast", "resource", "transcript", "result", "ok",
		"entry_id", entryID, "source", source, "mode", mode, "target_lang", targetLang, "segments", len(lines), "provider", result.Provider, "model", result.Model)
}

func progressForTranslationStep(step string, done, total int) int {
	if total <= 0 {
		total = 1
	}
	if done < 0 {
		done = 0
	}
	if done > total {
		done = total
	}
	ratio := float64(done) / float64(total)
	switch step {
	case translationStepPrepare:
		return 2 + int(ratio*6)
	case translationStepTranslate:
		return 8 + int(ratio*52)
	case translationStepPolish:
		return 60 + int(ratio*34)
	case translationStepSave:
		return 96
	default:
		return 1
	}
}

func (s *podcastTranscriptService) CancelTranslation(ctx context.Context, entryID int64, save bool) (*PodcastTranscriptStatus, error) {
	if entryID <= 0 {
		return nil, ErrInvalid
	}
	if _, err := s.getEntry(ctx, entryID); err != nil {
		return nil, err
	}
	var snapshot *model.PodcastTranscriptTranslationJob
	if save {
		job, err := s.transcripts.GetTranslationJob(ctx, entryID)
		if err != nil {
			return nil, err
		}
		if job != nil && job.Status == "processing" && hasNonEmptyTranslationSegment(job.Segments) {
			snapshot = job
		}
	}
	// 先把任务行标 cancelled，确保运行中的协程无法再 CompleteTranslationJob 覆盖取消结果。
	cancelled, err := s.transcripts.CancelTranslationJob(ctx, entryID)
	if err != nil {
		return nil, err
	}
	s.cancelRunningTranslation(entryID)
	if save && cancelled && snapshot != nil {
		lines := make([]string, len(snapshot.Segments))
		for i, line := range snapshot.Segments {
			lines[i] = strings.TrimSpace(line)
		}
		translation := model.PodcastTranscriptTranslation{
			EntryID:    snapshot.EntryID,
			Source:     snapshot.Source,
			TargetLang: snapshot.TargetLang,
			Mode:       snapshot.Mode,
			Segments:   lines,
			Text:       strings.Join(lines, "\n"),
			Provider:   snapshot.Provider,
			Model:      snapshot.Model,
			Complete:   false,
			UpdatedAt:  time.Now(),
		}
		if err := s.transcripts.SaveTranslation(ctx, translation); err != nil {
			return nil, err
		}
	}
	return s.GetStatus(ctx, entryID)
}

func hasNonEmptyTranslationSegment(segments []string) bool {
	for _, line := range segments {
		if strings.TrimSpace(line) != "" {
			return true
		}
	}
	return false
}

func podcastEntryDescription(entry model.Entry) string {
	var raw string
	if entry.Content != nil && strings.TrimSpace(*entry.Content) != "" {
		raw = *entry.Content
	} else if entry.ReadableContent != nil {
		raw = *entry.ReadableContent
	}
	text := html.UnescapeString(htmlTagRe.ReplaceAllString(raw, " "))
	text = strings.Join(strings.Fields(text), " ")
	runes := []rune(text)
	if len(runes) > 1800 {
		runes = runes[:1800]
	}
	return string(runes)
}
