package service_test

import (
	"testing"

	"github.com/mmcdole/gofeed"
	ext "github.com/mmcdole/gofeed/extensions"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

func TestPodcast_ItemToEntry_ExtractsAudioEnclosureAndDuration(t *testing.T) {
	item := &gofeed.Item{
		Title: "第 42 期",
		// 播客源常没有 <link>：应以音频地址兜底，不能被「URL 为空跳过」
		Link: "",
		Enclosures: []*gofeed.Enclosure{
			{URL: "https://cdn.example.com/ep42.jpg", Type: "image/jpeg"},
			{URL: "https://cdn.example.com/ep42.mp3", Type: "audio/mpeg"},
		},
		ITunesExt: &ext.ITunesItemExtension{Duration: "01:02:03"},
	}
	entry := service.ItemToEntry(1, item, false)
	require.NotNil(t, entry.EnclosureURL)
	require.Equal(t, "https://cdn.example.com/ep42.mp3", *entry.EnclosureURL)
	require.NotNil(t, entry.EnclosureType)
	require.Equal(t, "audio/mpeg", *entry.EnclosureType)
	require.NotNil(t, entry.DurationSeconds)
	require.Equal(t, 3723, *entry.DurationSeconds)
	require.NotNil(t, entry.URL)
	require.Equal(t, "https://cdn.example.com/ep42.mp3", *entry.URL)
}

func TestPodcast_ItemToEntry_InfersAudioTypeFromURL(t *testing.T) {
	item := &gofeed.Item{
		Title:      "ep",
		Link:       "https://example.com/ep",
		Enclosures: []*gofeed.Enclosure{{URL: "https://cdn.example.com/a.m4a?token=x"}},
	}
	entry := service.ItemToEntry(1, item, false)
	require.NotNil(t, entry.EnclosureURL)
	require.Equal(t, "audio/mp4", *entry.EnclosureType)
	require.Nil(t, entry.DurationSeconds)
	// 有 link 时 URL 不被音频地址覆盖
	require.Equal(t, "https://example.com/ep", *entry.URL)
}

func TestPodcast_ExtractDurationSeconds_Formats(t *testing.T) {
	cases := map[string]*int{
		"3723":     intPtr(3723),
		"01:02:03": intPtr(3723),
		"12:34":    intPtr(754),
		"0:30":     intPtr(30),
		"abc":      nil,
		"":         nil,
		"-5":       nil,
		"1:2:3:4":  nil,
	}
	for raw, want := range cases {
		item := &gofeed.Item{ITunesExt: &ext.ITunesItemExtension{Duration: raw}}
		got := service.ExtractDurationSeconds(item)
		if want == nil {
			require.Nil(t, got, "raw=%q", raw)
			continue
		}
		require.NotNil(t, got, "raw=%q", raw)
		require.Equal(t, *want, *got, "raw=%q", raw)
	}
}

func TestPodcast_MediaContentAudioFallback(t *testing.T) {
	item := &gofeed.Item{
		Title: "ep",
		Extensions: ext.Extensions{
			"media": {
				"content": []ext.Extension{{
					Attrs: map[string]string{"url": "https://cdn.example.com/audio/ep.ogg", "medium": "audio"},
				}},
			},
		},
	}
	url, typ := service.ExtractAudioEnclosure(item)
	require.NotNil(t, url)
	require.Equal(t, "https://cdn.example.com/audio/ep.ogg", *url)
	require.NotNil(t, typ)
	require.Equal(t, "audio/ogg", *typ)
}

func TestPodcast_SuggestFeedType(t *testing.T) {
	audio := &gofeed.Item{Enclosures: []*gofeed.Enclosure{{URL: "https://cdn.example.com/a.mp3", Type: "audio/mpeg"}}}
	text := &gofeed.Item{Title: "post"}
	require.Equal(t, "podcast", service.SuggestFeedType([]*gofeed.Item{audio, audio, text}))
	require.Equal(t, "", service.SuggestFeedType([]*gofeed.Item{text, text, audio}))
	require.Equal(t, "", service.SuggestFeedType(nil))
}

func intPtr(v int) *int { return &v }
