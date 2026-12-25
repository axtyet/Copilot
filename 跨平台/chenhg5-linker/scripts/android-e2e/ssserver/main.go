// Command ssserver runs a sing-box config with Linker's embedded core until
// it is interrupted. scripts/android-e2e uses it as the "remote server": a
// Shadowsocks inbound whose direct outbound always dials 127.0.0.1, so a
// TEST-NET address answers only through the proxy.
package main

import (
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"github.com/chenhg5/linker/internal/core/singbox"
)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: ssserver config.json")
		os.Exit(2)
	}
	cfg, err := os.ReadFile(os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	c := singbox.New()
	if err := c.Start(cfg); err != nil {
		fmt.Fprintln(os.Stderr, "start:", err)
		os.Exit(1)
	}
	fmt.Println("ssserver: up")
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, os.Interrupt, syscall.SIGTERM)
	<-sig
	_ = c.Stop()
}
