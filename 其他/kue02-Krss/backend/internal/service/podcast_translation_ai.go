package service

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"regexp"
	"strings"
	"sync"
	"unicode"

	"krss/backend/internal/service/ai"
	"krss/backend/pkg/logger"
)

// 播客字幕翻译的两种模式，对齐 SIP 的「翻译 / 精翻」口径：
//   - fast：免费极速通道（Google / 有道 / 微软 / B站）逐句直译；没有免费通道时退回 AI 单遍直译；
//   - polished：AI 语境精翻 —— 先读节目标题/简介/字幕开头生成概要、说话人与术语表，
//     再带前后文按批翻译，最后二遍润色（更自然、少翻译腔，耗时更长）。
const (
	PodcastTranslationModeFast     = "fast"
	PodcastTranslationModePolished = "polished"
)

type PodcastSubtitleTranslationRequest struct {
	EntryID        int64
	Title          string
	Show           string
	Description    string
	SourceLanguage string
	TargetLang     string
	Mode           string
	Segments       []string
	// Existing 是上一次取消保存/任务失败留下的逐句译文（未译为空串）；非空项会直接跳过续翻。
	Existing []string
}

// PodcastSubtitleTranslationProgress 是翻译任务的进度回调：除步骤与计数外，
// 还带上当前已译出的逐句快照（未译为空串，与入参下标对齐），用于前端实时显示译文。
type PodcastSubtitleTranslationProgress struct {
	Step     string
	Done     int
	Total    int
	Segments []string
}

type PodcastSubtitleTranslationResult struct {
	Segments []string
	Provider string
	Model    string
}

type podcastTranslationContext struct {
	Summary  string `json:"summary"`
	Speakers []struct {
		Original   string `json:"original"`
		Translated string `json:"translated"`
	} `json:"speakers"`
	Glossary []struct {
		Source string `json:"source"`
		Target string `json:"target"`
	} `json:"glossary"`
}

func (s *aiService) PodcastTranslationCapabilities(ctx context.Context) (fast bool, aiReady bool, model string) {
	fast = len(s.getFreeTranslateChannels(ctx)) > 0
	if cfg, err := s.getAIConfigForScene(ctx, SceneTranslate); err == nil && cfg.APIKey != "" && cfg.Model != "" && !strings.EqualFold(cfg.Provider, ai.ProviderTypeSafe) {
		aiReady = true
		model = cfg.Model
	}
	return fast, aiReady, model
}

