package localsummary

import (
	"math"
	"regexp"
	"strings"
	"unicode"
)

const (
	briefZhTargetRunes = 56
	briefEnTargetWords = 25
)

var (
	githubRepoRe      = regexp.MustCompile(`(?i)github\.com/[A-Za-z0-9_.-]+/([A-Za-z0-9_.-]+)`)
	quotedNameRe      = regexp.MustCompile(`[「『“]([^」』”]{2,30})[」』”]`)
	latinLeadRe       = regexp.MustCompile(`^([A-Z][A-Za-z0-9.+#_-]*(?:\s+[A-Z][A-Za-z0-9.+#_-]*)?)`)
	capitalBeforeIsRe = regexp.MustCompile(`([A-Z][A-Za-z0-9.+#_-]*(?:\s+[A-Z][A-Za-z0-9.+#_-]*)?)\s*(?:是款|是一款|是一个|是个|是| is an? )`)
	latinWordRe       = regexp.MustCompile(`[A-Za-z][A-Za-z0-9.+#_-]{1,}`)
	zhNameRecRe       = regexp.MustCompile(`(?:推荐|安利|分享)(?:一款|一个|个)?(?:叫|名为)?[「“]?([\p{Han}A-Za-z0-9._-]{2,16})[」”]?`)
	leadingTagRe      = regexp.MustCompile(`^[「『【\[(][^」』】\])]{1,16}[」』】\])]\s*[-–—|｜:：·]?\s*`)
	noiseTitleRe      = regexp.MustCompile(`(?i)^\[?\s*(?:video\s+)?(?:sticker|image|img|gif|video|photo|picture|图片|视频|表情|无标题)\s*\]?$`)
	urlOrHandleRe     = regexp.MustCompile(`(?i)(https?://|www\.|@[A-Za-z0-9_]{2,})`)
	actionWordRe      = regexp.MustCompile(`(?i)(新增|修复|更新|发布|支持|减少|提升|改为|漏洞|按需|版本|曝出|升级|功能|重写|迁移|优化|适配|开源)\b?|v\d+\.\d+`)
	footerSentenceRe  = regexp.MustCompile(`^(获取|下载|购买|领取|访问|点击|限免地址|官网地址|项目地址|源码地址|安装方式|来源|原文|作者|编辑|申请|体验)`)
	repoNotSoftwareRe = regexp.MustCompile(`(?i)(notes?|awesome|guide|tutorial|course|learning|docs|book|list|cheatsheet|examples?|interview|roadmap)`)
	metaSentenceRe    = regexp.MustCompile(`(?i)(评价[：:]|是否支持中文|暂无评价)`)
	titleSiteSuffixRe = regexp.MustCompile(`(?i)\s+[-–—|｜]\s+(?:少数派(?:\s*Matrix)?|小众软件|效率火箭|IT之家|爱范儿|cnBeta|Solidot|Hacker News|阮一峰的网络日志|知乎|微博|豆瓣|36氪|sspai|AppSo|APPSO|极客公园|量子位|机器之心)\s*$`)

	// 纯版本号 / 纯日期标题（或句子）：没有信息量，不应当最佳句。
	versionOnlyRe = regexp.MustCompile(`(?i)^(?:release|version|版本|更新|更新日志|changelog)?\s*v?\d+(?:\.\d+){1,3}(?:\s*(?:更新|发布|release|版本|build)?\s*(?:\([^)]*\)|（[^）]*）|\[[^\]]*\])?)?$`)
	dateOnlyRe    = regexp.MustCompile(`^(?:\d{4}\s*年\s*)?\d{1,2}\s*月\s*\d{1,2}\s*[日号](?:\s*(?:周|星期)[一二三四五六日天])?\s*(?:读报|早报|晚报|简报|资讯快读|快讯|日报|周报)?\s*(?:[！!：:，,]\s*(?:一切美好.*|早安.*|早上好.*))?[：:！!\s]*$`)
	// labeledVersionRe 命中「后端: 2.46.0」「版本 v1.2.3」这类只有标签+版本号的元信息行。
	labeledVersionRe = regexp.MustCompile(`(?i)^(?:后端|前端|服务端|客户端|服务|版本|版本号|version|build|release|app|ios|android|macos|windows|linux)\s*[:：]?\s*v?\d+(?:\.\d+)+(?:[\w.+-]*)\s*$`)

	// 正文开头粘连的栏目名 / 来源前缀。
	columnHeadRe   = regexp.MustCompile(`^(?:一觉醒来发生了什么|一觉醒来|资讯快读|新闻早报|每日早报|每日简报|今日简报|今日要闻|早间新闻|早报|晚报|读报)(?:\s*[：:！!，,·|\-—]\s*|\s+)?|^快讯\s*[：:！!]\s*`)
	outletPrefixRe = regexp.MustCompile(`^(?:界面新闻|央视新闻|央视财经|央视网|澎湃新闻|新华社|人民日报|环球时报|环球网|财新网?|第一财经|新浪财经|网易新闻|腾讯新闻|凤凰网|36氪|IT之家|爱范儿|少数派|极客公园|量子位|机器之心|观察者网|中国新闻网|中新网|证券时报|每日经济新闻|经济观察报|南方都市报|新京报|北京日报|解放日报|文汇报|光明日报|科技日报|华尔街见闻|虎嗅|钛媒体|品玩)(?:\s*(?:消息|报道|讯))?\s*[：:]?\s*`)

	// priceSummaryRe 命中「原价 ¥15.00 -> 现价 ¥8.00」这类降价摘要。
	priceSummaryRe = regexp.MustCompile(`原价\s*[:：]?\s*([¥￥$]?)\s*([\d.]+)[\s\S]{0,24}?(现价|降至|降到)\s*[:：]?\s*([¥￥$]?)\s*([\d.]+)`)

	// definitionRe 命中「是什么 / 能做什么」的常见表达。
	definitionRe = regexp.MustCompile(`(?i)(是(一款|一个|款|个|开源的?|免费的?)?|用于|用来|可以|能让|能帮|帮助|提供|自动|无需|不用|一键|让你|直接把|is a|is an|helps|lets|designed to|built for|works with|allows)`)
	functionRe   = regexp.MustCompile(`(?i)(支持|功能|同步|导入|导出|管理|下载|上传|编辑|提醒|翻译|搜索|过滤|订阅|备份|生成|识别|剪辑|播放|扫描|部署|自托管|免登录|离线|本地|开源|免费|插件|扩展|多平台|批量|终端|监控|文件|加密|会话|远程|连接|推送|采集|抓取|签到|代理|容器|虚拟化|运行|integration|support|manage|sync|export|import|search|offline|local|open.?source|plugin|extension|backup|download|edit|notify|translate|filter)`)
	priceRe      = regexp.MustCompile(`(?i)(原价|现价|降到|降至|限免|打折|优惠|折扣|免费|¥|￥|\$|discount|free|pricing|price)`)
	// promoFluffRe 营销感叹句 / 与功能无关的开头。
	promoFluffRe = regexp.MustCompile(`^(艾玛|天哪|哇|震惊|绝了|注意|重要|重磅|突发|好消息|OMG|Wow|Breaking)`)
)

