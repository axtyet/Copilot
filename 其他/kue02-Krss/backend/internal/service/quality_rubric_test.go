package service_test

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

// —— 多维 rubric（issue #12）：TypeSafe 路径 ——

// qualityQuestion 请求体里单个问题的形状。
type rubricQuestion struct {
	Type         string      `json:"type"`
	Instructions string      `json:"instructions"`
	Criteria     interface{} `json:"criteria"`
}

// rubricTestCase 一次 JudgeQuality 调用要用的假 TypeSafe 服务器 + 断言。
// response 是 /v1/systemone 的响应体；captured 里会记下请求体的 questions / state。
type rubricCase struct {
	name     string
	title    string
	content  string
	response string
	check    func(t *testing.T, score *service.QualityScore, questions map[string]rubricQuestion, state map[string]any)
}

// runRubricCase 起假 TypeSafe 服务器 → 配 provider → JudgeQuality → 交给 check 断言。
func runRubricCase(t *testing.T, tc rubricCase) {
	t.Helper()
	var mu sync.Mutex
	var gotQuestions map[string]rubricQuestion
	var gotState map[string]any
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		var req struct {
			Questions map[string]rubricQuestion `json:"questions"`
			State     map[string]any            `json:"state"`
		}
		_ = json.Unmarshal(body, &req)
		mu.Lock()
		gotQuestions = req.Questions
		gotState = req.State
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(tc.response))
	}))
	defer srv.Close()

	providers, err := json.Marshal([]service.AIProviderConfig{{
		ID:       "p1",
		Name:     "TS",
		Provider: "typesafe",
		BaseURL:  srv.URL,
		Model:    "jev-latest",
		APIKey:   "k",
	}})
	require.NoError(t, err)
	repo := newSettingsRepoStub()
	repo.data["ai.provider"] = "openai"
	repo.data["ai.api_key"] = "flat-key"
	repo.data["ai.model"] = "gpt-4o-mini"
	repo.data["ai.providers"] = string(providers)
	repo.data["ai.scene_quality"] = "provider:p1"
	svc := service.NewAIService(
		&summaryRepoStub{},
		&translationRepoStub{},
		&listTranslationRepoStub{},
		repo,
		ai.NewRateLimiter(100),
	)

	content := tc.content
	if content == "" {
		content = "正文内容"
	}
	score, err := svc.JudgeQuality(context.Background(), tc.title, content)
	require.NoError(t, err)
	require.NotNil(t, score)

	mu.Lock()
	questions, state := gotQuestions, gotState
	mu.Unlock()
	require.NotNil(t, questions)
	tc.check(t, score, questions, state)
}

