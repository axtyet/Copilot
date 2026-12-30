#!/bin/sh
# Router mode beside a main router that forwards a port to a LAN server
# (#635), end to end, on Linux.
#
# Runs in a private network namespace that plays the computer with Linker:
#
#   sudo unshare -n sh scripts/gateway-e2e/portforward.sh  # or: make gateway-e2e
#
# One LAN, 192.168.77.0/24, on a bridge in a namespace of its own (so no
# packet between the others passes this one): Linker (.1), a LAN server
# whose gateway is Linker (.2) and the main router (.254), Linker's own
# gateway. A client on the internet side of the main router (203.0.113.10)
# connects to the server: its packets go main router -> server, the
# server's replies server -> Linker -> main router. So Linker never sees
# the SYN, and the kernel takes the server's first ACK for a new
# connection (core/singbox/oneway.go).
#
# Environment: LINKER_BIN (default bin/linker), GATEWAY_E2E_DIR (logs).
# Prints PASS/FAIL per check and "RESULT pass=N fail=M"; exits 1 if
# any check failed, 2 if the environment is unsuitable.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TUNE2E=$ROOT/scripts/tun-e2e
BIN=${LINKER_BIN:-$ROOT/bin/linker}

die() { echo "portforward-e2e: $*" >&2; exit 2; }
[ "$(uname -s)" = Linux ] || die "Linux only"
[ "$(id -u)" = 0 ] || die "needs root (run: sudo unshare -n sh $0)"
[ -x "$BIN" ] || die "no linker binary at $BIN (run make build)"
[ -c /dev/net/tun ] || die "/dev/net/tun missing"
for t in curl python3 ip nft nsenter unshare sysctl; do command -v $t > /dev/null || die "$t not found"; done
ifs=$(awk -F: 'NR > 2 { gsub(/ /, "", $1); if ($1 != "lo") printf "%s ", $1 }' /proc/net/dev)
[ -z "$ifs" ] || die "not in a private network namespace (found $ifs); run under unshare -n"