var softwareSignals = []struct {
	word   string
	weight float64
}{
	{"github.com/", 4},
	{"开源", 2.5}, {"open source", 2.5}, {"self-hosted", 2.5}, {"自托管", 2},
	{"app", 1.5}, {"应用", 1.2}, {"工具", 1.5}, {"插件", 1.5}, {"扩展", 1.5},
	{"客户端", 1.5}, {"软件", 1.5}, {"脚本", 1.5}, {"cli", 1.2}, {"命令行", 1.2},
	{"macos", 1.2}, {"windows", 1.2}, {"linux", 1.2}, {"ios", 1}, {"android", 1},
	{"浏览器", 1}, {"菜单栏", 1}, {"chrome", 1}, {"safari", 1}, {"docker", 1},
	{"限免", 1.5}, {"降价", 1.2}, {"原价", 1.2}, {"免费", 1}, {"version", 0.6},
}

var genericNames = map[string]struct{}{
	"推荐": {}, "分享": {}, "安利": {}, "开源": {}, "免费": {}, "工具": {}, "软件": {}, "应用": {},
	"插件": {}, "扩展": {}, "客户端": {}, "每日": {}, "今日": {}, "最新": {}, "更新": {}, "发布": {},
	"限免": {}, "降价": {}, "优惠": {}, "一款": {}, "一个": {}, "这款": {}, "这个": {}, "我们": {},
	"大家": {}, "苹果": {}, "谷歌": {}, "微软": {}, "腾讯": {}, "app": {}, "the": {}, "this": {},
	"new": {}, "best": {}, "top": {}, "how": {}, "why": {}, "show hn": {}, "github": {}, "release": {},
	"update": {}, "tool": {}, "tools": {}, "software": {}, "free": {}, "review": {}, "weekly": {},
	"rust": {}, "go": {}, "python": {}, "javascript": {}, "ai": {}, "rss": {}, "pve": {}, "openwrt": {},
	"macos": {}, "windows": {}, "linux": {}, "ios": {}, "android": {}, "browser": {}, "chrome": {}, "safari": {},
	"游戏": {}, "课程": {}, "笔记": {}, "教程": {}, "新闻": {}, "测评": {}, "体验": {},
}

