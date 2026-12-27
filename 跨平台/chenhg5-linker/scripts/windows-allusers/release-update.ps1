# Updates Linker installed for all users to a real release, the way an
# update does it (docs/windows-build.md, "Installing for everyone on the
# computer"): the installed program runs --apply-update on the downloaded
# release file and fetches that release's SHA256SUMS from GitHub itself.
# Needs the internet, so it is not part of CI; the workflow
# windows-allusers-release.yml runs it by hand. Run as administrator on a
# throwaway Windows machine: it writes to Program Files, %ProgramData%
# and HKLM, and leaves the release installed.
#
#   pwsh scripts/windows-allusers/release-update.ps1 -Exe bin\Linker.exe -From v0.7.24 -To v0.7.25
#
# -Exe is a build of this tree stamped as -From (make windows-app
# VERSION=<From>), older than -To, a published release.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$From,
    [Parameter(Mandatory = $true)][string]$To
)
$ErrorActionPreference = 'Stop'

function Fail($msg) { Write-Error "FAIL: $msg"; exit 1 }
function Run($path, [string[]]$argv) {
    $out = [IO.Path]::GetTempFileName()
    $err = [IO.Path]::GetTempFileName()
    $p = Start-Process -FilePath $path -ArgumentList $argv -Wait -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    if ($p.ExitCode -ne 0) {
        Write-Host "-- $path $($argv -join ' '): exit $($p.ExitCode)"
        Get-Content $out, $err -ErrorAction SilentlyContinue | Select-Object -Last 60 | Write-Host
    }
    Remove-Item $out, $err -ErrorAction SilentlyContinue
    return $p.ExitCode
}
function Sum($path) { (Get-FileHash -Algorithm SHA256 $path).Hash.ToLowerInvariant() }

foreach ($v in @($From, $To)) { if ($v -notmatch '^v\d+\.\d+\.\d+$') { Fail "not a release version: $v" } }

$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Fail 'run this as administrator' }

$installed = Join-Path $env:ProgramFiles 'Linker\Linker.exe'
$state = Join-Path $env:ProgramData 'Linker\App'
if (Test-Path $installed) { Fail "$installed exists already; use a clean machine" }

$work = Join-Path ([IO.Path]::GetTempPath()) ("linker-release-" + [Guid]::NewGuid())
New-Item -ItemType Directory $work | Out-Null
$env:LINKER_HOME = Join-Path $work 'home'

Write-Output "== install this tree as $From for everyone"
$code = Run $Exe @('--install-all-users', '--quiet')
if ($code -ne 0) { Fail "install exit $code; log: $(Get-Content (Join-Path $state 'install.log') -Raw -ErrorAction SilentlyContinue)" }
$before = Sum $installed

Write-Output "== download $To and its SHA256SUMS from the release"
$asset = "Linker_${To}_windows_amd64.exe"
$base = "https://github.com/chenhg5/linker/releases/download/$To"
$file = Join-Path $work $asset
Invoke-WebRequest -UseBasicParsing "$base/$asset" -OutFile $file
$sums = (Invoke-WebRequest -UseBasicParsing "$base/SHA256SUMS").Content
if ($sums -is [byte[]]) { $sums = [Text.Encoding]::UTF8.GetString($sums) }
$want = ($sums -split "`n" | Where-Object { $_ -match "\s\*?$([regex]::Escape($asset))\s*$" } | ForEach-Object { ($_ -split '\s+')[0] }) | Select-Object -First 1
if (-not $want) { Fail "$asset is not in $To's SHA256SUMS" }
if ((Sum $file) -ne $want.ToLowerInvariant()) { Fail "the download does not match SHA256SUMS" }

Write-Output '== a changed file is refused (6), and nothing changes'
$changed = Join-Path $work "changed\$asset"
New-Item -ItemType Directory (Split-Path $changed) | Out-Null
Copy-Item $file $changed
Add-Content -Path $changed -Value 'x' -NoNewline
$code = Run $installed @('--apply-update', $changed, '--version', $To)
if ($code -ne 6) { Fail "a changed file: exit $code, want 6" }
if ((Sum $installed) -ne $before) { Fail 'the program changed after a refused update' }

Write-Output '== a file on a network path is refused (6) without reading it'
$code = Run $installed @('--apply-update', "\\127.0.0.1\c$\$asset", '--version', $To)
if ($code -ne 6) { Fail "a network path: exit $code, want 6" }

Write-Output "== update to $To"
$code = Run $installed @('--apply-update', $file, '--version', $To)
if ($code -ne 0) { Fail "update exit $code; log: $(Get-Content (Join-Path $state 'install.log') -Raw -ErrorAction SilentlyContinue)" }
if ((Sum $installed) -ne $want.ToLowerInvariant()) { Fail "the installed program is not $To's release file" }

Write-Output "== $From is kept for going back"
$note = Get-Content (Join-Path $state 'previous.json') -Raw | ConvertFrom-Json
$kept = Join-Path $state 'previous.noindex\Linker.exe'
if ($note.version.TrimStart('v') -ne $From.TrimStart('v')) { Fail "previous.json version: $($note.version)" }
if ($note.to -ne $To) { Fail "previous.json to: $($note.to)" }
if ((Sum $kept) -ne $before -or $note.sha256 -ne $before) { Fail 'the kept copy is not the program that was replaced' }
foreach ($dir in @($state, (Split-Path $kept))) {
    $owner = (Get-Acl $dir).Owner
    if ($owner -notin @('BUILTIN\Administrators', 'NT AUTHORITY\SYSTEM')) { Fail "$dir owner: $owner" }
}
if (Test-Path (Join-Path $state 'staging')) { Fail 'the staging folder was left behind' }

# Going back runs as the installed program, which is now $To. It can be
# tested here once $To itself has --rollback (from v0.7.26 to v0.7.27).
Write-Output 'PASS'
