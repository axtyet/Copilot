package ai

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"net/http"
	"net/url"
	"strings"
	"time"
	"unicode/utf8"
)

// errFreeBatchUnsupported 表示该免费通道没有批量接口；批处理调度器会直接跳到下一个通道，
// 不算通道失败，也不触发冷却。
var errFreeBatchUnsupported = errors.New("free translate channel does not support batch")

const (
	// bilibili 批量条目的原生上限对齐 SIP：10 条 / 700 字，单批内部再分组。
	bilibiliBatchMaxLines = 10
	bilibiliBatchMaxChars = 700
)

// SupportsFreeTranslateBatch 判断通道是否实现了批量翻译。
// 只有有道没有批量接口，配置里只剩有道时上层会退回逐句路径。
func SupportsFreeTranslateBatch(channel string) bool {
	switch channel {
	case FreeChannelGoogle, FreeChannelMicrosoft, FreeChannelBilibili:
		return true
	default:
		return false
	}
}

// HasFreeTranslateBatchChannel 判断给定通道列表里是否有支持批量的通道。
func HasFreeTranslateBatchChannel(channels []string) bool {
	for _, channel := range normalizeChannelsForBatch(channels) {
		if IsPluginTranslateChannel(channel) || SupportsFreeTranslateBatch(channel) {
			return true
		}
	}
	return false
}

// normalizeChannelsForBatch 批量路径的通道归一：插件翻译通道走插件批量接口（一次收多段）。
func normalizeChannelsForBatch(channels []string) []string {
	return NormalizeTranslateChannels(channels)
}

// TranslateFreeTextsChannelsWithChannel 批量版免费翻译：按通道顺序尝试，一次请求翻译多句，
// 返回与入参同长度的译文和实际命中的通道。空文本保持为空，不发送请求。
func TranslateFreeTextsChannelsWithChannel(
	ctx context.Context,
	client *http.Client,
	channels []string,
	texts []string,
	targetLang string,
) ([]string, string, error) {
	if len(texts) == 0 {
		return []string{}, "", nil
	}
	if client == nil {
		client = http.DefaultClient
	}
	normalized := NormalizeFreeTranslateChannels(channels)
	if len(normalized) == 0 {
		return nil, "", fmt.Errorf("no free translate channel configured")
	}

	out := make([]string, len(texts))
	nonEmpty := make([]string, 0, len(texts))
	positions := make([]int, 0, len(texts))
	for i, text := range texts {
		trimmed := strings.TrimSpace(text)
		if trimmed == "" {
			continue
		}
		nonEmpty = append(nonEmpty, trimmed)
		positions = append(positions, i)
	}
	if len(nonEmpty) == 0 {
		return out, "", nil
	}
	translated, channel, err := defaultFreeScheduler.translateBatch(ctx, client, normalized, nonEmpty, targetLang)
	if err != nil {
		return nil, "", err
	}
	if len(translated) != len(nonEmpty) {
		return nil, "", fmt.Errorf("free translate batch returned %d results for %d inputs", len(translated), len(nonEmpty))
	}
	for i, pos := range positions {
		out[pos] = strings.TrimSpace(translated[i])
	}
	return out, channel, nil
}

func translateBatchViaChannel(ctx context.Context, client *http.Client, channel string, texts []string, targetLang string) ([]string, error) {
	switch channel {
	case FreeChannelGoogle:
		return translateViaGoogleBatch(ctx, client, texts, targetLang)
	case FreeChannelMicrosoft:
		return translateViaMicrosoftBatch(ctx, client, texts, targetLang)
	case FreeChannelBilibili:
		return translateViaBilibiliBatch(ctx, client, texts, targetLang)
	case FreeChannelYoudao:
		return nil, errFreeBatchUnsupported
	default:
		return nil, fmt.Errorf("unknown free translate channel: %s", channel)
	}
}