// Brief 生成条目列表用的一句话摘要（不依赖模型）：
//   - 识别到软件/工具推荐：提取软件名 + 用途/核心功能（"X：做什么 + 关键功能"）；
//   - 其余：清洗噪声后从正文选最像"中心句"的一句，标题只在正文没有可用句子时兜底。
//
// language 目前只用来兜底判断 zh/en；实际按正文/标题语言输出（本地算法不翻译）。
func Brief(title, text, language string) string {
	rawTitle := CleanText(title)
	body := CleanText(text)
	if strings.TrimSpace(rawTitle) == "" && strings.TrimSpace(body) == "" {
		return ""
	}
	titleClean := cleanTitle(rawTitle)

	zh := isChineseText(titleClean + " " + body)
	if !zh && strings.HasPrefix(strings.ToLower(strings.TrimSpace(language)), "zh") && containsHan(titleClean+body) {
		zh = true
	}
	// 正文和标题常常完全一样（社交帖），重复内容只留一份。
	if titleClean != "" && body != "" {
		b := strings.TrimSpace(body)
		if b == strings.TrimSpace(rawTitle) || b == strings.TrimSpace(titleClean) || normalizeCompare(b) == normalizeCompare(titleClean) {
			body = ""
		}
	}
	if titleClean == "" && strings.TrimSpace(body) == "" {
		return ""
	}
	// 标题只是 URL / 邮箱占位且没有正文：返回空，不再输出 URL。
	if titleClean == "" && isEntirelyNoise(body) {
		return ""
	}
	// 只有标题：保留“一条内容只有标题”的语义，返回标题本身。
	if strings.TrimSpace(body) == "" {
		if titleClean == "" {
			return ""
		}
		if ts := splitSentences(titleClean); len(ts) > 0 {
			return trimBrief(cleanSentence(ts[0]), zh)
		}
		return trimBrief(cleanSentence(titleClean), zh)
	}

	weakTitle := isWeakTitle(titleClean)
	sentences := collectBodySentences(body)

	// 软件/工具推荐专用路径（保持名称 + 用途/功能行为，不推倒）。
	if titleClean != "" && scoreSoftwareSignals(titleClean+" "+rawTitle+" "+body) >= 2.5 {
		if name := extractSoftwareName(titleClean, body); name != "" {
			if direct := softwareTitleBrief(titleClean, name, zh); direct != "" {
				return direct
			}
			if price := extractPriceSummary(titleClean, body); price != "" {
				display := name
				if isValidSoftwareName(titleClean) && runeLen(titleClean) <= 24 && !strings.ContainsAny(titleClean, "：:。！？!?") {
					display = titleClean
				}
				sep := "："
				if !zh {
					sep = ": "
				}
				return trimBrief(display+sep+price, zh)
			}
			if desc := pickSoftwareDescription(name, sentences, titleClean); desc != "" {
				if brief := composeSoftwareBrief(name, desc, zh); brief != "" {
					return trimBrief(brief, zh)
				}
			}
		}
	}

	if len(sentences) == 0 {
		// 正文只有版本壳/被过滤光：标题本身可用（非弱标题）仍退回标题；纯噪声返回空。
		if titleClean != "" && (!isWeakTitle(titleClean) || !isEntirelyNoise(body)) {
			return trimBrief(cleanSentence(titleClean), zh)
		}
		return ""
	}

	// 社交帖标题常是正文首句的截断版：直接用正文首句，信息更完整。
	if !weakTitle && titleClean != "" {
		titleFirst := titleClean
		if ts := splitSentences(titleClean); len(ts) > 0 {
			titleFirst = cleanSentence(ts[0])
		}
		tn := strings.TrimRight(normalizeCompare(titleFirst), ".…")
		bn := normalizeCompare(sentences[0])
		// 标题被截断时（正文首句比标题更完整，或标题是正文首句的延长）直接采用正文首句；
		// 正文首句与标题完全相同则走通用路径，由后续候选句给出信息。
		truncatedDup := (runeLen(bn) > runeLen(tn) && strings.HasPrefix(bn, tn)) ||
			(runeLen(bn) < runeLen(tn) && runeLen(bn) >= 16 && strings.HasPrefix(tn, bn))
		if runeLen(tn) >= 16 && truncatedDup {
			out := stripRepeatedTitlePrefix(titleClean, sentences[0])
			return trimBrief(cleanSentence(out), zh)
		}
	}

	// 通用：抽取式选中心句（只用正文候选，标题仅在无可用句时兜底）。
	titleTokens := tokenize(titleClean)
	titleNorm := normalizeCompare(titleClean)
	doc := analyzeDocument(sentences, titleTokens, "", zh)
	best := ""
	bestScore := -1.0
	bestNonTitle := ""
	bestNonTitleScore := -1.0
	for i, s := range sentences {
		score := doc.scores[i]
		// 适度的句首偏好：列表/更新日志的首条通常信息最集中（指数衰减，下限 0.55）。
		decay := math.Pow(0.92, float64(i))
		if decay < 0.55 {
			decay = 0.55
		}
		score *= decay
		norm := normalizeCompare(s)
		titleLike := titleNorm != "" && norm != "" && (norm == titleNorm || strings.Contains(titleNorm, norm))
		if titleLike {
			// 与标题重复/是标题截断的句子降权，尽量换正文第二候选。
			score *= 0.35
		}
		if urlOrHandleRe.MatchString(s) {
			score *= 0.3
		}
		if footerSentenceRe.MatchString(s) {
			score *= 0.1
		}
		if metaSentenceRe.MatchString(s) {
			score *= 0.3
		}
		if isVersionOrDateOnly(s) {
			score *= 0.15
		}
		if promoFluffRe.MatchString(s) {
			score *= 0.5
		}
		if score > bestScore {
			bestScore = score
			best = s
		}
		if !titleLike && score > bestNonTitleScore {
			bestNonTitleScore = score
			bestNonTitle = s
		}
	}
	if bestNonTitle != "" {
		best = bestNonTitle
	}
	if best == "" {
		best = titleClean
	}
	if strings.TrimSpace(best) == "" {
		return ""
	}
	out := cleanSentence(best)
	out = strings.TrimSpace(stripRepeatedTitlePrefix(titleClean, out))
	if out == "" {
		if titleClean == "" {
			return ""
		}
		return trimBrief(titleClean, zh)
	}
	return trimBrief(out, zh)
}

