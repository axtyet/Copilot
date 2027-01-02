package api

import (
	"time"

	"github.com/chenhg5/linker/internal/core"
)

// Diagnostics is GET /v1/diagnostics: what support needs to see what is
// wrong, with no secret in it. Settings and the profile are summarised
// (counts and names, never addresses, passwords, UUIDs or subscription
// URLs); logs, events and notifications are masked like GET /v1/logs.
type Diagnostics struct {
	GeneratedAt time.Time `json:"generated_at"`
	Version     string    `json:"version"`
	Core        string    `json:"core"`
	CoreVersion string    `json:"core_version"`
	OS          string    `json:"os"`
	Arch        string    `json:"arch"`
	GoVersion   string    `json:"go_version"`
	Platform    string    `json:"platform,omitempty"` // "ios", "android" or empty
	Running     bool      `json:"running"`
	Mode        string    `json:"mode"`
	TUN         bool      `json:"tun"`
	SystemProxy bool      `json:"system_proxy"`
	Helper      string    `json:"helper,omitempty"`

	Settings DiagSettings `json:"settings"`
	// Backups is the backup schedule and WebDAV sync, the server by host
	// only (a folder's path often holds the user name).
	Backups DiagBackups `json:"backups"`
	Profile DiagProfile `json:"profile"`

	LastError     string      `json:"last_error,omitempty"`
	LastErrorCode string      `json:"last_error_code,omitempty"`
	StartIssue    *StartIssue `json:"start_issue,omitempty"`
	Warnings      []string    `json:"warnings,omitempty"`
	// LastDiagnosis is the last POST /v1/diagnose result since the daemon
	// started, if any.
	LastDiagnosis *Diagnosis     `json:"last_diagnosis,omitempty"`
	Notifications []Notification `json:"notifications"`
	Events        []Event        `json:"events"`
	Logs          []LogEntry     `json:"logs"`
	// Crash is the end of crash.log: the tracebacks of the app's last
	// fatal Go runtime errors, kept because they end the process silently.
	Crash string `json:"crash,omitempty"`
	// Hang is the end of hang.log: the goroutine stacks the desktop app
	// wrote when its UI thread stopped answering for 30 seconds.
	Hang string `json:"hang,omitempty"`
	// HelperCrash is the end of the Linker Helper's crash.log (enhanced
	// mode; the macOS Helper the app registers): its last unrecovered
	// panics and fatal errors. HelperCrashModified is when the file was
	// last written, about when the last crash happened. HelperLog is the
	// last lines of its helper.log (start, stop and recovery messages).
	// Both are root's on the disk; the Helper hands them to its owner.
	HelperCrash         string     `json:"helper_crash,omitempty"`
	HelperCrashModified *time.Time `json:"helper_crash_modified,omitempty"`
	HelperLog           string     `json:"helper_log,omitempty"`
	// HelperLogsError says why they are missing although a Helper
	// answered: one older than this Linker does not hand them over.
	HelperLogsError string `json:"helper_logs_error,omitempty"`
	// HelperOpenFiles is how many file descriptors the Helper's process
	// had open, HelperOpenFilesLimit the most it may have. Absent without
	// a Helper, with an older one, and on Windows.
	HelperOpenFiles      int `json:"helper_open_files,omitempty"`
	HelperOpenFilesLimit int `json:"helper_open_files_limit,omitempty"`
	// Unlock summarises the service checks; absent where there are none
	// (the phone apps).
	Unlock *DiagUnlock `json:"unlock,omitempty"`
	// Memory is the daemon process's Go memory when the report was made.
	Memory *DiagMemory `json:"memory,omitempty"`
	// Samples is the core process's last hour (GET /v1/diagnostics/samples):
	// on a phone, the VPN's. The zip also has it as perf-samples.json.
	Samples *DiagSamples `json:"samples,omitempty"`
}

// DiagSamples is GET /v1/diagnostics/samples: every 10 seconds, the memory,
// collector, connections, DNS answer time and bytes of the process the
// core runs in (on a phone the VPN, in enhanced mode the Linker Helper,
// else the daemon), for the last hour, oldest first. It names no site and
// no address.
type DiagSamples struct {
	// Available: the core's process answered, or left samples (Saved).
	// Otherwise Reason says why there are none (in English).
	Available bool   `json:"available"`
	Reason    string `json:"reason,omitempty"`
	// Saved: the core's process did not answer (the VPN is off or was
	// ended); these are the samples it saved last.
	Saved bool `json:"saved,omitempty"`
	core.PerfSamples
}

// DiagMemory is the daemon process's Go runtime memory, in bytes: enough
// to tell memory in use from memory not yet given back to the system.
type DiagMemory struct {
	HeapInUse    uint64 `json:"heap_in_use"`   // live objects and their spans
	HeapIdle     uint64 `json:"heap_idle"`     // free heap still held
	HeapReleased uint64 `json:"heap_released"` // of the idle, given back to the system
	Sys          uint64 `json:"sys"`           // everything the runtime got from the system
	Goroutines   int    `json:"goroutines"`
	GCs          uint32 `json:"gcs"`
}

