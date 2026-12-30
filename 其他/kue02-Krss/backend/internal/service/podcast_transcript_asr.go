package service

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

const (
	cloudChunkSeconds       = 600
	cloudChunkBitrate       = "32k"
	cloudDirectMaxBytes     = 24 << 20
	maxAudioDownloadBytes   = 1 << 30
	whisperModelMissingHint = "ggml model"
)

type audioChunk struct {
	path     string
	name     string
	offset   float64
	duration float64
}

func (s *podcastTranscriptService) httpClient(ctx context.Context, timeout time.Duration) *http.Client {
	if s.clients != nil {
		return s.clients.NewHTTPClient(ctx, timeout)
	}
	return &http.Client{Timeout: timeout}
}

func (s *podcastTranscriptService) mediaClient(ctx context.Context, headerTimeout time.Duration) *http.Client {
	if s.clients != nil {
		return s.clients.NewMediaHTTPClient(ctx, headerTimeout)
	}
	return &http.Client{}
}

func (s *podcastTranscriptService) runGeneration(ctx context.Context, entry model.Entry, feed model.Feed, cfg resolvedASRConfig, language, token string) {
	entryID := entry.ID
	fail := func(msg string) {
		if ctx.Err() != nil {
			return
		}
		logger.Warn("podcast transcript generation failed", "module", "service", "action", "generate", "resource", "transcript", "result", "failed", "entry_id", entryID, "engine", cfg.Engine, "error", msg)
		_ = s.transcripts.FailTranscriptJob(context.Background(), entryID, token, msg)
	}
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "download_audio", 4)
	tmpDir, err := os.MkdirTemp("", "krss-podcast-transcript-*")
	if err != nil {
		fail("prepare temp dir: " + err.Error())
		return
	}
	defer os.RemoveAll(tmpDir)

	audioPath, err := s.downloadAudio(ctx, entry, tmpDir)
	if err != nil {
		fail("download audio: " + err.Error())
		return
	}

	prompt := buildASRPrompt(entry, feed)
	var (
		segments     []model.PodcastTranscriptSegment
		detectedLang string
	)

	// 选中 asr Provider 时优先走插件转写；未选中 / 失败 / 超时回落既有云端 / 本机识别路径。
	if audioURL := resolveEnclosureAudioURL(entry); audioURL != "" {
		if asr, ok := transcribeWithProvider(ctx, audioURL, language); ok {
			segments = segmentsFromProviderTranscript(asr.Transcript)
			detectedLang = asr.Language
			if len(segments) > 0 {
				s.persistProviderTranscript(ctx, entryID, token, language, detectedLang, segments)
				return
			}
		}
	}

	switch cfg.Engine {
	case "cloud":
		segments, detectedLang, err = s.transcribeCloud(ctx, entryID, token, cfg, audioPath, tmpDir, language, prompt)
	case "local":
		segments, err = s.transcribeLocal(ctx, entryID, token, cfg, audioPath, tmpDir, language, prompt)
	default:
		err = fmt.Errorf("unsupported engine %q", cfg.Engine)
	}
	if err != nil {
		fail(err.Error())
		return
	}

	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "postprocess", 94)
	segments = ResegmentTranscript(CleanTranscriptSegments(segments))
	if len(segments) == 0 {
		fail("transcript contains no usable cues after post-processing")
		return
	}
	finalLang := language
	if finalLang == "auto" {
		finalLang = strings.TrimSpace(detectedLang)
		if finalLang == "" {
			finalLang = "auto"
		}
	}
	transcript := model.PodcastTranscript{
		EntryID:   entryID,
		Source:    "generated",
		Format:    transcriptFormatASR,
		Language:  finalLang,
		Text:      TranscriptPlainText(segments),
		Segments:  segments,
		Model:     cfg.Model,
		Provider:  cfg.ProviderName,
		UpdatedAt: time.Now(),
	}
	if err := s.transcripts.CompleteTranscriptJob(ctx, transcript, token); err != nil {
		if errors.Is(err, repository.ErrTranscriptJobNotActive) {
			return
		}
		fail("save transcript: " + err.Error())
		return
	}
	logger.Info("podcast transcript generated", "module", "service", "action", "generate", "resource", "transcript", "result", "ok",
		"entry_id", entryID, "engine", cfg.Engine, "provider", cfg.ProviderName, "model", cfg.Model, "segments", len(segments), "language", finalLang)
}