// translateViaMicrosoftBatch 用 JSON 字符串数组一次翻译一批；edge 端点原生支持数组并保持顺序。
func translateViaMicrosoftBatch(ctx context.Context, client *http.Client, texts []string, targetLang string) ([]string, error) {
	if len(texts) == 1 {
		one, err := translateViaMicrosoft(ctx, client, texts[0], targetLang)
		if err != nil {
			return nil, err
		}
		return []string{one}, nil
	}
	endpoint := microsoftTranslateEndpoint + "?from=&to=" +
		url.QueryEscape(normalizeLangForMicrosoft(targetLang)) + "&isEnterpriseClient=false"

	escaped := make([]string, len(texts))
	for i, text := range texts {
		escaped[i] = html.EscapeString(text)
	}
	body, err := json.Marshal(escaped)
	if err != nil {
		return nil, fmt.Errorf("microsoft translate encode: %w", err)
	}
	respBody, err := httpPostJSON(ctx, client, endpoint, map[string]string{
		"Accept":     "application/json",
		"User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
	}, body)
	if err != nil {
		return nil, err
	}
	var payload []struct {
		Translations []struct {
			Text string `json:"text"`
		} `json:"translations"`
	}
	if err := json.Unmarshal(respBody, &payload); err != nil {
		return nil, fmt.Errorf("microsoft translate decode: %w", err)
	}
	if len(payload) != len(texts) {
		return nil, fmt.Errorf("microsoft translate: got %d results for %d inputs", len(payload), len(texts))
	}
	out := make([]string, len(texts))
	for i, item := range payload {
		if len(item.Translations) == 0 {
			return nil, fmt.Errorf("microsoft translate: empty translation at index %d", i)
		}
		translated := strings.TrimSpace(html.UnescapeString(item.Translations[0].Text))
		if translated == "" {
			return nil, fmt.Errorf("microsoft translate: empty translation at index %d", i)
		}
		out[i] = translated
	}
	return out, nil
}

// translateViaGoogleBatch 用 [i] 行锚点把一批句子拼成一次 gtx 请求，再按锚点还原。
// 解析失败时回退逐句请求，保证一批里不会因为模型/端点改写锚点而整批丢失。
func translateViaGoogleBatch(ctx context.Context, client *http.Client, texts []string, targetLang string) ([]string, error) {
	if len(texts) == 1 {
		one, err := translateViaGoogle(ctx, client, texts[0], targetLang)
		if err != nil {
			return nil, err
		}
		return []string{one}, nil
	}
	lines := make([]string, len(texts))
	for i, text := range texts {
		lines[i] = fmt.Sprintf("[%d] %s", i, strings.Join(strings.Fields(text), " "))
	}
	joined := strings.Join(lines, "\n")
	translated, err := translateViaGoogle(ctx, client, joined, targetLang)
	if err == nil {
		if parsed, ok := parseAnchoredTranslations(translated, len(texts)); ok {
			return parsed, nil
		}
		// 有些返回会保留换行但没有被完整锚点包裹；按行数对齐时也可用。
		rawLines := strings.Split(translated, "\n")
		if len(rawLines) == len(texts) {
			parts := make([]string, len(texts))
			ok := true
			for i, line := range rawLines {
				trimmed := strings.TrimSpace(line)
				if _, end, found := parseAnchoredMarker(trimmed, 0); found {
					trimmed = strings.TrimSpace(trimmed[end:])
				}
				if trimmed == "" {
					ok = false
					break
				}
				parts[i] = trimmed
			}
			if ok {
				return parts, nil
			}
		}
	}
	// 批量请求失败或锚点解析失败：逐句回退（最多 4 路并发，控制在单次尝试预算内）。
	out := make([]string, len(texts))
	type result struct {
		index int
		text  string
		err   error
	}
	sem := make(chan struct{}, 4)
	results := make(chan result, len(texts))
	for i, text := range texts {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		sem <- struct{}{}
		go func(index int, input string) {
			defer func() { <-sem }()
			value, singleErr := translateViaGoogle(ctx, client, input, targetLang)
			results <- result{index: index, text: value, err: singleErr}
		}(i, text)
	}
	var firstErr error
	for range texts {
		res := <-results
		if res.err != nil {
			if firstErr == nil {
				firstErr = res.err
			}
			continue
		}
		out[res.index] = res.text
	}
	if firstErr != nil {
		return nil, firstErr
	}
	return out, nil
}

// parseAnchoredMarker 解析位于 s[i:] 开头的 [n] 或 【n】 锚点，返回编号和结束字节位置。
func parseAnchoredMarker(s string, i int) (int, int, bool) {
	if i < 0 || i >= len(s) {
		return 0, 0, false
	}
	j := i
	fullWidth := false
	if strings.HasPrefix(s[j:], "[") {
		j++
	} else if strings.HasPrefix(s[j:], "【") {
		j += len("【")
		fullWidth = true
	} else {
		return 0, 0, false
	}
	for j < len(s) && s[j] == ' ' {
		j++
	}
	digitStart := j
	for j < len(s) && s[j] >= '0' && s[j] <= '9' {
		j++
	}
	if j == digitStart {
		return 0, 0, false
	}
	index := 0
	for k := digitStart; k < j; k++ {
		index = index*10 + int(s[k]-'0')
	}
	for j < len(s) && s[j] == ' ' {
		j++
	}
	if !fullWidth {
		if j >= len(s) || s[j] != ']' {
			return 0, 0, false
		}
		return index, j + 1, true
	}
	if !strings.HasPrefix(s[j:], "】") {
		return 0, 0, false
	}
	return index, j + len("】"), true
}

