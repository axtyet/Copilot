package localsummary_test

import (
	"strings"
	"testing"

	"krss/backend/internal/localsummary"

	"github.com/stretchr/testify/require"
)

func TestBriefRealWorldFixes(t *testing.T) {
	cases := []struct {
		name     string
		title    string
		body     string
		contains []string
		excludes []string
	}{
		{
			name:     "祝福句不进入摘要",
			title:    "震惊瘫坐之余，我们如何思考 AI「神迹」",
			body:     "<p>大模型在生成图像和视频时出现的细节错误，往往被观众当作某种神迹。</p><p>工程师拆解了这些案例背后的概率机制与训练数据偏差。</p><p>祝你能找到内心当中的平和与安宁。</p>",
			contains: []string{"大模型"},
			excludes: []string{"祝你能", "平和与安宁"},
		},
		{
			name:     "版本号标题从正文选实义句",
			title:    "1.5.37",
			body:     "Release 1.5.37\n- Fixed crash when resizing the window after toggling sidebar\n- Added support for custom sidebar icons and drag previews",
			contains: []string{"Fixed crash", "sidebar"},
			excludes: []string{"Release 1.5.37"},
		},
		{
			name:     "日期标题剥离栏目名与来源前缀",
			title:    "2026年12月24日",
			body:     "<p>一觉醒来发生了什么界面新闻全国流感活动整体上升趋缓，北方省份流感病毒检测阳性率下降。</p><p>中国疾控中心发布的监测周报显示，南方省份流感样病例占比仍处于高位。</p>",
			contains: []string{"流感"},
			excludes: []string{"一觉醒来", "界面新闻"},
		},
		{
			name:     "站点套话截断保留正文",
			title:    "信任重置：2026 生产力工具订阅年终盘点",
			body:     "<p>2026 年，生产力工具的订阅制迎来了「信任重置」。</p><p>多家厂商开始提供买断选项和离线授权，用户对涨价与功能拆分更加敏感。</p><p>本文最先出现在效率火箭，火箭君的新博客 。</p>",
			contains: []string{"买断选项"},
			excludes: []string{"最先出现在", "效率火箭"},
		},
		{
			name:     "重复标题去重",
			title:    "BeemioAI Agent",
			body:     "BeemioAI Agent BeemioAI Agent｜一个人，也能拥有一支 AI 团队！",
			contains: []string{"BeemioAI Agent｜一个人"},
			excludes: []string{"BeemioAI Agent BeemioAI Agent"},
		},
		{
			name:     "降价标题保留价格信息",
			title:    "「降价」-「macOS」Folder Icons",
			body:     "<p>Folder Icons：原价：¥38.00 -> 现价：¥8.00 平台：macOS</p>",
			contains: []string{"Folder Icons", "原价 ¥38.00", "现价 ¥8.00"},
			excludes: []string{"¥8. ", "原价：¥"},
		},
		{
			name:     "release notes 去列表符号并选首条实义句",
			title:    "Shadowrocket 测试版更新",
			body:     "Shadowrocket 测试版更新版本 2.2.95 (3567) 测试内容：\n· fix(script): complete rule metadata and WebView support\n· fix(ui): restore the leading margin for DNS log flags",
			contains: []string{"fix(script): complete rule metadata and WebView support"},
			excludes: []string{"·", "测试内容", "Shadowrocket 测试版更新版本"},
		},
		{
			name:     "Markdown 标题与列表清洗",
			title:    "v1.2.0 更新",
			body:     "## 更新内容\n\n- 新增标签集中管理与全局排序能力\n- 修复在切换视图时正文栏不自动关闭的问题\n- 优化本地摘要规则，减少重复句",
			contains: []string{"新增标签集中管理与全局排序能力"},
			excludes: []string{"##", "- ", "更新内容"},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := localsummary.Brief(tc.title, tc.body, "zh-CN")
			require.NotEmpty(t, got)
			for _, want := range tc.contains {
				require.Contains(t, got, want)
			}
			for _, bad := range tc.excludes {
				require.NotContains(t, got, bad)
			}
			require.LessOrEqual(t, len([]rune(got)), 60)
		})
	}
}

func TestBriefURLOnlyAndNoiseReturnEmpty(t *testing.T) {
	url := "https://testflight.apple.com/join/4yP8Jyw5"
	require.Equal(t, "", localsummary.Brief(url, url, "zh-CN"))
	require.Equal(t, "", localsummary.Summarize(url, url))
	require.Equal(t, "", localsummary.Summarize("  https://example.com/some/path  ", "标题"))
	require.Equal(t, "", localsummary.Brief("www.example.com", "点击这里关注我们，欢迎转发。", "zh-CN"))
	require.Equal(t, "", localsummary.Brief("点击这里关注我们", "扫码关注我们，欢迎转发。", "zh-CN"))

	// URL 标题但正文有可读内容：从正文取句，不输出 URL。
	got := localsummary.Brief(url, "Join the SwiftFlClash beta to test the new rule configuration engine.", "en-US")
	require.Contains(t, got, "SwiftFlClash")
	require.NotContains(t, got, "http")
}

