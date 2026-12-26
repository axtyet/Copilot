package update

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
)

// RollbackName is where TakePrevious puts the kept copy named name, in
// the updates folder, for the installer: the installers keep what they
// replace in the updates folder's PreviousDir, so the copy must leave it
// first. The kept Linker.app.previous becomes Linker.app again, the name
// InstallMacApp installs from.
func RollbackName(name string) string {
	if name == MacPreviousName {
		return "Linker.app"
	}
	return "rollback-" + name
}

// TakePrevious moves the kept copy name out of updatesDir's PreviousDir,
// to RollbackName(name) beside it, and returns its new path. A rename on
// the same disk; a rename keeps a macOS app's signature valid.
func TakePrevious(updatesDir, name string) (string, error) {
	if name == "" || filepath.Base(name) != name {
		return "", errors.New("no previous copy")
	}
	src := filepath.Join(PreviousDir(updatesDir), name)
	if _, err := os.Stat(src); err != nil {
		return "", err
	}
	dst := filepath.Join(updatesDir, RollbackName(name))
	os.RemoveAll(dst)
	if err := os.Rename(src, dst); err != nil {
		return "", err
	}
	return dst, nil
}

// PutBack undoes TakePrevious when going back failed before anything was
// replaced.
func PutBack(updatesDir, taken, name string) error {
	dir := PreviousDir(updatesDir)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	return os.Rename(taken, filepath.Join(dir, name))
}

// FileSum is the SHA-256 of the file at path, in hex; "" for a folder (a
// macOS app, whose signature InstallMacApp checks instead).
func FileSum(path string) (string, error) {
	fi, err := os.Stat(path)
	if err != nil || fi.IsDir() {
		return "", err
	}
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}
