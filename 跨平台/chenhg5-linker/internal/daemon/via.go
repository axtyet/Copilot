package daemon

import (
	"strings"

	"github.com/chenhg5/linker/internal/api"
)

// SetVia makes a node connect through another node or group (a proxy
// chain), or directly when req.Via is empty. The profile is checked for
// loops before anything is saved; the core reloads.
func (s *Service) SetVia(req api.Via) (api.Change, error) {
	via := strings.TrimSpace(req.Via)
	s.mu.Lock()
	defer s.mu.Unlock()
	r, err := s.resolve(s.prof)
	if err != nil {
		return api.Change{}, errorf(api.CodeInvalid, "", "%v", err)
	}
	if _, ok := r.Node(req.Name); !ok {
		return api.Change{}, reason(errorf(api.CodeNotFound, "node names: linker node list", "no node %q", req.Name), api.ReasonNodeNotFound, "name", req.Name)
	}
	p := s.prof.Clone()
	sm := sum(api.SumViaDirect, "%q connects directly", "name", req.Name)
	if via == "" {
		delete(p.Via, req.Name)
		if len(p.Via) == 0 {
			p.Via = nil
		}
	} else {
		if p.Via == nil {
			p.Via = map[string]string{}
		}
		p.Via[req.Name] = via
		sm = sum(api.SumViaSet, "%q connects via %q", "name", req.Name, "via", via)
	}
	return s.apply(p, req.DryRun, sm)
}