// TranslatePodcastSubtitles 按模式翻译整份字幕；返回的 Segments 与入参下标一一对齐。
func (s *aiService) TranslatePodcastSubtitles(
	ctx context.Context,
	req PodcastSubtitleTranslationRequest,
	onProgress func(PodcastSubtitleTranslationProgress),
) (*PodcastSubtitleTranslationResult, error) {
	total := len(req.Segments)
	out := make([]string, total)
	report := func(step string, done, totalCount int) {
		if onProgress == nil {
			return
		}
		snapshot := make([]string, len(out))
		copy(snapshot, out)
		onProgress(PodcastSubtitleTranslationProgress{
			Step:     step,
			Done:     done,
			Total:    totalCount,
			Segments: snapshot,
		})
	}
	todo := make([]int, 0, total)
	for i, text := range req.Segments {
		trimmed := strings.TrimSpace(text)
		if i < len(req.Existing) {
			if existing := strings.TrimSpace(req.Existing[i]); existing != "" {
				out[i] = existing
				continue
			}
		}
		if trimmed == "" || subtitleAlreadyInTargetLanguage(trimmed, req.TargetLang) {
			out[i] = trimmed
			continue
		}
		todo = append(todo, i)
	}
	if len(todo) == 0 {
		return &PodcastSubtitleTranslationResult{
			Segments: out,
			Provider: "passthrough",
			Model:    "",
		}, nil
	}

	// 按模式解析可用配置
	cfg, cfgErr := s.getAIConfigForScene(ctx, SceneTranslate)
	aiReady := cfgErr == nil && cfg.APIKey != "" && cfg.Model != "" && !strings.EqualFold(cfg.Provider, ai.ProviderTypeSafe)
	freeChannels := s.getFreeTranslateChannels(ctx)
	translateFreeOnly := s.sceneSettingValue(ctx, keyAISceneTranslate) == "free"

	mode := strings.ToLower(strings.TrimSpace(req.Mode))
	if mode == "" {
		mode = PodcastTranslationModeFast
	}
	if translateFreeOnly && mode == PodcastTranslationModePolished {
		return nil, fmt.Errorf("translation scene is set to free channels only; polished subtitle translation requires an AI model")
	}
	if translateFreeOnly && len(freeChannels) == 0 {
		return nil, fmt.Errorf("translation scene is set to free channels only, but no free translate channel is enabled")
	}
	if mode == PodcastTranslationModeFast && len(freeChannels) > 0 {
		providerName, usedChannel, freeErr := s.translatePodcastSegmentsFree(ctx, freeChannels, req, todo, out, report)
		if freeErr == nil {
			return &PodcastSubtitleTranslationResult{
				Segments: out,
				Provider: providerName,
				Model:    usedChannel,
			}, nil
		}
		if !aiReady {
			return nil, fmt.Errorf("free translate channels failed: %w", freeErr)
		}
		logger.Warn("podcast subtitle free translation partially failed, falling back to AI", "module", "service", "action", "translate_podcast", "resource", "transcript", "result", "degraded", "entry_id", req.EntryID, "error", freeErr)
	}
	if !aiReady {
		return nil, fmt.Errorf("no free translate channel or AI model configured for subtitle translation")
	}

	provider, err := s.newAIProvider(ctx, req.EntryID, cfg)
	if err != nil {
		return nil, fmt.Errorf("create translation provider: %w", err)
	}
	providerName := providerDisplayName(cfg)

	// 精翻：先做语境准备（概要 / 说话人 / 术语表）；失败不阻塞主流程。
	var prep *podcastTranslationContext
	if mode == PodcastTranslationModePolished {
		report("prepare_context", 0, 1)
		prep = s.preparePodcastTranslationContext(ctx, provider, req)
		report("prepare_context", 1, 1)
	}

	// 第一遍：带上下文按批翻译（缺失项单独重试，最终仍缺失才回退原文/免费通道）。
	translateSystem := buildPodcastTranslateSystemPrompt(req.TargetLang, prep, mode == PodcastTranslationModePolished)
	pending := append([]int(nil), todo...)
	reviewed := 0
	for start := 0; start < len(todo); {
		ids, end := nextPodcastTranslationBatch(todo, start, req.Segments)
		start = end
		builder := func(sub []int) string { return buildPodcastTranslatePayload(req, sub, prep) }
		if err := s.completePodcastTranslationBatch(ctx, provider, translateSystem, builder, ids, out, 0); err != nil {
			return nil, err
		}
		reviewed += len(ids)
		report("translate", reviewed, len(todo))
	}
	missing := make([]int, 0)
	for _, idx := range pending {
		if strings.TrimSpace(out[idx]) == "" {
			missing = append(missing, idx)
		}
	}
	if len(missing) > 0 {
		if len(freeChannels) > 0 {
			freeClient := s.httpClientForTranslate(ctx, req.EntryID)
			for _, idx := range missing {
				if translated, _, freeErr := translateFreeTextGated(ctx, freeClient, freeChannels, req.Segments[idx], normalizePodcastTargetLang(req.TargetLang)); freeErr == nil && strings.TrimSpace(translated) != "" {
					out[idx] = strings.TrimSpace(translated)
				}
			}
		}
		for _, idx := range missing {
			if strings.TrimSpace(out[idx]) == "" {
				out[idx] = strings.TrimSpace(req.Segments[idx])
			}
		}
	}

	// 精翻：第二遍润色（保留事实/术语/数字/否定/推测，只修翻译腔与误译）。
	if mode == PodcastTranslationModePolished {
		polishSystem := buildPodcastPolishSystemPrompt(req.TargetLang, prep)
		polished := 0
		for start := 0; start < len(todo); {
			ids, end := nextPodcastTranslationBatch(todo, start, req.Segments)
			start = end
			draft := make([]string, len(ids))
			draftByID := make(map[int]string, len(ids))
			for i, idx := range ids {
				draft[i] = out[idx]
				draftByID[idx] = out[idx]
			}
			// 润色失败时保留第一遍译文，不让整次精翻白跑。
			builder := func(sub []int) string { return buildPodcastPolishPayload(req, sub, draftByID, prep) }
			if err := s.completePodcastTranslationBatch(ctx, provider, polishSystem, builder, ids, out, 0); err != nil {
				logger.Warn("podcast subtitle polish batch failed, keep draft", "module", "service", "action", "polish_podcast", "resource", "transcript", "result", "degraded", "entry_id", req.EntryID, "error", err)
				for i, idx := range ids {
					out[idx] = draft[i]
				}
			}
			polished += len(ids)
			report("polish", polished, len(todo))
		}
	}
	return &PodcastSubtitleTranslationResult{
		Segments: out,
		Provider: providerName,
		Model:    cfg.Model,
	}, nil
}

