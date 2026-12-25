# Windows helper foundation (LNK-6 M1)

The helper RPC transport supports local Windows named pipes through pinned
Microsoft/go-winio v0.6.2. The HTTP protocol and core interfaces are shared
with the Unix helper.

The pipe has a protected DACL granting access to its configured owner SID
and LocalSystem. Each accepted connection is checked again using the
kernel-reported client PID and its process-token SID. Credential-query
failures close the connection. Pipe names are restricted to the local,
flat ASCII namespace; the dependency creates the first instance exclusively
and rejects remote clients. The byte-stream listener accepts at most eight
active owner connections and releases capacity when each connection closes.
Clients use anonymous SQOS and the helper does not impersonate them.

Windows tests exercise actual pipe handles, DACL entries, client/server
process identities, a mismatched owner, malformed SID/name input, name
squatting, byte-stream I/O, cancellation and connection limits. The shared
helper HTTP server is tested with a fake core and a temporary home.
Existing Unix sockets and peer-UID checks retain their behavior.

Product endpoints additionally require the SCM configuration to specify the
fixed Program Files executable, the exact helper-run arguments, an isolated
service process and LocalSystem. Before writing HTTP bytes, the client checks
the connected pipe server PID against the running SCM process PID and holds
a process handle while checking its protected image path. The service grants
its owner only `PROCESS_QUERY_LIMITED_INFORMATION` for this check, without
token, memory, duplication or termination rights. SCM queries use read-only
rights. The generic transport used by isolated tests is not this
service identity policy.

The primary token object also has an explicit SYSTEM/Administrators-only DACL;
limited process-query permission does not grant token access. Before M2 can
enable any core execution, the supervised acceptance test must prove this
boundary with an actual unelevated owner process (see the script below).

