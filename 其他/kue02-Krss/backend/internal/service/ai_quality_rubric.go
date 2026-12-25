package service

import (
	"fmt"
	"math"
	"strings"
)

// —— 质量打分的多维 rubric（issue #12） ——
//
// 打分标准不自己发明，直接采用成熟做法：
//
//  1. microsoft/LLM-Rubric（ACL 2024）https://arxiv.org/abs/2501.00274
//     —— 手工构造 rubric，把「文本质量」拆成多个维度，对每个维度单独让模型打分
//     （每个维度给一个 0..N-1 的等级分布），再合并成整体判断。采纳：多维拆分 + 每维有序行为锚点，
//     整体分由各维分加权得到，而不是让模型一次性给一个「玄学总分」。
//  2. promptfoo llm-rubric / LLM-as-a-judge 指南
//     https://www.promptfoo.dev/docs/configuration/expected-outputs/model-graded/llm-rubric/
//     https://www.promptfoo.dev/docs/guides/llm-as-a-judge/
//     —— 打分要求输出结构化 {reason, score, pass}；分级打分（graduated scoring）必须写清每档含义，
//     可用 weight 给不同断言加权。采纳：每档写行为锚点、输出强制 JSON（含理由 + 证据引文）、维度带权重。
//  3. chrisliu298/awesome-rubric-rewards 与 FreedomIntelligence/Awesome-Rubrics
//     https://github.com/chrisliu298/awesome-rubric-rewards
//     https://github.com/FreedomIntelligence/Awesome-Rubrics
//     —— rubric 把「模糊的偏好」拆成显式维度、评分规则与证据要求；证据要求能显著降低评委空口打分。
//     采纳：模型路径要求每维给 why + 全文级 evidence 引文。
//  4. Google Search 的「helpful content / E-E-A-T」信号
//     https://developers.google.com/search/docs/fundamentals/creating-helpful-content
//     —— 高质量内容看：投入 + 原创性（独家信息/一手经验）/ 写作技能 / 准确性，以及「Who-How-Why」；
//     低质是「搬运、二道贩子、为搜索而写」。采纳：信息价值、原创一手、可读性、标题正文一致、推广程度五维。
//
// 权重怎么定（合计 1.0）：
//   - 信息价值与密度 0.35：对「是否值得读」影响最大，且可被正文直接验证，给最高权重；
//   - 原创性与一手性 0.20：区分「独家实测」与「搬运/洗稿」的核心，但 RSS 常看不到原作者信息，略低于信息价值；
//   - 标题/正文一致性 0.15：标题党是读者最直接的踩坑来源；
//   - 可读性与结构 0.15：同等信息下影响读完率；
//   - 推广/软文程度 0.15（反向）：软文另有 isAd/noul 概率单独判定，这里只作为质量扣分项，因此不占大头，
//     避免和 isAd 重复计数。

// QualityDimension 一个 rubric 维度：有序行为锚点（第 i 个锚点 = 分数 i，0..len-1）+ 权重。
type QualityDimension struct {
	Key     string
	Label   string
	Weight  float64
	Anchors []string
	// Reverse：该维度分数越高代表「越差」（如推广程度），换算成质量分时需要取反。
	Reverse bool
}

// MaxScore 该维度的最高分（len(Anchors)-1）。
func (d QualityDimension) MaxScore() int { return len(d.Anchors) - 1 }

// 维度 key：落进 Details.weights / Details.dimensions，TypeSafe 里用作问题名。
const (
	qualityDimValue       = "value"
	qualityDimOriginality = "originality"
	qualityDimReadability = "readability"
	qualityDimRelevance   = "relevance"
	qualityDimPromotion   = "promotion"
)

