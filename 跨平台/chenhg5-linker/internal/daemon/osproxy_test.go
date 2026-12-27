package daemon

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/sysproxy"
)

// deniedProxy is macOS refusing a user who is not an administrator.
type deniedProxy struct {
	err error
	st  *sysproxy.Status
}

func (p deniedProxy) Enable(string, int) error      { return p.err }
func (p deniedProxy) Disable() error                { return p.err }
func (p deniedProxy) Get() (sysproxy.Status, error) { return *p.st, nil }

// proxyHelperCore is a core whose Linker Helper may set the system proxy.
type proxyHelperCore struct {
	fakeCore
	features []string
	ready    bool
	err      error
	calls    *[]string
}

func (c proxyHelperCore) HelperFeatures() []string         { return c.features }
func (c proxyHelperCore) HelperReady(context.Context) bool { return c.ready }
func (c proxyHelperCore) SetSystemProxy(_ context.Context, on bool, host string, port int) error {
	*c.calls = append(*c.calls, fmt.Sprintf("%v %s:%d", on, host, port))
	return c.err
}

func TestSystemProxyThroughTheHelper(t *testing.T) {
	denied := fmt.Errorf("networksetup -setwebproxy: %w: ** Error: Command requires admin privileges.", sysproxy.ErrAdminRequired)
	has := []string{core.FeatureLimits, core.FeatureSystemProxy}
	for _, c := range []struct {
		name     string
		sys      error
		features []string
		ready    bool
		helper   error
		reason   string // "": it works
		calls    []string
	}{
		{"the user may", nil, has, true, nil, "", nil},
		{"the helper does it", denied, has, true, nil, "", []string{"true 127.0.0.1:27995", "false 127.0.0.1:27995"}},
		{"the helper fails too", denied, has, true, errors.New("no services"), api.ReasonSysProxyAdmin, []string{"true 127.0.0.1:27995", "false 127.0.0.1:27995"}},
		{"an older helper", denied, []string{core.FeatureLimits}, true, nil, api.ReasonSysProxyHelperOld, nil},
		{"no helper", denied, nil, false, nil, api.ReasonSysProxyAdmin, nil},
		{"another failure", errors.New("no such service"), has, true, nil, "other", nil},
	} {
		t.Run(c.name, func(t *testing.T) {
			s := newGroupService(t)
			on := true
			var calls []string
			s.core = proxyHelperCore{fakeCore: fakeCore{on: &on}, features: c.features, ready: c.ready, err: c.helper, calls: &calls}
			s.sys = deniedProxy{c.sys, &sysproxy.Status{}}
			check := func(want bool, err error) {
				t.Helper()
				var e *api.Error
				switch {
				case c.reason == "":
					if err != nil || s.st.SystemProxy != want {
						t.Fatalf("%v, on %v", err, s.st.SystemProxy)
					}
				case !errors.As(err, &e) || c.reason != "other" && (e.ReasonCode != c.reason || e.Suggestion == "" || e.Retryable) || c.reason == "other" && e.ReasonCode != "":
					t.Fatalf("%#v", err)
				case c.helper != nil && !strings.Contains(e.Message, c.helper.Error()):
					t.Fatalf("the Helper's error is lost: %s", e.Message)
				}
			}
			_, err := s.SetSystemProxy(api.SystemProxyRequest{Enabled: true})
			check(true, err)
			s.st.SystemProxy = true
			_, err = s.SetSystemProxy(api.SystemProxyRequest{Enabled: false})
			check(false, err)
			if !slices.Equal(calls, c.calls) {
				t.Fatalf("helper asked %v", calls)
			}
		})
	}
}

// Turning the system proxy on or off where macOS asks for an
// administrator fails with sysproxy.admin, a suggestion and not
// retryable; any other failure keeps no reason.
func TestSystemProxyAdminRequired(t *testing.T) {
	denied := fmt.Errorf("networksetup -setwebproxy: %w: ** Error: Command requires admin privileges.", sysproxy.ErrAdminRequired)
	for _, c := range []struct {
		name   string
		sys    error
		reason string
	}{
		{"the user may", nil, ""},
		{"an administrator is asked for", denied, api.ReasonSysProxyAdmin},
		{"another failure", errors.New("no such service"), "other"},
	} {
		t.Run(c.name, func(t *testing.T) {
			s := newGroupService(t)
			s.sys = deniedProxy{c.sys, &sysproxy.Status{}}
			check := func(want bool, err error) {
				t.Helper()
				var e *api.Error
				switch {
				case c.reason == "":
					if err != nil || s.st.SystemProxy != want {
						t.Fatalf("%v, on %v", err, s.st.SystemProxy)
					}
				case !errors.As(err, &e):
					t.Fatalf("%#v", err)
				case c.reason == "other":
					if e.ReasonCode != "" {
						t.Fatalf("%+v", e)
					}
				case e.ReasonCode != c.reason || e.Code != api.CodeUnavailable || e.Retryable || !strings.Contains(e.Suggestion, "enhanced mode") || !strings.Contains(e.Message, "administrator"):
					t.Fatalf("%+v", e)
				}
			}
			_, err := s.SetSystemProxy(api.SystemProxyRequest{Enabled: true})
			check(true, err)
			s.st.SystemProxy = true
			_, err = s.SetSystemProxy(api.SystemProxyRequest{Enabled: false})
			check(false, err)
		})
	}
}

// Turning Linker on says why its system proxy did not come on.
func TestStartSaysWhyTheSystemProxyIsOff(t *testing.T) {
	s := newGroupService(t)
	s.sys = deniedProxy{sysproxy.ErrAdminRequired, &sysproxy.Status{}}
	ch, err := s.Start(api.StartRequest{SystemProxy: true})
	if err != nil || ch.SystemProxyReason != api.ReasonSysProxyAdmin || len(ch.Warnings) == 0 || !ch.Applied {
		t.Fatalf("%v %+v", err, ch)
	}
	if s.st.SystemProxy {
		t.Fatal("the system proxy is recorded as on")
	}
	// Any other failure is a warning without a reason, as before.
	s = newGroupService(t)
	s.sys = deniedProxy{errors.New("no such service"), &sysproxy.Status{}}
	if ch, err = s.Start(api.StartRequest{SystemProxy: true}); err != nil || ch.SystemProxyReason != "" || len(ch.Warnings) == 0 {
		t.Fatalf("%v %+v", err, ch)
	}
}
