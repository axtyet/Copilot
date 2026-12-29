# Connect an agent to Linker

This page is written for AI agents (Claude Code, Codex, ...). A person gives their agent one
prompt, for example:

> Read https://raw.githubusercontent.com/chenhg5/linker/main/docs/agent-setup.md and follow it
> to connect to Linker. When done, run `linker status` and tell me the result.

Agent: follow the steps in order, run each command, and stop to ask the person only where a
step says so. Do not print subscription URLs, node passwords or tokens.

## 1. Find the `linker` CLI

macOS and Linux:

```bash
command -v linker || ls ~/.local/bin/linker /Applications/Linker.app/Contents/Resources/linker 2>/dev/null
```

Windows (PowerShell):

```powershell
Get-Command linker -ErrorAction SilentlyContinue; Test-Path "$HOME\.local\bin\linker.exe"
```

- Found in `~/.local/bin` or inside `/Applications/Linker.app`: use that path. The Linker app
  on macOS links its CLI into `~/.local/bin` each time it starts; if `~/.local/bin` is not on
  `PATH`, call it by full path or add it to `PATH` for this session.
- Not found, macOS, and `/Applications/Linker.app` exists: ask the person to open the Linker
  app once (it installs the CLI), then check again.
- Not found otherwise (Windows, where the app does not include the CLI; Linux; a Mac without
  the app): download the CLI from the latest GitHub release and check it against the release's
  `SHA256SUMS`. No Go or build is needed. The CLI talks to the Linker app already running on
  this computer.

  macOS and Linux:

  ```bash
  v=$(curl -fsSL https://api.github.com/repos/chenhg5/linker/releases/latest | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')
  os=$(uname -s | tr 'A-Z' 'a-z'); arch=$(uname -m)
  case $arch in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; esac
  f=linker_${v}_${os}_${arch}.tar.gz; u=https://github.com/chenhg5/linker/releases/download/$v
  cd "$(mktemp -d)" && curl -fsSLO "$u/$f" && curl -fsSLO "$u/SHA256SUMS"
  grep "  $f\$" SHA256SUMS | { command -v sha256sum >/dev/null && sha256sum -c - || shasum -a 256 -c -; }
  tar xzf "$f" && mkdir -p ~/.local/bin
  install -m 755 "linker_${v}_${os}_${arch}/linker-${os}-${arch}" ~/.local/bin/linker
  ```

  Windows (PowerShell):

  ```powershell
  $ProgressPreference = 'SilentlyContinue'   # Windows PowerShell 5 downloads far faster without it
  $v = (Invoke-RestMethod https://api.github.com/repos/chenhg5/linker/releases/latest).tag_name
  $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'amd64' }
  $f = "linker_${v}_windows_$arch.zip"; $u = "https://github.com/chenhg5/linker/releases/download/$v"
  $t = Join-Path $env:TEMP "linker-$v"; New-Item -ItemType Directory -Force $t | Out-Null
  Invoke-WebRequest "$u/$f" -OutFile "$t\$f"; Invoke-WebRequest "$u/SHA256SUMS" -OutFile "$t\SHA256SUMS"
  $want = ((Get-Content "$t\SHA256SUMS") | Where-Object { $_.EndsWith("  $f") }).Split(' ')[0]
  if ((Get-FileHash "$t\$f" -Algorithm SHA256).Hash -ne $want) { throw "checksum mismatch: do not use $f" }
  Expand-Archive "$t\$f" -DestinationPath $t -Force
  $bin = Join-Path $HOME '.local\bin'; New-Item -ItemType Directory -Force $bin | Out-Null
  Copy-Item "$t\linker_${v}_windows_$arch\linker-windows-$arch.exe" "$bin\linker.exe" -Force
  $env:Path = "$bin;$env:Path"
  ```

  That puts it on `PATH` for this session only. Ask the person before adding `~/.local/bin`
  to their `PATH` for good.

  If GitHub cannot be reached (it is often slow in mainland China), ask the person to download
  `linker_<version>_<os>_<arch>` (`.zip` on Windows, `.tar.gz` elsewhere) from
  https://github.com/chenhg5/linker/releases/latest and tell you where it is, then check and
  install it as above.