// extractPriceSummary 从标题/正文提取「原价 X → 现价 Y」这类降价信息（只保留价格本身，不掺营销话术）。
func extractPriceSummary(title, body string) string {
	for _, src := range []string{body, title} {
		if m := priceSummaryRe.FindStringSubmatch(src); len(m) == 6 {
			label := m[3]
			if label == "降至" || label == "降到" {
				label = "现价"
			}
			return "原价 " + m[1] + m[2] + " → " + label + " " + m[4] + m[5]
		}
	}
	return ""
}

func isWeakTitle(title string) bool {
	t := strings.TrimSpace(title)
	if t == "" {
		return true
	}
	if noiseTitleRe.MatchString(t) || isVersionOrDateOnly(t) {
		return true
	}
	if isEntirelyNoise(t) {
		return true
	}
	// 标题以 URL 开头或只有 URL 的（cleanTitle 后通常已空）
	return isURLOnly(t)
}

func isVersionOrDateOnly(s string) bool {
	t := strings.TrimSpace(s)
	if t == "" {
		return false
	}
	return versionOnlyRe.MatchString(t) || dateOnlyRe.MatchString(t) || labeledVersionRe.MatchString(t)
}

// collectBodySentences 从正文切出候选句：清洗、剥离栏目/来源前缀、去噪、去重。
func collectBodySentences(body string) []string {
	raw := splitSentences(body)
	out := make([]string, 0, len(raw))
	seen := make(map[string]struct{}, len(raw))
	for _, s := range raw {
		s = stripColumnPrefix(s)
		s = cleanSentence(s)
		if runeLen(s) < 6 {
			continue
		}
		if isNoiseSentence(s) || isVersionOrDateOnly(s) {
			continue
		}
		key := normalizeCompare(s)
		if key == "" {
			continue
		}
		if _, ok := seen[key]; ok {
			continue
		}
		seen[key] = struct{}{}
		out = append(out, s)
	}
	return out
}

// stripColumnPrefix 剥离正文开头粘连的栏目名/来源前缀（「一觉醒来发生了什么」「界面新闻」）。
// 只在剩余内容足够长且不是以系词开头时才剥离，无法可靠判断时不硬拆。
func stripColumnPrefix(s string) string {
	s = strings.TrimSpace(s)
	for i := 0; i < 2; i++ {
		loc := columnHeadRe.FindStringIndex(s)
		if loc == nil || loc[1] == 0 {
			break
		}
		rest := strings.TrimSpace(s[loc[1]:])
		if runeLen(rest) < 8 || startsWithCopula(rest) {
			break
		}
		s = rest
	}
	if loc := outletPrefixRe.FindStringIndex(s); loc != nil && loc[1] > 0 {
		rest := strings.TrimSpace(s[loc[1]:])
		if runeLen(rest) >= 8 && !startsWithCopula(rest) {
			s = rest
		}
	}
	return s
}

