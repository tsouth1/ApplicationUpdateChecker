<#
    AUP.Shared - shared-mode support for AppUpdatePipeline: several people working on one data
    folder on a file share.

      Lock      A run that changes the catalog holds catalog.lock in the data folder: owner,
                machine, process, run and a heartbeat the lock refreshes every minute. Others
                are told who holds it. A lock whose heartbeat stopped (the run died) is stale and
                is taken over, with an audit entry.
      Roles     Viewer, Operator or Admin, from AD groups in settings (AdminGroups,
                OperatorGroups), checked against the user's Windows token so nested groups
                count. With no groups set, everyone is Admin (single-user use). These checks
                are a convenience: NTFS permissions on the data folder are the enforcement, see
                Get-AUPDataFolderAclCommands.
      Secrets   Per-user keys (GITHUB_TOKEN, NVD_API_KEY) encrypted with DPAPI for the current
                user in %APPDATA%\AppUpdatePipeline\secrets.json, never on the share.
      Data path The default data folder per user (HKCU), for a shared folder on a UNC path.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

$script:HeldLock = $null
$script:LockFileName = 'catalog.lock'
$script:SecretNames = @('GITHUB_TOKEN', 'NVD_API_KEY', 'SMTP_PASSWORD', 'BIOS_PASSWORD', 'BIOS_NEW_PASSWORD')
$script:RegistryKey = 'HKCU:\Software\AppUpdatePipeline'

#region Lock

# Refreshes the lock file's write time from a thread-pool timer, so the heartbeat continues
# while a long command (an install on a lab VM, a download) blocks the PowerShell thread
if (-not ('AUP.LockHeartbeat' -as [type])) {
    Add-Type -TypeDefinition @'
namespace AUP {
    public sealed class LockHeartbeat : System.IDisposable {
        private readonly string path;
        private readonly System.Threading.Timer timer;
        public LockHeartbeat(string path, int intervalMilliseconds) {
            this.path = path;
            this.timer = new System.Threading.Timer(Beat, null, intervalMilliseconds, intervalMilliseconds);
        }
        private void Beat(object state) {
            try { if (System.IO.File.Exists(path)) { System.IO.File.SetLastWriteTimeUtc(path, System.DateTime.UtcNow); } }
            catch { }
        }
        public void Dispose() { timer.Dispose(); }
    }
}
'@
}

function Get-AUPLockPath {
    param([Parameter(Mandatory)][string]$DataPath)
    return (Join-Path $DataPath $script:LockFileName)
}

function Get-AUPLockInfo {
    # The current lock: Owner, Computer, ProcessId, Purpose, Started, Token, Heartbeat (the
    # file's write time), AgeMinutes since the heartbeat, Stale, Mine. $null when unlocked.
    param([Parameter(Mandatory)][string]$DataPath, [int]$StaleMinutes = 10)

    $path = Get-AUPLockPath $DataPath
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $item = Get-Item -LiteralPath $path -ErrorAction Stop
        $info = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    }
    catch {
        # Being written or removed right now; a damaged lock is reported as stale
        if (-not (Test-Path -LiteralPath $path)) { return $null }
        $info = [pscustomobject]@{ Owner = '?'; Computer = '?'; ProcessId = 0; Purpose = 'unreadable lock file'; Started = ''; Token = '' }
        $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    }

    $heartbeat = if ($item) { $item.LastWriteTimeUtc } else { [datetime]::UtcNow }
    $age = ([datetime]::UtcNow - $heartbeat).TotalMinutes
    $stale = $age -ge $StaleMinutes
    # On the same machine a lock whose process is gone is stale at once
    if (-not $stale -and $info.Computer -eq $env:COMPUTERNAME -and $info.ProcessId -and -not (Get-Process -Id ([int]$info.ProcessId) -ErrorAction SilentlyContinue)) {
        $stale = $true
    }
    [pscustomobject][ordered]@{
        Owner      = [string]$info.Owner
        Computer   = [string]$info.Computer
        ProcessId  = [int]$info.ProcessId
        Purpose    = [string]$info.Purpose
        Started    = [string]$info.Started
        Token      = [string]$info.Token
        Heartbeat  = $heartbeat
        AgeMinutes = [Math]::Round($age, 1)
        Stale      = $stale
        Mine       = [bool]($script:HeldLock -and $script:HeldLock.Token -eq $info.Token -and $script:HeldLock.DataPath -eq $DataPath)
    }
}

