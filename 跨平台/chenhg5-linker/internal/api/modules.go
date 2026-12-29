package api

import (
	"time"

	"github.com/chenhg5/linker/internal/profile"
)

// ModuleInfo is one module (GET /v1/modules): a set of rules, hosts and
// per-domain DNS servers laid over the profile while it is enabled, after
// temporary rules and before the person's rules, in list order. Source is
// "text" for a pasted or local module, else its https address (masked
// unless ?secrets=true: it may carry a token).
type ModuleInfo struct {
	Name        string `json:"name"`
	Description string `json:"description,omitempty"`
	Source      string `json:"source"`
	Remote      bool   `json:"remote"`
	// Subscription: the module is this subscription's rules and policy
	// groups (rules_and_groups; Source is ModuleSourceSubscription). It
	// follows the subscription's updates: it cannot be checked or
	// removed on its own.
	Subscription string `json:"subscription,omitempty"`
	Interval     string `json:"interval,omitempty"` // remote: how often it is checked
	Enabled      bool   `json:"enabled"`
	// Via is where rules go whose policy Linker does not have (PROXY,
	// say): proxy (the home page choice), auto, a country, node:<name>,
	// direct.
	Via       string   `json:"via"`
	Rules     []string `json:"rules"` // as they are used: unknown policies mapped
	Hosts     int      `json:"hosts"`
	DNSPolicy int      `json:"dns_policy"`
	// Skipped: what the module had that Linker does not take, and why.
	Skipped []profile.ModuleSkip `json:"skipped,omitempty"`
	// LeftOut: rules not used now (a rule list not subscribed, say).
	LeftOut   []string  `json:"left_out,omitempty"`
	Added     time.Time `json:"added"`
	Updated   time.Time `json:"updated"`
	Checked   time.Time `json:"checked,omitempty"`
	LastError string    `json:"last_error,omitempty"`
	// Update is a newer version waiting to be looked at and applied.
	Update *ModulePreview `json:"update,omitempty"`
}

// ModuleSourceSubscription is ModuleInfo.Source of a subscription's
// rules and groups.
const ModuleSourceSubscription = "subscription"

// ModuleList is GET /v1/modules.
type ModuleList struct {
	Modules []ModuleInfo `json:"modules"`
}

// ModuleSource is POST /v1/modules/preview: a module to add, by https
// address or as text (Linker's YAML or a Surge .sgmodule). Name renames
// it; Via is where rules with unknown policies go (default proxy);
// Interval is how often a remote one is checked (default 24h).
type ModuleSource struct {
	URL      string `json:"url,omitempty"`
	Text     string `json:"text,omitempty"`
	Name     string `json:"name,omitempty"`
	Via      string `json:"via,omitempty"`
	Interval string `json:"interval,omitempty"`
}

// ModulePreview is what adding or updating a module would do, to look at
// before POST /v1/modules/apply {preview_id}. Nothing changes until then.
type ModulePreview struct {
	PreviewID   string    `json:"preview_id,omitempty"` // empty: nothing to apply (no change)
	Kind        string    `json:"kind"`                 // add or update
	Name        string    `json:"name"`
	Description string    `json:"description,omitempty"`
	Expires     time.Time `json:"expires,omitempty"`
	Rules       int       `json:"rules"`
	Hosts       int       `json:"hosts"`
	DNSPolicy   int       `json:"dns_policy"`
	// Sites are sites and kinds of site its rules route (up to 30);
	// SitesMore how many more.
	Sites     []string `json:"sites"`
	SitesMore int      `json:"sites_more,omitempty"`
	// Overrides are the person's own site, category (category:<id>) and
	// list (list:<name>) routes its rules decide instead: a module's
	// rules come first.
	Overrides []string             `json:"overrides,omitempty"`
	Skipped   []profile.ModuleSkip `json:"skipped,omitempty"`
	// An update's differences from the version in use.
	RulesAdded   []string `json:"rules_added,omitempty"`
	RulesRemoved []string `json:"rules_removed,omitempty"`
	HostsChanged []string `json:"hosts_changed,omitempty"` // names added, removed or changed
	DNSChanged   []string `json:"dns_changed,omitempty"`   // matches added, removed or changed
	Unchanged    bool     `json:"unchanged,omitempty"`
}

// ModuleApply is POST /v1/modules/apply: add or update as previewed.
type ModuleApply struct {
	PreviewID string `json:"preview_id"`
	DryRun    bool   `json:"dry_run,omitempty"`
}

// ModuleRef is POST /v1/modules/enable, /disable, /remove and /update
// (which previews the newer version of a remote module).
type ModuleRef struct {
	Name   string `json:"name"`
	DryRun bool   `json:"dry_run,omitempty"`
}

// ModuleSet is POST /v1/modules/set: where unknown policies go, how often
// a remote module is checked, its place in the list (0 = first). Unset
// fields keep their value.
type ModuleSet struct {
	Name     string `json:"name"`
	Via      string `json:"via,omitempty"`
	Interval string `json:"interval,omitempty"`
	Position *int   `json:"position,omitempty"`
	DryRun   bool   `json:"dry_run,omitempty"`
}
