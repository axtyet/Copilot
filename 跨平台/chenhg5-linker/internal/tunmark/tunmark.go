// Package tunmark marks, for the whole computer, that enhanced mode (TUN)
// runs. Routes and the TUN adapter are system-wide, so on Windows only one
// account can have enhanced mode on at a time: the process that runs it
// (an elevated Linker or the Linker Helper) holds the mark, and a start
// in another one is refused with core.ErrTUNOtherAccount before it
// touches the adapter or the routes (docs/design-windows-all-users.md).
package tunmark