// qualityRubricDimensions 质量打分 rubric：五维、统一 0..4 五档，权重合计 1.0。
// 这是全项目唯一的定义处，TypeSafe 路径与普通模型路径共用。
var qualityRubricDimensions = []QualityDimension{
	{
		Key:    qualityDimValue,
		Label:  "信息价值与密度",
		Weight: 0.35,
		Anchors: []string{
			"没有任何有效信息，纯情绪、口号或凑字数",
			"几乎全是泛泛而谈，偶尔一句有用",
			"有少量具体信息，但大量空话/常识复述",
			"大部分内容是具体的事实、数据或步骤，少量冗余",
			"信息密集且有可验证的事实/数据/步骤，几乎无水分",
		},
	},
	{
		Key:    qualityDimOriginality,
		Label:  "原创性与一手性",
		Weight: 0.20,
		Anchors: []string{
			"明显搬运、洗稿或机器批量生成，无原创成分",
			"以转述他人观点/新闻为主，几乎无自己的东西",
			"有部分自己的整理或评论，但主体仍来自二手材料",
			"以作者自己的整理/分析为主，有一定一手成分",
			"独家实测、亲历或原创研究，给出他人没有的信息",
		},
	},
	{
		Key:    qualityDimReadability,
		Label:  "可读性与结构",
		Weight: 0.15,
		Anchors: []string{
			"语句破碎、逻辑混乱，几乎无法阅读",
			"可勉强读懂，但结构混乱、错别字或排版问题多",
			"能读，结构一般，部分段落冗长或跳跃",
			"行文清楚、有基本结构（分段/小标题/条理），偶有小瑕疵",
			"结构清晰、表达精准流畅，读起来顺畅省力",
		},
	},
	{
		Key:    qualityDimRelevance,
		Label:  "标题/摘要与正文一致性",
		Weight: 0.15,
		Anchors: []string{
			"严重标题党，标题承诺的内容正文几乎没有",
			"标题明显夸大或偷换概念，正文货不对板",
			"标题与正文大体相关，但有夸张或蹭热点",
			"标题与正文基本一致，偶有轻微夸大",
			"标题与正文高度一致，标题如实概括了核心内容",
		},
	},
	{
		Key:     qualityDimPromotion,
		Label:   "推广/软文程度（越高越差）",
		Weight:  0.15,
		Reverse: true,
		Anchors: []string{
			"没有推广成分，纯粹表达或分享",
			"几乎看不出推广，至多顺带提及产品/课程",
			"有一定推广倾向，但不影响主体信息",
			"明显以推广为目的，信息为营销服务",
			"通篇带货/软文，核心是推销产品或引流",
		},
	},
}

// qualityRubricOverallLevels 整体档位（TypeSafe 的 quality 问题用它）：0..5 共 6 档。
// 这一档只是「整体印象」，用于与加权分取平均做校准（见 weightQualityScore）。
var qualityRubricOverallLevels = []string{
	"垃圾：无信息量，纯广告/洗稿/胡言乱语",
	"差：水贴或严重标题党，几乎不值得读",
	"偏低：有零星信息，但水分大",
	"中等：有可用信息，但也掺杂空话或推广",
	"良好：信息有价值、来源较一手，值得读",
	"优秀：干货密集、一手原创、表达清楚、无推广",
}

// qualityRubricVersion 写进 Details.rubric，方便以后回溯「这批分是哪版标准打的」。
const qualityRubricVersion = "krss-quality-rubric-v1"

// weightQualityScore 把各维分合成最终 0-100（rubric 标准的唯一换算公式）：
//   - 每维先归一化到 0..1（promotion 为反向维度，取 1 - x/4）；
//   - 加权求和 × 100 得 weighted（缺维度时权重按剩余维度归一）；
//   - 给了整体分 overall（0-100）时，最终 final = (weighted + overall) / 2 —— 整体档位由模型单独给，
//     和加权分取平均可抵消「逐维挑刺但整体好评」或「各维一般但整体惊艳」的偏差
//     （LLM-Rubric 型校准思路）；没给整体分时 final = weighted。
//   - **一个维度分都没有（len(scores)==0）但有整体分时，直接令 weighted = final = overall**：
//     此时加权分无从谈起，不能拿缺省的 weighted=0 去和整体分平均，否则整体分会被腰斩
//     （TypeSafe 真实响应常只答 category/quality、不给各维度分，曾因此把 68 分打成 34）。
func weightQualityScore(dims []QualityDimension, scores map[string]float64, overall *int) (weighted, final int) {
	weights, _ := rescaleQualityWeights(dims, scores)
	weightedF := 0.0
	for _, d := range dims {
		w, ok := weights[d.Key]
		if !ok {
			continue
		}
		maxScore := d.MaxScore()
		if maxScore <= 0 {
			continue
		}
		ratio := math.Max(0, math.Min(1, scores[d.Key]/float64(maxScore)))
		if d.Reverse {
			ratio = 1 - ratio
		}
		weightedF += w * ratio
	}
	weighted = clampQuality(int(math.Round(weightedF * 100)))
	final = weighted
	if overall != nil {
		if len(scores) == 0 {
			// 没有任何维度分：加权分无从谈起，直接采用整体分，避免被缺省的 weighted=0 腰斩。
			weighted = clampQuality(*overall)
			final = weighted
		} else {
			final = clampQuality(int(math.Round(float64(weighted+clampQuality(*overall)) / 2)))
		}
	}
	return weighted, final
}