func startsWithCopula(s string) bool {
	for _, p := range []string{"是", "为", "的", "与", "和", "等", "将", "已", "曾", "称", "表示", "否认", "回应", "宣布"} {
		if strings.HasPrefix(s, p) {
			return true
		}
	}
	return false
}

// stripRepeatedTitlePrefix 处理「标题 标题｜正文」式重复：保留一份标题。
func stripRepeatedTitlePrefix(title, s string) string {
	title = strings.TrimSpace(title)
	s = strings.TrimSpace(s)
	if title == "" || s == "" {
		return s
	}
	lowerTitle := strings.ToLower(title)
	if !strings.HasPrefix(strings.ToLower(s), lowerTitle) {
		return s
	}
	rest := s[len(title):]
	trimmed := strings.TrimLeft(rest, " \t｜|:：-–—,，、•·")
	if !strings.HasPrefix(strings.ToLower(trimmed), lowerTitle) {
		return s
	}
	afterSecond := trimmed[len(title):]
	if runeLen(strings.TrimLeft(afterSecond, " \t｜|:：-–—,，、•·")) < 4 {
		return s
	}
	return strings.TrimSpace(title + afterSecond)
}

func cleanTitle(raw string) string {
	s := strings.TrimSpace(CleanText(raw))
	if s == "" {
		return ""
	}
	if isURLOnly(s) {
		return ""
	}
	s = stripEmoji(s)
	// 剥离开头的标签/装饰：🖼 ▎ /「降价」-「macOS」/ #tag / emoji。
	for {
		next := strings.TrimSpace(leadingTagRe.ReplaceAllString(s, ""))
		next = strings.TrimSpace(strings.TrimLeft(next, "#｜|▎ •·-–—"))
		if next == s {
			break
		}
		s = next
	}
	s = strings.TrimLeftFunc(s, func(r rune) bool {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return false
		}
		return !unicode.Is(unicode.Han, r)
	})
	s = strings.TrimSpace(strings.TrimLeft(s, "#｜|▎ "))
	s = strings.TrimSpace(strings.Trim(s, "\"'“”‘’"))
	s = strings.TrimSpace(spaceRe.ReplaceAllString(s, " "))
	s = strings.TrimSpace(titleSiteSuffixRe.ReplaceAllString(s, ""))
	if noiseTitleRe.MatchString(strings.TrimSpace(s)) || isURLOnly(s) {
		return ""
	}
	return s
}

func cleanSentence(s string) string {
	s = strings.TrimSpace(CleanText(s))
	// 社交帖里的 #话题标签 不属于中心句内容（保留 C# 这类词内 # 与 #123 编号引用）。
	if strings.HasPrefix(s, "#") || strings.Contains(s, " #") {
		s = strings.TrimSpace(stripHashtags(s))
	}
	s = stripEmoji(s)
	s = strings.TrimLeftFunc(s, func(r rune) bool {
		if unicode.IsLetter(r) || unicode.IsDigit(r) || unicode.Is(unicode.Han, r) {
			return false
		}
		return true
	})
	s = strings.TrimSpace(spaceRe.ReplaceAllString(s, " "))
	if runeLen(s) > 220 {
		s = trimAtClause(s, 220)
	}
	return s
}

func normalizeCompare(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	replacer := strings.NewReplacer(" ", "", "\n", "", "\t", "", "，", "", ",", "", "。", "", ".", "", "：", "", ":", "", "！", "", "!", "", "？", "", "?", "", "…", "", "、", "")
	return replacer.Replace(s)
}

func scoreSoftwareSignals(text string) float64 {
	lower := strings.ToLower(text)
	var score float64
	for _, sig := range softwareSignals {
		if strings.Contains(lower, sig.word) {
			score += sig.weight
		}
	}
	return score
}

func isValidSoftwareName(name string) bool {
	name = strings.TrimSpace(strings.Trim(name, "\"'“”‘’「」『』《》()（）[]【】:：,，.。!！?？|-—–"))
	if runeLen(name) < 2 || runeLen(name) > 30 {
		return false
	}
	lower := strings.ToLower(name)
	if _, ok := genericNames[lower]; ok {
		return false
	}
	if isDigitsOnly(lower) {
		return false
	}
	return true
}

