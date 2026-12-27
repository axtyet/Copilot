package service

import (
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/kue02/krss/sdk/model"
)

// ErrTranscriptNoContent 字幕文件能下载但解析不出有效句子（空文件 / 格式不支持）。
var ErrTranscriptNoContent = errors.New("transcript contains no usable cues")

var (
	transcriptTimestampRe = regexp.MustCompile(`(?i)^\s*((?:\d{1,2}:)?\d{1,2}:\d{2}[.,]\d{1,3})\s*-->\s*((?:\d{1,2}:)?\d{1,2}:\d{2}[.,]\d{1,3})`)
	transcriptTagRe       = regexp.MustCompile(`<[^>]+>`)
	transcriptVoiceRe     = regexp.MustCompile(`(?i)<v(?:\.[^\s>]*)?\s+([^>]+)>`)
	transcriptEntityNumRe = regexp.MustCompile(`&#(x?)([0-9a-fA-F]+);`)
	transcriptMusicRe     = regexp.MustCompile(`(?i)^\s*[\[\(（【]?\s*(music|音乐|applause|掌声|laughter|笑声|♪+|instrumental|silence)\s*[\]\)）】]?\s*$`)
	transcriptTimedRe     = regexp.MustCompile(`<\d{1,2}:\d{2}:\d{2}[.,]\d{3}>`)
)

const (
	transcriptFormatVTT  = "vtt"
	transcriptFormatSRT  = "srt"
	transcriptFormatJSON = "json"
	transcriptFormatASR  = "asr"
)

// ParsePodcastTranscript 把订阅源字幕（VTT / SRT / Podcasting 2.0 JSON）解析成统一句段。
// hintType 来自 <podcast:transcript type="...">，缺失或不准时会按内容嗅探。
func ParsePodcastTranscript(body []byte, hintType string) ([]model.PodcastTranscriptSegment, string, error) {
	text := strings.TrimPrefix(string(body), "\uFEFF")
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return nil, "", ErrTranscriptNoContent
	}

	hint := strings.ToLower(strings.TrimSpace(hintType))
	tryJSON := strings.Contains(hint, "json")
	tryCues := strings.Contains(hint, "vtt") || strings.Contains(hint, "srt") || strings.Contains(hint, "subrip")
	switch {
	case strings.HasPrefix(trimmed, "{") || strings.HasPrefix(trimmed, "["):
		tryJSON, tryCues = true, false
	case strings.HasPrefix(strings.ToUpper(trimmed), "WEBVTT") || strings.Contains(trimmed, "-->"):
		tryCues, tryJSON = true, false
	}

	if tryJSON || (!tryCues && !strings.Contains(trimmed, "-->")) {
		if segments, ok := parsePodcastJSONTranscript(trimmed); ok {
			return segments, transcriptFormatJSON, nil
		}
		if tryJSON {
			return nil, "", fmt.Errorf("%w: invalid Podcasting 2.0 JSON transcript", ErrTranscriptNoContent)
		}
	}
	if tryCues || strings.Contains(trimmed, "-->") {
		format := transcriptFormatSRT
		if strings.HasPrefix(strings.ToUpper(trimmed), "WEBVTT") || strings.Contains(hint, "vtt") {
			format = transcriptFormatVTT
		}
		segments := parseCueTranscript(trimmed)
		if len(segments) == 0 {
			return nil, "", ErrTranscriptNoContent
		}
		return segments, format, nil
	}
	return nil, "", fmt.Errorf("%w: unsupported transcript format", ErrTranscriptNoContent)
}

func parsePodcastJSONTranscript(body string) ([]model.PodcastTranscriptSegment, bool) {
	var root any
	if err := json.Unmarshal([]byte(body), &root); err != nil {
		return nil, false
	}
	var rawSegments []any
	switch v := root.(type) {
	case map[string]any:
		if arr, ok := v["segments"].([]any); ok {
			rawSegments = arr
		} else if arr, ok := v["transcript"].([]any); ok {
			rawSegments = arr
		}
	case []any:
		rawSegments = v
	}
	if len(rawSegments) == 0 {
		// 有些服务返回整篇纯文本（无时间戳），没有 segments 无法同步高亮，判为不可用。
		return nil, false
	}
	out := make([]model.PodcastTranscriptSegment, 0, len(rawSegments))
	for _, item := range rawSegments {
		obj, ok := item.(map[string]any)
		if !ok {
			continue
		}
		text := firstJSONString(obj, "body", "text", "content")
		text = normalizeTranscriptText(text)
		if text == "" {
			continue
		}
		start, hasStart := firstJSONFloat(obj, "startTime", "start", "start_time", "from")
		if !hasStart {
			continue
		}
		end, hasEnd := firstJSONFloat(obj, "endTime", "end", "end_time", "to")
		if !hasEnd || end <= start {
			end = start + 2
		}
		out = append(out, model.PodcastTranscriptSegment{
			Start:   start,
			End:     end,
			Text:    text,
			Speaker: strings.TrimSpace(firstJSONString(obj, "speaker", "speakerName")),
		})
	}
	if len(out) == 0 {
		return nil, false
	}
	return out, true
}