func (s *aiService) translatePodcastSegmentsFree(
	ctx context.Context,
	channels []string,
	req PodcastSubtitleTranslationRequest,
	ids []int,
	out []string,
	report func(step string, done, total int),
) (providerName string, usedChannel string, err error) {
	client := s.httpClientForTranslate(ctx, req.EntryID)
	target := normalizePodcastTargetLang(req.TargetLang)
	if req.Mode == PodcastTranslationModePolished {
		// 精翻不走免费通道（由调用方保证）；这里只服务 fast。
		return s.translatePodcastSegmentsFreeSingle(ctx, client, channels, req, ids, out, target, report)
	}
	if ai.HasFreeTranslateBatchChannel(channels) {
		return s.translatePodcastSegmentsFreeBatch(ctx, client, channels, req, ids, out, target, report)
	}
	return s.translatePodcastSegmentsFreeSingle(ctx, client, channels, req, ids, out, target, report)
}

type freeTranslationChunk struct {
	ids   []int
	texts []string
}

// translatePodcastSegmentsFreeBatch 把待译句按 25 句 / 3500 字分批，每批一次免费通道请求。
// 参考 SIP 的免费通道实现：大批量原生接口让千句字幕的请求数从上千次降到几十次。
func (s *aiService) translatePodcastSegmentsFreeBatch(
	ctx context.Context,
	client *http.Client,
	channels []string,
	req PodcastSubtitleTranslationRequest,
	ids []int,
	out []string,
	target string,
	report func(step string, done, total int),
) (string, string, error) {
	chunks := buildFreeTranslationChunks(ids, req.Segments)
	if len(chunks) == 0 {
		return "free", "", nil
	}
	type chunkResult struct {
		index      int
		ids        []int
		translated []string
		channel    string
		err        error
	}
	workCtx, cancelWork := context.WithCancel(ctx)
	defer cancelWork()
	// 固定 3 个 worker 消化批次；主协程边收结果边上报进度，
	// 不会等所有批次都启动完才开始回调（否则前端实时字幕会延迟到批次全部发完才出现）。
	jobs := make(chan int, len(chunks))
	for i := range chunks {
		jobs <- i
	}
	close(jobs)
	results := make(chan chunkResult, len(chunks))
	var wg sync.WaitGroup
	for worker := 0; worker < 3; worker++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for index := range jobs {
				if workCtx.Err() != nil {
					return
				}
				ck := chunks[index]
				translated, channel, chunkErr := translateFreeTranslationChunk(workCtx, client, channels, ck.texts, target)
				results <- chunkResult{index: index, ids: ck.ids, translated: translated, channel: channel, err: chunkErr}
			}
		}()
	}
	go func() {
		wg.Wait()
		close(results)
	}()

	done := 0
	firstUsed := ""
	var firstErr error
	for res := range results {
		if res.err != nil {
			if firstErr == nil {
				firstErr = res.err
				cancelWork()
			}
			continue
		}
		if firstErr != nil {
			continue
		}
		for i, id := range res.ids {
			if i < len(res.translated) {
				out[id] = strings.TrimSpace(res.translated[i])
			}
		}
		done += len(res.ids)
		if firstUsed == "" && res.channel != "" {
			firstUsed = res.channel
		}
		report("translate", done, len(ids))
	}
	if firstErr != nil {
		return "", "", firstErr
	}
	if firstUsed != "" {
		serviceName, _ := channelDisplayName(firstUsed)
		return serviceName, firstUsed, nil
	}
	return "free", "", nil
}