func extractSoftwareName(title, body string) string {
	// 1) 标题/正文里「Photo Breakout 是款…」「Tern 是…」这种最可靠的命名句。
	for _, src := range []string{title, body} {
		if m := capitalBeforeIsRe.FindStringSubmatch(src); len(m) == 2 {
			cand := strings.TrimSpace(m[1])
			if isValidSoftwareName(cand) && runeLen(cand) <= 24 {
				return cand
			}
		}
	}
	// 2) 标题里的明确引号名（跳过平台/泛词）。
	for _, m := range quotedNameRe.FindAllStringSubmatch(title, -1) {
		cand := strings.TrimSpace(m[1])
		if len(m) == 2 && isValidSoftwareName(cand) && (containsLatinOrDigit(cand) || runeLen(cand) <= 12) {
			if !strings.ContainsAny(cand, "。！？!?") {
				return cand
			}
		}
	}
	// 3) 标题开头的英文产品名（Photo Breakout / Meboki / PowerToys / GiliGili）。
	if m := latinLeadRe.FindStringSubmatch(title); len(m) == 2 {
		cand := strings.TrimSpace(m[1])
		if isValidSoftwareName(cand) && runeLen(cand) <= 24 {
			return cand
		}
	}
	// 4) 标题「X 是...」结构（中文名/带空格名兜底）。
	if idx := strings.Index(title, "是"); idx > 0 {
		cand := strings.TrimSpace(title[:idx])
		if isValidSoftwareName(cand) && runeLen(cand) <= 24 && !strings.ContainsAny(cand, "，,。！？!?") {
			return stripOuterQuotes(cand)
		}
	}
	// 5) 标题分隔符前缀，如「墨块：…」「Thermo - 温度」。
	for _, sep := range []string{"：", ":", "｜", "|", " — ", " – ", " - "} {
		if idx := strings.Index(title, sep); idx > 0 {
			cand := strings.TrimSpace(title[:idx])
			if isValidSoftwareName(cand) && runeLen(cand) <= 24 && !strings.ContainsAny(cand, "，,。！？!?") {
				return stripOuterQuotes(cand)
			}
		}
	}
	// 6) 标题里的推荐句式
	if m := zhNameRecRe.FindStringSubmatch(title); len(m) == 2 && isValidSoftwareName(m[1]) {
		return stripOuterQuotes(m[1])
	}
	// 7) GitHub 仓库名（标题里没有产品名时兜底）
	for _, src := range []string{title, body} {
		if m := githubRepoRe.FindStringSubmatch(src); len(m) == 2 {
			name := strings.TrimSuffix(m[1], ".git")
			if isValidSoftwareName(name) && !repoNotSoftwareRe.MatchString(name) {
				return name
			}
		}
	}
	if m := latinWordRe.FindStringSubmatch(title); len(m) == 1 && isValidSoftwareName(m[0]) {
		return m[0]
	}
	return ""
}

func stripOuterQuotes(s string) string {
	return strings.TrimSpace(strings.Trim(s, "\"'“”‘’「」『』《》"))
}

func containsLatinOrDigit(s string) bool {
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') {
			return true
		}
	}
	return false
}

func pickSoftwareDescription(name string, sentences []string, title string) string {
	lowerName := strings.ToLower(name)
	lowerTitle := strings.ToLower(strings.TrimSpace(title))
	best := ""
	bestScore := -1.0
	for i, s := range sentences {
		trimmed := strings.TrimSpace(s)
		lower := strings.ToLower(trimmed)
		if runeLen(trimmed) < 8 {
			continue
		}
		if urlOrHandleRe.MatchString(trimmed) && len(sentences) > 1 {
			continue
		}
		if isNoiseSentence(trimmed) {
			continue
		}
		// 标题只有名字/版本更新而没有功能信息时，降低权重
		hasName := strings.Contains(lower, lowerName)
		isTitle := lower == lowerTitle
		score := 0.0
		if hasName {
			score += 1.2
		}
		if definitionRe.MatchString(trimmed) {
			score += 4
		}
		if matches := functionRe.FindAllString(trimmed, -1); len(matches) > 0 {
			n := len(matches)
			if n > 3 {
				n = 3
			}
			score += float64(n) * 0.9
		}
		if priceRe.MatchString(trimmed) {
			score += 1.2
		}
		if footerSentenceRe.MatchString(trimmed) {
			score -= 5
		}
		if actionWordRe.MatchString(trimmed) || strings.Contains(trimmed, "%") || strings.ContainsAny(trimmed, "0123456789") {
			score += 1.0
		}
		if promoFluffRe.MatchString(trimmed) {
			score -= 2
		}
		if anaphoraLeadRe.MatchString(trimmed) {
			score -= 1.0
		}
		if urlOrHandleRe.MatchString(trimmed) {
			score -= 3
		}
		if isVersionOrDateOnly(trimmed) {
			score -= 3
		}
		if isTitle {
			score += 0.6
			if !definitionRe.MatchString(trimmed) && !priceRe.MatchString(trimmed) {
				score -= 2.2
			}
		}
		if i == 0 && !isTitle {
			score += 0.3
		}
		l := runeLen(trimmed)
		if l > 14 && l < 90 {
			score += 0.8
		} else if l >= 110 && !priceRe.MatchString(trimmed) {
			score -= 2
		}
		if !hasName && !definitionRe.MatchString(trimmed) && !priceRe.MatchString(trimmed) {
			score -= 1.5
		}
		if score > bestScore {
			bestScore = score
			best = trimmed
		}
	}
	if bestScore < 1.2 {
		return ""
	}
	return cleanSentence(best)
}