func firstJSONString(obj map[string]any, keys ...string) string {
	for _, key := range keys {
		if v, ok := obj[key].(string); ok && strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}

func firstJSONFloat(obj map[string]any, keys ...string) (float64, bool) {
	for _, key := range keys {
		switch v := obj[key].(type) {
		case float64:
			return v, true
		case string:
			if f, err := strconv.ParseFloat(strings.TrimSpace(v), 64); err == nil {
				return f, true
			}
		}
	}
	return 0, false
}

// parseCueTranscript 同时处理 WebVTT 与 SRT：逐行找 `start --> end`，
// 后面的非空行归入当前 cue，直到空行或下一段时间戳。
func parseCueTranscript(body string) []model.PodcastTranscriptSegment {
	lines := strings.Split(body, "\n")
	out := make([]model.PodcastTranscriptSegment, 0, 64)
	var (
		curStart, curEnd float64
		curLines         []string
		curSpeaker       string
		active           bool
		flush            func()
	)
	flush = func() {
		if !active {
			return
		}
		raw := strings.Join(curLines, " ")
		text := normalizeTranscriptText(cleanCueText(raw))
		if text != "" {
			end := curEnd
			if end <= curStart {
				end = curStart + 0.5
			}
			out = append(out, model.PodcastTranscriptSegment{
				Start:   curStart,
				End:     end,
				Text:    text,
				Speaker: curSpeaker,
			})
		}
		active = false
		curLines = nil
		curSpeaker = ""
	}
	for _, line := range lines {
		if match := transcriptTimestampRe.FindStringSubmatch(line); len(match) == 3 {
			flush()
			start, ok1 := parseTranscriptClock(match[1])
			end, ok2 := parseTranscriptClock(match[2])
			if !ok1 || !ok2 {
				continue
			}
			curStart, curEnd = start, end
			active = true
			curLines = nil
			continue
		}
		if !active {
			continue
		}
		trimmed := strings.TrimSpace(line)
		if trimmed == "" {
			flush()
			continue
		}
		if curSpeaker == "" {
			if m := transcriptVoiceRe.FindStringSubmatch(trimmed); len(m) == 2 {
				curSpeaker = strings.TrimSpace(html.UnescapeString(transcriptTagRe.ReplaceAllString(m[1], "")))
			}
		}
		curLines = append(curLines, trimmed)
	}
	flush()
	return out
}

func parseTranscriptClock(raw string) (float64, bool) {
	s := strings.TrimSpace(strings.ReplaceAll(raw, ",", "."))
	if s == "" {
		return 0, false
	}
	parts := strings.Split(s, ":")
	if len(parts) > 3 {
		return 0, false
	}
	total := 0.0
	for _, part := range parts {
		value, err := strconv.ParseFloat(strings.TrimSpace(part), 64)
		if err != nil || value < 0 {
			return 0, false
		}
		total = total*60 + value
	}
	return total, true
}

func cleanCueText(raw string) string {
	// 去掉内联时间戳与全部标签（<v Speaker>、<c>、<00:00:01.000> 等），再解 HTML 实体。
	withoutTimed := transcriptTimedRe.ReplaceAllString(raw, "")
	withoutTags := transcriptTagRe.ReplaceAllString(withoutTimed, " ")
	return html.UnescapeString(withoutTags)
}

func normalizeTranscriptText(raw string) string {
	// decode numeric entities left by some SRT/VTT generators, then collapse whitespace.
	s := transcriptEntityNumRe.ReplaceAllStringFunc(raw, func(match string) string {
		parts := transcriptEntityNumRe.FindStringSubmatch(match)
		if len(parts) != 3 {
			return match
		}
		base := 10
		if parts[1] == "x" || parts[1] == "X" {
			base = 16
		}
		value, err := strconv.ParseInt(parts[2], base, 32)
		if err != nil {
			return match
		}
		return string(rune(value))
	})
	s = strings.ReplaceAll(s, "&nbsp;", " ")
	s = strings.ReplaceAll(s, "&amp;", "&")
	s = strings.ReplaceAll(s, "\uFFFD", "")
	s = strings.ReplaceAll(s, "♪", "")
	s = strings.Map(func(r rune) rune {
		if r == '\n' || r == '\t' || r == '\r' {
			return ' '
		}
		return r
	}, s)
	return strings.Join(strings.Fields(s), " ")
}

var transcriptHallucinations = []string{
	"谢谢观看", "感谢观看", "请不吝点赞", "字幕由", "字幕by", "优优独播剧场", "请订阅", "请点赞", "欢迎订阅",
	"thanks for watching", "thank you for watching", "subtitles by", "amara.org", "subscribe to my channel",
	"ご視聴ありがとうございました", "チャンネル登録", "시청해 주셔서 감사합니다",
}

// CleanTranscriptSegments 去掉音乐标记、重复循环、静音段幻觉与滚动字幕重复行。
func CleanTranscriptSegments(segments []model.PodcastTranscriptSegment) []model.PodcastTranscriptSegment {
	ordered := append([]model.PodcastTranscriptSegment(nil), segments...)
	// 后半段逻辑按相邻时间判断滚动字幕重叠，前端高亮也用二分查找，因此先按起点稳定排序。
	sort.SliceStable(ordered, func(i, j int) bool {
		if ordered[i].Start == ordered[j].Start {
			return ordered[i].End < ordered[j].End
		}
		return ordered[i].Start < ordered[j].Start
	})
	out := make([]model.PodcastTranscriptSegment, 0, len(ordered))
	for _, seg := range ordered {
		text := normalizeTranscriptText(seg.Text)
		if text == "" || transcriptMusicRe.MatchString(text) || isTranscriptRepetitionLoop(text) {
			continue
		}
		lower := strings.ToLower(text)
		if seg.End-seg.Start < 4.0 && utf8.RuneCountInString(text) < 30 {
			drop := false
			for _, h := range transcriptHallucinations {
				if strings.Contains(lower, h) {
					drop = true
					break
				}
			}
			if drop {
				continue
			}
		}
		if seg.End <= seg.Start {
			seg.End = seg.Start + 0.5
		}
		if len(out) > 0 {
			prev := &out[len(out)-1]
			if prev.Text == text {
				if seg.End > prev.End {
					prev.End = seg.End
				}
				continue
			}
			if seg.Start-prev.Start < 6.0 {
				if seg.Start-prev.Start < 0.25 && strings.HasPrefix(text, prev.Text) && len(text) > len(prev.Text) {
					prev.Text = text
					prev.End = maxFloat(prev.End, seg.End)
					continue
				}
				if rest, ok := trimTranscriptRollingOverlap(prev.Text, text); ok {
					if rest == "" {
						prev.End = maxFloat(prev.End, seg.End)
						continue
					}
					seg.Text = rest
				}
			}
		}
		seg.Text = text
		seg.Speaker = strings.TrimSpace(seg.Speaker)
		out = append(out, seg)
	}
	return out
}

func isTranscriptRepetitionLoop(text string) bool {
	chars := []rune(text)
	if len(chars) < 16 {
		return false
	}
	for unit := 2; unit <= 12; unit++ {
		if len(chars) < unit*4 {
			continue
		}
		run := 0
		maxRun := 0
		for i := 0; i+unit <= len(chars); i++ {
			if strings.TrimSpace(string(chars[i:i+unit])) == "" {
				run = 0
				continue
			}
			if i >= unit && runesEqual(chars[i:i+unit], chars[i-unit:i]) {
				run++
			} else {
				run = 1
			}
			if run > maxRun {
				maxRun = run
			}
		}
		if maxRun*unit*10 >= len(chars)*6 && maxRun >= 4 {
			return true
		}
	}
	return false
}

func runesEqual(a, b []rune) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func trimTranscriptRollingOverlap(prev, cur string) (string, bool) {
	p := []rune(prev)
	c := []rune(cur)
	if len(p) == 0 || len(c) == 0 {
		return cur, false
	}
	minOverlap := 8
	if len(p) < 8 {
		minOverlap = maxInt(4, len(p))
	}
	maxOverlap := minInt(len(p), len(c))
	for ov := maxOverlap; ov >= minOverlap; ov-- {
		if !runesEqual(p[len(p)-ov:], c[:ov]) {
			continue
		}
		atPrevBoundary := ov == len(p) || unicode.IsSpace(p[len(p)-ov-1]) || p[len(p)-ov] > 0x2e80
		atCurBoundary := ov == len(c) || unicode.IsSpace(c[ov]) || c[ov-1] > 0x2e80
		if atPrevBoundary && atCurBoundary {
			return strings.TrimSpace(string(c[ov:])), true
		}
	}
	return cur, false
}

func endsTranscriptSentence(text string) bool {
	trimmed := strings.TrimSpace(text)
	for _, r := range []string{".", "?", "!", "。", "？", "！", "…", "\"", "”", "」", "』"} {
		if strings.HasSuffix(trimmed, r) {
			return true
		}
	}
	return false
}

// ResegmentTranscript 把碎字幕拼成适合阅读与高亮的句子：
// 有标点时按句末 + 长停顿断句，无标点自动字幕按停顿/长度断句；新说话人必另起一句；
// 最后把重叠的尾时间裁到下一句起点，避免当前句高亮拖到下一句开头。
func ResegmentTranscript(segments []model.PodcastTranscriptSegment) []model.PodcastTranscriptSegment {
	if len(segments) == 0 {
		return nil
	}
	// 带时间戳但一段里塞了多句（常见于 ASR 或整段 VTT）：先按句切开、按字数比例分配时间，
	// 后面再逐句规整，保证前端跟读高亮能落到「当前这一句」而不是一大段。
	expanded := make([]model.PodcastTranscriptSegment, 0, len(segments))
	for _, seg := range segments {
		if seg.End > seg.Start && utf8.RuneCountInString(seg.Text) > 12 {
			if parts := SplitTimedText(seg.Text, seg.Start, seg.End); len(parts) > 1 {
				for _, part := range parts {
					part.Speaker = seg.Speaker
					expanded = append(expanded, part)
				}
				continue
			}
		}
		expanded = append(expanded, seg)
	}
	segments = expanded
	punctuatedCount := 0
	for _, seg := range segments {
		if endsTranscriptSentence(seg.Text) {
			punctuatedCount++
		}
	}
	punctuated := punctuatedCount*6 >= len(segments)
	maxLen, maxSecs := 140, 10.0
	if punctuated {
		maxLen, maxSecs = 320, 30.0
	}

	out := make([]model.PodcastTranscriptSegment, 0, len(segments))
	var cur *model.PodcastTranscriptSegment
	for _, seg := range segments {
		if cur == nil {
			copySeg := seg
			cur = &copySeg
			continue
		}
		gap := seg.Start - cur.End
		curChars := utf8.RuneCountInString(cur.Text)
		curDur := cur.End - cur.Start
		tooLong := curChars > maxLen || seg.End-cur.Start > maxSecs
		pauseBreak := !punctuated && gap > 0.65 && (curDur >= 4.0 || curChars >= 25)
		newVoice := seg.Speaker != "" && seg.Speaker != cur.Speaker
		if (punctuated && endsTranscriptSentence(cur.Text)) ||
			gap > 2.0 || pauseBreak || tooLong || newVoice {
			out = append(out, *cur)
			copySeg := seg
			cur = &copySeg
			continue
		}
		cur.Text = joinTranscriptFragments(cur.Text, seg.Text)
		cur.End = maxFloat(cur.End, seg.End)
		if cur.Speaker == "" {
			cur.Speaker = seg.Speaker
		}
	}
	if cur != nil {
		out = append(out, *cur)
	}
	for i := 0; i < len(out); i++ {
		if out[i].Start < 0 {
			out[i].Start = 0
		}
		if out[i].End <= out[i].Start {
			out[i].End = out[i].Start + 0.5
		}
	}
	for i := 0; i < len(out)-1; i++ {
		nextStart := out[i+1].Start
		if out[i].End > nextStart {
			out[i].End = maxFloat(out[i].Start+0.2, nextStart)
			if out[i].End > nextStart {
				out[i].End = nextStart
			}
		}
	}
	return out
}

func joinTranscriptFragments(a, b string) string {
	if a == "" {
		return b
	}
	if b == "" {
		return a
	}
	last, _ := utf8.DecodeLastRuneInString(a)
	first, _ := utf8.DecodeRuneInString(b)
	if (last > 0x2e80 || unicode.IsPunct(last)) && (first > 0x2e80 || unicode.IsPunct(first)) {
		return a + b
	}
	return a + " " + b
}

// TranscriptPlainText 把句段压成纯文本（全文搜索/导出用）。
func TranscriptPlainText(segments []model.PodcastTranscriptSegment) string {
	if len(segments) == 0 {
		return ""
	}
	var b strings.Builder
	for i, seg := range segments {
		if i > 0 {
			b.WriteByte('\n')
		}
		if seg.Speaker != "" {
			b.WriteString(seg.Speaker)
			b.WriteString(": ")
		}
		b.WriteString(seg.Text)
	}
	return b.String()
}

// SplitTimedText 在没有 segment 时间戳时（部分兼容 ASR 只返回纯文本）：
// 按句拆开并把该块时长按字数比例分给每句。
func SplitTimedText(text string, start, end float64) []model.PodcastTranscriptSegment {
	text = normalizeTranscriptText(text)
	if text == "" {
		return nil
	}
	parts := splitTranscriptSentences(text)
	if len(parts) == 0 {
		return nil
	}
	total := 0
	for _, p := range parts {
		total += utf8.RuneCountInString(p)
	}
	if total == 0 {
		total = 1
	}
	span := end - start
	if span <= 0 {
		span = float64(len(parts)) * 2
	}
	out := make([]model.PodcastTranscriptSegment, 0, len(parts))
	cursor := start
	for _, p := range parts {
		d := span * float64(utf8.RuneCountInString(p)) / float64(total)
		out = append(out, model.PodcastTranscriptSegment{
			Start: cursor,
			End:   cursor + d,
			Text:  p,
		})
		cursor += d
	}
	if len(out) > 0 {
		out[len(out)-1].End = start + span
	}
	return out
}

func splitTranscriptSentences(text string) []string {
	// 句末标点后切；英文句点后必须是空白或结尾，避免把小数/缩写切碎。
	runes := []rune(text)
	var raw []string
	var cur []rune
	flush := func() {
		s := strings.TrimSpace(string(cur))
		if s != "" {
			raw = append(raw, s)
		}
		cur = cur[:0]
	}
	for i, r := range runes {
		cur = append(cur, r)
		next := rune(0)
		if i+1 < len(runes) {
			next = runes[i+1]
		}
		switch r {
		case '。', '？', '！', '；':
			if next == 0 || next == ' ' || unicode.IsSpace(next) || next > 0x2e80 {
				flush()
			}
		case '?', '!':
			if next == 0 || unicode.IsSpace(next) {
				flush()
			}
		case '.':
			if (next == 0 || unicode.IsSpace(next)) && !isCommonAbbreviation(string(cur)) {
				flush()
			}
		}
	}
	flush()
	if len(raw) <= 1 && utf8.RuneCountInString(text) > 180 {
		return splitLongTranscriptText(text, 180)
	}
	return raw
}

func isCommonAbbreviation(token string) bool {
	t := strings.ToLower(strings.TrimSpace(token))
	for _, abbr := range []string{"dr.", "mr.", "mrs.", "ms.", "prof.", "sr.", "jr.", "st.", "vs.", "etc.", "e.g.", "i.e.", "no.", "fig.", "inc.", "ltd.", "u.s.", "u.k.", "a.m.", "p.m.", "vol."} {
		if strings.HasSuffix(t, abbr) {
			return true
		}
	}
	return false
}

func splitLongTranscriptText(text string, limit int) []string {
	runes := []rune(text)
	if len(runes) <= limit {
		return []string{text}
	}
	var out []string
	for start := 0; start < len(runes); {
		end := minInt(start+limit, len(runes))
		if end == len(runes) {
			out = append(out, strings.TrimSpace(string(runes[start:end])))
			break
		}
		cut := end
		for i := end; i > start+limit/2; i-- {
			if runes[i-1] == ' ' || unicode.IsPunct(runes[i-1]) || runes[i-1] > 0x2e80 {
				cut = i
				break
			}
		}
		out = append(out, strings.TrimSpace(string(runes[start:cut])))
		start = cut
	}
	return out
}

func maxFloat(a, b float64) float64 {
	if a > b {
		return a
	}
	return b
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}
