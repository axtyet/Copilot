package textutil_test

import (
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/textutil"
)

func TestPlainText_BasicTags(t *testing.T) {
	got := textutil.PlainText(`<p>今天<br/>黄金</p>`)
	// 块级 p 边界补空格后 TrimSpace；br 是行内换行，不补空格，故拼成「今天黄金」
	require.Equal(t, "今天黄金", got)
}

func TestPlainText_BlockBoundarySpace(t *testing.T) {
	got := textutil.PlainText(`<div>第一段</div><div>第二段</div>`)
	require.Equal(t, "第一段 第二段", got)
}

func TestPlainText_UnescapeEntities(t *testing.T) {
	got := textutil.PlainText(`a &amp; b`)
	require.Equal(t, "a & b", got)
}

func TestPlainText_SkipsScriptAndStyle(t *testing.T) {
	got := textutil.PlainText(`<style>.a{color:red}</style>正文<script>alert(1)</script>结尾`)
	// script/style 内容整体丢弃，剩余文本直接拼接
	require.Equal(t, "正文结尾", got)
}

func TestPlainText_BadHTMLNoPanic(t *testing.T) {
	// 未闭合标签、残缺内容：不能 panic，能返回一个字符串
	require.NotPanics(t, func() {
		_ = textutil.PlainText(`<div><p>未闭合 <b>粗`)
	})
}

func TestPlainText_Empty(t *testing.T) {
	require.Equal(t, "", textutil.PlainText(""))
}

func TestBuildSearchText_JoinsAndSkipsEmpty(t *testing.T) {
	got := textutil.BuildSearchText("标题", "<p>正文</p>", "", "作者", "")
	require.Equal(t, "标题\n正文\n作者", got)
}

func TestBuildSearchText_IncludesReadable(t *testing.T) {
	got := textutil.BuildSearchText("", "summary", "readable body", "", "https://example.com")
	require.Equal(t, "summary\nreadable body\nhttps://example.com", got)
}