func (s *podcastTranscriptService) downloadAudio(ctx context.Context, entry model.Entry, tmpDir string) (string, error) {
	if entry.EnclosureURL == nil || strings.TrimSpace(*entry.EnclosureURL) == "" {
		return "", fmt.Errorf("episode has no audio URL")
	}
	rawURL := strings.TrimSpace(*entry.EnclosureURL)
	if !strings.HasPrefix(rawURL, "http://") && !strings.HasPrefix(rawURL, "https://") {
		if entry.URL != nil && *entry.URL != "" {
			if base, err := url.Parse(*entry.URL); err == nil {
				if ref, err := url.Parse(rawURL); err == nil {
					rawURL = base.ResolveReference(ref).String()
				}
			}
		}
	}
	if !strings.HasPrefix(rawURL, "http://") && !strings.HasPrefix(rawURL, "https://") {
		return "", fmt.Errorf("invalid audio URL")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("User-Agent", "KrssPodcastTranscript/1.0")
	resp, err := s.mediaClient(ctx, 30*time.Second).Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		snippet, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return "", fmt.Errorf("upstream status %d: %s", resp.StatusCode, strings.TrimSpace(string(snippet)))
	}
	ext := audioExtensionFromURLAndType(rawURL, resp.Header.Get("Content-Type"))
	dest := filepath.Join(tmpDir, "source"+ext)
	f, err := os.Create(dest)
	if err != nil {
		return "", err
	}
	written, copyErr := io.Copy(f, io.LimitReader(resp.Body, maxAudioDownloadBytes+1))
	closeErr := f.Close()
	if copyErr != nil {
		return "", copyErr
	}
	if closeErr != nil {
		return "", closeErr
	}
	if written > maxAudioDownloadBytes {
		return "", fmt.Errorf("audio file exceeds %d bytes", maxAudioDownloadBytes)
	}
	if written == 0 {
		return "", fmt.Errorf("downloaded audio is empty")
	}
	return dest, nil
}

func audioExtensionFromURLAndType(rawURL, contentType string) string {
	ct := strings.ToLower(strings.TrimSpace(strings.Split(contentType, ";")[0]))
	switch ct {
	case "audio/mp4", "audio/x-m4a", "audio/m4a":
		return ".m4a"
	case "audio/ogg", "application/ogg":
		return ".ogg"
	case "audio/opus":
		return ".opus"
	case "audio/wav", "audio/x-wav":
		return ".wav"
	case "audio/flac":
		return ".flac"
	case "audio/aac":
		return ".aac"
	case "audio/mpeg", "audio/mp3":
		return ".mp3"
	}
	if parsed, err := url.Parse(rawURL); err == nil {
		ext := strings.ToLower(filepath.Ext(parsed.Path))
		switch ext {
		case ".mp3", ".m4a", ".aac", ".ogg", ".oga", ".opus", ".wav", ".flac", ".webm":
			return ext
		}
	}
	return ".mp3"
}

func (s *podcastTranscriptService) transcribeCloud(ctx context.Context, entryID int64, token string, cfg resolvedASRConfig, audioPath, tmpDir, language, prompt string) ([]model.PodcastTranscriptSegment, string, error) {
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "prepare_audio", 10)
	ffmpeg, _ := exec.LookPath("ffmpeg")
	chunkSeconds := cfg.ChunkSeconds
	if chunkSeconds <= 0 {
		chunkSeconds = defaultCloudChunkSeconds
	}
	chunkFormat := "mp3"
	if cfg.Protocol == "doubao" || cfg.Protocol == "deepseek" {
		chunkFormat = "wav"
	}
	chunks, err := prepareCloudAudioChunks(ctx, ffmpeg, audioPath, tmpDir, chunkFormat, chunkSeconds)
	if err != nil {
		return nil, "", err
	}
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "transcribe", 15)
	var (
		segments     []model.PodcastTranscriptSegment
		detectedLang string
	)
	total := len(chunks)
	for i, chunk := range chunks {
		progress := 15
		if total > 0 {
			progress += 70 * i / total
		}
		_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "transcribe", progress)
		chunkSegs, lang, err := s.transcribeCloudChunk(ctx, cfg, chunk, language, prompt)
		if err != nil {
			if total > 1 {
				return nil, "", fmt.Errorf("transcribe audio chunk %d/%d: %w", i+1, total, err)
			}
			return nil, "", fmt.Errorf("transcribe audio: %w", err)
		}
		segments = append(segments, chunkSegs...)
		if detectedLang == "" && lang != "" {
			detectedLang = lang
		}
	}
	if total > 0 {
		_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "transcribe", 88)
	}
	return segments, detectedLang, nil
}

