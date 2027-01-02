package handler

import (
	"testing"

	"github.com/stretchr/testify/require"
)

// 用户 2026-11-30 拍板新增一级内容类型 video：isValidContentType 必须接受它，
// 且既有四种类型语义不变、其它非法值继续被拒。
func TestIsValidContentType(t *testing.T) {
	valid := []string{"article", "picture", "notification", "social", "video"}
	for _, ct := range valid {
		require.True(t, isValidContentType(ct), "content type %q should be valid", ct)
	}

	invalid := []string{"", "bogus", "Video", "VIDEO", "video ", " videos", "image", "audio", "article,", "1"}
	for _, ct := range invalid {
		require.False(t, isValidContentType(ct), "content type %q should be invalid", ct)
	}
}

// parseContentTypeFilter：空值 / allview 归一化为 nil（不过滤，全部内容类型）；
// 合法内容类型归一化为自身；recommended 之外的非法值 ok=false。
func TestParseContentTypeFilter(t *testing.T) {
	noFilter := []string{"", "  ", "allview", " allview "}
	for _, raw := range noFilter {
		got, ok := parseContentTypeFilter(raw)
		require.True(t, ok, "raw %q should be ok", raw)
		require.Nil(t, got, "raw %q should map to nil (no filter)", raw)
	}

	for _, ct := range []string{"article", "picture", "notification", "social", "video", "podcast"} {
		got, ok := parseContentTypeFilter(ct)
		require.True(t, ok, "content type %q should be ok", ct)
		require.NotNil(t, got)
		require.Equal(t, ct, *got)
	}

	// recommended 由各入口单独处理，此处视为非法（避免误当普通内容类型过滤）。
	for _, raw := range []string{"bogus", "recommended", "allviewX", "Video"} {
		got, ok := parseContentTypeFilter(raw)
		require.False(t, ok, "raw %q should be invalid", raw)
		require.Nil(t, got)
	}
}
