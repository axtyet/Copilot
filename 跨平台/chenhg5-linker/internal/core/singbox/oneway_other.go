//go:build !linux

package singbox

import "github.com/sagernet/sing-box/option"

func startOneWay(option.Options, func(string)) (stop func()) { return func() {} }
