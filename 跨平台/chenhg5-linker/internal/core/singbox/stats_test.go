package singbox

import (
	"net/http"
	"net/http/httptest"
	"testing"

	box "github.com/sagernet/sing-box"
)

func TestControllerSourceMetadata(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Write([]byte(`{"connections":[{"id":"one","metadata":{"sourceIP":"192.0.2.2","sourcePort":"50000","destinationIP":"192.0.2.9","network":"tcp","type":"mixed"},"chains":["DIRECT"]}]}`))
	}))
	defer server.Close()
	c := &Core{box: &box.Box{}, ctrl: &controller{base: server.URL}}
	cs, err := c.Connections()
	if err != nil || len(cs) != 1 || cs[0].SourceIP != "192.0.2.2" || cs[0].SourcePort != "50000" {
		t.Fatalf("connections %+v %v", cs, err)
	}
}
