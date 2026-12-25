package daemon

import (
	"math"
	"strconv"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/api"
)

// subUsage is what a provider says about the plan in the
// subscription-userinfo response header (the convention Clash clients
// read): "upload=…; download=…; total=…; expire=<unix seconds>".
type subUsage struct {
	Upload   int64     `yaml:"upload"`
	Download int64     `yaml:"download"`
	Total    int64     `yaml:"total"` // 0: no limit given
	Expire   time.Time `yaml:"expire,omitempty"`
}

// parseUserinfo reads a subscription-userinfo header. It tolerates spaces,
// any case, missing fields, floats ("1.5e+10") and empty values; it reports
// false when the header says nothing usable.
func parseUserinfo(h string) (subUsage, bool) {
	var u subUsage
	found := false
	for _, part := range strings.Split(h, ";") {
		k, v, ok := strings.Cut(part, "=")
		if !ok {
			continue
		}
		k, v = strings.ToLower(strings.TrimSpace(k)), strings.TrimSpace(v)
		f, err := strconv.ParseFloat(v, 64)
		if err != nil || f < 0 || math.IsInf(f, 0) || math.IsNaN(f) || f > math.MaxInt64/2 {
			continue
		}
		n := int64(f)
		switch k {
		case "upload":
			u.Upload, found = n, true
		case "download":
			u.Download, found = n, true
		case "total":
			u.Total, found = n, true
		case "expire":
			if n > 0 {
				u.Expire, found = time.Unix(n, 0).UTC(), true
			}
		}
	}
	return u, found
}

// parseUpdateInterval reads profile-update-interval (hours), the
// provider's suggested update interval, as a duration string ("" if none).
func parseUpdateInterval(h string) string {
	f, err := strconv.ParseFloat(strings.TrimSpace(h), 64)
	if err != nil || f <= 0 || f > 24*365 {
		return ""
	}
	return (time.Duration(f * float64(time.Hour))).Round(time.Minute).String()
}

// Alerts about a plan, worst first.
const (
	subExpired   = "expired"
	subExhausted = "exhausted" // no data left
	subExpiring  = "expiring"  // 7 days or less
	subLow       = "low"       // 90% used
)

// subAlert says whether the plan needs attention at now.
func subAlert(u subUsage, now time.Time) string {
	used := u.Upload + u.Download
	switch {
	case !u.Expire.IsZero() && !now.Before(u.Expire):
		return subExpired
	case u.Total > 0 && used >= u.Total:
		return subExhausted
	case !u.Expire.IsZero() && u.Expire.Sub(now) <= 7*24*time.Hour:
		return subExpiring
	case u.Total > 0 && float64(used) >= 0.9*float64(u.Total):
		return subLow
	}
	return ""
}

// usageInfo is the API view of u.
func usageInfo(u *subUsage, now time.Time) *api.SubscriptionUsage {
	if u == nil {
		return nil
	}
	out := &api.SubscriptionUsage{Upload: u.Upload, Download: u.Download, Total: u.Total, Used: u.Upload + u.Download, Alert: subAlert(*u, now)}
	if u.Total > 0 {
		out.Remaining = max(u.Total-out.Used, 0)
	}
	if !u.Expire.IsZero() {
		out.Expire = u.Expire.Format(time.RFC3339)
		days := int(math.Ceil(u.Expire.Sub(now).Hours() / 24))
		out.DaysLeft = &days
	}
	return out
}

// alertText is the event-log line for alert a.
func alertText(a string, u subUsage) string {
	switch a {
	case subExpired:
		return "the plan expired on " + u.Expire.Local().Format(time.DateOnly)
	case subExhausted:
		return "the plan has no data left"
	case subExpiring:
		return "the plan expires on " + u.Expire.Local().Format(time.DateOnly)
	case subLow:
		return "the plan has used 90% of its data"
	}
	return a
}

// subAlertEvent is the coded event for a subscription reaching alert a;
// its text is the same as alertText's.
func subAlertEvent(name, a string, u subUsage) summary {
	date := u.Expire.Local().Format(time.DateOnly)
	switch a {
	case subExpired:
		return sum(api.EvSubExpired, "%s: the plan expired on %s", "name", name, "date", date)
	case subExhausted:
		return sum(api.EvSubExhausted, "%s: the plan has no data left", "name", name)
	case subExpiring:
		return sum(api.EvSubExpiring, "%s: the plan expires on %s", "name", name, "date", date)
	}
	return sum(api.EvSubLow, "%s: the plan has used 90%% of its data", "name", name)
}
