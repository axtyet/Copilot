//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/mmcdole/gofeed"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

var (
	// ErrTranscriptBusy 同一集已有字幕任务在跑（下载或生成）。
	ErrTranscriptBusy = errors.New("transcript job already running")
	// ErrTranscriptUnavailable 运行条件不满足（没配云端 ASR / 缺 ffmpeg / 没装 whisper.cpp 或模型）。
	ErrTranscriptUnavailable = errors.New("transcript unavailable")
	// ErrNoFeedTranscript 该集 RSS 没有声明字幕；手动“从订阅源加载字幕”时属于正常空态，不是错误。
	ErrNoFeedTranscript = errors.New("episode has no feed transcript")
)

const (
	transcriptJobTimeout     = 2 * time.Hour
	transcriptFeedFetchLimit = 60 * time.Second
	transcriptBackfillLimit  = 15 * time.Second
	maxTranscriptFileBytes   = 8 << 20
	defaultCloudASRModel     = "whisper-1"
)

var transcriptJobSeq atomic.Uint64

// PodcastTranscriptVariant 是某集已保存的字幕版本摘要（feed 订阅源 / generated 语音识别）。
type PodcastTranscriptVariant struct {
	Source       string    `json:"source"`
	Format       string    `json:"format"`
	Language     string    `json:"language"`
	SegmentCount int       `json:"segmentCount"`
	UpdatedAt    time.Time `json:"updatedAt"`
}

// PodcastTranscriptStatus 是详情页打开字幕面板时拿到的完整状态。
type PodcastTranscriptStatus struct {
	EntryID    int64                           `json:"entryId"`
	Transcript *model.PodcastTranscript        `json:"transcript"`
	Variants   []PodcastTranscriptVariant      `json:"variants"`
	Sources    []model.PodcastTranscriptSource `json:"sources"`
	Job        *model.PodcastTranscriptJob     `json:"job"`
	// Translations 当前字幕来源下已保存的译文（不同目标语言/模式）；TranslationJob 翻译任务状态。
	Translations   []model.PodcastTranscriptTranslation   `json:"translations"`
	TranslationJob *model.PodcastTranscriptTranslationJob `json:"translationJob"`
}

// PodcastTranscriptProviderOption 是生成字幕时可选的已保存 AI 提供商（密钥不下发）。
type PodcastTranscriptProviderOption struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	BaseURL string `json:"baseUrl"`
	Model   string `json:"model"`
}

// PodcastTranscriptOptions 给字幕生成设置弹层用：云端可选提供商 + 本机 whisper.cpp/ffmpeg 探测结果。
type PodcastTranscriptOptions struct {
	CloudReady        bool                              `json:"cloudReady"`
	ActiveProviderID  string                            `json:"activeProviderId"`
	DefaultCloudModel string                            `json:"defaultCloudModel"`
	Providers         []PodcastTranscriptProviderOption `json:"providers"`
	Presets           []PodcastTranscriptASRPreset      `json:"presets"`
	CloudConfig       PodcastTranscriptCloudConfig      `json:"cloudConfig"`
	FFmpegAvailable   bool                              `json:"ffmpegAvailable"`
	LocalBinary       string                            `json:"localBinary"`
	LocalModel        string                            `json:"localModel"`
	LocalReady        bool                              `json:"localReady"`
	LocalReason       string                            `json:"localReason,omitempty"`
	// 字幕翻译能力：「翻译」优先免费极速通道；「精翻」需要 AI 模型。
	TranslationFastReady bool   `json:"translationFastReady"`
	TranslationAIReady   bool   `json:"translationAIReady"`
	TranslationModel     string `json:"translationModel,omitempty"`
}

// TranscriptGenerationRequest 生成字幕的参数（前端按本机/云端选择传入）。
type TranscriptGenerationRequest struct {
	Engine     string `json:"engine"` // cloud / local
	Language   string `json:"language"`
	ProviderID string `json:"providerId"`
	CloudModel string `json:"cloudModel"`
	// CloudProvider 为空表示沿用旧逻辑（可选 providerId）；"follow" 强制跟随当前 AI 服务商；
	// 其余值为独立云端识别预设（doubao / deepseek / openai / custom ...），生成前保存到设置表。
	CloudProvider string `json:"cloudProvider"`
	CloudBaseURL  string `json:"cloudBaseUrl"`
	CloudAPIKey   string `json:"cloudApiKey"`
	LocalBinary   string `json:"localBinary"`
	LocalModel    string `json:"localModel"`
}

type resolvedASRConfig struct {
	Engine       string
	ProviderID   string
	ProviderName string
	Protocol     string
	Model        string
	Language     string
	BaseURL      string
	APIKey       string
	ChunkSeconds int
	LocalBinary  string
	LocalModel   string
	FFmpeg       string
}

// PodcastTranscriptService 负责 feed 字幕拉取、语音识别生成与字幕读取。
type PodcastTranscriptService interface {
	GetStatus(ctx context.Context, entryID int64) (*PodcastTranscriptStatus, error)
	GetOptions(ctx context.Context) (PodcastTranscriptOptions, error)
	StartFeedFetch(ctx context.Context, entryID int64, sourceURL string) (*model.PodcastTranscriptJob, error)
	StartGeneration(ctx context.Context, entryID int64, req TranscriptGenerationRequest) (*model.PodcastTranscriptJob, error)
	// CancelJob 取消当前运行中的字幕任务；没有任务时也返回最新状态（幂等）。
	CancelJob(ctx context.Context, entryID int64) (*PodcastTranscriptStatus, error)
	// SelectTranscriptSource 在已有的 feed / generated 两版字幕间切换当前展示版本。
	SelectTranscriptSource(ctx context.Context, entryID int64, source string) (*PodcastTranscriptStatus, error)
	// StartTranslation 启动字幕翻译任务（fast=免费极速/单遍翻译，polished=AI 语境精翻）。
	StartTranslation(ctx context.Context, entryID int64, req TranscriptTranslationRequest) (*model.PodcastTranscriptTranslationJob, error)
	// CancelTranslation 取消当前运行中的字幕翻译任务（幂等）；save 为 true 时把已译部分保存为未完成译文，供之后续翻。
	CancelTranslation(ctx context.Context, entryID int64, save bool) (*PodcastTranscriptStatus, error)
	RecoverStaleJobs(ctx context.Context) error
}

type runningTranscriptJob struct {
	token  string
	cancel context.CancelFunc
}

type podcastTranscriptService struct {
	transcripts repository.PodcastTranscriptRepository
	entries     repository.EntryRepository
	feeds       repository.FeedRepository
	settings    repository.SettingsRepository
	clients     *network.ClientFactory
	dataDir     string

	runningMu           sync.Mutex
	running             map[int64]runningTranscriptJob
	runningTranslations map[int64]runningTranscriptJob
	ai                  AIService
}

