package update

import (
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"syscall"
)

// InstallAppImage replaces the AppImage at image with newImage (checksum
// verified): the new file is copied next to it and renamed over it, which
// is atomic, and a running image keeps working from the old file. With
// relaunch, the new image is started once process pid has exited (one
// Linker per data folder). The caller then quits.
func InstallAppImage(newImage, image string, pid int, relaunch bool) error {
	if image == "" {
		return fmt.Errorf("not running from an AppImage")
	}
	fi, err := os.Stat(image)
	if err != nil {
		return err
	}
	tmp := image + ".new"
	in, err := os.Open(newImage)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, fi.Mode().Perm()|0o100)
	if err != nil {
		return fmt.Errorf("cannot write next to %s (move the AppImage to a folder you can write, e.g. ~/Applications): %w", filepath.Base(image), err)
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		os.Remove(tmp)
		return err
	}
	if err := out.Close(); err != nil {
		os.Remove(tmp)
		return err
	}
	// The running image is kept for going back when the disk has room: a
	// hard link where it can be (the same disk; the rename below leaves
	// the link pointing at the old file), else a copy. It becomes the
	// previous copy only once the new image is in place.
	previous := PreviousDir(filepath.Dir(newImage))
	hold := previous + ".hold" // the old image until the new one is in place
	staged := ""
	os.RemoveAll(hold)
	if RoomToKeep(previous, fi.Size()) {
		staged = filepath.Join(hold, filepath.Base(image))
		if err := os.MkdirAll(hold, 0o700); err != nil || (os.Link(image, staged) != nil && copyTo(image, staged) != nil) {
			staged = ""
		}
	}
	if err := os.Rename(tmp, image); err != nil {
		os.Remove(tmp)
		os.RemoveAll(hold)
		return err
	}
	if staged == "" || keepPrevious(staged, previous, filepath.Base(image)) != nil {
		os.RemoveAll(previous)
	}
	os.RemoveAll(hold)
	if !relaunch {
		return nil
	}
	// A detached shell waits for this process, then starts the new image.
	script := `while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; exec "$2"`
	cmd := exec.Command("/bin/sh", "-c", script, "sh", strconv.Itoa(pid), image)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	cmd.Stdin, cmd.Stdout, cmd.Stderr = nil, nil, nil
	return cmd.Start()
}
