# Profile reference

The profile is one YAML file (`profile.yaml` in the Linker home). Agents edit it with `linker profile get` / `linker profile set --revision <rev>`, or with the narrower commands (`node import`, `rule add`, `group select`, `sub add`, ...).

`linker profile get` (and the app's Profile page) hide node passwords, UUIDs, keys and subscription addresses as `***` unless you ask for them (`--secrets`, or "Show secrets" in the app). Saving the hidden form keeps the saved secrets; a new or renamed node or subscription needs its own.

Temporary rules (`linker site route --domain chatgpt.com --via US --for 2h`, `rule add --ttl`, `app route --for`, or "Temporary" in a route menu on the Sites and Apps pages) are not written to the profile: they sit before your rules until they end, and `linker temp list` and the Rules page show them. On the Sites and Apps pages a row with a temporary route shows how long is left, with +1 hour and End now.

```yaml
mode: rule                 # rule | global | direct
global: Proxy              # policy for global mode (default: the group Home picks a line in)
listen: 127.0.0.1:7890     # local HTTP + SOCKS5 proxy
allow_lan: false           # share the HTTP/SOCKS5 port with LAN clients; see docs/lan-devices.md
lan_auth: {username: phone, password: "..."}   # optional: LAN clients give these; loopback needs none (docs/lan-devices.md)
tun: false               # enhanced mode: a virtual network interface takes every app's traffic (needs the Linker Helper, see docs/enhanced-mode.md)
# fake_ip: false         # enhanced mode answers DNS with fake IPs (on by default) so lines resolve names themselves
browser_listen: 127.0.0.1:7891   # authenticated proxy for IN-USER rules
socks_listen: 127.0.0.1:7892     # optional: an extra SOCKS5-only port (absent: none)
http_listen: 127.0.0.1:7893      # optional: an extra HTTP-only port (absent: none)
ipv6: false                      # optional: IPv4 only; public IPv6 refused (absent: on; desktop only)
tun_stack: gvisor                # optional: enhanced mode's stack: system, gvisor, mixed (absent: mixed)
tun_mtu: 1500                    # optional: enhanced mode's MTU, 1280-9000 (absent: the core's default)
tun_strict_route: false          # optional: absent or true keeps strict routing (off only to debug)
tun_kill_switch: true            # optional: macOS, Linux: nothing leaves outside Linker while enhanced mode is on (absent: off)
fake_ip_filter: ["+.corp.example", "time.apple.com", "geosite:apple"]  # optional: real answers while Fake IP is on
test_url: https://www.gstatic.com/generate_204

dns:
  remote: [https://1.1.1.1/dns-query]   # used for proxied traffic, via the final policy
  # remote_detour: direct               # ask dns.remote from this computer (default: proxy)
  direct: [system]                      # system | udp/tcp/tls/https/quic/h3 addresses
  # proxy_server: [https://223.5.5.5/dns-query]  # lines' server names only; default: direct
  hosts:                                # fixed answers, see DNS below
    router.lan: 192.168.1.1
  policy:                               # per-domain DNS servers, see DNS below
    - {match: corp.example.com, server: 10.0.0.53}

proxies:
  - uri: "vless://uuid@host:443?security=reality&pbk=...&sid=...&sni=www.apple.com#US"
  - name: HK
    type: shadowsocks      # see "Node types" below
    server: hk.example.com
    port: 8388
    method: 2022-blake3-aes-128-gcm
    password: "..."

subscriptions:
  - name: airport
    url: https://example.com/sub
    interval: 12h          # empty = update manually; new subscriptions default to the provider's suggestion, else 24h
    filter: "HK|JP|US"     # keep matching node names
    exclude: "剩余|到期"     # drop matching node names (the provider's notices)
    rename:                # regex replacements, in order ($1 for groups)
      - {pattern: "^【.*?】", replace: ""}
    flag: true             # put the country flag before names that have none

rule_sets:
  - name: OpenAI
    url: https://example.com/OpenAI.list
    format: list           # Linker downloads and converts it (to a binary .srs): Surge list, Clash rule-provider or sing-box rule set
    interval: 24h          # how often (default 24h)
  - name: ads
    url: https://example.com/ads.srs
    format: binary         # binary (.srs) | source (.json): sing-box rule sets the core may fetch itself

groups:
  - {name: Proxy, type: select, proxies: [Auto, US, HK, DIRECT]}
  - {name: Auto, type: url-test, use: [airport], interval: 5m, tolerance: 50}
  - {name: US only, type: select, use: [airport], filter: "US"}

rules:
  - DOMAIN-SUFFIX,openai.com,US only
  - PROCESS-NAME,Telegram,Proxy
  - IN-USER,work,US only
  - RULE-SET,ads,REJECT
  - GEOSITE,cn,DIRECT
  - GEOIP,cn,DIRECT
  - MATCH,Proxy
```

### The rules a new profile starts with

On its first start Linker writes a profile that sends private addresses and the sites of one country directly, and everything else through `Proxy`:

| Region | Rules | Lists |
|---|---|---|
| China | `GEOSITE,cn,DIRECT`, `GEOIP,cn,DIRECT` | `geosite-cn`, `geoip-cn` |
| Russia | `GEOSITE,category-ru,DIRECT`, `GEOIP,ru,DIRECT` | `geosite-category-ru` (with `.ru`, `.su`, `.рф`), `geoip-ru` |
| Iran | `GEOSITE,category-ir,DIRECT`, `GEOIP,ir,DIRECT` | `geosite-category-ir` (with `.ir`), `geoip-ir` |

The region is the country set on the device when it is one of these three. Otherwise the app's language decides: Russian means Russia, Persian means Iran, anything else China. Linker reads this on the device and asks no service:

- macOS: Language & Region, `Region`.
- Windows: Settings, `Country or region`.
- Linux: the country in `LC_ALL`, `LC_MONETARY`, `LC_TIME` or `LANG`, in this order.
- Android: the SIM's country, else the region set on the phone.
- iPhone and iPad: Language & Region, `Region`.

This happens only when there is no profile yet: an existing profile never changes. To switch later, set **Russian sites**, **Iranian sites** or **Mainland China sites** on the Sites page to Direct, and the others to Default (`linker site route --category ru --via direct`, `linker site route --category cn --via off`).

## Node types

Nodes come from share links (`node import`, `uri:` entries), base64 subscription lists, Clash / mihomo YAML (subscriptions and `profile import-clash`), sing-box JSON (subscriptions and `node import`) or explicit fields in `proxies:`. A Clash configuration's `proxy-providers` with an http(s) URL become subscriptions on `profile import-clash`, so their lines stay up to date; file and inline providers are listed as not imported. A provider's `header` `User-Agent`, else the configuration's `global-ua`, becomes the subscription's `user_agent` (a subscription the profile already has with the same URL takes it when it has none); other request headers are listed as not imported. Linker never logs node secrets, and the API masks them (passwords, UUIDs, private keys, pre-shared keys) unless asked.

A sing-box JSON config, as the official sing-box apps take as a subscription, or just a list of its outbounds, is read like the `singbox` export writes it (`linker node export --format singbox`; exporting and importing again gives the same lines): each proxy outbound and each `wireguard` endpoint becomes a line, and so does the older `wireguard` outbound. A `shadowsocks` outbound whose `detour` is a `shadowtls` one becomes a shadowsocks line with ShadowTLS. `direct`, `block`, `dns`, `selector` and `urltest` outbounds are left out without a word (Linker's own groups and rules apply, not the config's), as are its `inbounds`, `dns` and `route`. Anything else Linker cannot hold is listed as not imported, with the reason: other types (`tor`, other endpoints), the `quic` transport, SOCKS4, an outbound that dials through another proxy (`detour`; set a chain with `via` instead) and files named by path (`private_key_path`, `certificate_path`). Settings without a counterpart in a Linker line, such as `multiplex` and `domain_resolver`, are dropped.

| Type | Share link | Clash `type` | Notes |
|---|---|---|---|
| `shadowsocks` | `ss://` (SIP002, legacy) | `ss` | all sing-box ciphers, including `2022-blake3-*` (multi-user keys `k1:k2`); plugins `obfs-local`, `v2ray-plugin`; ShadowTLS, see below |
| `vless` | `vless://` | `vless` | `flow: xtls-rprx-vision`, REALITY, transports `ws` `grpc` `http` (h2) `httpupgrade` `xhttp` (below) |
| `vmess` | `vmess://` (v2rayN JSON or URI) | `vmess` | `alter_id`, `global_padding`, `authenticated_length`, the same transports; `security` (`scy`, Clash `cipher`) `auto` over TLS is sent as `aes-128-gcm`, as Clash and mihomo do (the core alone would use `zero`, which Xray-family servers refuse); the profile keeps `auto` |
| `trojan` | `trojan://` | `trojan` | the same transports |
| `hysteria2` | `hysteria2://`, `hy2://` | `hysteria2` | `obfs: salamander`, bandwidth, port hopping (below) |
| `hysteria` | `hysteria://` | `hysteria` | Hysteria v1 over UDP (`faketcp` is not supported); `password` is the auth string, `obfs_password` the obfs key, `up_mbps`/`down_mbps` are required |
| `tuic` | `tuic://` | `tuic` | TUIC v5 (`uuid` + `password`); `zero_rtt`, `heartbeat`; TUIC v4 (token) is not supported |
| `anytls` | `anytls://` | `anytls` | idle-session settings |
| `mieru` | `mierus://`, `mieru://` | `mieru` | TCP or UDP transport, port ranges, multiplexing, handshake mode, traffic pattern, MTU (below) |
| `wireguard` | `wireguard://`, `wg://` (v2rayN) | `wireguard` | several peers, `reserved` (e.g. Cloudflare WARP); AmneziaWG 1.0, 2.0 and 3.x (`amnezia`, below; Clash `amnezia-wg-option`); a wg-quick or AmneziaWG `.conf` file too (below) |
| `ssh` | `ssh://user:pass@host:port` | `ssh` | password or private key, `host_key` pinning |
| `snell` | — | `snell` | versions 4, 5 and 6; v5 connects with the v4 protocol (v5 servers accept it); `obfs: http`/`tls` with `obfs_host` (v4/v5) |
| `socks`, `http` | `socks5://`, `http(s)://` | `socks5`, `http` | |
| any of `socks`, `http`, `ssh`, `shadowsocks` over a DNS tunnel | `slipnet://` (SlipNet) | — | `dnstt` block, below |

Naive (`naive+https://`) is reported as not supported yet: the core needs an extra native library for it.

A WireGuard `.conf` file (as `wg-quick` and most WireGuard servers and apps write it: `[Interface]` with `PrivateKey`, `Address`, `MTU`, then each `[Peer]` with `PublicKey`, `PresharedKey`, `AllowedIPs`, `Endpoint`) can be pasted or chosen in the Add lines dialog, given to `node import`, or served by a subscription. It becomes one line named `WireGuard <endpoint>`; `DNS`, `ListenPort`, `PersistentKeepalive` and the `PreUp`/`PostUp` commands are wg-quick's own settings and are left out. An AmneziaWG `.conf` (the same, with `Jc`, `Jmin`, `Jmax`, `S1`-`S4`, `H1`-`H4`, `I1`-`I5` and 3.x's `HeaderProtectionKey`, `ContentPaddingAddition`, timers, `RandomTrailers`, `DisableCookies` in `[Interface]`) becomes a line named `AmneziaWG <endpoint>` with those settings. If they are all off (`Jc = 0`, `S* = 0`, `H1`-`H4` = 1-4), the file is plain WireGuard and imported as such. The Amnezia app writes such a file when you share a connection in the AmneziaWG format; its own `vpn://` keys are not read (their format is not documented).

Lines Linker recognises but cannot connect with yet are skipped with a reason the apps show in their own language (the `code` of each skipped entry):

- `xhttp`: VMess or Trojan over the XHTTP (`splithttp`) transport. Linker runs XHTTP for VLESS only (below). Builds without the `with_xhttp` tag also skip VLESS over XHTTP.
- `tls`: a SOCKS5 line over TLS (Clash `tls: true`, or a `socks5://` link with `security=tls`), which the core can't connect with.
- `amneziawg_15`: an AmneziaWG line or `.conf` that uses 1.5's `J1`-`J3` or `Itime`, which AmneziaWG 2.0 dropped (empty or 0 is fine).
- `amnezia_key`: an Amnezia app key (`vpn://`); share the connection from the Amnezia app as an AmneziaWG `.conf` instead.
- `amneziawg`, `amneziawg_conf`: AmneziaWG lines and files, from Linker versions before AmneziaWG support.

A skipped share link is named by its name (`#name`), else as `vless line to host:port`, never by the link itself: the rest of a link is a password or a UUID.

TLS options apply to VMess, VLESS, Trojan, Hysteria, Hysteria 2, TUIC, AnyTLS and HTTP lines. Other types leave them out with a warning: Shadowsocks, Snell and SSH have their own encryption (an imported `tls: true` on them is ignored, as mihomo does), and a SOCKS5 line with TLS refuses connections rather than sending its traffic in the clear.

TLS options apply to these types:

```yaml
tls:
  enabled: true
  sni: www.example.com
  insecure: false
  alpn: [h2, http/1.1]
  fingerprint: chrome        # uTLS: chrome firefox edge safari 360 qq ios android random randomized
  certificate_sha256: 3f9c...  # pins the server's certificate (64 hex digits, colons allowed)
  reality: {public_key: ..., short_id: ...}
  ech: {enabled: true, config: <base64 ECHConfigList>}   # no config: looked up in DNS
```

An unknown fingerprint is replaced by `chrome`, with a warning.

