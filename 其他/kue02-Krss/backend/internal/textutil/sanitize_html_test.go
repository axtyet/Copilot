package textutil_test

import (
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/textutil"
)

func TestSanitizeHTML_StripsScriptsEventsAndDangerousURLs(t *testing.T) {
	in := `<!DOCTYPE html><html><head><title>t</title><meta http-equiv="refresh" content="0;url=javascript:alert(1)">
<link rel="stylesheet" href="https://evil/x.css"><style>@import url("https://evil/x.css");</style><style>.safe{color:blue}</style></head>
<body onload="alert(1)"><script>alert('xss')</script>
<p class="ok" onclick="alert(2)" style="background:url(javascript:alert(3))">正文</p>
<a href="java&#x09;script:alert(4)" target="_blank">bad</a>
<a href="https://example.com/a" target="_blank">good</a>
<img src="x" onerror="alert(5)" srcset="javascript:alert(6) 2x">
<img src="data:image/svg+xml;base64,PHN2Zz4=">
<img src="data:image/png;base64,iVBORw0KGgo=">
<iframe src="https://evil" srcdoc="<script>alert(7)</script>"></iframe>
<svg><script>alert(8)</script></svg>
<form action="https://evil"><input value="x"><button>提交</button></form>
<object data="javascript:alert(9)"></object><embed src="javascript:alert(10)"></embed>
<style>body{background:url(expression(alert(11)))}</style>
<style>body{behav/**/ior:url(https://evil/x.htc)}</style>
<p style="width:expr/**/ession(alert(12))">注释拆分</p>
<div style="color:red">保留样式</div>
</body></html>`
	out := textutil.SanitizeHTML(in)
	lower := strings.ToLower(out)
	for _, bad := range []string{"<script", "onclick", "onerror", "onload", "javascript:", "vbscript:", "srcdoc", "<iframe", "<svg", "<object", "<embed", "<form", "<input", "<button", "<link", "<meta", "@import", "expression("} {
		require.NotContainsf(t, lower, bad, "净化后不应残留危险片段 %q，输出=%s", bad, out)
	}
	require.Contains(t, out, "正文")
	require.Contains(t, out, "保留样式")
	require.Contains(t, out, `class="ok"`)
	require.Contains(t, out, `href="https://example.com/a"`)
	require.Contains(t, out, `rel="noopener noreferrer"`, "安全链接加 rel 防 opener")
	require.Contains(t, out, `data:image/png;base64`, "位图 data URL 保留")
	require.Contains(t, out, ".safe{color:blue}", "安全 style 保留")
}

func TestSanitizeHTML_UnwrapsUnknownTagsKeepsText(t *testing.T) {
	out := textutil.SanitizeHTML(`<custom-tag><b>文本</b></custom-tag>`)
	require.Contains(t, out, "文本")
	require.NotContains(t, out, "custom-tag")
}