- Only if there is no release build for this system: build it from source (needs Go; Go
  downloads the right toolchain):

  ```bash
  go install -tags with_gvisor,with_quic,with_utls,with_wireguard,with_clash_api,with_dhcp \
    github.com/chenhg5/linker/cmd/linker@main
  ```

  In mainland China, set `GOPROXY=https://goproxy.cn,direct` for that command.
  The binary lands in `$(go env GOPATH)/bin`.

Check: `linker version` prints a version.

## 2. Install the Linker skill

```bash
linker skill install
```

This writes `SKILL.md` to `~/.claude/skills/linker/` and/or `~/.codex/skills/linker/` (every
agent found on this computer), and to `~/.agents/skills/linker/` when `~/.agents/skills`
already exists (the output notes it). `--agent claude`, `--agent codex` or `--agent universal`
picks one; `universal` is the shared `~/.agents/skills` that several agents read, and is created
if needed. `--dry-run` shows what would be written. It teaches future sessions how to use Linker
safely. The current session can read it with `linker skill show`.

## 3. Optional: connect over MCP

For clients that prefer tools over a shell. The MCP tools cover everything the app does
(status and traffic, request history and data usage, routes for sites, apps and LAN devices,
rules, policy groups and chains, latency and speed tests, network policies, subscriptions,
settings, logs, recovery points and restores); the skill (`linker skill install`) maps typical tasks to
both the CLI commands and the tools:

```bash
claude mcp add linker -- linker mcp        # Claude Code
```

Other MCP clients: run `linker mcp` as a stdio server.

## 4. Check the connection

```bash
linker status
```

- Exit code 0: connected. Report the mode, whether Linker is on, and the policy groups.
- Exit code 6 (`linker daemon is not running`): Linker is not running. Ask the person to open
  the Linker app (on a machine without the app: `linker daemon run` in the background).

Then tell the person what you can do now, for example: "which node does a site use", "find the
fastest node", "send this app through that node", "show live connections".

## Rules for agents

- Read before you change: `linker status`, `linker route explain`, `linker rule list`.
- Preview changes with `--dry-run`; state-changing commands support it (exit code 10 = ok).
- Do not stop Linker, turn off the system proxy, close connections or delete nodes and
  subscriptions unless the person asked: it cuts their network.
- Addresses that carry a token (subscriptions, modules, rule lists) can stay out of the command
  line, where `ps` and shell history see them: `--url -` reads the address from stdin and
  `--url-file` from a file's first line.
- `linker schema` describes every command as JSON (`--brief`: names and summaries only;
  `--command "<noun> <verb>"` or `--noun <noun>`: part of it; `schema_version` changes only when a
  field is removed or changes meaning; flags with fixed values list them in `enum`;
  the CLI refuses other values with exit 2 before asking the daemon); errors carry a
  `suggestion` to follow. Usage errors, including a mistyped global flag, are JSON on stderr too.
- On/off settings (`settings set`, `notification set`) take `--name` to turn on and `--no-name`
  to turn off; `--name true|false` still works. Flags left out keep their value.
- Verbs mean the same everywhere: `list` many things, `show` one thing or a summary, `get` the raw
  profile (`profile show` is the same command), `set` add-or-replace, `add` / `remove`,
  `on` / `off`, `check` without changing anything. Other names are aliases, listed under
  `aliases` in `linker schema` (`subscription use` for `sub use`, `profile backups` for
  `profile list-backups`).
- When something fails, read the log before guessing: `linker log list --level warn` (MCP
  `get_logs`); `linker log tail` follows it. Lines are masked as they come in, so they can be
  quoted back to the person. `linker diag export` makes a report safe to send to support.
- Help at every level: `linker --help`, `linker <noun> --help` (or `linker help <noun>`) lists a
  noun's verbs, `linker <noun> <verb> --help` (or `linker help <noun> <verb>`) gives flags and an
  example; `linker --version` prints the version.
