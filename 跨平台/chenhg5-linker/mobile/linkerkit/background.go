package linkerkit

import (
	"context"
	"encoding/json"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/daemon"
	"github.com/chenhg5/linker/internal/i18n"
)

// BackgroundUpdate is for when the system wakes the app for a moment (iOS
// BGAppRefreshTask, Android JobScheduler): it updates the subscriptions and
// rule data that are due, for at most seconds, and returns the
// notifications to show, a JSON array of {"subject", "title", "body"} in
// the first of languages (comma separated tags, "zh-Hant-TW,en") Linker
// has. tell: whether the app may show them; if not, none are returned and
// they are kept for the next time.
func (m *Manager) BackgroundUpdate(languages string, tell bool, seconds int) string {
	// Cancelled, not timed out: an update cut short says nothing about the
	// provider and is not counted as failed.
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	t := time.AfterFunc(time.Duration(seconds)*time.Second, cancel)
	defer t.Stop()
	notes := m.svc.BackgroundUpdate(ctx, i18n.Detect(strings.Split(languages, ",")), tell)
	if notes == nil {
		notes = []daemon.PhoneNote{}
	}
	b, err := json.Marshal(notes)
	if err != nil {
		return "[]"
	}
	return string(b)
}