func prepareCloudAudioChunks(ctx context.Context, ffmpeg, audioPath, tmpDir, format string, chunkSeconds int) ([]audioChunk, error) {
	if chunkSeconds <= 0 {
		chunkSeconds = defaultCloudChunkSeconds
	}
	if format != "wav" {
		format = "mp3"
	}
	if ffmpeg == "" {
		info, err := os.Stat(audioPath)
		if err != nil {
			return nil, err
		}
		if info.Size() > cloudDirectMaxBytes {
			return nil, fmt.Errorf("audio is larger than 24MB and ffmpeg is not installed; install ffmpeg to split long episodes")
		}
		ffprobe, _ := exec.LookPath("ffprobe")
		duration := probeAudioDuration(ctx, ffprobe, audioPath)
		return []audioChunk{{path: audioPath, name: filepath.Base(audioPath), offset: 0, duration: duration}}, nil
	}
	pattern := filepath.Join(tmpDir, "chunk_%03d."+format)
	args := []string{
		"-hide_banner", "-loglevel", "error", "-y",
		"-i", audioPath,
		"-vn", "-ac", "1", "-ar", "16000",
	}
	if format == "wav" {
		args = append(args, "-c:a", "pcm_s16le")
	} else {
		args = append(args, "-b:a", cloudChunkBitrate)
	}
	args = append(args, "-f", "segment", "-segment_time", strconv.Itoa(chunkSeconds), "-reset_timestamps", "1", pattern)
	cmd := exec.CommandContext(ctx, ffmpeg, args...)
	if out, err := cmd.CombinedOutput(); err != nil {
		return nil, fmt.Errorf("ffmpeg split audio failed: %v: %s", err, strings.TrimSpace(string(out)))
	}
	paths, err := filepath.Glob(filepath.Join(tmpDir, "chunk_*."+format))
	if err != nil || len(paths) == 0 {
		return nil, fmt.Errorf("ffmpeg produced no audio chunks")
	}
	sort.Strings(paths)
	ffprobe, _ := exec.LookPath("ffprobe")
	chunks := make([]audioChunk, 0, len(paths))
	offset := 0.0
	for _, path := range paths {
		duration := probeAudioDuration(ctx, ffprobe, path)
		if duration <= 0 {
			duration = float64(chunkSeconds)
		}
		chunks = append(chunks, audioChunk{
			path:     path,
			name:     filepath.Base(path),
			offset:   offset,
			duration: duration,
		})
		offset += duration
	}
	return chunks, nil
}

func probeAudioDuration(ctx context.Context, ffprobe, path string) float64 {
	if ffprobe == "" {
		return 0
	}
	cmd := exec.CommandContext(ctx, ffprobe, "-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", path)
	out, err := cmd.Output()
	if err != nil {
		return 0
	}
	value, err := strconv.ParseFloat(strings.TrimSpace(string(out)), 64)
	if err != nil || value <= 0 {
		return 0
	}
	return value
}

func (s *podcastTranscriptService) transcribeCloudChunk(ctx context.Context, cfg resolvedASRConfig, chunk audioChunk, language, prompt string) ([]model.PodcastTranscriptSegment, string, error) {
	switch cfg.Protocol {
	case "doubao":
		return s.transcribeDoubaoChunk(ctx, cfg, chunk)
	case "deepseek":
		return s.transcribeDeepSeekChunk(ctx, cfg, chunk)
	default:
		return s.transcribeOpenAIChunk(ctx, cfg, chunk, language, prompt)
	}
}

