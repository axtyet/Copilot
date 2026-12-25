package localpipe

import (
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc/mgr"
)

func TestServiceObjectCannotBeReconfiguredByNormalToken(t *testing.T) {
	for _, test := range []struct {
		sddl string
		want bool
	}{
		{ServiceSDDL, true},
		{"O:S-1-5-21-1-2-3-1001D:P(A;;GA;;;SY)(A;;GA;;;BA)", false},
		{"O:BAD:NO_ACCESS_CONTROL", false},
		{"O:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;0x2;;;BU)", false},
		{"O:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;WD;;;BU)", false},
		{"O:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;0x20005;;;BU)", true},
	} {
		sd, err := windows.SecurityDescriptorFromString(test.sddl)
		if err != nil {
			t.Fatal(err)
		}
		if err := checkServiceDescriptor(sd); (err == nil) != test.want {
			t.Fatalf("service ACL %s accepted=%v want=%v: %v", test.sddl, err == nil, test.want, err)
		}
	}
}

func TestServiceIdentityCannotAcceptAnotherExecutableOrAccount(t *testing.T) {
	binary, label := `C:\Program Files\Linker\LinkerHelper.exe`, "dev.linker.helper"
	good := mgr.Config{BinaryPathName: windows.ComposeCommandLine([]string{binary, "--helper-run", "--label", label}),
		ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, ServiceStartName: "LocalSystem"}
	if !validServiceConfig(good, binary, label) {
		t.Fatal("valid service rejected")
	}
	alias := good
	alias.ServiceStartName = `NT AUTHORITY\LocalSystem`
	if !validServiceConfig(alias, binary, label) {
		t.Fatal("LocalSystem account alias rejected")
	}
	for name, change := range map[string]func(*mgr.Config){
		"different account": func(c *mgr.Config) { c.ServiceStartName = `.\someone` },
		"shared process":    func(c *mgr.Config) { c.ServiceType = windows.SERVICE_WIN32_SHARE_PROCESS },
		"user writable payload": func(c *mgr.Config) {
			c.BinaryPathName = windows.ComposeCommandLine([]string{`C:\Users\someone\Linker.exe`, "--helper-run", "--label", label})
		},
		"unquoted path": func(c *mgr.Config) { c.BinaryPathName = binary + " --helper-run --label " + label },
		"different label": func(c *mgr.Config) {
			c.BinaryPathName = windows.ComposeCommandLine([]string{binary, "--helper-run", "--label", label + ".preview"})
		},
		"config override": func(c *mgr.Config) { c.BinaryPathName += ` --dir C:\Users\someone` },
	} {
		t.Run(name, func(t *testing.T) {
			c := good
			change(&c)
			if validServiceConfig(c, binary, label) {
				t.Fatal("unsafe service accepted")
			}
		})
	}
}

func TestServiceLocationsAreIsolatedAndIgnoreEnvironment(t *testing.T) {
	t.Setenv("ProgramFiles", `C:\Users\attacker`)
	t.Setenv("ProgramData", `C:\Users\attacker`)
	n1, b1, d1, p1, e1 := ServiceLocation("dev.linker.helper")
	n2, b2, d2, p2, e2 := ServiceLocation("dev.linker.helper.preview")
	if e1 != nil || e2 != nil {
		t.Fatalf("known folders: %v %v", e1, e2)
	}
	if n1 == n2 || b1 == b2 || d1 == d2 || p1 == p2 {
		t.Fatal("stable/preview overlap")
	}
	for _, path := range []string{b1, d1, b2, d2} {
		if !filepath.IsAbs(path) || strings.Contains(strings.ToLower(path), "attacker") {
			t.Fatalf("unsafe known folder: %q", path)
		}
	}
	for _, label := range []string{"", "../elsewhere", "dev.linker.helper.evil", `dev.linker.helper\extra`} {
		if _, _, _, _, err := ServiceLocation(label); err == nil {
			t.Fatalf("accepted label %q", label)
		}
	}
}