T=${GATEWAY_E2E_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/linker-gateway-e2e.XXXXXX")}/portforward
mkdir -p "$T/home" "$T/www"
echo "portforward-e2e: binary $BIN, logs in $T"
PIDS=
cleanup() {
	rc=$?
	[ -n "${DAEMON:-}" ] && "$BIN" --home "$T/home" --json core stop > /dev/null 2>&1
	# shellcheck disable=SC2086
	[ -n "$PIDS" ] && kill $PIDS 2> /dev/null
	wait 2> /dev/null
	exit $rc
}
trap cleanup EXIT
trap 'exit 130' INT TERM

pass=0; fail=0
ok()  { echo "PASS $1"; pass=$((pass+1)); }
bad() { echo "FAIL $1"; fail=$((fail+1)); }

python3 "$TUNE2E/lo_up.py" || die "cannot bring lo up"
sysctl -q -w net.ipv4.ip_forward=1 > /dev/null || die "cannot turn on forwarding"
[ -d /proc/sys/net/ipv6 ] && V6=1 || { V6=; echo "INFO no IPv6 in this kernel: only IPv4 is checked"; }
[ -z "$V6" ] || sysctl -q -w net.ipv6.conf.all.forwarding=1 > /dev/null
# The kernel's default, which the bug needs.
sysctl -q -w net.netfilter.nf_conntrack_tcp_loose=1 > /dev/null 2>&1

ns() { unshare -n sleep 3600 & NSPID=$!; PIDS="$PIDS $NSPID"; }
ns; SWPID=$NSPID; ns; SRVPID=$NSPID; ns; MAINPID=$NSPID
sleep 0.3
SW()   { nsenter -t "$SWPID" -n "$@"; }
SRV()  { nsenter -t "$SRVPID" -n "$@"; }
MAIN() { nsenter -t "$MAINPID" -n "$@"; }

SW ip link add br0 type bridge && SW ip link set br0 up || die "cannot create a bridge"
port() { # port <switch port> <interface> <pid or ""> <last part of the address>
	ip link add "$2" type veth peer name "$1" && ip link set "$1" netns "$SWPID" || die "cannot create a veth pair"
	SW ip link set "$1" master br0; SW ip link set "$1" up
	in=
	[ -z "$3" ] || { ip link set "$2" netns "$3"; in="nsenter -t $3 -n"; }
	$in ip link set lo up; $in ip addr add "192.168.77.$4/24" dev "$2"; $in ip link set "$2" up
	[ -z "$V6" ] || $in ip -6 addr add "fd00:77::$4/64" dev "$2" nodad
}
port p1 lan0 "" 1
port p2 eth0 "$SRVPID" 2
port p3 eth1 "$MAINPID" 254
ip route add default via 192.168.77.254 dev lan0
[ -z "$V6" ] || ip -6 route add default via fd00:77::254 dev lan0
SRV ip route add default via 192.168.77.1
[ -z "$V6" ] || SRV ip -6 route add default via fd00:77::1
# Linker sits on the same LAN, so the kernel tells the server of the
# shorter way. Many systems ignore that; one that follows it hides the bug.
SRV sysctl -q -w net.ipv4.conf.all.accept_redirects=0 net.ipv4.conf.eth0.accept_redirects=0 > /dev/null
[ -z "$V6" ] || SRV sysctl -q -w net.ipv6.conf.all.accept_redirects=0 net.ipv6.conf.eth0.accept_redirects=0 > /dev/null
MAIN sysctl -q -w net.ipv4.ip_forward=1 > /dev/null
MAIN ip addr add 203.0.113.10/32 dev lo # the client on the internet
[ -z "$V6" ] || MAIN ip -6 addr add 2001:db8:10::10/128 dev lo nodad
MAIN ip addr add 203.0.113.80/32 dev lo # a site on the internet
SRVMAC=$(SRV ip -o link show eth0 | sed -n 's/.*link\/ether \([0-9a-f:]*\).*/\1/p')

echo hello > "$T/www/ok"
head -c 3000000 /dev/urandom > "$T/www/big"
www() { (cd "$T/www" && exec "$@" > /dev/null 2>&1) & PIDS="$PIDS $!"; }
www python3 -m http.server 18080 --bind 127.0.0.1
www nsenter -t "$SRVPID" -n python3 -m http.server 8080 --bind "$([ -n "$V6" ] && echo :: || echo 192.168.77.2)"
www nsenter -t "$MAINPID" -n python3 -m http.server 18080 --bind 203.0.113.80
python3 "$TUNE2E/dnssrv.py" > /dev/null 2>&1 &
PIDS="$PIDS $!"
"$BIN" helper run --socket "$T/ss.sock" --dir "$T/ssdir" --owner-uid 0 --owner-home "$T" > "$T/ss.log" 2>&1 &
PIDS="$PIDS $!"
i=0; while [ $i -lt 60 ] && ! [ -S "$T/ss.sock" ]; do sleep 0.5; i=$((i+1)); done
python3 "$TUNE2E/start_core.py" "$T/ss.sock" "$TUNE2E/ss-server.json" > /dev/null && ok "SS server core up" || bad "SS server"

profile() { # profile <gateway extra fields>
	cat > "$T/profile.yaml" <<YAML
mode: rule
listen: 127.0.0.1:27992
dns: {direct: ["udp://127.0.0.1:5353"], remote: []}
gateway: {enabled: true, interfaces: [lan0], dns_listen: "0.0.0.0:1053"$1}
proxies:
  - {name: SS, type: shadowsocks, server: 127.0.0.1, port: 28388, method: aes-128-gcm, password: tun-test}
groups:
  - {name: Proxy, type: select, proxies: [SS, DIRECT]}
rules:
  - IP-CIDR,203.0.113.5/32,Proxy,no-resolve
  - MATCH,DIRECT
YAML
}
L() { "$BIN" --home "$T/home" --json "$@"; }
FULL="200 3000000"
# The internet client asks the LAN server for a file: "<code> <bytes>".
outside() { MAIN curl -s -m 10 --interface 203.0.113.10 -o /dev/null -w '%{http_code} %{size_download}' "http://192.168.77.2:8080/$1"; }
outside6() { [ -n "$V6" ] || { echo "$FULL"; return; }; MAIN curl -s -g -m 10 --interface 2001:db8:10::10 -o /dev/null -w '%{http_code} %{size_download}' "http://[fd00:77::2]:8080/$1"; }
table() { nft list table inet linker-gateway 2> /dev/null; }
rules() { table | grep -v '^#' | sed 's/packets [0-9]* bytes [0-9]*//'; }
# The LAN server as a client.
get() { SRV curl -s -m 10 -o /dev/null -w '%{http_code}' "http://$1:18080/ok"; }
fake() { SRV python3 -c "
import socket,struct,random
q=struct.pack('>HHHHHH',random.randint(0,65535),0x0100,1,0,0,0)
for p in 'www.real.test'.split('.'): q+=bytes([len(p)])+p.encode()
q+=b'\x00'+struct.pack('>HH',1,1)
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.settimeout(8); s.sendto(q,('192.168.77.1',1053))
print(socket.inet_ntoa(s.recvfrom(2048)[0][-4:]))" 2>&1 | tail -n 1; }

i=0; while [ $i -lt 60 ] && [ "$(outside ok)" != "200 6" ]; do sleep 0.5; i=$((i+1)); done
[ "$(outside big)" = "$FULL" ] && [ "$(outside6 big)" = "$FULL" ] && ok "router mode off: the port forward works${V6:+, IPv4 and IPv6}" || bad "port forward without Linker: $(outside big), $(outside6 big)"

# A table a crash left behind, from other settings.
nft add table inet linker-gateway; nft add chain inet linker-gateway stale
profile ""
cp "$T/profile.yaml" "$T/home/profile.yaml"
start() { # start [PATH]: the daemon
	rm -f "$T/home/daemon.json"
	env PATH="${1:-$PATH}" "$BIN" --home "$T/home" daemon run --addr 127.0.0.1:19310 >> "$T/daemon.log" 2>&1 &
	DAEMON=$!; PIDS="$PIDS $DAEMON"
	i=0; while [ $i -lt 60 ] && ! [ -f "$T/home/daemon.json" ]; do sleep 0.5; i=$((i+1)); done
	L core start > "$T/start.json" 2>&1; sleep 2
	L status 2> /dev/null | grep -q '"running": true'
}
start && ok "router mode on" || { bad "core start"; cat "$T/start.json"; tail -5 "$T/daemon.log"; }
nft list ruleset > "$T/nft.txt" 2>&1
grep -q prerouting_prematch "$T/nft.txt" && echo "INFO this kernel has nft_queue" || echo "INFO this kernel has no nft_queue"
FIRST=$(rules)
case "$FIRST" in *stale*|"") bad "nftables table: '$FIRST'";; *) ok "the table is written, in place of the one left behind";; esac

