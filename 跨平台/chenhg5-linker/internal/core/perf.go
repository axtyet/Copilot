package core

import (
	"context"
	"math"
	"runtime/debug"
	"runtime/metrics"
	"slices"
	"sync"
	"time"
)

// PerfSampler is implemented by cores that record how the process they
// run in is doing (PerfRecorder): the iOS Packet Tunnel, the Android
// VpnService, the Linker Helper or the daemon itself.
type PerfSampler interface {
	PerfSamples() (PerfSamples, error)
}

// PerfSamples are the last hour of samples, oldest first.
type PerfSamples struct {
	IntervalSeconds int `json:"interval_seconds"`
	// LimitBytes is the Go runtime's soft memory limit (0: none).
	LimitBytes uint64       `json:"limit_bytes,omitempty"`
	Samples    []PerfSample `json:"samples"`
}

// PerfSample is one sample of the process: its memory and garbage
// collector, and what the core did in the interval before it. It names
// no site and no address.
type PerfSample struct {
	At time.Time `json:"at"`
	// Start: the first sample since the process (or its core) started; a
	// gap before it can be the system ending the process.
	Start bool `json:"start,omitempty"`
	// HeapInUse is the heap's live and not yet swept objects; HeapGoal the
	// size at which the next collection starts (about the heap's peak
	// between collections); Used the Go memory the soft limit counts.
	HeapInUse uint64 `json:"heap_in_use"`
	HeapGoal  uint64 `json:"heap_goal"`
	Used      uint64 `json:"used"`
	// NearLimit: Used is within 10% of the soft limit, where the
	// collector runs far more often.
	NearLimit bool `json:"near_limit,omitempty"`
	// GCCPU is the collector's share of the process's busy CPU (0 to 1),
	// the runtime's own estimate, which it brings up to date at each
	// collection: over the collections in the interval, 0 when there
	// were none. GCs are the collections in the interval.
	GCCPU      float64 `json:"gc_cpu"`
	GCs        int     `json:"gcs"`
	Goroutines int     `json:"goroutines"`
	// Connections are the core's open connections.
	Connections int `json:"connections"`
	// DNSMS is the median time of the real lookups in the interval (none:
	// absent); DNSLookups how many there were. Fake IP answers and cached
	// ones do not count.
	DNSMS      *int `json:"dns_ms,omitempty"`
	DNSLookups int  `json:"dns_lookups"`
	// Up and Down are the bytes the core carried in the interval.
	Up   uint64 `json:"up"`
	Down uint64 `json:"down"`
}

// Perf sampling: every 10 seconds, the last hour kept.
const (
	PerfInterval = 10 * time.Second
	PerfKeep     = time.Hour
	perfSlots    = int(PerfKeep / PerfInterval)
	// perfNearLimit: Used at or above this share of the limit.
	perfNearLimit = 0.9
)

// perfRec is one sample as the ring keeps it: about 60 bytes, so an hour
// is about 22 KiB. Memory is in KiB, shares in thousandths.
type perfRec struct {
	at                        int64 // unix seconds
	flags                     uint8
	heapKiB, goalKiB, usedKiB uint32
	gcCPU, gcs                uint16
	dnsMS, dnsN               uint16 // dnsMS: noDNS when there were no lookups
	goroutines, conns         uint32
	up, down                  uint64
}

const (
	recStart uint8 = 1 << iota
	recNear
)

const noDNS = math.MaxUint16

func kib(b uint64) uint32    { return uint32(min(b>>10, math.MaxUint32)) }
func clamp16(v int) uint16   { return uint16(max(0, min(v, math.MaxUint16-1))) }
func milli(f float64) uint16 { return clamp16(int(math.Round(f * 1000))) }

func (r perfRec) sample() PerfSample {
	s := PerfSample{
		At:          time.Unix(r.at, 0).UTC(),
		Start:       r.flags&recStart != 0,
		NearLimit:   r.flags&recNear != 0,
		HeapInUse:   uint64(r.heapKiB) << 10,
		HeapGoal:    uint64(r.goalKiB) << 10,
		Used:        uint64(r.usedKiB) << 10,
		GCCPU:       float64(r.gcCPU) / 1000,
		GCs:         int(r.gcs),
		Goroutines:  int(r.goroutines),
		Connections: int(r.conns),
		DNSLookups:  int(r.dnsN),
		Up:          r.up,
		Down:        r.down,
	}
	if r.dnsMS != noDNS {
		ms := int(r.dnsMS)
		s.DNSMS = &ms
	}
	return s
}

func recOf(s PerfSample) perfRec {
	r := perfRec{
		at: s.At.Unix(), heapKiB: kib(s.HeapInUse), goalKiB: kib(s.HeapGoal), usedKiB: kib(s.Used),
		gcCPU: milli(s.GCCPU), gcs: clamp16(s.GCs), dnsMS: noDNS, dnsN: clamp16(s.DNSLookups),
		goroutines: uint32(max(0, s.Goroutines)), conns: uint32(max(0, s.Connections)), up: s.Up, down: s.Down,
	}
	if s.Start {
		r.flags |= recStart
	}
	if s.NearLimit {
		r.flags |= recNear
	}
	if s.DNSMS != nil {
		r.dnsMS = clamp16(*s.DNSMS)
	}
	return r
}