func NewPodcastTranscriptService(
	transcripts repository.PodcastTranscriptRepository,
	entries repository.EntryRepository,
	feeds repository.FeedRepository,
	settings repository.SettingsRepository,
	clients *network.ClientFactory,
	dataDir string,
	aiServices ...AIService,
) PodcastTranscriptService {
	svc := &podcastTranscriptService{
		transcripts:         transcripts,
		entries:             entries,
		feeds:               feeds,
		settings:            settings,
		clients:             clients,
		dataDir:             dataDir,
		running:             make(map[int64]runningTranscriptJob),
		runningTranslations: make(map[int64]runningTranscriptJob),
	}
	if len(aiServices) > 0 {
		svc.ai = aiServices[0]
	}
	return svc
}

func newTranscriptJobToken() string {
	return fmt.Sprintf("%d-%d", time.Now().UnixNano(), transcriptJobSeq.Add(1))
}

func (s *podcastTranscriptService) registerRunningJob(entryID int64, token string, cancel context.CancelFunc) {
	s.runningMu.Lock()
	defer s.runningMu.Unlock()
	if s.running == nil {
		s.running = make(map[int64]runningTranscriptJob)
	}
	s.running[entryID] = runningTranscriptJob{token: token, cancel: cancel}
}

func (s *podcastTranscriptService) unregisterRunningJob(entryID int64, token string) {
	s.runningMu.Lock()
	defer s.runningMu.Unlock()
	if current, ok := s.running[entryID]; ok && current.token == token {
		delete(s.running, entryID)
	}
}

func (s *podcastTranscriptService) cancelRunningJob(entryID int64) bool {
	s.runningMu.Lock()
	current, ok := s.running[entryID]
	if ok {
		delete(s.running, entryID)
	}
	s.runningMu.Unlock()
	if ok && current.cancel != nil {
		current.cancel()
	}
	return ok
}

func (s *podcastTranscriptService) RecoverStaleJobs(ctx context.Context) error {
	if err := s.transcripts.FailStaleTranscriptJobs(ctx); err != nil {
		return err
	}
	return s.transcripts.FailStaleTranslationJobs(ctx)
}

func (s *podcastTranscriptService) GetStatus(ctx context.Context, entryID int64) (*PodcastTranscriptStatus, error) {
	if entryID <= 0 {
		return nil, ErrInvalid
	}
	entry, err := s.getEntry(ctx, entryID)
	if err != nil {
		return nil, err
	}
	transcripts, err := s.transcripts.ListTranscripts(ctx, entryID)
	if err != nil {
		return nil, err
	}
	sources, err := s.transcripts.GetTranscriptSources(ctx, entryID)
	if err != nil {
		return nil, err
	}
	if len(sources) == 0 {
		sources, err = s.maybeBackfillTranscriptSources(ctx, entry, sources)
		if err != nil {
			return nil, err
		}
	}
	job, err := s.transcripts.GetTranscriptJob(ctx, entryID)
	if err != nil {
		return nil, err
	}
	if sources == nil {
		sources = []model.PodcastTranscriptSource{}
	}
	active, variants := selectActiveTranscript(ctx, s.transcripts, entryID, transcripts)
	translations := []model.PodcastTranscriptTranslation{}
	if active != nil {
		items, terr := s.transcripts.ListTranslations(ctx, entryID, active.Source)
		if terr != nil {
			return nil, terr
		}
		translations = items
	}
	translationJob, err := s.transcripts.GetTranslationJob(ctx, entryID)
	if err != nil {
		return nil, err
	}
	return &PodcastTranscriptStatus{
		EntryID:        entryID,
		Transcript:     active,
		Variants:       variants,
		Sources:        sources,
		Job:            job,
		Translations:   translations,
		TranslationJob: translationJob,
	}, nil
}

// selectActiveTranscript 按用户保存的选择取当前字幕；没选过时优先 feed，其次 generated。
func selectActiveTranscript(
	ctx context.Context,
	repo repository.PodcastTranscriptRepository,
	entryID int64,
	transcripts []model.PodcastTranscript,
) (*model.PodcastTranscript, []PodcastTranscriptVariant) {
	variants := make([]PodcastTranscriptVariant, 0, len(transcripts))
	bySource := make(map[string]*model.PodcastTranscript, len(transcripts))
	for i := range transcripts {
		t := &transcripts[i]
		bySource[t.Source] = t
		variants = append(variants, PodcastTranscriptVariant{
			Source:       t.Source,
			Format:       t.Format,
			Language:     t.Language,
			SegmentCount: len(t.Segments),
			UpdatedAt:    t.UpdatedAt,
		})
	}
	if len(transcripts) == 0 {
		return nil, variants
	}
	preferred, _ := repo.GetActiveTranscriptSource(ctx, entryID)
	if t := bySource[preferred]; t != nil {
		return t, variants
	}
	if t := bySource["feed"]; t != nil {
		return t, variants
	}
	if t := bySource["generated"]; t != nil {
		return t, variants
	}
	return &transcripts[0], variants
}

// maybeBackfillTranscriptSources 给老库条目在首次打开字幕面板时自动从 RSS 回填 <podcast:transcript>。
// 每集只尝试一次（包括确认「订阅源确实没有字幕」），避免没有字幕的播客每次打开都拉整份 RSS；
// 网络失败不写检查标记，下次打开还能重试。
func (s *podcastTranscriptService) maybeBackfillTranscriptSources(
	ctx context.Context,
	entry model.Entry,
	sources []model.PodcastTranscriptSource,
) ([]model.PodcastTranscriptSource, error) {
	if len(sources) > 0 {
		return sources, nil
	}
	checked, err := s.transcripts.HasTranscriptSourceCheck(ctx, entry.ID)
	if err != nil {
		return nil, err
	}
	if checked {
		return sources, nil
	}
	canBackfill := entry.FeedID > 0 &&
		entry.URL != nil && strings.TrimSpace(*entry.URL) != "" &&
		entry.EnclosureURL != nil && strings.TrimSpace(*entry.EnclosureURL) != ""
	if !canBackfill {
		_ = s.transcripts.MarkTranscriptSourceCheck(ctx, entry.ID)
		return sources, nil
	}
	backfillCtx, cancel := context.WithTimeout(ctx, transcriptBackfillLimit)
	defer cancel()
	backfilled, err := s.backfillTranscriptSources(backfillCtx, entry)
	// 无论回填成功、确认无字幕还是网络失败都记为「已尝试」：否则前端 1.5s 轮询状态时，
	// 不可达的旧 feed 会每次 GET 都再等一次超时。失败后用户仍可手动点刷新重试。
	if markErr := s.transcripts.MarkTranscriptSourceCheck(ctx, entry.ID); markErr != nil {
		logger.Warn("mark transcript source check failed", "module", "service", "action", "backfill_sources", "resource", "transcript", "result", "failed", "entry_id", entry.ID, "error", markErr)
	}
	if err != nil {
		logger.Warn("podcast transcript source auto-backfill failed", "module", "service", "action", "backfill_sources", "resource", "transcript", "result", "failed", "entry_id", entry.ID, "error", err)
		return sources, nil
	}
	if backfilled == nil {
		return sources, nil
	}
	return backfilled, nil
}