// parseAnchoredTranslations 从 "[0] 译文一\n[1] 译文二" 中按顺序还原每句译文；
// 兼容翻译器把换行合并、括号换成全角的情况。
func parseAnchoredTranslations(text string, count int) ([]string, bool) {
	if count <= 1 {
		return nil, false
	}
	type hit struct {
		start      int
		contentBeg int
	}
	hits := make([]hit, 0, count)
	expected := 0
	for i := 0; i < len(text) && expected < count; {
		if idx, end, ok := parseAnchoredMarker(text, i); ok && idx == expected {
			hits = append(hits, hit{start: i, contentBeg: end})
			expected++
			i = end
			continue
		}
		_, size := utf8.DecodeRuneInString(text[i:])
		if size <= 0 {
			size = 1
		}
		i += size
	}
	if len(hits) != count {
		return nil, false
	}
	out := make([]string, count)
	for k := 0; k < count; k++ {
		end := len(text)
		if k+1 < count {
			end = hits[k+1].start
		}
		piece := text[hits[k].contentBeg:end]
		lines := strings.Split(piece, "\n")
		parts := make([]string, 0, len(lines))
		for _, line := range lines {
			if trimmed := strings.TrimSpace(line); trimmed != "" {
				parts = append(parts, trimmed)
			}
		}
		joined := strings.TrimSpace(strings.Join(parts, " "))
		if joined == "" {
			return nil, false
		}
		out[k] = joined
	}
	return out, true
}

// translateViaBilibiliBatch 把一批句子打包成 JSON 数组让 Index-Translate 逐项翻译，
// 每批按原生上限 10 条 / 700 字再分组；失败时解析受限，错位整组报错交给调度器回退。
func translateViaBilibiliBatch(ctx context.Context, client *http.Client, texts []string, targetLang string) ([]string, error) {
	groups := splitTextsByBudget(texts, bilibiliBatchMaxLines, bilibiliBatchMaxChars)
	out := make([]string, 0, len(texts))
	for _, group := range groups {
		if len(group) == 1 {
			one, err := translateViaBilibili(ctx, client, group[0], targetLang)
			if err != nil {
				return nil, err
			}
			out = append(out, one)
			continue
		}
		values, err := translateViaBilibiliGroup(ctx, client, group, targetLang)
		if err != nil {
			return nil, err
		}
		out = append(out, values...)
	}
	if len(out) != len(texts) {
		return nil, fmt.Errorf("bilibili translate: got %d results for %d inputs", len(out), len(texts))
	}
	return out, nil
}

func splitTextsByBudget(texts []string, maxLines, maxChars int) [][]string {
	groups := make([][]string, 0, 1)
	current := make([]string, 0, maxLines)
	chars := 0
	flush := func() {
		if len(current) > 0 {
			groups = append(groups, current)
			current = make([]string, 0, maxLines)
			chars = 0
		}
	}
	for _, text := range texts {
		lineChars := utf8.RuneCountInString(text)
		if len(current) > 0 && (len(current) >= maxLines || chars+lineChars > maxChars) {
			flush()
		}
		current = append(current, text)
		chars += lineChars
	}
	flush()
	return groups
}

