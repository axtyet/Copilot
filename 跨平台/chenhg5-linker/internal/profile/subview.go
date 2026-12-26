package profile

import (
	"fmt"
	"regexp"
	"strings"

	"github.com/chenhg5/linker/internal/node"
)

// RenameRule rewrites subscription node names: Pattern is a regular
// expression, Replace its replacement ($1 for groups; empty removes the
// match). Rules apply in order.
type RenameRule struct {
	Pattern string `yaml:"pattern" json:"pattern"`
	Replace string `yaml:"replace" json:"replace"`
	// Unknown keeps keys this version does not know, so saving a profile
	// written by a newer Linker does not drop them.
	Unknown map[string]any `yaml:",inline" json:"-"`
}

// SubscriptionNode is one node of a subscription as the profile sees it.
type SubscriptionNode struct {
	Original string `json:"original"` // the provider's name
	Name     string `json:"name"`     // after renaming
	Kept     bool   `json:"kept"`     // passes filter and exclude
}

// subView holds a subscription's compiled filter, exclude and renames.
type subView struct {
	filter, exclude *regexp.Regexp
	rename          []*regexp.Regexp
	replace         []string
	flag            bool
}

func compileView(s Subscription) (*subView, error) {
	v := &subView{flag: s.Flag}
	var err error
	if s.Filter != "" {
		if v.filter, err = regexp.Compile(s.Filter); err != nil {
			return nil, fmt.Errorf("filter: %w", err)
		}
	}
	if s.Exclude != "" {
		if v.exclude, err = regexp.Compile(s.Exclude); err != nil {
			return nil, fmt.Errorf("exclude: %w", err)
		}
	}
	for i, r := range s.Rename {
		if r.Pattern == "" {
			return nil, fmt.Errorf("rename[%d]: empty pattern", i)
		}
		re, err := regexp.Compile(r.Pattern)
		if err != nil {
			return nil, fmt.Errorf("rename[%d]: %w", i, err)
		}
		v.rename = append(v.rename, re)
		v.replace = append(v.replace, r.Replace)
	}
	return v, nil
}

// apply names and filters one node. countryOf (may be nil) is where a
// node's traffic was measured to exit, by node name.
func (v *subView) apply(name string, countryOf CountryOf) SubscriptionNode {
	out := SubscriptionNode{Original: name, Name: name}
	out.Kept = (v.filter == nil || v.filter.MatchString(name)) && (v.exclude == nil || !v.exclude.MatchString(name))
	for i, re := range v.rename {
		out.Name = re.ReplaceAllString(out.Name, v.replace[i])
	}
	out.Name = strings.Join(strings.Fields(out.Name), " ")
	if out.Name == "" {
		out.Name = name // a rename must not leave a node without a name
	}
	if v.flag && !node.HasFlag(out.Name) {
		code := ""
		if countryOf != nil {
			code = countryOf(out.Name)
		}
		if code == "" {
			code = node.GuessCountry(out.Name)
		}
		if code == "" {
			code = node.GuessCountry(name)
		}
		if f := node.Flag(code); f != "" {
			out.Name = f + " " + out.Name
		}
	}
	return out
}

// SubscriptionView names and filters a subscription's nodes as the
// profile will use them: filter keeps, exclude drops (both match the
// provider's name), then the renames apply in order, then the flag.
func SubscriptionView(s Subscription, names []string, countryOf CountryOf) ([]SubscriptionNode, error) {
	v, err := compileView(s)
	if err != nil {
		return nil, err
	}
	out := make([]SubscriptionNode, len(names))
	for i, n := range names {
		out[i] = v.apply(n, countryOf)
	}
	return out, nil
}
