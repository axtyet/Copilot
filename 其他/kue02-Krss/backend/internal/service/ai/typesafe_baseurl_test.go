package ai_test

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"krss/backend/internal/service/ai"

	"github.com/stretchr/testify/require"
)

// rtFunc 把函数包成 http.RoundTripper，便于在不联网的情况下断言请求。
type rtFunc func(*http.Request) (*http.Response, error)

func (f rtFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

// TestTypeSafeProvider_BaseURLNormalization：四种常见 baseUrl 写法都必须请求到
// https://api.typesafe.ai/v1/systemone（issue #12 的重复 /v1 问题）。
func TestTypeSafeProvider_BaseURLNormalization(t *testing.T) {
	cases := []string{
		"https://api.typesafe.ai",
		"https://api.typesafe.ai/v1",
		"https://api.typesafe.ai/v1/",
		"https://api.typesafe.ai/v1/v1",
	}
	for _, base := range cases {
		t.Run(base, func(t *testing.T) {
			var gotPath string
			client := &http.Client{Transport: rtFunc(func(r *http.Request) (*http.Response, error) {
				gotPath = r.URL.Path
				body := `{"answers":{"quality":{"type":"score","score":3}}}`
				return &http.Response{
					StatusCode: http.StatusOK,
					Header:     http.Header{"Content-Type": []string{"application/json"}},
					Body:       io.NopCloser(strings.NewReader(body)),
					Request:    r,
				}, nil
			})}

			p, err := ai.NewTypeSafeProvider("k", base, "jev", client)
			require.NoError(t, err)
			_, err = p.Ask(context.Background(), map[string]any{"title": "x"}, map[string]ai.SystemOneQuestion{
				"quality": {Type: "score", Instructions: "q"},
			})
			require.NoError(t, err)
			require.Equal(t, "/v1/systemone", gotPath)
		})
	}
}

// TestTypeSafeProvider_451ErrorMentionsProxyAndRegion：非 2xx 错误串要带 451、代理说明与地区提示，
// 让用户能看出「是不是没走代理」。
func TestTypeSafeProvider_451ErrorMentionsProxyAndRegion(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnavailableForLegalReasons) // 451
		_, _ = w.Write([]byte(`{"title":"Typesafe is not available in your region.","status":451}`))
	}))
	defer srv.Close()

	p, err := ai.NewTypeSafeProvider("k", srv.URL, "jev", nil)
	require.NoError(t, err)
	p.SetProxyLabel("127.0.0.1:10808")

	_, err = p.Ask(context.Background(), map[string]any{"title": "x"}, map[string]ai.SystemOneQuestion{
		"q": {Type: "noul", Instructions: "q"},
	})
	require.Error(t, err)
	require.Contains(t, err.Error(), "451")
	require.Contains(t, err.Error(), "proxy=127.0.0.1:10808")
	require.Contains(t, err.Error(), "typesafe.ai")
}