forwards() { # forwards <when>
	r="$(outside big), $(outside6 big)"
	[ "$r" = "$FULL, $FULL" ] && ok "$1: the port forward works${V6:+, IPv4 and IPv6}" || bad "$1: port forward: $r"
}
captured() { # captured <when>
	[ "$(get 203.0.113.5)" = 200 ] && ok "$1: the LAN server's own connections are captured (a proxied site answers)" || bad "$1: the LAN server is not captured"
	[ "$(get 203.0.113.80)" = 200 ] && ok "$1: a direct site answers" || bad "$1: direct site"
}
works() { forwards "$1"; captured "$1"; reaches_fake "$1"; }
reaches_fake() {
	FIP=$(fake)
	case "$FIP" in 198.18.*|198.19.*) ;; *) bad "$1: LAN DNS answered '$FIP'";; esac
	[ "$(get "$FIP")" = 200 ] && ok "$1: a name answered with a fake IP ($FIP) works" || bad "$1: fake IP $FIP"
}
works "router mode"
# A packet without a SYN to a fake IP stays with the core: marked, it would
# leave through the main router.
MARKED=$(table | grep 'ip daddr != 198.18.0.0/15' | sed 's/.*counter packets \([0-9]*\).*/\1/')
SRV python3 - <<'PY'
import socket, struct
def sum16(b):
    n = sum(struct.unpack('>%dH' % (len(b) // 2), b)); n = (n >> 16) + (n & 0xffff); return ~(n + (n >> 16)) & 0xffff
src, dst = socket.inet_aton('192.168.77.2'), socket.inet_aton('198.18.77.77')
s = socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_RAW)
for port in (40001, 40002):
    tcp = struct.pack('>HHIIBBHHH', port, 443, 1000, 1000, 5 << 4, 0x10, 1024, 0, 0)
    c = sum16(src + dst + struct.pack('>BBH', 0, 6, len(tcp)) + tcp)
    tcp = tcp[:16] + struct.pack('>H', c) + tcp[18:]
    s.sendto(struct.pack('>BBHHHBBH4s4s', 0x45, 0, 40, 0, 0, 64, 6, 0, src, dst) + tcp, ('198.18.77.77', 0))
PY
[ "$(table | grep 'ip daddr != 198.18.0.0/15' | sed 's/.*counter packets \([0-9]*\).*/\1/')" = "$MARKED" ] && [ -n "$MARKED" ] && ok "TCP without a SYN to a fake IP is not let past" || bad "fake IP without a SYN marked"

L core start > /dev/null 2>&1; sleep 2
[ "$(rules)" = "$FIRST" ] && ok "core restarted: the same table, once" || bad "after a restart: $(rules)"
forwards "core restarted"

profile ", exclude_mac: [\"$SRVMAC\"]"
L profile set --file "$T/profile.yaml" | grep -q '"applied": true' || bad "profile set (exclude_mac)"
sleep 2
forwards "exclude_mac"
[ "$(get 203.0.113.5)" != 200 ] && ok "exclude_mac: its own connections are direct" || bad "excluded server still proxied"
[ "$(get 203.0.113.80)" = 200 ] && ok "exclude_mac: a direct site answers" || bad "exclude_mac: direct site"
reaches_fake "exclude_mac"
profile ""
L profile set --file "$T/profile.yaml" | grep -q '"applied": true' || bad "profile set (no exclude_mac)"

L core stop > /dev/null 2>&1; sleep 1
[ -z "$(table)" ] && ok "after stop: the table is gone" || bad "the table is left after stop"
forwards "after stop"

# nft that fails: a warning, and router mode runs all the same.
kill "$DAEMON"; wait "$DAEMON" 2> /dev/null
mkdir -p "$T/bin"; printf '#!/bin/sh\necho "Error: refused" >&2\nexit 1\n' > "$T/bin/nft"; chmod +x "$T/bin/nft"
start "$T/bin:$PATH" && ok "nft fails: the core runs" || bad "nft fails: the core does not run"
captured "nft fails"
L log list > "$T/log.txt" 2>&1
cat "$T/daemon.log" "$T/log.txt" "$T/home"/*.log 2> /dev/null | grep -q 'could not write the nftables table linker-gateway.*Error: refused' && ok "nft fails: the log says so" || bad "no warning in the log"

echo "RESULT pass=$pass fail=$fail"
[ "$fail" = 0 ] && [ "$pass" -gt 0 ] || exit 1