func (s *podcastTranscriptService) CancelJob(ctx context.Context, entryID int64) (*PodcastTranscriptStatus, error) {
	if entryID <= 0 {
		return nil, ErrInvalid
	}
	if _, err := s.getEntry(ctx, entryID); err != nil {
		return nil, err
	}
	if _, err := s.transcripts.CancelTranscriptJob(ctx, entryID); err != nil {
		return nil, err
	}
	s.cancelRunningJob(entryID)
	return s.GetStatus(ctx, entryID)
}

func (s *podcastTranscriptService) SelectTranscriptSource(ctx context.Context, entryID int64, source string) (*PodcastTranscriptStatus, error) {
	if entryID <= 0 {
		return nil, ErrInvalid
	}
	source = strings.ToLower(strings.TrimSpace(source))
	if source != "feed" && source != "generated" {
		return nil, fmt.Errorf("%w: source must be feed or generated", ErrInvalid)
	}
	if _, err := s.getEntry(ctx, entryID); err != nil {
		return nil, err
	}
	existing, err := s.transcripts.GetTranscript(ctx, entryID, source)
	if err != nil {
		return nil, err
	}
	if existing == nil {
		return nil, fmt.Errorf("%w: transcript variant %q not found", ErrInvalid, source)
	}
	if err := s.transcripts.SetActiveTranscriptSource(ctx, entryID, source); err != nil {
		return nil, err
	}
	return s.GetStatus(ctx, entryID)
}

func (s *podcastTranscriptService) getEntry(ctx context.Context, entryID int64) (model.Entry, error) {
	entry, err := s.entries.GetByID(ctx, entryID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Entry{}, ErrNotFound
		}
		return model.Entry{}, err
	}
	return entry, nil
}

func (s *podcastTranscriptService) StartFeedFetch(ctx context.Context, entryID int64, sourceURL string) (*model.PodcastTranscriptJob, error) {
	entry, err := s.getEntry(ctx, entryID)
	if err != nil {
		return nil, err
	}
	sources, err := s.transcripts.GetTranscriptSources(ctx, entryID)
	if err != nil {
		return nil, err
	}
	if len(sources) == 0 {
		// 老库在迁移 50 前的条目没有来源快照：首次点「从订阅源获取字幕」时回填一次。
		backfilled, backfillErr := s.backfillTranscriptSources(ctx, entry)
		if backfillErr != nil {
			return nil, fmt.Errorf("%w: refresh transcript sources: %s", ErrTranscriptUnavailable, backfillErr.Error())
		}
		_ = s.transcripts.MarkTranscriptSourceCheck(ctx, entryID)
		sources = backfilled
	}
	source, err := pickTranscriptSource(sources, strings.TrimSpace(sourceURL))
	if err != nil {
		return nil, err
	}
	resolvedURL, err := s.resolveTranscriptURL(ctx, entry.FeedID, source.URL)
	if err != nil {
		return nil, fmt.Errorf("%w: invalid transcript URL", ErrInvalid)
	}
	source.URL = resolvedURL

	job := model.PodcastTranscriptJob{
		EntryID:  entryID,
		Status:   "processing",
		Engine:   "feed",
		Step:     "download",
		Progress: 5,
		Language: source.Language,
		Provider: "feed",
		Token:    newTranscriptJobToken(),
	}
	claimed, err := s.transcripts.ClaimTranscriptJob(ctx, job)
	if err != nil {
		return nil, err
	}
	if !claimed {
		return nil, ErrTranscriptBusy
	}
	now := time.Now()
	job.StartedAt = now
	job.UpdatedAt = now

	jobCtx, cancel := context.WithTimeout(context.Background(), transcriptFeedFetchLimit)
	s.registerRunningJob(entryID, job.Token, cancel)
	go func() {
		defer cancel()
		defer s.unregisterRunningJob(entryID, job.Token)
		defer func() {
			if r := recover(); r != nil {
				logger.Error("transcript feed fetch panic", "module", "service", "action", "fetch_feed", "resource", "transcript", "entry_id", entryID, "error", r)
				_ = s.transcripts.FailTranscriptJob(context.Background(), entryID, job.Token, "transcript fetch panic")
			}
		}()
		s.runFeedFetch(jobCtx, entryID, job.Token, source)
	}()
	return &job, nil
}

func pickTranscriptSource(sources []model.PodcastTranscriptSource, requestedURL string) (model.PodcastTranscriptSource, error) {
	if len(sources) == 0 {
		return model.PodcastTranscriptSource{}, fmt.Errorf("%w: %w", ErrNoFeedTranscript, ErrInvalid)
	}
	if requestedURL != "" {
		for _, source := range sources {
			if source.URL == requestedURL {
				return source, nil
			}
		}
		return model.PodcastTranscriptSource{}, fmt.Errorf("%w: requested transcript source not found", ErrInvalid)
	}
	best := sources[0]
	bestRank := transcriptSourceRank(best)
	for _, source := range sources[1:] {
		rank := transcriptSourceRank(source)
		if rank > bestRank {
			best, bestRank = source, rank
		}
	}
	return best, nil
}

func transcriptSourceRank(source model.PodcastTranscriptSource) int {
	typ := strings.ToLower(source.Type)
	url := strings.ToLower(source.URL)
	switch {
	case strings.Contains(typ, "vtt") || strings.HasSuffix(url, ".vtt"):
		return 4
	case strings.Contains(typ, "srt") || strings.Contains(typ, "subrip") || strings.HasSuffix(url, ".srt"):
		return 3
	case strings.Contains(typ, "json") || strings.HasSuffix(url, ".json"):
		return 2
	default:
		return 1
	}
}

// backfillTranscriptSources 给老库条目从当前订阅源 XML 找回 <podcast:transcript> 并落库。
func (s *podcastTranscriptService) backfillTranscriptSources(ctx context.Context, entry model.Entry) ([]model.PodcastTranscriptSource, error) {
	if entry.FeedID <= 0 || entry.URL == nil || strings.TrimSpace(*entry.URL) == "" || entry.EnclosureURL == nil {
		return nil, nil
	}
	feed, err := s.feeds.GetByID(ctx, entry.FeedID)
	if err != nil {
		return nil, err
	}
	body, err := s.downloadText(ctx, strings.TrimSpace(feed.URL))
	if err != nil {
		return nil, err
	}
	parsed, err := gofeed.NewParser().ParseString(string(body))
	if err != nil {
		return nil, err
	}
	entryURL := strings.TrimSpace(*entry.URL)
	for _, item := range parsed.Items {
		if item == nil {
			continue
		}
		matched := strings.TrimSpace(item.Link) == entryURL
		if !matched && entry.Title != nil && strings.TrimSpace(item.Title) == strings.TrimSpace(*entry.Title) {
			matched = true
		}
		if !matched {
			continue
		}
		sources := extractTranscriptSources(item)
		if len(sources) == 0 {
			continue
		}
		if err := s.transcripts.ReplaceTranscriptSources(ctx, entry.ID, sources); err != nil {
			return nil, err
		}
		return sources, nil
	}
	return nil, nil
}