// DiagUnlock is the service checks in counts and the time of the latest
// one: never a line's name, a region or a result per line.
type DiagUnlock struct {
	List        string    `json:"list"`         // builtin or downloaded
	Services    int       `json:"services"`     // in the list in use
	Lines       int       `json:"lines"`        // lines with a kept result
	Results     int       `json:"results"`      // kept line and service results
	RateLimited int       `json:"rate_limited"` // of those, services that asked to slow down
	Errors      int       `json:"errors"`       // of those, checks that got no answer (rate_limited included)
	LastCheck   time.Time `json:"last_check,omitzero"`
}

// DiagSettings is the settings part of Diagnostics. DNS servers are kept
// with their address but any URL path is masked (a DoH path can be an
// account ID); hosts and per-domain DNS are counted, not listed.
type DiagSettings struct {
	Listen        string   `json:"listen"`
	BrowserListen string   `json:"browser_listen,omitempty"`
	SOCKSListen   string   `json:"socks_listen,omitempty"`
	HTTPListen    string   `json:"http_listen,omitempty"`
	IPv6          *bool    `json:"ipv6,omitempty"` // false when turned off; absent when on
	TUNStack      string   `json:"tun_stack,omitempty"`
	TUNMTU        int      `json:"tun_mtu,omitempty"`
	TUNStrict     *bool    `json:"tun_strict_route,omitempty"` // false when turned off; absent when on
	AllowLAN      bool     `json:"allow_lan"`
	WebPassword   bool     `json:"web_password"`           // a LAN web UI password is set
	LANPassword   bool     `json:"lan_password,omitempty"` // the proxy ports ask devices on the network for a password (lan_auth)
	TestURL       string   `json:"test_url,omitempty"`
	FakeIP        *bool    `json:"fake_ip,omitempty"`
	DNSRemote     []string `json:"dns_remote"`
	DNSDirect     []string `json:"dns_direct"`
	DNSHosts      int      `json:"dns_hosts"`
	DNSPolicy     int      `json:"dns_policy"`
	LogLevel      string   `json:"log_level"`
}

// DiagProfile is the profile's shape: names and counts only.
type DiagProfile struct {
	LinesFrom     string             `json:"lines_from,omitempty"`
	Nodes         []DiagNode         `json:"nodes"`
	Groups        []DiagGroup        `json:"groups"`
	Subscriptions []DiagSubscription `json:"subscriptions"`
	RuleSets      []string           `json:"rule_sets"`
	Modules       []DiagModule       `json:"modules"`
	Rules         int                `json:"rules"`
}

// DiagNode is a node by name and protocol; Source is "profile" or
// "subscription:<name>".
type DiagNode struct {
	Name   string `json:"name"`
	Type   string `json:"type"`
	Source string `json:"source"`
}

// DiagGroup is a policy group with its member count.
type DiagGroup struct {
	Name    string `json:"name"`
	Type    string `json:"type"`
	Members int    `json:"members"`
}

// DiagSubscription is a subscription without its URL.
type DiagSubscription struct {
	Name      string    `json:"name"`
	Nodes     int       `json:"nodes"`
	UpdatedAt time.Time `json:"updated_at,omitzero"`
	LastError string    `json:"last_error,omitempty"`
}

// DiagModule is a rule module without its URL.
type DiagModule struct {
	Name    string `json:"name"`
	Enabled bool   `json:"enabled"`
	Remote  bool   `json:"remote"`
	Rules   int    `json:"rules"`
}

// DiagBackups is the backups part of Diagnostics.
type DiagBackups struct {
	Scheduled       bool   `json:"scheduled"`
	Interval        string `json:"interval,omitempty"`
	LastError       string `json:"last_error,omitempty"`
	WebDAV          bool   `json:"webdav"`
	WebDAVHost      string `json:"webdav_host,omitempty"`
	PlainHTTP       bool   `json:"plain_http,omitempty"`
	ViaProxy        bool   `json:"via_proxy,omitempty"`
	IncludeSecrets  bool   `json:"include_secrets,omitempty"`
	PasswordSet     bool   `json:"password_set,omitempty"`
	SecretStore     string `json:"secret_store,omitempty"`
	UploadLastError string `json:"upload_last_error,omitempty"`
}

// CPUReport is GET /v1/diagnostics/profile: where the daemon's process
// spends its time and holds its memory, for a report about high CPU use,
// high memory use or a hang. It holds
// code locations only, never a value: no addresses, names or secrets.
type CPUReport struct {
	Seconds int `json:"seconds"`
	// Goroutines is every goroutine's stack at the end
	// (runtime/pprof "goroutine", debug=2).
	Goroutines string `json:"goroutines"`
	// CPU is a CPU profile over Seconds in pprof format (`go tool pprof`);
	// base64 in JSON.
	CPU []byte `json:"cpu"`
	// Heap is a heap profile taken at the end, after a garbage collection,
	// in pprof format: where the memory in use was allocated. Base64 in
	// JSON; absent from older daemons.
	Heap []byte `json:"heap,omitempty"`
}