func TestBriefTitleEdgeCases(t *testing.T) {
	require.Equal(t, "只有标题的一条内容", localsummary.Brief("只有标题的一条内容", "", "zh-CN"))
	require.Equal(t, "", localsummary.Brief("[Sticker]", "", "zh-CN"))
	require.Equal(t, "", localsummary.Brief("https://example.com/a", "", "zh-CN"))

	// 只有标题且带话题标签：去掉标签，不残留 #。
	got := localsummary.Brief("元旦快乐 所望皆吉 #history #分享 #熱門 #文明開化", "", "zh-CN")
	require.Contains(t, got, "元旦快乐")
	require.NotContains(t, got, "#")

	// 标题被截断时取正文完整首句。
	title := "斯坦福讲 AI Agent 工程落地的课程 CS 329Z，社区整理出了一套很扎实的学习笔记，包含 17 篇课程指南和 60 多篇一线实战记录。 内容从基础循环、搭建调试、数据..."
	body := "斯坦福讲 AI Agent 工程落地的课程 CS 329Z，社区整理出了一套很扎实的学习笔记。内容从基础循环一路讲到评测与安全。GitHub：https://github.com/bohr109/cs329z-learning-notes"
	got = localsummary.Brief(title, body, "zh-CN")
	require.Contains(t, got, "斯坦福讲 AI Agent")
	require.NotContains(t, got, "github.com")
}