func buildFreeTranslationChunks(ids []int, segments []string) []freeTranslationChunk {
	const maxLines = 25
	const maxChars = 3500
	chunks := make([]freeTranslationChunk, 0, (len(ids)+maxLines-1)/maxLines)
	var current freeTranslationChunk
	chars := 0
	flush := func() {
		if len(current.ids) > 0 {
			chunks = append(chunks, current)
			current = freeTranslationChunk{}
			chars = 0
		}
	}
	for _, id := range ids {
		text := strings.TrimSpace(segments[id])
		lineChars := len([]rune(text))
		if len(current.ids) > 0 && (len(current.ids) >= maxLines || chars+lineChars > maxChars) {
			flush()
		}
		current.ids = append(current.ids, id)
		current.texts = append(current.texts, text)
		chars += lineChars
	}
	flush()
	return chunks
}

func translateFreeTranslationChunk(
	ctx context.Context,
	client *http.Client,
	channels []string,
	texts []string,
	target string,
) ([]string, string, error) {
	var lastErr error
	for attempt := 0; attempt < 2; attempt++ {
		translated, channel, err := translateFreeTextsGated(ctx, client, channels, texts, target)
		if err == nil && len(translated) == len(texts) {
			ok := true
			for _, item := range translated {
				if strings.TrimSpace(item) == "" {
					ok = false
					break
				}
			}
			if ok {
				return translated, channel, nil
			}
			err = fmt.Errorf("empty translation result")
		}
		lastErr = err
		if ctx.Err() != nil {
			return nil, "", ctx.Err()
		}
	}
	// 整批失败时退回逐句单请求，尽量保住这一批；仍失败才让任务失败（已译部分会留在任务进度里）。
	out := make([]string, len(texts))
	used := ""
	for i, text := range texts {
		var itemErr error
		for attempt := 0; attempt < 2; attempt++ {
			value, channel, err := translateFreeTextGated(ctx, client, channels, text, target)
			if err == nil && strings.TrimSpace(value) != "" {
				out[i] = strings.TrimSpace(value)
				if used == "" {
					used = channel
				}
				itemErr = nil
				break
			}
			if err == nil {
				err = fmt.Errorf("empty translation result")
			}
			itemErr = err
			if ctx.Err() != nil {
				return nil, "", ctx.Err()
			}
		}
		if itemErr != nil {
			return nil, "", fmt.Errorf("free translate fallback failed: %w (batch error: %v)", itemErr, lastErr)
		}
	}
	return out, used, nil
}

// translatePodcastSegmentsFreeSingle 是仅有不支持批量的通道（如有道）时的逐句兜底。
func (s *aiService) translatePodcastSegmentsFreeSingle(
	ctx context.Context,
	client *http.Client,
	channels []string,
	req PodcastSubtitleTranslationRequest,
	ids []int,
	out []string,
	target string,
	report func(step string, done, total int),
) (string, string, error) {
	firstUsed := ""
	for n, idx := range ids {
		if ctx.Err() != nil {
			return "", "", ctx.Err()
		}
		text := strings.TrimSpace(req.Segments[idx])
		var (
			translated string
			channel    string
			lastErr    error
		)
		for attempt := 0; attempt < 2; attempt++ {
			translated, channel, lastErr = translateFreeTextGated(ctx, client, channels, text, target)
			if lastErr == nil && strings.TrimSpace(translated) != "" {
				break
			}
		}
		if lastErr != nil || strings.TrimSpace(translated) == "" {
			if lastErr == nil {
				lastErr = fmt.Errorf("empty translation result")
			}
			return "", "", lastErr
		}
		out[idx] = strings.TrimSpace(translated)
		if firstUsed == "" {
			firstUsed = channel
		}
		report("translate", n+1, len(ids))
	}
	if firstUsed != "" {
		serviceName, _ := channelDisplayName(firstUsed)
		return serviceName, firstUsed, nil
	}
	return "free", "", nil
}

