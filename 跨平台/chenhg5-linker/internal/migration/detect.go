// Package migration discovers foreign proxy profiles without modifying them.
package migration

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"time"

	"github.com/chenhg5/linker/internal/profile"
	"gopkg.in/yaml.v3"
)

const maxSize = 8 << 20
const maxEntries = 256

// Candidate is deliberately metadata only: no paths, node names or credentials.
type Candidate struct {
	ID         string    `json:"id"`
	Software   string    `json:"software"`
	Name       string    `json:"name"`
	Format     string    `json:"format"`
	ModifiedAt time.Time `json:"modified_at"`
	Proxies    int       `json:"proxies"`
	Groups     int       `json:"groups"`
	Current    bool      `json:"current"`
	Available  bool      `json:"available"`
	Reason     string    `json:"reason,omitempty"`
	ReasonCode string    `json:"reason_code,omitempty"`
}

// Options allows tests to supply a temporary source home independently of the
// Linker home. None of these fields are accepted by the HTTP API.
type Options struct {
	Home, AppData, Platform string
	SelectedClashX          []string
}

type location struct{ software, root, format, layout string }
type source struct {
	Candidate
	root, file string
	reason     string
}

type Detector struct {
	locations       []location
	selectedClashX  []string
	clashXSelection func() []string
}

func New(o Options) *Detector {
	if o.Platform == "" {
		o.Platform = runtime.GOOS
	}
	return &Detector{locations: knownLocations(o.Platform, o.Home, o.AppData), selectedClashX: slices.Clone(o.SelectedClashX)}
}

func System() *Detector {
	home, _ := os.UserHomeDir()
	data, _ := os.UserConfigDir()
	return &Detector{locations: platformLocations(home, data), clashXSelection: func() []string { return platformClashXFiles(home) }}
}

func idFor(root, file, software string) string {
	h := sha256.Sum256([]byte(software + "\x00" + root + "\x00" + file))
	return "source_" + hex.EncodeToString(h[:16])
}

func newSource(l location, file, name string, current bool) source {
	if name == "" {
		name = filepath.Base(file)
	}
	// Profile labels are display metadata, never URLs or arbitrary multiline text.
	if strings.Contains(name, "://") {
		name = "Configuration"
	}
	if i := strings.LastIndexAny(name, "/\\"); i >= 0 {
		name = name[i+1:]
	}
	name = strings.Map(func(r rune) rune {
		if r < 32 {
			return -1
		}
		return r
	}, name)
	if len([]rune(name)) > 160 {
		name = string([]rune(name)[:160])
	}
	return source{Candidate: Candidate{ID: idFor(l.root, file, l.software), Software: l.software, Name: name, Format: l.format, Current: current}, root: l.root, file: file}
}

// scopedRead refuses traversal, escaping symlinks, special files and oversized
// content. OpenRoot also protects the open itself against symlink replacement.
func scopedRead(root, file string) ([]byte, fs.FileInfo, string) {
	r, err := os.OpenRoot(root)
	if err != nil {
		return nil, nil, readReason(err)
	}
	defer r.Close()
	info, err := r.Stat(file)
	if err != nil {
		return nil, nil, readReason(err)
	}
	if !info.Mode().IsRegular() {
		return nil, info, "not a regular configuration file"
	}
	if cloudPlaceholder(info) || strings.HasSuffix(strings.ToLower(file), ".icloud") {
		return nil, info, "iCloud configuration has not been downloaded; download it in Finder first"
	}
	if info.Size() > maxSize {
		return nil, info, "configuration exceeds 8 MiB"
	}
	f, err := r.Open(file)
	if err != nil {
		return nil, info, readReason(err)
	}
	defer f.Close()
	info, err = f.Stat()
	if err != nil {
		return nil, nil, readReason(err)
	}
	if !info.Mode().IsRegular() {
		return nil, info, "not a regular configuration file"
	}
	if info.Size() > maxSize {
		return nil, info, "configuration exceeds 8 MiB"
	}
	body, err := io.ReadAll(io.LimitReader(f, maxSize+1))
	if err != nil {
		return nil, info, readReason(err)
	}
	if len(body) > maxSize {
		return nil, info, "configuration exceeds 8 MiB"
	}
	return body, info, ""
}

func readReason(err error) string {
	switch {
	case errors.Is(err, fs.ErrPermission):
		return "permission denied; grant access to this application's configuration"
	case errors.Is(err, fs.ErrNotExist):
		return "configuration is missing or has not been downloaded"
	default:
		return "cannot read configuration safely"
	}
}

func (d *Detector) sources() []source {
	var all []source
	for _, l := range d.locations {
		if len(all) >= maxEntries {
			break
		}
		switch l.layout {
		case "verge", "party":
			all = append(all, indexSources(l)...)
		default:
			found := flatSources(l)
			if l.layout == "clashx" {
				selected := d.selectedClashX
				if d.clashXSelection != nil && len(found) > 0 {
					selected = d.clashXSelection()
				}
				for i := range found {
					found[i].Current = slices.Contains(selected, found[i].file)
				}
			}
			all = append(all, found...)
		}
	}
	if len(all) > maxEntries {
		all = all[:maxEntries]
	}
	return all
}

func (d *Detector) Detect() []Candidate {
	result := []Candidate{}
	for _, s := range d.sources() {
		c, _, _ := inspect(s)
		result = append(result, c)
	}
	slices.SortStableFunc(result, func(a, b Candidate) int {
		if a.Software != b.Software {
			return strings.Compare(a.Software, b.Software)
		}
		if a.Current != b.Current {
			if a.Current {
				return -1
			}
			return 1
		}
		return strings.Compare(a.Name, b.Name)
	})
	return result
}