// TestAIService_JudgeQuality_TypeSafeRubric_RequestShape 断言一次 Ask 带全各维问题，
// 且每个 score 问题的 criteria 都是「有序等级数组」（不是 map），整体 quality 是 6 档。
func TestAIService_JudgeQuality_TypeSafeRubric_RequestShape(t *testing.T) {
	runRubricCase(t, rubricCase{
		name:    "request-shape",
		title:   "坐标：这家店的叉烧包",
		content: "我在广州排了两小时队，实测了 37 家店，叉烧包皮薄馅多……",
		response: `{"answers":{
			"quality":{"type":"score","score":4.0,"confidence":0.82},
			"value":{"type":"score","score":4.0},
			"originality":{"type":"score","score":3.0},
			"readability":{"type":"score","score":4.0},
			"relevance":{"type":"score","score":4.0},
			"promotion":{"type":"score","score":0.0},
			"category":{"type":"choice","choice":"评测"},
			"is_ad":{"type":"noul","noul":0.04},
			"is_clickbait":{"type":"noul","noul":0.05}
		}}`,
		check: func(t *testing.T, score *service.QualityScore, questions map[string]rubricQuestion, state map[string]any) {
			// 五个维度 + quality + category + is_ad + is_clickbait。
			for _, key := range []string{"value", "originality", "readability", "relevance", "promotion"} {
				q, ok := questions[key]
				require.True(t, ok, "缺维度问题 %s", key)
				require.Equal(t, "score", q.Type)
				require.NotEmpty(t, q.Instructions)
				arr, isArr := q.Criteria.([]interface{})
				require.True(t, isArr, "维度 %s 的 criteria 应为有序数组，实际 %T", key, q.Criteria)
				require.Len(t, arr, 5, "维度 %s 应为 5 档行为锚点", key)
				for i, item := range arr {
					str, isStr := item.(string)
					require.True(t, isStr)
					require.NotEmpty(t, str, "维度 %s 第 %d 档描述为空", key, i)
				}
			}
			require.Len(t, questions, 9)

			qualityQ, ok := questions["quality"]
			require.True(t, ok)
			require.Equal(t, "score", qualityQ.Type)
			overall, isArr := qualityQ.Criteria.([]interface{})
			require.True(t, isArr)
			require.Len(t, overall, 6, "整体档位应为 6 档")

			require.Equal(t, "choice", questions["category"].Type)
			require.Equal(t, "noul", questions["is_ad"].Type)
			require.Equal(t, "noul", questions["is_clickbait"].Type)

			// state 里带标题与正文。
			require.Equal(t, "坐标：这家店的叉烧包", state["title"])
			require.Contains(t, state["content"], "实测了 37 家店")

			// 合成：value 1.0 / orig 0.75 / read 1.0 / rel 1.0 / promo 1.0（反向）
			// weighted = (.35+.15+.15+.15)*1 + .2*.75 = .8+.15 = .95 → 95
			// overall = 4/5*100 = 80 → final = round((95+80)/2) = 88（.5 用 math.Round 进位）
			require.Equal(t, 95, score.Details["weighted"])
			require.Equal(t, 88, score.Details["final"])
			require.Equal(t, 88, score.Quality)
			require.InDelta(t, 0.82, score.Confidence, 1e-9)
			require.Equal(t, "评测", score.Category)
			require.False(t, score.IsAd)
			require.False(t, score.IsClickbait)
		},
	})
}

// TestAIService_JudgeQuality_TypeSafeRubric_WeightedCalc 用一组合成维度分断言加权公式：
// 全 0 维度 + 无推广 → weighted=15（只看推广反向项）。
func TestAIService_JudgeQuality_TypeSafeRubric_WeightedCalc(t *testing.T) {
	runRubricCase(t, rubricCase{
		name:    "weighted-calc",
		title:   "学好英语的十个技巧",
		content: "每天坚持打卡，你也可以……",
		response: `{"answers":{
			"quality":{"type":"score","score":1.0,"confidence":0.6},
			"value":{"type":"score","score":0.0},
			"originality":{"type":"score","score":0.0},
			"readability":{"type":"score","score":0.0},
			"relevance":{"type":"score","score":0.0},
			"promotion":{"type":"score","score":0.0},
			"category":{"type":"choice","choice":"推广软文"},
			"is_ad":{"type":"noul","noul":0.9},
			"is_clickbait":{"type":"noul","noul":0.8}
		}}`,
		check: func(t *testing.T, score *service.QualityScore, _ map[string]rubricQuestion, _ map[string]any) {
			// 其余四维 0，推广反向 1.0 × 0.15 = 15。
			require.Equal(t, 15, score.Details["weighted"])
			// overall = 1/5*100 = 20 → final = round((15+20)/2) = round(17.5) = 18
			require.Equal(t, 20, score.Details["overall"])
			require.Equal(t, 18, score.Quality)
			require.True(t, score.IsAd)
			require.True(t, score.IsClickbait)

			dims, ok := score.Details["dimensions"].(map[string]float64)
			require.True(t, ok, "details.dimensions 应为 map[string]float64，实际 %T", score.Details["dimensions"])
			require.Len(t, dims, 5)
			require.Equal(t, float64(0), dims["value"])
		},
	})

	// 全满分 + 无推广：weighted=100，overall 5/5=100 → 100。
	runRubricCase(t, rubricCase{
		name:  "weighted-full",
		title: "长期实测报告",
		response: `{"answers":{
			"quality":{"type":"score","score":5.0},
			"value":{"type":"score","score":4.0},
			"originality":{"type":"score","score":4.0},
			"readability":{"type":"score","score":4.0},
			"relevance":{"type":"score","score":4.0},
			"promotion":{"type":"score","score":0.0},
			"category":{"type":"choice","choice":"货真价实的干货"}
		}}`,
		check: func(t *testing.T, score *service.QualityScore, _ map[string]rubricQuestion, _ map[string]any) {
			require.Equal(t, 100, score.Details["weighted"])
			require.Equal(t, 100, score.Quality)
		},
	})
}