// SpeedCheck is POST /v1/diagnostics/speedcheck: "is it Linker?". From
// the process the core runs in (on a phone the VPN, whose own connections
// go past the tunnel), it times the network past Linker and the same
// sites through it, Linker's DNS, the line in use and the core's memory,
// in about 10 seconds, and says which one is slow. A measurement that
// failed says so (an error, Lost); it is never guessed.
type SpeedCheck struct {
	CheckedAt time.Time `json:"checked_at"`
	TookMS    int       `json:"took_ms"`
	// Verdict: ok, linker (Linker adds the delay), line (the line in use
	// is slow or down), network (the network itself), offline (nothing
	// answers), off (Linker is not running: only the network was
	// measured) or unknown (the core could not measure; Reason says why).
	// When several apply: offline, network.slow, off, unknown,
	// linker.dns_direct, linker.fails, network.dns, line, linker.
	Verdict string `json:"verdict"`
	// Reason says why in English; ReasonCode and ReasonArgs say it for
	// the apps' own words: ok, offline, off, unknown, network.slow,
	// network.dns, line.down, line.unstable, linker.overhead, linker.fails,
	// linker.memory, linker.dns, linker.dns_direct. New codes may come; an
	// app that does not know one uses the part before the dot, then the
	// verdict.
	Reason     string            `json:"reason"`
	ReasonCode string            `json:"reason_code"`
	ReasonArgs map[string]string `json:"reason_args,omitempty"`
	// Group and Node: the main group and the line it uses now (absent
	// when that is Direct).
	Group string `json:"group,omitempty"`
	Node  string `json:"node,omitempty"`
	// Direct is the network past Linker: TCP connects to public DNS
	// servers on 443, as POST /v1/diagnose's local.
	Direct Probe `json:"direct"`
	// Through is the TCP and TLS connections to the sites the rules send
	// DIRECT, through Linker as an app's go (absent when Linker is off).
	Through *Probe `json:"through,omitempty"`
	// AddedMS is what Linker adds to a connection: the median time to a
	// ready connection through it, less the median past it, for the same
	// DIRECT sites (at least 0; absent when either had no answer). A site
	// on a line is left out: there the difference is the line's distance.
	AddedMS *int `json:"added_ms,omitempty"`
	// DNSMS is a fresh lookup (a name no cache has) on Linker's direct DNS
	// server: the network's DNS on a phone. DNSFailed: it got no answer.
	DNSMS     *int `json:"dns_ms,omitempty"`
	DNSFailed bool `json:"dns_failed,omitempty"`
	// LinkerDNSMS is the answer to a name as an app asks Linker's DNS (with
	// fake IPs about 0). LinkerDNSFake: the answer was a fake IP, so the
	// time is Linker's alone; otherwise a DNS server answered, maybe over
	// the line, and the verdict does not judge it.
	LinkerDNSMS   *int `json:"linker_dns_ms,omitempty"`
	LinkerDNSFake bool `json:"linker_dns_fake,omitempty"`
	// Line is the line in use, 10 tests (absent without one).
	Line *Probe `json:"line,omitempty"`
	// Memory is the core's latest sample (absent with none). AgeSeconds
	// says how old it is; Stale marks one that is not the memory now (from
	// the file a tunnel that no longer answers saved, or older than a few
	// intervals), which the verdict never uses.
	Memory *SpeedCheckMemory `json:"memory,omitempty"`
	// SamplesMinutes is how far back GET /v1/diagnostics/samples goes.
	SamplesMinutes int `json:"samples_minutes"`
	// Targets is every site checked, past Linker and through it.
	Targets []SpeedTarget `json:"targets,omitempty"`
}

// SpeedCheckMemory is the core process's memory at its latest sample.
type SpeedCheckMemory struct {
	Used      uint64  `json:"used"`
	Limit     uint64  `json:"limit,omitempty"` // the Go memory limit (iOS: 45 MiB)
	NearLimit bool    `json:"near_limit"`
	GCCPU     float64 `json:"gc_cpu"`
	// At is when the sample was taken; AgeSeconds how long before the check.
	At         time.Time `json:"at"`
	AgeSeconds int       `json:"age_seconds"`
	// Saved: from the samples file, the core's process did not answer.
	// Stale: Saved, Linker off, or older than 30 seconds: not judged.
	Saved bool `json:"saved,omitempty"`
	Stale bool `json:"stale,omitempty"`
}

// SpeedTarget is one site of a speed check: its connections past Linker
// and through it (medians of the rounds; Error: the last that failed when
// none answered).
type SpeedTarget struct {
	Host string `json:"host"`
	// Outbound is what the rules chose for it: DIRECT or a line.
	Outbound string      `json:"outbound,omitempty"`
	Direct   SpeedTiming `json:"direct"`
	Through  SpeedTiming `json:"through"`
}

// SpeedTiming is how a site's connections went.
type SpeedTiming struct {
	DNSMS     int    `json:"dns_ms,omitempty"`
	ConnectMS int    `json:"connect_ms,omitempty"`
	TLSMS     int    `json:"tls_ms,omitempty"`
	TotalMS   int    `json:"total_ms,omitempty"`
	Error     string `json:"error,omitempty"`
}
