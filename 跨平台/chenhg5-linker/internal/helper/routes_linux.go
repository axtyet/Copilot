package helper

import (
	"errors"

	"github.com/sagernet/netlink"
	"golang.org/x/sys/unix"
)

// cleanupRoutes removes the policy rules and routes enhanced mode added in
// this helper's own range (routeRange). The core removes them when it stops;
// a helper killed outright leaves its rules behind, harmless but untidy
// (their table is empty once the interface is gone), until this runs at the
// next start. Rules outside the range belong to other programs and are
// never touched.
func cleanupRoutes(dir string) error {
	table, first := routeRange(dir)
	var errs []error
	for _, family := range []int{netlink.FAMILY_V4, netlink.FAMILY_V6} {
		rules, err := netlink.RuleList(family)
		if errors.Is(err, unix.EAFNOSUPPORT) {
			continue // no IPv6 on this system
		}
		if err != nil {
			errs = append(errs, err)
			continue
		}
		for _, r := range rules {
			if r.Table != table && (r.Priority < first || r.Priority >= first+ruleSpan) {
				continue
			}
			// Delete by priority (and table) alone: echoing every listed
			// attribute back is refused for goto and nop rules.
			del := netlink.NewRule()
			del.Family, del.Priority = family, r.Priority
			if r.Table == table {
				del.Table = table
			}
			if err := netlink.RuleDel(del); err != nil && !errors.Is(err, unix.ENOENT) {
				errs = append(errs, err)
			}
		}
		routes, err := netlink.RouteListFiltered(family, &netlink.Route{Table: table}, netlink.RT_FILTER_TABLE)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		for _, rt := range routes {
			rt := rt
			if err := netlink.RouteDel(&rt); err != nil && !errors.Is(err, unix.ESRCH) {
				errs = append(errs, err)
			}
		}
	}
	return errors.Join(errs...)
}
