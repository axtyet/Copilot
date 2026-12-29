package daemon

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
)

// A provider's list is not fetched from this computer or its network: not
// a name resolving to a loopback address (checked as the connection is
// made), not a redirect to one; the person's own lists still are.
func TestProviderListsOnlyPublic(t *testing.T) {
	local := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("DOMAIN,example.com\n"))
	}))
	defer local.Close()
	off := false
	s, err := New(Config{Home: t.TempDir(), Core: fakeCore{on: &off}, SystemProxy: nopProxy{}})
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	// The dial check: localhost passes the URL check's own test here, as a
	// name resolving to 127.0.0.1 would.
	u := strings.Replace(local.URL, "127.0.0.1", "localhost", 1)
	if _, err := s.downloadList(ctx, u, true); err == nil || !strings.Contains(err.Error(), "on this computer or its network") {
		t.Fatalf("provider list from localhost: %v", err)
	}
	if b, err := s.downloadList(ctx, local.URL, false); err != nil || !strings.Contains(string(b), "example.com") {
		t.Fatalf("own list from this computer: %q, %v", b, err)
	}

	// The redirect check: a public address that sends the client home.
	redir := s.publicClient().CheckRedirect
	for _, to := range []string{"http://192.168.1.1/x", "https://127.0.0.1.nip.io.localhost/x", "https://[64:ff9b::7f00:1]/", "https://intranet/"} {
		req, _ := http.NewRequest(http.MethodGet, to, nil)
		prev, _ := http.NewRequest(http.MethodGet, "http://lists.example.com/a", nil)
		if err := redir(req, []*http.Request{prev}); err == nil {
			t.Errorf("redirect to %s allowed", to)
		}
	}
	req, _ := http.NewRequest(http.MethodGet, "https://cdn.example.net/a", nil)
	prev, _ := http.NewRequest(http.MethodGet, "https://lists.example.com/a", nil)
	if err := redir(req, []*http.Request{prev}); err != nil {
		t.Errorf("public redirect refused: %v", err)
	}
	prev, _ = http.NewRequest(http.MethodGet, "https://lists.example.com/a", nil)
	req, _ = http.NewRequest(http.MethodGet, "http://cdn.example.net/a", nil)
	if err := redir(req, []*http.Request{prev}); err == nil {
		t.Error("https to http allowed")
	}
}

// directCore answers LookupDirect, as the real core does with its direct
// DNS server.
type directCore struct {
	fakeCore
	addrs []netip.Addr
	asked *int
}

func (c directCore) LookupDirect(_ context.Context, _ string) ([]netip.Addr, error) {
	*c.asked++
	return c.addrs, nil
}

// In enhanced mode the system answers with a fake address: the real one
// comes from the core's direct DNS server and is checked like any other.
func TestProviderAddrsFakeIP(t *testing.T) {
	old := providerLookup
	defer func() { providerLookup = old }()
	answer := []netip.Addr{netip.MustParseAddr("198.18.0.7")}
	providerLookup = func(context.Context, string) ([]netip.Addr, error) { return answer, nil }
	off := false
	asked := 0
	ctx := context.Background()
	for _, tc := range []struct {
		real []netip.Addr
		want string
	}{
		{[]netip.Addr{netip.MustParseAddr("93.184.216.34")}, "93.184.216.34"},
		{[]netip.Addr{netip.MustParseAddr("127.0.0.1")}, "error"},
		{[]netip.Addr{netip.MustParseAddr("10.0.0.1"), netip.MustParseAddr("2606:4700::1111")}, "2606:4700::1111"},
	} {
		s := &Service{core: directCore{fakeCore: fakeCore{on: &off}, addrs: tc.real, asked: &asked}}
		got, err := s.providerAddrs(ctx, "lists.example.com")
		if tc.want == "error" {
			if !errors.Is(err, errNotPublic) {
				t.Errorf("%v: %v, %v", tc.real, got, err)
			}
			continue
		}
		if err != nil || len(got) != 1 || got[0].String() != tc.want {
			t.Errorf("%v: %v, %v", tc.real, got, err)
		}
	}
	if asked != 3 {
		t.Errorf("the core was asked %d times", asked)
	}
	// A core that cannot look up directly: refused, not fetched through it.
	s := &Service{core: fakeCore{on: &off}}
	if _, err := s.providerAddrs(ctx, "lists.example.com"); !errors.Is(err, errNoRealAddr) {
		t.Errorf("fake answer without a direct lookup: %v", err)
	}
	// No fake answer: the system's public addresses, the others left out.
	answer = []netip.Addr{netip.MustParseAddr("192.168.1.1"), netip.MustParseAddr("1.1.1.1")}
	if got, err := s.providerAddrs(ctx, "lists.example.com"); err != nil || len(got) != 1 || got[0].String() != "1.1.1.1" {
		t.Errorf("system answer: %v, %v", got, err)
	}
}