func (s *podcastTranscriptService) transcribeOpenAIChunk(ctx context.Context, cfg resolvedASRConfig, chunk audioChunk, language, prompt string) ([]model.PodcastTranscriptSegment, string, error) {
	endpoint := strings.TrimRight(cfg.BaseURL, "/") + "/audio/transcriptions"
	buildReq := func(verbose bool) (*http.Request, error) {
		var body bytes.Buffer
		writer := multipart.NewWriter(&body)
		file, err := os.Open(chunk.path)
		if err != nil {
			return nil, err
		}
		defer file.Close()
		part, err := writer.CreateFormFile("file", chunk.name)
		if err != nil {
			return nil, err
		}
		if _, err := io.Copy(part, file); err != nil {
			return nil, err
		}
		if err := writer.WriteField("model", cfg.Model); err != nil {
			return nil, err
		}
		// 硅基流动只接受 file + model，其余字段会 400；其它 OpenAI 兼容服务照常带时间戳参数。
		if cfg.ProviderID != "siliconflow" {
			responseFormat := "json"
			if verbose {
				responseFormat = "verbose_json"
			}
			if err := writer.WriteField("response_format", responseFormat); err != nil {
				return nil, err
			}
			if verbose {
				if err := writer.WriteField("timestamp_granularities[]", "segment"); err != nil {
					return nil, err
				}
			}
			if language != "" && language != "auto" {
				if err := writer.WriteField("language", language); err != nil {
					return nil, err
				}
			}
			if prompt != "" {
				if err := writer.WriteField("prompt", prompt); err != nil {
					return nil, err
				}
			}
		}
		if err := writer.Close(); err != nil {
			return nil, err
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, &body)
		if err != nil {
			return nil, err
		}
		if strings.TrimSpace(cfg.APIKey) != "" {
			req.Header.Set("Authorization", "Bearer "+cfg.APIKey)
		}
		req.Header.Set("Content-Type", writer.FormDataContentType())
		return req, nil
	}

	client := s.httpClient(ctx, 15*time.Minute)
	var (
		respBody    []byte
		contentType string
		lastErr     error
	)
	for attempt := 0; attempt < 2; attempt++ {
		verbose := attempt == 0
		req, err := buildReq(verbose)
		if err != nil {
			return nil, "", err
		}
		resp, err := client.Do(req)
		if err != nil {
			return nil, "", err
		}
		body, readErr := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
		_ = resp.Body.Close()
		if readErr != nil {
			return nil, "", readErr
		}
		if resp.StatusCode >= 200 && resp.StatusCode < 300 {
			respBody = body
			contentType = resp.Header.Get("Content-Type")
			lastErr = nil
			break
		}
		msg := strings.TrimSpace(string(body))
		if len(msg) > 400 {
			msg = msg[:400]
		}
		lastErr = fmt.Errorf("upstream status %d: %s", resp.StatusCode, msg)
		if attempt == 0 && (resp.StatusCode == http.StatusBadRequest || resp.StatusCode == http.StatusUnprocessableEntity) {
			// 有些 OpenAI 兼容服务不支持 verbose_json/timestamp_granularities，退回 json 再试一次。
			continue
		}
		return nil, "", lastErr
	}
	if lastErr != nil {
		return nil, "", lastErr
	}

	var parsed struct {
		Text     string `json:"text"`
		Language string `json:"language"`
		Segments []struct {
			Start float64 `json:"start"`
			End   float64 `json:"end"`
			Text  string  `json:"text"`
		} `json:"segments"`
	}
	jsonOK := json.Unmarshal(respBody, &parsed) == nil
	if jsonOK && len(parsed.Segments) > 0 {
		out := make([]model.PodcastTranscriptSegment, 0, len(parsed.Segments))
		totalDuration := 0.0
		for _, seg := range parsed.Segments {
			text := normalizeTranscriptText(seg.Text)
			if text == "" {
				continue
			}
			start, end := seg.Start, seg.End
			if end <= start {
				end = start + 1.5
			}
			totalDuration += end - start
			out = append(out, model.PodcastTranscriptSegment{
				Start: chunk.offset + start,
				End:   chunk.offset + end,
				Text:  text,
			})
		}
		if len(out) > 0 && totalDuration > 0.01 {
			return out, strings.TrimSpace(parsed.Language), nil
		}
	}
	// 纯文本返回（json/text 或未带 segments）：按句拆开，用本块时长按字数比例分配时间。
	plain := parsed.Text
	if !jsonOK || strings.TrimSpace(plain) == "" {
		candidate := strings.TrimSpace(string(respBody))
		if !jsonOK {
			plain = candidate
		} else {
			plain = parsed.Text
		}
	}
	plain = normalizeTranscriptText(plain)
	if plain == "" {
		return nil, "", fmt.Errorf("ASR returned empty text")
	}
	duration := chunk.duration
	if duration <= 0 {
		duration = estimateSpeechDuration(plain)
	}
	segs := SplitTimedText(plain, chunk.offset, chunk.offset+duration)
	lang := ""
	if jsonOK {
		lang = strings.TrimSpace(parsed.Language)
	}
	_ = contentType
	return segs, lang, nil
}