func (s *aiService) preparePodcastTranslationContext(ctx context.Context, provider ai.Provider, req PodcastSubtitleTranslationRequest) *podcastTranslationContext {
	var b strings.Builder
	fmt.Fprintf(&b, "节目标题：%s\n节目名：%s\n", strings.TrimSpace(req.Title), strings.TrimSpace(req.Show))
	if desc := strings.TrimSpace(req.Description); desc != "" {
		runes := []rune(desc)
		if len(runes) > 1800 {
			runes = runes[:1800]
		}
		fmt.Fprintf(&b, "节目简介：%s\n", string(runes))
	}
	fmt.Fprintf(&b, "字幕语言：%s\n目标语言：%s\n字幕开头：\n", req.SourceLanguage, targetLanguageName(req.TargetLang))
	limit := 0
	for _, text := range req.Segments {
		trimmed := strings.TrimSpace(text)
		if trimmed == "" {
			continue
		}
		b.WriteString(trimmed)
		b.WriteByte('\n')
		limit += len([]rune(trimmed))
		if limit > 2200 {
			break
		}
	}
	system := "你是播客字幕翻译的语境准备助手。根据节目标题、节目名、简介和字幕开头，提炼：\n" +
		"1. 1-2 句内容概要（summary）；\n" +
		"2. 说话人姓名及目标语言译名（speakers，original / translated）；\n" +
		"3. 反复出现的专有名词、产品名、人名、术语及推荐译法（glossary，source / target）。\n" +
		"只输出严格 JSON：{\"summary\":\"\",\"speakers\":[{\"original\":\"\",\"translated\":\"\"}],\"glossary\":[{\"source\":\"\",\"target\":\"\"}]}，不要 markdown 代码块或解释。"
	answer, err := s.completeSubtitlePrompt(ctx, provider, system, b.String())
	if err != nil {
		return nil
	}
	var prep podcastTranslationContext
	if err := json.Unmarshal([]byte(extractPodcastJSONObject(answer)), &prep); err != nil {
		return nil
	}
	return &prep
}

func (s *aiService) completeSubtitlePrompt(ctx context.Context, provider ai.Provider, system, user string) (string, error) {
	if s.rateLimiter != nil {
		if err := s.rateLimiter.Wait(ctx); err != nil {
			return "", err
		}
	}
	return provider.Complete(ctx, system, user)
}

func (s *aiService) completePodcastTranslationBatch(
	ctx context.Context,
	provider ai.Provider,
	systemPrompt string,
	buildPayload func(ids []int) string,
	ids []int,
	out []string,
	depth int,
) error {
	answer, err := s.completeSubtitlePrompt(ctx, provider, systemPrompt, buildPayload(ids))
	if err != nil {
		return err
	}
	parsed := parsePodcastTranslatedSegments(answer, ids)
	missing := make([]int, 0)
	for _, id := range ids {
		text, ok := parsed[id]
		if !ok || strings.TrimSpace(text) == "" {
			missing = append(missing, id)
			continue
		}
		if id >= 0 && id < len(out) {
			out[id] = strings.TrimSpace(text)
		}
	}
	if len(missing) == 0 || depth >= 2 {
		return nil
	}
	// 模型漏句时把这批对半拆开重试（和 SIP 的处理一致），避免整批重来。
	if len(ids) <= 1 {
		// 单句仍漏：再试一次同一句，仍空则保留原文由调用方兜底。
		answer2, err2 := s.completeSubtitlePrompt(ctx, provider, systemPrompt, buildPayload(missing))
		if err2 == nil {
			if parsed2 := parsePodcastTranslatedSegments(answer2, missing); len(parsed2) > 0 {
				for id, text := range parsed2 {
					if strings.TrimSpace(text) != "" && id < len(out) {
						out[id] = strings.TrimSpace(text)
					}
				}
			}
		}
		return nil
	}
	// 只重放缺失的连续区间，递归拆分。
	start := 0
	for start < len(missing) {
		end := start + 1
		for end < len(missing) && missing[end] == missing[end-1]+1 {
			end++
		}
		chunk := missing[start:end]
		if len(chunk) == len(ids) {
			mid := len(chunk) / 2
			if err := s.completePodcastTranslationBatch(ctx, provider, systemPrompt, buildPayload, chunk[:mid], out, depth+1); err != nil {
				return err
			}
			if err := s.completePodcastTranslationBatch(ctx, provider, systemPrompt, buildPayload, chunk[mid:], out, depth+1); err != nil {
				return err
			}
		} else if err := s.completePodcastTranslationBatch(ctx, provider, systemPrompt, buildPayload, chunk, out, depth+1); err != nil {
			return err
		}
		start = end
	}
	return nil
}