func (s *podcastTranscriptService) resolveTranscriptURL(ctx context.Context, feedID int64, rawURL string) (string, error) {
	trimmed := strings.TrimSpace(rawURL)
	if trimmed == "" {
		return "", ErrInvalid
	}
	// 绝对 URL 直接用；相对路径按订阅源地址补全。
	if strings.HasPrefix(trimmed, "http://") || strings.HasPrefix(trimmed, "https://") {
		return trimmed, nil
	}
	feed, err := s.feeds.GetByID(ctx, feedID)
	if err != nil {
		return "", err
	}
	base := strings.TrimSpace(feed.URL)
	if !strings.HasPrefix(base, "http://") && !strings.HasPrefix(base, "https://") {
		return "", fmt.Errorf("%w: cannot resolve relative transcript URL", ErrInvalid)
	}
	baseURL, err := url.Parse(base)
	if err != nil || baseURL.Scheme == "" || baseURL.Host == "" {
		return "", fmt.Errorf("%w: cannot resolve relative transcript URL", ErrInvalid)
	}
	ref, err := url.Parse(trimmed)
	if err != nil {
		return "", fmt.Errorf("%w: cannot resolve relative transcript URL", ErrInvalid)
	}
	return baseURL.ResolveReference(ref).String(), nil
}

func (s *podcastTranscriptService) runFeedFetch(ctx context.Context, entryID int64, token string, source model.PodcastTranscriptSource) {
	fail := func(msg string) {
		if ctx.Err() != nil {
			return
		}
		_ = s.transcripts.FailTranscriptJob(context.Background(), entryID, token, msg)
	}
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "download", 15)
	body, err := s.downloadText(ctx, source.URL)
	if err != nil {
		fail("download transcript: " + err.Error())
		return
	}
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "parse", 65)
	segments, format, err := ParsePodcastTranscript(body, source.Type)
	if err != nil {
		fail("parse transcript: " + err.Error())
		return
	}
	segments = ResegmentTranscript(CleanTranscriptSegments(segments))
	if len(segments) == 0 {
		fail("parse transcript: " + ErrTranscriptNoContent.Error())
		return
	}
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "save", 90)
	transcript := model.PodcastTranscript{
		EntryID:   entryID,
		Source:    "feed",
		Format:    format,
		Language:  source.Language,
		Text:      TranscriptPlainText(segments),
		Segments:  segments,
		Provider:  "feed",
		UpdatedAt: time.Now(),
	}
	if err := s.transcripts.CompleteTranscriptJob(ctx, transcript, token); err != nil {
		if errors.Is(err, repository.ErrTranscriptJobNotActive) {
			return
		}
		fail("save transcript: " + err.Error())
		return
	}
	logger.Info("podcast transcript fetched from feed", "module", "service", "action", "fetch_feed", "resource", "transcript", "result", "ok",
		"entry_id", entryID, "segments", len(segments), "format", format, "language", source.Language)
}

func (s *podcastTranscriptService) StartGeneration(ctx context.Context, entryID int64, req TranscriptGenerationRequest) (*model.PodcastTranscriptJob, error) {
	entry, err := s.getEntry(ctx, entryID)
	if err != nil {
		return nil, err
	}
	if entry.EnclosureURL == nil || strings.TrimSpace(*entry.EnclosureURL) == "" {
		return nil, fmt.Errorf("%w: episode has no audio URL", ErrInvalid)
	}
	engine := strings.ToLower(strings.TrimSpace(req.Engine))
	if engine == "" {
		engine = "cloud"
	}
	if engine != "cloud" && engine != "local" {
		return nil, fmt.Errorf("%w: engine must be cloud or local", ErrInvalid)
	}
	language := normalizeTranscriptLanguage(req.Language)
	if language == "" {
		return nil, fmt.Errorf("%w: invalid language code", ErrInvalid)
	}

	var cfg resolvedASRConfig
	if engine == "cloud" {
		cloudProvider := strings.ToLower(strings.TrimSpace(req.CloudProvider))
		forceFollow := cloudProvider == "follow"
		if cloudProvider != "" && !forceFollow {
			if err := s.persistCloudASRConfig(ctx, req); err != nil {
				return nil, fmt.Errorf("%w: %s", ErrTranscriptUnavailable, err.Error())
			}
		}
		cfg, err = s.resolveCloudASRConfigWithMode(ctx, strings.TrimSpace(req.ProviderID), strings.TrimSpace(req.CloudModel), forceFollow)
		if err != nil {
			return nil, fmt.Errorf("%w: %s", ErrTranscriptUnavailable, err.Error())
		}
	} else {
		cfg, err = s.resolveLocalASRConfig(strings.TrimSpace(req.LocalBinary), strings.TrimSpace(req.LocalModel))
		if err != nil {
			return nil, fmt.Errorf("%w: %s", ErrTranscriptUnavailable, err.Error())
		}
	}
	cfg.Engine = engine
	if language != "" {
		cfg.Language = language
	}

	job := model.PodcastTranscriptJob{
		EntryID:  entryID,
		Status:   "processing",
		Engine:   engine,
		Step:     "download_audio",
		Progress: 2,
		Language: language,
		Model:    cfg.Model,
		Provider: cfg.ProviderName,
		Token:    newTranscriptJobToken(),
	}
	claimed, err := s.transcripts.ClaimTranscriptJob(ctx, job)
	if err != nil {
		return nil, err
	}
	if !claimed {
		return nil, ErrTranscriptBusy
	}
	now := time.Now()
	job.StartedAt = now
	job.UpdatedAt = now

	var feed model.Feed
	if entry.FeedID > 0 {
		if f, ferr := s.feeds.GetByID(ctx, entry.FeedID); ferr == nil {
			feed = f
		}
	}
	jobCtx, cancel := context.WithTimeout(context.Background(), transcriptJobTimeout)
	s.registerRunningJob(entryID, job.Token, cancel)
	go func() {
		defer cancel()
		defer s.unregisterRunningJob(entryID, job.Token)
		defer func() {
			if r := recover(); r != nil {
				logger.Error("transcript generation panic", "module", "service", "action", "generate", "resource", "transcript", "entry_id", entryID, "error", r)
				_ = s.transcripts.FailTranscriptJob(context.Background(), entryID, job.Token, "transcript generation panic")
			}
		}()
		s.runGeneration(jobCtx, entry, feed, cfg, language, job.Token)
	}()
	return &job, nil
}

