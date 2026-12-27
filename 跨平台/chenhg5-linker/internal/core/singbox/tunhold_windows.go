package singbox

import "github.com/chenhg5/linker/internal/tunmark"

// tunHold marks, for the whole computer, that this process runs enhanced
// mode (tunmark): on Windows only one account at a time can. Tests
// replace it.
var tunHold = tunmark.Hold