// rescaleQualityWeights 按「实际给出了分的维度」归一权重：全部维度齐全时就是原权重；
// 缺维度时按剩余维度重新归一，避免缺一维就直接把总分拉低一截。
func rescaleQualityWeights(dims []QualityDimension, scores map[string]float64) (map[string]float64, float64) {
	total := 0.0
	for _, d := range dims {
		if _, ok := scores[d.Key]; ok {
			total += d.Weight
		}
	}
	if total <= 0 {
		return nil, 0
	}
	// 只有全部维度齐全时保持原权重；缺维度时按剩余维度权重归一，避免缺一维就直接拉低一半分。
	weights := make(map[string]float64, len(dims))
	for _, d := range dims {
		if _, ok := scores[d.Key]; ok {
			weights[d.Key] = d.Weight / total
		}
	}
	return weights, total
}

// sanitizeQualityDimensionScores 把模型给的维度分裁剪到 0..max，丢弃非有限值。
func sanitizeQualityDimensionScores(dims []QualityDimension, raw map[string]float64) map[string]float64 {
	out := make(map[string]float64, len(dims))
	for _, d := range dims {
		v, ok := raw[d.Key]
		if !ok || math.IsNaN(v) || math.IsInf(v, 0) {
			continue
		}
		if v < 0 {
			v = 0
		}
		if v > float64(d.MaxScore()) {
			v = float64(d.MaxScore())
		}
		out[d.Key] = v
	}
	return out
}

// qualityDimensionKeys 返回全部维度 key（按权重定义顺序）。
func qualityDimensionKeys() []string {
	keys := make([]string, 0, len(qualityRubricDimensions))
	for _, d := range qualityRubricDimensions {
		keys = append(keys, d.Key)
	}
	return keys
}

// qualityRubricPromptBlock 普通模型路径用的 rubric 文本（中文，与线上提示词一致）。
// 只从 qualityRubricDimensions / qualityRubricOverallLevels 生成，保证两条路径标准一致。
func qualityRubricPromptBlock() string {
	var b strings.Builder
	b.WriteString("评分维度（每维 0-4 分，只能取整数，按下列锚点打分）：\n")
	for _, d := range qualityRubricDimensions {
		fmt.Fprintf(&b, "- %s（key=%s，权重 %.2f%s）：\n", d.Label, d.Key, d.Weight, reverseNote(d))
		for i, anchor := range d.Anchors {
			fmt.Fprintf(&b, "  %d = %s\n", i, anchor)
		}
	}
	b.WriteString("最终分 weighted = Σ(维度分 / 4 × 权重) × 100（promotion 反向：用 1 - 维度分/4 参与计算），范围 0-100。\n")
	b.WriteString("证据：每个维度给出简短理由 why，并在 evidence 里给出 1-3 条原文引文（逐字摘自正文，不超过 80 字）。\n")
	return b.String()
}

func reverseNote(d QualityDimension) string {
	if d.Reverse {
		return "，反向：分越高越差"
	}
	return ""
}

// qualityEvidenceLimit evidence 最多保留条数 / 单条最大 rune 数（防模型贴整段正文）。
const (
	qualityEvidenceLimit     = 5
	qualityEvidenceRuneLimit = 160
)

// normalizeQualityEvidence 裁剪 evidence：去空白、去重、单条截断、限条数。
func normalizeQualityEvidence(raw []string) []string {
	out := make([]string, 0, len(raw))
	seen := make(map[string]struct{}, len(raw))
	for _, item := range raw {
		text := strings.TrimSpace(item)
		if text == "" {
			continue
		}
		text = truncateRunes(text, qualityEvidenceRuneLimit)
		if _, ok := seen[text]; ok {
			continue
		}
		seen[text] = struct{}{}
		out = append(out, text)
		if len(out) >= qualityEvidenceLimit {
			break
		}
	}
	return out
}

// dimensionDetailMap 把维度分复制成 Details.dimensions 用的普通 map。
func dimensionDetailMap(scores map[string]float64) map[string]float64 {
	out := make(map[string]float64, len(scores))
	for k, v := range scores {
		out[k] = v
	}
	return out
}