// normalizeTranscriptLanguage 把界面/接口传来的语言全称或地区码统一成 ASR 可接收的基础码
// （english、zh-CN、中文 → en、zh；无法识别返回空串，由调用方报 400）。
func normalizeTranscriptLanguage(raw string) string {
	language := strings.TrimSpace(strings.ToLower(raw))
	language = strings.ReplaceAll(language, "_", "-")
	if language == "" || language == "auto" || language == "自动" {
		return "auto"
	}
	if code, ok := transcriptLanguageAliases[language]; ok {
		return code
	}
	if !transcriptLanguageRe.MatchString(language) {
		return ""
	}
	// 地区/书写变体（zh-CN、en_US、pt-BR）只保留基础语言码。
	return strings.Split(language, "-")[0]
}

var transcriptLanguageAliases = map[string]string{
	"中文": "zh", "普通话": "zh", "汉语": "zh", "国语": "zh", "chinese": "zh", "mandarin": "zh",
	"粤语": "yue", "广东话": "yue", "cantonese": "yue",
	"英语": "en", "英文": "en", "english": "en",
	"日语": "ja", "日文": "ja", "japanese": "ja",
	"韩语": "ko", "韩文": "ko", "朝鲜语": "ko", "korean": "ko",
	"西班牙语": "es", "spanish": "es", "español": "es", "espanol": "es",
	"法语": "fr", "french": "fr", "français": "fr", "francais": "fr",
	"德语": "de", "german": "de", "deutsch": "de",
	"葡萄牙语": "pt", "portuguese": "pt", "português": "pt", "portugues": "pt", //nolint:misspell // ASCII 别名，无重音符号
	"俄语": "ru", "russian": "ru", "русский": "ru",
	"意大利语": "it", "italian": "it", "italiano": "it",
	"阿拉伯语": "ar", "arabic": "ar",
	"印地语": "hi", "hindi": "hi",
	"泰语": "th", "thai": "th",
	"越南语": "vi", "vietnamese": "vi",
	"印尼语": "id", "印度尼西亚语": "id", "indonesian": "id",
	"土耳其语": "tr", "turkish": "tr",
	"荷兰语": "nl", "dutch": "nl",
	"波兰语": "pl", "polish": "pl",
	"马来语": "ms", "malay": "ms",
	"乌克兰语": "uk", "ukrainian": "uk",
	"瑞典语": "sv", "swedish": "sv",
	"丹麦语": "da", "danish": "da",
	"挪威语": "no", "norwegian": "no",
	"芬兰语": "fi", "finnish": "fi",
	"希腊语": "el", "greek": "el",
	"希伯来语": "he", "hebrew": "he",
	"捷克语": "cs", "czech": "cs",
	"罗马尼亚语": "ro", "romanian": "ro",
	"匈牙利语": "hu", "hungarian": "hu",
	"persian": "fa", "farsi": "fa", "波斯语": "fa",
	"bengali": "bn", "孟加拉语": "bn",
	"tamil": "ta", "泰米尔语": "ta",
	"telugu": "te", "泰卢固语": "te",
	"urdu": "ur", "乌尔都语": "ur",
	"swahili": "sw", "斯瓦希里语": "sw",
	// ISO 639-2/3 三字母码统一回 Whisper 常用的基础码。
	"eng": "en", "zho": "zh", "chi": "zh", "cmn": "zh", "yue": "yue",
	"jpn": "ja", "kor": "ko", "spa": "es", "fra": "fr", "fre": "fr",
	"deu": "de", "ger": "de", "por": "pt", "rus": "ru", "ita": "it",
	"ara": "ar", "hin": "hi", "tha": "th", "vie": "vi", "ind": "id",
	"tur": "tr", "nld": "nl", "dut": "nl", "pol": "pl", "msa": "ms", "may": "ms",
	"ukr": "uk", "swe": "sv", "dan": "da", "nor": "no", "fin": "fi",
	"ell": "el", "gre": "el", "heb": "he", "ces": "cs", "cze": "cs",
	"ron": "ro", "rum": "ro", "hun": "hu", "fas": "fa", "per": "fa",
	"ben": "bn", "tam": "ta", "tel": "te", "urd": "ur", "swa": "sw",
}

var transcriptLanguageRe = regexp.MustCompile(`^[a-z]{2,3}(-[a-z0-9]{2,8})*$`)

func (s *podcastTranscriptService) persistCloudASRConfig(ctx context.Context, req TranscriptGenerationRequest) error {
	settings, err := s.settings.GetByPrefix(ctx, "")
	if err != nil {
		return fmt.Errorf("read ASR settings: %w", err)
	}
	values := make(map[string]string, len(settings))
	for _, item := range settings {
		values[item.Key] = item.Value
	}
	provider := strings.ToLower(strings.TrimSpace(req.CloudProvider))
	preset := findPodcastASRPreset(provider)
	if preset == nil {
		return fmt.Errorf("unknown cloud ASR provider %q", provider)
	}
	baseURL := strings.TrimRight(strings.TrimSpace(req.CloudBaseURL), "/")
	if baseURL == "" {
		baseURL = strings.TrimRight(preset.BaseURL, "/")
	}
	if baseURL == "" || (!strings.HasPrefix(baseURL, "http://") && !strings.HasPrefix(baseURL, "https://")) {
		return fmt.Errorf("cloud ASR base URL must start with http:// or https://")
	}
	model := strings.TrimSpace(req.CloudModel)
	if model == "" {
		model = preset.DefaultModel
	}
	if model == "" {
		return fmt.Errorf("cloud ASR model is required")
	}
	apiKey := strings.TrimSpace(req.CloudAPIKey)
	savedProvider := strings.ToLower(strings.TrimSpace(values["podcast.asr_cloud_provider"]))
	if apiKey == "" && savedProvider == provider {
		// 同一服务留空表示沿用已保存的 Key；切换服务时必须显式填写新 Key。
		apiKey = strings.TrimSpace(values["podcast.asr_cloud_api_key"])
	}
	if preset.NeedsKey && apiKey == "" {
		return fmt.Errorf("%s API key is required", preset.Name)
	}
	return s.settings.SetMany(ctx, map[string]string{
		"podcast.asr_cloud_provider": provider,
		"podcast.asr_cloud_base_url": baseURL,
		"podcast.asr_cloud_model":    model,
		"podcast.asr_cloud_api_key":  apiKey,
	})
}

func (s *podcastTranscriptService) resolveCloudASRConfig(ctx context.Context, providerID, modelOverride string) (resolvedASRConfig, error) {
	return s.resolveCloudASRConfigWithMode(ctx, providerID, modelOverride, false)
}

