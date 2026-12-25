package daemon

import (
	"context"
	"encoding/json"
	"fmt"
	"net/netip"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/netaudit"
)

// NetworkAudit observes the host and helper journal; it never reconfigures them.
func (s *Service) NetworkAudit(ctx context.Context, targets []string, redact bool) (netaudit.Report, error) {
	if len(targets) > 16 {
		return netaudit.Report{}, errorf(api.CodeBadRequest, "use at most 16 IP addresses", "too many audit targets")
	}
	for _, target := range targets {
		if _, err := netip.ParseAddr(target); err != nil {
			return netaudit.Report{}, errorf(api.CodeBadRequest, "pass IP literals; this read-only audit does not resolve names", "invalid audit target")
		}
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	collect := s.collectNetwork
	if collect == nil {
		collect = netaudit.Collect
	}
	r := collect(ctx, targets)
	if h, ok := s.core.(interface {
		NetworkState() (json.RawMessage, error)
	}); ok {
		b, err := h.NetworkState()
		if err != nil {
			r.Findings = append(r.Findings, netaudit.Finding{ID: "helper_journal_unavailable", Severity: "info", Summary: "The helper change record is unavailable; it may need an update or may not have run."})
		} else {
			var c netaudit.Changes
			if json.Unmarshal(b, &c) == nil {
				r.Changes = &c
				if c.Session != nil {
					r.Findings = append(r.Findings, c.Session.Residuals...)
				}
				if c.DNS != nil {
					for _, e := range c.DNS.Services {
						if e.Status == "failed" || e.Status == "pending" || e.Status == "external_change" {
							r.Findings = append(r.Findings, netaudit.Finding{ID: "dns_recovery", Severity: "warning", Summary: fmt.Sprintf("DNS change record: %s. Inspect the service recovery record.", e.Status)})
						}
					}
				}
			}
		}
	}
	s.mu.Lock()
	bypass := s.prof.TUNPreserveTailscale
	r.TailscaleBypass = bypass
	s.mu.Unlock()
	for _, name := range r.KnownSoftware {
		if name == "tailscale" {
			summary := "Tailscale is running. Its own outbound connections and DNS need coexistence testing; exit-node mode is not supported alongside enhanced mode."
			if bypass {
				summary += " The opt-in Tailscale bypass is configured."
			} else {
				summary += " Tailscale bypass is not configured; review settings before enabling enhanced mode."
			}
			r.Findings = append(r.Findings, netaudit.Finding{ID: "tailscale_coexistence", Severity: "warning", Summary: summary})
		}
	}
	if redact {
		return netaudit.Redact(r), nil
	}
	return r, nil
}

// recordNetworkRecovery records a small, non-sensitive summary after a stop.
// It never attempts a repair or claims concurrent route changes as Linker's.
func (s *Service) recordNetworkRecovery() {
	h, ok := s.core.(interface {
		NetworkState() (json.RawMessage, error)
	})
	if !ok {
		return
	}
	b, err := h.NetworkState()
	if err != nil {
		return
	}
	var c netaudit.Changes
	if json.Unmarshal(b, &c) != nil {
		return
	}
	restored, external, pending := 0, 0, 0
	if c.DNS != nil {
		for _, e := range c.DNS.Services {
			switch e.Status {
			case "restored":
				restored++
			case "external_change":
				external++
			case "pending", "failed":
				pending++
			}
		}
	}
	s.event("network", "DNS recovery record: %d restored, %d external changes preserved, %d pending; inspect network audit for details", restored, external, pending)
}