func nextPodcastTranslationBatch(ids []int, start int, segments []string) ([]int, int) {
	const maxLines = 24
	const maxChars = 2400
	end := start
	chars := 0
	for end < len(ids) {
		idx := ids[end]
		lineChars := len([]rune(segments[idx]))
		contiguous := end == start || idx == ids[end-1]+1
		if end > start && (!contiguous || end-start >= maxLines || chars+lineChars > maxChars) {
			break
		}
		chars += lineChars
		end++
	}
	if end == start {
		end++
	}
	return ids[start:end], end
}

func buildPodcastTranslateSystemPrompt(targetLang string, prep *podcastTranslationContext, contextual bool) string {
	var b strings.Builder
	fmt.Fprintf(&b, "你是专业播客字幕译者，把字幕逐句翻译成%s。\n", targetLanguageName(targetLang))
	b.WriteString("必须遵守：\n")
	b.WriteString("1. 输入是带 id 的逐句字幕；逐条对应输出，不能合并、拆分、遗漏或调换顺序。\n")
	b.WriteString("2. 保留事实、数字、人名、产品名、否定与推测语气；不添加原文没有的解释。\n")
	b.WriteString("3. 使用口语化、自然的译文，去掉口头禅和语气词，但不要改写成书面文章。\n")
	b.WriteString("4. 已经是目标语言的句子原样返回；纯音乐、掌声、噪音标记可返回空字符串。\n")
	b.WriteString("5. 结合上下文理解指代，但只输出当前 id 对应句子的译文。\n")
	if contextual && prep != nil {
		writePodcastPrepContext(&b, prep)
	}
	b.WriteString("只输出严格 JSON：{\"segments\":[{\"id\":0,\"text\":\"...\"}]}，不要 markdown 代码块或任何解释。")
	return b.String()
}

func buildPodcastPolishSystemPrompt(targetLang string, prep *podcastTranslationContext) string {
	var b strings.Builder
	fmt.Fprintf(&b, "你是播客字幕译文的润色审校。输入是原字幕与第一遍%s译文，请逐句润色译文。\n", targetLanguageName(targetLang))
	b.WriteString("必须遵守：\n")
	b.WriteString("1. 逐条对应 id 输出，不能合并、拆分、遗漏或调换顺序。\n")
	b.WriteString("2. 一字不漏地保留事实、数字、人名、否定、条件、推测语气；不新增或删减信息。\n")
	b.WriteString("3. 修正误译、生硬直译和翻译腔，让译文像母语者自然说出的话，同时保持术语一致。\n")
	b.WriteString("4. 若某句译文已经自然准确，原样返回即可。\n")
	b.WriteString("5. 纯音乐、掌声、噪音或空字符串保持为空；不要输出原文。\n")
	if prep != nil {
		writePodcastPrepContext(&b, prep)
	}
	b.WriteString("只输出严格 JSON：{\"segments\":[{\"id\":0,\"text\":\"...\"}]}，不要 markdown 代码块或任何解释。")
	return b.String()
}

