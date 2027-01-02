package localsummary

import (
	"regexp"
	"strings"
	"unicode"
)

// 噪声规则集中在这里，Summarize（全文摘要）与 Brief（一句话摘要）共用同一套口径：
//   - 清洗阶段（text.go）：HTML 非正文块、Markdown 语法、零宽字符、裸 URL；
//   - 硬噪声（本文件）：整句丢弃——URL/邮箱占位、站点套话、互动/推广/署名、寒暄祝福、纯装饰；
//   - 软信号（summarize.go / brief.go）：在打分阶段降权（转折/指代开头、标题重复等）。

var (
	urlOnlySchemeRe = regexp.MustCompile(`(?i)^(?:https?://|ftp://|www\.)\S+$`)
	urlOnlyDomainRe = regexp.MustCompile(`(?i)^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*\.(?:com|net|org|cn|io|dev|app|xyz|edu|gov|co|me|cc|tv|ai|info|top|site|link|gg|to|ly|so|sh|jp|uk|de|fr|ru|tw|hk|ca|au|vip|club|tech|blog|news|moe|fun|pro|work|live|life|world|store)(?::\d+)?(?:[/?#]\S*)?$`)
	emailOnlyRe     = regexp.MustCompile(`^[\w.+-]+@[\w-]+(?:\.[\w-]+)+$`)

	// inlineURLRe 匹配句内裸 URL（Markdown 链接在清洗阶段已转为文本）。
	inlineURLRe = regexp.MustCompile(`(?i)(?:https?://|ftp://|www\.)[^\s<>"'，。；;、）)】\]」』]+`)
	// inlineEmailRe 匹配句内裸邮箱。
	inlineEmailRe = regexp.MustCompile(`[\w.+-]+@[\w-]+(?:\.[\w-]+)+`)

	// prefixNoiseRe 命中句首即整句丢弃：互动引导、阅读原文、来源署名、推广入口、页脚链接、注入提示词等。
	prefixNoiseRe = regexp.MustCompile(`(?i)^(?:` +
		`(?:点击|点此|点我)(?:这里|此处|此|查看|阅读|关注|领取|购买|报名|了解|进入|下载|获取|链接|原文)|` +
		`戳(?:这里|此处|我|一下)|阅读原文|查看全文|查看原文|原文地址|原文链接|关注我们|关注公众号|关注[「『“]|` +
		`扫码|长按(?:识别|扫码|关注|二维码|图片|下方)|订阅我们|欢迎订阅|欢迎关注|欢迎转发|欢迎留言|欢迎评论|` +
		`点个?在看|点个?赞|点赞关注|求点赞|点个?收藏|一键收藏|记得收藏|感谢.{0,12}(?:反馈|投稿|建议|issue)|谢谢大家|感谢大家|` +
		`分享到|转发到|分享给|相关阅读|推荐阅读|延伸阅读|拓展阅读|往期回顾|往期推荐|往期精彩|更多精彩|更多内容|阅读更多|继续阅读|` +
		`参考文献|参考资料|参考来源|引用来源|引用链接|免责声明|版权声明|版权归|商标声明|` +
		`限免地址|领取地址|官网入口|项目地址|源码地址|下载地址|购买地址|仓库地址|体验地址|演示地址|申请地址|获取地址|` +
		`投稿\s*[/／]\s*推荐|投稿[：:]|商务合作|广告合作|联系邮箱|联系我们|加入我们|` +
		`请务必在总结开头|你看到的内容可能由第三方|基于.{0,20}文章提炼总结|本文由.{0,30}(?:AI|人工智能).{0,10}生成|` +
		`(?:read more|click here|subscribe|follow us|sign up for|share this|related:|comments?\s*[：:]|join us|contact us)\b|` +
		`the post .+ appeared first on|text\s+version[：:]|permalink` +
		`)`)

	// creditNoiseRe 图片/配图署名。
	creditNoiseRe = regexp.MustCompile(`(?i)^(?:图源|图片来源|题图|封面图|封面图片|配图|插图|图片|图\s*/\s*文|图文|image(?:\s+credit)?|photo|photos|credit)\s*[：:]\s*`)

	// containsNoiseRe 命中句内任意位置即整句丢弃：站点套话、转载声明、互动/推广暗语、群组联系方式。
	containsNoiseRe = regexp.MustCompile(`(?i)(?:` +
		`最先出现在|本文首发|首发于|appeared first on|originally published|this post first appeared|` +
		`all rights reserved|copyright\s*©|©\s*\d{4}|未经授权(?:禁止|不得)|禁止转载|转载请注明|授权转载|` +
		`关注公众号|扫码关注|扫码领取|扫码加入|长按识别|长按关注|点个在看|点个赞|欢迎转发|欢迎留言|评论区见|下期再见|下次再见|` +
		`商务合作|广告合作|立即选购|立即购买|立即抢购|立即领取|点击领取|点击购买|点击报名|点击抢购|限时优惠|限时折扣|领取优惠券|` +
		`外卖红包|appeared first without|sponsored|follow us on|subscribe to our|sign up for our|share this post|` +
		`投稿\s*[/／]\s*推荐|quick rss|优惠码\s*[：:]|折扣码\s*[：:]|邀请码\s*[：:]|恰饭|联系推广|商务推广|频道互推|莅临合作|` +
		`承接.{0,8}(?:广告|推广|合作|互推)|(?:频道|群组|群).{0,4}(?:广告|推广|合作)|私聊联系|老板.{0,6}私聊|` +
		`遇到问题.{0,8}反馈|有问题.{0,8}反馈|及时反馈|如遇问题|` +
		`倍率|拼车|合租|退款流|不玩低价|机场推荐|节点订阅|` +
		`群组\s*[：:]?\s*@|频道\s*[：:]?\s*@|邮箱\s*[：:]?\s*[\w.+-]+@|联系邮箱|telegram\s*群|tg\s*(?:群|频道)|qq群\s*[：:]?\s*\d` +
		`)`)

	// blessingRe 寒暄/祝福/空泛收尾（整句不当摘要；只有标题的帖子仍保留标题兜底）。
	blessingRe = regexp.MustCompile(`(?i)^(?:` +
		`祝(?:你|您|大家|各位|朋友|所有|天下|每个|每一个|新的一年|新年|元旦|圣诞|春节|节日|周末|早日|願|一切|福)|` +
		`祝福(?:大家|你|您|各位)?|` +
		`願(?:你|您|大家|各位|一切)|愿(?:你|您|大家|各位|所有|每一个|一切|新的一|每个)|` +
		`恭祝|顺祝|在此祝|衷心祝|衷心祝愿|` +
		`新年快乐|元旦快乐|圣诞快乐|春节快乐|节日快乐|周末愉快|早安|晚安|午安|` +
		`谢谢阅读|感谢阅读|感谢观看|谢谢观看|感谢支持|谢谢支持|` +
		`欢迎订阅|下次再见|下期再见|我们下期|明天见|再会|` +
		`wish(?:es|ing)?\s+(?:you|everyone)|may\s+you|happy\s+(?:new\s+year|holidays?|christmas|weekend|day)|merry\s+christmas|` +
		`thanks?\s+(?:you\s+)?for\s+(?:reading|watching|listening)|stay\s+tuned|see\s+you\s+(?:next|soon)` +
		`)`)

	// fillerRe 无信息量的过场/免责/引导句。
	fillerRe = regexp.MustCompile(`(?i)^(?:` +
		`这个就不做过多的?介绍|这里就不做过多|不再赘述|话不多说|直接上图|详见下文|以下为正文|正文如下|以下内容|` +
		`点击查看详情|更多内容请|详情请见|本文共计|字数统计|戳这里|本文约\d+字|预计阅读|阅读本文约|本文约\d+分钟|` +
		`未经允许不得|转载请注明出处` +
		`)`)

	// tailChromeRes 句尾站点套话：从标记处截断，前面若还有正文则保留。
	tailChromeRes = []*regexp.Regexp{
		regexp.MustCompile(`最先出现在`),
		regexp.MustCompile(`本文首发于?`),
		regexp.MustCompile(`首发于`),
		regexp.MustCompile(`(?i)appeared first on`),
		regexp.MustCompile(`(?i)originally published`),
		regexp.MustCompile(`(?i)this post first appeared`),
		regexp.MustCompile(`(?i)all rights reserved`),
		regexp.MustCompile(`(?i)copyright\s*©`),
		regexp.MustCompile(`©\s*\d{4}`),
		regexp.MustCompile(`原文链接`),
		regexp.MustCompile(`原文地址`),
		regexp.MustCompile(`本文来源`),
		regexp.MustCompile(`原标题`),
		regexp.MustCompile(`转载请注明`),
		regexp.MustCompile(`未经授权(?:禁止|不得)`),
		regexp.MustCompile(`本文由.{0,30}(?:授权|转载)`),
	}
)

