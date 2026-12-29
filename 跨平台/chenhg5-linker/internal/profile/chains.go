package profile

import (
	"fmt"
	"strings"

	"github.com/chenhg5/linker/internal/node"
)

// resolveChains checks p.ChainedLines, claims the names of those
// available now in names and returns their lines: each a copy of its exit
// named after the chain (Chains, set later, sends it via its entry).
// names holds the lines and groups so far; deleted says whether a name is
// a group an override deletes. A chain whose entry or exit is gone (a
// subscription dropped it) is unavailable, not an error: the profile
// keeps loading and what names the chain treats it as gone until the
// member is back.
func (r *Resolved) resolveChains(names map[string]string, deleted func(string) bool, errs *[]error) []node.Node {
	chains := r.ChainedLines
	if len(chains) == 0 {
		return nil
	}
	nodes := map[string]node.Node{}
	for _, n := range r.Nodes {
		nodes[n.Name] = n
	}
	index := map[string]int{}
	bad := make([]bool, len(chains))
	fail := func(i int, format string, args ...any) {
		bad[i] = true
		*errs = append(*errs, fmt.Errorf("chain %q: "+format, append([]any{chains[i].Line()}, args...)...))
	}
	for i, c := range chains {
		line := c.Line()
		switch {
		case strings.TrimSpace(c.Entry) == "" || strings.TrimSpace(c.Exit) == "":
			fail(i, "needs an entry and an exit")
		case c.Entry == c.Exit:
			fail(i, "the entry and the exit are the same line")
		case line == PolicyDirect || line == PolicyReject:
			fail(i, "%s is a built-in policy name", line)
		case c.Entry == PolicyDirect || c.Entry == PolicyReject:
			// The exit's own connection is direct already; REJECT would
			// fail every connection.
			fail(i, "the entry %s is not a proxy; use the exit line itself to connect directly", c.Entry)
		case c.Exit == PolicyDirect || c.Exit == PolicyReject:
			fail(i, "the exit %s is not a line; the exit must be a line", c.Exit)
		}
		if j, dup := index[line]; dup {
			fail(i, "name already used by chain %d", j+1)
			continue
		}
		index[line] = i
		if prev, taken := names[line]; taken {
			fail(i, "name already used by %s", prev)
		}
	}
	r.ChainStates = make([]ChainState, len(chains))
	state := make([]int, len(chains)) // 0 new, 1 settling, 2 settled
	var out []node.Node
	var settle func(i int, path []string)
	settle = func(i int, path []string) {
		switch state[i] {
		case 1:
			loop := append(path[indexOf(path, chains[i].Line()):], chains[i].Line())
			fail(i, "%w: %s", ErrCycle, strings.Join(loop, " -> "))
			return
		case 2:
			return
		}
		state[i] = 1
		c := chains[i]
		st := ChainState{Chain: c, Line: c.Line()}
		exit, isNode := nodes[c.Exit]
		switch _, isChain := index[c.Exit]; {
		case bad[i]:
		case isChain:
			fail(i, "the exit %q is a chain; the exit must be a line", c.Exit)
		case names[c.Exit] == "group":
			fail(i, "the exit %q is a group; the exit must be a line", c.Exit)
		case !isNode && deleted(c.Exit):
			fail(i, "unknown exit %q (an override deletes that group)", c.Exit)
		case !isNode:
			st.Missing = c.Exit
		case exit.Type == node.TypeWireGuard:
			// A copy would be a second WireGuard peer with the same key:
			// the server keeps one address per key, so the two would take
			// it from each other and both break. A subscription can make
			// a line WireGuard: the chain is unavailable (and a write that
			// makes such a chain is refused, as new gone references are).
			st.Missing, st.Why = c.Exit, ChainWhyWireGuard
		}
		if j, isChain := index[c.Entry]; isChain && !bad[i] {
			settle(j, append(path, st.Line))
			switch {
			case bad[j]:
				bad[i] = true // its entry is refused: that error says why
			case r.ChainStates[j].Missing != "" && st.Missing == "":
				st.Missing = c.Entry
			}
		} else if _, ok := names[c.Entry]; !ok && !bad[i] {
			if deleted(c.Entry) {
				fail(i, "unknown entry %q (an override deletes that group)", c.Entry)
			} else if st.Missing == "" {
				st.Missing = c.Entry
			}
		}
		if st.Missing != "" {
			r.Gone = append(r.Gone, GoneRef{Where: "chain", Name: st.Line, Policy: st.Missing, Why: st.Why})
		}
		if !bad[i] && st.Missing == "" {
			names[st.Line] = "chain"
			exit.Name = st.Line
			out = append(out, exit)
		}
		r.ChainStates[i] = st
		state[i] = 2
	}
	for i := range chains {
		settle(i, nil)
	}
	return out
}

func indexOf(xs []string, x string) int {
	for i, v := range xs {
		if v == x {
			return i
		}
	}
	return 0
}