func writePodcastPrepContext(b *strings.Builder, prep *podcastTranslationContext) {
	if prep == nil {
		return
	}
	if strings.TrimSpace(prep.Summary) != "" {
		fmt.Fprintf(b, "\n内容概要：%s\n", strings.TrimSpace(prep.Summary))
	}
	if len(prep.Speakers) > 0 {
		b.WriteString("说话人：")
		for i, sp := range prep.Speakers {
			if i > 0 {
				b.WriteString("；")
			}
			if strings.TrimSpace(sp.Translated) != "" {
				fmt.Fprintf(b, "%s → %s", strings.TrimSpace(sp.Original), strings.TrimSpace(sp.Translated))
			} else {
				b.WriteString(strings.TrimSpace(sp.Original))
			}
		}
		b.WriteByte('\n')
	}
	if len(prep.Glossary) > 0 {
		b.WriteString("术语表：")
		limit := 40
		for i, term := range prep.Glossary {
			if i >= limit {
				break
			}
			if strings.TrimSpace(term.Source) == "" || strings.TrimSpace(term.Target) == "" {
				continue
			}
			if i > 0 {
				b.WriteString("；")
			}
			fmt.Fprintf(b, "%s → %s", strings.TrimSpace(term.Source), strings.TrimSpace(term.Target))
		}
		b.WriteByte('\n')
	}
}

func buildPodcastTranslatePayload(req PodcastSubtitleTranslationRequest, ids []int, prep *podcastTranslationContext) string {
	items := make([]map[string]any, 0, len(ids))
	for _, idx := range ids {
		items = append(items, map[string]any{"id": idx, "text": strings.TrimSpace(req.Segments[idx])})
	}
	payload := map[string]any{
		"title":         req.Title,
		"show":          req.Show,
		"sourceLang":    req.SourceLanguage,
		"targetLang":    req.TargetLang,
		"segments":      items,
		"contextBefore": podcastContextLines(req.Segments, ids[0], -3, 0),
		"contextAfter":  podcastContextLines(req.Segments, ids[len(ids)-1], 1, 3),
	}
	if prep != nil && strings.TrimSpace(prep.Summary) != "" {
		payload["summary"] = prep.Summary
	}
	raw, _ := json.Marshal(payload)
	return string(raw)
}

func buildPodcastPolishPayload(req PodcastSubtitleTranslationRequest, ids []int, draftByID map[int]string, prep *podcastTranslationContext) string {
	items := make([]map[string]any, 0, len(ids))
	for _, idx := range ids {
		items = append(items, map[string]any{
			"id":       idx,
			"original": strings.TrimSpace(req.Segments[idx]),
			"draft":    strings.TrimSpace(draftByID[idx]),
		})
	}
	payload := map[string]any{
		"title":      req.Title,
		"show":       req.Show,
		"targetLang": req.TargetLang,
		"segments":   items,
	}
	if prep != nil && strings.TrimSpace(prep.Summary) != "" {
		payload["summary"] = prep.Summary
	}
	raw, _ := json.Marshal(payload)
	return string(raw)
}

func podcastContextLines(segments []string, anchor, from, to int) []string {
	lines := make([]string, 0, to-from)
	for offset := from; offset < to; offset++ {
		idx := anchor + offset
		if idx < 0 || idx >= len(segments) {
			continue
		}
		if text := strings.TrimSpace(segments[idx]); text != "" {
			lines = append(lines, text)
		}
	}
	return lines
}

var podcastTranslatedPairRe = regexp.MustCompile(`\{\s*"id"\s*:\s*(\d+)\s*,\s*"text"\s*:\s*("(?:[^"\\]|\\.)*")\s*\}`)

