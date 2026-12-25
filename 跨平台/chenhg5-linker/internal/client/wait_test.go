package client

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/daemon"
)

func TestWaitGone(t *testing.T) {
	home := t.TempDir()
	if err := WaitGone(home, time.Second); err != nil {
		t.Fatalf("no daemon file: %v", err)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(`{}`)) }))
	b, _ := json.Marshal(daemon.Endpoint{Addr: strings.TrimPrefix(srv.URL, "http://"), Token: "test"})
	if err := os.WriteFile(daemon.EndpointPath(home), b, 0o600); err != nil {
		t.Fatal(err)
	}
	if !Answering(home) {
		t.Fatal("a running daemon is not answering")
	}
	if err := WaitGone(home, 700*time.Millisecond); err == nil || !strings.Contains(err.Error(), "did not quit") {
		t.Fatalf("err = %v, want a clear error while the old daemon answers", err)
	}
	go func() { time.Sleep(300 * time.Millisecond); srv.Close() }()
	if err := WaitGone(home, 5*time.Second); err != nil {
		t.Fatalf("after the old daemon quit: %v", err)
	}
}
