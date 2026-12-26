package sysproxy

import "testing"

func TestWindowsOverrideBracketsIPv6(t *testing.T) {
	got := windowsOverride(Bypass)
	want := "localhost;127.0.0.1;[::1];*.local;10.*;172.16.*;192.168.*;<local>"
	if got != want {
		t.Fatalf("ProxyOverride = %q, want %q", got, want)
	}
	if got := windowsOverride([]string{"fe80::1", "[::1]", "example.com"}); got != "[fe80::1];[::1];example.com" {
		t.Fatalf("got %q", got)
	}
}