func (s *podcastTranscriptService) transcribeDeepSeekChunk(ctx context.Context, cfg resolvedASRConfig, chunk audioChunk) ([]model.PodcastTranscriptSegment, string, error) {
	var body bytes.Buffer
	writer := multipart.NewWriter(&body)
	file, err := os.Open(chunk.path)
	if err != nil {
		return nil, "", err
	}
	defer file.Close()
	part, err := writer.CreateFormFile("file", "input.wav")
	if err != nil {
		return nil, "", err
	}
	if _, err := io.Copy(part, file); err != nil {
		return nil, "", err
	}
	if err := writer.Close(); err != nil {
		return nil, "", err
	}
	endpoint := strings.TrimRight(cfg.BaseURL, "/") + "/v1/tools/asr"
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, &body)
	if err != nil {
		return nil, "", err
	}
	if strings.TrimSpace(cfg.APIKey) != "" {
		req.Header.Set("Authorization", "Bearer "+cfg.APIKey)
	}
	req.Header.Set("Content-Type", writer.FormDataContentType())
	resp, err := s.httpClient(ctx, 15*time.Minute).Do(req)
	if err != nil {
		return nil, "", err
	}
	defer resp.Body.Close()
	raw, readErr := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	if readErr != nil {
		return nil, "", readErr
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, "", fmt.Errorf("upstream status %d: %s", resp.StatusCode, clipErrorBody(raw))
	}
	var parsed struct {
		Text  string `json:"text"`
		Error *struct {
			Message string `json:"message"`
		} `json:"error"`
	}
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return nil, "", fmt.Errorf("parse DeepSeek ASR response: %w", err)
	}
	if parsed.Error != nil && parsed.Error.Message != "" {
		return nil, "", fmt.Errorf("deepseek ASR error: %s", parsed.Error.Message)
	}
	text := normalizeTranscriptText(parsed.Text)
	if text == "" {
		return nil, "", nil
	}
	duration := chunk.duration
	if duration <= 0 {
		duration = estimateSpeechDuration(text)
	}
	return SplitTimedText(text, chunk.offset, chunk.offset+duration), "", nil
}

