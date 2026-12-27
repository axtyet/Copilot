package helper

import (
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"net/netip"
	"strings"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/killswitch"
)

// killSwitch arms or lifts the block: POST {"on": true|false}.
func (f *filtered) killSwitch(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodPost {
		var req struct {
			On *bool `json:"on"`
		}
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&req); err != nil || req.On == nil {
			http.Error(w, `give {"on": true} or {"on": false}`, http.StatusBadRequest)
			return
		}
		if err := f.ks.Set(*req.On); err != nil {
			code := http.StatusInternalServerError
			if errors.Is(err, killswitch.ErrUnsupported) {
				code = http.StatusNotImplemented
			}
			http.Error(w, err.Error(), code)
			return
		}
		log.Printf("linker helper: kill switch %s", map[bool]string{true: "armed", false: "lifted"}[*req.On])
	}
	armed := f.ks.Armed()
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(core.KillSwitchState{Armed: armed, Blocking: armed && !f.Core.Running()})
}

// tunAddr is the first address of the config's TUN, how the kill switch
// finds the interface the core made.
func tunAddr(config []byte) netip.Addr {
	var cfg struct {
		Inbounds []struct {
			Type    string   `json:"type"`
			Address []string `json:"address"`
		} `json:"inbounds"`
	}
	if json.Unmarshal(config, &cfg) != nil {
		return netip.Addr{}
	}
	for _, in := range cfg.Inbounds {
		if in.Type != "tun" {
			continue
		}
		for _, a := range in.Address {
			if p, err := netip.ParsePrefix(strings.TrimSpace(a)); err == nil {
				return p.Addr()
			}
		}
	}
	return netip.Addr{}
}

// followTUN tells the kill switch which interface the running core uses.
func (f *filtered) followTUN(config []byte) {
	name := ""
	if config != nil && f.Core.Running() {
		if a := tunAddr(config); a.IsValid() {
			name = killswitch.InterfaceWith(a)
		}
	}
	if err := f.ks.Follow(f.Core.Running(), name); err != nil {
		log.Printf("linker helper: kill switch: %v", err)
	}
}
