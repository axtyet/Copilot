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