func (s *podcastTranscriptService) transcribeDoubaoChunk(ctx context.Context, cfg resolvedASRConfig, chunk audioChunk) ([]model.PodcastTranscriptSegment, string, error) {
	raw, err := os.ReadFile(chunk.path)
	if err != nil {
		return nil, "", err
	}
	modelName := strings.TrimSpace(cfg.Model)
	if modelName == "" {
		modelName = "bigmodel"
	}
	payload := map[string]any{
		"user":  map[string]any{"uid": "krss"},
		"audio": map[string]any{"data": base64.StdEncoding.EncodeToString(raw)},
		"request": map[string]any{
			"model_name":      modelName,
			"enable_itn":      true,
			"enable_punc":     true,
			"show_utterances": true,
		},
	}
	encoded, err := json.Marshal(payload)
	if err != nil {
		return nil, "", err
	}
	endpoint := strings.TrimRight(cfg.BaseURL, "/") + "/auc/bigmodel/recognize/flash"
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(encoded))
	if err != nil {
		return nil, "", err
	}
	req.Header.Set("Content-Type", "application/json")
	if strings.TrimSpace(cfg.APIKey) != "" {
		req.Header.Set("X-Api-Key", cfg.APIKey)
	}
	req.Header.Set("X-Api-Resource-Id", "volc.bigasr.auc_turbo")
	req.Header.Set("X-Api-Request-Id", uuid.NewString())
	req.Header.Set("X-Api-Sequence", "-1")
	resp, err := s.httpClient(ctx, 15*time.Minute).Do(req)
	if err != nil {
		return nil, "", err
	}
	defer resp.Body.Close()
	body, readErr := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if readErr != nil {
		return nil, "", readErr
	}
	statusCode := strings.TrimSpace(resp.Header.Get("X-Api-Status-Code"))
	statusMessage := strings.TrimSpace(resp.Header.Get("X-Api-Message"))
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, "", fmt.Errorf("upstream status %d: %s", resp.StatusCode, clipErrorBody(body))
	}
	if statusCode == "20000003" {
		// 静音块没有识别结果，直接跳过。
		return nil, "", nil
	}
	if statusCode != "" && statusCode != "20000000" {
		return nil, "", fmt.Errorf("doubao ASR error %s: %s", statusCode, statusMessage)
	}
	var parsed struct {
		Result struct {
			Text       string `json:"text"`
			Utterances []struct {
				Text      string  `json:"text"`
				StartTime float64 `json:"start_time"`
				EndTime   float64 `json:"end_time"`
			} `json:"utterances"`
		} `json:"result"`
	}
	if err := json.Unmarshal(body, &parsed); err != nil {
		return nil, "", fmt.Errorf("parse Doubao ASR response: %w", err)
	}
	out := make([]model.PodcastTranscriptSegment, 0, len(parsed.Result.Utterances))
	for _, item := range parsed.Result.Utterances {
		text := normalizeTranscriptText(item.Text)
		if text == "" {
			continue
		}
		start := chunk.offset + item.StartTime/1000
		end := chunk.offset + item.EndTime/1000
		if end <= start {
			end = start + 1.5
		}
		out = append(out, model.PodcastTranscriptSegment{Start: start, End: end, Text: text})
	}
	if len(out) > 0 {
		return out, "", nil
	}
	text := normalizeTranscriptText(parsed.Result.Text)
	if text == "" {
		return nil, "", nil
	}
	duration := chunk.duration
	if duration <= 0 {
		duration = estimateSpeechDuration(text)
	}
	return SplitTimedText(text, chunk.offset, chunk.offset+duration), "", nil
}

func clipErrorBody(raw []byte) string {
	msg := strings.TrimSpace(string(raw))
	if len(msg) > 400 {
		msg = msg[:400]
	}
	return msg
}

func estimateSpeechDuration(text string) float64 {
	n := float64(utf8.RuneCountInString(text))
	d := n * 0.18
	if d < 2 {
		d = 2
	}
	return d
}

