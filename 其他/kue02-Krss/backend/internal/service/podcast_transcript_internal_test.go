package service

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/mmcdole/gofeed"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/pkg/network"
)

func strPtr(v string) *string { return &v }

func TestParsePodcastTranscript_VTTAndSRT(t *testing.T) {
	vtt := `WEBVTT

00:00:00.000 --> 00:00:02.500
Hello <i>world</i> &amp; friends.

00:00:02.400 --> 00:00:05.000
This is a second sentence.
`
	segments, format, err := ParsePodcastTranscript([]byte(vtt), "text/vtt")
	require.NoError(t, err)
	require.Equal(t, "vtt", format)
	require.NotEmpty(t, segments)
	require.Equal(t, "Hello world & friends.", segments[0].Text)

	srt := `1
00:00:01,000 --> 00:00:03,000
第一句字幕。

2
00:00:03,500 --> 00:00:06,000
第二句字幕，带逗号。
`
	segments, format, err = ParsePodcastTranscript([]byte(srt), "application/x-subrip")
	require.NoError(t, err)
	require.Equal(t, "srt", format)
	cleaned := ResegmentTranscript(CleanTranscriptSegments(segments))
	require.NotEmpty(t, cleaned)
	require.Contains(t, TranscriptPlainText(cleaned), "第一句字幕")

	_, _, err = ParsePodcastTranscript([]byte("   "), "text/vtt")
	require.ErrorIs(t, err, ErrTranscriptNoContent)
}

func TestParsePodcastTranscript_JSON(t *testing.T) {
	body := `{"version":"1.0.0","segments":[
		{"startTime":0,"endTime":2.2,"speaker":"A","body":"大家"},
		{"startTime":2.0,"endTime":4.5,"speaker":"A","body":"好。"},
		{"startTime":4.5,"endTime":7.1,"speaker":"B","body":"[Music]"}
	]}`
	segments, format, err := ParsePodcastTranscript([]byte(body), "application/json")
	require.NoError(t, err)
	require.Equal(t, "json", format)
	cleaned := CleanTranscriptSegments(segments)
	cleaned = ResegmentTranscript(cleaned)
	require.NotEmpty(t, cleaned)
	plain := TranscriptPlainText(cleaned)
	require.Contains(t, plain, "大家")
	require.NotContains(t, plain, "[Music]")
}

func TestSplitTimedText(t *testing.T) {
	segs := SplitTimedText("第一句。第二句更长一些。", 10, 20)
	require.Len(t, segs, 2)
	require.InDelta(t, 10, segs[0].Start, 0.001)
	require.InDelta(t, 20, segs[len(segs)-1].End, 0.001)
	require.Less(t, segs[0].End, segs[1].End)
}

func TestCleanTranscriptSegments_SortsByStart(t *testing.T) {
	segments := CleanTranscriptSegments([]model.PodcastTranscriptSegment{
		{Start: 20, End: 24, Text: "第三句。"},
		{Start: 2, End: 6, Text: "第一句。"},
		{Start: 10, End: 14, Text: "第二句。"},
	})
	require.Len(t, segments, 3)
	require.Equal(t, []string{"第一句。", "第二句。", "第三句。"}, []string{segments[0].Text, segments[1].Text, segments[2].Text})
	require.Less(t, segments[0].Start, segments[1].Start)
	require.Less(t, segments[1].Start, segments[2].Start)
}

