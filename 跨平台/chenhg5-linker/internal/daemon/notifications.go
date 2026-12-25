package daemon

import (
	"maps"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/notify"
)

// maxNotes is how many recent notifications are kept (in memory).
const maxNotes = 50

// noteStore holds the recent notifications, the switches and when each
// thing was last notified. It has its own lock: events are recorded while
// the service lock is held.
type noteStore struct {
	mu       sync.Mutex
	settings map[string]bool
	last     map[string]time.Time
	items    []api.Notification
	nextID   int64
}

// consider makes a notification from ev if notify.Decide says so.
func (n *noteStore) consider(ev api.Event) {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.last == nil {
		n.last = map[string]time.Time{}
	}
	note, key, ok := notify.Decide(ev, n.settings, n.last, ev.Time)
	if !ok {
		return
	}
	n.last[key] = ev.Time
	n.nextID++
	note.ID = n.nextID
	n.items = append(n.items, note)
	if len(n.items) > maxNotes {
		n.items = append([]api.Notification(nil), n.items[len(n.items)-maxNotes:]...)
	}
}

// eventCode records an event worth telling people about: its English text,
// code and values (api.Events), made with sum (or note), so the three are
// written together. It may become a notification.
func (s *Service) eventCode(kind string, m summary) {
	ev := s.events.add(kind, m.text, m.code, m.args)
	s.notes.consider(ev)
}

// Notifications returns the switches (every category) and the recent
// notifications newer than since, oldest first.
func (s *Service) Notifications(since int64) api.Notifications {
	s.notes.mu.Lock()
	defer s.notes.mu.Unlock()
	out := api.Notifications{Settings: map[string]bool{}, Recent: []api.Notification{}}
	for _, c := range api.NoteCategories {
		out.Settings[c] = notify.On(s.notes.settings, c)
	}
	for _, n := range s.notes.items {
		if n.ID > since {
			out.Recent = append(out.Recent, n)
		}
	}
	return out
}

// SetNotifications turns categories on or off and keeps the choice in
// state.json.
func (s *Service) SetNotifications(req api.NotificationSettings) (api.Notifications, error) {
	for c := range req.Settings {
		if !slices.Contains(api.NoteCategories, c) {
			return api.Notifications{}, errorf(api.CodeBadRequest, "categories: "+strings.Join(api.NoteCategories, ", "), "unknown notification category %q", c)
		}
	}
	if !req.DryRun {
		s.notes.mu.Lock()
		if s.notes.settings == nil {
			s.notes.settings = map[string]bool{}
		}
		maps.Copy(s.notes.settings, req.Settings)
		saved := maps.Clone(s.notes.settings)
		s.notes.mu.Unlock()
		s.mu.Lock()
		s.st.Notifications = saved
		s.saveState()
		s.mu.Unlock()
		return s.Notifications(0), nil
	}
	out := s.Notifications(0)
	maps.Copy(out.Settings, req.Settings)
	return out, nil
}
