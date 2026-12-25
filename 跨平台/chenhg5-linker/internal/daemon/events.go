package daemon

import (
	"fmt"
	"sync"
	"time"

	"github.com/chenhg5/linker/internal/api"
)

// eventLog keeps the latest routing decisions, so "why did this app go
// through that line" has an answer: speed picks with the numbers behind
// them, line switches, app routes, reloads and closed connections.
type eventLog struct {
	mu    sync.Mutex
	items []api.Event
}

const maxEvents = 300

func (l *eventLog) add(kind, text, code string, args map[string]string) api.Event {
	l.mu.Lock()
	defer l.mu.Unlock()
	ev := api.Event{Time: time.Now().UTC(), Kind: kind, Text: text, Code: code, Args: args}
	l.items = append(l.items, ev)
	if len(l.items) > maxEvents {
		l.items = append([]api.Event(nil), l.items[len(l.items)-maxEvents:]...)
	}
	return ev
}

// event records a decision.
func (s *Service) event(kind, format string, a ...any) {
	s.events.add(kind, fmt.Sprintf(format, a...), "", nil)
}

// Events returns up to limit of the latest events, oldest first.
func (s *Service) Events(limit int) api.EventList {
	s.events.mu.Lock()
	defer s.events.mu.Unlock()
	items := s.events.items
	if limit > 0 && len(items) > limit {
		items = items[len(items)-limit:]
	}
	return api.EventList{Events: append([]api.Event(nil), items...)}
}