func TestBriefTrimEnglishAtWordBoundary(t *testing.T) {
	body := "This release introduces a completely rewritten synchronization engine that keeps your reading lists consistent across devices while reducing battery usage and improving startup performance for every user on macOS and iOS."
	got := localsummary.Brief("Shadowrocket beta update", body, "en-US")
	require.NotEmpty(t, got)
	require.LessOrEqual(t, len(strings.Fields(got)), 25)
	require.True(t, strings.HasSuffix(got, "…"), "truncated English brief should end with ellipsis: %q", got)

	orig := map[string]struct{}{}
	for _, w := range strings.Fields(body) {
		orig[strings.Trim(w, ".,!?;:")] = struct{}{}
	}
	words := strings.Fields(strings.TrimSuffix(got, "…"))
	require.NotEmpty(t, words)
	last := strings.Trim(words[len(words)-1], ".,!?;:—-")
	_, ok := orig[last]
	require.True(t, ok, "last word %q must be a whole word from the source", last)

	// 中文标题+英文正文：按英文 25 词收束，不翻译。
	got = localsummary.Brief("antigravity 终于支持简体中文了，现在一共支持 30 种语言的界面", "On startup, the Antigravity desktop app automatically matches your system language. You can change it in settings. It now supports thirty languages including Simplified Chinese.", "zh-CN")
	require.LessOrEqual(t, len(strings.Fields(got)), 25)
	require.True(t, strings.ContainsAny(got, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"))
}

func TestSummarizeFiltersNoiseAndKeepsContent(t *testing.T) {
	text := `<nav>导航栏菜单不要出现</nav>
<script>var tracking = 1;</script>
<p>本地摘要规则的目标是在不引入模型的前提下提升列表可读性。</p>
<p>这条规则链只在统一清洗之后做一次打分；分号不会被当作句末标点错误切句。</p>
<p>参考链接 https://example.com/a?b=1 不应该出现在摘要里。</p>
<p>祝你能找到内心当中的平和与安宁。</p>
<p>本文最先出现在效率火箭，火箭君的新博客。</p>
<p>这套方案支持确定性输出，同样的输入多次运行结果保持一致。</p>
<footer>版权所有 页脚声明不要出现</footer>`
	got := localsummary.Summarize(text, "本地摘要规则")
	require.NotEmpty(t, got)
	for _, bad := range []string{"导航栏", "tracking", "http", "祝你能", "最先出现在", "页脚", "<", "\n"} {
		require.NotContains(t, got, bad)
	}
	require.Contains(t, got, "确定性")
}

func TestSummarizeNearDuplicateNotSelectedTwice(t *testing.T) {
	text := `这款自托管阅读器支持 Docker 一键部署，并内置定时刷新与全文抓取功能。
这款自托管阅读器支持 Docker 一键部署，并内置定时刷新与全文抓取功能，适合个人使用。
界面提供订阅源分组管理，还能导入 OPML 文件。
文章正文支持离线缓存，断网时也能继续阅读已下载内容。
主题配色可以跟随系统自动切换，夜间阅读不刺眼。
项目采用 MIT 协议开源，代码托管在 GitHub，欢迎参与贡献。`
	got := localsummary.Summarize(text, "自托管阅读器")
	require.NotEmpty(t, got)
	// 两个近重复句最多只选一个（不会把「部署 + 定时刷新 + 全文抓取」说两遍）。
	require.Equal(t, 1, strings.Count(got, "一键部署"), "near duplicate sentences should not both be selected: %q", got)
	require.LessOrEqual(t, strings.Count(got, "全文抓取"), 1)
}

func TestSummarizeSentenceSplitting(t *testing.T) {
	// 分号是子句分隔，不是句末。
	zh := "部署过程分为两步；第一步准备配置文件，第二步启动容器并检查日志。\n这套流程已经在多台服务器上验证，稳定性良好。"
	got := localsummary.Summarize(zh, "")
	require.Contains(t, got, "部署过程分为两步；第一步准备配置文件")

	// 英文缩写/版本号不误切。
	en := "Mr. Smith shipped v1.2.3 today. It fixes crashes, e.g. on large files. Dr. Lee reviewed the patch."
	got = localsummary.Summarize(en, "")
	require.Contains(t, got, "Mr. Smith shipped v1.2.3 today.")
	require.Contains(t, got, "e.g. on large files.")
	require.Contains(t, got, "Dr. Lee reviewed the patch.")
}

func TestSummarizeMarkdownAndHTML(t *testing.T) {
	body := `<article>
<h1>工具介绍</h1>
<p><strong>核心卖点</strong>：这是一款<a href="https://example.com/tool">自托管阅读器</a>，支持 Docker 一键部署与离线缓存。</p>
<p>![截图](https://example.com/a.png) 它还能导入 OPML 订阅文件，并内置全文抓取。</p>
<p>所有数据保存在本地 SQLite 数据库，备份和迁移都很简单。</p>
<ul><li>支持多设备同步</li><li>提供 RSS 与 Atom 解析</li></ul>
</article>`
	got := localsummary.Summarize(body, "自托管阅读器")
	require.NotEmpty(t, got)
	for _, bad := range []string{"<", "https://", "![", "核心卖点</"} {
		require.NotContains(t, got, bad)
	}
	require.Contains(t, got, "自托管阅读器")
	require.Contains(t, got, "核心卖点")

	md := "**注意**：这个工具支持 [订阅导入](https://example.com/import) 和离线阅读。\n\n- 支持多设备同步\n- 提供 RSS 解析\n- 所有数据保存在本地"
	got = localsummary.Brief("工具更新", md, "zh-CN")
	require.NotEmpty(t, got)
	for _, bad := range []string{"**", "https://", "[", "]", "- "} {
		require.NotContains(t, got, bad)
	}
}

func TestSummarizeAndBriefDeterministicOrderAndBounds(t *testing.T) {
	text := "第一条：本地规则不依赖任何外部模型或网络请求。\n第二条：所有打分特征都是确定性计算，多次运行结果一致。\n第三条：摘要会按原文顺序输出，不会打乱句子先后。\n第四条：中文摘要控制在约一百一十个字以内，最多四句。\n第五条：英文摘要控制在六十五词以内，句子用空格连接。\n第六条：相同的输入无论跑多少次，都应该得到完全相同的输出。"
	first := localsummary.Summarize(text, "本地摘要规则")
	require.NotEmpty(t, first)
	require.LessOrEqual(t, len([]rune(first)), 160)
	// 原文顺序：各选中句在原文中的位置递增。
	prev := -1
	for _, part := range strings.Split(first, "。") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		idx := strings.Index(text, part)
		require.Greater(t, idx, prev, "summary sentences must follow original order: %q", first)
		prev = idx
		require.LessOrEqual(t, strings.Count(first, part), 1)
	}
	for i := 0; i < 3; i++ {
		require.Equal(t, first, localsummary.Summarize(text, "本地摘要规则"))
	}

	title := "本地摘要规则优化"
	body := "<p>这次优化统一了清洗流程，并补充了噪声过滤与 MMR 去冗余。</p><p>列表摘要会从正文选出最有信息量的一句。</p>"
	b1 := localsummary.Brief(title, body, "zh-CN")
	require.NotEmpty(t, b1)
	for i := 0; i < 3; i++ {
		require.Equal(t, b1, localsummary.Brief(title, body, "zh-CN"))
	}
}

func TestBriefPricesAndRealSamples(t *testing.T) {
	// Earth Live Wallpaper：降价信息不丢，标题里的平台标签已清理。
	got := localsummary.Brief("「降价」-「macOS」Earth Live Wallpaper", "<p>原价：¥15.00 -> 现价：¥8.00 平台：macOS Turn your Desktop to a splendid live wallpaper.</p>", "zh-CN")
	require.Equal(t, "Earth Live Wallpaper：原价 ¥15.00 → 现价 ¥8.00", got)

	// BiliMusic 开头指代句降权，选到命名介绍句。
	body := "<p>今天给大家推荐一个开源项目。</p><p>BiliMusic：一个优雅的第三方哔哩哔哩音乐播放器，让你以更好的方式聆听 B 站收藏的音乐。</p><p>这也是一个由 AI 辅助开发的开源项目，展示了人工智能在现代软件开发中的应用。</p>"
	got = localsummary.Brief("BiliMusic: 开源的 macOS 桌面程序，优雅的第三方哔哩哔哩音乐播放器，支持歌词显示与歌单同步", body, "zh-CN")
	require.Contains(t, got, "BiliMusic")
	require.Contains(t, got, "音乐播放器")

	// 纯祝福标题+祝福正文不生成摘要。
	require.Equal(t, "", localsummary.Brief("祝大家圣诞快乐", "祝大家圣诞快乐，愿新的一年平安喜乐。", "zh-CN"))
}