func TestExtractTranscriptSources(t *testing.T) {
	xml := `<?xml version="1.0"?>
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
<channel><title>T</title><item>
<title>Ep</title>
<podcast:transcript url="https://cdn.example.com/ep.vtt" type="text/vtt" language="en"/>
<podcast:transcript url="https://cdn.example.com/ep.srt" type="application/x-subrip" language="zh" rel="captions"/>
<podcast:transcript url="https://cdn.example.com/ep.vtt" type="text/vtt" language="en"/>
<podcast:transcript url="https://cdn.example.com/ep.txt" type="text/plain"/>
<podcast:transcript url="https://cdn.example.com/inferred.json"/>
</item></channel></rss>`
	feed, err := gofeed.NewParser().ParseString(xml)
	require.NoError(t, err)
	require.Len(t, feed.Items, 1)
	sources := extractTranscriptSources(feed.Items[0])
	require.Len(t, sources, 3)
	require.Equal(t, model.PodcastTranscriptSource{URL: "https://cdn.example.com/ep.vtt", Type: "text/vtt", Language: "en"}, sources[0])
	require.Equal(t, model.PodcastTranscriptSource{URL: "https://cdn.example.com/ep.srt", Type: "application/x-subrip", Language: "zh", Rel: "captions"}, sources[1])
	require.Equal(t, model.PodcastTranscriptSource{URL: "https://cdn.example.com/inferred.json", Type: "application/json"}, sources[2])
}

func makeTestWAV(t *testing.T, durationSeconds float64) []byte {
	t.Helper()
	const sampleRate = 16000
	samples := int(durationSeconds * sampleRate)
	dataSize := samples * 2
	buf := make([]byte, 44+dataSize)
	copy(buf[0:4], "RIFF")
	binary.LittleEndian.PutUint32(buf[4:8], uint32(36+dataSize))
	copy(buf[8:12], "WAVE")
	copy(buf[12:16], "fmt ")
	binary.LittleEndian.PutUint32(buf[16:20], 16)
	binary.LittleEndian.PutUint16(buf[20:22], 1)
	binary.LittleEndian.PutUint16(buf[22:24], 1)
	binary.LittleEndian.PutUint32(buf[24:28], sampleRate)
	binary.LittleEndian.PutUint32(buf[28:32], sampleRate*2)
	binary.LittleEndian.PutUint16(buf[32:34], 2)
	binary.LittleEndian.PutUint16(buf[34:36], 16)
	copy(buf[36:40], "data")
	binary.LittleEndian.PutUint32(buf[40:44], uint32(dataSize))
	for i := 0; i < samples; i++ {
		v := int16(math.Sin(2*math.Pi*440*float64(i)/sampleRate) * 8000)
		binary.LittleEndian.PutUint16(buf[44+i*2:46+i*2], uint16(v))
	}
	return buf
}

func waitForTranscript(t *testing.T, svc PodcastTranscriptService, entryID int64, timeout time.Duration) *PodcastTranscriptStatus {
	t.Helper()
	deadline := time.Now().Add(timeout)
	var last *PodcastTranscriptStatus
	for time.Now().Before(deadline) {
		status, err := svc.GetStatus(context.Background(), entryID)
		require.NoError(t, err)
		last = status
		if status.Transcript != nil {
			return status
		}
		if status.Job != nil && status.Job.Status == "failed" {
			require.Failf(t, "transcript job failed", "error: %s", status.Job.Error)
		}
		time.Sleep(30 * time.Millisecond)
	}
	require.Failf(t, "timed out waiting for transcript", "last status: %+v", last)
	return nil
}

