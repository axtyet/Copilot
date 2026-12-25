package backup

import "fmt"

// ruleDiff emits only added/deleted lines. Hirschberg's LCS uses linear
// working space; common prefixes/suffixes avoid comparing unchanged lists.
func ruleDiff(a, b []string) []Difference {
	out := []Difference{}
	var walk func([]string, []string, int, int)
	walk = func(a, b []string, ai, bi int) {
		for len(a) > 0 && len(b) > 0 && a[0] == b[0] {
			a = a[1:]
			b = b[1:]
			ai++
			bi++
		}
		for len(a) > 0 && len(b) > 0 && a[len(a)-1] == b[len(b)-1] {
			a = a[:len(a)-1]
			b = b[:len(b)-1]
		}
		emit := func(kind string, line int, value string) {
			d := Difference{Section: "rules", Kind: kind, Name: fmt.Sprintf("Rule %d", line), Line: line}
			if kind == "added" {
				d.After = value
			} else {
				d.Before = value
			}
			out = append(out, d)
		}
		if len(a) == 0 {
			for i, v := range b {
				emit("added", bi+i+1, v)
			}
			return
		}
		if len(b) == 0 {
			for i, v := range a {
				emit("removed", ai+i+1, v)
			}
			return
		}
		if len(a) == 1 {
			at := -1
			for i, v := range b {
				if v == a[0] {
					at = i
					break
				}
			}
			if at < 0 {
				emit("removed", ai+1, a[0])
			}
			for i, v := range b {
				if i != at {
					emit("added", bi+i+1, v)
				}
			}
			return
		}
		mid := len(a) / 2
		left, right := lcsRow(a[:mid], b, false), lcsRow(a[mid:], b, true)
		split, best := 0, -1
		for j := 0; j <= len(b); j++ {
			if n := left[j] + right[len(b)-j]; n > best {
				split, best = j, n
			}
		}
		// Release rows before descending; only linear working memory is retained.
		left, right = nil, nil
		walk(a[:mid], b[:split], ai, bi)
		walk(a[mid:], b[split:], ai+mid, bi+split)
	}
	walk(a, b, 0, 0)
	return out
}
func lcsRow(a, b []string, reverse bool) []int {
	row := make([]int, len(b)+1)
	for i := range a {
		diagonal := 0
		for j := range b {
			av, bv := a[i], b[j]
			if reverse {
				av, bv = a[len(a)-1-i], b[len(b)-1-j]
			}
			previous := row[j+1]
			if av == bv {
				row[j+1] = diagonal + 1
			} else {
				row[j+1] = max(row[j], row[j+1])
			}
			diagonal = previous
		}
	}
	return row
}

// BulkRuleEdit counts logical edits, not the positions shifted by an insert.
// One replacement or one move is a single edit (one delete and one insert).
// Explicit batch operations should still request their own recovery point.
func BulkRuleEdit(before, after []string) bool {
	added, removed := 0, 0
	for _, change := range ruleDiff(before, after) {
		if change.Kind == "added" {
			added++
		} else {
			removed++
		}
	}
	return max(added, removed) >= 2
}
