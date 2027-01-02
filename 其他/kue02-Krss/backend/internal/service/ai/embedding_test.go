package ai

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestParseEmbeddingRetryAfter(t *testing.T) {
	now := time.Date(2026, 12, 31, 12, 0, 0, 0, time.UTC)
	if got := parseEmbeddingRetryAfter("", now); got != 0 {
		t.Fatalf("empty = %v, want 0", got)
	}
	if got := parseEmbeddingRetryAfter("7", now); got != 7*time.Second {
		t.Fatalf("seconds = %v, want 7s", got)
	}
	if got := parseEmbeddingRetryAfter("300", now); got != 60*time.Second {
		t.Fatalf("cap = %v, want 60s", got)
	}
	if got := parseEmbeddingRetryAfter(now.Add(12*time.Second).Format(http.TimeFormat), now); got != 12*time.Second {
		t.Fatalf("http date = %v, want 12s", got)
	}
	if got := parseEmbeddingRetryAfter(now.Add(-time.Second).Format(http.TimeFormat), now); got != 0 {
		t.Fatalf("past date = %v, want 0", got)
	}
	if got := parseEmbeddingRetryAfter("nonsense", now); got != 0 {
		t.Fatalf("invalid = %v, want 0", got)
	}
}

func TestEmbedEmbeddings_RetryAfterOn429(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Retry-After", "120")
		w.WriteHeader(http.StatusTooManyRequests)
		_, _ = w.Write([]byte(`{"error":{"message":"slow down"}}`))
	}))
	defer srv.Close()
	_, err := Embed(context.Background(), EmbeddingConfig{
		Provider: "compatible", BaseURL: srv.URL + "/v1", ProviderName: "compatible", Model: "embed", HTTPClient: srv.Client(),
	}, []string{"hello"})
	var httpErr *EmbeddingHTTPError
	if !errors.As(err, &httpErr) {
		t.Fatalf("err = %v, want *EmbeddingHTTPError", err)
	}
	if httpErr.StatusCode != http.StatusTooManyRequests {
		t.Fatalf("status = %d", httpErr.StatusCode)
	}
	if httpErr.RetryAfter != 60*time.Second {
		t.Fatalf("RetryAfter = %v, want 60s cap", httpErr.RetryAfter)
	}
}
