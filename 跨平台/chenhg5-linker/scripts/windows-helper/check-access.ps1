# Read-only acceptance probe. Run as the unelevated helper owner, never SYSTEM.
# It does not duplicate a token, read memory, start a core, or change a service.
param(
    [ValidateSet("LinkerHelperPreview", "LinkerHelper")]
    [string]$Service = "LinkerHelperPreview",
    [switch]$AuditDacl
)
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($AuditDacl -and -not $isAdmin) { throw "DACL audit requires an administrator read-only session." }
if (-not $AuditDacl -and ($isAdmin -or $identity.User.Value -eq "S-1-5-18")) {
    throw "Run this probe from the unelevated owner account. Elevated results do not validate the boundary."
}
$svc = Get-CimInstance Win32_Service -Filter "Name='$Service'"
if (-not $svc -or $svc.State -ne "Running" -or $svc.ProcessId -eq 0) {
    throw "The selected helper must already be installed and running by an administrator."
}
if ($svc.StartName -notin @("LocalSystem", "NT AUTHORITY\LocalSystem")) {
    throw "The selected service does not run as LocalSystem."
}
if (-not ("LinkerHelperAccess" -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class LinkerHelperAccess {
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern bool CloseHandle(IntPtr handle);
    [DllImport("advapi32.dll", SetLastError=true)]
    public static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool QueryFullProcessImageName(IntPtr process, uint flags, StringBuilder name, ref uint size);
    [DllImport("advapi32.dll", SetLastError=true)]
    public static extern bool GetKernelObjectSecurity(IntPtr handle, uint information,
        IntPtr descriptor, uint length, out uint needed);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool ConvertSecurityDescriptorToStringSecurityDescriptor(IntPtr descriptor, uint revision,
        uint information, out IntPtr text, out uint size);
    [DllImport("kernel32.dll")]
    public static extern IntPtr LocalFree(IntPtr memory);
    public static string SecuritySddl(IntPtr handle) {
        uint needed;
        bool sized = GetKernelObjectSecurity(handle, 5, IntPtr.Zero, 0, out needed);
        if (sized || needed == 0 || Marshal.GetLastWin32Error() != 122)
            throw new InvalidOperationException("Cannot size object security descriptor");
        IntPtr descriptor = Marshal.AllocHGlobal((int)needed);
        try {
            if (!GetKernelObjectSecurity(handle, 5, descriptor, needed, out needed))
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            IntPtr text; uint size;
            if (!ConvertSecurityDescriptorToStringSecurityDescriptor(descriptor, 1, 5, out text, out size))
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            try { return Marshal.PtrToStringUni(text); } finally { LocalFree(text); }
        } finally { Marshal.FreeHGlobal(descriptor); }
    }
}
'@
}
$results = New-Object System.Collections.Generic.List[object]
$processId = [uint32]$svc.ProcessId
$queryAccess = [uint32]0x1000
if ($AuditDacl) { $queryAccess = [uint32]0x21000 }
$query = [LinkerHelperAccess]::OpenProcess($queryAccess, $false, $processId)
if ($query -eq [IntPtr]::Zero) { throw "PROCESS_QUERY_LIMITED_INFORMATION failed; Win32=$([Runtime.InteropServices.Marshal]::GetLastWin32Error())" }
try {
    $image = New-Object Text.StringBuilder 32768
    $length = [uint32]32768
    if (-not [LinkerHelperAccess]::QueryFullProcessImageName($query, 0, $image, [ref]$length)) {
        throw "The owner cannot query the helper image."
    }
    $expected = Join-Path ([Environment]::GetFolderPath("ProgramFiles")) "Linker\$Service.exe"
    if (-not [String]::Equals($image.ToString(), $expected, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Service process image does not match the protected executable."
    }
    if ($AuditDacl) {
        $processSddl = [LinkerHelperAccess]::SecuritySddl($query)
        $token = [IntPtr]::Zero
        if (-not [LinkerHelperAccess]::OpenProcessToken($query, 0x20000, [ref]$token)) { throw "Cannot audit primary-token DACL." }
        try { $tokenSddl = [LinkerHelperAccess]::SecuritySddl($token) } finally { [void][LinkerHelperAccess]::CloseHandle($token) }
        [pscustomobject]@{ service=$Service; process_id=$processId; mode="administrator_read_only_audit"; process_sddl=$processSddl; primary_token_sddl=$tokenSddl } | ConvertTo-Json
        return
    }
    $results.Add([pscustomobject]@{ name="PROCESS_QUERY_LIMITED_INFORMATION / image"; status="passed" })
    foreach ($probe in @(
        @{ name="PROCESS_VM_READ"; mask=[uint32]0x10 },
        @{ name="PROCESS_VM_WRITE / OPERATION"; mask=[uint32]0x28 },
        @{ name="PROCESS_DUP_HANDLE"; mask=[uint32]0x40 },
        @{ name="PROCESS_READ_CONTROL"; mask=[uint32]0x20000 },
        @{ name="PROCESS_CREATE_THREAD"; mask=[uint32]0x2 },
        @{ name="PROCESS_TERMINATE"; mask=[uint32]0x1 }
    )) {
        $handle = [LinkerHelperAccess]::OpenProcess($probe.mask, $false, $processId)
        $errorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        if ($handle -ne [IntPtr]::Zero) {
            [void][LinkerHelperAccess]::CloseHandle($handle)
            throw "SECURITY FAILURE: $($probe.name) was granted to the unelevated owner."
        }
        if ($errorCode -ne 5) { throw "$($probe.name) failed with unexpected Win32=$errorCode; not accepted as a denial test." }
        $results.Add([pscustomobject]@{ name=$probe.name; status="passed"; win32_error=$errorCode })
    }
    foreach ($probe in @(
        @{ name="TOKEN_DUPLICATE"; mask=[uint32]0x2 },
        @{ name="TOKEN_ALL_ACCESS"; mask=[uint32]0xF01FF },
        @{ name="TOKEN_ASSIGN_PRIMARY"; mask=[uint32]0x1 },
        @{ name="TOKEN_IMPERSONATE"; mask=[uint32]0x4 },
        @{ name="TOKEN_QUERY"; mask=[uint32]0x8 },
        @{ name="TOKEN_ADJUST_PRIVILEGES"; mask=[uint32]0x20 }
    )) {
        $token = [IntPtr]::Zero
        $granted = [LinkerHelperAccess]::OpenProcessToken($query, $probe.mask, [ref]$token)
        $errorCode = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        if ($granted) {
            [void][LinkerHelperAccess]::CloseHandle($token)
            throw "SECURITY FAILURE: $($probe.name) was granted to the unelevated owner."
        }
        if ($errorCode -ne 5) { throw "$($probe.name) failed with unexpected Win32=$errorCode; not accepted as a denial test." }
        $results.Add([pscustomobject]@{ name=$probe.name; status="passed"; win32_error=$errorCode })
    }
} finally {
    [void][LinkerHelperAccess]::CloseHandle($query)
}
# A process exit/restart makes all probe results inconclusive.
$after = Get-CimInstance Win32_Service -Filter "Name='$Service'"
if (-not $after -or $after.State -ne "Running" -or $after.ProcessId -ne $processId) {
    throw "Helper restarted during the probe; rerun against one stable service process."
}
[pscustomobject]@{ service=$Service; process_id=$processId; mode="unelevated_owner"; results=$results.ToArray() } | ConvertTo-Json -Depth 4