function Format-AUPLockInfo {
    # "CORP\op on PC42 (Publish) since 10:42, last heartbeat 0.5 min ago"
    param([Parameter(Mandatory)]$Lock)
    $since = ConvertFrom-AUPLockTime $Lock.Started
    $sinceText = if ($since) { ' since ' + $since.ToLocalTime().ToString('yyyy-MM-dd HH:mm') } else { '' }
    return "$($Lock.Owner) on $($Lock.Computer) ($($Lock.Purpose))$sinceText, last heartbeat $($Lock.AgeMinutes) min ago"
}

function ConvertFrom-AUPLockTime {
    param([string]$Text)
    $parsed = [datetime]::MinValue
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    if ($Text -and [datetime]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) { return $parsed }
    return $null
}

function Enter-AUPLock {
    # Takes the data folder's lock for -Purpose. Waits up to -WaitSeconds for another holder;
    # takes over a stale lock (returned as TookOver); -Break takes any lock (admins only, by
    # the caller's check). Throws, naming the holder, when the lock stays taken.
    # Taking the lock again while holding it is allowed and just updates the purpose.
    param(
        [Parameter(Mandatory)][string]$DataPath,
        [Parameter(Mandatory)][string]$Purpose,
        [int]$WaitSeconds = 0,
        [int]$StaleMinutes = 10,
        [int]$HeartbeatSeconds = 60,
        [switch]$Break
    )

    if ($script:HeldLock -and $script:HeldLock.DataPath -eq $DataPath) {
        $current = Get-AUPLockInfo -DataPath $DataPath -StaleMinutes $StaleMinutes
        if ($current -and $current.Mine) { return [pscustomobject]@{ Token = $script:HeldLock.Token; TookOver = $null } }
        Exit-AUPLock
    }
    if (-not (Test-Path -LiteralPath $DataPath)) { New-Item -ItemType Directory -Force -Path $DataPath | Out-Null }
    $path = Get-AUPLockPath $DataPath
    $token = [guid]::NewGuid().ToString('N')
    $document = [ordered]@{
        Owner     = "$env:USERDOMAIN\$env:USERNAME"
        Computer  = $env:COMPUTERNAME
        ProcessId = $PID
        Purpose   = $Purpose
        Started   = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        Token     = $token
    }
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes(($document | ConvertTo-Json))
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    $tookOver = $null
    $takeovers = 0

    while ($true) {
        try {
            # CreateNew fails when the file exists, also on SMB shares: only one holder wins
            $stream = New-Object IO.FileStream($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
            break
        }
        catch [IO.IOException] {
            $holder = Get-AUPLockInfo -DataPath $DataPath -StaleMinutes $StaleMinutes
            if (-not $holder) { continue }   # released in between; try again
            if ($holder.Stale -or $Break) {
                $takeovers++
                if ($takeovers -gt 3) { throw "The lock file $path cannot be removed (held by $(Format-AUPLockInfo $holder)). Check permissions on the data folder." }
                $tookOver = $holder
                Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
                continue
            }
            if ((Get-Date) -ge $deadline) {
                throw "The catalog is in use by $(Format-AUPLockInfo $holder). Try again when that run has finished."
            }
            Start-Sleep -Seconds 2
        }
    }

    $heartbeat = New-Object AUP.LockHeartbeat($path, ($HeartbeatSeconds * 1000))
    $script:HeldLock = @{ DataPath = $DataPath; Path = $path; Token = $token; Heartbeat = $heartbeat; Purpose = $Purpose }
    return [pscustomobject]@{ Token = $token; TookOver = $tookOver }
}

function Exit-AUPLock {
    # Releases the lock this process holds. A lock that someone else has taken over is left alone.
    if (-not $script:HeldLock) { return }
    $held = $script:HeldLock
    $script:HeldLock = $null
    try { $held.Heartbeat.Dispose() } catch { }
    try {
        $info = [IO.File]::ReadAllText($held.Path) | ConvertFrom-Json
        if ($info.Token -eq $held.Token) { Remove-Item -LiteralPath $held.Path -Force -ErrorAction Stop }
    }
    catch { }
}

function Test-AUPLockHeld {
    # $true when this process holds the lock of the data folder
    param([Parameter(Mandatory)][string]$DataPath)
    if (-not $script:HeldLock -or $script:HeldLock.DataPath -ne $DataPath) { return $false }
    $info = Get-AUPLockInfo -DataPath $DataPath
    return [bool]($info -and $info.Mine)
}

function Assert-AUPCanWrite {
    # Throws when another holder's live lock is on the data folder. Writing without a lock is
    # allowed (single-user use); the catalog's change check still prevents lost edits.
    param([Parameter(Mandatory)][string]$DataPath, [int]$StaleMinutes = 10)
    $info = Get-AUPLockInfo -DataPath $DataPath -StaleMinutes $StaleMinutes
    if ($info -and -not $info.Mine -and -not $info.Stale) {
        throw "The catalog is in use by $(Format-AUPLockInfo $info); nothing was saved."
    }
}

#endregion

#region Roles

$script:RoleRank = @{ None = 0; Viewer = 1; Operator = 2; Admin = 3 }

# The role each CLI stage and GUI edit needs
$script:StageRoles = @{
    Status = 'Viewer'; Export = 'Viewer'
    Import = 'Operator'; Check = 'Operator'; Download = 'Operator'; Scan = 'Operator'; Analyze = 'Operator'
    Package = 'Operator'; LabTest = 'Operator'; TestSite = 'Operator'; Connectivity = 'Viewer'; Test = 'Operator'; Recipe = 'Operator'; Ignore = 'Operator'; Unignore = 'Operator'; Cve = 'Operator'; Remind = 'Operator'
    DriverStatus = 'Viewer'; DriverImport = 'Operator'; DriverCheck = 'Operator'; DriverDownload = 'Operator'; DriverPackage = 'Admin'
    BiosStatus = 'Viewer'; BiosProfile = 'Operator'; BiosSimulate = 'Operator'; BiosPackage = 'Admin'; BiosPassword = 'Admin'
    Override = 'Admin'; Approve = 'Admin'; Publish = 'Admin'; Supersede = 'Admin'; Promote = 'Admin'
    Settings = 'Admin'; BreakLock = 'Admin'
    Question = 'Viewer'; AnswerQuestion = 'Admin'
}

function Get-AUPStageRole {
    # The role a stage or edit needs (Viewer, Operator, Admin)
    param([Parameter(Mandatory)][string]$Stage)
    if ($script:StageRoles.ContainsKey($Stage)) { return $script:StageRoles[$Stage] }
    return 'Admin'
}

function Test-AUPGroupMembership {
    # $true when the current Windows token contains the group (nested groups included)
    param([Parameter(Mandatory)][string]$Group)
    try {
        $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        return $principal.IsInRole($Group)
    }
    catch {
        return $false
    }
}

function Get-AUPUserRole {
    # The current user's role from the settings: Admin when in an AdminGroups group, Operator
    # in an OperatorGroups group, else Viewer. With no groups set at all, everyone is Admin.
    # -GroupTest replaces the token check (for tests). Returns Role, User, Group, Configured.
    param([Parameter(Mandatory)]$Settings, [scriptblock]$GroupTest)

    $admins = @($Settings.AdminGroups | Where-Object { $_ })
    $operators = @($Settings.OperatorGroups | Where-Object { $_ })
    $user = "$env:USERDOMAIN\$env:USERNAME"
    if (-not $admins -and -not $operators) {
        return [pscustomobject]@{ Role = 'Admin'; User = $user; Group = ''; Configured = $false }
    }
    $test = if ($GroupTest) { $GroupTest } else { { param($group) Test-AUPGroupMembership -Group $group } }
    foreach ($group in $admins) { if (& $test $group) { return [pscustomobject]@{ Role = 'Admin'; User = $user; Group = $group; Configured = $true } } }
    foreach ($group in $operators) { if (& $test $group) { return [pscustomobject]@{ Role = 'Operator'; User = $user; Group = $group; Configured = $true } } }
    return [pscustomobject]@{ Role = 'Viewer'; User = $user; Group = ''; Configured = $true }
}

function Test-AUPRoleAllows {
    # $true when -Role may run -Stage
    param([Parameter(Mandatory)][string]$Role, [Parameter(Mandatory)][string]$Stage)
    return ($script:RoleRank[$Role] -ge $script:RoleRank[(Get-AUPStageRole $Stage)])
}

function Assert-AUPRole {
    # Throws when the role may not run every stage in -Stage
    param([Parameter(Mandatory)]$UserRole, [Parameter(Mandatory)][string[]]$Stage)
    $denied = @($Stage | Where-Object { -not (Test-AUPRoleAllows -Role $UserRole.Role -Stage $_) })
    if ($denied) {
        $needs = ($denied | ForEach-Object { "$_ needs $(Get-AUPStageRole $_)" }) -join ', '
        throw "$($UserRole.User) has the $($UserRole.Role) role, which may not run: $needs."
    }
}

function Get-AUPDataFolderAclCommands {
    # icacls commands that make NTFS enforce the roles on a shared data folder, for review and
    # change control; nothing is run here. Admins and Operators get Modify on the folder,
    # Viewers Read; settings.json is read-only for Operators and Viewers. Run them on the file
    # server (or over the UNC path) as an administrator. Share permissions must allow at least
    # Change for Admins and Operators and Read for Viewers.
    param(
        [Parameter(Mandatory)][string]$DataPath,
        [Parameter(Mandatory)][string[]]$AdminGroups,
        [string[]]$OperatorGroups = @(),
        [string[]]$ViewerGroups = @()
    )

    $quote = { param($text) '"' + $text + '"' }
    $folderGrants = @('"SYSTEM:(OI)(CI)F"', '"BUILTIN\Administrators:(OI)(CI)F"') +
        @($AdminGroups | ForEach-Object { & $quote "$($_):(OI)(CI)M" }) +
        @($OperatorGroups | ForEach-Object { & $quote "$($_):(OI)(CI)M" }) +
        @($ViewerGroups | ForEach-Object { & $quote "$($_):(OI)(CI)RX" })
    $settingsGrants = @('"SYSTEM:F"', '"BUILTIN\Administrators:F"') +
        @($AdminGroups | ForEach-Object { & $quote "$($_):M" }) +
        @($OperatorGroups + $ViewerGroups | Where-Object { $_ } | ForEach-Object { & $quote "$($_):RX" })
    $settingsPath = Join-Path $DataPath 'settings.json'
    $questionsPath = Join-Path $DataPath 'questions.jsonl'
    $viewers = @($ViewerGroups | Where-Object { $_ })
    @(
        "# Review before running. Back up the current ACLs first:"
        "icacls $(& $quote $DataPath) /save $(& $quote (Join-Path $env:TEMP 'AUP-data-acl-backup.txt')) /t /c"
        "# Data folder: inheritance off, then the role grants (replaces existing explicit grants)"
        "icacls $(& $quote $DataPath) /inheritance:r /grant:r $($folderGrants -join ' ')"
        "# settings.json: only Admins can change it"
        "icacls $(& $quote $settingsPath) /inheritance:r /grant:r $($settingsGrants -join ' ')"
        if ($viewers) {
            "# questions.jsonl (Help > FAQ): Viewers may add questions (append only), not change earlier lines"
            "if (-not (Test-Path -LiteralPath $(& $quote $questionsPath))) { New-Item -ItemType File -Path $(& $quote $questionsPath) | Out-Null }"
            "icacls $(& $quote $questionsPath) /grant $(@($viewers | ForEach-Object { & $quote "$($_):(RX,AD)" }) -join ' ')"
        }
        "# Roll back with: icacls $(& $quote (Split-Path -Parent $DataPath)) /restore $(& $quote (Join-Path $env:TEMP 'AUP-data-acl-backup.txt'))"
    )
}

#endregion

#region Secrets

function Get-AUPSecretPath {
    return (Join-Path $env:APPDATA 'AppUpdatePipeline\secrets.json')
}

function Read-AUPSecretStore {
    $path = Get-AUPSecretPath
    $store = @{}
    if (Test-Path -LiteralPath $path) {
        $saved = [IO.File]::ReadAllText($path) | ConvertFrom-Json
        foreach ($property in $saved.PSObject.Properties) { $store[$property.Name] = [string]$property.Value }
    }
    return $store
}

function Write-AUPSecretStore {
    param([hashtable]$Store)
    $path = Get-AUPSecretPath
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    [IO.File]::WriteAllText($path, ([pscustomobject]$Store | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
}

function Set-AUPSecret {
    # Stores a key for the current user, encrypted with DPAPI (only this user on this machine
    # can read it back)
    param([Parameter(Mandatory)][ValidateScript({ $script:SecretNames -contains $_ })][string]$Name,
          [Parameter(Mandatory)][securestring]$Value)
    $store = Read-AUPSecretStore
    $store[$Name] = ConvertFrom-SecureString -SecureString $Value
    Write-AUPSecretStore $store
}

function Get-AUPSecret {
    # A stored key as plain text, or '' when none is stored or it cannot be decrypted (another
    # user's or machine's store)
    param([Parameter(Mandatory)][string]$Name)
    $store = Read-AUPSecretStore
    if (-not $store.ContainsKey($Name) -or -not $store[$Name]) { return '' }
    try {
        $secure = ConvertTo-SecureString -String $store[$Name]
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    }
    catch {
        return ''
    }
}

function Remove-AUPSecret {
    param([Parameter(Mandatory)][string]$Name)
    $store = Read-AUPSecretStore
    if ($store.ContainsKey($Name)) { $store.Remove($Name); Write-AUPSecretStore $store }
}

function Get-AUPSecretNames {
    # Names of the keys the tool uses, and whether the current user has stored each
    $store = Read-AUPSecretStore
    foreach ($name in $script:SecretNames) {
        [pscustomobject]@{ Name = $name; Stored = [bool]($store.ContainsKey($name) -and $store[$name]) }
    }
}

function Import-AUPSecrets {
    # Sets environment variables for this process from the user's stored keys, when they are
    # not set already. Returns the names that were loaded.
    # The SMTP and BIOS passwords are read where they are used, never put in the environment
    foreach ($name in @($script:SecretNames | Where-Object { $_ -notin 'SMTP_PASSWORD', 'BIOS_PASSWORD', 'BIOS_NEW_PASSWORD' })) {
        if ([Environment]::GetEnvironmentVariable($name)) { continue }
        $value = Get-AUPSecret -Name $name
        if ($value) { [Environment]::SetEnvironmentVariable($name, $value, 'Process'); $name }
    }
}

#endregion

#region Default data folder and per-user preferences

function Set-AUPUserPreference {
    # Writes one per-user value under HKCU\Software\AppUpdatePipeline (data folder, theme, grid
    # view). The key is created only when missing: New-Item -Force on an existing registry key
    # recreates it empty, which would drop the other values.
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    if (-not (Test-Path -Path $script:RegistryKey)) { New-Item -Path $script:RegistryKey | Out-Null }
    Set-ItemProperty -Path $script:RegistryKey -Name $Name -Value $Value
}

function Get-AUPDefaultDataPath {
    # The data folder this user chose (HKCU), or ''
    $value = (Get-ItemProperty -Path $script:RegistryKey -Name 'DataPath' -ErrorAction SilentlyContinue).DataPath
    return [string]$value
}

function Set-AUPDefaultDataPath {
    # Remembers a data folder for this user; '' forgets it
    param([AllowEmptyString()][string]$DataPath)
    if ($DataPath) {
        if (-not (Test-Path -LiteralPath $DataPath)) { throw "Data folder not found: $DataPath" }
        Set-AUPUserPreference -Name 'DataPath' -Value $DataPath
    }
    else {
        Remove-ItemProperty -Path $script:RegistryKey -Name 'DataPath' -ErrorAction SilentlyContinue
    }
}

#endregion
