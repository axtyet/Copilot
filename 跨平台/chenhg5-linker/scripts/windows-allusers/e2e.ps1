# Installs Linker for all users for real, starts it, and uninstalls it
# (docs/windows-build.md, "Installing for everyone on the computer").
# Run as administrator on a throwaway Windows machine, such as a CI
# runner: it writes to Program Files, %ProgramData% and HKLM.
#
#   pwsh scripts/windows-allusers/e2e.ps1 -Exe bin\Linker.exe [-Cli bin\linker.exe]
#
# -Cli puts a CLI beside the download, which must not be installed: the
# CLI stays each person's own.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [string]$Cli = ""
)
$ErrorActionPreference = 'Stop'

function Fail($msg) { Write-Error "FAIL: $msg"; exit 1 }
# Run starts Linker and waits; what it printed (a Go panic included,
# which has no window to show it in) is shown when it fails.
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

$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Fail 'run this as administrator' }

$pf = Join-Path $env:ProgramFiles 'Linker'
$installed = Join-Path $pf 'Linker.exe'
$state = Join-Path $env:ProgramData 'Linker\App'
$key = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Linker'
$shortcut = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'Linker.lnk'
if (Test-Path $installed) { Fail "$installed exists already; use a clean machine" }

# The download beside its CLI, as a person would have them.
$work = Join-Path ([IO.Path]::GetTempPath()) ("linker-allusers-" + [Guid]::NewGuid())
New-Item -ItemType Directory $work | Out-Null
$download = Join-Path $work 'Linker_ci_windows_amd64.exe'
Copy-Item $Exe $download
if ($Cli) { Copy-Item $Cli (Join-Path $work 'linker.exe') }
$env:LINKER_HOME = Join-Path $work 'home'

Write-Output '== dry run changes nothing'
$code = Run $download @('--install-all-users', '--dry-run', '--quiet')
if ($code -ne 0) { Fail "dry run exit $code" }
if (Test-Path $installed) { Fail 'the dry run installed Linker' }

Write-Output '== install'
$code = Run $download @('--install-all-users', '--quiet')
if ($code -ne 0) { Fail "install exit $code; log: $(Get-Content (Join-Path $state 'install.log') -Raw -ErrorAction SilentlyContinue)" }
foreach ($p in @($installed, $state, $shortcut)) { if (-not (Test-Path $p)) { Fail "missing after install: $p" } }
if (Test-Path (Join-Path $pf 'cli')) { Fail 'a CLI was installed for everyone' }
$entry = Get-ItemProperty $key
if ($entry.UninstallString -ne "`"$installed`" --uninstall") { Fail "UninstallString: $($entry.UninstallString)" }
if ($entry.QuietUninstallString -ne "`"$installed`" --uninstall --quiet") { Fail "QuietUninstallString: $($entry.QuietUninstallString)" }

Write-Output '== folders are admin-only, with explicit permissions'
foreach ($dir in @($pf, (Join-Path $env:ProgramData 'Linker'), $state)) {
    $acl = Get-Acl $dir
    if (-not $acl.AreAccessRulesProtected) { Fail "$dir inherits permissions" }
    if ($acl.Owner -notin @('BUILTIN\Administrators', 'NT AUTHORITY\SYSTEM')) { Fail "$dir owner: $($acl.Owner)" }
    foreach ($rule in $acl.Access) {
        $who = $rule.IdentityReference.Value
        # write data, append, write EA, delete child, write attributes,
        # delete, write DAC, write owner, generic write and generic all
        $writes = [long]$rule.FileSystemRights -band 0x500D0156
        if ($rule.AccessControlType -eq 'Allow' -and $writes -and $who -notin @('BUILTIN\Administrators', 'NT AUTHORITY\SYSTEM', 'NT SERVICE\TrustedInstaller')) {
            Fail "$dir lets $who change it ($($rule.FileSystemRights))"
        }
    }
}

Write-Output '== installing the same version again is fine'
$code = Run $download @('--install-all-users', '--quiet')
if ($code -ne 0) { Fail "second install exit $code" }

Write-Output '== the installed version is read whole (CI builds v0.0.1)'
# A version that is not newer is refused (7) before the file is read; a
# newer one passes that check, and an unusable file is refused (6), with
# no network needed.
$code = Run $installed @('--apply-update', (Join-Path $work 'none.exe'), '--version', 'v0.0.1')
if ($code -ne 7) { Fail "update to the installed version: exit $code, want 7" }
$code = Run $installed @('--apply-update', (Join-Path $work 'none.exe'), '--version', 'v0.0.2')
if ($code -ne 6) { Fail "update to a newer version with no file: exit $code, want 6 (is the installed version read whole?)" }
$code = Run $installed @('--apply-update', '\\127.0.0.1\c$\Linker_v0.0.2_windows_amd64.exe', '--version', 'v0.0.2')
if ($code -ne 6) { Fail "update from a network path: exit $code, want 6" }

Write-Output '== a folder Linker did not make stops the install'
$code = Run $installed @('--uninstall', '--quiet')
if ($code -ne 0) { Fail "uninstall exit $code" }
if (Test-Path $installed) { Fail "uninstall left $installed" }
New-Item -ItemType Directory $pf -Force | Out-Null
icacls $pf /grant '*S-1-5-32-545:(OI)(CI)F' | Out-Null
$code = Run $download @('--install-all-users', '--quiet')
if ($code -ne 5) { Fail "install into a folder users may change: exit $code, want 5" }
if (Test-Path $installed) { Fail 'installed into a folder users may change' }
Remove-Item $pf -Recurse -Force

Write-Output '== install again and start Linker from Program Files'
$code = Run $download @('--install-all-users', '--quiet')
if ($code -ne 0) { Fail "install exit $code" }
$app = Start-Process -FilePath $installed -PassThru
Start-Sleep -Seconds 15
$running = Get-Process -Name Linker -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $installed }
if (-not $running) { Fail "Linker did not keep running from $installed (exit $($app.ExitCode))" }
$run = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -ErrorAction SilentlyContinue
if ($run.Linker -and $run.Linker -notlike "*$installed*") { Fail "the login item starts $($run.Linker)" }

Write-Output '== uninstall: Linker quits, everything Linker put in place goes'
$code = Run $installed @('--uninstall', '--quiet')
if ($code -ne 0) { Fail "uninstall exit $code" }
Start-Sleep -Seconds 2
if (Get-Process -Name Linker -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $installed }) { Fail 'Linker still runs after the uninstall' }
foreach ($p in @($installed, $state, $shortcut, $key)) { if (Test-Path $p) { Fail "left after uninstall: $p" } }
if (-not (Test-Path $env:LINKER_HOME)) { Fail 'the uninstall removed the data folder' }

Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
Write-Output 'PASS: install for all users, start, uninstall'
