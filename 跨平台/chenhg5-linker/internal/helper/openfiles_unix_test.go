//go:build darwin || linux

package helper

import (
	"os"
	"testing"
)

func TestOpenFiles(t *testing.T) {
	before, limit := openFiles()
	if before < 3 || limit != 0 && limit < before {
		t.Fatalf("%d open, limit %d", before, limit)
	}
	for range 200 {
		f, err := os.Open(os.DevNull)
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
	}
	// A few of the test process's own may come and go meanwhile.
	if after, _ := openFiles(); after < before+190 || after > before+210 {
		t.Fatalf("%d open after opening 200 more, %d before", after, before)
	}
}
