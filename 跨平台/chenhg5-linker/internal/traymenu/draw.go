package traymenu

import "time"

// DrawStep is what drawing a new model does to the drawn menu.
type DrawStep int

const (
	// DrawLabels relabels the drawn items in place (the shape is the
	// same), or, when a rebuild is due but waits, as far as it can.
	DrawLabels DrawStep = iota
	// DrawRebuild clears the menu and draws it again.
	DrawRebuild
)

// PlanDraw decides how to draw a model of shape over a menu drawn with
// drawnShape: relabel in place when only labels changed; rebuild when the
// shape did, but not again within gap of the last rebuild (since) unless
// a click asked (force). A rebuild that waits leaves the old shape, and a
// later draw catches up.
func PlanDraw(drawnShape, shape string, force bool, since, gap time.Duration) DrawStep {
	if shape != drawnShape && (force || since >= gap) {
		return DrawRebuild
	}
	return DrawLabels
}