func TestPodcastTranscriptService_FeedFetchAndCloudGeneration(t *testing.T) {
	audioBytes := makeTestWAV(t, 1.5)
	vtt := "WEBVTT\n\n00:00:00.500 --> 00:00:02.000\nFeed transcript line one.\n\n00:00:02.100 --> 00:00:04.000\nFeed transcript line two.\n"

	var (
		mu            sync.Mutex
		receivedModel string
		receivedPromp string
		receivedFmt   string
		cloudCalls    int
	)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/ep.vtt", "/ep-backfill.vtt":
			w.Header().Set("Content-Type", "text/vtt")
			_, _ = io.WriteString(w, vtt)
		case "/feed.xml":
			w.Header().Set("Content-Type", "application/rss+xml")
			base := "http://" + r.Host
			_, _ = io.WriteString(w, fmt.Sprintf(`<?xml version="1.0"?>
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><title>Backfill</title>
<item><title>Backfill Episode</title><link>%s/ep-backfill</link><enclosure url="%s/ep.wav" type="audio/wav"/>
<podcast:transcript url="%s/ep-backfill.vtt" type="text/vtt" language="en"/></item>
</channel></rss>`, base, base, base))
		case "/ep.wav":
			w.Header().Set("Content-Type", "audio/wav")
			_, _ = w.Write(audioBytes)
		case "/v1/audio/transcriptions":
			require.Equal(t, http.MethodPost, r.Method)
			require.Equal(t, "Bearer test-key", r.Header.Get("Authorization"))
			require.NoError(t, r.ParseMultipartForm(32<<20))
			mu.Lock()
			cloudCalls++
			receivedModel = r.FormValue("model")
			receivedPromp = r.FormValue("prompt")
			receivedFmt = r.FormValue("response_format")
			mu.Unlock()
			if r.FormValue("response_format") != "verbose_json" {
				http.Error(w, "verbose_json required", http.StatusBadRequest)
				return
			}
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{
				"text":     "Hello from cloud ASR.",
				"language": "english",
				"segments": []map[string]any{
					{"start": 0.2, "end": 1.1, "text": " Hello from cloud ASR."},
					{"start": 1.2, "end": 2.0, "text": "Second line."},
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	transcriptRepo := repository.NewPodcastTranscriptRepository(db)
	ctx := context.Background()

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Test Podcast", URL: server.URL + "/feed.xml", Type: "podcast"})
	entry := model.Entry{
		FeedID:       feedID,
		Hash:         "transcript-service-ep1",
		Title:        strPtr("Episode 1: Testing"),
		URL:          strPtr(server.URL + "/ep1"),
		Content:      strPtr("<p>Summary with https://example.com link</p>"),
		EnclosureURL: strPtr(server.URL + "/ep.wav"),
		TranscriptSources: []model.PodcastTranscriptSource{
			{URL: server.URL + "/ep.srt", Type: "application/srt"},
			{URL: server.URL + "/ep.vtt", Type: "text/vtt", Language: "en"},
		},
	}
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, entry))
	stored, err := entryRepo.GetExistingEntry(ctx, feedID, entry.Hash, "")
	require.NoError(t, err)
	require.NotNil(t, stored)
	entryID := stored.ID

	svc := NewPodcastTranscriptService(transcriptRepo, entryRepo, feedRepo, settingsRepo,
		network.NewClientFactoryForTest(server.Client()), t.TempDir())

	// 1) 拉取订阅源字幕：默认优先 VTT。
	job, err := svc.StartFeedFetch(ctx, entryID, "")
	require.NoError(t, err)
	require.Equal(t, "feed", job.Engine)
	status := waitForTranscript(t, svc, entryID, 5*time.Second)
	require.NotNil(t, status.Transcript)
	require.Equal(t, "feed", status.Transcript.Source)
	require.Equal(t, "vtt", status.Transcript.Format)
	require.Equal(t, "en", status.Transcript.Language)
	require.Len(t, status.Transcript.Segments, 2)
	require.Contains(t, status.Transcript.Text, "Feed transcript line one.")

	// 2) 云端 ASR 生成：用同一集的音频地址 + mock OpenAI 兼容接口。
	require.NoError(t, settingsRepo.Set(ctx, "ai.base_url", server.URL+"/v1"))
	require.NoError(t, settingsRepo.Set(ctx, "ai.api_key", "test-key"))
	job, err = svc.StartGeneration(ctx, entryID, TranscriptGenerationRequest{Engine: "cloud", Language: "en", CloudModel: "whisper-test"})
	require.NoError(t, err)
	require.Equal(t, "cloud", job.Engine)
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		status, err = svc.GetStatus(ctx, entryID)
		require.NoError(t, err)
		if status.Job != nil && status.Job.Status == "failed" {
			require.Failf(t, "generate job failed", "error: %s", status.Job.Error)
		}
		if status.Transcript != nil && status.Transcript.Source == "generated" {
			break
		}
		time.Sleep(30 * time.Millisecond)
	}
	require.NotNil(t, status.Transcript)
	require.Equal(t, "generated", status.Transcript.Source)
	require.Equal(t, "asr", status.Transcript.Format)
	require.Equal(t, "whisper-test", status.Transcript.Model)
	require.Len(t, status.Transcript.Segments, 2)
	require.Contains(t, status.Transcript.Text, "Hello from cloud ASR.")

	mu.Lock()
	require.Equal(t, 1, cloudCalls)
	require.Equal(t, "whisper-test", receivedModel)
	require.Equal(t, "verbose_json", receivedFmt)
	require.Contains(t, receivedPromp, "Episode 1: Testing")
	require.NotContains(t, receivedPromp, "https://example.com")
	mu.Unlock()

	// 3) 老库条目没有来源快照：首次拉取时从 feed XML 回填并继续拉字幕。
	backfillEntry := model.Entry{
		FeedID:       feedID,
		Hash:         "transcript-backfill-ep",
		Title:        strPtr("Backfill Episode"),
		URL:          strPtr(server.URL + "/ep-backfill"),
		EnclosureURL: strPtr(server.URL + "/ep.wav"),
	}
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, backfillEntry))
	backfillStored, err := entryRepo.GetExistingEntry(ctx, feedID, backfillEntry.Hash, "")
	require.NoError(t, err)
	require.NotNil(t, backfillStored)
	_, err = svc.StartFeedFetch(ctx, backfillStored.ID, "")
	require.NoError(t, err)
	backfillStatus := waitForTranscript(t, svc, backfillStored.ID, 5*time.Second)
	require.NotNil(t, backfillStatus.Transcript)
	require.Equal(t, "feed", backfillStatus.Transcript.Source)
	require.NotEmpty(t, backfillStatus.Sources)
	require.Equal(t, server.URL+"/ep-backfill.vtt", backfillStatus.Sources[0].URL)
}