func (s *podcastTranscriptService) resolveCloudASRConfigWithMode(ctx context.Context, providerID, modelOverride string, forceFollow bool) (resolvedASRConfig, error) {
	settings, err := s.settings.GetByPrefix(ctx, "")
	if err != nil {
		return resolvedASRConfig{}, fmt.Errorf("read AI settings: %w", err)
	}
	values := make(map[string]string, len(settings))
	for _, item := range settings {
		values[item.Key] = item.Value
	}
	// 独立云端识别配置优先于「跟随 AI 服务商」；forceFollow 时本次强制忽略保存的独立配置。
	savedProvider := strings.ToLower(strings.TrimSpace(values["podcast.asr_cloud_provider"]))
	if providerID == "" && !forceFollow && savedProvider != "" && savedProvider != "follow" {
		preset := findPodcastASRPreset(savedProvider)
		protocol := "openai"
		providerName := savedProvider
		defaultModel := ""
		chunkSeconds := defaultCloudChunkSeconds
		needsKey := false
		if preset != nil {
			protocol = preset.Protocol
			providerName = preset.Name
			defaultModel = preset.DefaultModel
			needsKey = preset.NeedsKey
			if preset.ChunkSeconds > 0 {
				chunkSeconds = preset.ChunkSeconds
			}
		}
		baseURL := strings.TrimRight(strings.TrimSpace(values["podcast.asr_cloud_base_url"]), "/")
		if baseURL == "" && preset != nil {
			baseURL = strings.TrimRight(preset.BaseURL, "/")
		}
		apiKey := strings.TrimSpace(values["podcast.asr_cloud_api_key"])
		if baseURL == "" || (needsKey && apiKey == "") {
			return resolvedASRConfig{}, fmt.Errorf("cloud ASR is not configured: set a service URL and API key")
		}
		model := strings.TrimSpace(modelOverride)
		if model == "" {
			model = strings.TrimSpace(values["podcast.asr_cloud_model"])
		}
		if model == "" {
			model = defaultModel
		}
		if model == "" {
			model = defaultCloudASRModel
		}
		return resolvedASRConfig{
			ProviderID:   savedProvider,
			ProviderName: providerName,
			Protocol:     protocol,
			Model:        model,
			BaseURL:      baseURL,
			APIKey:       apiKey,
			ChunkSeconds: chunkSeconds,
		}, nil
	}
	var (
		baseURL, apiKey, providerType, providerName, providerModel string
	)
	if providerID != "" {
		var saved []AIProviderConfig
		if raw := values["ai.providers"]; raw != "" {
			_ = json.Unmarshal([]byte(raw), &saved)
		}
		for _, item := range saved {
			if item.ID != providerID || item.Placeholder || strings.EqualFold(item.Provider, "typesafe") {
				continue
			}
			baseURL = strings.TrimSpace(item.BaseURL)
			apiKey = strings.TrimSpace(item.APIKey)
			providerType = item.Provider
			providerName = item.Name
			providerModel = strings.TrimSpace(item.Model)
			if providerName == "" {
				providerName = item.Provider
			}
			break
		}
		if baseURL == "" || apiKey == "" {
			if baseURL == "" && strings.EqualFold(providerType, "openai") {
				baseURL = "https://api.openai.com/v1"
			}
			if baseURL == "" || apiKey == "" {
				return resolvedASRConfig{}, fmt.Errorf("AI provider %q not found or missing base URL / API key", providerID)
			}
		}
	} else {
		providerType = strings.TrimSpace(values["ai.provider"])
		baseURL = strings.TrimSpace(values["ai.base_url"])
		apiKey = strings.TrimSpace(values["ai.api_key"])
		providerModel = strings.TrimSpace(values["ai.model"])
		// 平铺字段为空时，尝试当前使用中的提供商（老实例 / 只保存了列表的情况）。
		if baseURL == "" && apiKey == "" {
			activeID := strings.TrimSpace(values["ai.active_provider_id"])
			var saved []AIProviderConfig
			if raw := values["ai.providers"]; raw != "" {
				_ = json.Unmarshal([]byte(raw), &saved)
			}
			for _, item := range saved {
				if item.Placeholder || strings.EqualFold(item.Provider, "typesafe") || (activeID != "" && item.ID != activeID) {
					continue
				}
				if strings.TrimSpace(item.BaseURL) == "" || strings.TrimSpace(item.APIKey) == "" {
					continue
				}
				baseURL = strings.TrimSpace(item.BaseURL)
				apiKey = strings.TrimSpace(item.APIKey)
				providerType = item.Provider
				providerName = item.Name
				if model := strings.TrimSpace(item.Model); model != "" {
					providerModel = model
				}
				break
			}
		}
	}
	if baseURL == "" && strings.EqualFold(providerType, "openai") {
		baseURL = "https://api.openai.com/v1"
	}
	if baseURL == "" || apiKey == "" {
		return resolvedASRConfig{}, fmt.Errorf("cloud ASR is not configured: set an AI provider with base URL and API key")
	}
	model := strings.TrimSpace(modelOverride)
	if model == "" {
		model = strings.TrimSpace(values["podcast.asr_cloud_model"])
	}
	if model == "" {
		model = strings.TrimSpace(values["ai.asr_model"])
	}
	if model == "" && isLikelyASRModel(providerModel) {
		// 自定义提供商把默认模型直接配成 whisper-* / transcribe-* / sensevoice 等 ASR 模型时，
		// 不再被硬编码的 whisper-1 覆盖；普通聊天模型（gpt-4o 等）仍回落到 whisper-1。
		model = providerModel
	}
	if model == "" {
		model = defaultCloudASRModel
	}
	if providerName == "" {
		if providerType != "" {
			providerName = providerType
		} else {
			providerName = "OpenAI-compatible"
		}
	}
	return resolvedASRConfig{
		ProviderID:   providerID,
		ProviderName: providerName,
		Protocol:     "openai",
		Model:        model,
		BaseURL:      strings.TrimRight(baseURL, "/"),
		APIKey:       apiKey,
		ChunkSeconds: defaultCloudChunkSeconds,
	}, nil
}

// isLikelyASRModel 判断提供商默认模型是否本身就是语音识别模型，避免拿聊天模型去调 /audio/transcriptions。
func isLikelyASRModel(model string) bool {
	lower := strings.ToLower(strings.TrimSpace(model))
	if lower == "" {
		return false
	}
	for _, keyword := range []string{"whisper", "transcribe", "asr", "sensevoice", "paraformer", "funasr", "audio", "voice"} {
		if strings.Contains(lower, keyword) {
			return true
		}
	}
	return false
}

