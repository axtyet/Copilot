package core

import (
	"encoding/json"
	"testing"
	"time"
	"unsafe"
)

func fakeRecorder(t *testing.T) (*PerfRecorder, *time.Time, *perfReading, *int64) {
	t.Helper()
	now := time.Date(2026, 12, 1, 10, 0, 0, 0, time.UTC)
	rd := perfReading{heap: 20 << 20, goal: 30 << 20, used: 25 << 20, totalCPU: 100, idleCPU: 90, goroutines: 40}
	var up int64
	dns := &DNSTimer{}
	r := NewPerfRecorder(PerfSource{Connections: func() int { return 7 }, Totals: func() (int64, int64) { return up, 2 * up }, DNS: dns})
	r.now = func() time.Time { return now }
	r.read = func() perfReading { return rd }
	return r, &now, &rd, &up
}

// The ring keeps an hour, oldest first, with differences per interval.
func TestPerfRecorder(t *testing.T) {
	if s := unsafe.Sizeof(perfRec{}); s > 64 {
		t.Fatalf("perfRec is %d bytes", s)
	}
	r, now, rd, up := fakeRecorder(t)
	r.started, r.fresh = true, true
	r.Sample() // baseline
	if n := len(r.Samples().Samples); n != 0 {
		t.Fatalf("baseline recorded: %d", n)
	}
	*now = now.Add(PerfInterval)
	rd.totalCPU, rd.idleCPU, rd.gcCPU, rd.gcs = 120, 100, 2.5, 3 // 10 s busy of 20: 0.25 GC
	*up = 1000
	r.src.DNS.Record(40 * time.Millisecond)
	r.src.DNS.Record(10 * time.Millisecond)
	r.src.DNS.Record(900 * time.Millisecond)
	r.Sample()
	got := r.Samples().Samples
	if len(got) != 1 {
		t.Fatalf("samples %d", len(got))
	}
	s := got[0]
	if !s.Start || s.HeapInUse != 20<<20 || s.HeapGoal != 30<<20 || s.Used != 25<<20 || s.GCCPU != 0.25 || s.GCs != 3 ||
		s.Goroutines != 40 || s.Connections != 7 || s.DNSMS == nil || *s.DNSMS != 40 || s.DNSLookups != 3 || s.Up != 1000 || s.Down != 2000 {
		t.Fatalf("sample %+v", s)
	}
	// No lookups: no DNS time; a counter that went back (restart) counts from zero.
	*now = now.Add(PerfInterval)
	*up = 300
	r.Sample()
	s = r.Samples().Samples[1]
	if s.Start || s.DNSMS != nil || s.DNSLookups != 0 || s.Up != 300 || s.GCs != 0 {
		t.Fatalf("second %+v", s)
	}
	b, _ := json.Marshal(s)
	if string(b) == "" || json.Valid(b) == false {
		t.Fatal(string(b))
	}
	// An hour and more: the oldest go.
	for range perfSlots + 5 {
		*now = now.Add(PerfInterval)
		r.Sample()
	}
	all := r.Samples().Samples
	if len(all) != perfSlots || !all[0].At.Before(all[1].At) || all[len(all)-1].At != now.Truncate(time.Second) {
		t.Fatalf("kept %d, first %v last %v", len(all), all[0].At, all[len(all)-1].At)
	}
}

// Saved samples go before the new ones; those older than an hour do not.
func TestPerfRecorderLoad(t *testing.T) {
	r, now, _, _ := fakeRecorder(t)
	r.Sample()
	*now = now.Add(PerfInterval)
	r.Sample()
	five := 5
	old := PerfSamples{Samples: []PerfSample{
		{At: now.Add(-2 * time.Hour), Used: 1 << 20},
		{At: now.Add(-30 * time.Minute), Used: 44 << 20, NearLimit: true, DNSMS: &five},
	}}
	r.Load(old)
	got := r.Samples().Samples
	if len(got) != 2 || !got[0].NearLimit || got[0].Used != 44<<20 || *got[0].DNSMS != 5 || got[1].Used != 25<<20 {
		t.Fatalf("%+v", got)
	}
}

func TestDNSTimerFromContext(t *testing.T) {
	var nilT *DNSTimer
	nilT.Record(time.Second) // no timer: nothing happens
	d := &DNSTimer{}
	if DNSTimerFrom(WithDNSTimer(t.Context(), d)) != d || DNSTimerFrom(t.Context()) != nil {
		t.Fatal("context")
	}
	for range 300 {
		d.Record(time.Millisecond)
	}
	if _, n := d.take(); n != 256 {
		t.Fatalf("kept %d", n)
	}
}

// The runtime's own metrics: every name exists in this Go release.
func TestReadRuntime(t *testing.T) {
	r := readRuntime()
	if r.heap == 0 || r.goal == 0 || r.used == 0 || r.goroutines == 0 {
		t.Fatalf("%+v", r)
	}
}
