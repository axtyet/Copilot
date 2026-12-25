package client

import (
	"context"
	"fmt"
	"net/http"
	"time"
)

// Answering reports whether a daemon for home answers its API now.
func Answering(home string) bool {
	c, err := New(home)
	if err != nil {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	return c.Do(ctx, http.MethodGet, "/v1/status", nil, nil) == nil
}

// WaitGone waits until no daemon for home answers, for at most timeout:
// a Linker that restarts itself waits for the one it replaces to quit, so
// two daemons never compete for the profile and the proxy port.
func WaitGone(home string, timeout time.Duration) error {
	deadline := time.Now().Add(timeout)
	for Answering(home) {
		if time.Now().After(deadline) {
			return fmt.Errorf("the previous Linker for %s did not quit within %s; quit it and open Linker again", home, timeout)
		}
		time.Sleep(300 * time.Millisecond)
	}
	return nil
}