func translateViaBilibiliGroup(ctx context.Context, client *http.Client, texts []string, targetLang string) ([]string, error) {
	target := langDisplayName(targetLang)
	systemPrompt := fmt.Sprintf(
		"你是资深科技与人文双语编辑，请将输入数组中的每一条文本翻译为自然、准确、简洁的%s：\n"+
			"1. 保留行业公认或无通译的公司名、产品名、专有名词及缩写（如 LLMs、AI、a16z 等），严禁将 LLMs 误译为法学硕士；\n"+
			"2. 不要加多余引号或解释，严格保持输入数组逐项 1:1 对应，不得合并或遗漏；\n"+
			"3. 仅返回合法 JSON 对象：{\"translations\": [\"译文1\", \"译文2\", ...]}，长度与输入完全一致。",
		target,
	)
	type item struct {
		Index int    `json:"i"`
		Text  string `json:"text"`
	}
	payload := make([]item, len(texts))
	for i, text := range texts {
		payload[i] = item{Index: i, Text: text}
	}
	userPrompt, err := json.Marshal(payload)
	if err != nil {
		return nil, fmt.Errorf("bilibili batch encode: %w", err)
	}
	raw, err := bilibiliChat(ctx, client, []map[string]string{
		{"role": "system", "content": systemPrompt},
		{"role": "user", "content": string(userPrompt)},
	})
	if err != nil {
		return nil, err
	}
	if parsed, ok := parseBilibiliTranslationsJSON(raw, len(texts)); ok {
		return parsed, nil
	}
	if parsed, ok := parseNumberedTranslations(raw, len(texts)); ok {
		return parsed, nil
	}
	return nil, fmt.Errorf("bilibili translate: batch JSON mismatch")
}

// bilibiliChat 统一处理 chat completions 请求与完整性校验（think 残留 / length 截断都视为失败）。
func bilibiliChat(ctx context.Context, client *http.Client, messages []map[string]string) (string, error) {
	reqBody, err := json.Marshal(map[string]any{
		"model":       "Index-Translate-35B-A3B",
		"messages":    messages,
		"temperature": 0,
		"max_tokens":  4096,
		"stream":      false,
		"chat_template_kwargs": map[string]any{
			"enable_thinking": false,
		},
	})
	if err != nil {
		return "", fmt.Errorf("bilibili translate encode: %w", err)
	}
	respBody, err := httpPostJSON(ctx, client, bilibiliTranslateEndpoint, map[string]string{
		"Accept":     "application/json",
		"User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
	}, reqBody)
	if err != nil {
		return "", err
	}
	var payload struct {
		Choices []struct {
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
			FinishReason string `json:"finish_reason"`
		} `json:"choices"`
	}
	if err := json.Unmarshal(respBody, &payload); err != nil {
		return "", fmt.Errorf("bilibili translate decode: %w", err)
	}
	if len(payload.Choices) == 0 {
		return "", fmt.Errorf("bilibili translate: empty response")
	}
	cleaned := thinkBlockRe.ReplaceAllString(payload.Choices[0].Message.Content, "")
	lowerCleaned := strings.ToLower(cleaned)
	if payload.Choices[0].FinishReason == "length" ||
		strings.Contains(lowerCleaned, "<think") || strings.Contains(lowerCleaned, "</think") {
		return "", fmt.Errorf("bilibili translate: 翻译结果不完整")
	}
	translated := strings.TrimSpace(cleaned)
	if translated == "" {
		return "", fmt.Errorf("bilibili translate: empty translation")
	}
	return translated, nil
}

func parseBilibiliTranslationsJSON(raw string, expected int) ([]string, bool) {
	trimmed := strings.TrimSpace(raw)
	if strings.HasPrefix(trimmed, "```") {
		body := strings.TrimPrefix(trimmed, "```")
		body = strings.TrimPrefix(body, "json")
		body = strings.TrimPrefix(body, "JSON")
		body = strings.TrimSuffix(strings.TrimSpace(body), "```")
		trimmed = strings.TrimSpace(body)
	}
	start := strings.Index(trimmed, "{")
	end := strings.LastIndex(trimmed, "}")
	if start < 0 || end <= start {
		return nil, false
	}
	var payload struct {
		Translations []string `json:"translations"`
	}
	if err := json.Unmarshal([]byte(trimmed[start:end+1]), &payload); err != nil {
		return nil, false
	}
	if len(payload.Translations) != expected {
		return nil, false
	}
	out := make([]string, expected)
	for i, text := range payload.Translations {
		trimmedText := strings.TrimSpace(text)
		if trimmedText == "" {
			return nil, false
		}
		out[i] = trimmedText
	}
	return out, true
}

func parseNumberedTranslations(raw string, expected int) ([]string, bool) {
	out := make([]string, 0, expected)
	for _, line := range strings.Split(raw, "\n") {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" {
			continue
		}
		index, end, ok := parseAnchoredMarker(trimmed, 0)
		if !ok || index != len(out) {
			return nil, false
		}
		text := strings.TrimSpace(trimmed[end:])
		if text == "" {
			return nil, false
		}
		out = append(out, text)
	}
	if len(out) != expected {
		return nil, false
	}
	return out, true
}

