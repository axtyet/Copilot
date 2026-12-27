package cli

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"strings"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

func migrateProfile(ctx context.Context, e *Env) (any, error) {
	req := api.ProfileMigration{ID: e.Str("from"), DryRun: dry(e), PreviewID: e.Str("preview"), Override: overrides(e), KeepRules: keepRules(e)}
	if !req.DryRun && req.PreviewID == "" {
		var preview api.ProfileMigrationResult
		if err := call(ctx, e, http.MethodPost, "/v1/profile/migrate", api.ProfileMigration{ID: req.ID, DryRun: true, KeepRules: req.KeepRules}, &preview); err != nil {
			return nil, err
		}
		req.PreviewID = preview.PreviewID
	}
	return do[api.ProfileMigrationResult](ctx, e, http.MethodPost, "/v1/profile/migrate", req)
}

func humanDetectedProfiles(w io.Writer, v any) {
	for _, p := range v.(api.ProfileDetection).Profiles {
		status := "ready"
		if p.Reason != "" {
			status = p.Reason
		}
		fmt.Fprintf(w, "%s  %s  %s  %d nodes  %d groups  %s\n", p.ID, p.Software, p.Name, p.Proxies, p.Groups, status)
	}
}

func humanMigratedProfile(w io.Writer, v any) {
	r := v.(api.ProfileMigrationResult)
	humanChange(w, r.Change)
	fmt.Fprintf(w, "%d proxies, %d groups, %d rules\n", r.Proxies, r.Groups, r.Rules)
	if r.PreviewID != "" {
		fmt.Fprintf(w, "preview: %s\n", r.PreviewID)
	}
	for _, d := range r.Dropped {
		fmt.Fprintf(w, "skipped %s: %s\n", d.Item, d.Reason)
	}
	humanOwnRules(w, r.ClashImportResult)
	humanImportSettings(w, r.Settings)
}

// overrides is --override, repeatable or comma-separated.
func overrides(e *Env) []string {
	var out []string
	for _, v := range e.Strs("override") {
		for _, k := range strings.Split(v, ",") {
			if k = strings.TrimSpace(k); k != "" {
				out = append(out, k)
			}
		}
	}
	return out
}

var keepRulesFlag = FlagSpec{Name: "keep-rules", Kind: KindString, Enum: []string{"yes", "no"},
	Usage: "keep the rules you added above the imported ones (default: yes when Linker knows which are yours, own_rules_known in the result; else they are only listed)"}

func keepRules(e *Env) *bool {
	v := e.Str("keep-rules")
	if v == "" {
		return nil
	}
	keep := v == "yes"
	return &keep
}

// humanOwnRules says what an import does with the rules the person added.
func humanOwnRules(w io.Writer, r api.ClashImportResult) {
	if len(r.OwnRules) == 0 {
		return
	}
	switch {
	case r.OwnRulesKept:
		fmt.Fprintf(w, "your own rules, above the imported ones (--keep-rules no to leave them out):\n")
	case r.OwnRulesKnown:
		fmt.Fprintf(w, "your own rules, not kept:\n")
	default:
		fmt.Fprintf(w, "rules the configuration does not have, not kept; Linker cannot tell which you added (--keep-rules yes to keep them):\n")
	}
	for _, o := range r.OwnRules {
		switch {
		case o.Problem != "":
			fmt.Fprintf(w, "  %s  (cannot be kept: %s)\n", o.Rule, o.Problem)
		case o.Becomes != "":
			fmt.Fprintf(w, "  %s  (becomes %s)\n", o.Rule, o.Becomes)
		default:
			fmt.Fprintf(w, "  %s\n", o.Rule)
		}
	}
}

// humanImportSettings lists this computer's settings that an imported
// config sets differently, and which one won.
func humanImportSettings(w io.Writer, settings []profile.LocalSetting) {
	for _, s := range settings {
		if s.Overridden {
			fmt.Fprintf(w, "setting %s: took the config's %s (was %s)\n", s.Key, s.Imported, s.Current)
		} else {
			fmt.Fprintf(w, "setting %s: kept %s (config has %s; --override %s to take it)\n", s.Key, s.Current, s.Imported, s.Key)
		}
	}
}
