package urlutil_test

import (
	"testing"

	"krss/backend/internal/urlutil"

	"github.com/stretchr/testify/require"
)

func TestExtractFirstImageHTML(t *testing.T) {
	cases := []struct {
		name string
		html string
		base string
		want string
	}{
		{
			name: "协议相对 URL 与 HTML 实体解码",
			html: `<img src="//pic.example.com/a.jpg?x=1&amp;y=2">`,
			want: "https://pic.example.com/a.jpg?x=1&y=2",
		},
		{
			name: "src 优先于同标签 data-src（属性顺序颠倒也取 src）",
			html: `<img data-src="https://ds.example.com/a.jpg" src="https://src.example.com/b.jpg">`,
			want: "https://src.example.com/b.jpg",
		},
		{
			name: "属性值文本里的 src= 不会被误当成属性",
			html: `<img class="x src=notreal y" src="https://real.example.com/a.jpg">`,
			want: "https://real.example.com/a.jpg",
		},
		{
			name: "单引号属性值里的 src= 不会被误当成属性",
			html: `<img alt='src="fake.jpg"' src="https://real.example.com/a.jpg">`,
			want: "https://real.example.com/a.jpg",
		},
		{
			name: "src 为 data URI 时回退到同标签 data-lazy-src",
			html: `<img src="data:image/png;base64,AAAA" data-lazy-src="https://lazy.example.com/b.webp">`,
			want: "https://lazy.example.com/b.webp",
		},
		{
			name: "src 为空时回退到 data-src",
			html: `<img src="" data-src="https://cdn.example.com/b.webp">`,
			want: "https://cdn.example.com/b.webp",
		},
		{
			name: "第一张图非法时继续下一张",
			html: `<p><img src="javascript:void(0)"></p><p><img src="https://ok.example.com/c.png"></p>`,
			want: "https://ok.example.com/c.png",
		},
		{
			name: "裸相对路径按条目链接解析",
			html: `<img src="cover.jpg">`,
			base: "https://example.com/blog/post",
			want: "https://example.com/blog/cover.jpg",
		},
		{
			name: "上级相对路径按条目链接解析",
			html: `<img src="../a.png">`,
			base: "https://example.com/blog/post",
			want: "https://example.com/a.png",
		},
		{
			name: "根相对路径按条目链接解析",
			html: `<img src="/files/cover.png">`,
			base: "https://example.com/blog/post",
			want: "https://example.com/files/cover.png",
		},
		{
			name: "无前导斜杠相对路径无 base 时跳过",
			html: `<img src="cover.jpg">`,
			want: "",
		},
		{
			name: "无引号属性值",
			html: `<img src=/unquoted/a.jpg>`,
			base: "https://example.com/blog/post",
			want: "https://example.com/unquoted/a.jpg",
		},
		{
			name: "http 升级为 https、scheme 大写归一",
			html: `<img src="HTTPS://Example.COM/A.PNG">`,
			want: "https://Example.COM/A.PNG",
		},
		{
			name: "非图片媒体扩展名跳过",
			html: `<img src="https://cdn.example.com/video.mp4"><img src="https://cdn.example.com/real.jpg">`,
			want: "https://cdn.example.com/real.jpg",
		},
		{
			name: "data URI 跳过",
			html: `<img src="data:image/png;base64,AAAA">`,
			want: "",
		},
		{
			name: "其它协议跳过",
			html: `<img src="ftp://example.com/a.jpg">`,
			want: "",
		},
		{
			name: "锚点与查询不算图片",
			html: `<img src="#top"><img src="?w=1">`,
			base: "https://example.com/blog/post",
			want: "",
		},
		{
			name: "无图返回空串",
			html: `<p>纯文字</p>`,
			want: "",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			require.Equal(t, tc.want, urlutil.ExtractFirstImageHTML(tc.html, tc.base))
		})
	}
}

func TestNormalizeImageURL(t *testing.T) {
	require.Equal(t, "https://example.com/a.jpg", urlutil.NormalizeImageURL("http://example.com/a.jpg", ""))
	require.Equal(t, "https://pic.example.com/a.jpg?x=1&y=2", urlutil.NormalizeImageURL("//pic.example.com/a.jpg?x=1&amp;y=2", ""))
	require.Equal(t, "", urlutil.NormalizeImageURL("data:image/png;base64,AAAA", ""))
	require.Equal(t, "", urlutil.NormalizeImageURL("javascript:alert(1)", ""))
	require.Equal(t, "", urlutil.NormalizeImageURL("", "https://example.com/post"))
}
