package daemon

import (
	"context"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/i18n"
	"github.com/chenhg5/linker/internal/notify"
)

// PhoneNote is a notification for the phone app to show: Subject is what it
// is about, so a newer one about the same subscription takes its place.
type PhoneNote struct {
	Subject string `json:"subject"`
	Title   string `json:"title"`
	Body    string `json:"body"`
}

// subFailing is the trouble of a subscription whose updates keep failing,
// next to the plan alerts.
const subFailing = "failing"

// subTrouble is what is wrong with a subscription at now, "" when nothing
// is: the plan's alert first, then updates that failed three times or more
// with none for a day. A phone is often offline for a while, and the lines
// it has go on working: one failure is no news.
func subTrouble(c *subCache, now time.Time) string {
	if c.Usage != nil {
		if a := subAlert(*c.Usage, now); a != "" {
			return a
		}
	}
	if c.Failures >= 3 && now.Sub(c.UpdatedAt) >= 24*time.Hour {
		return subFailing
	}
	return ""
}

// BackgroundUpdate is for a phone app the system woke for a moment: it
// updates what is due (AutoUpdate) until ctx ends, then says which
// subscriptions have a trouble the person was not told about, in lang. Each
// is told once, until it is another or comes back. With tell false (the app
// may not show notifications) or the subscription switch off it tells
// nothing, and keeps it for when it can.
func (s *Service) BackgroundUpdate(ctx context.Context, lang i18n.Lang, tell bool) []PhoneNote {
	done := make(chan struct{})
	go func() {
		defer close(done)
		s.AutoUpdate(ctx)
	}()
	select {
	case <-done:
	case <-ctx.Done():
	}
	s.notes.mu.Lock()
	tell = tell && notify.On(s.notes.settings, api.NoteSubscription)
	s.notes.mu.Unlock()
	if !tell {
		return nil
	}
	return s.newSubTroubles(lang, time.Now())
}

func (s *Service) newSubTroubles(lang i18n.Lang, now time.Time) []PhoneNote {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []PhoneNote
	for _, sub := range s.prof.Subscriptions {
		c := s.loadSub(sub.Name)
		t := subTrouble(c, now)
		if t == c.Noted {
			continue
		}
		c.Noted = t
		if err := s.saveSub(sub.Name, c); err != nil || t == "" {
			continue // not saved: say nothing rather than the same every time
		}
		m := sum(api.EvSubFailing, "%s: not updated for a day", "name", sub.Name)
		if t != subFailing {
			m = subAlertEvent(sub.Name, t, *c.Usage)
		}
		title, body := notify.Text(api.Notification{Code: m.code, Args: m.args, Text: m.text}, lang)
		out = append(out, PhoneNote{Subject: sub.Name, Title: title, Body: body})
	}
	return out
}