func parsePodcastTranslatedSegments(answer string, ids []int) map[int]string {
	want := make(map[int]bool, len(ids))
	for _, id := range ids {
		want[id] = true
	}
	out := make(map[int]string, len(ids))
	raw := extractPodcastJSONObject(answer)
	var envelope struct {
		Segments []struct {
			ID   *int   `json:"id"`
			Text string `json:"text"`
		} `json:"segments"`
		T []struct {
			ID   *int   `json:"id"`
			Text string `json:"text"`
		} `json:"t"`
	}
	if err := json.Unmarshal([]byte(raw), &envelope); err == nil {
		add := func(items []struct {
			ID   *int   `json:"id"`
			Text string `json:"text"`
		}) {
			for _, item := range items {
				if item.ID == nil || !want[*item.ID] {
					continue
				}
				if _, exists := out[*item.ID]; !exists {
					out[*item.ID] = strings.TrimSpace(item.Text)
				}
			}
		}
		add(envelope.Segments)
		add(envelope.T)
	}
	if len(out) < len(want) {
		for _, cap := range podcastTranslatedPairRe.FindAllStringSubmatch(answer, -1) {
			var id int
			if _, err := fmt.Sscanf(cap[1], "%d", &id); err != nil || !want[id] {
				continue
			}
			var text string
			if err := json.Unmarshal([]byte(cap[2]), &text); err != nil {
				continue
			}
			if _, exists := out[id]; !exists {
				out[id] = strings.TrimSpace(text)
			}
		}
	}
	return out
}

func extractPodcastJSONObject(answer string) string {
	text := strings.TrimSpace(answer)
	text = strings.TrimPrefix(text, "```json")
	text = strings.TrimPrefix(text, "```")
	text = strings.TrimSuffix(text, "```")
	text = strings.TrimSpace(text)
	start := strings.Index(text, "{")
	end := strings.LastIndex(text, "}")
	if start < 0 || end < start {
		return text
	}
	return text[start : end+1]
}

func normalizePodcastTargetLang(raw string) string {
	lang := strings.TrimSpace(strings.ToLower(strings.ReplaceAll(raw, "_", "-")))
	if lang == "" {
		return "zh-CN"
	}
	return lang
}

func targetLanguageName(raw string) string {
	lang := normalizePodcastTargetLang(raw)
	switch {
	case strings.HasPrefix(lang, "zh-tw") || strings.HasPrefix(lang, "zh-hk") || strings.HasPrefix(lang, "zh-hant"):
		return "繁体中文"
	case strings.HasPrefix(lang, "zh"):
		return "简体中文"
	case strings.HasPrefix(lang, "en"):
		return "English"
	case strings.HasPrefix(lang, "ja"):
		return "日本語"
	case strings.HasPrefix(lang, "ko"):
		return "한국어"
	case strings.HasPrefix(lang, "es"):
		return "Español"
	case strings.HasPrefix(lang, "fr"):
		return "Français"
	case strings.HasPrefix(lang, "de"):
		return "Deutsch"
	default:
		return raw
	}
}

// subtitleAlreadyInTargetLanguage 用粗粒度字符占比判断句子是否已经是目标语言，
// 避免中文播客翻中文时把整份字幕丢给翻译接口。
func subtitleAlreadyInTargetLanguage(text, targetLang string) bool {
	lang := normalizePodcastTargetLang(targetLang)
	var target, other int
	for _, r := range text {
		switch {
		case unicode.Is(unicode.Han, r):
			if strings.HasPrefix(lang, "zh") || strings.HasPrefix(lang, "ja") {
				target++
			} else {
				other++
			}
		case unicode.Is(unicode.Hangul, r):
			if strings.HasPrefix(lang, "ko") {
				target++
			} else {
				other++
			}
		case unicode.Is(unicode.Latin, r):
			if strings.HasPrefix(lang, "en") || strings.HasPrefix(lang, "es") || strings.HasPrefix(lang, "fr") || strings.HasPrefix(lang, "de") {
				target++
			} else {
				other++
			}
		case unicode.IsLetter(r):
			other++
		}
	}
	if strings.HasPrefix(lang, "zh") || strings.HasPrefix(lang, "ja") || strings.HasPrefix(lang, "ko") {
		return target >= 2 && target >= other*2
	}
	return target >= 4 && target >= other*2
}