func (s *podcastTranscriptService) resolveLocalASRConfig(binaryOverride, modelOverride string) (resolvedASRConfig, error) {
	ffmpeg, ffmpegErr := exec.LookPath("ffmpeg")
	if ffmpegErr != nil {
		return resolvedASRConfig{}, fmt.Errorf("local ASR requires ffmpeg in PATH")
	}
	binary := strings.TrimSpace(binaryOverride)
	if binary == "" {
		binary = detectLocalWhisperBinary()
	}
	if binary == "" {
		return resolvedASRConfig{}, fmt.Errorf("whisper.cpp binary not found; set the whisper-cli path in transcript settings")
	}
	validatedBinary, err := validateLocalWhisperBinary(binary, s.dataDir)
	if err != nil {
		return resolvedASRConfig{}, fmt.Errorf("whisper.cpp binary rejected: %w", err)
	}
	binary = validatedBinary
	model := strings.TrimSpace(modelOverride)
	if model == "" {
		model = detectLocalWhisperModel(s.dataDir)
	}
	if model == "" {
		return resolvedASRConfig{}, fmt.Errorf("whisper.cpp model file not found; set the ggml model path in transcript settings")
	}
	model = expandHomePath(model)
	if info, err := os.Stat(model); err != nil || info.IsDir() {
		return resolvedASRConfig{}, fmt.Errorf("whisper.cpp model not found at %s", model)
	}
	return resolvedASRConfig{
		ProviderName: "whisper.cpp",
		Model:        filepath.Base(model),
		LocalBinary:  binary,
		LocalModel:   model,
		FFmpeg:       ffmpeg,
	}, nil
}

func detectLocalWhisperBinary() string {
	for _, env := range []string{"KRSS_WHISPER_BIN", "WHISPER_CPP_BIN"} {
		if value := strings.TrimSpace(os.Getenv(env)); value != "" {
			return value
		}
	}
	for _, name := range []string{"whisper-cli", "whisper-cpp", "whisper"} {
		if path, err := exec.LookPath(name); err == nil {
			return path
		}
	}
	for _, candidate := range []string{
		"/opt/homebrew/bin/whisper-cli",
		"/usr/local/bin/whisper-cli",
		"/opt/homebrew/bin/whisper-cpp",
		"/usr/local/bin/whisper-cpp",
	} {
		if info, err := os.Stat(candidate); err == nil && !info.IsDir() {
			return candidate
		}
	}
	return ""
}

func detectLocalWhisperModel(dataDir string) string {
	if value := strings.TrimSpace(os.Getenv("KRSS_WHISPER_MODEL")); value != "" {
		return value
	}
	if dataDir == "" {
		return ""
	}
	dir := filepath.Join(dataDir, "models")
	for _, name := range []string{"ggml-base.bin", "ggml-small.bin", "ggml-large-v3-turbo.bin", "ggml-medium.bin"} {
		path := filepath.Join(dir, name)
		if info, err := os.Stat(path); err == nil && !info.IsDir() {
			return path
		}
	}
	matches, _ := filepath.Glob(filepath.Join(dir, "*.bin"))
	for _, match := range matches {
		if strings.HasPrefix(strings.ToLower(filepath.Base(match)), "ggml-") {
			return match
		}
	}
	return ""
}

func expandHomePath(path string) string {
	if path == "~" || strings.HasPrefix(path, "~/") {
		if home, err := os.UserHomeDir(); err == nil {
			return filepath.Join(home, strings.TrimPrefix(path, "~"))
		}
	}
	return path
}

var allowedWhisperBinaryNames = map[string]bool{
	"whisper-cli": true,
	"whisper-cpp": true,
	"whisper":     true,
}

// validateLocalWhisperBinary 限制本地 ASR 不能执行任意路径：只允许
//  1. 运维通过 KRSS_WHISPER_BIN / WHISPER_CPP_BIN 显式指定的可执行文件；
//  2. 文件名必须是 whisper-cli / whisper-cpp / whisper，且位于受信任目录
//     （dataDir/bin、PATH 目录、/opt/homebrew/bin、/usr/local/bin 等）。
//
// 这样前端可继续填写 Homebrew/自定义安装路径，但不能把 localBinary 指向 /bin/sh 等任意程序。
func validateLocalWhisperBinary(raw, dataDir string) (string, error) {
	expanded := expandHomePath(strings.TrimSpace(raw))
	if expanded == "" {
		return "", fmt.Errorf("path is empty")
	}
	if !filepath.IsAbs(expanded) {
		return "", fmt.Errorf("path must be absolute")
	}
	clean := filepath.Clean(expanded)

	for _, env := range []string{"KRSS_WHISPER_BIN", "WHISPER_CPP_BIN"} {
		value := strings.TrimSpace(os.Getenv(env))
		if value == "" {
			continue
		}
		envPath := expandHomePath(value)
		if filepath.IsAbs(envPath) && filepath.Clean(envPath) == clean {
			return checkWhisperExecutable(clean)
		}
	}

	base := strings.ToLower(strings.TrimSuffix(filepath.Base(clean), ".exe"))
	if !allowedWhisperBinaryNames[base] {
		return "", fmt.Errorf("only whisper-cli, whisper-cpp or whisper binaries are allowed")
	}
	if !isWhisperTrustedDir(filepath.Dir(clean), dataDir) {
		return "", fmt.Errorf("binary must be inside a trusted directory (%s)", strings.Join(whisperTrustedDirs(dataDir), ", "))
	}
	return checkWhisperExecutable(clean)
}

func checkWhisperExecutable(path string) (string, error) {
	info, err := os.Stat(path)
	if err != nil {
		return "", fmt.Errorf("not found at %s", path)
	}
	if info.IsDir() {
		return "", fmt.Errorf("%s is a directory", path)
	}
	if info.Mode().Perm()&0o111 == 0 {
		return "", fmt.Errorf("%s is not executable", path)
	}
	return path, nil
}

func whisperTrustedDirs(dataDir string) []string {
	var dirs []string
	if dataDir != "" {
		dirs = append(dirs, filepath.Join(dataDir, "bin"))
	}
	dirs = append(dirs, "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin", "/bin")
	if pathEnv := os.Getenv("PATH"); pathEnv != "" {
		dirs = append(dirs, filepath.SplitList(pathEnv)...)
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		dirs = append(dirs, filepath.Join(home, ".local", "bin"), filepath.Join(home, "bin"))
	}
	seen := make(map[string]bool, len(dirs))
	out := make([]string, 0, len(dirs))
	tempDir := filepath.Clean(os.TempDir())
	var dataBin string
	if dataDir != "" {
		if abs, err := filepath.Abs(expandHomePath(filepath.Join(dataDir, "bin"))); err == nil {
			dataBin = filepath.Clean(abs)
		}
	}
	for _, dir := range dirs {
		dir = strings.TrimSpace(dir)
		if dir == "" {
			continue
		}
		abs, err := filepath.Abs(expandHomePath(dir))
		if err != nil {
			continue
		}
		clean := filepath.Clean(abs)
		// 不信任临时目录（测试/下载目录里随时可放一个同名脚本）；dataDir/bin 例外。
		if clean != dataBin && (clean == tempDir || strings.HasPrefix(clean, tempDir+string(filepath.Separator))) {
			continue
		}
		if seen[clean] {
			continue
		}
		seen[clean] = true
		out = append(out, clean)
	}
	return out
}