// softwareTitleBrief 标题本身就是「Name：用途/更新点」且长度合适时，直接采用标题。
func softwareTitleBrief(title, name string, zh bool) string {
	t := strings.TrimSpace(title)
	if t == "" || runeLen(t) < 8 || runeLen(t) > briefZhTargetRunes {
		return ""
	}
	if strings.Contains(t, "...") || strings.Contains(t, "…") {
		return ""
	}
	if strings.HasPrefix(t, "#") || strings.Count(t, "#") >= 2 {
		return ""
	}
	lower := strings.ToLower(t)
	lowerName := strings.ToLower(name)
	hasName := strings.Contains(lower, lowerName)
	// PVE / PowerToys 这类简称：检查标题前部是否已有英文简称。
	if !hasName && zh {
		if m := latinWordRe.FindString(t); m != "" && runeLen(m) >= 2 {
			hasName = strings.Contains(lower, strings.ToLower(m))
		}
	}
	if !hasName {
		return ""
	}
	hasSeparator := false
	for _, sep := range []string{"：", ":", " - ", " – ", " — ", "｜", "|"} {
		if idx := strings.Index(t, sep); idx >= 0 {
			rest := strings.TrimSpace(t[idx+len(sep):])
			if runeLen(rest) >= 6 {
				hasSeparator = true
				break
			}
		}
	}
	if !hasSeparator && !actionWordRe.MatchString(t) {
		return ""
	}
	if zh {
		t = strings.Replace(t, ": ", "：", 1)
	}
	return trimBrief(t, zh)
}

func composeSoftwareBrief(name, desc string, zh bool) string {
	desc = strings.TrimSpace(cleanSentence(desc))
	desc = strings.TrimSpace(strings.TrimLeftFunc(desc, func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r) && !unicode.Is(unicode.Han, r)
	}))
	if desc == "" {
		return ""
	}
	// 去掉开头的「推荐/分享/介绍」等导语，避免变成「X：推荐 X ...」。
	desc = trimLeadingLeadIn(desc)
	// 若以 name 开头且带「是款/是」，做轻度改写：Name：用途 + 功能。
	lowerDesc := strings.ToLower(desc)
	lowerName := strings.ToLower(name)
	if strings.HasPrefix(lowerDesc, lowerName) {
		rest := strings.TrimSpace(desc[len(name):])
		rest = strings.TrimLeft(rest, "：: -—–")
		for _, prefix := range []string{"是一款", "是一个", "是款", "是个", "是"} {
			if strings.HasPrefix(rest, prefix) {
				rest = strings.TrimSpace(strings.TrimPrefix(rest, prefix))
				break
			}
		}
		if runeLen(rest) >= 8 {
			desc = rest
		}
	}
	desc = strings.TrimSpace(stripEmoji(cleanSentence(desc)))
	if desc == "" {
		return ""
	}
	if zh {
		return name + "：" + desc
	}
	return name + ": " + desc
}

func trimLeadingLeadIn(s string) string {
	for _, prefix := range []string{"推荐：", "推荐:", "推荐 ", "分享：", "分享:", "分享 ", "介绍：", "介绍:", "介绍 "} {
		if strings.HasPrefix(s, prefix) {
			s = strings.TrimSpace(strings.TrimPrefix(s, prefix))
		}
	}
	return s
}