// PerfSource is what a PerfRecorder asks the core for at each sample.
// Any may be nil.
type PerfSource struct {
	// Connections counts the open connections.
	Connections func() int
	// Totals are the bytes carried since the core started (they may go
	// back to zero when it restarts).
	Totals func() (up, down int64)
	// DNS hands over the real lookups' times since the last call.
	DNS *DNSTimer
}

// PerfRecorder samples its process every PerfInterval while it runs
// (Resume to Pause) and keeps the last hour in memory: no disk writes.
type PerfRecorder struct {
	src PerfSource
	// OnSample, when set, is called after each sample, outside the lock
	// (the iOS tunnel saves the ring when the heap nears the limit).
	OnSample func(PerfSample)

	mu       sync.Mutex
	ring     [perfSlots]perfRec
	n, next  int
	fresh    bool // the next sample is the first since Resume after a start
	prev     perfCounters
	havePrev bool
	cancel   context.CancelFunc
	started  bool // Resume was called before
	now      func() time.Time
	read     func() perfReading
}

// perfCounters are the running totals a sample takes the difference of.
type perfCounters struct {
	at             time.Time
	gcCPU, busyCPU float64 // seconds
	gcs            uint64
	up, down       int64
}

// perfReading is one read of the runtime's metrics.
type perfReading struct {
	heap, goal, used         uint64
	gcCPU, totalCPU, idleCPU float64
	gcs                      uint64
	goroutines               int
}

var perfMetrics = []string{
	"/memory/classes/heap/objects:bytes",
	"/gc/heap/goal:bytes",
	"/memory/classes/total:bytes",
	"/memory/classes/heap/released:bytes",
	"/cpu/classes/gc/total:cpu-seconds",
	"/cpu/classes/total:cpu-seconds",
	"/cpu/classes/idle:cpu-seconds",
	"/gc/cycles/total:gc-cycles",
	"/sched/goroutines:goroutines",
}

func readRuntime() perfReading {
	ms := make([]metrics.Sample, len(perfMetrics))
	for i, n := range perfMetrics {
		ms[i].Name = n
	}
	metrics.Read(ms)
	u := func(i int) uint64 {
		if ms[i].Value.Kind() == metrics.KindUint64 {
			return ms[i].Value.Uint64()
		}
		return 0
	}
	f := func(i int) float64 {
		if ms[i].Value.Kind() == metrics.KindFloat64 {
			return ms[i].Value.Float64()
		}
		return 0
	}
	r := perfReading{heap: u(0), goal: u(1), gcCPU: f(4), totalCPU: f(5), idleCPU: f(6), gcs: u(7), goroutines: int(u(8))}
	if total, released := u(2), u(3); total > released {
		r.used = total - released
	}
	return r
}

// MemoryLimit is the Go runtime's soft memory limit, 0 when none is set.
func MemoryLimit() uint64 {
	l := debug.SetMemoryLimit(-1)
	if l <= 0 || l == math.MaxInt64 {
		return 0
	}
	return uint64(l)
}

// NewPerfRecorder makes a recorder; it samples once Resume is called.
func NewPerfRecorder(src PerfSource) *PerfRecorder {
	return &PerfRecorder{src: src, now: time.Now, read: readRuntime}
}

// Resume starts sampling (the core started). The first sample after the
// first Resume is marked Start. Calling it while sampling does nothing.
func (r *PerfRecorder) Resume() {
	r.mu.Lock()
	if r.cancel != nil {
		r.mu.Unlock()
		return
	}
	if !r.started {
		r.started, r.fresh = true, true
	}
	r.havePrev = false
	ctx, cancel := context.WithCancel(context.Background())
	r.cancel = cancel
	r.mu.Unlock()
	r.Sample() // the baseline for the first interval's differences
	go r.run(ctx)
}

// Pause stops sampling (the core stopped); the samples stay.
func (r *PerfRecorder) Pause() {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.cancel != nil {
		r.cancel()
		r.cancel = nil
	}
}

func (r *PerfRecorder) run(ctx context.Context) {
	t := time.NewTicker(PerfInterval)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			r.Sample()
		}
	}
}