`certificate_sha256` pins the server's certificate: the line accepts the certificate whose SHA-256 this is (`openssl x509 -noout -fingerprint -sha256`), whatever its issuer and names, and no other. This lets a server with its own certificate use a cover `sni` such as `addons.mozilla.org`. In a Clash file it is mihomo's `fingerprint` (the uTLS fingerprint there is `client-fingerprint`); Clash export writes it back. Share links carry it as `pcs` (Xray; a comma-separated list, of which the first SHA-256 is kept) or `pinSHA256` (Hysteria 2), and Linker writes them. For now only AnyTLS lines check the pin: a pinned line of another type checks the certificate as usual (against `sni`), with a warning. In enhanced mode on macOS and Linux it needs an updated Linker Helper; until then the line checks the certificate as usual. Share links carry ECH as `ech=<base64>` (or `ech=1` for a DNS lookup); Clash as `ech-opts: {enable, config}`.

**Port hopping** (Hysteria 2 and v1): `ports` lists extra ports or ranges and `hop_interval` how often to switch. Links may write them in the host part (`hysteria2://auth@host:443,20000-30000/?...`) or as `mport=20000-30000`; Clash as `ports: "20000-30000"` and `hop-interval: 30`.

```yaml
proxies:
  - {name: HY2, type: hysteria2, server: h.example.com, port: 443, password: "...", ports: ["20000-30000"], hop_interval: 30s}
```