func (s *podcastTranscriptService) transcribeLocal(ctx context.Context, entryID int64, token string, cfg resolvedASRConfig, audioPath, tmpDir, language, prompt string) ([]model.PodcastTranscriptSegment, error) {
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "prepare_audio", 10)
	ffmpeg := cfg.FFmpeg
	if ffmpeg == "" {
		ffmpeg, _ = exec.LookPath("ffmpeg")
	}
	if ffmpeg == "" {
		return nil, fmt.Errorf("local ASR requires ffmpeg in PATH")
	}
	wavPath := filepath.Join(tmpDir, "input.wav")
	args := []string{"-hide_banner", "-loglevel", "error", "-y", "-i", audioPath, "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", wavPath}
	if out, err := exec.CommandContext(ctx, ffmpeg, args...).CombinedOutput(); err != nil {
		return nil, fmt.Errorf("ffmpeg convert audio failed: %v: %s", err, strings.TrimSpace(string(out)))
	}
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "transcribe", 25)

	outPrefix := filepath.Join(tmpDir, "whisper-output")
	lang := language
	if lang == "" {
		lang = "auto"
	}
	whisperArgs := []string{"-m", cfg.LocalModel, "-f", wavPath, "-oj", "-of", outPrefix, "-l", lang}
	if prompt != "" {
		whisperArgs = append(whisperArgs, "--prompt", prompt)
	}
	cmd := exec.CommandContext(ctx, cfg.LocalBinary, whisperArgs...)
	var combined bytes.Buffer
	cmd.Stdout = &limitedBuffer{buf: &combined, limit: 256 << 10}
	cmd.Stderr = &limitedBuffer{buf: &combined, limit: 256 << 10}
	if err := cmd.Run(); err != nil {
		tail := strings.TrimSpace(combined.String())
		if len(tail) > 800 {
			tail = tail[len(tail)-800:]
		}
		if tail != "" {
			return nil, fmt.Errorf("whisper.cpp failed: %v: %s", err, tail)
		}
		return nil, fmt.Errorf("whisper.cpp failed: %w", err)
	}
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "transcribe", 85)

	raw, err := os.ReadFile(outPrefix + ".json")
	if err != nil {
		return nil, fmt.Errorf("read whisper.cpp output: %w", err)
	}
	var parsed struct {
		Transcription []struct {
			Offsets struct {
				From int64 `json:"from"`
				To   int64 `json:"to"`
			} `json:"offsets"`
			Timestamps struct {
				From string `json:"from"`
				To   string `json:"to"`
			} `json:"timestamps"`
			Text string `json:"text"`
		} `json:"transcription"`
	}
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return nil, fmt.Errorf("parse whisper.cpp JSON output: %w", err)
	}
	out := make([]model.PodcastTranscriptSegment, 0, len(parsed.Transcription))
	for _, item := range parsed.Transcription {
		text := normalizeTranscriptText(item.Text)
		if text == "" {
			continue
		}
		start := float64(item.Offsets.From) / 1000
		end := float64(item.Offsets.To) / 1000
		if start <= 0 && end <= 0 {
			start, _ = parseTranscriptClock(strings.ReplaceAll(item.Timestamps.From, ",", "."))
			end, _ = parseTranscriptClock(strings.ReplaceAll(item.Timestamps.To, ",", "."))
		}
		if end <= start {
			end = start + 1.5
		}
		out = append(out, model.PodcastTranscriptSegment{Start: start, End: end, Text: text})
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("whisper.cpp returned no transcription segments")
	}
	return out, nil
}

type limitedBuffer struct {
	buf   *bytes.Buffer
	limit int
}

func (b *limitedBuffer) Write(p []byte) (int, error) {
	remaining := b.limit - b.buf.Len()
	if remaining > 0 {
		if len(p) > remaining {
			_, _ = b.buf.Write(p[:remaining])
		} else {
			_, _ = b.buf.Write(p)
		}
	}
	return len(p), nil
}

var (
	asrURLRe      = regexp.MustCompile(`(?i)https?://\S+|www\.\S+`)
	asrEmailRe    = regexp.MustCompile(`(?i)[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}`)
	asrHTMLTagRe  = regexp.MustCompile(`<[^>]+>`)
	asrWhitespace = regexp.MustCompile(`\s+`)
)

// buildASRPrompt 用节目名 + 单集标题 + 简介开头做识别上下文（类似 sip 的热词/背景提示），
// 帮助模型正确写出人名、产品名与术语；剔除链接、邮箱、广告/社交套话，限 220 字避免压住识别。
func buildASRPrompt(entry model.Entry, feed model.Feed) string {
	title := strings.TrimSpace(derefPtr(entry.Title))
	var desc string
	if entry.Content != nil {
		plain := asrHTMLTagRe.ReplaceAllString(*entry.Content, " ")
		plain = asrURLRe.ReplaceAllString(plain, " ")
		plain = asrEmailRe.ReplaceAllString(plain, " ")
		plain = asrWhitespace.ReplaceAllString(strings.TrimSpace(plain), " ")
		desc = plain
	}
	parts := make([]string, 0, 3)
	if feed.Title != "" {
		parts = append(parts, "Podcast: "+strings.TrimSpace(feed.Title))
	}
	if title != "" {
		parts = append(parts, "Episode: "+title)
	}
	prompt := strings.Join(parts, ". ")
	if desc != "" {
		descRunes := []rune(desc)
		if len(descRunes) > 120 {
			descRunes = descRunes[:120]
		}
		prompt += ". " + string(descRunes)
	}
	runes := []rune(strings.TrimSpace(prompt))
	if len(runes) > 220 {
		runes = runes[:220]
	}
	return string(runes)
}