// Sample takes one sample now. The first one after Resume only sets the
// baseline for the differences and records nothing.
func (r *PerfRecorder) Sample() {
	rd := r.read()
	var conns int
	var up, down int64
	if r.src.Connections != nil {
		conns = r.src.Connections()
	}
	if r.src.Totals != nil {
		up, down = r.src.Totals()
	}
	r.mu.Lock()
	now := r.now()
	cur := perfCounters{at: now, gcCPU: rd.gcCPU, busyCPU: rd.totalCPU - rd.idleCPU, gcs: rd.gcs, up: up, down: down}
	prev, have := r.prev, r.havePrev
	r.prev, r.havePrev = cur, true
	if !have {
		// The DNS times so far belong to no interval.
		if r.src.DNS != nil {
			r.src.DNS.take()
		}
		r.mu.Unlock()
		return
	}
	s := PerfSample{
		At: now.UTC().Truncate(time.Second), Start: r.fresh,
		HeapInUse: rd.heap, HeapGoal: rd.goal, Used: rd.used,
		Goroutines: rd.goroutines, Connections: conns,
	}
	r.fresh = false
	if l := MemoryLimit(); l > 0 && float64(rd.used) >= perfNearLimit*float64(l) {
		s.NearLimit = true
	}
	if busy := cur.busyCPU - prev.busyCPU; busy > 0 {
		s.GCCPU = min(1, max(0, (cur.gcCPU-prev.gcCPU)/busy))
	}
	if cur.gcs >= prev.gcs {
		s.GCs = int(cur.gcs - prev.gcs)
	}
	s.Up, s.Down = delta(cur.up, prev.up), delta(cur.down, prev.down)
	if r.src.DNS != nil {
		if med, n := r.src.DNS.take(); n > 0 {
			s.DNSMS, s.DNSLookups = &med, n
		}
	}
	r.push(recOf(s))
	on := r.OnSample
	r.mu.Unlock()
	if on != nil {
		on(s)
	}
}

// delta is cur - prev, or cur when the counter went back (a restart).
func delta(cur, prev int64) uint64 {
	if cur >= prev {
		return uint64(cur - prev)
	}
	return uint64(max(cur, 0))
}

func (r *PerfRecorder) push(rec perfRec) {
	r.ring[r.next] = rec
	r.next = (r.next + 1) % perfSlots
	r.n = min(r.n+1, perfSlots)
}

// Samples are the kept samples of the last hour, oldest first.
func (r *PerfRecorder) Samples() PerfSamples {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := PerfSamples{IntervalSeconds: int(PerfInterval / time.Second), LimitBytes: MemoryLimit(), Samples: []PerfSample{}}
	cut := r.now().Add(-PerfKeep).Unix()
	for i := 0; i < r.n; i++ {
		rec := r.ring[(r.next-r.n+i+perfSlots)%perfSlots]
		if rec.at >= cut {
			out.Samples = append(out.Samples, rec.sample())
		}
	}
	return out
}

// Load puts saved samples (an earlier process's, PerfSamples) before the
// ones recorded since: those older than an hour are dropped.
func (r *PerfRecorder) Load(old PerfSamples) {
	r.mu.Lock()
	defer r.mu.Unlock()
	cut := r.now().Add(-PerfKeep).Unix()
	var recs []perfRec
	for _, s := range old.Samples {
		if s.At.Unix() >= cut {
			recs = append(recs, recOf(s))
		}
	}
	for i := 0; i < r.n; i++ {
		recs = append(recs, r.ring[(r.next-r.n+i+perfSlots)%perfSlots])
	}
	slices.SortStableFunc(recs, func(a, b perfRec) int { return int(a.at - b.at) })
	if len(recs) > perfSlots {
		recs = recs[len(recs)-perfSlots:]
	}
	r.n, r.next = 0, 0
	for _, rec := range recs {
		r.push(rec)
	}
}

// DNSTimer collects how long real DNS lookups take, for PerfRecorder.
// It keeps at most 256 times between samples.
type DNSTimer struct {
	mu  sync.Mutex
	buf []uint16
}

// Record notes one lookup that took d (failed ones too: a lookup that
// timed out is the slowness people feel).
func (t *DNSTimer) Record(d time.Duration) {
	if t == nil {
		return
	}
	t.mu.Lock()
	if len(t.buf) < 256 {
		t.buf = append(t.buf, clamp16(int(d.Milliseconds())))
	}
	t.mu.Unlock()
}

// take hands over the median and count since the last take.
func (t *DNSTimer) take() (median, n int) {
	t.mu.Lock()
	buf := t.buf
	t.buf = nil
	t.mu.Unlock()
	if len(buf) == 0 {
		return 0, 0
	}
	slices.Sort(buf)
	return int(buf[len(buf)/2]), len(buf)
}

type dnsTimerKey struct{}

// WithDNSTimer gives a core's DNS servers t to record their lookups in.
func WithDNSTimer(ctx context.Context, t *DNSTimer) context.Context {
	return context.WithValue(ctx, dnsTimerKey{}, t)
}

// DNSTimerFrom is the DNSTimer WithDNSTimer put in ctx, or nil.
func DNSTimerFrom(ctx context.Context) *DNSTimer {
	t, _ := ctx.Value(dnsTimerKey{}).(*DNSTimer)
	return t
}