// TestAIService_JudgeQuality_TypeSafeRubric_MissingDimension 缺一维时按剩余维度归一权重，不算 0 分。
func TestAIService_JudgeQuality_TypeSafeRubric_MissingDimension(t *testing.T) {
	runRubricCase(t, rubricCase{
		name:  "missing-dimension",
		title: "标题",
		response: `{"answers":{
			"value":{"type":"score","score":4.0},
			"originality":{"type":"score","score":4.0},
			"readability":{"type":"score","score":4.0},
			"relevance":{"type":"score","score":4.0},
			"category":{"type":"choice","choice":"教程"}
		}}`,
		check: func(t *testing.T, score *service.QualityScore, _ map[string]rubricQuestion, _ map[string]any) {
			// 缺 promotion 与 quality：剩余四维全满 → 归一后加权仍 100，无整体分 → final=weighted。
			require.Equal(t, 100, score.Details["weighted"])
			require.Equal(t, 100, score.Quality)
			require.NotContains(t, score.Details, "overall")
			weights, ok := score.Details["weights"].(map[string]float64)
			require.True(t, ok)
			require.NotContains(t, weights, "promotion")
			require.InDelta(t, 0.35/0.85, weights["value"], 1e-9)
		},
	})
}

// —— 多维 rubric（issue #12）：普通模型路径 ——