var ErrUnknown = errors.New("configuration ID was not found; detect configurations again")
var ErrUnavailable = errors.New("configuration is not readable or supported; detect configurations for its status")

// Read accepts only an ID reconstructed from the fixed discovery locations.
// The body is for the daemon's importer and must never be serialized to clients.
func (d *Detector) Read(id string) (Candidate, []byte, error) {
	for _, s := range d.sources() {
		if s.ID != id {
			continue
		}
		c, body, err := inspect(s)
		return c, body, err
	}
	return Candidate{}, nil, ErrUnknown
}

func inspect(s source) (Candidate, []byte, error) {
	c := s.Candidate
	if s.reason != "" {
		return unavailable(c, s.reason)
	}
	body, info, reason := scopedRead(s.root, s.file)
	if info != nil {
		c.ModifiedAt = info.ModTime()
	}
	if reason != "" {
		return unavailable(c, reason)
	}
	var p *profile.Profile
	var err error
	if c.Format == "surge" {
		p, _, err = profile.FromSurge(body)
	} else {
		p, _, err = profile.FromClash(body)
	}
	if err != nil {
		return unavailable(c, "configuration format is invalid or unsupported")
	}
	c.Proxies, c.Groups = len(p.Proxies), len(p.Groups)
	if c.Proxies == 0 && c.Groups == 0 {
		return unavailable(c, "configuration has no supported nodes or groups")
	}
	if _, err := p.Resolve(nil); err != nil {
		return unavailable(c, "configuration references are invalid or unsupported")
	}
	c.Available = true
	return c, body, nil
}

func unavailable(c Candidate, reason string) (Candidate, []byte, error) {
	c.Reason = reason
	switch {
	case strings.Contains(reason, "permission"):
		c.ReasonCode = "permission"
	case strings.Contains(reason, "iCloud"):
		c.ReasonCode = "cloud"
	case strings.Contains(reason, "missing"):
		c.ReasonCode = "missing"
	case strings.Contains(reason, "exceeds"):
		c.ReasonCode = "large"
	case strings.Contains(reason, "invalid"):
		c.ReasonCode = "invalid"
	case strings.Contains(reason, "no supported"):
		c.ReasonCode = "unsupported"
	default:
		c.ReasonCode = "unreadable"
	}
	return c, nil, ErrUnavailable
}

func flatSources(l location) []source {
	f, err := os.Open(l.root)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		s := newSource(l, ".", "Configuration folder", false)
		s.reason = readReason(err)
		return []source{s}
	}
	defer f.Close()
	entries, err := f.ReadDir(maxEntries)
	if err != nil && !errors.Is(err, io.EOF) {
		s := newSource(l, ".", "Configuration folder", false)
		s.reason = readReason(err)
		return []source{s}
	}
	var out []source
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		n := e.Name()
		lower := strings.ToLower(n)
		base := strings.TrimSuffix(lower, ".icloud")
		if l.format == "surge" && !strings.HasSuffix(base, ".conf") {
			continue
		}
		if l.format == "clash" && !strings.HasSuffix(base, ".yaml") && !strings.HasSuffix(base, ".yml") {
			continue
		}
		out = append(out, newSource(l, n, strings.TrimPrefix(strings.TrimSuffix(n, ".icloud"), "."), false))
	}
	return out
}

// Indexes are parsed into a narrow metadata struct: URLs and other settings
// are intentionally not retained. Paths in indexes must be single filenames.
func indexSources(l location) []source {
	index := "profiles.yaml"
	if l.layout == "party" {
		index = "profile.yaml"
	}
	body, _, reason := scopedRead(l.root, index)
	if reason != "" {
		if _, err := os.Stat(l.root); errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		s := newSource(l, index, "Current configuration index", false)
		s.reason = reason
		return []source{s}
	}
	var idx struct {
		Current string `yaml:"current"`
		Items   []struct {
			UID  string `yaml:"uid"`
			ID   string `yaml:"id"`
			Name string `yaml:"name"`
			File string `yaml:"file"`
			Type string `yaml:"type"`
		} `yaml:"items"`
	}
	if yaml.Unmarshal(body, &idx) != nil {
		s := newSource(l, index, "Current configuration index", false)
		s.reason = "configuration index is invalid"
		return []source{s}
	}
	var out []source
	for _, i := range idx.Items {
		if len(out) >= maxEntries {
			break
		}
		if i.Type != "" && i.Type != "local" && i.Type != "remote" {
			continue
		}
		id, file := i.UID, i.File
		if l.layout == "party" {
			id = i.ID
			file = id + ".yaml"
		}
		if file == "" {
			continue
		}
		s := newSource(l, filepath.Join("profiles", file), i.Name, id != "" && id == idx.Current)
		if filepath.Base(file) != file || strings.ContainsAny(file, "/\\") || file == "." || file == ".." {
			s.reason = "configuration index points outside its profiles folder"
		} else if ext := strings.ToLower(filepath.Ext(file)); ext != ".yaml" && ext != ".yml" {
			s.reason = "configuration index does not reference a YAML profile"
		}
		out = append(out, s)
	}
	if idx.Current != "" && !slices.ContainsFunc(out, func(s source) bool { return s.Current }) {
		s := newSource(l, index, "Current configuration", true)
		s.reason = "current configuration is missing from its index"
		out = append(out, s)
	}
	return out
}

// Fingerprint is private preview state, never configuration content.
func Fingerprint(c Candidate, body []byte) string {
	h := sha256.Sum256(body)
	return fmt.Sprintf("%x:%d", h, c.ModifiedAt.UnixNano())
}