func TestPodcastTranscriptService_LocalWhisper(t *testing.T) {
	ffmpeg, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("ffmpeg not installed")
	}
	_ = ffmpeg
	audioBytes := makeTestWAV(t, 1.0)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/ep.wav" {
			w.Header().Set("Content-Type", "audio/wav")
			_, _ = w.Write(audioBytes)
			return
		}
		http.NotFound(w, r)
	}))
	defer server.Close()

	dir := t.TempDir()
	fakeModel := filepath.Join(dir, "ggml-test.bin")
	require.NoError(t, os.WriteFile(fakeModel, []byte("model"), 0o644))
	binDir := filepath.Join(dir, "bin")
	require.NoError(t, os.MkdirAll(binDir, 0o755))
	fakeBin := filepath.Join(binDir, "whisper-cli")
	script := `#!/bin/sh
prefix=""
while [ $# -gt 0 ]; do
  case "$1" in
    -of) shift; prefix="$1" ;;
  esac
  shift
done
cat > "$prefix.json" <<'JSON'
{"transcription":[
  {"offsets":{"from":0,"to":1500},"text":" local whisper line one."},
  {"offsets":{"from":1500,"to":3000},"text":" local whisper line two."}
]}
JSON
`
	require.NoError(t, os.WriteFile(fakeBin, []byte(script), 0o755))

	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	transcriptRepo := repository.NewPodcastTranscriptRepository(db)
	ctx := context.Background()

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Local Podcast", URL: server.URL + "/feed.xml", Type: "podcast"})
	entry := model.Entry{
		FeedID:       feedID,
		Hash:         "transcript-local-ep1",
		Title:        strPtr("Local Episode"),
		URL:          strPtr(server.URL + "/ep1"),
		EnclosureURL: strPtr(server.URL + "/ep.wav"),
	}
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, entry))
	stored, err := entryRepo.GetExistingEntry(ctx, feedID, entry.Hash, "")
	require.NoError(t, err)
	require.NotNil(t, stored)

	svc := NewPodcastTranscriptService(transcriptRepo, entryRepo, feedRepo, settingsRepo,
		network.NewClientFactoryForTest(server.Client()), dir)
	_, err = svc.StartGeneration(ctx, stored.ID, TranscriptGenerationRequest{
		Engine:      "local",
		Language:    "en",
		LocalBinary: fakeBin,
		LocalModel:  fakeModel,
	})
	require.NoError(t, err)
	status := waitForTranscript(t, svc, stored.ID, 15*time.Second)
	require.Equal(t, "generated", status.Transcript.Source)
	require.Equal(t, "whisper.cpp", status.Transcript.Provider)
	require.Len(t, status.Transcript.Segments, 2)
	require.Contains(t, status.Transcript.Text, "local whisper line one")

	options, err := svc.GetOptions(ctx)
	require.NoError(t, err)
	require.True(t, options.FFmpegAvailable)
	require.NotEmpty(t, options.DefaultCloudModel)
}