// isURLOnly 判断文本是否只是 URL / 裸域名 / 邮箱占位，没有可读正文。
func isURLOnly(s string) bool {
	s = strings.TrimSpace(s)
	if s == "" {
		return false
	}
	s = strings.Trim(s, " \t\n()（）[]【】<>《》\"'“”‘’。，,；;：:！!？?、")
	if s == "" || strings.ContainsAny(s, " \t\n") {
		return false
	}
	return urlOnlySchemeRe.MatchString(s) || urlOnlyDomainRe.MatchString(s) || emailOnlyRe.MatchString(s)
}

// stripSiteChromeTail 截掉句尾的站点套话（「最先出现在效率火箭…」），返回截断后的句子与是否发生截断。
func stripSiteChromeTail(s string) (string, bool) {
	best := -1
	for _, re := range tailChromeRes {
		loc := re.FindStringIndex(s)
		if loc == nil || loc[0] == 0 {
			continue
		}
		if best < 0 || loc[0] < best {
			best = loc[0]
		}
	}
	if best < 0 {
		return s, false
	}
	out := strings.TrimRight(s[:best], " \t-–—|｜:：,，、")
	out = strings.TrimRight(out, "。.")
	return strings.TrimSpace(out), true
}

func isDecorativeOnly(s string) bool {
	for _, r := range s {
		if unicode.IsSpace(r) {
			continue
		}
		if unicode.IsLetter(r) || unicode.IsDigit(r) || unicode.Is(unicode.Han, r) {
			return false
		}
	}
	return true
}