The single App executable dispatches `--helper-run`, `--install-helper` and
`--uninstall-helper` before app-home/profile/logging, singleton checks or Wails.
Service mode only accepts SCM launch as SYSTEM from the protected path. Normal
App operation does not request elevation in M1; the UAC user flow follows in M3.
It connects to SCM before opening installation files: `Execute` reports
`START_PENDING`, sends progress checkpoints and limits preparation to 10 seconds
(inside the installer's 15-second health deadline). Rollback waits for a
starting service to accept STOP instead of sending an invalid control request.
Early service errors are sent to the Application event log, source
`LinkerHelper` or `LinkerHelperPreview` (event data remains available without a
registered message resource). Once the private log opens, it also records state.

An administrator terminal can explicitly run the App with `--install-helper`.
It copies itself to `%ProgramFiles%\Linker\LinkerHelper.exe` and registers
`LinkerHelper` with automatic startup and five-second restart recovery.
The preview build uses `LinkerHelperPreview.exe`, service `LinkerHelperPreview`,
its own pipe and `%ProgramData%\Linker\HelperPreview`. The stable data leaf is
`%ProgramData%\Linker\Helper`. Windows known-folder APIs supply these roots;
environment overrides, custom labels and owner-home arguments are rejected.
Owner homes must be clean, absolute local paths below the volume root; dot,
trailing-dot/space, ADS and reparse ancestor paths are rejected. This startup
check does not authorize later file reads; M2 must validate each file at use time.

The installer takes the SID and profile directory from its account token;
an optional `--owner-sid` must match that account after elevation. Standard
accounts cannot install. Owner configuration, cache and logs are private to
SYSTEM and Administrators. Installed objects are owned by Administrators
rather than the installing account, preventing its normal token from changing
their DACL. Users can read/execute the App copy. Existing writable objects or
reparse points are rejected. The service object itself is also owned by
Administrators and gives normal Users only query/read-control rights.
Directory handles exclude delete sharing during
install/use. The service releases the Program Files/ProgramData root handles
after pinning the protected Linker children. `install.lock` serializes installation; after an interrupted
installer, an administrator must inspect/clear the lock and `.previous`/`.new`
artifacts before retrying. The installer does not silently erase recovery files.

An upgrade waits for SCM STOPPED and process exit, stages the executable and owner config,
keeps protected rollback files and checks pipe/version health after starting.
Failure restores the old files and restarts a previously running service.
Uninstall stops/deletes only the selected service and removes its executable
and private leaf; shared parents, the other flavor and user profiles remain.
The App image/GUI/version-resource checks establish consistency, not publisher
trust; code signing is covered in [windows-build.md](windows-build.md).

`linker helper status` reports installation, answering, core state and Linker
version. **M1 refuses every core Check/Start before sanitization**: there is no
SYSTEM proxy/TUN execution yet. The service starts idle and only exposes the
existing status protocol. Windows path authorization and TUN/DNS are M2;
the normal App keeps reporting enhanced mode unavailable. No physical adapter
DNS, system proxy, driver installation or user proxy profile is changed by
this milestone. `helper run/install` in the separate CLI remains Unix-oriented;
the Windows payload must be the App, not the CLI.

Tests also cover protected DACL decisions, junction rejection, owner config,
stable/preview isolation, environment spoofing, service account/path/argument
rejection, the stopped-before-replace requirement and the M1 config gate.
Windows CI runs these tests. Administrative lifecycle and TUN tests on the
owner's machine are separate, supervised checks; cross compilation alone
does not validate service installation or recovery.

## Supervised Windows acceptance (pending)

Do not run installation on the owner's machine until the lead has confirmed
an exclusive memory window and the owner has approved the UAC step. Use a
preview App built with `GOARCH=amd64 make windows-app VERSION=v1.2.3 FLAVOR=preview`, independent service/pipe/data,
and leave the normal App/profile and all proxy/DNS settings untouched. This
checklist is prepared; it is not a claim that the tests have run.
The cross-build CI publishes the preview payload, CLI, probe and checklist as
the `Windows-helper-preview-acceptance` artifact. Downloading it does not install
or run anything. The Windows CI only parses the PowerShell probe and compiles
its P/Invoke declarations; it does not execute privileged acceptance checks.

1. From the approved administrator session, install the preview App with
   `--install-helper --label dev.linker.helper.preview`. As it is a GUI exe,
   use PowerShell `Start-Process -Wait -PassThru` and inspect `ExitCode`;
   there is no console output. Check private `install.log` / `helper.log` and
   Application events for startup failures.
2. Record `sc.exe qc LinkerHelperPreview`, `sc.exe sdshow LinkerHelperPreview`,
   and `Get-Acl` for the installed binary and private data. The service must
   use the protected App copy and LocalSystem; no normal-user write rights.
3. In that administrator session, capture the actual process/token DACLs:
   `powershell.exe -NoProfile -File scripts/windows-helper/check-access.ps1 -AuditDacl`.
   This mode only reads ACLs and is not an unprivileged denial test.
4. In the original **unelevated owner** session, run
   `powershell.exe -NoProfile -File scripts/windows-helper/check-access.ps1`.
   Limited process/image query must succeed; VM read/write, handle duplication,
   thread creation, termination, token duplication/all access/impersonation and
   token privilege changes must return `ERROR_ACCESS_DENIED`. The script never
   duplicates a token or reads process memory. Elevated execution is refused.
5. Verify `linker helper status --label dev.linker.helper.preview` as the normal
   owner, and rejected pipe access from a different account when available.
   Check/Start must still return the M1-disabled error without starting a core.
6. Upgrade a second preview build; measure the stop/replace/start interval.
   Under administrator supervision, test a failed new-service health check and
   verify rollback files, the old executable/version, and restored pipe health.
   A sharing violation while a service in a pending state releases its image
   must fail safely; pending-state SCM PIDs are not trusted as process identities.
7. Uninstall the preview service and confirm its pipe/executable/private leaf
   disappear. Check the normal service/profile/proxy/DNS were unchanged.

Record the exact commit, binary hashes, timestamps, commands, exit codes and
actual ACL/probe results in the PR before calling service acceptance complete.

Security references: Microsoft's [service access rights](https://learn.microsoft.com/en-us/windows/win32/services/service-security-and-access-rights)
and [QueryServiceStatusEx PID validity rules](https://learn.microsoft.com/en-us/windows/win32/api/winsvc/nf-winsvc-queryservicestatusex).
Token-object permissions and security-descriptor APIs follow Microsoft's
[access-token access rights](https://learn.microsoft.com/en-us/windows/win32/secauthz/access-rights-for-access-token-objects).