func TestPodcastTranscriptService_ResolveRelativeURL(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	transcriptRepo := repository.NewPodcastTranscriptRepository(db)
	svc := NewPodcastTranscriptService(transcriptRepo, entryRepo, feedRepo, settingsRepo, nil, t.TempDir()).(*podcastTranscriptService)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "NoPath", URL: "https://example.com", Type: "podcast"})
	got, err := svc.resolveTranscriptURL(ctx, feedID, "ep.vtt")
	require.NoError(t, err)
	require.Equal(t, "https://example.com/ep.vtt", got)
	got, err = svc.resolveTranscriptURL(ctx, feedID, "/sub/ep.vtt")
	require.NoError(t, err)
	require.Equal(t, "https://example.com/sub/ep.vtt", got)
	got, err = svc.resolveTranscriptURL(ctx, feedID, "//cdn.example.com/ep.vtt")
	require.NoError(t, err)
	require.Equal(t, "https://cdn.example.com/ep.vtt", got)
}

func TestPodcastTranscriptService_OptionsAndValidation(t *testing.T) {
	db := testutil.NewTestDB(t)
	entryRepo := repository.NewEntryRepository(db)
	feedRepo := repository.NewFeedRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	transcriptRepo := repository.NewPodcastTranscriptRepository(db)
	ctx := context.Background()
	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "Podcast", URL: "https://example.com/feed", Type: "podcast"})
	entry := model.Entry{FeedID: feedID, Hash: "opts-ep1", Title: strPtr("No audio"), URL: strPtr("https://example.com/noaudio")}
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, entry))
	stored, err := entryRepo.GetExistingEntry(ctx, feedID, entry.Hash, "")
	require.NoError(t, err)
	svc := NewPodcastTranscriptService(transcriptRepo, entryRepo, feedRepo, settingsRepo, nil, t.TempDir())

	_, err = svc.StartGeneration(ctx, stored.ID, TranscriptGenerationRequest{Engine: "cloud"})
	require.ErrorIs(t, err, ErrInvalid)
	_, err = svc.StartFeedFetch(ctx, stored.ID, "")
	require.ErrorIs(t, err, ErrInvalid)
	require.ErrorIs(t, err, ErrNoFeedTranscript)

	entry.EnclosureURL = strPtr("https://example.com/audio.mp3")
	require.NoError(t, entryRepo.CreateOrUpdate(ctx, entry))
	_, err = svc.StartGeneration(ctx, stored.ID, TranscriptGenerationRequest{Engine: "cloud"})
	require.ErrorIs(t, err, ErrTranscriptUnavailable)
	_, err = svc.StartGeneration(ctx, stored.ID, TranscriptGenerationRequest{Engine: "bogus"})
	require.ErrorIs(t, err, ErrInvalid)

	require.NoError(t, settingsRepo.Set(ctx, "ai.providers", `[{"id":"p1","name":"Mock ASR","provider":"openai","baseUrl":"https://asr.example.com/v1","apiKey":"secret","model":"gpt-4o"}]`))
	options, err := svc.GetOptions(ctx)
	require.NoError(t, err)
	require.True(t, options.CloudReady)
	require.Len(t, options.Providers, 1)
	require.Equal(t, "p1", options.Providers[0].ID)
	require.Equal(t, "Mock ASR", options.Providers[0].Name)
	require.NotContains(t, strings.Join([]string{options.Providers[0].BaseURL, options.Providers[0].Name}, " "), "secret")
}
