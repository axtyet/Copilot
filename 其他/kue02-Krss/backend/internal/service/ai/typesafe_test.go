package ai_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

func TestNewTypeSafeProvider_Errors(t *testing.T) {
	_, err := ai.NewTypeSafeProvider("", "http://x", "jev-latest", nil)
	require.ErrorIs(t, err, ai.ErrMissingAPIKey)

	_, err = ai.NewTypeSafeProvider("key", "http://x", "", nil)
	require.ErrorIs(t, err, ai.ErrMissingModel)

	p, err := ai.NewTypeSafeProvider("key", "", "jev-latest", nil)
	require.NoError(t, err)
	require.Equal(t, ai.ProviderTypeSafe, p.Name())
}

func TestTypeSafeProvider_Ask(t *testing.T) {
	var gotPath, gotAuth string
	var gotBody ai.SystemOneRequest
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		gotAuth = r.Header.Get("Authorization")
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"answers":{
			"quality":{"type":"score","score":3.2,"confidence":0.85,"legend":{"0":"a","1":"b","2":"c","3":"d","4":"e"}},
			"category":{"type":"choice","choice":"评测"},
			"is_ad":{"type":"noul","noul":0.1},
			"is_clickbait":{"type":"noul","noul":0.66}
		}}`))
	}))
	defer srv.Close()

	p, err := ai.NewTypeSafeProvider("secret", srv.URL, "jev-latest", nil)
	require.NoError(t, err)

	resp, err := p.Ask(context.Background(), map[string]any{"title": "T"}, map[string]ai.SystemOneQuestion{
		"quality": {Type: "score", Instructions: "q", Criteria: []string{"a", "b", "c", "d", "e"}},
	})
	require.NoError(t, err)
	require.Equal(t, "/v1/systemone", gotPath)
	require.Equal(t, "Bearer secret", gotAuth)
	require.Equal(t, "jev-latest", gotBody.Model)

	// 请求体里的 Score criteria 必须序列化成 JSON 数组（长度 5），而不是 map。
	gotCriteria, ok := gotBody.Questions["quality"].Criteria.([]interface{})
	require.True(t, ok, "score criteria 应为数组，实际 %T", gotBody.Questions["quality"].Criteria)
	require.Len(t, gotCriteria, 5)

	require.NotNil(t, resp.Answers["quality"].Score)
	require.InDelta(t, 3.2, *resp.Answers["quality"].Score, 1e-9)
	require.NotNil(t, resp.Answers["quality"].Confidence)
	require.InDelta(t, 0.85, *resp.Answers["quality"].Confidence, 1e-9)
	require.Equal(t, "a", resp.Answers["quality"].Legend["0"])
	require.Equal(t, "评测", resp.Answers["category"].Choice)
	require.NotNil(t, resp.Answers["is_ad"].Noul)
	require.InDelta(t, 0.1, *resp.Answers["is_ad"].Noul, 1e-9)
}

// TestTypeSafeProvider_AskScoreLegendObject 用官方文档形状的 Score 响应（legend 是 object）
// 断言能正常 Unmarshal，且 score/confidence/probabilities 都解析正确。
func TestTypeSafeProvider_AskScoreLegendObject(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"answers":{"quality":{"type":"score","score":3.4,"confidence":0.8,` +
			`"legend":{"0":"a","1":"b","2":"c","3":"d","4":"e"},` +
			`"probabilities":{"0":0.0,"1":0.0,"2":0.1,"3":0.5,"4":0.4}}}}`))
	}))
	defer srv.Close()

	p, err := ai.NewTypeSafeProvider("secret", srv.URL, "jev-latest", nil)
	require.NoError(t, err)

	resp, err := p.Ask(context.Background(), "s", map[string]ai.SystemOneQuestion{
		"quality": {Type: "score", Instructions: "q", Criteria: []string{"a", "b", "c", "d", "e"}},
	})
	require.NoError(t, err)
	ans := resp.Answers["quality"]
	require.Equal(t, "score", ans.Type)
	require.NotNil(t, ans.Score)
	require.InDelta(t, 3.4, *ans.Score, 1e-9)
	require.NotNil(t, ans.Confidence)
	require.InDelta(t, 0.8, *ans.Confidence, 1e-9)
	require.Len(t, ans.Legend, 5)
	require.InDelta(t, 0.5, ans.Probabilities["3"], 1e-9)
}

func TestTypeSafeProvider_Ask_HTTPError(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = w.Write([]byte(`{"error":"bad key"}`))
	}))
	defer srv.Close()

	p, err := ai.NewTypeSafeProvider("secret", srv.URL, "jev-latest", nil)
	require.NoError(t, err)

	_, err = p.Ask(context.Background(), "s", map[string]ai.SystemOneQuestion{"q": {Type: "noul"}})
	require.Error(t, err)
	require.Contains(t, err.Error(), "401")
}

func TestTypeSafeProvider_CompleteUnsupported(t *testing.T) {
	p, err := ai.NewTypeSafeProvider("secret", "http://unused", "jev-latest", nil)
	require.NoError(t, err)

	_, err = p.Complete(context.Background(), "sys", "content")
	require.ErrorIs(t, err, ai.ErrTypeSafeUnsupported)

	textCh, errCh := p.SummarizeStream(context.Background(), "sys", "content")
	for range textCh {
	}
	require.ErrorIs(t, <-errCh, ai.ErrTypeSafeUnsupported)
}

func TestTypeSafeProvider_Test(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"answers":{"ping":{"noul":0.99}}}`))
	}))
	defer srv.Close()

	p, err := ai.NewTypeSafeProvider("secret", srv.URL, "jev-latest", nil)
	require.NoError(t, err)
	out, err := p.Test(context.Background())
	require.NoError(t, err)
	require.Contains(t, out, "jev-latest")
}