// isNoiseSentence 整句级噪声判定（入参应已 normalizeSentence）。
func isNoiseSentence(s string) bool {
	s = strings.TrimSpace(s)
	if s == "" {
		return true
	}
	if isURLOnly(s) || isDecorativeOnly(s) {
		return true
	}
	if prefixNoiseRe.MatchString(s) || creditNoiseRe.MatchString(s) || containsNoiseRe.MatchString(s) {
		return true
	}
	if blessingRe.MatchString(s) {
		return true
	}
	if fillerRe.MatchString(s) && runeLen(s) <= 40 {
		return true
	}
	// 以冒号收尾的短句通常是「主要特点：」「This release lets:」这类列表引导语，不是完整信息。
	if (strings.HasSuffix(s, "：") || strings.HasSuffix(s, ":")) && runeLen(s) <= 60 {
		return true
	}
	return false
}

// isEntirelyNoise 判断一段（可能多行的）清洗后文本是否全部是噪声，没有任何可用内容。
func isEntirelyNoise(s string) bool {
	s = strings.TrimSpace(s)
	if s == "" {
		return true
	}
	for _, line := range strings.Split(s, "\n") {
		line = normalizeSentence(line)
		if line == "" {
			continue
		}
		if !isNoiseSentence(line) {
			return false
		}
	}
	return true
}