**XHTTP** (VLESS over Xray's `xhttp` transport, formerly `splithttp`; common with REALITY in Russia). sing-box has no XHTTP, so Linker runs these lines through Xray (xray-core, MPL-2.0, see [THIRD-PARTY-NOTICES.md](../THIRD-PARTY-NOTICES.md)) inside the same process: each such line hands its connections straight to its own small Xray instance, which reaches the server through the line's usual dialer (proxy chains, interface binding, DNS). Nothing listens on a port for this, so nothing is reachable from other devices. To the rest of Linker an XHTTP line is a line like any other: rules, groups (Automatic included), delay tests and per-line traffic work as usual.

```yaml
proxies:
  - name: RU
    type: vless
    server: 1.2.3.4
    port: 443
    uuid: "..."
    tls: {enabled: true, sni: www.example.com, fingerprint: chrome, reality: {public_key: ..., short_id: ...}}
    transport:
      type: xhttp
      path: /xh
      host: cdn.example.com          # optional
      mode: auto                     # auto (default), packet-up, stream-up, stream-one
      headers: {User-Agent: ...}     # optional
      extra: {xPaddingBytes: "100-1000", xmux: {maxConcurrency: "16-32"}}   # optional, Xray's names
```

- Share links: `vless://uuid@host:port?type=xhttp&path=/xh&host=...&mode=packet-up&security=reality&pbk=...&sid=...&sni=...&fp=chrome&extra=<URL-encoded JSON>`. `type=splithttp` is read too. Headers in `extra` become `headers`.
- Clash / mihomo: `network: xhttp` with `xhttp-opts: {path, host, mode, headers, no-grpc-header, x-padding-bytes, sc-max-each-post-bytes, reuse-settings: {max-concurrency, max-connections, c-max-reuse-times, h-max-request-times, h-max-reusable-secs}}`. A line with `download-settings` (downloads from another server) is not imported, with the reason.
- `extra` keeps Xray's own setting names: `xPaddingBytes`, `xPaddingObfsMode`, `xPaddingKey`, `xPaddingHeader`, `xPaddingPlacement`, `xPaddingMethod`, `uplinkHTTPMethod`, `sessionPlacement`, `sessionKey`, `seqPlacement`, `seqKey`, `uplinkDataPlacement`, `uplinkDataKey`, `uplinkChunkSize`, `noGRPCHeader`, `noSSEHeader`, `scMaxEachPostBytes`, `scMinPostsIntervalMs`, `scMaxBufferedPosts`, `scStreamUpServerSecs` and `xmux` (`maxConcurrency`, `maxConnections`, `cMaxReuseTimes`, `hMaxRequestTimes`, `hMaxReusableSecs`, `hKeepAlivePeriod`). Others, such as `downloadSettings`, are left out with a warning; the profile keeps them.
- XHTTP works with VLESS only. `flow: xtls-rprx-vision` does not work over XHTTP and is left out, with a warning. UDP goes to one destination per connection (XUDP over the line).
- XHTTP lines export as share links and Clash (`node export`), not as sing-box JSON. Xray's mihomo-only names have no Clash form and are left out of a Clash export.
- On iPhone and iPad the Packet Tunnel caps XHTTP's buffers to stay under its memory limit:
  - packet-up posts are limited to 128 KB; a line's own `scMaxEachPostBytes` still takes precedence;
  - each connection gets 64 KB inside Xray;
  - HTTP/2 downloads get 256 KB per stream and 1 MB per HTTP/2 connection.

  The defaults are 4 MiB per stream and 1 GiB per HTTP/2 connection. Fast downloads can go a little slower when the phone reads them slowly.
- Builds without the `with_xhttp` tag skip XHTTP links and Clash proxies at import, with the code `xhttp`. XHTTP lines already in a profile are kept, but they refuse connections with a warning so the rest of the profile still works. An older Linker Helper in enhanced mode does the same.

**ShadowTLS** (v2, v3) wraps a shadowsocks node; Linker adds a ShadowTLS outbound named `<node>/shadow-tls` that the node dials through. From Clash: `plugin: shadow-tls` with `plugin-opts: {host, password, version}`; from Shadowrocket links: the `shadow-tls=` parameter.

```yaml
  - name: SS over ShadowTLS
    type: shadowsocks
    server: s.example.com
    port: 443
    method: 2022-blake3-aes-128-gcm
    password: "..."
    shadow_tls: {version: 3, password: "...", sni: www.apple.com, fingerprint: chrome}
```

**WireGuard** compiles to a sing-box endpoint named after the node; groups and rules use it like any node. A peer without `server` uses the node's server and port; `allowed_ips` defaults to everything.

```yaml
  - name: WARP
    type: wireguard
    server: 162.159.192.1
    port: 2408
    wireguard:
      private_key: "..."
      local_address: [172.16.0.2/32, "2606:4700:110::2/128"]
      mtu: 1280
      peers:
        - {public_key: "...", reserved: [1, 2, 3]}
```

On Android a WireGuard line without `reserved` runs on Linker's AmneziaWG endpoint with every AmneziaWG setting off, which is plain WireGuard on the wire. The core's own WireGuard reads and writes UDP in batches of 128 there and keeps about 16 MB of buffers per line, for every WireGuard line in the profile; the AmneziaWG endpoint sends one packet at a time and keeps about 1.5 MB. Lines with `reserved`, and every line on the desktop and iOS (where batches are already one packet of 1700 bytes), stay on the core's WireGuard.

**AmneziaWG** is WireGuard with packets made to look like something else. A `wireguard` line becomes AmneziaWG with an `amnezia` block, whose settings must match the server's (they come from its `.conf`):

```yaml
  - name: AWG
    type: wireguard
    server: awg.example.com
    port: 51820
    wireguard:
      private_key: "..."
      local_address: [10.8.1.2/32]
      peers:
        - {public_key: "...", pre_shared_key: "..."}
      amnezia:
        jc: 4            # junk packets before each handshake, jmin-jmax bytes each
        jmin: 40
        jmax: 70
        s1: 15           # padding of the handshake messages; s3, s4: AmneziaWG 2.0
        s2: 68
        h1: "1020-1040"  # message types: a number, or a range (2.0)
        h2: "2020-2040"
        h3: "3020-3040"
        h4: "4020-4040"
        i1: "<b 0xc2000000><r 16>"   # signature packets i1-i5
```

AmneziaWG 3.x adds `header_protection_key` (a secret, masked and exported as a placeholder like the private key; needs `s1`-`s4` of 12 or more), `content_padding_addition`, `rekey_after_time`, `rekey_timeout`, `reject_after_time`, `keepalive_timeout`, `max_handshake_attempts` (seconds or counts, a number or a range `a-b`), `random_trailers` and `disable_cookies`. 1.5's `j1`-`j3` and `itime` are not supported. Without an `amnezia` block, or with every setting off, the line is plain WireGuard. `reserved` bytes cannot be used with AmneziaWG: they are part of its message types.

An AmneziaWG line runs on Linker's own network stack, as WireGuard does, on every platform. It exports as Clash `amnezia-wg-option` (1.0 to 2.0 settings; 3.x settings have no Clash form). It has no share link and no sing-box export, since the official sing-box has no AmneziaWG.

**DNS tunnel (DNSTT)**: a line whose connections travel in DNS queries and answers, for networks where nothing but DNS gets through (mobile "whitelist" shutdowns). The tunnel is [dnstt](https://www.bamsoftware.com/software/dnstt/) (David Fifield, public domain): the client sends its data in the names it asks for under a domain delegated to the tunnel's server, and the server answers in TXT records. It is slow (a few Mbit/s at best, often less) and easy to recognise, so use it when nothing else connects.

The tunnel's server (`dnstt-server`) forwards every connection to one address, a SOCKS5, HTTP, SSH or Shadowsocks server. In Linker that is a line of one of those types with a `dnstt` block: the line runs over the tunnel, and its `server` and `port` are that address as the tunnel's server sees it (often `127.0.0.1`). They are never dialed from your device, and a name there is never looked up. The line's own authentication (a SOCKS5 password, an SSH key) works as usual, and an SSH or Shadowsocks line encrypts its traffic end to end inside the tunnel, which also encrypts it (Noise).

```yaml
  - name: RU tunnel
    type: ssh
    server: 127.0.0.1
    port: 22
    username: user
    password: "..."
    dnstt:
      domain: t.example.com        # delegated (NS) to the tunnel's server
      public_key: 0123...cdef      # the server's key, 64 hex digits (server.pub)
      resolver: system             # default; or 1.1.1.1, udp://, tcp://, tls://, https://
```

`resolver` is the DNS server the queries go to. `system`, the default, is the network's own resolver: in a shutdown it is often the only one that answers. In enhanced mode on a computer, that is the resolver the network hands out (DHCP), since the system's points back at Linker; on phones it is the system's. A public resolver over UDP, TCP, TLS (DoT) or HTTPS (DoH) may be faster where it is reachable. A resolver given by name is looked up with the direct DNS server. The queries always go from your device to that resolver: never through a proxy, a `via` chain or the tunnel. A line over a DNS tunnel cannot go through another line (`via`): it refuses connections. A resolver that answers HTTP 429 (too many requests) makes the line pause for 10 seconds; other failures, briefly and longer each time.

DNS tunnels are in builds with the `with_dnstt` tag (every build `make` produces). Without it, `slipnet://` links are refused at import, and DNSTT lines already in a profile refuse connections. A tunnel opens on the line's first connection and closes after two minutes without one, so an unused line sends no queries. In enhanced mode on macOS and Linux it needs an updated Linker Helper; until then the line refuses connections. On iPhone and iPad the tunnel buffers less (128 KiB per connection), to stay within the system's memory limit for VPNs.

**SlipNet** (Android and desktop) shares DNSTT profiles as `slipnet://` links, which Linker imports: a `dnstt` profile becomes a SOCKS5 line over the tunnel, a `dnstt_ssh` profile an SSH line (its SSH host, port, user and password). The resolver is the profile's DoH URL, or the first of its resolvers over UDP, TCP or TLS; SlipNet's own settings (local port, congestion control and so on) are left out. Other SlipNet profile types (NoizDNS, VayDNS, plain SSH or SOCKS, VLESS) and encrypted profiles (`slipnet-enc://`) are not imported. A line over a DNS tunnel has no share link or export (no other client Linker writes for reads it), and backups without credentials leave out its `public_key`.

**Mieru** (`mieru`, by enfein; common in Russia) runs on Linker's own outbound, built on mieru's client library, on every platform. A line takes mieru's username and password and the server's port, over TCP (the default) or UDP:

```yaml
proxies:
  - name: Mieru
    type: mieru
    server: m.example.com
    port: 8964
    ports: ["2000-2010"]             # optional: more ports or ranges, as mieru's port_range
    username: alice
    password: "..."
    mieru:
      transport: TCP                 # TCP (default) or UDP
      multiplexing: MULTIPLEXING_LOW # MULTIPLEXING_OFF, _LOW, _MIDDLE, _HIGH
      handshake_mode: HANDSHAKE_NO_WAIT   # optional; HANDSHAKE_STANDARD is the default
      traffic_pattern: "CAcaBAgBEAI="     # optional: mieru's base64 traffic pattern
      mtu: 1400                      # UDP only, 1280-1500
```

- Share links: mieru's own. `mierus://user:pass@host?profile=Name&port=8964&protocol=TCP&port=2000-2010&protocol=TCP&multiplexing=...&handshake-mode=...&traffic-pattern=...&mtu=...` is one profile with one server; ports over TCP and over UDP in one link (mieru's own example has both) give a line for each transport, named `<profile> TCP` and `<profile> UDP`, and where one link is expected, the TCP line. Linker writes this form (`profile` is the line's name), which mieru (`mieru apply config`) and mihomo-based apps read. `mieru://<base64>` is a whole mieru client configuration (`mieru export config`): importing it gives a line for each profile, server and transport; given where one link is expected, its first line. A configuration that keeps only the password's hash cannot connect and is refused.
- Clash / mihomo: `type: mieru` with `port` or `port-range`, `transport`, `username`, `password`, `multiplexing`, `handshake-mode` and `traffic-pattern`. Linker writes `port-range` alone when a range covers the port, as mihomo takes one or the other.
- sing-box JSON: Linker's own `linker-mieru` outbound, and the `mieru` outbound of sing-box forks (`server_ports`, `transport`, `username`, `password`, `multiplexing`).
- A traffic pattern changes only how your own traffic looks; it is not a key, and a client without the server's pattern still connects.
- All ports of a line use one transport: a server that listens on TCP and UDP gives two lines. mieru has no other transport: a Clash proxy's `network` (ws, grpc ...) is ignored, and a line with one is refused.
- The server is an IP address or a domain name; an internationalized name (`сервер.рф`) goes to mieru in its punycode form. Anything else (`1.2.3.4.5`, an address with a zone such as `fe80::1%en0`) is refused, and a line that has one in a profile refuses connections with a warning rather than stopping the others.
- On iPhone and iPad a line over mieru's UDP transport refuses connections, with a warning: mieru remembers each UDP packet it receives for up to six minutes to refuse replays, and at a steady 15-20 Mbit/s that alone outgrows the Packet Tunnel's memory limit. Use the server's TCP port there. On computers and Android, after a long fast UDP download that memory (up to about 50 MB) is given back within six minutes.
- In enhanced mode on macOS and Linux a mieru line needs an updated Linker Helper; until then it refuses connections, with a warning.
- Mieru is built in through the `with_mieru` build tag (in `TAGS`, `IOS_TAGS` and `ANDROID_TAGS`), in its own files, so a build can leave it out. Without the tag nothing of mieru is linked: its links and Clash or sing-box mieru lines are refused at import, such lines already in a profile refuse connections, and the Helper does not offer it.

## Sharing and exporting nodes

A node's share link (`linker node share --name <node>`, the share button on the Policies page, MCP `share_node`) is written the way the importer reads it, so importing the link gives the same node. Whole exports (`linker node export`, the Export button, MCP `export_nodes`) come as Clash YAML, sing-box outbounds (plus `endpoints` for WireGuard) or a base64 list of share links.

- **Secrets** (passwords, UUIDs, private and pre-shared keys) are placeholders such as `YOUR_PASSWORD` unless asked for (`--secrets`; in the app, "Include secrets" and a second confirmation). The result keeps its shape and still imports, ready to fill in. Files written with secrets get mode 0600. QR codes appear only with secrets, since a link with placeholders cannot be used.
- **Subscription nodes** are marked (a comment in Clash, a note in the app and the CLI): better to give the other person the subscription itself. Subscription URLs are never exported.
- **What a format cannot hold** is reported: Snell has no share-link format (export it as Clash); Clash has no Trojan without TLS; a WireGuard link holds one peer; AmneziaWG has no share link or sing-box form, and its 3.x settings have no Clash form; a line over a DNS tunnel has no export at all; custom WebSocket headers, early data, VMess padding options, TUIC heartbeat and AnyTLS idle settings have no link form; a mieru link holds one transport and are left out with a note.

## DNS

`dns.remote` resolves names that go through a line (its queries travel through the final policy); `dns.direct` resolves names that go direct and the proxy servers themselves. Only the first server of each is used for now.

`dns.remote_detour` says how `dns.remote` is reached: `proxy` (the default; the profile then leaves the key out) sends its queries through the final policy, like unmatched traffic; `direct` asks it from this computer, without a line, for a resolver you reach yourself: a local mosdns or AdGuard Home (`127.0.0.1:5335`), or a DoH server on your network. Which names it resolves does not change, only how its queries travel; with `direct` that resolver sees them from your own address. A remote resolver on this computer (`127.0.0.0/8`, `::1`, `localhost`) is always asked directly, whatever the setting: through a line it would be the line's server's own and could never answer. Settings → DNS (Reach remote DNS), `linker settings set --dns-remote-detour direct`, or `dns_remote_detour` in the settings API.

```yaml
dns:
  remote: ["udp://127.0.0.1:5335"]   # mosdns on the router
  remote_detour: direct
```

**Names on a VPN.** `dns.direct: [system]` (the default) answers direct names as the system does, for the hosts file and a VPN's own DNS:

- In system-proxy mode the system resolves them, as for other apps: the hosts file and the per-domain DNS servers a VPN sets (on macOS, the resolvers `scutil --dns` lists) apply.
- In enhanced mode and gateway mode the system's resolver is Linker itself, so Linker stands in for it: a name in the hosts file (`/etc/hosts`, on Windows `drivers\etc\hosts`) is answered from there; on macOS a name under a domain that has a resolver of its own (a VPN client adds one for its internal domains, or a file in `/etc/resolver/`) is asked from that resolver; every other name goes to the DNS server the network hands out (DHCP), with public servers behind it. A VPN's resolver that does not answer makes the lookup fail rather than ask the network's server, which cannot know the VPN's names. Windows' per-domain rules (NRPT) and systemd-resolved's per-link domains are not read: there, and for a VPN that replaces the system's DNS server instead of adding one for its domains, give the names a `dns.policy` entry with the VPN's DNS server (`{match: corp.example.com, server: 10.16.0.1}`; `scutil --dns` on macOS shows its address), or fixed answers in `dns.hosts`. This needs a Linker Helper that knows it (macOS; feature `system_dns`); with an older one the direct resolver is the network's DHCP server alone, as before, until the Helper is updated.

Direct connections and these DNS servers follow the VPN's routes in every mode (see [network-audit.md](network-audit.md#direct-through-a-vpns-routes)). With Fake IP, apps still get fake addresses for these names; the real address is looked up as above when the connection goes direct.

`dns.proxy_server` (optional, mihomo's `dns.proxy-server-nameserver`) resolves the lines' server names in place of `dns.direct`, for when the direct resolver answers them wrongly or not at all; nothing else uses it. It takes the same addresses as `dns.direct`. A line behind another line (`via`) is reached through that line, which resolves its name. In enhanced mode `system` is left to `dns.direct`, which already avoids asking the system resolver through the TUN interface.

### Hosts

`dns.hosts` gives fixed answers, like Surge's `[Host]` section or a hosts file:

```yaml
dns:
  hosts:
    router.lan: 192.168.1.1               # one address
    nas.home: [10.0.0.2, "fd00::2"]       # several; A and AAAA queries get their own
    "*.dev.test": 127.0.0.1               # every subdomain (not dev.test itself)
    "+.internal.test": 10.0.0.9           # the domain and every subdomain
    api.staging.example.com: api.example.com   # another domain (an alias)
```

- A name mapped to addresses answers A and AAAA queries from the list (an empty answer when the list has no address of that family) and any other query type with an empty answer; it never reaches an upstream server. Exact names win over wildcards, and longer wildcards over shorter ones.
- Connections to the name go to the mapped addresses, including through a line: Linker looks the name up in the hosts list before the rules run. The rules still see the name (`DOMAIN` rules match it) and also the mapped addresses (`IP-CIDR` rules match them).
- A name mapped to another domain is an alias: connections to it go to that domain, whichever rule sends them; the rules decide by the name the app asked for. How: every routing rule gets a copy, placed just before it, that matches only alias names and sends the connection on to the target; aliases to the same target share one copy. Each distinct alias target therefore adds one copy of every rule (a profile with 300 rules and 3 alias targets compiles to about 1,200), and more than 10 targets gives a warning. Prefer mapping to addresses, or to few targets, when the profile has many rules. A DNS server cannot answer with another name's addresses, so in enhanced mode with Fake IP the alias gets a fake IP; otherwise the alias name must still resolve for apps that look it up themselves (the system proxy path does not need that). An alias to a name with addresses in `dns.hosts` takes those addresses.
- Names are case-insensitive. Clash `hosts` are imported.

### DNS by domain

`dns.policy` sends some names to their own DNS server, like Clash's `nameserver-policy` and Surge's `server:` option. Entries are checked in order; the first match wins.

```yaml
dns:
  policy:
    - {match: corp.example.com, server: 10.0.0.53}          # the domain and its subdomains
    - {match: "RULE-SET:corp", server: "tls://10.0.0.53"}   # a rule_sets entry
    - {match: "GEOSITE:cn", server: "https://223.5.5.5/dns-query"}
    - {match: "WILDCARD:*.svc.example", server: 10.0.0.53}  # a.svc.example, not svc.example or a.b.svc.example
    - {match: home.arpa, server: direct}                    # the dns.direct resolver
    - {match: example.net, server: remote}                  # the dns.remote resolver
```

`match` also accepts Clash's spellings (`+.example.com`, `geosite:cn`, `rule-set:corp`); they are stored in the form above. A `WILDCARD:` pattern is mihomo's wildcard: each `*` is exactly one label. A pattern with `*` anywhere but at the very start (`www.*.example.com`) is stored as `WILDCARD:` by itself; a leading `*.example.com` written here keeps its older meaning, the domain and all its subdomains (write `WILDCARD:*.example.com` for one label). `server` takes the same addresses as `dns.direct`, or `direct` / `remote`. Address servers are asked directly, not through a line; use `remote` for names whose queries should go through one.

Clash `dns.nameserver-policy` is imported with the first server of each entry. Keys may list several matches separated by commas (`+.a.com,+.b.com`, `geosite:cn,private`, where a bare word takes the `geosite:` or `rule-set:` before it). mihomo's `*` keys keep their one-label meaning (`*.example.com` becomes `WILDCARD:*.example.com`). The import report lists what is skipped: `rule-set:` providers that were not imported, other key forms, and servers Linker cannot ask (`dhcp://`, `rcode://`).

Connections also follow it. When a rule sends a policy name `DIRECT` (a rule naming `DIRECT` itself, the final `MATCH,DIRECT`, or direct mode), Linker looks the name up with the policy's server and connects to that answer, so internal names that only an office DNS server knows work through the proxy port too. If that server cannot be reached, those connections fail. Names that go through a line are not looked up here: the line gets the name and resolves it at its end. A rule naming a group whose current choice is `DIRECT` uses the `dns.direct` resolver instead; point such names at `DIRECT` with their own rule.

### Order, and Fake IP

Linker's DNS checks, in this order:

1. `dns.hosts` (fixed answers);
2. `dns.policy` (the chosen server's real answer);
3. in enhanced mode with Fake IP: local names (`.lan`, `.local`, `.localdomain`, `.home.arpa`, `.ts.net`);
4. names that `DOMAIN`, `DOMAIN-SUFFIX` or `GEOSITE` rules send `DIRECT`: the direct resolver;
5. with Fake IP and IP rules: the direct resolver, keeping its answer only when an IP rule covers it. On phones it gets 1 second: a resolver that is slower, or does not answer, no longer holds the lookup (it used to wait up to 10 seconds), and the name gets a fake address (computers have public servers behind the direct resolver after 400 ms instead);
6. with Fake IP: a fake address; otherwise the remote resolver (or direct, without one).

So hosts and per-domain names always get real answers, never fake ones (an alias gets a fake IP on purpose, see above). `linker dns query --name <domain>` (also in Settings and over MCP) shows which step answers a name, the server, the answer and whether it is a fake IP. `GEOSITE` and `RULE-SET` entries cannot be checked offline; the explanation lists them.

Edit these in the app (Settings → Advanced · DNS) or with `linker dns host-set`, `dns host-remove`, `dns policy-add` and `dns policy-remove`.

## Rules

Rules are checked top to bottom; the first match wins. Format: `TYPE,VALUE,POLICY[,no-resolve]`. The last rule must be `MATCH,POLICY` (alias `FINAL`).

| Type | Value | Notes |
|---|---|---|
| `DOMAIN` | exact host | |
| `DOMAIN-SUFFIX` | `example.com` | matches the domain and its subdomains |
| `DOMAIN-KEYWORD` | substring | |
| `DOMAIN-REGEX` | Go regular expression | |
| `IP-CIDR` (`IP-CIDR6`) | prefix | resolves domains first unless `no-resolve` |
| `SRC-IP-CIDR` | prefix | client address (LAN devices) |
| `SRC-MAC` | six-byte unicast MAC | device identity from the passive neighbor table; unknown does not match |
| `IP-ASN` | AS number, e.g. `13335` or `AS13335` | automatically downloads MetaCubeX ASN source rule sets; resolves domains unless `no-resolve`; see below |
| `GEOIP` | country code, or `private` | uses SagerNet geoip rule sets (see below) |
| `GEOSITE` | category, e.g. `cn`, `google` | uses SagerNet geosite rule sets (see below) |
| `PROCESS-NAME` (`PROCESS`) | executable name, e.g. `Telegram`, `chrome.exe`; on Android the app's package name, e.g. `org.telegram.messenger` | needs TUN (M1) to see every app; with the system proxy only apps that use it are seen. On Android only package names match; on iOS it never matches (the system does not say which app a connection belongs to) |
| `PROCESS-PATH` | full path | desktop only: never matches on phones |
| `DST-PORT` | `443` or `8000-9000` | |
| `SRC-PORT` | `50000` or `50000-51000` | client source port; independent of the destination port |
| `PROTOCOL` | `HTTP`, `HTTPS`, `TCP`, `UDP`, `QUIC` | TCP/UDP match the transport; HTTP/HTTPS/QUIC use sniffing. HTTPS matches TLS traffic, including non-HTTP TLS |
| `SUBNET` | CIDR, `ROUTER:IP`, `SSID:pattern`, `TYPE:WIFI/WIRED/OTHER` | current outgoing network, shared with network policies; see below |
| `USER-AGENT` | unsupported | parsing fails with a MITM explanation and alternatives: `PROCESS-NAME`, `DOMAIN`, `IN-USER` |
| `NETWORK` | `tcp` or `udp` | |
| `RULE-SET` | a `rule_sets` name | IP entries in a list match without resolving domains (Surge `no-resolve`) |
| `IN-USER` | username on `browser_listen` | per-browser / per-profile routing: point a browser profile at `browser_listen` with that username and password |
| `IN-NAME` | a listener's name | connections that came in on that [listener](#listeners-and-sub-rules) |
| `IN-PORT` | `7900` or `7900-7910` | connections that came in on a local port in the range: a listener's, `listen`, `socks_listen`, `http_listen` or `browser_listen` |
| `IN-TYPE` | `mixed`, `socks`, `http` or `tun` | connections that came in on that kind of local port (`tun`: enhanced mode) |
| `SUB-RULE` | `(CONDITION),TABLE` | when the condition matches, the rules of [sub-rule table](#listeners-and-sub-rules) TABLE decide; when none of them matches, the next rule does |
| `AND`, `OR`, `NOT` | conditions in parentheses | see below |
| `MATCH` | — | final rule |

Combine rules with `AND`, `OR` and `NOT`, as in Surge and Clash. Each condition is a rule without its policy, in its own parentheses; conditions can nest. `NOT` takes one condition.

```yaml
- AND,((DOMAIN-SUFFIX,example.com),(NETWORK,udp)),REJECT       # QUIC to example.com
- OR,((PROCESS-NAME,curl),(DST-PORT,8443)),DIRECT
- NOT,((OR,((GEOSITE,cn),(GEOIP,cn)))),Proxy                   # everything not Chinese
```

An `IP-CIDR` or `GEOIP` condition resolves the domain first unless it has `no-resolve`, as on its own. `linker route explain` evaluates combined rules too. It checks `GEOSITE`, `GEOIP` and `RULE-SET` conditions against Linker's downloaded copies of the sets; one it cannot check offline (no copy yet, or entries such as ports, processes or logical rules) makes the rule uncertain only when it could change the result.

Policies are a group name, a node name, `DIRECT` or `REJECT`.

`GEOIP` and `GEOSITE` use [SagerNet's geoip](https://github.com/SagerNet/sing-geoip) and [geosite](https://github.com/SagerNet/sing-geosite) rule sets (`geoip-cn`, `geosite-google`). Linker keeps copies of the ones the rules use under `rulesets/`, updates them every 72 hours, and the core loads those copies, reloading a file in place when it changes: an update cuts no connection. In enhanced mode on macOS and Linux the core runs in the Linker Helper with [private copies](enhanced-mode.md) of the files, so a rule list whose contents changed reloads the core, which ends open connections (an update that changes nothing does not); changed geo data is used from the next reload, or at once with `linker ruleset update --name geoip-cn`. The core never downloads them itself, so a first start does not wait on the network (or hang where GitHub is blocked): until Linker has a copy, the set is an empty stand-in and rules that use it match nothing. Linker fetches it right after the start, directly and then through its own proxy once a line works, tries again every minute while it fails, and reloads the core once when the first copy arrives. `linker status` and the Rules page say what is still missing, and why. A geo set in a new format is used from the next reload, or at once with `linker ruleset update --name geoip-cn`. A failed update keeps the copy from before. `linker ruleset list` shows every downloaded rule set (rule lists, IP-ASN data and geo data) with its source, last update, size and last error; `linker ruleset update [--name …] [--dry-run]` updates them now. The `__linker_geo_` name prefix is reserved for these copies.

`IP-ASN` uses [MetaCubeX ASN source rule sets](https://github.com/MetaCubeX/meta-rules-dat/tree/sing/asn), which contain IPv4/IPv6 prefixes. The normal rule-list downloader keeps a local copy under `rulesets/`, refreshes it daily and preserves the last good copy if a download fails. Run `linker rulelist update` to fetch immediately. No separate `rule_sets` entry is needed. The `__linker_ip_asn_` name prefix is reserved for these generated subscriptions. Without a first copy, compilation warns and skips the entire containing rule (including AND/OR/NOT), so the core can start and missing data inside NOT cannot become a catch-all. Offline `route explain` reads the same local data; without it the rule is uncertain. `no-resolve` behaves like `IP-CIDR`.

`SUBNET` describes the network this computer is on, using the same physical-interface snapshot as network policies; it does not match the destination or the address of a LAN client. A CIDR matches a local address of the outgoing interface. `ROUTER:` matches its default gateway IP exactly; it is not a router MAC address. `SSID:` is case-sensitive and supports `*` and `?`; macOS may hide it without Location permission, so prefer `ROUTER:` or a CIDR when the name cannot be read. `TYPE:WIRED` matches Ethernet (`TYPE:ETHERNET` is an alias). BSSID and cellular conditions are not supported.

Network changes recompile SUBNET conditions, including conditions nested in logical rules. An unknown network or hidden required field produces a warning and temporarily compiles that SUBNET condition as false, allowing the core to start. Logical rules use that false value too (so NOT of an unknown SUBNET is true) until a network change supplies known data. An offline explanation without a snapshot returns `unknown` and says which information is missing.

```yaml
rules:
  - IP-ASN,13335,Proxy,no-resolve
  - AND,((SUBNET,SSID:Office-*),(PROTOCOL,TCP)),DIRECT
  - SUBNET,ROUTER:192.168.1.1,DIRECT
  - SUBNET,192.168.1.0/24,DIRECT
  - SRC-PORT,50000-51000,DIRECT
  - PROTOCOL,QUIC,REJECT
  - MATCH,Proxy
```

For hypothetical connections, `linker route explain --host example.com --src-port 50000 --protocol HTTPS --verbose` supplies the source port and sniffed protocol. HTTPS is a TLS matcher, not a port-443 check or decrypted HTTP inspection; Linker does not perform MITM. Without a sniffed protocol, application-protocol rules remain uncertain when the transport could match. `--network tcp/udp` supplies the transport (defaults to TCP, or UDP with `--protocol QUIC`).

The app's Sites page and `linker site route` write ordinary rules: a category is a few `GEOSITE` lines (Telegram adds its `IP-CIDR` ranges), a site is a `DOMAIN-SUFFIX` rule, a subscribed list is a `RULE-SET` rule. Editing those lines by hand works; the page then shows the category as custom.

### Editing rules

The app's Rules page lists rules in match order, each with where it came from (Devices, Apps, Sites, a category, a rule list). Add or edit a rule with a form (type, value, policy, `no-resolve`, and nested `AND`/`OR`/`NOT` conditions) or as text; Linker checks it as you type and saves only a valid rule. Drag to reorder. The test bar shows which rule a website, IP, app or port would hit, and the route it takes, and highlights that rule.

Device rules (`SRC-MAC` or an exact-host `SRC-IP-CIDR`, set on the Devices page) always come first: other rules are added, moved and edited below them, by the app, the CLI and the API alike. The final `MATCH` rule stays last; only its policy changes.

From the CLI: `linker rule types` (types, policies, rule sets), `linker rule check --rule ...` (validate without saving), `linker rule set --index N --rule ...` (edit in place), `linker rule add`, `rule move`, `rule remove`.

### When a line is gone

Providers drop and rename lines. When a subscription update (or a refresh, or a start) leaves a rule naming a line that no subscription has any more, Linker does not refuse the profile:

- The rule stays in the profile as written, and uses the line again by itself once it is back.
- Meanwhile its traffic goes to the main group (usually `Proxy`). When the main group has no line left (only `DIRECT`, or nothing), the traffic is rejected. It is never sent out directly because a line disappeared.
- It is shown: the update result, `linker status`, `linker profile check` and the core's start name the rule and the missing line, and the Rules, Apps, Sites and Devices pages mark the entry "Line gone, using Proxy". `linker route explain` says so in its note.

The other places that name a line behave the same way:

- The `global` policy and a listener's `policy` also use the main group, or `REJECT`.
- A rule in a `sub_rules` table also uses the main group, or `REJECT`.
- A group leaves the member out; a group left with no member rejects (it does not fall back to `DIRECT`).
- A node whose `via` hop is gone does not connect until the hop is back: without it, the node would see this computer's own address.
- A network policy's `select` pick is skipped: the group keeps its own choice.
- Temporary rules and modules that name a gone line are left out, as before, so their traffic follows your rules.

Writing still catches typos. A rule added or edited, a group, an override or a whole profile (`linker profile set`) that brings in a name that does not exist is refused as before. `profile set` and `profile check --file` accept a reference to a gone line only where the saved profile already has that same reference, so a profile fetched and put back unchanged still saves.

Clash `load-balance` groups import as `load-balance` with their strategy (Clash's default, `consistent-hashing`, when none is set; `sticky-sessions` becomes `consistent-hashing` with a warning). A proxy's `dialer-proxy` imports into `via`. A `relay` group (the connection goes through its proxies in order, the first one first) imports as a chain: `relay [A, B, C]` becomes `via` C → B and B → A, and the group a `select` group of C alone, so rules naming it still work. C then connects this way wherever it is used, which the import notes. A relay that cannot be a chain imports as a `select` group of its members, with a warning saying why: a member that is a group, `DIRECT` or `REJECT`, a proxy-provider (`use`), fewer than two proxies, a proxy listed twice, or a member that already connects through something (its `dialer-proxy`, or another relay).

Clash names are accepted when importing (`REJECT-DROP`, `REJECT-TINYGIF` become `REJECT`). Unsupported Clash rule types such as `SCRIPT` are reported and dropped; `IP-ASN`, source ports, supported protocols and logical conditions are retained. `USER-AGENT` is reported with an explanation and alternatives. HTTP `rule-providers` are imported as `format: list` rule sets (`mrs` ones are reported and dropped).

## Listeners and sub-rules

On a computer, Linker greets the core on `listen` every 30 seconds, as a SOCKS client would. A core can keep running yet stop taking connections, for example when it runs out of file descriptors or a listener hangs. If the core does not answer within 5 seconds three times in a row, Linker restarts it on the same profile, which ends open connections. It does this at most three times an hour. The event log (`linker event list`) records each restart, and records when Linker stops restarting. The phone apps have no proxy port, and their system restarts a VPN that stops.

A listener is an extra local proxy port with routing of its own, next to `listen`. Its connections
use a sub-rule table (`rules`), go to one policy (`policy`), or, with neither, follow the main rules:

```yaml
listeners:
  - {name: work, type: mixed, listen: 127.0.0.1:7920, rules: work}        # the work table first
  - {name: game, type: socks, listen: 0.0.0.0:7921, policy: Auto,          # everything via Auto
     users: [{username: me, password: secret}]}
  - {name: plain, type: http, listen: 127.0.0.1:7922}                      # the main rules
  - {name: downloads, type: mixed, listen: 127.0.0.1:7923, limit: {down: 20, up: 5}}  # at most 20/5 Mbit/s
sub_rules:
  work:
    - DOMAIN-SUFFIX,corp.example.com,DIRECT
    - SUB-RULE,(NETWORK,udp),work-udp
    - GEOIP,cn,DIRECT
    # no MATCH: whatever this table does not match falls back to the main rules
  work-udp:
    - DST-PORT,443,REJECT
    - MATCH,DIRECT
rules:
  - SUB-RULE,(DOMAIN-SUFFIX,example.io),work   # main-port traffic to example.io uses the work table
  - IN-NAME,plain,Proxy
  - MATCH,Proxy
```

- `name`: letters, digits, `-` or `_`, unique. `IN-NAME` rules use it; the core knows the port as
  `listener:<name>`.
- `type`: `mixed` (HTTP and SOCKS5 on one port), `socks` or `http`.
- `listen`: `address:port`, used as written. `127.0.0.1` keeps the port to this computer; `0.0.0.0`
  (or `::`) opens it to other devices: `allow_lan` does not apply to listeners. A listener open to
  other devices without `users` is allowed, with a warning (the build's, `linker listener add`'s and
  the app's): anyone who can reach the port can use your lines. Its port cannot be one of `listen`,
  `socks_listen`, `http_listen`, `browser_listen`, the router mode's DNS
  port, or another listener's.
- `users`: usernames and passwords the port asks for. Passwords are secrets: the API, `linker
  listener list` and `linker profile get` show `***` unless asked for secrets, and a profile saved
  with `***` keeps the saved password.
- `rules` or `policy`, not both. `rules` names a table of `sub_rules`; `policy` a node, group,
  `DIRECT` or `REJECT`.
- `limit`: a speed cap in Mbit/s, `down` toward the port's clients and `up` from them, each
  optional (0.1 to 100000; left out or 0: no cap that way). See [Speed limits](#speed-limits).

### Speed limits

A listener's `limit` caps all of its connections together, TCP and UDP, not each connection: with
`limit: {down: 20}`, ten downloads through the port share 20 Mbit/s, and a download through another
port or the main port is not slowed by them. So with one line, a downloader on its own port leaves
room for everything else.

What it is not:

- A cap, not priorities: bandwidth a capped port leaves unused is not lent to it, and an uncapped
  port gets no guaranteed share.
- Only listeners: the main port (`listen`, `socks_listen`, `http_listen`) and traffic taken by
  enhanced mode are never capped.
- Measured at this computer, before the line: a line's own overhead (encryption, framing) is not
  counted, so the line carries slightly more than the cap.
- Smooth on average, over about a tenth of a second: a short burst can pass ahead of the cap. UDP
  waits at most 200 ms for its turn; packets beyond that are dropped rather than delayed further,
  so games and calls on a capped port see loss instead of a growing delay.
- Capped connections take a plain copy path (connections of ports without a cap keep the fast
  kernel paths); a capped port is capped anyway.

Changing a cap applies to the port's open connections at once, without cutting them. Adding a cap
to a port that had none applies to its new connections; open ones keep going uncapped until they
end. In enhanced mode, where the Linker Helper runs the core, a change of caps restarts the core
when the configuration uses local rule files (the Helper copies them afresh on every start), which
cuts open connections as any other change does.

A Linker Helper older than this feature cannot apply caps: Linker then starts without them and
warns ("speed limit not applied: the Linker Helper is older than this Linker") until the Helper is
updated (Update now on Home, or `linker helper update`).

`linker listener add --name downloads --listen 127.0.0.1:7923 --limit-down 20 --limit-up 5` sets a
cap (Mbit/s; `0` for no cap that way); without `--limit-down` and `--limit-up` the saved cap stays.

`sub_rules` are named rule tables in the syntax of `rules`: any rule type, `RULE-SET`, `AND`/`OR`/`NOT`,
and `SUB-RULE` into another table (no loops, at most 8 tables deep). `MATCH` may only be last. A
table without `MATCH` **falls back to the main rules**: for a listener, its connections that no rule
of the table matches go through the main rules from the top; for `SUB-RULE`, to the main rule after
the `SUB-RULE`. Table names cannot be a node's or a group's.

Order: the listeners' own routing comes first, ahead of every rule, temporary rules and modules
included (those only change the main rules, so a dedicated port is not changed by them). Listeners
apply in rule mode only: in global and direct mode every connection follows the mode, as in Clash
Meta. On phones (iOS, Android) listeners are not opened, with a warning; `IN-NAME` and `IN-PORT`
never match there.

`linker route explain --host H --listener work` (or `--in-port 7920`) says which table and rule
decided (`sub_rule`, `sub_index`), or that the table matched nothing and the request **fell back to
the main rules** (`fell_back`, and a `note` saying so). Without `--listener` or `--in-port`, explain
assumes the main port. The Requests page names a sub-rule table's rules as `sub_rules:<table>`.

`linker listener list`, `linker listener add --name work --listen 127.0.0.1:7920 --rules work
--dry-run` (replaces a listener with the same name), `linker listener remove --name work` (refused
while `IN-NAME` rules name it); MCP `list_listeners`, `set_listener`, `remove_listener`. Edit
`sub_rules` with `linker subrule list`, `linker subrule set --name work --rule ... --rule MATCH,Proxy
--dry-run` (or `--file`, one rule per line) and `linker subrule remove --name work` (refused while a
listener or a `SUB-RULE` uses it); MCP `list_sub_rules`, `set_sub_rules`, `remove_sub_rules`. In the
app: Settings › Advanced › Listeners, and the sub-rule tables on the Rules page.

Clash Meta (mihomo) `listeners` of type `mixed`, `socks` and `http` import with their port, `listen`
(default `0.0.0.0`, as in Clash Meta), `users`, `rule` (a sub-rule) and `proxy`; `sub-rules` import
as `sub_rules`. Other listener types (`tun`, `redir`, `tproxy`, `tunnel`, `shadowsocks`, `vmess`,
`tuic`, ...) and listeners on Linker's own ports are dropped and listed in the result's `dropped`;
enhanced mode takes the place of `tun`, `redir` and `tproxy`. A whole-config import keeps this
computer's listeners unless asked for the config's (see [Settings kept on import](#settings-kept-on-import)).

## Groups

The main group is the first `select` group that is not an app's own (`App: …`): Home picks a line in it, and global mode uses it when the profile sets no `global` (with no such group, the first group, then the first line, then `DIRECT`). Up to v0.7.9, global mode used the first group even when that was an automatic one listed before the main group.

Groups can be edited one at a time without touching the YAML: in the app, **New group** on the
Policy groups page and the **Edit** and **Delete** buttons on each group your profile defines (name,
type, members picked from your lines, groups and subscriptions, a name filter for subscriptions, and
the test URL and interval for automatic groups); from the CLI, `linker group set`, `linker group
rename --name Old --to New` and `linker group remove`. Renaming a group carries everything that names
it along: other groups, rules, listeners, chains, network policies, overrides and its saved choice.
A group still used by rules, other groups, chains, the global policy, network policies or overrides
is not deleted: Linker names what uses it, so you can change those first. Groups that overrides add and per-app
groups are not editable there.

The first `select` group (per-app groups aside) is the main group: the Home and Lines pages and the menu
choose a line in it. Give it an automatic type in the app or with `linker group set` and Linker keeps it a
`select` group, adds an automatic group of that type with its lines (without DIRECT, which often wins a
speed test and would send everything out directly) and chooses that. A profile without a `select` group has
no lines to choose on the Lines page; **Show my lines** there, or `linker group add-auto`, turns the
automatic group that `MATCH` goes to into such a main group.

- `select`: you or an agent pick the member (`linker group select`); the choice survives reloads and restarts.
- `url-test`: picks the fastest member automatically (`interval`, `tolerance` in ms, `url`). It keeps its member unless another is more than `tolerance` faster (50 ms when not set), at its own checks and after a speed test you run. While no member passes its test, a connection through the group has every member tested again, at most every 30 seconds, instead of waiting for the next `interval`. When every member fails the group's own `url`, they are tested against the profile's `test_url`; if one passes, the group tests with that URL from then on, until every member fails it or the core starts again. `linker profile compile` shows it as `fallback_url`, which only Linker's embedded core takes; an older Linker Helper runs the group without it.
- `fallback`: uses the first member, in order, that works. A member is down when its health check fails (every `interval`, default 3m, against `url` or `test_url`, each check limited to `timeout` milliseconds, default 5000) or after 3 connections through it fail in a row; traffic then moves to the next member at once, and back to an earlier one as soon as its check passes again. Open connections stay where they are. When every member is down, the group keeps trying the one that went down first rather than refusing traffic. Checks pause while the group is unused (30 minutes, or the interval if longer) and run again on the next connection. The Policy groups page marks a group that is not on its first member ("On backup") and says why; `linker event list` records each switch. Clash and Surge `fallback` groups import as this type, with their `timeout` (Surge's in seconds). It is a Linker extension to sing-box (`linker-fallback`): with an older Linker Helper it runs as `url-test` until the Helper is updated.
- `smart`: uses the member that has worked best lately, per destination (see **Auto** below). Every real connection through the group counts (did it open, how long it took), and so does a health check of every member (every `interval`, default 3m, against `url` or `test_url`, each limited to `timeout` milliseconds, default 5000). The last 50 results per member are kept, in memory; a result counts half as much after 10 minutes. A member's success rate is S = (weighted successes + 1) / (weighted results + 1), its latency L the weighted average time of its successes, and its score 100 × S² × 500 / (500 + L), from 0 to 100: reliability counts more than speed. The group moves at once when its member is down (3 connections in a row failed, or its latest check failed); otherwise it moves only to a member scoring at least 15% and 5 points more, and not within 5 minutes of its last move, so two similar members do not take turns. A speed test you run (the Lines page, the phone apps, `linker test`, `POST /v1/test`) counts as a health check of each member it measured, and when it measured the group's member and at least one other, the group moves to the fastest of them right away, whatever the 5 minutes and the 15%: what the results show fastest is what the group uses (a tie keeps the member). The switch reads "B was fastest in a speed test (B 80 ms, A 300 ms)". Its own checks and real connections go on as before, so it may move again later. When every member is down it stays where it is, and tests again as a `url-test` group does: at most every 30 seconds while in use, and against `test_url` when every member fails its own `url`. Open connections stay where they are. `linker group list`, `GET /v1/groups` and the Policy groups page show each member's score and the latest switch with its reason. For each member they show why it is down first; otherwise its success rate as it is (the share of recent results that worked, not the smoothed S) and the average time of the results that worked. With too few recent results (less than about 3) they say "just started" instead of a percentage, and a member that nothing has got through lately has no average time; `linker event list` records each switch (`group.failover` when the member was down, else `group.smart`). Clash (mihomo's Smart variant) and Surge `smart` groups import as this type with their `url`, `interval` and `timeout`; their other options (`policy-priority`, `uselightgbm` and the like) are reported and left out. It is a Linker extension to sing-box (`linker-smart`): with an older Linker Helper it runs as `url-test` until the Helper is updated.
- `load-balance`: spreads connections over the members that pass their latency test (all of them until the first test, or when none passes). `strategy: round-robin` (the default) sends each new connection to the next member; `strategy: consistent-hashing` keeps each site on one member, by registrable domain (`www.example.co.uk` and `api.example.co.uk` share one) or IP, and moves a site only when its member goes down. `url` and `interval` tune the test as for `url-test`. Existing connections stay on their member.

```yaml
groups:
  - {name: Spread, type: load-balance, proxies: [HK 01, HK 02, JP 01]}
  - {name: Same site, type: load-balance, strategy: consistent-hashing, use: [airport], filter: "HK", interval: 5m}
```

sing-box has no load balancer of its own, so Linker adds one to its embedded core: `linker profile compile` shows these groups as type `linker-load-balance`, which stock sing-box cannot load. If enhanced mode runs the core in a Linker Helper of another version, the group runs as `url-test` until the Helper is updated (a warning says so). Linker's own tests and statistics see the load balancer. One limit: the connection list (the Requests page, `linker` connection views and the core's API) shows the load-balance group as the end of each connection's route, not the member that connection actually used.

Groups cannot contain themselves, directly or through other groups or proxy chains.

### Current subscription

`lines_from` makes the main group (the first `select` group, `Proxy`) and the automatic (`url-test`) groups in it take lines from one source only: `subscription:<name>`, or `profile` for the lines added by hand. Without it every line is used. Lines listed in the main group by name are limited too; the other groups in it (a region group you made), `DIRECT`, `REJECT`, all other groups, rules and modules are not. An automatic group left without lines rejects traffic rather than sending it out directly.

```yaml
lines_from: subscription:airport
```

Switch it on the Lines page (Subscription), in the menu bar or tray menu, or with `linker sub use --name airport` (`manual` for the lines added by hand, `all` for every line). When the main group's line is not one of the source's, it moves to the source's fastest line (the first when none was tested). Removing that subscription goes back to every line; importing a Clash or Surge configuration keeps the current choice. It is part of the profile, so backups carry it.

### Rules and groups from a subscription

Some providers serve a whole Clash or mihomo configuration: lines, and also policy groups, rules and rule lists. By default Linker takes only the lines. With `rules_and_groups` on, it also uses the rest, and each update brings the provider's changes:

```yaml
subscriptions:
  - {name: airport, url: "https://…", rules_and_groups: true}
```

Turn it on in the subscription's settings in the app (**Also use its rules and policy groups**), or with `linker sub add --rules-and-groups` or `linker sub set --name airport --rules-and-groups`. `--no-rules-and-groups` turns it off. It is off by default. Importing a Clash configuration file once (**Import a Clash config file**) is unchanged.

- **Where it goes.** The provider's rules, groups and rule lists are not written into your profile. They are kept with the subscription's cached lines and laid over the profile like a module. The Modules page lists them as one entry, "Rules and policy groups from subscription airport". You can switch it off or move it among your modules, which apply before your own rules. It is not edited or removed there: it goes when the subscription stops bringing them. The provider's `MATCH` is not taken, so your final rule stays.
- **Groups.** The provider's groups appear on the Policy groups page marked "from airport", with members renamed as your renames, filters and flags make them. Lines your filters leave out are left out of the groups, and a group left without lines is skipped. What you choose in a group is kept across updates by name. `relay` groups and members from the config's own `proxy-providers` (`use`) are skipped. Other unknown types work as `select`.
- **Your edits win.** Editing one of these groups saves your own copy in the profile. Updates no longer change it ("detached from airport"). **Re-attach**, or removing your copy, goes back to the subscription's group. Removing one of the subscription's groups leaves it out from then on (`skip_groups`). Bring removed groups back in the subscription's settings or with `linker sub set --restore-groups`.
- **Names.** A group with the name of one of yours, or of a line, is skipped: yours is used, and its rules go to it, and so do the subscription's groups that list it. When two subscriptions both have a group with the same name, the one added later gets its subscription's name after its own, `Auto (airport)`, and its rules and members follow. Switching the other subscription's rules and groups off, or moving modules, does not change that name, so choices, rules, edits and removals made under it stay, and a rule naming `Auto` never moves to another subscription's group.
- **Group settings** are kept within reason: a test interval of at least a minute, a tolerance of at most 65535 ms, a timeout of at most a minute.
- **When the core refuses them.** The provider's config is checked like your profile. If the core still refuses what it brings, that subscription's rules and groups are left out, the rest of Linker keeps working, and the module says why; the next update or change tries them again.
- **Rule lists.** The config's `rule-providers` that its taken rules use, with a public http(s) `url`, are downloaded like your other rule lists: same size limit, updated at most hourly, at most 64 per subscription. Lists in mrs format, without an address, or at an address on this computer or its networks are skipped, and so are the rules that use them. They are downloaded directly, and only from public addresses: a name that resolves to this computer or its networks, or a redirect to one, fails the download (the list's rules match nothing until it works). In enhanced mode, where names resolve to Linker's own placeholder addresses, Linker asks its direct DNS server for the real address and checks that. Only when it cannot (with a Linker Helper too old to answer) does the download go through Linker's proxy. Your own rule lists may be on your network. A list of yours, or of a subscription earlier in the module list, with the same name and address is shared. With another address, the subscription's is skipped.
- **What is skipped, and why**, is listed on the module's entry, as for modules: `linker module list`, or `GET /v1/modules`.

## Overrides

`overrides` keeps your own changes apart from what subscriptions and imported configurations bring, so they survive subscription updates and a Clash or Surge import (design: [design-subscription-overrides.md](design-subscription-overrides.md)). Each override has a `name`, a `scope` (`all`, or `subscription:<name>`), `enabled` (on unless `false`) and any of:

```yaml
overrides:
  - name: Airport fixes
    scope: subscription:airport
    nodes:
      remove: ["^Expire", "Traffic"]          # regular expressions on the final names
      patch:
        - {match: "HK|JP", set: {tls.sni: cdn.example.com}}
        - {match: "^US", via: Home relay}     # chain, as via: does
      add:                                    # count as this subscription's lines
        - uri: "trojan://...#Airport backup"
      via: {Airport backup: Home relay}       # chains for the nodes added here
    groups:
      prepend: [{name: Games, type: url-test, use: [airport], filter: JP}]
      append:  [{name: Streaming, type: select, proxies: [US 01, US 02]}]
      delete:  [Old region]
      members: {Proxy: {prepend: [Streaming], delete: [DIRECT]}}
    rules:
      prepend: ["DOMAIN-SUFFIX,corp.example,DIRECT"]
      append:  ["GEOIP,JP,Games"]
      delete:  ["GEOSITE,category-ads-all,REJECT"]
```

- **Nodes**: in scope are the subscription's nodes after its `filter`, `exclude`, `rename` and `flag` (with `scope: all`, every subscription's and your own). `remove`, then `patch`, then `add`. A patch may set only non-secret tuning fields: `tls.sni`, `tls.insecure`, `tls.alpn`, `tls.fingerprint`, `transport.host`, `transport.path`, `transport.headers`, `security` (VMess: `auto`, `aes-128-gcm`, `chacha20-poly1305`, `aes-128-cfb`, `none` or `zero`), `up_mbps`, `down_mbps`, `ports`, `hop_interval` (Hysteria), `congestion`, `udp_relay_mode`, `zero_rtt`, `heartbeat` (TUIC) and AnyTLS's idle-session settings; a field a node's protocol does not use is skipped for that node. Passwords, keys, the server and the protocol cannot be changed. `tls.insecure: true` turns off certificate checks and is always reported. So is a patch `via` on a SOCKS node, or an HTTP node without TLS, that has a username or password (`override.via_plaintext`): its credentials then go through that node unencrypted. Added nodes never take a subscription node's name: when a subscription starts shipping a node by that name, the added one is left out with a warning, and the profile keeps working. Those added for a subscription count as its lines (groups that `use` it, `lines_from`). Patches never see the nodes an override adds; chain those with the override's own `nodes.via` (added node name → node or group).
- **Groups**: `delete`, then `members`, then `prepend` (before your groups) and `append` (after them). Overrides cannot take over the main group (the first `select` group): a prepended group may not be a `select` group, and the main group cannot be deleted (or so replaced); its members can be changed. An added group may not reuse a name.
- **Rules**: `prepend` goes after device, temporary and module rules and before your own; `delete` removes your rules (whole lines, compared after normalising case and spaces); `append` goes before the final `MATCH`, which overrides cannot change.
- In order: the first override in the list applies first. An override for a subscription that does not exist waits until it does. Operations that match nothing are kept (a later update or import may bring what they name) and reported. `linker profile check` lists these warnings, and `linker route explain` reports a rule an override added as layer `override:<name>`.
- Limits: 50 overrides, 1000 operations in one override, 512 bytes per regular expression.

In the app: **Subscriptions** shows a **My changes** button on each subscription and **My changes to all subscriptions** above them; once a scope has overrides, the button says how many (and how many are off) and marks warnings. It opens that scope's list: switch each on or off, move it up or down, edit or remove it (removing shows what changes first), or import a Clash Verge Rev file. The editor has Rules (before your rules, after them, rules of yours to remove, with the Rules page's rule input), Nodes (patterns to remove with how many nodes they match now, field changes and chains, share links to add with their own chain), Groups (members, added groups, groups to remove) and Advanced, the whole override as YAML. Save always comes after a preview of the diff, with certificate checks turned off shown as a security change; the toast after saving has an Undo that restores the recovery point the save kept, named by its time.

Overrides also show where their changes land. **Lines** and **Policy groups** tag a node an override added ("Added by override X") or changed ("Changed by override X"; hover for the fields it changed, never their values); the tag opens that override. **Rules** lists the rules overrides add in the place they apply, read only and tagged "From override X", with an Edit link to the override, and shows your rules an override deletes struck through ("Removed by override X"). **Requests** tags a connection whose rule came from an override ("Override X"), as it does for modules and temporary rules; the API gives the same as `added_by` / `changed_by` (`GET /v1/nodes`), `overrides` / `removed_by` (`GET /v1/rules`) and `layer` (`GET /v1/requests`).

From the CLI: `linker override list`, `linker override set --file o.yaml --dry-run` (or `--name Mine --rule-prepend "PROCESS-NAME,Zoom,DIRECT"`), `override enable` / `disable` / `move` / `remove`; MCP: `list_overrides`, `preview_override`, `set_override`, `enable_override`, `move_override`, `remove_override`. Every change shows what it does first (`--dry-run`): nodes added, removed and changed field by field, groups, rules, and nodes whose certificate checks it turns off. Each saves a recovery point.

Like nodes, a node added by an override has its secrets hidden in the profile shown without secrets, and so are `transport.headers` values in patches (they may carry a token). A hidden value (`***`) saved back keeps the saved secret only while the node still goes to the same server: changing its protocol, server, port, SNI or transport host, sending it via another node or group, or turning off its certificate checks needs the secret again. The `transport.headers` values of a patch go only to the servers of the nodes it matched when they were last given (`servers`, which Linker writes): a node that matches later on another server, from an import or a subscription update, does not get them and is reported (`override.header_skipped`). Give the values again to include it.

Profiles from now on keep top-level keys a Linker version does not know, so an older Linker that saves the profile no longer drops `overrides`; an older one still ignores them when routing.

### Importing Clash Verge Rev overrides

`linker override import-cvr --file Rules.yaml --dry-run` (MCP `import_cvr_override`, API `POST /v1/overrides/import-cvr`) turns one Clash Verge Rev override file into one override, named after the file (cut to 64 bytes) unless `--name` is given; an override with that name is replaced in place:

- **Sequence files** (`prepend`, `append`, `delete`) for rules, proxies or proxy groups; `--kind rules|proxies|groups` when the file alone does not tell (a file that only deletes names). Rules are parsed as Linker rules (Clash syntax); `MATCH`, unsupported rules and rules naming a policy or rule list this profile does not have are skipped. Proxies go through the Clash proxy importer and join the main group, as CVR adds them to the first `select` group; `dialer-proxy` becomes a chain (`nodes.via`); one naming `DIRECT`, `REJECT` or something this profile does not have is dropped and reported. A proxy or group with the name of one the profile already has is skipped (an earlier import of the same file does not count). A deleted proxy becomes `nodes.remove` of exactly that name. Groups keep their Clash type; a prepended `select` group is added after your groups instead, so the main group stays, and the main group is never deleted. `skip-cert-verify` becomes `tls.insecure` and is shown as a security change.
- **Merge files**: the older `prepend-rules`, `append-rules`, `prepend-proxies`, `append-proxies`, `prepend-proxy-groups` and `append-proxy-groups` keys, as above, and the `rule-providers` the added rules use (added as rule lists). `global-ua` becomes the User-Agent of the subscriptions in the override's scope that have none of their own (the preview names them; it stays on the subscriptions if the override is removed). Everything else is skipped with the reason: `dns`, `hosts`, ports, `mode`, `tun` and the like are this computer's settings, and whole `rules`, `proxies` or `proxy-groups` lists make a full configuration (use `linker profile import-clash`).
- **Scripts** are not imported: Linker does not run scripts.

The preview lists the diff, the rule lists it adds and every skipped part with the reason; it never shows passwords. Files are at most 1 MB.

## Proxy chains

`via` makes a node connect through another node or group (Surge `underlying-proxy`, Clash `dialer-proxy`): Linker connects to the `via` policy, and through it to the node's server. It is set by node name, so it works for subscription nodes too and survives subscription updates; an entry for a node that is gone (for example, dropped from a subscription) is kept and does nothing until the node comes back.

```yaml
via:
  US Home: HK 01           # US Home's server is reached through HK 01
  "airport/JP 01": Spread  # or through a group
```

The value must be a node or group, not `DIRECT` or `REJECT` (remove the entry to connect directly). Loops are refused, including ones through groups: `A` via `G` where `G` contains `A`. Set it on the Policies page (the "Via" menu next to each node, which offers only choices without loops) or with `linker node via --name "US Home" --via "HK 01"` (empty `--via` removes it).

### Chained lines

A chained line is a line made of two: traffic goes to the **entry** first and leaves the internet through the **exit**, so the exit's server sees the entry's address, not yours (a home line reached through a fast relay, say). Unlike `via`, the exit itself is left as it is: the chain is a new line beside it, which groups, rules, Home and selections use like any other line. A chain added on the Policies page or with `linker chain add` joins the main group (the first select group: what Home and the Lines page offer), so it can be chosen at once; it does not when its entry is that group or leads to it, as that would be a loop. Add it to other groups like any line (Edit group, or `linker group set`).

```yaml
chains:
  - {entry: HK 01, exit: US Home}                 # a line named "HK 01 → US Home"
  - {name: US via Relay, entry: Relay, exit: US Home}   # entry: a line, a group or another chain
groups:
  - {name: Proxy, type: select, proxies: ["HK 01 → US Home", US via Relay, HK 01]}
```

- `entry` is a line, a group or another chain (not DIRECT or REJECT); `exit` is a line (not a group, a chain, DIRECT or REJECT), and not the entry. A WireGuard line cannot be the exit: the copy would be a second peer with the same key, and the two would take the server's address from each other (it can be the entry, or use `via`). Such a chain is refused when written; when a subscription turns its exit into a WireGuard line, the chain is unavailable (the Policies page says why) and the profile still loads. Without `name` the line is named `<entry> → <exit>`, and that name follows the hops when they are renamed.
- Linker builds it as a copy of the exit that connects through the entry (the exit's own `via`, if any, does not apply to the copy). Loops are refused, also through groups: a chain whose entry is a group that lists the chain. A loop through a line that is gone now is refused when written, since it would be back with the line; one that is already in the profile still loads, with a warning.
- A chain cannot be given, or renamed to, the name of a line or group there is now. A subscription line that later comes with a chain's name is shown as `<subscription>/<name>`, as with any collision, and an override's added node with it is left out with a warning: the chain keeps its name. A name already used by a line, group or another chain is refused, and so is an entry or exit that does not exist when you add or change a chain.
- When a subscription drops a line a chain uses, the profile still loads: the chain is **unavailable** (`linker chain list` and the Policies page say which member is gone), and what names it treats it as a gone line (a group leaves it out; a rule uses the main group meanwhile). It works again once the line is back. A chain that enters through an unavailable chain is unavailable too.
- Renaming a line or group a chain uses (by hand, or by a subscription's `rename`) moves the chain with it; a line or group a chain uses cannot be removed until the chain is changed. Removing a chain takes it out of the groups that list it; it is refused while rules (sub-rule tables too), listeners, the global policy, `via` or other chains still name it. An unavailable chain can still be renamed or changed. `linker node list --source chain` lists only chains.
- Groups that gather lines (`include_all`, `country`) leave chains out: a chain is not another server. For the same reason a chain is not shared, exported or counted as a duplicate line.
- Set them on the Policies page (the **Chained lines** card: New chain, edit, remove) or with `linker chain add --entry HK --exit "US Home" [--name N]`, `linker chain set --name N --entry JP` (`--rename` renames, `-` goes back to `<entry> → <exit>`), `linker chain remove --name N` and `linker chain list`, all with `--dry-run`. Agents use `list_chains`, `set_chain` and `remove_chain`. The phone apps show chains made on a computer as lines, labelled Chain.

`use` pulls in every node of the listed subscriptions; `filter` keeps only names matching a regular expression.

A subscription's `filter` and `exclude` match the provider's names; then `rename` and `flag` give the names Linker uses everywhere (groups, rules, the app). The flag is the country the node was measured to exit in (`linker node locate`), else guessed from its name. `linker sub preview` (or the Subscriptions page) shows the result before you save; `linker sub set` saves it and moves references to renamed nodes (group members, rule policies, chains in `via` on either side, nicknames, network policies, the lines you picked) to the new names. An edit that drops a node a rule still names is refused, with the reason. `linker sub set NAME --new-name NEW` (or the Name field in the edit dialog) renames the subscription itself: the groups that `use` it, the lines setting and overrides scoped to it follow in the same change, and `--dry-run` lists them first.

Linker downloads subscriptions with the User-Agent `Linker/<version> clash.meta`, which asks providers for Clash YAML (it carries the most detail). Some providers answer only some clients: give such a subscription its own with `user_agent` (a provider that serves sing-box JSON to the `sing-box` User-Agent can be read that way too) (`linker sub add --user-agent`, `linker sub set --name airport --user-agent "clash-verge/v2.0.0"`, or the User-Agent field of the Add dialog, under More options, which opens by itself when an address answers with no subscription, and of the edit dialog; empty goes back to Linker's). It is sent on every download of that subscription: adding, updates, and checking a backup before restoring it. One line, at most 256 bytes.

Linker downloads a subscription directly first. When that fails and Linker is on, it asks again through the line chosen on Home (the main group's line, the one global mode uses), whatever the rules say: a provider whose address your network blocks is still reached, even when a rule (`MATCH,DIRECT`, a `GEOIP` or domain rule) would send it out directly. The retry goes through a port of its own on this computer (`127.0.0.1`, a port Linker picks when it starts, with a password only Linker knows), so the proxy port and your apps keep the rules. With no line chosen (Home on DIRECT) it goes through the proxy port and the rules, as before. Phones have no retry.

A subscription can instead update through this computer's system proxy, for a provider only another program's proxy reaches (a company proxy, or another proxy app you keep running): `update_via: system_proxy` (`linker sub add --update-via system-proxy`, `linker sub set --name airport --update-via system-proxy`, or Update via in the Add dialog's More options and the edit dialog; `automatic` goes back). Linker reads the system proxy at each update: on macOS the network settings' HTTPS, HTTP and SOCKS proxies, on Windows the Internet Options (WinINet) proxy, on Linux GNOME's or KDE's. An `https://` subscription uses the HTTPS proxy, else the SOCKS one; an `http://` one the HTTP proxy, else SOCKS. It then goes only through that proxy, with no direct attempt and no retry through Linker; a failure says it was through the system proxy. When the system proxy is Linker itself (any of its ports on this computer), none is set, it is only an automatic configuration (PAC) file, or it cannot be read, the subscription updates automatically instead, the event log says why, and `linker sub list` and the edit dialog show it.

Some panels (v2board, xboard and the like) pick the answer by client and send others a web page or a JSON notice. When a subscription without a User-Agent of its own answers Linker's with something that is not a subscription, Linker asks again as other clients do, in this order: `clash-verge/v2.0.0`, `mihomo/1.19`, `ClashMetaForAndroid/2.11`, `v2rayN/7.0`. The first that gets a subscription is kept as that subscription's `user_agent`, so its updates ask the same way, and the event log says which one it was. HTTP and network errors are not retried with another User-Agent. When none gets a subscription, the error says what came back (an HTML page, JSON, nothing, or another content type, with the HTTP status) and never any of its content.

```yaml
subscriptions:
  - name: airport
    url: https://example.com/sub?token=...
    user_agent: clash-verge/v2.0.0
    update_via: system_proxy   # optional; empty: automatically
```

When the provider sends a `subscription-userinfo` header, Linker shows the plan's data used and left and its expiry, and notes in the event log when it is about to expire, has expired, or has used 90% or all of its data. A failed update keeps the cached nodes; automatic retries back off from 5 minutes, doubling, up to the interval. Subscription URLs carry the provider's token: Linker keeps them out of errors, logs and the app, and the API masks them unless asked (`?secrets=true`). A subscription node whose name collides with another node is renamed `<subscription>/<name>`.

`include_all: true` adds every node, from the profile and all subscriptions, so the group keeps up with subscription updates. `country: US` adds every node whose traffic exits in that country, as Linker measures it through the node (`linker node locate`), whatever the node is called; with no such node the group rejects traffic rather than sending it out directly. The Apps page and `linker app route` create these groups for you:

**Auto.** The groups Linker makes for "auto" and for a country (`Auto`, `Auto US`) are `smart` groups over those nodes, so an app or site set to auto stays fast without anyone choosing a line:

- **Per destination.** A smart group scores its members for each destination separately: the site's registrable domain (`www.example.co.uk` and `api.example.co.uk` count as one), or, for a connection with no domain, the IPv4 /24 or IPv6 /48 it goes to. The domain is one the connection already has (the request's, or a sniffed one where sniffing is on); Linker sniffs nothing extra for this. A destination with a few recent results through a member uses its own score; otherwise the member's score over the group counts. A line that is slow or blocked for one site does not count against it for the others. Up to 2,048 destinations are remembered, in memory, and never logged.
- **Sticky.** A new destination starts on the group's member and keeps its member for 5 minutes, then moves only to one that scores clearly better for it (as the group does). Open connections never move. A member whose connection to a destination failed is left at once for that destination, and tried again there after 5 minutes. Failures to three different destinations in a row take a member down for the whole group; however many connections to one site fail, they never do. A UDP flow to a site whose member carries no UDP uses another member for that flow only.
- **Never an untested line.** A smart group starts with no member. It takes the first member that tests good, as soon as that result comes in (it does not wait for the rest of the round), and leaves a member that is down or untested as soon as another tests good. A connection never goes to an untested member while another tested good.
- **Racing.** A new TCP connection dials the best member for its destination; if that has not connected within 1.5 times its usual connect time (at least 50 ms, at most 300 ms; 300 ms when unknown), the next is dialed too, and so on up to four members; when one fails, the next is dialed at once. The first to connect is used; the others are closed when they connect, and count as slower, not as failed. The app sees an error only when all four failed. UDP is not raced.
- **Cold start.** With no member tested yet (just after start), a connection races up to four members the same way: those the last health checks found fastest first, then in order. The first to connect becomes the group's member ("first to connect at start"), and the health checks take over from there.
- **Connections that open but get nothing back.** Many proxy protocols report a connection as open as soon as the proxy server accepts it, before the server has reached the site. So Auto also watches each TCP connection. A connection fails for its site in two cases: the app sent data and the connection closed with nothing back, or a TLS connection (port 443, 8443 or 853, or sniffed as TLS) got no first byte within 3 to 8 seconds of the app's first write. Such a failure counts like a dial error. The line is down for that site, the next connection to it races the other lines, and the site is probed at once. A connection the app closes before sending anything never counts. Plain-text connections never count as failed for being slow: a long poll may wait a long time. One site failing does not take a line down for the others; failures at three different sites do, until a connection through it gets an answer again or a health check succeeds.
- **Per-site probes.** For each site in use (in the last 10 minutes, on a TLS port or port 80, by name or by IP address), Linker now and then measures how long reaching it takes through its member and through one other member at a time: a TLS handshake with the site (the certificate checked when the site has a name) or the first byte of an HTTP HEAD answer (port 80), never app data, the connection closed at once. Other ports are not probed: many proxies send nothing to the site until the app writes, so only real connections tell. A site moves to a member that is clearly faster for it (15% and 5 points, not within 5 minutes of its last move). At most two probes per site every 5 minutes and four at a time, and none while the group is idle. These handshakes reach the site through other lines, so the site sees them from those lines' addresses. The Policy groups page and `linker group list` say how many sites moved in the last hour; never which.
- **Which line is fastest for one site?** `linker group probe --group Auto --dest example.com:443` times a TLS handshake to that site through every line of the group. It prints each line's result next to the line Auto uses for the site now, and why. Nothing is recorded. Add `--dry-run` to see the lines and Auto's pick without connecting. A name under a wildcard DNS service such as `1-2-3-4.sslip.io` counts as its own site, not as part of `sslip.io`.
- **Debug log.** With the log level set to `debug` (in Settings, or `log_level` in `/v1/settings`), the Logs page shows one line for each of these events: a new site and the line it starts on, a race and its winner, each failure counted (dial error, no reply, or first-byte timeout), each probe result, and each site move. These lines name sites (domains or IP prefixes). Like every log line, they stay on this machine; a diagnostics export made while they are in the log includes them. They never contain passwords or tokens. At most 20 lines per group every 10 seconds; after that, one line says how many were skipped.
- **Learning.** About 1 in 20 new connections to a destination tries the runner-up, so the scores stay current. A connection records its download speed from its fastest burst of reads arriving back to back (no pause of 50 ms, lasting at least half a second, 256 KB or more), so a connection the app reads slowly or that sits idle records nothing. A member that downloads faster scores up to a third more, a slower one up to a third less; an old speed fades out.
- **Health checks** in a group of more than 12 members test, each round, every member not tested yet (all of them at first and after a reload), the current member, the 6 best others and 6 more in turn; at most 16 at once.

The Home page and the Apps page show such a group as "Automatic", with the line it uses at the moment. The automatic groups earlier Linkers made are converted when Linker starts: a `url-test` group, or a `select` group with `pick: speed`, named `Auto`, `Auto US` (or `Auto 2`, `Auto US 2`), over every node or that country's nodes, with nothing set by hand (members, `use`, `filter`, `url`, `interval`, `tolerance`, `timeout`). Every other group, an imported one or your own, keeps its type.

`pick: speed` has Linker keep a `select` group on the member that downloads fastest: it tests latency of every member, downloads about 1 MB through the quickest few, and selects the winner, after the core starts or reloads and then hourly (`linker node speed` runs it now). Lowest latency alone often picks a line that answers quickly but loads pages slowly.

```yaml
groups:
  - {name: Auto, type: smart, include_all: true}          # the best node for each site
  - {name: Auto US, type: smart, country: US}             # the same, among nodes that exit in the US
  - {name: Fastest, type: select, pick: speed, proxies: [HK 01, JP 01, US 01]}
  - name: "App: ChatGPT"                                   # made by the Apps page
    type: select
    include_all: true
    proxies: [DIRECT, Proxy, Auto, Auto US]
rules:
  - "PROCESS-NAME,ChatGPT,App: ChatGPT"
  - "PROCESS-NAME,ChatGPT Helper,App: ChatGPT"
```

Each app with its own route gets a select group `App: <name>`; its member is the app's choice (here `Auto US`), so changing the choice later is a switch, not a profile edit.

## Nicknames

`nicknames` maps node names to the names people see in the app. Rules and groups keep using node names, so renaming never changes routing. Set them on the Lines page or with `linker node nickname --name <node> --nickname <text>`.

```yaml
nicknames:
  "台湾HiNet[M][Trojan][测试][倍率:0.5]": 台湾家宽
```

`tun_preserve_tailscale: true` opts in to TUN address exclusions and known-process
bypass while `tun: true`. It defaults to false, applies in Global mode too, and
does not support Tailscale exit-node coexistence. See [network audit](network-audit.md).

On macOS this setting additionally binds explicit UDP/TCP Quad100 DNS servers
(`100.100.100.100`) to a dynamically verified external Tailscale interface,
including in normal proxy mode. Use existing `dns.policy` entries to select the
tailnet domains. An unavailable or ambiguous interface fails the lookup without
a public/default-interface retry. The application and Helper must both support
the transport. Rules already selecting DIRECT also get a narrower bound TCP/UDP
route for tailnet addresses on macOS, in normal and enhanced mode; preceding REJECT/proxy
rules retain their priority. Windows and Linux keep their existing Quad100 DNS
behavior. See [network audit](network-audit.md) for caching
and platform limits. This does not enable an embedded Tailscale client.

## Network policies

`network_policies` switch the mode or lines by the network the computer is on, like Surge's SSID policies: home Wi-Fi direct, the office through one line, everything else as usual. The first policy whose `match` matches applies; any one listed condition is enough.

```yaml
network_policies:
  - name: Home
    match:
      router: ["a4:2b:b0:01:02:03"]   # the router's MAC (recommended)
    mode: direct
  - name: Office
    match:
      cidr: [10.20.0.0/16]            # this computer's address is in this range
    select: {Proxy: hk-03}            # group -> member
    hosts:                            # DNS hosts on this network only
      bi.example.com: [10.20.0.33]
      +.internal.example.com: [10.20.0.33]
```

Conditions:

| Key | Matches | Notes |
|---|---|---|
| `router` | the gateway's MAC address | Works without any permission. `linker netpolicy set --name Home --here --mode direct` fills it in for the network you are on. |
| `gateway` | the gateway's IP address | Many home routers share 192.168.1.1, so prefer `router`. |
| `cidr` | this computer's address on the network | Good for offices with their own address range. |
| `ssid` | the Wi-Fi name, `*` and `?` wildcards | macOS 14 and later hide the Wi-Fi name from programs without Location permission; Windows 11 24H2 does too. A hidden name never matches. |
| `type` | `wifi`, `ethernet` or `other` | |

A policy sets `mode`, `select`, `hosts` or any of them. What it sets is applied on top of your own settings and never saved: leaving the network brings back your own mode and the lines you picked. A choice you make by hand on that network wins until the network changes. Changing lines takes effect at once without restarting connections that do not use the group; changing the mode reloads the core once. With enhanced mode or a VPN on, the network is the one under the tunnel.

`hosts` are [DNS hosts](#dns) for that network only, for split-horizon names: an office service that resolves to its LAN address inside the office and to a public one elsewhere. Names and values are written as in `dns.hosts` (addresses, or one domain as an alias; `*.` and `+.` wildcards). While the policy matches they are laid over `dns.hosts`, a name in both answering with the policy's addresses; when the network changes they go away, and `dns.hosts` itself is never changed. Adding or removing them reloads the core once. `linker dns query --name bi.example.com` says when a policy's entry answered (`network_policy`). On the command line: `linker netpolicy set --name Office --cidr 10.20.0.0/16 --host bi.example.com=10.20.0.33`. `netpolicy set` replaces the whole policy, so give every `--host` (and `--mode`, `--select`) it should keep; leaving them all out removes the policy's hosts.

Linker looks at the network every few seconds, and again right after the computer wakes from sleep; `linker network show` shows what it sees and which policy applies, and the event log (`linker event list`) records each switch.

Open connections end when the computer wakes from sleep, and when it moves to another network (another interface, gateway, router or Wi-Fi network). Their sockets usually belong to the network or the time before, and apps would otherwise wait on them until they time out. The DNS cache is cleared too, and apps reconnect at once. A new local address alone, such as an IPv6 privacy address changing, ends nothing, nor does a router or Wi-Fi name that Linker briefly cannot read (macOS shows Wi-Fi names only with location permission). Connections end at most once every 30 seconds, and not in the first seconds after Linker connects. With enhanced mode on macOS and Linux, the Linker Helper's core closes the connections; its DNS cache keeps its answers until they expire. The event log records each restart.

## Android: per-app VPN

Linker for Android can limit which apps use the VPN at all. Desktop Linker and the iOS app ignore this section.

```yaml
android:
  per_app: include        # off (default): every app; include: only these apps; exclude: every app but these
  apps:
    - org.telegram.messenger
    - com.android.chrome
```

`apps` are package names (`adb shell pm list packages`, or the app's Play Store address `?id=`). An app outside the VPN never reaches Linker, so no rule, mode or line applies to it: it uses the phone's network directly. To send an app through a particular line instead, keep it in the VPN and add a `PROCESS-NAME` rule with its package name. `include` needs at least one app. Apps that are not installed are skipped. Linker itself always stays in its VPN, which it needs to work.

In the app, Settings → Per-app VPN → Choose apps lists the apps with a launcher icon. Turn on **Show system apps** to list every installed app too, such as Google Play services, the download manager and carrier services; they are marked *System* and come after the others, and the search covers them. Apps already on the list always show, checked. The APKs on GitHub can see every installed app (`QUERY_ALL_PACKAGES`). A Google Play build, when there is one, cannot: Play restricts that permission, so there the picker offers only the apps with a launcher icon. You can still name any package in the profile.

## Windows: block apps when Linker is off

Apps listed here get no network unless Linker carries their traffic, also before Linker starts and after it quits or crashes (loopback and the local network stay open). See [app-block.md](app-block.md).

```yaml
app_block:
  - name: Discord
    path: C:\Users\me\AppData\Local\Discord\app-1.0.9\Discord.exe
```

`path` is the executable that was marked; the block covers its install folder (for a version folder such as `app-1.0.9`, the folder above it). Each `name` and `path` appears once. The list alone changes nothing on the computer: the Apps page, `linker app block` or `linker appblock sync` sets Windows' filters to match it, with administrator rights. In Direct mode Linker refuses these apps' connections except to the local network. Other systems keep the list and ignore it.

## LAN devices

The Devices page shares the existing `listen` port with `allow_lan`, and writes
ordinary `SRC-MAC` rules when identity is known, otherwise exact-host
`SRC-IP-CIDR` rules, at the top of the list, before existing
site, app, category and subnet rules. Devices use the proxy port; nothing is captured transparently (for that, run Linker on the router: see below). See [LAN proxy devices](lan-devices.md)
for device setup, QR details and retained traffic semantics.

Saved labels live in `device_names`, keyed by `mac:<canonical MAC>` or
`ip:<normalized address>` when unknown. Whole-configuration imports preserve
this computer's labels. Names do not affect routing or restart the core.
Existing IP rules are converted only by an explicit device binding.

## Router mode (gateway)

On a Linux router (OpenWrt and others), `gateway` makes Linker a transparent proxy for the LAN: devices need no proxy setting, their traffic goes through the router and the rules decide where it goes. It needs Linux and `linker daemon run` as root; elsewhere the daemon refuses it (on a computer, use enhanced mode, `tun`, instead). It cannot be on together with `tun`.

```yaml
gateway:
  enabled: true
  interfaces: [br-lan]               # LAN interfaces to capture (default br-lan, OpenWrt's LAN bridge)
  exclude_mac: ["aa:bb:cc:dd:ee:ff"] # devices that always connect directly
  dns_listen: 127.0.0.1:1053         # where Linker answers DNS for the LAN (default)
```

- **Capture:** the core creates a TUN interface with `auto_route` and `auto_redirect`. `auto_redirect` writes its own nftables table beside the router's firewall (fw4 on OpenWrt) and removes it when the core stops. Only traffic arriving on `interfaces` is captured; the router's own traffic, the core's included, is not.
- **DNS:** point the router's DNS server at `dns_listen` (on OpenWrt: dnsmasq forwarding to `127.0.0.1#1053`). LAN devices' DNS queries to other servers are captured too, and so are those to the router's own address. The router's own programs keep the router's DNS servers and never get fake IPs: where systemd-resolved runs, Linker takes back the DNS settings the core makes there for its interface, moments after each start. Fake IP is on, as in enhanced mode (`fake_ip: false` turns it off). The router's own lookups for Linker use the DNS server the network hands out (DHCP), not the system resolver, which would loop back through dnsmasq.
- **Devices:** connections and request history show each device's LAN address. `exclude_mac` devices match a rule ahead of all others that sends them `DIRECT`; they still pass through the core, so they appear in the request history.
- **Beside another router:** Linker can be a second router on the LAN, with the main router forwarding a port to a LAN server that uses Linker as its gateway. Such a connection reaches the server without passing Linker, and only the replies come through it. Linker leaves TCP connections it did not see open to the kernel, which forwards the replies; the server's own connections are captured as usual. For this Linker writes a small nftables table, `linker-gateway`, when the core starts in router mode, and removes it when the core stops. It uses the system's `nft` command (package `nftables`); without it router mode works, the log has a warning, and connections to such a port are reset. ([#635](https://github.com/chenhg5/linker/issues/635))
  A connection the kernel no longer tracks, for example after `conntrack -F`, also counts as one Linker did not see open: what the device still sends on it goes out directly, whatever the rules say, until the connection ends. New connections follow the rules.

`scripts/gateway-e2e` tests it end to end in network namespaces (`make gateway-e2e`): a LAN device behind a "router" running Linker, TCP, UDP and DNS captured, Fake IP, `exclude_mac`, a port the main router forwards to a LAN server, and a clean stop. Packaging for OpenWrt and a LAN web UI are separate steps; see [OpenWrt research](research-openwrt.md).

## Backup and restore

[Configuration backups](backups.md) preserve this profile, including
`network_policies`, with personal select-group choices in a versioned JSON
file. Exports omit credentials and URLs
unless explicitly included. Restoring keeps current system-proxy and
enhanced-mode activation and excludes update handoff state.

A node restored from a backup without its credentials, with none on this
computer for a node of the same name and destination, carries
`missing_credentials: true` and, in `missing_fields`, the names of the
credential fields left out (`password`, `uuid`, `username`,
`wireguard.private_key`, …). It stays in its groups and rules but connects
nowhere: it is compiled to an outbound that refuses every connection, so no
placeholder ever reaches its server, and node exports leave it out (skip code
`missing-credentials`). Importing its share link again (same name and
destination) with those fields fills it in place and clears the mark; so does
giving every field in `missing_fields` in the profile. The mark is not cleared
merely because the node would work without them: socks, http and hysteria
nodes log in without credentials too, and must not connect unauthenticated
by accident. A single share link (`linker node share`) is refused for a
marked node, as exports leave it out.

An older Linker does not know the mark: it drops `missing_credentials`, and
a marked trojan, shadowsocks or vmess node then fails to load. Give the
credentials before going back to an older version.

```yaml
proxies:
  - {name: Tokyo, type: trojan, server: jp.example.com, port: 443, missing_credentials: true, missing_fields: [password]}
```

### A profile from a newer Linker

Linker keeps the keys it does not know when it saves the profile, at every
level: top-level settings, DNS, nodes and their TLS, subscriptions, groups,
rule sets, listeners, network policies and overrides. So a profile that a newer
Linker wrote keeps that version's settings when an older one saves it, e.g.
two computers sharing one profile, a backup restored into an older version,
or going back a version. The older Linker doesn't use those settings, and
something you edit there through the app (a node, a group) is saved without
them. Linker versions before this change kept only unknown top-level keys.

Input that must be exact still refuses a key Linker doesn't know: an override
(`linker override set --file`, `POST /v1/overrides/set` with `yaml`) and a
Linker module.

## Import Surge configurations

`linker profile import-surge --file profile.conf --dry-run` previews a Surge
configuration; omit `--dry-run` to apply. `--file -` reads stdin. The import
replaces nodes, groups, rule sets, chains and routing rules and adds policy-path
subscriptions. The settings of this computer stay as they are (see [Settings
kept on import](#settings-kept-on-import)). A recovery point is saved through the
normal backup transaction before application.

The import dialog detects full Surge/Clash configurations by content. Preview
shows counts and every skipped entry before replacing routing configuration.
Proxy links and policy lists continue to append nodes.

Supported sections are Proxy, Proxy Group, Rule, Host and General (dns-server,
proxy-test-url).
Modern VMess requires vmess-aead=true. Supported transports include TCP and WS,
with TLS options, and TUIC v5 uses uuid/password; TUIC v4 is reported as
unsupported. Snell maps psk, version (4/5/6), obfs and obfs-host to the shared
node model; Snell v5 uses the core's v4 compatibility mode with a warning.
VLESS TCP policies support TLS and REALITY, including the Vision flow.
Versioned Chromium and Apple client fingerprints map to the core's Chrome
and Safari presets with a warning. REALITY uses the Chrome preset if no
fingerprint is specified. VLESS Encryption and other VLESS transports are
reported as unsupported.
Load-balance maps to the native group type. The include-all-proxies group
option accepts true/false and 1/0. Underlying-proxy on a node maps to via.
HTTP(S) policy-path resources become
ordinary subscriptions with masked URLs and the existing retry/backoff mechanism.
Their bodies may be Surge policy lists or complete Proxy sections; subscription
node chains cannot be retained and are reported. Until the first nodes arrive,
an otherwise empty subscription group rejects traffic. Local policy-path files
are not opened. RULE-SET and DOMAIN-SET HTTP(S) resources become list-format rule
sets, also when nested in logical conditions. A missing FINAL adds MATCH with a
warning; entries after FINAL are skipped.

Host address/alias entries map to dns.hosts; server: entries map to dns.policy.
dns-server maps to dns.direct and proxy-test-url to test_url. These are settings
of this computer: they are offered, not applied (see below). MITM,
Script, Rewrite sections and unmapped parameters are reported with section/line
locations. No diagnostic includes original credential or resource URL values.
Protocol syntax follows the [Surge manual](https://manual.nssurge.com/policies/overview.html)
and [external policy syntax](https://manual.nssurge.com/policy-groups/policy-including.html).

## Settings kept on import

Importing a whole Clash or Surge configuration (including migration) replaces the
routing configuration only: nodes, groups, rules, rule sets and chains. Settings
that belong to this computer are kept: mode, the global policy, listen and
browser listen addresses, listeners, LAN access, enhanced mode (`tun`, `fake_ip`,
`tun_preserve_tailscale`), `test_url`, DNS (remote, direct, hosts and policy),
nicknames, network policies, the current subscription (`lines_from`) and the Android per-app VPN (`android`). Subscriptions are kept too, and so are [overrides](#overrides): they are applied to the imported routing, and the preview lists each with what of it no longer matches (a rule it deletes that the configuration does not have, say). An override that no longer fits at all (a rule naming a group the configuration does not have, a group name it now uses) does not stop the import: it is switched off (`enabled: false`, its operations kept) and the preview says why; fix it and switch it on again.

When the imported configuration sets one of these to something else, the result
lists it under `settings` (`key`, `current`, `imported`, `overridden`), and the
preview shows it with a choice to take the configuration's value. Nothing is taken
unless asked: `linker profile import-clash --file c.yaml --override mode,dns.hosts`,
the `override` field of the API, or the checkbox in the app. Keys that can be taken:

| Key | Clash | Surge |
| --- | --- | --- |
| `mode` | `mode` | |
| `test_url` | | `proxy-test-url` |
| `dns.direct` | | `dns-server` |
| `dns.hosts` | `hosts` | `[Host]` addresses and aliases |
| `dns.policy` | `dns.nameserver-policy` | `[Host]` `server:` entries |
| `dns.proxy_server` | `dns.proxy-server-nameserver` | |
| `listeners` | `listeners` | |

For `dns.hosts` and `dns.policy` the result shows entry counts, for `listeners`
their names and addresses; URLs are shown without user info or query.

Listeners are this computer's: the imported `sub_rules` come with the routing, the
listeners stay. So that they keep working, the import adjusts and says so in the
setting's `notes`: a sub-rule table a kept listener uses that the configuration
lacks is kept from this computer (with the tables it enters); a listener whose
policy was a node or group the configuration does not have uses the main rules;
`IN-NAME` rules for listeners that are not kept are dropped. Taking the
configuration's listeners (`--override listeners`) leaves out those on this
computer's own ports. Listen addresses and LAN access are never taken from
another configuration: its ports are rarely right for this computer.

### Your own rules

The rules you added yourself stay too, above the imported ones, so they still win
(device rules come first, as always). Linker remembers which rules an import
brought (`imported-rules.json` in its data folder, hashes only); every other rule
is yours, marked **Mine** on the Rules page and `own` in `linker rule list`. An
imported rule you edit becomes yours; one you delete comes back with the next
import. The preview lists your rules with **Keep my rules**, ticked: untick it, or
use `--keep-rules no`, to take only the configuration's. The final `MATCH` is
always the configuration's.

What your rules name comes along when the configuration lacks it: a group of yours
(with the members that still exist), a rule list, a sub-rule table. A rule to the
main group follows to the configuration's main group. A rule to a line, group or
listener that is gone cannot be kept, and the preview says so.

The first import after updating from a version that did not remember this cannot
tell your rules from an earlier import's: it lists the rules the configuration does
not have, unticked, for you to choose (`--keep-rules yes`). So does the first
import after restoring a backup file.

Before this, a Clash import reset mode, enhanced mode, the test URL and other
settings to defaults, and dropped the configuration's hosts silently; a Surge
import replaced DNS whenever the configuration had any.

## Migrate from an installed proxy application

Home's first-run guide (where a detected configuration is recommended first), its
welcome screen and Configuration backups provide **Migrate from Surge /
Clash**. Choose a detected configuration, preview supported node/group/rule counts
and skipped entries, then import. The source application files remain unchanged;
Linker saves its own normal recovery point before applying. A source changed after
preview must be previewed again. Identical imports do not consume recovery history.

```sh
linker profile detect
linker profile migrate --from source_ID --dry-run
linker profile migrate --from source_ID --preview PREVIEW_ID
```

`--from` is an ID from detection, not a path. Without `--preview`, CLI migration
validates a fresh preview before applying. The underlying Surge/Clash importer
defines which settings can be carried over; its skipped entries remain visible.
`--override` works as for the importers ([Settings kept on
import](#settings-kept-on-import)).

Known locations include Surge's macOS application-support and iCloud Documents
folders, the shared `~/.config/clash` folder of ClashX / ClashX Pro, and Clash Verge
Rev / Mihomo Party profile indexes. Windows includes Clash Verge Rev under
`%APPDATA%/io.github.clash-verge-rev.clash-verge-rev`. Only confirmed selections are
marked current; other found files remain selectable candidates. Custom portable
locations can be exported and imported through the existing file dialog.

Detection reads at most 256 candidates and rejects files over 8 MiB, special files,
index traversal and symlinks escaping a source root. Undownloaded iCloud files are
listed without reading their contents. Metadata APIs return counts and reasons,
without paths, node records, passwords or subscription addresses.