// trimBrief 本地摘要的收束长度：中文 ≤56 字、英文 ≤25 词；
// 按词/数字/标点边界切，不在英文单词或数字中间截断，截断时补 …（在预算内）并去掉结尾悬空虚词。
func trimBrief(s string, zh bool) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	// 按待裁剪文本本身的语言选预算：中文标题 + 英文正文的条目里，英文句子按 25 词收束。
	if zh && !isChineseText(s) {
		zh = false
	} else if !zh && isChineseText(s) && containsHan(s) {
		zh = true
	}
	if zh {
		return trimBriefZh(s, briefZhTargetRunes)
	}
	return trimBriefEn(s, briefEnTargetWords)
}

func trimBriefZh(s string, limit int) string {
	runes := []rune(s)
	if len(runes) <= limit {
		return s
	}
	max := limit - 1 // 预留一个 … 的位置
	head := runes[:max]
	// 1) 优先断在句末标点（完整句子，不需要省略号）。
	for i := len(head) - 1; i >= max*6/10; i-- {
		switch head[i] {
		case '。', '！', '？', '!', '?':
			return strings.TrimSpace(string(head[:i+1]))
		}
	}
	// 2) 其次断在逗号/分号/冒号/顿号处。
	for i := len(head) - 1; i >= max*65/100; i-- {
		switch head[i] {
		case '，', ',', '；', ';', '：', ':', '、':
			cand := stripDanglingZh(string(head[:i]))
			if runeLen(cand) >= 8 {
				return cand + "…"
			}
		}
	}
	// 3) 硬截断：不切一半英文单词或数字。
	cut := max
	for cut > 0 && cut < len(runes) && isWordRune(runes[cut-1]) && isWordRune(runes[cut]) {
		cut--
	}
	if cut < max*2/3 {
		cut = max // 退得太远（超长 token）时接受按 rune 切
	}
	out := stripDanglingZh(string(runes[:cut]))
	if out == "" {
		return ""
	}
	return out + "…"
}

func trimBriefEn(s string, limit int) string {
	words := strings.Fields(s)
	if len(words) <= limit {
		return s
	}
	cut := words[:limit]
	for len(cut) > 0 && isDanglingEnWord(cut[len(cut)-1]) {
		cut = cut[:len(cut)-1]
	}
	if len(cut) == 0 {
		cut = words[:limit]
	}
	out := strings.TrimRight(strings.Join(cut, " "), ",;:-—–")
	if out == "" {
		return ""
	}
	if !strings.HasSuffix(out, ".") && !strings.HasSuffix(out, "!") && !strings.HasSuffix(out, "?") {
		out += "…"
	}
	return out
}

func isWordRune(r rune) bool {
	if unicode.IsLetter(r) || unicode.IsDigit(r) {
		return true
	}
	switch r {
	case '.', '_', '-', '+', '#', '@', '/', '%', '&':
		return true
	}
	return false
}

var zhDanglingSuffixes = []string{
	"以及", "并且", "或者", "但是", "因为", "所以", "如果", "然后", "而且", "不过", "同时",
	"的", "了", "和", "与", "及", "或", "是", "在", "对", "将", "把", "被", "而", "但", "并", "且",
	"让", "给", "为", "向", "从", "到", "之", "于", "等", "、", "，", "：", "；", ",", ":", ";",
}

func stripDanglingZh(s string) string {
	s = strings.TrimSpace(s)
	for {
		trimmed := false
		for _, suf := range zhDanglingSuffixes {
			if strings.HasSuffix(s, suf) && runeLen(s) > runeLen(suf)+4 {
				s = strings.TrimSpace(strings.TrimSuffix(s, suf))
				trimmed = true
				break
			}
		}
		if !trimmed {
			break
		}
	}
	return strings.TrimRight(s, " \t-–—")
}

var enDanglingWords = map[string]struct{}{
	"and": {}, "or": {}, "but": {}, "of": {}, "to": {}, "the": {}, "a": {}, "an": {}, "in": {}, "on": {},
	"at": {}, "for": {}, "with": {}, "by": {}, "from": {}, "as": {}, "is": {}, "are": {}, "was": {}, "were": {},
	"be": {}, "that": {}, "which": {}, "who": {}, "this": {}, "these": {}, "those": {}, "its": {}, "their": {},
	"his": {}, "her": {}, "our": {}, "your": {}, "my": {}, "into": {}, "about": {}, "than": {}, "then": {}, "so": {},
	"if": {}, "when": {}, "while": {}, "because": {}, "although": {}, "though": {}, "over": {}, "under": {}, "between": {},
}

func isDanglingEnWord(w string) bool {
	w = strings.ToLower(strings.Trim(w, ",;:-—–"))
	_, ok := enDanglingWords[w]
	return ok
}