func derefPtr(v *string) string {
	if v == nil {
		return ""
	}
	return *v
}

// resolveEnclosureAudioURL 解析条目 enclosure 的绝对音频地址（无合法地址返回空串）。
func resolveEnclosureAudioURL(entry model.Entry) string {
	if entry.EnclosureURL == nil || strings.TrimSpace(*entry.EnclosureURL) == "" {
		return ""
	}
	rawURL := strings.TrimSpace(*entry.EnclosureURL)
	if !strings.HasPrefix(rawURL, "http://") && !strings.HasPrefix(rawURL, "https://") {
		if entry.URL != nil && *entry.URL != "" {
			if base, err := url.Parse(*entry.URL); err == nil {
				if ref, err := url.Parse(rawURL); err == nil {
					rawURL = base.ResolveReference(ref).String()
				}
			}
		}
	}
	if !strings.HasPrefix(rawURL, "http://") && !strings.HasPrefix(rawURL, "https://") {
		return ""
	}
	return rawURL
}

// segmentsFromProviderTranscript 把插件返回的纯文本按句子拆成字幕句（无时间轴，Start/End 置 0）。
func segmentsFromProviderTranscript(text string) []model.PodcastTranscriptSegment {
	lines := splitTranscriptSentences(text)
	segments := make([]model.PodcastTranscriptSegment, 0, len(lines))
	for _, line := range lines {
		segments = append(segments, model.PodcastTranscriptSegment{Text: line})
	}
	return segments
}

// persistProviderTranscript 保存插件转写结果并收尾任务（与既有引擎同口径的后处理与落库）。
func (s *podcastTranscriptService) persistProviderTranscript(ctx context.Context, entryID int64, token, language, detectedLang string, segments []model.PodcastTranscriptSegment) {
	_ = s.transcripts.UpdateTranscriptJob(ctx, entryID, token, "postprocess", 94)
	segments = ResegmentTranscript(CleanTranscriptSegments(segments))
	if len(segments) == 0 {
		s.failProviderTranscript(ctx, entryID, token, "provider transcript contains no usable cues after post-processing")
		return
	}
	finalLang := language
	if finalLang == "auto" {
		finalLang = strings.TrimSpace(detectedLang)
		if finalLang == "" {
			finalLang = "auto"
		}
	}
	transcript := model.PodcastTranscript{
		EntryID:   entryID,
		Source:    "generated",
		Format:    transcriptFormatASR,
		Language:  finalLang,
		Text:      TranscriptPlainText(segments),
		Segments:  segments,
		Model:     "plugin",
		Provider:  "plugin-asr",
		UpdatedAt: time.Now(),
	}
	if err := s.transcripts.CompleteTranscriptJob(ctx, transcript, token); err != nil {
		if errors.Is(err, repository.ErrTranscriptJobNotActive) {
			return
		}
		s.failProviderTranscript(ctx, entryID, token, "save transcript: "+err.Error())
		return
	}
	logger.Info("podcast transcript generated via provider",
		"module", "service", "action", "generate", "resource", "transcript", "result", "ok",
		"entry_id", entryID, "provider", "plugin-asr", "segments", len(segments), "language", finalLang)
}

// failProviderTranscript 标记转写任务失败并记日志（脱离响应 ctx 的后台口径由调用方保证）。
func (s *podcastTranscriptService) failProviderTranscript(ctx context.Context, entryID int64, token, msg string) {
	_ = s.transcripts.FailTranscriptJob(context.Background(), entryID, token, msg)
	logger.Warn("podcast provider transcript failed",
		"module", "service", "action", "generate", "resource", "transcript", "result", "failed",
		"entry_id", entryID, "error", msg)
}
