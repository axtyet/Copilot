package service

import (
	"net/http"
	"net/url"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestZhihuContentAPIPath(t *testing.T) {
	require.Equal(t, "/api/v4/answers/123", zhihuContentAPIPath("https://www.zhihu.com/question/456/answer/123"))
	require.Equal(t, "/api/v4/articles/789", zhihuContentAPIPath("https://zhuanlan.zhihu.com/p/789"))
	require.Equal(t, "/api/v4/pins/321", zhihuContentAPIPath("https://www.zhihu.com/pin/321"))
	require.Equal(t, "/api/v4/answers/555", zhihuContentAPIPath("https://api.zhihu.com/answers/555"))
	require.Equal(t, "", zhihuContentAPIPath("https://example.com/question/1/answer/2"))
}

func TestZhihuCheckAuthClassifiesRiskControl(t *testing.T) {
	risk := zhihuCheckAuth(http.StatusForbidden, []byte(`{"error":{"code":40352,"message":"系统监测到您的网络环境存在异常","need_login":false}}`))
	require.ErrorIs(t, risk, ErrFavoriteRiskControl)
	require.NotErrorIs(t, risk, ErrFavoriteLoginRequired)
	require.Contains(t, risk.Error(), "40352")

	riskBody := zhihuCheckAuth(http.StatusForbidden, []byte(`{"error":{"code":40362,"message":"请求参数异常","need_login":false}}`))
	require.ErrorIs(t, riskBody, ErrFavoriteRiskControl)

	require.ErrorIs(t, zhihuCheckAuth(http.StatusForbidden, []byte(`<html>zh-zse-ck challenge</html>`)), ErrFavoriteRiskControl)

	login := zhihuCheckAuth(http.StatusForbidden, []byte(`{"error":{"code":40353,"message":"当前请求需要登录","need_login":true}}`))
	require.ErrorIs(t, login, ErrFavoriteLoginRequired)
	require.NotErrorIs(t, login, ErrFavoriteRiskControl)

	require.ErrorIs(t, zhihuCheckAuth(http.StatusUnauthorized, nil), ErrFavoriteLoginRequired)
	require.NoError(t, zhihuCheckAuth(http.StatusOK, []byte(`{"id":"1"}`)))
}

func TestLooksLikeStructuredJSONContent(t *testing.T) {
	require.True(t, looksLikeStructuredJSONContent(`<div id="readability-page-1">{"allow_segment_interaction":1,"answer_type":"normal","author":{"name":"洛惹"}}</div>`))
	require.True(t, looksLikeStructuredJSONContent(`<div>[{"id":1,"title":"x"}]</div>`))
	require.False(t, looksLikeStructuredJSONContent(`<div id="readability-page-1"><article><h2>本地测试文章</h2><p>这是正常正文，不是 JSON。</p></article></div>`))
	require.False(t, looksLikeStructuredJSONContent(`<p>用代码示例说明：<code>{"a":1}</code> 只是正文里的片段。</p>`))
}

func TestExtractAudioURLFromHTML(t *testing.T) {
	base, err := url.Parse("https://example.com/song/123")
	require.NoError(t, err)
	require.Equal(t, "https://cdn.example.com/a.mp3", extractAudioURLFromHTML(strings.NewReader(`<html><head><meta content="https://cdn.example.com/a.mp3" property="og:audio"></head></html>`), base))
	require.Equal(t, "https://example.com/audio/b.m4a", extractAudioURLFromHTML(strings.NewReader(`<html><body><audio src="/audio/b.m4a"></audio></body></html>`), base))
	require.Equal(t, "", extractAudioURLFromHTML(strings.NewReader(`<html><head><title>no audio</title></head></html>`), base))
}