// runModelCase 起假 OpenAI 兼容服务器返回 content，走普通模型路径的 JudgeQuality。
func runModelCase(t *testing.T, content string) (*service.QualityScore, string) {
	t.Helper()
	var gotSystem string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if strings.HasSuffix(r.URL.Path, "/responses") {
			// OpenAI 协议走 Responses API：系统提示词在 instructions，回复在 output[].content[].text。
			var req struct {
				Instructions string `json:"instructions"`
			}
			_ = json.NewDecoder(r.Body).Decode(&req)
			gotSystem = req.Instructions
			resp := map[string]any{
				"id": "resp_1", "object": "response", "status": "completed",
				"output": []map[string]any{{
					"type": "message", "id": "msg_1", "status": "completed", "role": "assistant",
					"content": []map[string]any{{"type": "output_text", "text": content, "annotations": []any{}}},
				}},
			}
			_ = json.NewEncoder(w).Encode(resp)
			return
		}
		var req struct {
			Messages []struct {
				Role    string `json:"role"`
				Content string `json:"content"`
			} `json:"messages"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		for _, m := range req.Messages {
			if m.Role == "system" {
				gotSystem = m.Content
			}
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"choices": []map[string]any{{"index": 0, "message": map[string]any{"role": "assistant", "content": content}}},
		})
	}))
	t.Cleanup(srv.Close)

	repo := newSettingsRepoStub()
	repo.data["ai.provider"] = "openai"
	repo.data["ai.api_key"] = "k"
	repo.data["ai.base_url"] = srv.URL
	repo.data["ai.model"] = "gpt-4o-mini"
	repo.data["ai.scene_quality"] = ""
	svc := service.NewAIService(
		&summaryRepoStub{},
		&translationRepoStub{},
		&listTranslationRepoStub{},
		repo,
		ai.NewRateLimiter(100),
	)
	score, err := svc.JudgeQuality(context.Background(), "标题", "正文")
	require.NoError(t, err)
	require.NotNil(t, score)
	return score, gotSystem
}

// rubricJSON 普通模型路径期望的真实形状输出（含维度 why 与 evidence 引文）。
const rubricModelJSON = `{
  "dimensions": {
    "value": {"score": 4, "why": "给出了 37 家店的实测数据"},
    "originality": {"score": 3, "why": "作者亲自探店，但部分结论转述他人"},
    "readability": {"score": 4, "why": "结构清晰，有小标题"},
    "relevance": {"score": 4, "why": "标题与正文一致"},
    "promotion": {"score": 1, "why": "结尾顺带提到自家店铺"}
  },
  "weighted": 80,
  "category": "评测",
  "is_ad": false,
  "is_clickbait": false,
  "evidence": ["我在广州排了两小时队，实测了 37 家店", "  ", "我在广州排了两小时队，实测了 37 家店"],
  "reason": "一手探店、信息密集"
}`

// TestAIService_JudgeQuality_ModelRubric_Details 真实形状 JSON → 维度明细 / evidence / weighted 进 details。
func TestAIService_JudgeQuality_ModelRubric_Details(t *testing.T) {
	score, systemPrompt := runModelCase(t, "```json\n"+rubricModelJSON+"\n```")

	// 提示词里必须带上 rubric 的五个维度 key 与权重说明。
	for _, key := range []string{"value", "originality", "readability", "relevance", "promotion"} {
		require.Contains(t, systemPrompt, key)
	}
	require.Contains(t, systemPrompt, "信息价值与密度")
	require.Contains(t, systemPrompt, "evidence")

	require.Equal(t, "评测", score.Category)
	require.False(t, score.IsAd)
	require.False(t, score.IsClickbait)
	require.Equal(t, "一手探店、信息密集", score.Details["reason"])

	// 维度分：value 1 / orig .75 / read 1 / rel 1 / promo .75（反向，因为 score=1 记了 0.25 扣分）→
	// weighted = .35 + .2*.75 + .15 + .15 + .15*.75 = .91 → 91；模型自己给了 weighted=80，
	// 以它为整体分做校准：final = round((91+80)/2) = round(85.5) = 86。
	require.Equal(t, 91, score.Details["weighted"])
	require.Equal(t, 80, score.Details["modelWeighted"])
	require.Equal(t, 80, score.Details["overall"])
	require.Equal(t, 86, score.Details["final"])
	require.Equal(t, 86, score.Quality)

	dims, ok := score.Details["dimensions"].(map[string]any)
	require.True(t, ok, "details.dimensions 应为 map，实际 %T", score.Details["dimensions"])
	valueDim, ok := dims["value"].(map[string]any)
	require.True(t, ok)
	require.Equal(t, float64(4), valueDim["score"])
	require.Equal(t, "给出了 37 家店的实测数据", valueDim["why"])

	// evidence 去空白、去重后保留一条。
	evidence, ok := score.Details["evidence"].([]string)
	require.True(t, ok, "details.evidence 应为 []string，实际 %T", score.Details["evidence"])
	require.Equal(t, []string{"我在广州排了两小时队，实测了 37 家店"}, evidence)
}

// TestAIService_JudgeQuality_ModelRubric_Clamp 越界分数裁剪到 0..4；裸数字/字符串形状也接受。
func TestAIService_JudgeQuality_ModelRubric_Clamp(t *testing.T) {
	score, _ := runModelCase(t, `{"dimensions":{
		"value":{"score":9,"why":"越界上限"},
		"originality":{"score":-3},
		"readability":5,
		"relevance":"2",
		"promotion":{"score":0}
	},"weighted":100,"category":"教程","is_ad":true,"is_clickbait":false,
	"evidence":["a","b"],"reason":"x"}`)

	dims, ok := score.Details["dimensions"].(map[string]any)
	require.True(t, ok)
	require.Equal(t, float64(4), dims["value"].(map[string]any)["score"], "9 应裁剪到 4")
	require.Equal(t, float64(0), dims["originality"].(map[string]any)["score"], "-3 应裁剪到 0")
	require.Equal(t, float64(4), dims["readability"].(map[string]any)["score"], "裸数字 5 应裁剪到 4")
	require.Equal(t, float64(2), dims["relevance"].(map[string]any)["score"], "字符串 \"2\" 应解析为 2")

	// value 4 / orig 0 / read 4 / rel 2 / promo 0（反向满分）→
	// weighted = .35 + .15 + .15*(2/4) + .15 = .35+.15+.075+.15 = .725 → 73（四舍五入）
	require.Equal(t, 73, score.Details["weighted"])
	// overall = 100 → final = round(86.5) = 87
	require.Equal(t, 87, score.Quality)
	require.True(t, score.IsAd)
	require.InDelta(t, 1.0, score.AdProb, 1e-9)
	require.False(t, score.IsClickbait)
	require.InDelta(t, 0.0, score.ClickbaitProb, 1e-9)
}

// TestAIService_JudgeQuality_ModelRubric_LegacyFallback 旧的最小 JSON（只有 quality 0-4）仍接受。
func TestAIService_JudgeQuality_ModelRubric_LegacyFallback(t *testing.T) {
	score, _ := runModelCase(t, `{"quality":3,"category":"观点评论","is_ad":false,"is_clickbait":true,"reason":"旧格式"}`)
	require.Equal(t, 75, score.Quality)
	require.Equal(t, "观点评论", score.Category)
	require.True(t, score.IsClickbait)
	require.Equal(t, "legacy-minimal-json", score.Details["fallback"])
	require.Equal(t, "旧格式", score.Details["reason"])
}

// TestAIService_JudgeQuality_ModelRubric_WeightedFallbackToWeighted 没给 weighted 时只用加权分。
func TestAIService_JudgeQuality_ModelRubric_WeightedFallbackToWeighted(t *testing.T) {
	score, _ := runModelCase(t, `{"dimensions":{
		"value":{"score":2},"originality":{"score":2},"readability":{"score":2},
		"relevance":{"score":2},"promotion":{"score":2}},"category":"新闻资讯"}`)
	// 前四维 .5，推广反向 .5 → weighted = 50，无 overall → final 50。
	require.Equal(t, 50, score.Details["weighted"])
	require.Equal(t, 50, score.Quality)
	require.NotContains(t, score.Details, "overall")
}

// TestAIService_JudgeQuality_ModelRubric_InvalidJSON 完全不是 JSON 时仍报错（不静默给 0 分）。
func TestAIService_JudgeQuality_ModelRubric_InvalidJSON(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"id": "resp_1", "object": "response", "status": "completed",
			"output": []map[string]any{{
				"type": "message", "id": "msg_1", "status": "completed", "role": "assistant",
				"content": []map[string]any{{"type": "output_text", "text": "抱歉，我无法完成", "annotations": []any{}}},
			}},
		})
	}))
	defer srv.Close()

	repo := newSettingsRepoStub()
	repo.data["ai.provider"] = "openai"
	repo.data["ai.api_key"] = "k"
	repo.data["ai.base_url"] = srv.URL
	repo.data["ai.model"] = "gpt-4o-mini"
	svc := service.NewAIService(
		&summaryRepoStub{},
		&translationRepoStub{},
		&listTranslationRepoStub{},
		repo,
		ai.NewRateLimiter(100),
	)
	_, err := svc.JudgeQuality(context.Background(), "标题", "正文")
	require.Error(t, err)
	require.True(t, strings.Contains(err.Error(), "JSON"))
}

// TestAIService_JudgeQuality_RealShape_AdAndClickbait 用 r.jina.ai 读到的**真实 /v1/systemone 响应形状**
// 回归一次（用户实测 2026-12-11，经代理 10808 返回 401 说明链路已通）：
// 真实响应里带 type / confidence.legend / probabilities，noul 布尔问题电平越高表示越可能为 true，
// choice 的 criteria 是「选项 → 描述」的 map。这里断言解析后各字段与 details.rubric 都正确落位。
func TestAIService_JudgeQuality_RealShape_AdAndClickbait(t *testing.T) {
	runRubricCase(t, rubricCase{
		name:    "real-shape",
		title:   "限时 5 折！这款耳机我闭眼入",
		content: "优惠码 ABC，点击链接下单立减，数量有限先到先得。",
		response: `{"type":"answers","answers":{
			"quality":{"type":"score","score":2.4,"confidence":0.82,
				"legend":{"0":"垃圾","1":"低质","2":"一般","3":"不错","4":"优质","5":"顶级"},
				"probabilities":{"0":0.02,"1":0.08,"2":0.5,"3":0.3,"4":0.08,"5":0.02}},
			"value":{"type":"score","score":1.0,"confidence":0.9},
			"originality":{"type":"score","score":0.5,"confidence":0.8},
			"readability":{"type":"score","score":3.0,"confidence":0.7},
			"relevance":{"type":"score","score":4.0,"confidence":0.75},
			"promotion":{"type":"score","score":0.5,"confidence":0.85},
			"category":{"type":"choice","choice":"推广软文","confidence":0.7,
				"legend":{"教程":"step by step","推广软文":"软文"}},
			"is_ad":{"type":"noul","noul":0.92,"confidence":0.88},
			"is_clickbait":{"type":"noul","noul":0.3,"confidence":0.6}
		}}`,
		check: func(t *testing.T, score *service.QualityScore, _ map[string]rubricQuestion, _ map[string]any) {
			// 5 维：1/0.5/3/4 分 + 推广 0.5 分 → weighted = (1+0.5+3+4)/4*0.85 + (1-0.5/4)*0.15 折算
			// overall = 2.4/5*100 = 48；final = round((weighted+48)/2)。
			require.Equal(t, 48, score.Details["overall"])
			require.Equal(t, "推广软文", score.Category)
			require.Equal(t, true, score.IsAd)
			require.Equal(t, false, score.IsClickbait)
			require.InDelta(t, 0.92, score.AdProb, 0.001)
			require.InDelta(t, 0.3, score.ClickbaitProb, 0.001)
			require.InDelta(t, 0.82, score.Confidence, 0.001)
			_, hasRubric := score.Details["rubric"]
			require.True(t, hasRubric, "details 应带 rubric 版本等元信息，实际 %v", score.Details)
			dims, ok := score.Details["dimensions"].(map[string]float64)
			require.True(t, ok)
			require.InDelta(t, 0.5, dims["promotion"], 0.001)
		},
	})

	// 只给整体分、缺全部维度时，final 直接取整体分（3.4/5×100 = 68），
	// 不再与缺省的 weighted=0 做平均（旧实现会打成 34，issue #12 修复）。
	runRubricCase(t, rubricCase{
		name:  "real-shape-quality-float",
		title: "普通文章",
		response: `{"type":"answers","answers":{
			"quality":{"type":"score","score":3.4,"confidence":0.8,"legend":{"0":"a","1":"b","2":"c","3":"d","4":"e","5":"f"},
				"probabilities":{"0":0.0,"1":0.0,"2":0.1,"3":0.5,"4":0.4,"5":0.0}},
			"category":{"type":"choice","choice":"新闻资讯"}
		}}`,
		check: func(t *testing.T, score *service.QualityScore, _ map[string]rubricQuestion, _ map[string]any) {
			require.Equal(t, 68, score.Details["overall"])
			// 没有任何维度分：weighted 直接取整体分、final 与之相等，并标注来源 overall-only。
			require.Equal(t, 68, score.Details["weighted"])
			require.Equal(t, 68, score.Quality)
			require.Equal(t, "overall-only", score.Details["source"])
			// overall_raw 保留原始浮点，legend 保留「分数→档位文案」映射，便于排查档位一致性。
			raw, ok := score.Details["overall_raw"].(float64)
			require.True(t, ok, "details.overall_raw 应为 float64，实际 %T", score.Details["overall_raw"])
			require.InDelta(t, 3.4, raw, 1e-9)
			legend, ok := score.Details["legend"].(map[string]any)
			require.True(t, ok, "details.legend 应为 map，实际 %T", score.Details["legend"])
			require.Equal(t, "f", legend["5"])
		},
	})
}

// TestAIService_JudgeQuality_TypeSafeRubric_DimensionScoresUseMean 断言「有维度分时仍取加权与整体的均值」——
// 修复 overall-only 回退后不能顺手把有维度分的情形也改成直接取整体分。
func TestAIService_JudgeQuality_TypeSafeRubric_DimensionScoresUseMean(t *testing.T) {
	runRubricCase(t, rubricCase{
		name:  "dimension-scores-use-mean",
		title: "一篇普通文章",
		response: `{"answers":{
			"quality":{"type":"score","score":3.0,"confidence":0.7},
			"value":{"type":"score","score":4.0},
			"originality":{"type":"score","score":4.0},
			"readability":{"type":"score","score":4.0},
			"relevance":{"type":"score","score":4.0},
			"promotion":{"type":"score","score":0.0},
			"category":{"type":"choice","choice":"新闻资讯"}
		}}`,
		check: func(t *testing.T, score *service.QualityScore, _ map[string]rubricQuestion, _ map[string]any) {
			// 五维全满 → weighted=100；overall = 3/5×100 = 60；final = round((100+60)/2) = 80。
			require.Equal(t, 100, score.Details["weighted"])
			require.Equal(t, 60, score.Details["overall"])
			require.Equal(t, 80, score.Details["final"])
			require.Equal(t, 80, score.Quality)
			// 有维度分时不走 overall-only 回退，不应出现 source 标注。
			require.NotContains(t, score.Details, "source")
		},
	})
}
