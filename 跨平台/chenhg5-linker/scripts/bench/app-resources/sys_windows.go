package main

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const (
	detachedWeb = false
	memMeaning  = "private working set, the Memory column of Task Manager"
)

var (
	psapi                = windows.NewLazySystemDLL("psapi.dll")
	getProcessMemoryInfo = psapi.NewProc("GetProcessMemoryInfo")
	user32               = windows.NewLazySystemDLL("user32.dll")
	findWindow           = user32.NewProc("FindWindowW")
	postMessage          = user32.NewProc("PostMessageW")
)

// memoryCounters is PROCESS_MEMORY_COUNTERS_EX2 (Windows 10 22H2 and
// Server 2022 updates onwards).
type memoryCounters struct {
	cb                         uint32
	pageFaultCount             uint32
	peakWorkingSetSize         uintptr
	workingSetSize             uintptr
	quotaPeakPagedPoolUsage    uintptr
	quotaPagedPoolUsage        uintptr
	quotaPeakNonPagedPoolUsage uintptr
	quotaNonPagedPoolUsage     uintptr
	pagefileUsage              uintptr
	peakPagefileUsage          uintptr
	privateUsage               uintptr
	privateWorkingSetSize      uintptr
	sharedCommitUsage          uint64
}

func listProcs() ([]procInfo, error) {
	snap, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil, err
	}
	defer windows.CloseHandle(snap)
	var e windows.ProcessEntry32
	e.Size = uint32(unsafe.Sizeof(e))
	var out []procInfo
	for err = windows.Process32First(snap, &e); err == nil; err = windows.Process32Next(snap, &e) {
		p := procInfo{pid: int(e.ProcessID), ppid: int(e.ParentProcessID), name: windows.UTF16ToString(e.ExeFile[:])}
		if h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, e.ProcessID); err == nil {
			var created, exited, kernel, user windows.Filetime
			if windows.GetProcessTimes(h, &created, &exited, &kernel, &user) == nil {
				p.start = created.Nanoseconds()
				p.cpu = ticks(kernel) + ticks(user)
			}
			_ = windows.CloseHandle(h)
		}
		out = append(out, p)
	}
	return out, nil
}

// ticks is a duration in a FILETIME (100 ns units), in seconds.
func ticks(f windows.Filetime) float64 {
	return float64(uint64(f.HighDateTime)<<32|uint64(f.LowDateTime)) / 1e7
}

func fillMemory(ps []procInfo) error {
	for i := range ps {
		h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, uint32(ps[i].pid))
		if err != nil {
			continue // gone meanwhile
		}
		var c memoryCounters
		c.cb = uint32(unsafe.Sizeof(c))
		r, _, err := getProcessMemoryInfo.Call(uintptr(h), uintptr(unsafe.Pointer(&c)), uintptr(c.cb))
		_ = windows.CloseHandle(h)
		if r == 0 {
			return fmt.Errorf("GetProcessMemoryInfo of %s: %v", ps[i].name, err)
		}
		ps[i].rss = float64(c.workingSetSize) / (1 << 20)
		ps[i].mem = float64(c.privateWorkingSetSize) / (1 << 20)
	}
	return nil
}

// interrupt: a windowed app gets no console signal, so it is ended. What
// the next start needs is on disk already.
func interrupt(p *os.Process) { _ = p.Kill() }

// closeWindow sends what a click on the close button sends.
func closeWindow() error {
	const wmClose = 0x0010
	for _, title := range []string{"Linker Preview", "Linker"} {
		name, err := windows.UTF16PtrFromString(title)
		if err != nil {
			return err
		}
		if h, _, _ := findWindow.Call(0, uintptr(unsafe.Pointer(name))); h != 0 {
			if r, _, err := postMessage.Call(h, wmClose, 0, 0); r == 0 {
				return fmt.Errorf("PostMessage: %v", err)
			}
			return nil
		}
	}
	return fmt.Errorf("no Linker window found")
}

func screenshot(path string) error {
	script := `Add-Type -AssemblyName System.Windows.Forms,System.Drawing
$b = [System.Windows.Forms.SystemInformation]::VirtualScreen
$i = New-Object System.Drawing.Bitmap $b.Width, $b.Height
[System.Drawing.Graphics]::FromImage($i).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
$i.Save($env:SHOT)`
	cmd := exec.Command("powershell", "-NoProfile", "-Command", script)
	cmd.Env = append(os.Environ(), "SHOT="+path)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("powershell: %v %s", err, bytes.TrimSpace(out))
	}
	return fileSaved(path)
}

func cpuModel() string {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, `HARDWARE\DESCRIPTION\System\CentralProcessor\0`, registry.QUERY_VALUE)
	if err != nil {
		return "unknown CPU"
	}
	defer k.Close()
	s, _, err := k.GetStringValue("ProcessorNameString")
	if err != nil {
		return "unknown CPU"
	}
	return strings.TrimSpace(s)
}