// translateBatch 批量版调度编排：尊重用户通道顺序、单通道并发/限速/冷却、总预算；
// 因最小间隔/并发被暂时挡住的通道会在短暂等待后重试几轮，避免并发工作线程互相挤掉。
func (s *freeChannelScheduler) translateBatch(
	ctx context.Context,
	client *http.Client,
	channels []string,
	texts []string,
	targetLang string,
) ([]string, string, error) {
	if client == nil {
		client = http.DefaultClient
	}
	chs := NormalizeFreeTranslateChannels(channels)
	if len(chs) == 0 {
		return nil, "", fmt.Errorf("no free translate channel configured")
	}

	var deadline time.Time
	if freeChannelTotalBudget > 0 {
		deadline = s.now().Add(freeChannelTotalBudget)
	}
	budgetLeft := func() (time.Duration, bool) {
		if deadline.IsZero() {
			return 0, true
		}
		rem := deadline.Sub(s.now())
		return rem, rem > 0
	}

	lastErr := make(map[string]error, len(chs))
	skipReason := make(map[string]string, len(chs))
	pending := append([]string(nil), chs...)
	budgetExhausted := false

	// 优先通道只是被短时限速/并发占满时，先等它几百毫秒，不要立刻掉到更慢的备选通道；
	// 只有通道真正处于失败冷却、报错或不支持批量时才顺延到下一个通道。
	const maxRounds = 30

	for round := 0; round < maxRounds && len(pending) > 0 && !budgetExhausted; round++ {
		nextPending := make([]string, 0, len(pending))
		for i, channel := range pending {
			if err := ctx.Err(); err != nil {
				return nil, "", err
			}
			rem, ok := budgetLeft()
			if !ok {
				budgetExhausted = true
				skipReason[channel] = "skipped (budget)"
				break
			}
			if s.coolingDown(channel, s.now()) {
				skipReason[channel] = "skipped (cooldown)"
				continue
			}
			if !s.tryReserve(channel, s.now()) {
				skipReason[channel] = "skipped (rate limited)"
				// 保留当前优先通道及其后的所有通道，下一轮仍从优先通道开始。
				nextPending = append(nextPending, pending[i:]...)
				break
			}
			attemptTimeout := freeChannelAttemptTimeout
			if channel == FreeChannelBilibili {
				// Index-Translate 小模型批量首包可能超过 8s，给到 14s；仍受总预算约束。
				attemptTimeout = 14 * time.Second
			}
			useBudget := false
			if !deadline.IsZero() {
				if attemptTimeout <= 0 || rem <= attemptTimeout {
					attemptTimeout = rem
					useBudget = true
				}
			}
			attemptCtx := ctx
			cancel := context.CancelFunc(func() {})
			if attemptTimeout > 0 {
				attemptCtx, cancel = context.WithTimeout(ctx, attemptTimeout)
			}
			translated, err := translateBatchViaChannel(attemptCtx, client, channel, texts, targetLang)
			budgetHit := err != nil && useBudget && attemptCtx.Err() == context.DeadlineExceeded && ctx.Err() == nil
			cancel()
			s.release(channel)
			if err != nil {
				if errors.Is(err, errFreeBatchUnsupported) {
					skipReason[channel] = "batch unsupported"
					continue
				}
				if budgetHit {
					budgetExhausted = true
					skipReason[channel] = "skipped (budget)"
					continue
				}
				lastErr[channel] = err
				if ctx.Err() == nil {
					s.recordFailure(channel, err)
				}
				continue
			}
			s.recordSuccess(channel)
			return translated, channel, nil
		}
		pending = nextPending
		if len(pending) == 0 || budgetExhausted || round == maxRounds-1 {
			break
		}
		wait := 80 * time.Millisecond
		if rem, ok := budgetLeft(); ok && rem < wait {
			wait = rem
		}
		if wait > 0 {
			select {
			case <-time.After(wait):
			case <-ctx.Done():
				return nil, "", ctx.Err()
			}
		}
	}

	parts := make([]string, 0, len(chs))
	for _, channel := range chs {
		if e, ok := lastErr[channel]; ok {
			parts = append(parts, fmt.Sprintf("%s: %v", channel, e))
			continue
		}
		if r, ok := skipReason[channel]; ok {
			parts = append(parts, fmt.Sprintf("%s: %s", channel, r))
			continue
		}
		parts = append(parts, fmt.Sprintf("%s: skipped (rate limited/cooldown)", channel))
	}
	return nil, "", fmt.Errorf("all free translate channels failed (%s)", strings.Join(parts, "; "))
}