func isWhisperTrustedDir(dir, dataDir string) bool {
	abs, err := filepath.Abs(expandHomePath(dir))
	if err != nil {
		return false
	}
	clean := filepath.Clean(abs)
	for _, trusted := range whisperTrustedDirs(dataDir) {
		if clean == trusted || strings.HasPrefix(clean, trusted+string(filepath.Separator)) {
			return true
		}
	}
	return false
}

func (s *podcastTranscriptService) GetOptions(ctx context.Context) (PodcastTranscriptOptions, error) {
	opts := PodcastTranscriptOptions{
		DefaultCloudModel: defaultCloudASRModel,
		Providers:         []PodcastTranscriptProviderOption{},
		Presets:           podcastASRPresetsCopy(),
	}
	settings, err := s.settings.GetByPrefix(ctx, "")
	if err != nil {
		return opts, err
	}
	values := make(map[string]string, len(settings))
	for _, item := range settings {
		values[item.Key] = item.Value
	}
	opts.ActiveProviderID = strings.TrimSpace(values["ai.active_provider_id"])
	modelConfigured := false
	savedASRProvider := strings.ToLower(strings.TrimSpace(values["podcast.asr_cloud_provider"]))
	savedASRConfigured := false
	if savedASRProvider != "" && savedASRProvider != "follow" {
		preset := findPodcastASRPreset(savedASRProvider)
		cfg := PodcastTranscriptCloudConfig{
			Provider:  savedASRProvider,
			Protocol:  "openai",
			BaseURL:   strings.TrimRight(strings.TrimSpace(values["podcast.asr_cloud_base_url"]), "/"),
			Model:     strings.TrimSpace(values["podcast.asr_cloud_model"]),
			HasAPIKey: strings.TrimSpace(values["podcast.asr_cloud_api_key"]) != "",
		}
		needsKey := false
		if preset != nil {
			cfg.Protocol = preset.Protocol
			needsKey = preset.NeedsKey
			if cfg.BaseURL == "" {
				cfg.BaseURL = strings.TrimRight(preset.BaseURL, "/")
			}
			if cfg.Model == "" {
				cfg.Model = preset.DefaultModel
			}
		}
		opts.CloudConfig = cfg
		if cfg.Model != "" {
			opts.DefaultCloudModel = cfg.Model
			modelConfigured = true
		}
		savedASRConfigured = cfg.BaseURL != "" && cfg.Model != "" && (!needsKey || cfg.HasAPIKey)
	}
	if v := strings.TrimSpace(values["podcast.asr_cloud_model"]); v != "" {
		opts.DefaultCloudModel = v
		modelConfigured = true
	} else if v := strings.TrimSpace(values["ai.asr_model"]); v != "" {
		opts.DefaultCloudModel = v
		modelConfigured = true
	}
	var saved []AIProviderConfig
	if raw := values["ai.providers"]; raw != "" {
		_ = json.Unmarshal([]byte(raw), &saved)
	}
	for _, item := range saved {
		if item.Placeholder || strings.TrimSpace(item.ID) == "" || strings.EqualFold(item.Provider, "typesafe") {
			continue
		}
		name := strings.TrimSpace(item.Name)
		if name == "" {
			name = item.Provider
		}
		opts.Providers = append(opts.Providers, PodcastTranscriptProviderOption{
			ID:      item.ID,
			Name:    name,
			BaseURL: item.BaseURL,
			Model:   item.Model,
		})
		if strings.TrimSpace(item.BaseURL) != "" && strings.TrimSpace(item.APIKey) != "" && !strings.EqualFold(item.Provider, "typesafe") {
			opts.CloudReady = true
		}
		if !modelConfigured && opts.ActiveProviderID != "" && item.ID == opts.ActiveProviderID && isLikelyASRModel(item.Model) {
			opts.DefaultCloudModel = strings.TrimSpace(item.Model)
			modelConfigured = true
		}
	}
	if !modelConfigured && isLikelyASRModel(values["ai.model"]) {
		opts.DefaultCloudModel = strings.TrimSpace(values["ai.model"])
	}
	flatBase := strings.TrimSpace(values["ai.base_url"])
	flatKey := strings.TrimSpace(values["ai.api_key"])
	if strings.EqualFold(strings.TrimSpace(values["ai.provider"]), "openai") && flatKey != "" {
		opts.CloudReady = true
	} else if flatBase != "" && flatKey != "" {
		opts.CloudReady = true
	}
	if !opts.CloudReady && opts.ActiveProviderID != "" {
		for _, p := range saved {
			if p.ID == opts.ActiveProviderID && !p.Placeholder && strings.TrimSpace(p.BaseURL) != "" && strings.TrimSpace(p.APIKey) != "" && !strings.EqualFold(p.Provider, "typesafe") {
				opts.CloudReady = true
				break
			}
		}
	}
	if savedASRProvider != "" && savedASRProvider != "follow" {
		// 独立云端识别配置存在时，就绪状态只看它，避免 TTS-only 的聊天服务商把按钮误点亮。
		opts.CloudReady = savedASRConfigured
	}

	_, ffmpegErr := exec.LookPath("ffmpeg")
	opts.FFmpegAvailable = ffmpegErr == nil
	if detected := detectLocalWhisperBinary(); detected != "" {
		if validated, err := validateLocalWhisperBinary(detected, s.dataDir); err == nil {
			opts.LocalBinary = validated
		}
	}
	opts.LocalModel = detectLocalWhisperModel(s.dataDir)
	switch {
	case !opts.FFmpegAvailable:
		opts.LocalReason = "ffmpeg_missing"
	case opts.LocalBinary == "":
		opts.LocalReason = "binary_missing"
	case opts.LocalModel == "":
		opts.LocalReason = "model_missing"
	default:
		opts.LocalReady = true
	}
	if s.ai != nil {
		opts.TranslationFastReady, opts.TranslationAIReady, opts.TranslationModel = s.ai.PodcastTranslationCapabilities(ctx)
	}
	return opts, nil
}

func (s *podcastTranscriptService) downloadText(ctx context.Context, rawURL string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "KrssPodcastTranscript/1.0")
	resp, err := s.httpClient(ctx, 30*time.Second).Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		snippet, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		msg := strings.TrimSpace(string(snippet))
		if msg == "" {
			msg = fmt.Sprintf("upstream status %d", resp.StatusCode)
		}
		return nil, fmt.Errorf("upstream status %d: %s", resp.StatusCode, msg)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxTranscriptFileBytes+1))
	if err != nil {
		return nil, err
	}
	if len(body) > maxTranscriptFileBytes {
		return nil, fmt.Errorf("transcript file exceeds %d bytes", maxTranscriptFileBytes)
	}
	if len(body) == 0 {
		return nil, ErrTranscriptNoContent
	}
	return body, nil
}
