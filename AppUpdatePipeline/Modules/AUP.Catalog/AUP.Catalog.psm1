<#
    AUP.Catalog - the persistent application catalog for AppUpdatePipeline.

    Files in the data folder (default AppUpdatePipeline\Data, or $env:AUP_DATA):
      catalog.json        one record per application: identity, lookup ids, ConfigMgr data, state
      catalog.json.bak    the previous catalog, kept on every save
      settings.json       defaults for architecture, search mode, sources, folders, review days
      audit.jsonl         one JSON line per action (import, check, new version, download, edit)

    The check and download stages reuse AUP.Sources and AUP.Download, so a catalog run behaves
    like Get-AppVersions1.ps1 and Save-AppInstallers.ps1, but the lookup results and states
    are kept between runs.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Shared\AUP.Shared.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Sources\AUP.Sources.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Download\AUP.Download.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Security\AUP.Security.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Analysis\AUP.Analysis.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Package\AUP.Package.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.ConfigMgr\AUP.ConfigMgr.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Test\AUP.Test.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Vulnerability\AUP.Vulnerability.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Notify\AUP.Notify.psd1')

$script:CatalogSchemaVersion = 1

# Per-app packaging overrides. Blank values fall back to the analysis.
$script:RecipeFields = [ordered]@{
    Format           = 'Auto'     # Auto (MSI: Plain, else PSADT), Plain, PSADT or PSADTNoConfig
    InstallArgs      = ''
    UninstallArgs    = ''
    UninstallCommand = ''
    CloseProcesses   = @()
    SuccessExitCodes = @()
    Transforms       = @()        # MSI transforms (.mst): full paths, or paths in the data folder
    PreInstall       = ''
    PostInstall      = ''
    PreUninstall     = ''
    PostUninstall    = ''
    Detection        = $null
}

# Recipe fields that can be set from CSV columns, in column order
$script:RecipeCsvFields = @('Format', 'InstallArgs', 'UninstallArgs', 'UninstallCommand', 'CloseProcesses', 'Transforms')

# Format names a CSV may use, to the stored value
$script:FormatNames = @{ auto = 'Auto'; plain = 'Plain'; psadt = 'PSADT'; psadtnoconfig = 'PSADTNoConfig'; 'psadt (no-config)' = 'PSADTNoConfig'; 'no-config' = 'PSADTNoConfig' }

$script:SecurityFields = [ordered]@{
    File             = ''
    Sha256           = ''
    Signature        = ''
    SignatureMessage = ''
    Signer           = ''
    Thumbprint       = ''
    TrustedSigner    = ''
    Verdict          = ''
    Reason           = ''
    LastScanned      = ''
    Override         = $null
}

$script:TestFields = [ordered]@{
    Status        = ''       # Running, Passed, Failed (test collection)
    Phase         = ''       # Install, Uninstall, Done
    ForVersion    = ''
    CMName        = ''
    Collection    = ''
    Started       = ''
    PhaseStarted  = ''
    AssignmentID  = ''       # the deployment of the current phase
    Devices       = @()      # Device, Install, Uninstall, Source
    Reason        = ''
    LabStatus     = ''       # Passed, Failed, Inconclusive (lab VMs)
    LabForVersion = ''
    LabResults    = @()      # Vm, Transport, Status, Reason, At
    PromotedVersion = ''
    PromotedTo    = ''
    PromotedAt    = ''
}

$script:VulnerabilityFields = [ordered]@{
    Cpe             = ''       # cpe:2.3:a:<vendor>:<product>:*:*:*:*:*:*:*:*
    CpeSource       = ''       # Manual, Csv, or how the seed matched
    Status          = ''       # Checked, NoCpe, Failed
    CheckedAt       = ''
    Source          = ''       # NVD or CVEDB
    DeployedVersion = ''
    LatestVersion   = ''
    DeployedCount   = $null    # CVEs affecting the deployed version
    LatestCount     = $null    # CVEs still affecting the latest version
    FixedCount      = $null    # CVEs the update fixes
    MaxCvss         = $null
    MaxEpss         = $null
    Kev             = $false   # a deployed-version CVE is on CISA's Known Exploited list
    KevIds          = @()
    Top             = @()      # up to 25 deployed-version CVEs: Id, Cvss, Severity, Epss, Kev
    Error           = ''
}

$script:ReminderFields = [ordered]@{
    LastSentAt      = ''
    LastSentVersion = ''       # the latest version the reminder was about
    LastReason      = ''
}

$script:ApprovalFields = [ordered]@{
    SwitchesConfirmed = $false
    SwitchKey         = ''
    ConfirmedBy       = ''
    ConfirmedAt       = ''
}

# Per-app fields that select and identify the version source, in input CSV column order
$script:LookupFields = @('Source', 'SourceId', 'Architecture', 'Type', 'Channel',
    'WinGetId', 'IdMatch', 'EvergreenName', 'EvergreenMatch', 'ChocolateyId', 'ChocolateyMatch',
    # The Web source (a vendor's own site), see Get-LatestFromWeb
    'WebUrl', 'WebVersion', 'WebVersionPattern', 'WebLinkPattern', 'WebUrlTemplate')

# Fields the automatic id lookup fills in, copied back to the catalog after a check
$script:IdLookupFields = @('WinGetId', 'IdMatch', 'EvergreenName', 'EvergreenMatch', 'ChocolateyId', 'ChocolateyMatch')

$script:StateFields = [ordered]@{
    Status              = ''
    LatestVersion       = ''
    LatestSource        = ''
    Candidates          = ''
    DownloadUrl         = ''
    LatestFirstSeen     = ''
    LastChecked         = ''
    LastError           = ''
    DownloadedVersion   = ''
    DownloadedFile      = ''
    DownloadMethod      = ''
    DownloadHashChecked = $false
    LastDownloaded      = ''
    DownloadError       = ''
    PackagedVersion     = ''
    PackagePath         = ''
    PackageFormat       = ''
    LastPackaged        = ''
    PackageError        = ''
    PublishedVersion    = ''
    PublishedName       = ''
    PublishedContent    = ''
    LastPublished       = ''
    PublishError        = ''
    PreviousPublishedName = ''
    SupersededName      = ''
}

$script:DefaultSettings = [ordered]@{
    DefaultArchitecture = 'x64'
    SearchMode          = 'FirstMatch'
    Sources             = @()
    NoIdLookup          = $false
    Scope               = 'machine'
    SkipHashCheck       = $false
    DownloadRoot        = ''
    ReportRoot          = ''
    PackageRoot         = ''
    SevenZipPath        = ''
    ReviewEveryDays     = 30
    SiteCode            = ''
    SiteServer          = ''
    # ConfigMgr publishing: blank or generic here; each environment sets its own values
    ContentShare           = ''
    ContentLocalPath       = ''
    ContentFolderPattern   = 'Applications\{Publisher}\{Name}\{Version}_{Arch}'
    DistributionPointGroup = ''
    TestCollection         = ''
    PromoteCollection      = ''
    AppNameTemplate        = '{Name} {Arch} {Version}'
    SupersedenceMode       = 'Manual'
    MsiDeploymentType      = 'WindowsInstaller'   # Plain MSI packages: WindowsInstaller (native msiexec deployment type) or Script (install.cmd)
    CMApplicationFolder    = ''
    EstimatedRuntimeMins   = 15
    MaximumRuntimeMins     = 60
    # Testing and promotion
    LabVms                 = @()          # @{ Name; Transport = WinRM|SSH; User; KeyFile; Port }
    TestWaitMinutes        = 30           # how long one Test run polls before leaving the test running
    TestPollSeconds        = 30
    TestPhaseTimeoutMinutes = 180         # an install or uninstall phase that takes longer fails
    UseClientChannel       = $true        # read and nudge test devices over WinRM when they answer
    PromotePurpose         = 'Available'  # Available or Required
    # Drivers hub
    DriverOs               = 'Windows11'
    DriverOsRelease        = '24H2'       # blank: the newest release a vendor has a pack for
    DriverSourceShare      = ''           # UNC for extracted drivers, e.g. \\server\Sources\DriverSources
    DriverPackageShare     = ''           # UNC for driver package content, e.g. \\server\Sources\DriverPackages
    DriverPackageMode      = 'DriverPackage'   # DriverPackage (drivers imported) or Package (standard package for DISM)
    DriverPackageNameTemplate = 'Drivers - {Make} {Model} - {Os} {OsRelease}'
    BiosPackageShare       = ''           # UNC for BIOS package content, e.g. \\server\Sources\BiosPackages
    BiosPackageNameTemplate = 'BIOS - {Vendor} - {Name} v{Version}'
    RetryCount             = 3            # retries after a timeout, dropped connection, HTTP 429 or 5xx (0 = none)
    RetryDelaySeconds      = 5            # first wait; each further wait doubles (a server's Retry-After wins)
    BiosPasswordCollection = ''           # device collection that gets the masked BIOS password variables
    # Shared mode: roles from AD groups (none set: everyone is Admin), and the lock
    AdminGroups            = @()
    OperatorGroups         = @()
    LockStaleMinutes       = 10           # a lock without a heartbeat for this long is taken over
    # CVE lookups
    CveCacheHours          = 24           # how long NVD, EPSS and KEV answers are reused
    # Reminders (optional: with no SmtpServer they are skipped and nothing else is affected)
    SmtpServer             = ''
    SmtpPort               = 25
    SmtpUseSsl             = $false
    SmtpFrom               = ''
    SmtpUser               = ''           # only for relays that need a login; password: Set-AUPSecret SMTP_PASSWORD
    ReminderTo             = @()
    ReminderIncludeKev     = $true        # list apps with a known exploited CVE at once, not only when overdue
}

#region Time and paths

function Get-AUPUtcNow {
    # Current UTC time. A separate function so tests can fix the clock.
    return [datetime]::UtcNow
}

function Format-AUPTime {
    param([datetime]$Time)
    return $Time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function ConvertFrom-AUPTime {
    # Parses a time written by Format-AUPTime. Returns $null for blank or unreadable text.
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $parsed = [datetime]::MinValue
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    if ([datetime]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) { return $parsed }
    return $null
}

function Get-AUPDataPath {
    # The data folder: -DataPath, then $env:AUP_DATA, then the folder this user chose
    # (Set-AUPDefaultDataPath, e.g. a shared folder), then AppUpdatePipeline\Data
    param([string]$DataPath)

    $path = if ($DataPath) { $DataPath }
            elseif ($env:AUP_DATA) { $env:AUP_DATA }
            elseif (Get-AUPDefaultDataPath) { Get-AUPDefaultDataPath }
            else { Join-Path $PSScriptRoot '..\..\Data' }
    return [IO.Path]::GetFullPath($path)
}

function Write-AUPJsonFile {
    # Writes UTF-8 without BOM through a temporary file, so a failed write never leaves a
    # truncated file. With -Backup the previous file is kept as <name>.bak.
    # A file with its own permissions (settings.json made Admin-only on a shared folder) is
    # rewritten in place instead: moving the temporary file over it would give it the folder's
    # inherited permissions, and File.Replace needs the right to change permissions, which the
    # role groups do not have. In that case the previous file is always kept as <name>.bak.
    param([string]$Path, [string]$Json, [switch]$Backup)

    $folder = Split-Path -Parent $Path
    if (-not (Test-Path $folder)) { New-Item -ItemType Directory -Force -Path $folder | Out-Null }

    $encoding = New-Object Text.UTF8Encoding($false)
    $temp = "$Path.tmp"
    # Writing the whole content once first catches a full disk before the real file is touched
    [IO.File]::WriteAllText($temp, $Json, $encoding)
    if (-not (Test-Path -LiteralPath $Path)) {
        Move-Item -LiteralPath $temp -Destination $Path -Force
        return
    }

    $acl = Get-Acl -LiteralPath $Path
    $ownPermissions = $acl.AreAccessRulesProtected -or @($acl.Access | Where-Object { -not $_.IsInherited }).Count -gt 0
    if ($Backup -or $ownPermissions) { Copy-Item -LiteralPath $Path -Destination "$Path.bak" -Force }
    if ($ownPermissions) {
        [IO.File]::WriteAllText($Path, $Json, $encoding)
        Remove-Item -LiteralPath $temp -Force
    }
    else {
        Move-Item -LiteralPath $temp -Destination $Path -Force
    }
}

#endregion

#region Settings

function Get-AUPSettings {
    # Returns the settings with defaults for anything settings.json does not set. Blank
    # DownloadRoot and ReportRoot resolve to Downloads and Reports in the data folder.
    param([string]$DataPath)

    $dataPath = Get-AUPDataPath $DataPath
    $settings = [ordered]@{}
    foreach ($key in $script:DefaultSettings.Keys) { $settings[$key] = $script:DefaultSettings[$key] }

    $path = Join-Path $dataPath 'settings.json'
    if (Test-Path $path) {
        try {
            $saved = Get-Content -Path $path -Raw | ConvertFrom-Json
        }
        catch {
            throw "settings.json is not valid JSON ($path): $($_.Exception.Message)"
        }
        foreach ($key in @($settings.Keys)) {
            if ($saved.PSObject.Properties[$key] -and $null -ne $saved.$key) { $settings[$key] = $saved.$key }
        }
    }

    $settings.Sources = @($settings.Sources | Where-Object { $_ })
    $settings.LabVms = @($settings.LabVms | Where-Object { $_ })
    $settings.AdminGroups = @($settings.AdminGroups | Where-Object { $_ })
    $settings.OperatorGroups = @($settings.OperatorGroups | Where-Object { $_ })
    $settings.ReminderTo = @($settings.ReminderTo | Where-Object { $_ })
    $settings['DataPath'] = $dataPath
    if (-not $settings.DownloadRoot) { $settings.DownloadRoot = Join-Path $dataPath 'Downloads' }
    if (-not $settings.ReportRoot)   { $settings.ReportRoot = Join-Path $dataPath 'Reports' }
    if (-not $settings.PackageRoot)  { $settings.PackageRoot = Join-Path $dataPath 'Packages' }
    return [pscustomobject]$settings
}

function Save-AUPSettings {
    # Saves the settings that differ from the defaults. Download and report folders inside the
    # data folder are saved blank so the data folder can be moved.
    param([Parameter(Mandatory)]$Settings)

    $dataPath = Get-AUPDataPath $Settings.DataPath
    $out = [ordered]@{}
    foreach ($key in $script:DefaultSettings.Keys) { $out[$key] = $Settings.$key }
    if ($out.DownloadRoot -eq (Join-Path $dataPath 'Downloads')) { $out.DownloadRoot = '' }
    if ($out.ReportRoot -eq (Join-Path $dataPath 'Reports'))     { $out.ReportRoot = '' }
    if ($out.PackageRoot -eq (Join-Path $dataPath 'Packages'))   { $out.PackageRoot = '' }
    $out.Sources = @($out.Sources)
    $out.LabVms = @($out.LabVms)
    $out.AdminGroups = @($out.AdminGroups)
    $out.OperatorGroups = @($out.OperatorGroups)
    $out.ReminderTo = @($out.ReminderTo)
    Assert-AUPCanWrite -DataPath $dataPath

    Write-AUPJsonFile -Path (Join-Path $dataPath 'settings.json') -Json ($out | ConvertTo-Json -Depth 5)
}

#endregion

#region Audit log

function Write-AUPAudit {
    # Appends one line to audit.jsonl in the data folder
    param([string]$DataPath, [Parameter(Mandatory)][string]$Action, [string]$AppId = '', [string]$Detail = '')

    $entry = [ordered]@{
        Time   = Format-AUPTime (Get-AUPUtcNow)
        User   = "$env:USERDOMAIN\$env:USERNAME"
        Action = $Action
        AppId  = $AppId
        Detail = $Detail
    }
    $dataPath = Get-AUPDataPath $DataPath
    if (-not (Test-Path $dataPath)) { New-Item -ItemType Directory -Force -Path $dataPath | Out-Null }
    $line = ($entry | ConvertTo-Json -Compress) + [Environment]::NewLine
    [IO.File]::AppendAllText((Join-Path $dataPath 'audit.jsonl'), $line, (New-Object Text.UTF8Encoding($false)))
}

function Get-AUPAuditLog {
    # Returns audit entries, newest last. -Last limits the count; -AppId filters.
    param([string]$DataPath, [int]$Last = 0, [string]$AppId)

    $path = Join-Path (Get-AUPDataPath $DataPath) 'audit.jsonl'
    if (-not (Test-Path $path)) { return }

    $entries = @(Get-Content -Path $path -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
    if ($AppId) { $entries = @($entries | Where-Object { $_.AppId -eq $AppId }) }
    if ($Last -gt 0) { $entries = @($entries | Select-Object -Last $Last) }
    $entries
}

#endregion

#region Questions (Help > FAQ)

# questions.jsonl in the data folder holds one JSON line per event: a question (Type Question)
# or an Admin's answer to one (Type Answer, same Id). Lines are only ever appended, so no lock is
# needed (a run can hold the lock for an hour) and a share can let Viewers add questions with
# append-only rights (Get-AUPDataFolderAclCommands) without letting them change earlier lines.
$script:QuestionMaxLength = 2000

function Add-AUPQuestionLine {
    # Appends one line, asking only for the right to append data
    param([Parameter(Mandatory)][string]$DataPath, [Parameter(Mandatory)]$Entry)
    $dataPath = Get-AUPDataPath $DataPath
    if (-not (Test-Path -LiteralPath $dataPath)) { throw "Data folder not found: $dataPath" }
    $path = Join-Path $dataPath 'questions.jsonl'
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes(($Entry | ConvertTo-Json -Compress) + [Environment]::NewLine)
    try {
        $stream = New-Object IO.FileStream($path, [IO.FileMode]::Append, [Security.AccessControl.FileSystemRights]::AppendData, [IO.FileShare]::ReadWrite, 4096, [IO.FileOptions]::None)
    }
    catch [UnauthorizedAccessException] {
        throw "Your account cannot add to $path. Ask an Admin to give your role append rights on it (see Get-AUPDataFolderAclCommands)."
    }
    try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
}

function Add-AUPQuestion {
    # Stores a question for an Admin to review; returns it. The text is trimmed and limited.
    param([string]$DataPath, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $clean = $Text.Trim()
    if (-not $clean) { throw 'Type a question first.' }
    if ($clean.Length -gt $script:QuestionMaxLength) { throw "A question can be at most $script:QuestionMaxLength characters ($($clean.Length) typed)." }
    $entry = [ordered]@{
        Type = 'Question'
        Id   = [guid]::NewGuid().ToString('N').Substring(0, 12)
        Time = Format-AUPTime (Get-AUPUtcNow)
        User = "$env:USERDOMAIN\$env:USERNAME"
        Text = $clean
    }
    Add-AUPQuestionLine -DataPath $DataPath -Entry $entry
    # The question file already records who asked; the audit line is a convenience, and a Viewer
    # may not be allowed to write audit.jsonl on a share
    try { Write-AUPAudit -DataPath $DataPath -Action 'Question' -Detail "Question $($entry.Id) submitted" } catch { }
    [pscustomobject]$entry
}

function Set-AUPQuestionAnswered {
    # Marks a question answered, with an optional answer that the asker can read in the GUI
    param([string]$DataPath, [Parameter(Mandatory)][string]$Id, [string]$Answer = '')
    $question = Get-AUPQuestions -DataPath $DataPath | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if (-not $question) { throw "Question $Id not found." }
    $clean = $Answer.Trim()
    if ($clean.Length -gt $script:QuestionMaxLength) { throw "An answer can be at most $script:QuestionMaxLength characters." }
    $entry = [ordered]@{
        Type = 'Answer'
        Id   = $Id
        Time = Format-AUPTime (Get-AUPUtcNow)
        User = "$env:USERDOMAIN\$env:USERNAME"
        Text = $clean
    }
    Add-AUPQuestionLine -DataPath $DataPath -Entry $entry
    try { Write-AUPAudit -DataPath $DataPath -Action 'QuestionAnswered' -Detail "Question $Id marked answered" } catch { }
}

function Get-AUPQuestions {
    # The questions, oldest first, each with Status Open or Answered and the latest answer.
    # Lines that are not valid JSON are skipped.
    param([string]$DataPath, [switch]$Open)
    $path = Join-Path (Get-AUPDataPath $DataPath) 'questions.jsonl'
    if (-not (Test-Path -LiteralPath $path)) { return }
    $questions = [ordered]@{}
    foreach ($line in [IO.File]::ReadAllLines($path, [Text.Encoding]::UTF8)) {
        if (-not $line.Trim()) { continue }
        try { $entry = $line | ConvertFrom-Json } catch { continue }
        if (-not $entry.Id) { continue }
        if ($entry.Type -eq 'Question' -and -not $questions.Contains([string]$entry.Id)) {
            $questions[[string]$entry.Id] = [pscustomobject][ordered]@{
                Id = [string]$entry.Id; Time = [string]$entry.Time; User = [string]$entry.User; Text = [string]$entry.Text
                Status = 'Open'; Answer = ''; AnsweredBy = ''; AnsweredTime = ''
            }
        }
        elseif ($entry.Type -eq 'Answer' -and $questions.Contains([string]$entry.Id)) {
            $question = $questions[[string]$entry.Id]
            $question.Status = 'Answered'
            $question.Answer = [string]$entry.Text
            $question.AnsweredBy = [string]$entry.User
            $question.AnsweredTime = [string]$entry.Time
        }
    }
    foreach ($question in $questions.Values) {
        if (-not $Open -or $question.Status -eq 'Open') { $question }
    }
}

#endregion

#region Records

function New-AUPAppRecord {
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$AppName, [string]$Publisher = '')

    $lookup = [ordered]@{}
    foreach ($field in $script:LookupFields) { $lookup[$field] = '' }
    $copy = {
        param($defaults)
        $section = [ordered]@{}
        foreach ($key in $defaults.Keys) {
            # A new empty array per record; 'if' as an expression would turn @() into $null
            if ($defaults[$key] -is [array]) { $section[$key] = @() } else { $section[$key] = $defaults[$key] }
        }
        [pscustomobject]$section
    }

    [pscustomobject][ordered]@{
        Id              = $Id
        AppName         = $AppName
        Publisher       = $Publisher
        Enabled         = $true
        Added           = Format-AUPTime (Get-AUPUtcNow)
        ReviewEveryDays = $null
        Lookup          = [pscustomobject]$lookup
        ConfigMgr       = [pscustomobject][ordered]@{ ApplicationName = ''; DeployedVersion = '' }
        State           = & $copy $script:StateFields
        Recipe          = & $copy $script:RecipeFields
        Security        = & $copy $script:SecurityFields
        Analysis        = $null
        Approvals       = & $copy $script:ApprovalFields
        Test            = & $copy $script:TestFields
        Vulnerability   = & $copy $script:VulnerabilityFields
        Reminder        = & $copy $script:ReminderFields
    }
}

function ConvertTo-AUPAppRecord {
    # Builds a complete record from one read from catalog.json. Fields added in later versions
    # get their defaults, and unknown fields are dropped.
    param([Parameter(Mandatory)]$InputObject)

    $record = New-AUPAppRecord -Id ([string]$InputObject.Id) -AppName ([string]$InputObject.AppName) -Publisher ([string]$InputObject.Publisher)
    foreach ($name in 'Enabled', 'Added', 'ReviewEveryDays') {
        if ($InputObject.PSObject.Properties[$name]) { $record.$name = $InputObject.$name }
    }
    foreach ($section in 'Lookup', 'ConfigMgr', 'State', 'Recipe', 'Security', 'Approvals', 'Test', 'Vulnerability', 'Reminder') {
        if (-not $InputObject.PSObject.Properties[$section]) { continue }
        $source = $InputObject.$section
        if (-not $source) { continue }
        foreach ($property in $record.$section.PSObject.Properties) {
            if ($source.PSObject.Properties[$property.Name] -and $null -ne $source.($property.Name)) {
                $value = $source.($property.Name)
                # JSON turns a one-item array into a scalar; keep list fields as arrays
                if ($property.Value -is [array]) { $value = @($value) }
                $record.$section.($property.Name) = $value
            }
        }
    }
    # The analysis is stored as the Analyze stage returned it
    if ($InputObject.PSObject.Properties['Analysis'] -and $InputObject.Analysis) { $record.Analysis = $InputObject.Analysis }
    return $record
}

function New-AUPAppId {
    # Short id from the name, e.g. "Notepad++ (64-bit)" becomes notepad-64-bit, made unique
    # -IdSet (a HashSet the caller keeps up to date) is the fast form for bulk imports
    param([string]$AppName, [string[]]$ExistingIds, [Collections.Generic.HashSet[string]]$IdSet)

    $slug = ($AppName.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
    if (-not $slug) { $slug = 'app' }
    $taken = if ($IdSet) { { param($candidate) $IdSet.Contains($candidate) } } else { { param($candidate) $ExistingIds -contains $candidate } }
    $id = $slug
    $n = 2
    while (& $taken $id) { $id = "$slug-$n"; $n++ }
    return $id
}

#endregion

#region Catalog load and save

function Get-AUPCatalog {
    # Loads catalog.json. Returns an empty catalog when the file does not exist yet.
    param([string]$DataPath)

    $dataPath = Get-AUPDataPath $DataPath
    $path = Join-Path $dataPath 'catalog.json'
    $apps = New-Object System.Collections.Generic.List[object]
    $text = ''

    if (Test-Path $path) {
        try {
            $text = [IO.File]::ReadAllText($path)
            $saved = $text | ConvertFrom-Json
        }
        catch {
            throw "catalog.json is not valid JSON ($path): $($_.Exception.Message). The previous version is in catalog.json.bak."
        }
        if ($saved.SchemaVersion -gt $script:CatalogSchemaVersion) {
            throw "catalog.json uses schema $($saved.SchemaVersion); this version of AppUpdatePipeline reads up to $script:CatalogSchemaVersion."
        }
        foreach ($item in @($saved.Apps)) {
            if ($item) { $apps.Add((ConvertTo-AUPAppRecord $item)) }
        }
    }

    # LoadedHash lets Save-AUPCatalog notice a catalog someone else saved in the meantime
    # IgnoredKeys: the ignore list (ignore.json), kept apart from the catalog so it survives a
    # deleted or rebuilt catalog
    $ignored = (Get-AUPIgnoreList -DataPath $dataPath).Keys
    [pscustomobject]@{ DataPath = $dataPath; Path = $path; Apps = $apps; LoadedHash = (Get-AUPTextHash $text); IgnoredKeys = $ignored }
}

#endregion

#region Ignore list

function Get-AUPIgnoreKey {
    # The key an app is ignored by: its name without versions, architecture and installer
    # wording, letters and digits only. "Contoso Timesheet 3.2 (x64)" and "Contoso Timesheet 3.3"
    # share the key, so an ignored app stays ignored when the next version is imported.
    param([string]$AppName)
    $key = ConvertTo-MatchKey (Get-SearchName $AppName)
    if (-not $key) { $key = ConvertTo-MatchKey $AppName }
    return $key
}

function Get-AUPIgnoreList {
    # Loads ignore.json from the data folder: Entries (Key, Name, Added, By, Reason) and Keys
    # (a case-insensitive set). Returns an empty list when the file does not exist.
    param([string]$DataPath)

    $dataPath = Get-AUPDataPath $DataPath
    $path = Join-Path $dataPath 'ignore.json'
    $entries = New-Object System.Collections.Generic.List[object]
    $keys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $text = ''
    if (Test-Path -LiteralPath $path) {
        try {
            $text = [IO.File]::ReadAllText($path)
            $saved = $text | ConvertFrom-Json
        }
        catch { throw "ignore.json is not valid JSON ($path): $($_.Exception.Message). The previous version is in ignore.json.bak." }
        foreach ($item in @($saved.Apps)) {
            if (-not $item -or -not $item.Key) { continue }
            if ($keys.Add([string]$item.Key)) {
                $entries.Add([pscustomobject][ordered]@{ Key = [string]$item.Key; Name = [string]$item.Name; Added = [string]$item.Added; By = [string]$item.By; Reason = [string]$item.Reason })
            }
        }
    }
    [pscustomobject]@{ DataPath = $dataPath; Path = $path; Entries = $entries; Keys = $keys; LoadedHash = (Get-AUPTextHash $text) }
}

function Save-AUPIgnoreList {
    # Saves ignore.json with the same protections as the catalog: refused under another user's
    # lock or when the file changed since it was loaded; the previous file is kept as .bak
    param([Parameter(Mandatory)]$List)

    Assert-AUPCanWrite -DataPath $List.DataPath
    $onDisk = if (Test-Path -LiteralPath $List.Path) { Get-AUPTextHash ([IO.File]::ReadAllText($List.Path)) } else { '' }
    if ($onDisk -ne $List.LoadedHash) { throw "ignore.json was changed by someone else since it was loaded ($($List.Path)); nothing was saved. Reload and repeat the change." }
    $document = [ordered]@{
        SchemaVersion = 1
        Saved         = Format-AUPTime (Get-AUPUtcNow)
        Apps          = [object[]]@($List.Entries | Sort-Object Key)
    }
    $json = $document | ConvertTo-Json -Depth 5
    Write-AUPJsonFile -Path $List.Path -Json $json -Backup
    $List.LoadedHash = Get-AUPTextHash $json
}

function Test-AUPAppIgnored {
    # $true when the app's name is on the catalog's ignore list
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)]$App)
    if (-not $Catalog.PSObject.Properties['IgnoredKeys'] -or -not $Catalog.IgnoredKeys) { return $false }
    return $Catalog.IgnoredKeys.Contains((Get-AUPIgnoreKey $App.AppName))
}

function Set-AUPCatalogScope {
    # Limits this run to the apps matching -AppFilter (ids or names, wildcards allowed), e.g.
    # the apps visible in the window's filtered grid. Unlike -AppName it only narrows the run:
    # stages still skip apps that are up to date. Nothing is saved.
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string[]]$AppFilter)
    $ids = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($app in Get-AUPCatalogApp -Catalog $Catalog -Name $AppFilter) { [void]$ids.Add($app.Id) }
    if ($Catalog.PSObject.Properties['ScopeIds']) { $Catalog.ScopeIds = $ids }
    else { $Catalog | Add-Member -NotePropertyName ScopeIds -NotePropertyValue $ids }
    return $ids.Count
}

function Test-AUPAppInScope {
    # $false for ignored apps and for apps outside the run's scope (Set-AUPCatalogScope)
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)]$App)
    if (Test-AUPAppIgnored -Catalog $Catalog -App $App) { return $false }
    if ($Catalog.PSObject.Properties['ScopeIds'] -and $null -ne $Catalog.ScopeIds) { return $Catalog.ScopeIds.Contains([string]$App.Id) }
    return $true
}

function Set-AUPAppIgnored {
    # Adds the apps with ids -Id to the ignore list (or removes them with -Ignored $false).
    # Ignored apps stay in the catalog with their history but are hidden, skipped by every
    # stage, and not added again by imports. Returns the number of apps whose state changed.
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string[]]$Id, [bool]$Ignored = $true, [string]$Reason = '')

    $list = Get-AUPIgnoreList -DataPath $Catalog.DataPath
    $changed = 0
    foreach ($appId in $Id) {
        $app = $Catalog.Apps | Where-Object { $_.Id -eq $appId } | Select-Object -First 1
        if (-not $app) { throw "App '$appId' is not in the catalog." }
        $key = Get-AUPIgnoreKey $app.AppName
        if ($Ignored) {
            if (-not $list.Keys.Add($key)) { continue }
            $list.Entries.Add([pscustomobject][ordered]@{ Key = $key; Name = $app.AppName; Added = Format-AUPTime (Get-AUPUtcNow); By = "$env:USERDOMAIN\$env:USERNAME"; Reason = $Reason })
        }
        else {
            if (-not $list.Keys.Remove($key)) { continue }
            foreach ($entry in @($list.Entries | Where-Object { $_.Key -eq $key })) { [void]$list.Entries.Remove($entry) }
        }
        $changed++
        $detail = if ($Ignored) { "Ignored (key $key)$(if ($Reason) { ": $Reason" })" } else { "No longer ignored (key $key)" }
        Write-AUPAudit -DataPath $Catalog.DataPath -Action $(if ($Ignored) { 'Ignore' } else { 'Unignore' }) -AppId $app.Id -Detail $detail
    }
    if ($changed) { Save-AUPIgnoreList $list }
    if ($Catalog.PSObject.Properties['IgnoredKeys']) { $Catalog.IgnoredKeys = $list.Keys }
    else { $Catalog | Add-Member -NotePropertyName IgnoredKeys -NotePropertyValue $list.Keys }
    return $changed
}

#endregion

#region Catalog save

function Get-AUPTextHash {
    param([string]$Text)
    if (-not $Text) { return '' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Save-AUPCatalog {
    # Saves the catalog. Refuses, without writing, when another user's live lock is on the data
    # folder, or when catalog.json changed on disk since this catalog was loaded or last saved
    # (someone else saved it): reload and repeat the change, so no one's edit is lost.
    param([Parameter(Mandatory)]$Catalog)

    Assert-AUPCanWrite -DataPath $Catalog.DataPath
    if ($Catalog.PSObject.Properties['LoadedHash']) {
        $onDisk = if (Test-Path -LiteralPath $Catalog.Path) { Get-AUPTextHash ([IO.File]::ReadAllText($Catalog.Path)) } else { '' }
        if ($onDisk -ne $Catalog.LoadedHash) {
            throw "catalog.json was changed by someone else since it was loaded ($($Catalog.Path)); nothing was saved. Reload the catalog and repeat the change."
        }
    }

    # ToArray(), not @(): in Windows PowerShell 5.1, @() on a generic List inside a hashtable
    # literal fails with "Argument types do not match"
    $document = [ordered]@{
        SchemaVersion = $script:CatalogSchemaVersion
        Saved         = Format-AUPTime (Get-AUPUtcNow)
        Apps          = [object[]]$Catalog.Apps.ToArray()
    }
    $json = $document | ConvertTo-Json -Depth 10
    try {
        Write-AUPJsonFile -Path $Catalog.Path -Json $json -Backup
    }
    catch {
        # throw stops the caller's script, so later stages never run on an unsaved catalog
        throw "Could not save the catalog to $($Catalog.Path): $($_.Exception.Message)"
    }
    if ($Catalog.PSObject.Properties['LoadedHash']) { $Catalog.LoadedHash = Get-AUPTextHash $json }
}

function Get-AUPCatalogApp {
    # Returns apps whose Id or AppName matches any -Name pattern (wildcards allowed).
    # Without -Name returns every app. -EnabledOnly leaves out disabled and ignored apps, and
    # apps outside the run's scope (Set-AUPCatalogScope).
    param([Parameter(Mandatory)]$Catalog, [string[]]$Name, [switch]$EnabledOnly)

    foreach ($app in $Catalog.Apps) {
        if ($EnabledOnly -and (-not $app.Enabled -or -not (Test-AUPAppInScope -Catalog $Catalog -App $app))) { continue }
        if ($Name) {
            $hit = $false
            foreach ($pattern in $Name) {
                if ($app.Id -like $pattern -or $app.AppName -like $pattern) { $hit = $true; break }
            }
            if (-not $hit) { continue }
        }
        $app
    }
}

function Find-AUPCatalogMatch {
    # Finds the record an import row belongs to: by Id, then ConfigMgr application name, then AppName
    param([Parameter(Mandatory)]$Catalog, [string]$Id, [string]$AppName)

    if ($Id) {
        $hit = $Catalog.Apps | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    $hit = $Catalog.Apps | Where-Object { $_.ConfigMgr.ApplicationName -and $_.ConfigMgr.ApplicationName -eq $AppName } | Select-Object -First 1
    if ($hit) { return $hit }
    return ($Catalog.Apps | Where-Object { $_.AppName -eq $AppName } | Select-Object -First 1)
}

#endregion

#region Import and edit

function Update-AUPStatusFromVersions {
    # Recomputes Status after the deployed version changes, when the last check found a version
    param($App)

    if ($App.State.LatestVersion -and $App.State.Status -in @('UpdateAvailable', 'UpToDate', 'Unknown')) {
        $App.State.Status = Compare-AppVersion -Installed $App.ConfigMgr.DeployedVersion -Latest $App.State.LatestVersion
    }
}

function Import-AUPCatalogRows {
    # Merges input rows into the catalog. Rows use the Get-AppVersions1.ps1 CSV columns
    # (AppName or Application, Publisher, InstalledVersion, Source, SourceId, ...), plus
    # optional Id and Enabled. Blank values never clear what the catalog already has.
    # -Origin ConfigMgr also records the ConfigMgr application name.
    # Returns Added, Updated and Unchanged counts. Call Save-AUPCatalog afterwards.
    param([Parameter(Mandatory)]$Catalog, $Rows, [ValidateSet('Csv', 'ConfigMgr')][string]$Origin = 'Csv', [string]$Label = '')

    $added = 0; $updated = 0; $unchanged = 0; $ignored = 0; $excludeChanges = 0
    $ignoreList = Get-AUPIgnoreList -DataPath $Catalog.DataPath

    # Indexes of the catalog, so each row is matched without scanning every app (a full import
    # of thousands of apps was quadratic). Same rules as Find-AUPCatalogMatch: by Id, then
    # ConfigMgr application name, then AppName; the first app wins. Keys are case-insensitive.
    $byId = @{}; $byConfigMgr = @{}; $byName = @{}
    $ids = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $addToIndex = {
        param($record)
        [void]$ids.Add([string]$record.Id)
        if ($record.Id -and -not $byId.ContainsKey($record.Id)) { $byId[$record.Id] = $record }
        $cmName = [string]$record.ConfigMgr.ApplicationName
        if ($cmName -and -not $byConfigMgr.ContainsKey($cmName)) { $byConfigMgr[$cmName] = $record }
        if ($record.AppName -and -not $byName.ContainsKey($record.AppName)) { $byName[$record.AppName] = $record }
    }
    foreach ($existing in $Catalog.Apps) { & $addToIndex $existing }

    foreach ($row in @($Rows)) {
        $value = { param($name) if ($row.PSObject.Properties[$name]) { [string]$row.$name } else { '' } }

        $appName = & $value 'AppName'
        # UpdateStatus and UpdatesRequired reports name the app in Application, and their Source
        # column is the source that answered, not one chosen by hand, so it is not imported
        $isReport = -not $appName -and $row.PSObject.Properties['Application']
        if ($isReport) { $appName = & $value 'Application' }
        if (-not $appName) { continue }

        $rowId = & $value 'Id'
        $app = if ($rowId -and $byId.ContainsKey($rowId)) { $byId[$rowId] }
               elseif ($byConfigMgr.ContainsKey($appName)) { $byConfigMgr[$appName] }
               elseif ($byName.ContainsKey($appName)) { $byName[$appName] }
               else { $null }
        $isNew = -not $app
        # Exclude column (as Export writes it): TRUE puts the app on the ignore list, FALSE takes
        # it off; blank leaves it as it is
        $exclude = & $value 'Exclude'
        if ($exclude -match '^(?i)(true|false|yes|no|1|0)$') {
            $key = Get-AUPIgnoreKey $appName
            if ($exclude -match '^(?i)(true|yes|1)$') {
                if ($ignoreList.Keys.Add($key)) {
                    $ignoreList.Entries.Add([pscustomobject][ordered]@{ Key = $key; Name = $appName; Added = Format-AUPTime (Get-AUPUtcNow); By = "$env:USERDOMAIN\$env:USERNAME"; Reason = "Exclude column of $Origin import $Label".Trim() })
                    $excludeChanges++
                    Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Ignore' -AppId $(if ($app) { $app.Id } else { '' }) -Detail "Excluded by the Exclude column of $Origin import $Label (key $key)".Trim()
                }
            }
            elseif ($ignoreList.Keys.Remove($key)) {
                foreach ($entry in @($ignoreList.Entries | Where-Object { $_.Key -eq $key })) { [void]$ignoreList.Entries.Remove($entry) }
                $excludeChanges++
                Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Unignore' -AppId $(if ($app) { $app.Id } else { '' }) -Detail "Included again by the Exclude column of $Origin import $Label (key $key)".Trim()
            }
        }
        # Apps on the ignore list are not added; one already in the catalog is still updated (and stays hidden)
        if ($isNew -and $ignoreList.Keys.Contains((Get-AUPIgnoreKey $appName))) { $ignored++; continue }
        if ($isNew) {
            $id = New-AUPAppId -AppName $appName -IdSet $ids
            $app = New-AUPAppRecord -Id $id -AppName $appName
            $Catalog.Apps.Add($app)
        }
        $before = $app | ConvertTo-Json -Depth 5 -Compress

        if ($Origin -eq 'ConfigMgr') { $app.ConfigMgr.ApplicationName = $appName }
        & $addToIndex $app
        $publisher = & $value 'Publisher'
        if ($publisher) { $app.Publisher = $publisher }
        $installed = & $value 'InstalledVersion'
        if ($installed) { $app.ConfigMgr.DeployedVersion = $installed }
        foreach ($field in $script:LookupFields) {
            if ($isReport -and $field -eq 'Source') { continue }
            $text = & $value $field
            if ($text) { $app.Lookup.$field = $text }
        }
        foreach ($field in $script:RecipeCsvFields) {
            $text = & $value $field
            if (-not $text) { continue }
            switch ($field) {
                'CloseProcesses' { $app.Recipe.CloseProcesses = @(ConvertTo-AUPStringArray $text) }
                'Transforms' { $app.Recipe.Transforms = @(ConvertTo-AUPStringArray $text) }
                'Format' {
                    $canonical = $script:FormatNames[$text.Trim().ToLower()]
                    if ($canonical) { $app.Recipe.Format = $canonical }
                    else { Write-AUPLog "$appName`: Format '$text' ignored; use Auto, Plain, PSADT or PSADT (no-config)" 'WARN' }
                }
                default { $app.Recipe.$field = $text }
            }
        }
        $cpe = & $value 'Cpe'
        if ($cpe) {
            if ($cpe -notmatch '^cpe:2\.3:[aho]:') { Write-AUPLog "$appName`: Cpe '$cpe' ignored; use a CPE 2.3 name such as cpe:2.3:a:vendor:product:*:*:*:*:*:*:*:*" 'WARN' }
            elseif ($app.Vulnerability.Cpe -ne $cpe) { $app.Vulnerability.Cpe = $cpe; $app.Vulnerability.CpeSource = 'Csv' }
        }
        $webProblems = @(Test-AUPWebSettings $app.Lookup)
        if ($webProblems) { Write-AUPLog "$appName`: Web source settings will fail until fixed: $($webProblems -join ' ')" 'WARN' }
        $enabled = & $value 'Enabled'
        if ($enabled -match '^(?i)(true|false|yes|no|1|0)$') { $app.Enabled = $enabled -match '^(?i)(true|yes|1)$' }

        Update-AUPStatusFromVersions $app

        if ($isNew) {
            $added++
            Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Added' -AppId $app.Id -Detail "From $Origin import$(if ($Label) { " $Label" })"
        }
        elseif (($app | ConvertTo-Json -Depth 5 -Compress) -ne $before) { $updated++ }
        else { $unchanged++ }
    }

    if ($excludeChanges) {
        Save-AUPIgnoreList $ignoreList
        if ($Catalog.PSObject.Properties['IgnoredKeys']) { $Catalog.IgnoredKeys = $ignoreList.Keys }
        else { $Catalog | Add-Member -NotePropertyName IgnoredKeys -NotePropertyValue $ignoreList.Keys }
    }
    $summary = [pscustomobject]@{ Added = $added; Updated = $updated; Unchanged = $unchanged; Ignored = $ignored; ExcludeChanges = $excludeChanges }
    Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Import' -Detail ("$Origin $Label".Trim() + ": $added added, $updated updated, $unchanged unchanged$(if ($ignored) { ", $ignored ignored" })")
    return $summary
}

function Set-AUPCatalogApp {
    # Changes settings of one app. Only the parameters given are changed; pass '' to clear a
    # lookup field. Call Save-AUPCatalog afterwards.
    param(
        [Parameter(Mandatory)]$Catalog,
        [Parameter(Mandatory)][string]$Id,
        [string]$AppName, [string]$Publisher, [bool]$Enabled,
        [ValidateSet('', 'Evergreen', 'Nevergreen', 'WinGet', 'MSStore', 'WinGetRepo', 'Chocolatey', 'GitHub', 'Scoop', 'Web')]
        [string]$Source,
        [string]$SourceId, [string]$Architecture, [string]$Type, [string]$Channel,
        [string]$WinGetId, [string]$EvergreenName, [string]$ChocolateyId,
        [string]$WebUrl, [string]$WebVersion, [string]$WebVersionPattern, [string]$WebLinkPattern, [string]$WebUrlTemplate,
        [string]$DeployedVersion, [Nullable[int]]$ReviewEveryDays,
        [string]$Cpe
    )

    $app = $Catalog.Apps | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if (-not $app) { throw "No app with Id '$Id' in the catalog." }

    $changes = @()
    foreach ($name in 'AppName', 'Publisher', 'Enabled', 'ReviewEveryDays') {
        if ($PSBoundParameters.ContainsKey($name)) { $app.$name = $PSBoundParameters[$name]; $changes += "$name=$($PSBoundParameters[$name])" }
    }
    # Web settings are checked together, as they would be after the change
    $webNames = @('WebUrl', 'WebVersion', 'WebVersionPattern', 'WebLinkPattern', 'WebUrlTemplate')
    if (@($webNames | Where-Object { $PSBoundParameters.ContainsKey($_) }).Count) {
        $proposed = $app.Lookup.PSObject.Copy()
        foreach ($name in $webNames) { if ($PSBoundParameters.ContainsKey($name)) { $proposed.$name = $PSBoundParameters[$name] } }
        $problems = @(Test-AUPWebSettings $proposed)
        if ($problems) { throw "Web source for $($app.AppName): $($problems -join ' ')" }
    }
    foreach ($name in @('Source', 'SourceId', 'Architecture', 'Type', 'Channel', 'WinGetId', 'EvergreenName', 'ChocolateyId') + $webNames) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $app.Lookup.$name = $PSBoundParameters[$name]
            $changes += "$name=$($PSBoundParameters[$name])"
            # A hand-set id replaces the automatic match note
            $matchField = @{ WinGetId = 'IdMatch'; EvergreenName = 'EvergreenMatch'; ChocolateyId = 'ChocolateyMatch' }[$name]
            if ($matchField) { $app.Lookup.$matchField = if ($PSBoundParameters[$name]) { 'Set by hand' } else { '' } }
        }
    }
    if ($PSBoundParameters.ContainsKey('DeployedVersion')) {
        $app.ConfigMgr.DeployedVersion = $DeployedVersion
        $changes += "DeployedVersion=$DeployedVersion"
        Update-AUPStatusFromVersions $app
    }

    if ($PSBoundParameters.ContainsKey('Cpe')) {
        if ($Cpe -and $Cpe -notmatch '^cpe:2\.3:[aho]:') { throw "'$Cpe' is not a CPE 2.3 name, e.g. cpe:2.3:a:vendor:product:*:*:*:*:*:*:*:*" }
        $app.Vulnerability.Cpe = $Cpe
        $app.Vulnerability.CpeSource = if ($Cpe) { 'Manual' } else { '' }
        $changes += "Cpe=$Cpe"
    }

    if ($changes) { Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Edit' -AppId $Id -Detail ($changes -join '; ') }
    return $app
}

function Set-AUPAppRecipe {
    # Changes an app's packaging recipe. Only the parameters given are changed; pass '' (or @()
    # for lists, $null for Detection) to go back to the analysed value. Changing anything that
    # the switch confirmation covers clears it at the next Analyze or Package.
    # Call Save-AUPCatalog afterwards.
    param(
        [Parameter(Mandatory)]$Catalog,
        [Parameter(Mandatory)][string]$Id,
        [ValidateSet('Auto', 'Plain', 'PSADT', 'PSADTNoConfig')][string]$Format,
        [string]$InstallArgs, [string]$UninstallArgs, [string]$UninstallCommand,
        [string[]]$CloseProcesses, [int[]]$SuccessExitCodes, [string[]]$Transforms,
        [string]$PreInstall, [string]$PostInstall, [string]$PreUninstall, [string]$PostUninstall,
        $Detection
    )

    $app = $Catalog.Apps | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if (-not $app) { throw "No app with Id '$Id' in the catalog." }

    $changes = @()
    foreach ($name in @($PSBoundParameters.Keys | Where-Object { $_ -notin 'Catalog', 'Id' })) {
        $value = $PSBoundParameters[$name]
        if ($name -in 'CloseProcesses', 'Transforms') { $value = @(ConvertTo-AUPStringArray $value) }
        elseif ($name -eq 'SuccessExitCodes') { $value = @($value) }
        elseif ($name -eq 'Detection' -and $value -is [hashtable]) { $value = [pscustomobject]$value }
        $app.Recipe.$name = $value
        $shown = if ($value -is [array]) { $value -join ';' } elseif ($value -is [pscustomobject]) { $value | ConvertTo-Json -Compress } else { $value }
        $changes += "$name=$shown"
    }
    if ($changes) { Write-AUPAudit -DataPath $Catalog.DataPath -Action 'RecipeEdit' -AppId $Id -Detail ($changes -join '; ') }
    return $app
}

function Remove-AUPCatalogApp {
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$Id)

    $app = $Catalog.Apps | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if (-not $app) { throw "No app with Id '$Id' in the catalog." }
    [void]$Catalog.Apps.Remove($app)
    Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Removed' -AppId $Id -Detail $app.AppName
}

function Export-AUPCatalogCsv {
    # Writes the catalog in the input CSV layout, so it can be edited and imported again
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$Path)

    $rows = foreach ($app in $Catalog.Apps) {
        $row = [ordered]@{
            Id               = $app.Id
            AppName          = $app.AppName
            Publisher        = $app.Publisher
            InstalledVersion = $app.ConfigMgr.DeployedVersion
        }
        foreach ($field in $script:LookupFields) { $row[$field] = $app.Lookup.$field }
        foreach ($field in $script:RecipeCsvFields) {
            $row[$field] = if ($field -in 'CloseProcesses', 'Transforms') { @($app.Recipe.$field) -join ';' } else { $app.Recipe.$field }
        }
        $row['Cpe'] = $app.Vulnerability.Cpe
        $row['Enabled'] = $app.Enabled
        # TRUE for excluded apps; type TRUE (or FALSE) here and import the file to change it
        $row['Exclude'] = if (Test-AUPAppIgnored -Catalog $Catalog -App $app) { 'TRUE' } else { '' }
        [pscustomobject]$row
    }
    @($rows) | Export-Csv -Path $Path -NoTypeInformation
}

#endregion

#region Check

function ConvertTo-AUPCheckRow {
    # The input row AUP.Sources expects, built from a catalog record
    param([Parameter(Mandatory)]$App)

    $row = [ordered]@{
        AppName          = $App.AppName
        Publisher        = $App.Publisher
        InstalledVersion = $App.ConfigMgr.DeployedVersion
    }
    foreach ($field in $script:LookupFields) { $row[$field] = [string]$App.Lookup.$field }
    return [pscustomobject]$row
}

function Update-AUPAppCheckState {
    # Stores a check result on the record. LatestVersion keeps the last version found when a
    # check finds none, while Status and LastError show what the check returned.
    # Returns $true when a new latest version appeared.
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)]$Result, [datetime]$Now = (Get-AUPUtcNow))

    $state = $App.State
    $state.Status = [string]$Result.Status
    $state.LastChecked = Format-AUPTime $Now
    $state.LastError = [string]$Result.Error
    $state.Candidates = [string]$Result.Candidates

    $newVersion = $false
    if ($Result.LatestVersion) {
        if ([string]$Result.LatestVersion -ne $state.LatestVersion) {
            $state.LatestFirstSeen = Format-AUPTime $Now
            $newVersion = $true
        }
        $state.LatestVersion = [string]$Result.LatestVersion
        $state.LatestSource = [string]$Result.Source
        $state.DownloadUrl = [string]$Result.DownloadUrl
    }
    return $newVersion
}

function Get-AUPCheckAuditDetail {
    # The audit text for one app's check result, or '' when the status and error are the same as
    # before (so a daily check of thousands of unchanged apps does not flood the audit log).
    param([Parameter(Mandatory)]$App, [string]$PreviousStatus, [string]$PreviousError)

    $state = $App.State
    if ([string]$state.Status -eq $PreviousStatus -and [string]$state.LastError -eq $PreviousError) { return '' }
    $detail = "$($state.Status)$(if ($PreviousStatus) { " (was $PreviousStatus)" } else { ' (first check)' })"
    $detail += ": deployed $(if ($App.ConfigMgr.DeployedVersion) { $App.ConfigMgr.DeployedVersion } else { 'unknown' })"
    if ($state.LatestVersion) { $detail += ", latest $($state.LatestVersion) from $($state.LatestSource)" }
    if ($state.LastError) { $detail += "; $($state.LastError)" }
    return $detail
}

function Invoke-AUPCatalogCheck {
    # Looks up the latest version of each enabled app (or those matching -AppName), stores the
    # results and the automatic id lookups in the catalog, saves it, and writes the usual
    # UpdateStatus, UpdatesRequired and UpdateReport files to -ReportDirectory.
    param(
        [Parameter(Mandatory)]$Catalog,
        [string[]]$AppName,
        [string]$DefaultArchitecture = 'x64',
        [string]$SearchMode = 'FirstMatch',
        [string[]]$Sources,
        [switch]$NoIdLookup,
        [string]$ReportDirectory
    )

    $apps = @(Get-AUPCatalogApp -Catalog $Catalog -Name $AppName -EnabledOnly)
    if ($apps.Count -eq 0) {
        Write-AUPLog 'No enabled apps in the catalog match. Import apps first, or check -AppName.' 'WARN'
        return
    }
    $rows = @($apps | ForEach-Object { ConvertTo-AUPCheckRow $_ })

    $usedSources = Get-UsedSources -Rows $rows -Sources $Sources -NoIdLookup $NoIdLookup.IsPresent
    Write-AUPLog "Checking prerequisites for: $($usedSources -join ', ')"
    Initialize-Prerequisites -UsedSources $usedSources -IdLookup (-not $NoIdLookup)
    Initialize-LookupColumns -Rows $rows

    if (-not $NoIdLookup) {
        Invoke-IdLookup -Rows $rows -UsedSources $usedSources -Sources $Sources
        for ($i = 0; $i -lt $apps.Count; $i++) {
            foreach ($field in $script:IdLookupFields) { $apps[$i].Lookup.$field = [string]$rows[$i].$field }
        }
        Save-AUPCatalog $Catalog
    }

    Write-AUPLog "Checking $($apps.Count) application(s) using $SearchMode mode"
    $results = @()
    $newVersions = 0
    for ($i = 0; $i -lt $apps.Count; $i++) {
        Write-AUPProgress -Activity 'Check' -Index ($i + 1) -Count $apps.Count -Item $apps[$i].AppName
        $result = Invoke-AppVersionCheck -Row $rows[$i] -DefaultArchitecture $DefaultArchitecture -SearchMode $SearchMode -Sources $Sources
        if (-not $result) { continue }
        $results += $result

        $previous = $apps[$i].State.LatestVersion
        $previousStatus = [string]$apps[$i].State.Status
        $previousError = [string]$apps[$i].State.LastError
        if (Update-AUPAppCheckState -App $apps[$i] -Result $result) {
            $newVersions++
            $detail = if ($previous) { "$previous -> $($result.LatestVersion) from $($result.Source)" } else { "$($result.LatestVersion) from $($result.Source)" }
            Write-AUPAudit -DataPath $Catalog.DataPath -Action 'NewVersion' -AppId $apps[$i].Id -Detail $detail
        }
        $checkDetail = Get-AUPCheckAuditDetail -App $apps[$i] -PreviousStatus $previousStatus -PreviousError $previousError
        if ($checkDetail) { Write-AUPAudit -DataPath $Catalog.DataPath -Action 'CheckResult' -AppId $apps[$i].Id -Detail $checkDetail }
        Save-AUPCatalog $Catalog   # checkpoint: a stopped run keeps the apps it finished
    }
    Write-AUPProgress -Activity 'Check' -Completed
    Save-AUPCatalog $Catalog

    $report = $null
    if ($ReportDirectory) {
        New-Item -ItemType Directory -Force -Path $ReportDirectory | Out-Null
        $report = Export-UpdateReport -Results $results -OutputDirectory $ReportDirectory -Stamp (Get-AUPTimestamp) -SearchMode $SearchMode
    }

    $updates = @($results | Where-Object { $_.Status -eq 'UpdateAvailable' }).Count
    Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Check' -Detail "$($results.Count) checked, $updates update(s) available, $newVersions new version(s), $SearchMode mode"
    Write-AUPLog "Check done. $updates update(s) available, $newVersions new version(s) since the last check."

    [pscustomobject]@{ Results = $results; Report = $report }
}

#endregion

#region Download

function Get-AUPDownloadCandidates {
    # Apps to download: enabled, with a newer version than deployed, not yet downloaded at
    # that version. With -AppName any matching app with a known latest version qualifies.
    param([Parameter(Mandatory)]$Catalog, [string[]]$AppName, [switch]$Force)

    foreach ($app in Get-AUPCatalogApp -Catalog $Catalog -Name $AppName -EnabledOnly) {
        if (-not $app.State.LatestVersion) { continue }
        if (-not $AppName -and $app.State.Status -ne 'UpdateAvailable') { continue }
        if (-not $Force -and $app.State.DownloadedVersion -eq $app.State.LatestVersion -and
            $app.State.DownloadedFile -and (Test-Path $app.State.DownloadedFile)) { continue }
        $app
    }
}

function Update-AUPAppDownloadState {
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)]$Result, [datetime]$Now = (Get-AUPUtcNow))

    $state = $App.State
    if ($Result.Status -in @('Downloaded', 'AlreadyDownloaded')) {
        $file = $Result.File
        if (-not $file -and (Test-Path $Result.Folder)) {
            # An earlier run saved it; take the installer in the folder
            $file = Get-ChildItem -Path $Result.Folder -File | Where-Object { $_.Extension -notin '.yaml', '.yml' } |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
        }
        $state.DownloadedVersion = [string]$Result.Version
        $state.DownloadedFile = [string]$file
        if ($Result.Status -eq 'Downloaded') {
            $state.DownloadMethod = [string]$Result.Method
            $state.DownloadHashChecked = [bool]$Result.HashChecked
            $state.LastDownloaded = Format-AUPTime $Now
        }
        $state.DownloadError = [string]$Result.Error
    }
    else {
        $state.DownloadError = [string]$Result.Error
    }
}

function Invoke-AUPCatalogDownload {
    # Downloads the installers for apps with an update (see Get-AUPDownloadCandidates), stores
    # the results in the catalog, saves it, and writes DownloadLog_<timestamp>.csv.
    param(
        [Parameter(Mandatory)]$Catalog,
        [string[]]$AppName,
        [Parameter(Mandatory)][string]$OutputDirectory,
        [string]$Architecture = 'x64',
        [string]$Scope = 'machine',
        [switch]$Force,
        [switch]$SkipHashCheck,
        [string]$ReportDirectory
    )

    $apps = @(Get-AUPDownloadCandidates -Catalog $Catalog -AppName $AppName -Force:$Force)
    if ($apps.Count -eq 0) {
        Write-AUPLog 'Nothing to download. Run the check first, or every update is already downloaded (use -Force to download again).'
        return
    }

    New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
    Write-AUPLog "Downloading installers for $($apps.Count) application(s) to $OutputDirectory"

    $index = 0
    $results = foreach ($app in $apps) {
        $index++
        Write-AUPProgress -Activity 'Download' -Index $index -Count $apps.Count -Item $app.AppName
        $row = [pscustomobject]@{
            Application   = $app.AppName
            LatestVersion = $app.State.LatestVersion
            DownloadUrl   = $app.State.DownloadUrl
            SourceId      = $app.Lookup.SourceId
            WinGetId      = $app.Lookup.WinGetId
        }
        $result = Save-AppInstaller -Row $row -OutputDirectory $OutputDirectory -Architecture $Architecture -Scope $Scope -Force:$Force -SkipHashCheck:$SkipHashCheck
        Update-AUPAppDownloadState -App $app -Result $result
        Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Download' -AppId $app.Id -Detail (
            "$($result.Status) $($result.Version)" + $(if ($result.Method) { " via $($result.Method)" }) + $(if ($result.Error) { ": $($result.Error)" }))
        Save-AUPCatalog $Catalog   # checkpoint
        $result
    }
    Write-AUPProgress -Activity 'Download' -Completed
    $results = @($results)
    Save-AUPCatalog $Catalog

    if ($ReportDirectory) {
        New-Item -ItemType Directory -Force -Path $ReportDirectory | Out-Null
        $logPath = Join-Path $ReportDirectory "DownloadLog_$(Get-AUPTimestamp).csv"
        $results | Export-Csv -Path $logPath -NoTypeInformation
        Write-AUPLog "Download log: $logPath"
    }

    $summary = ($results | Group-Object Status | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ' | '
    Write-AUPLog "Download done. $summary"
    return $results
}

#endregion

#region Scan

function Get-AUPDownloadedApps {
    # Enabled apps (or those matching -AppName) whose downloaded installer is still on disk
    param([Parameter(Mandatory)]$Catalog, [string[]]$AppName)

    foreach ($app in Get-AUPCatalogApp -Catalog $Catalog -Name $AppName -EnabledOnly) {
        if ($app.State.DownloadedFile -and (Test-Path -LiteralPath $app.State.DownloadedFile -PathType Leaf)) { $app }
    }
}

function Update-AUPAppScanState {
    # Scans the downloaded installer and stores the result. The first valid signer becomes the
    # trusted signer; an override also makes its (valid) signer the trusted one.
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)][string]$DataPath)

    $security = $App.Security
    # The Web source has no published hash, so its installers must at least be signed
    $scan = Invoke-AUPFileScan -Path $App.State.DownloadedFile -TrustedSigner $security.TrustedSigner -Override $security.Override `
        -RequireSignature:($App.State.LatestSource -eq 'Web')

    $security.File = $scan.File
    $security.Sha256 = $scan.Sha256
    $security.Signature = $scan.Signature.Status
    $security.SignatureMessage = $scan.Signature.StatusMessage
    $security.Signer = $scan.Signature.Signer
    $security.Thumbprint = $scan.Signature.Thumbprint
    $security.Verdict = $scan.Verdict
    $security.Reason = $scan.Reason
    $security.LastScanned = Format-AUPTime (Get-AUPUtcNow)
    if ($scan.Verdict -eq 'Pass' -and $scan.Signature.Status -eq 'Valid' -and $security.TrustedSigner -ne $scan.Signature.Signer) {
        $security.TrustedSigner = $scan.Signature.Signer
    }

    $level = if ($scan.Verdict -eq 'Pass') { 'INFO' } else { 'WARN' }
    Write-AUPLog "  $($App.AppName): $($scan.Verdict) - $($scan.Reason)" $level
    Write-AUPAudit -DataPath $DataPath -Action 'Scan' -AppId $App.Id -Detail "$($scan.Verdict): $($scan.Reason) ($([IO.Path]::GetFileName($scan.File)), SHA256 $($scan.Sha256))"
    return $scan
}

function Invoke-AUPCatalogScan {
    # Scans the downloaded installer of each enabled app (or those matching -AppName), stores
    # the verdicts in the catalog and saves it. Returns one row per app.
    param([Parameter(Mandatory)]$Catalog, [string[]]$AppName)

    $apps = @(Get-AUPDownloadedApps -Catalog $Catalog -AppName $AppName)
    if ($apps.Count -eq 0) {
        Write-AUPLog 'Nothing to scan: no downloaded installers. Run the Download stage first.'
        return
    }
    Write-AUPLog "Scanning $($apps.Count) installer(s)"
    $index = 0
    $rows = foreach ($app in $apps) {
        $index++
        Write-AUPProgress -Activity 'Scan' -Index $index -Count $apps.Count -Item $app.AppName
        $scan = Update-AUPAppScanState -App $app -DataPath $Catalog.DataPath
        Save-AUPCatalog $Catalog   # checkpoint
        [pscustomobject]@{ Id = $app.Id; AppName = $app.AppName; Verdict = $scan.Verdict; Signer = $scan.Signature.Signer; Reason = $scan.Reason }
    }
    Write-AUPProgress -Activity 'Scan' -Completed
    Save-AUPCatalog $Catalog
    $summary = (@($rows) | Group-Object Verdict | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ' | '
    Write-AUPLog "Scan done. $summary"
    return @($rows)
}

function Set-AUPScanOverride {
    # Lets an operator accept the scanned installer: a changed signer, an invalid signature or
    # an unsigned file. The override applies to this file's SHA256 only. Call Save-AUPCatalog afterwards.
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Reason)

    $app = $Catalog.Apps | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if (-not $app) { throw "No app with Id '$Id' in the catalog." }
    if (-not $app.Security.Sha256) { throw "$($app.AppName) has not been scanned; run the Scan stage first." }

    $security = $app.Security
    $previous = "$($security.Verdict): $($security.Reason)"
    $security.Override = [pscustomobject][ordered]@{
        Sha256 = $security.Sha256
        By     = "$env:USERDOMAIN\$env:USERNAME"
        At     = Format-AUPTime (Get-AUPUtcNow)
        Reason = $Reason
    }
    $security.Verdict = 'Pass'
    $security.Reason = "Override by $($security.Override.By): $Reason"
    if ($security.Signature -eq 'Valid' -and $security.Signer) { $security.TrustedSigner = $security.Signer }

    Write-AUPAudit -DataPath $Catalog.DataPath -Action 'ScanOverride' -AppId $Id -Detail "Was $previous. Reason: $Reason (SHA256 $($security.Sha256))"
    return $app
}

#endregion

#region Analyze and approve

function Get-AUPManifestHint {
    # The installer entry from the winget manifest the download came from, or $null. Only
    # downloads made from the manifest (or by winget from the winget source) qualify.
    param([Parameter(Mandatory)]$App, [string]$Architecture = 'x64', [string]$Scope = 'machine')

    if ($App.State.DownloadMethod -notin 'WinGetManifest', 'winget:winget') { return $null }
    $row = [pscustomobject]@{
        DownloadUrl   = $App.State.DownloadUrl
        SourceId      = $App.Lookup.SourceId
        WinGetId      = $App.Lookup.WinGetId
        LatestVersion = $App.State.DownloadedVersion
    }
    try {
        $plan = Resolve-DownloadPlan -Row $row
        if (-not $plan.ManifestFolder) { return $null }
        return Get-InstallerFromManifest -Folder $plan.ManifestFolder -Id $plan.Id -Architecture $Architecture -Scope $Scope
    }
    catch {
        Write-AUPLog "  Could not read the winget manifest: $($_.Exception.Message)" 'WARN'
        return $null
    }
}

function Get-AUPAppArchitecture {
    param([Parameter(Mandatory)]$App, [string]$Default = 'x64')
    if ($App.Lookup.Architecture) { return [string]$App.Lookup.Architecture }
    return $Default
}

function Update-AUPAppAnalysis {
    # Analyses the downloaded installer and stores the result. A confirmation of the switches
    # is kept only while the switches, uninstall and detection it covered are unchanged.
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)][string]$DataPath, [string]$SevenZipPath,
          [string]$Architecture = 'x64', [string]$Scope = 'machine')

    $hint = Get-AUPManifestHint -App $App -Architecture (Get-AUPAppArchitecture $App $Architecture) -Scope $Scope
    $analysis = Get-AUPInstallerAnalysis -Path $App.State.DownloadedFile -AppName $App.AppName -Version $App.State.DownloadedVersion `
        -SevenZipPath $SevenZipPath -ManifestHint $hint -WorkFolder (Join-Path $DataPath 'Work')
    $analysis | Add-Member -NotePropertyName ForVersion -NotePropertyValue $App.State.DownloadedVersion
    $analysis | Add-Member -NotePropertyName LastAnalyzed -NotePropertyValue (Format-AUPTime (Get-AUPUtcNow))
    $App.Analysis = $analysis

    $spec = Resolve-AUPPackageSpec -Analysis $analysis -Recipe $App.Recipe
    if ($App.Approvals.SwitchesConfirmed -and $App.Approvals.SwitchKey -ne $spec.SwitchKey) {
        $App.Approvals.SwitchesConfirmed = $false
        Write-AUPLog "  $($App.AppName): switches or detection changed since they were confirmed; confirm them again" 'WARN'
    }

    $type = Get-AUPEffectiveInstallerType $analysis
    $detail = "$($analysis.InstallerType)" + $(if ($type -ne $analysis.InstallerType) { " -> $type" }) +
        ", format $($spec.Format), install '$($spec.InstallArgs)' ($($analysis.SwitchSource)), uninstall $($spec.UninstallMethod)"
    Write-AUPLog "  $($App.AppName): $detail"
    if ($analysis.Notes) { Write-AUPLog "    $($analysis.Notes)" }
    Write-AUPAudit -DataPath $DataPath -Action 'Analyze' -AppId $App.Id -Detail $detail
    return $spec
}

function Invoke-AUPCatalogAnalyze {
    # Analyses the downloaded installer of each enabled app (or those matching -AppName),
    # stores the results and saves the catalog. Returns one row per app.
    param([Parameter(Mandatory)]$Catalog, [string[]]$AppName, [string]$SevenZipPath,
          [string]$Architecture = 'x64', [string]$Scope = 'machine')

    $apps = @(Get-AUPDownloadedApps -Catalog $Catalog -AppName $AppName)
    if ($apps.Count -eq 0) {
        Write-AUPLog 'Nothing to analyse: no downloaded installers. Run the Download stage first.'
        return
    }
    if (-not (Find-AUP7Zip -PreferredPath $SevenZipPath)) {
        Write-AUPLog '7-Zip was not found, so self-extracting installers cannot be unpacked. Install 7-Zip or set SevenZipPath in settings.json.' 'WARN'
    }
    Write-AUPLog "Analysing $($apps.Count) installer(s)"
    $index = 0
    $rows = foreach ($app in $apps) {
        $index++
        Write-AUPProgress -Activity 'Analyze' -Index $index -Count $apps.Count -Item $app.AppName
        try {
            $spec = Update-AUPAppAnalysis -App $app -DataPath $Catalog.DataPath -SevenZipPath $SevenZipPath -Architecture $Architecture -Scope $Scope
            Save-AUPCatalog $Catalog   # checkpoint
            [pscustomobject]@{
                Id = $app.Id; Type = $spec.Type; Format = $spec.Format; InstallArgs = $spec.InstallArgs
                NeedsConfirmation = $spec.NeedsConfirmation -and -not $app.Approvals.SwitchesConfirmed; Error = ''
            }
        }
        catch {
            Write-AUPLog "  $($app.AppName): analysis failed: $($_.Exception.Message)" 'WARN'
            Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Analyze' -AppId $app.Id -Detail "Failed: $($_.Exception.Message)"
            [pscustomobject]@{ Id = $app.Id; Type = ''; Format = ''; InstallArgs = ''; NeedsConfirmation = $false; Error = $_.Exception.Message }
        }
    }
    Write-AUPProgress -Activity 'Analyze' -Completed
    Save-AUPCatalog $Catalog

    $pending = @($rows | Where-Object { $_.NeedsConfirmation })
    if ($pending) {
        Write-AUPLog "Switches to confirm before packaging: $(($pending | ForEach-Object { $_.Id }) -join ', '). Review them, then run -Stage Approve -AppName <id>."
    }
    return @($rows)
}

function Approve-AUPAppSwitches {
    # Records that an operator checked the install switches, uninstall method and detection of
    # an app's current analysis. Needed before an EXE installer is packaged. Call Save-AUPCatalog afterwards.
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$Id)

    $app = $Catalog.Apps | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if (-not $app) { throw "No app with Id '$Id' in the catalog." }
    if (-not $app.Analysis) { throw "$($app.AppName) has not been analysed; run the Analyze stage first." }

    $spec = Resolve-AUPPackageSpec -Analysis $app.Analysis -Recipe $app.Recipe
    $problems = @(Test-AUPPackageSpec -Spec $spec -Analysis $app.Analysis)
    if ($problems) { throw "$($app.AppName) cannot be approved yet: $($problems -join ' ')" }

    $app.Approvals.SwitchesConfirmed = $true
    $app.Approvals.SwitchKey = $spec.SwitchKey
    $app.Approvals.ConfirmedBy = "$env:USERDOMAIN\$env:USERNAME"
    $app.Approvals.ConfirmedAt = Format-AUPTime (Get-AUPUtcNow)

    $detection = $spec.Detection | ConvertTo-Json -Compress -Depth 4
    Write-AUPAudit -DataPath $Catalog.DataPath -Action 'SwitchesConfirmed' -AppId $Id -Detail (
        "$($spec.Type) $($app.Analysis.ForVersion): install '$($spec.InstallArgs)', uninstall $($spec.UninstallMethod) '$($spec.UninstallArgs)$($spec.UninstallCommand)', detection $detection")
    return $spec
}

#endregion

#region Package

function Get-AUPPackageCandidates {
    # Apps to package: downloaded, with an update (or named by -AppName), not yet packaged at
    # the downloaded version (or -Force)
    param([Parameter(Mandatory)]$Catalog, [string[]]$AppName, [switch]$Force)

    foreach ($app in Get-AUPDownloadedApps -Catalog $Catalog -AppName $AppName) {
        if (-not $AppName -and $app.State.Status -ne 'UpdateAvailable') { continue }
        if (-not $Force -and $app.State.PackagedVersion -eq $app.State.DownloadedVersion -and
            $app.State.PackagePath -and (Test-Path -LiteralPath $app.State.PackagePath)) { continue }
        $app
    }
}

function Invoke-AUPAppPackage {
    # Packages one app: scans and analyses first when the downloaded file changed, applies
    # the scan and confirmation gates, builds the package and dry-checks it.
    # Returns a row with Status Packaged, Skipped or Failed.
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)][string]$DataPath, [Parameter(Mandatory)][string]$PackageRoot,
          [string]$SevenZipPath, [string]$Architecture = 'x64', [string]$Scope = 'machine')

    $row = [pscustomobject][ordered]@{ Id = $App.Id; AppName = $App.AppName; Version = $App.State.DownloadedVersion; Status = ''; Format = ''; Path = ''; Reason = '' }
    $skip = {
        param($reason)
        $row.Status = 'Skipped'; $row.Reason = $reason
        $App.State.PackageError = $reason
        Write-AUPLog "  Skipped: $reason" 'WARN'
        Write-AUPAudit -DataPath $DataPath -Action 'Package' -AppId $App.Id -Detail "Skipped $($row.Version): $reason"
        $row
    }
    Write-AUPLog "$($App.AppName) $($row.Version)"

    $file = $App.State.DownloadedFile
    if ($App.Security.File -ne $file -or -not $App.Security.Sha256 -or
        (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $App.Security.Sha256) {
        [void](Update-AUPAppScanState -App $App -DataPath $DataPath)
    }
    if ($App.Security.Verdict -eq 'Blocked') { return (& $skip "Scan verdict Blocked: $($App.Security.Reason). After checking the installer, run -Stage Override -AppName $($App.Id) -Reason '...'.") }
    if ($App.Security.Verdict -eq 'Review') { Write-AUPLog "  Scan verdict Review: $($App.Security.Reason)" 'WARN' }

    if (-not $App.Analysis -or $App.Analysis.File -ne $file -or $App.Analysis.ForVersion -ne $App.State.DownloadedVersion) {
        [void](Update-AUPAppAnalysis -App $App -DataPath $DataPath -SevenZipPath $SevenZipPath -Architecture $Architecture -Scope $Scope)
    }
    $spec = Resolve-AUPPackageSpec -Analysis $App.Analysis -Recipe $App.Recipe
    # Transforms given as a path in the data folder (e.g. Transforms\app.mst) are found there
    $spec.Transforms = @(@($spec.Transforms) | ForEach-Object { if ([IO.Path]::IsPathRooted($_)) { $_ } else { Join-Path $DataPath $_ } })
    if ($spec.FormatNote) { Write-AUPLog "  $($spec.FormatNote); using PSADT" 'WARN' }
    $row.Format = $spec.Format
    $problems = @(Test-AUPPackageSpec -Spec $spec -Analysis $App.Analysis)
    if ($problems) { return (& $skip ($problems -join ' ')) }
    if ($spec.NeedsConfirmation -and -not ($App.Approvals.SwitchesConfirmed -and $App.Approvals.SwitchKey -eq $spec.SwitchKey)) {
        return (& $skip "Switches not confirmed for this $($spec.Type) installer (install '$($spec.InstallArgs)', uninstall $($spec.UninstallMethod)). Check them, then run -Stage Approve -AppName $($App.Id).")
    }

    $arch = Get-AUPAppArchitecture $App $Architecture
    # "7-Zip 24.08 (x64)" is packaged as "7-Zip", in 7-Zip_26.06_x64
    $name = Get-SearchName $App.AppName
    if (-not $name) { $name = $App.AppName }
    # Short folder names keep the PSADT toolkit's nested files under the 260-character limit
    $folderName = Get-FolderName -Application $(if ($name.Length -gt 40) { $name.Substring(0, 40).Trim() } else { $name }) -Version $row.Version
    $destination = Join-Path $PackageRoot "${folderName}_$arch"
    $metadata = @{
        AppId        = $App.Id
        ScanVerdict  = $App.Security.Verdict
        ScanReason   = $App.Security.Reason
        Signer       = $App.Security.Signer
        SwitchSource = $App.Analysis.SwitchSource
        ConfirmedBy  = if ($spec.NeedsConfirmation) { $App.Approvals.ConfirmedBy } else { '' }
    }
    try {
        $package = New-AUPPackage -InstallerPath $file -Analysis $App.Analysis -Spec $spec -Destination $destination `
            -AppName $name -Publisher $App.Publisher -Version $row.Version -Architecture $arch `
            -SevenZipPath $SevenZipPath -ManifestData $metadata -Force
        $issues = @(Test-AUPPackage -Path $package.Path)
        if ($issues) { throw "Dry check failed: $($issues -join '; ')" }
    }
    catch {
        $row.Status = 'Failed'; $row.Reason = $_.Exception.Message
        $App.State.PackageError = $row.Reason
        Write-AUPLog "  Failed: $($row.Reason)" 'WARN'
        Write-AUPAudit -DataPath $DataPath -Action 'Package' -AppId $App.Id -Detail "Failed $($row.Version): $($row.Reason)"
        return $row
    }

    $App.State.PackagedVersion = $row.Version
    $App.State.PackagePath = $package.Path
    $App.State.PackageFormat = $package.Format
    $App.State.LastPackaged = Format-AUPTime (Get-AUPUtcNow)
    $App.State.PackageError = ''
    $row.Status = 'Packaged'; $row.Path = $package.Path
    Write-AUPLog "  $($package.Format) package: $($package.Path)"
    Write-AUPAudit -DataPath $DataPath -Action 'Package' -AppId $App.Id -Detail "$($package.Format) $($row.Version) at $($package.Path)"
    return $row
}

function Invoke-AUPCatalogPackage {
    # Packages the apps from Get-AUPPackageCandidates into -PackageRoot, saves the catalog and
    # writes PackageLog_<timestamp>.csv to -ReportDirectory. Returns one row per app.
    param(
        [Parameter(Mandatory)]$Catalog,
        [string[]]$AppName,
        [Parameter(Mandatory)][string]$PackageRoot,
        [string]$SevenZipPath,
        [string]$Architecture = 'x64',
        [string]$Scope = 'machine',
        [switch]$Force,
        [string]$ReportDirectory
    )

    $apps = @(Get-AUPPackageCandidates -Catalog $Catalog -AppName $AppName -Force:$Force)
    if ($apps.Count -eq 0) {
        Write-AUPLog 'Nothing to package. Download updates first, or every download is already packaged (use -Force to rebuild).'
        return
    }
    New-Item -ItemType Directory -Force -Path $PackageRoot | Out-Null
    Write-AUPLog "Packaging $($apps.Count) application(s) into $PackageRoot"

    $index = 0
    $rows = @(foreach ($app in $apps) {
        $index++
        Write-AUPProgress -Activity 'Package' -Index $index -Count $apps.Count -Item $app.AppName
        Invoke-AUPAppPackage -App $app -DataPath $Catalog.DataPath -PackageRoot $PackageRoot -SevenZipPath $SevenZipPath -Architecture $Architecture -Scope $Scope
        Save-AUPCatalog $Catalog   # checkpoint
    })
    Write-AUPProgress -Activity 'Package' -Completed
    Save-AUPCatalog $Catalog

    if ($ReportDirectory) {
        New-Item -ItemType Directory -Force -Path $ReportDirectory | Out-Null
        $logPath = Join-Path $ReportDirectory "PackageLog_$(Get-AUPTimestamp).csv"
        $rows | Export-Csv -Path $logPath -NoTypeInformation
        Write-AUPLog "Package log: $logPath"
    }
    $summary = ($rows | Group-Object Status | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ' | '
    Write-AUPLog "Package done. $summary"
    return $rows
}

#endregion

#region Publish

function Get-AUPPublishCandidates {
    # Apps to publish: packaged, with the package folder present, and not yet published at the
    # packaged version (or named by -AppName with -Force)
    param([Parameter(Mandatory)]$Catalog, [string[]]$AppName, [switch]$Force)

    foreach ($app in Get-AUPCatalogApp -Catalog $Catalog -Name $AppName -EnabledOnly) {
        if (-not $app.State.PackagedVersion -or -not $app.State.PackagePath -or -not (Test-Path -LiteralPath $app.State.PackagePath)) { continue }
        if (-not $Force -and $app.State.PublishedVersion -eq $app.State.PackagedVersion) { continue }
        $app
    }
}

function Get-AUPAppBaseName {
    # The name the ConfigMgr name and content folder are built from: the ConfigMgr application
    # name the app was imported with, else the catalog name
    param([Parameter(Mandatory)]$App)
    if ($App.ConfigMgr.ApplicationName) { return [string]$App.ConfigMgr.ApplicationName }
    return [string]$App.AppName
}

function Invoke-AUPAppPublish {
    # Publishes one packaged app to ConfigMgr and records it. Returns a row with Status
    # Published, AlreadyPublished or Failed.
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$DataPath,
          [string]$Architecture = 'x64', [switch]$Force)

    $version = $App.State.PackagedVersion
    $arch = Get-AUPAppArchitecture $App $Architecture
    $row = [pscustomobject][ordered]@{ Id = $App.Id; Version = $version; Status = ''; Name = ''; Content = ''; Superseded = ''; Reason = '' }
    Write-AUPLog "$($App.AppName) $version"

    if ($App.Security.Verdict -eq 'Blocked') {
        $row.Status = 'Failed'; $row.Reason = "Scan verdict Blocked: $($App.Security.Reason)"
        $App.State.PublishError = $row.Reason
        Write-AUPLog "  $($row.Reason)" 'WARN'
        return $row
    }

    try {
        $result = Publish-AUPCMApplication -PackagePath $App.State.PackagePath -Settings $Settings -Name (Get-AUPAppBaseName $App) `
            -Publisher $App.Publisher -Version $version -Arch $arch -AppId $App.Id -Force:$Force `
            -Description "Packaged by AppUpdatePipeline from catalog app '$($App.Id)'."
    }
    catch {
        $row.Status = 'Failed'; $row.Reason = $_.Exception.Message
        $App.State.PublishError = $row.Reason
        Write-AUPLog "  Failed: $($row.Reason)" 'WARN'
        Write-AUPAudit -DataPath $DataPath -Action 'Publish' -AppId $App.Id -Detail "Failed $version`: $($row.Reason)"
        return $row
    }

    if ($App.State.PublishedName -and $App.State.PublishedName -ne $result.Name) { $App.State.PreviousPublishedName = $App.State.PublishedName }
    $App.State.PublishedVersion = $version
    $App.State.PublishedName = $result.Name
    $App.State.PublishedContent = $result.ContentUnc
    $App.State.LastPublished = Format-AUPTime (Get-AUPUtcNow)
    $App.State.PublishError = ''
    $row.Status = if ($result.Created) { 'Published' } else { 'AlreadyPublished' }
    $row.Name = $result.Name
    $row.Content = $result.ContentUnc
    Write-AUPAudit -DataPath $DataPath -Action 'Publish' -AppId $App.Id -Detail (
        "$($row.Status) '$($result.Name)' with content $($result.ContentUnc)" + $(if ($result.Distributed) { ", distributed to $($Settings.DistributionPointGroup)" }))

    if ($result.Created -and $Settings.SupersedenceMode -eq 'Automatic') {
        $old = Get-AUPSupersedeTarget -App $App
        if ($old) {
            try {
                [void](Set-AUPCatalogSupersedence -App $App -Settings $Settings -DataPath $DataPath -Supersedes $old)
                $row.Superseded = $old
            }
            catch { Write-AUPLog "  Automatic supersedence of '$old' failed: $($_.Exception.Message)" 'WARN' }
        }
    }
    return $row
}

function Invoke-AUPCatalogPublish {
    # Publishes every packaged app not yet published (see Get-AUPPublishCandidates), saves the
    # catalog and writes PublishLog_<timestamp>.csv. Returns one row per app.
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)]$Settings, [string[]]$AppName,
          [string]$Architecture = 'x64', [switch]$Force, [string]$ReportDirectory)

    $apps = @(Get-AUPPublishCandidates -Catalog $Catalog -AppName $AppName -Force:$Force)
    if ($apps.Count -eq 0) {
        Write-AUPLog 'Nothing to publish. Package updates first, or every package is already published.'
        return
    }
    Write-AUPLog "Publishing $($apps.Count) application(s) to site $($Settings.SiteCode)"
    $index = 0
    $rows = @(foreach ($app in $apps) {
        $index++
        Write-AUPProgress -Activity 'Publish' -Index $index -Count $apps.Count -Item $app.AppName
        Invoke-AUPAppPublish -App $app -Settings $Settings -DataPath $Catalog.DataPath -Architecture $Architecture -Force:$Force
        Save-AUPCatalog $Catalog   # checkpoint
    })
    Write-AUPProgress -Activity 'Publish' -Completed
    Save-AUPCatalog $Catalog

    if ($ReportDirectory) {
        New-Item -ItemType Directory -Force -Path $ReportDirectory | Out-Null
        $logPath = Join-Path $ReportDirectory "PublishLog_$(Get-AUPTimestamp).csv"
        $rows | Export-Csv -Path $logPath -NoTypeInformation
        Write-AUPLog "Publish log: $logPath"
    }
    $summary = ($rows | Group-Object Status | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ' | '
    Write-AUPLog "Publish done. $summary"
    return $rows
}

function Get-AUPSupersedeTarget {
    # The application a newly published version supersedes: the version this tool published
    # before, else the ConfigMgr application the app was imported from
    param([Parameter(Mandatory)]$App)

    foreach ($name in $App.State.PreviousPublishedName, $App.ConfigMgr.ApplicationName) {
        if ($name -and $name -ne $App.State.PublishedName) { return [string]$name }
    }
    return ''
}

function Set-AUPCatalogSupersedence {
    # Makes the app's published application supersede an older one (-Supersedes, else
    # Get-AUPSupersedeTarget) and records it. -Uninstall removes the old version first.
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$DataPath,
          [string]$Supersedes, [switch]$Uninstall)

    if (-not $App.State.PublishedName) { throw "$($App.AppName) has not been published; run the Publish stage first." }
    if (-not $Supersedes) { $Supersedes = Get-AUPSupersedeTarget -App $App }
    if (-not $Supersedes) { throw "No older application known for $($App.AppName); name it with -Supersedes." }

    $result = Set-AUPCMSupersedence -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer -NewName $App.State.PublishedName -OldName $Supersedes -Uninstall:$Uninstall
    $App.State.SupersededName = $Supersedes
    Write-AUPLog "  '$($App.State.PublishedName)' supersedes '$Supersedes'$(if ($Uninstall) { ' (uninstalling it first)' })"
    Write-AUPAudit -DataPath $DataPath -Action 'Supersede' -AppId $App.Id -Detail "'$($App.State.PublishedName)' supersedes '$Supersedes'; uninstall $([bool]$Uninstall); $($result.Pairs) deployment type pair(s)"
    return $result
}

#endregion

#region CVE

function ConvertTo-AUPCveAuditKey {
    # What a CVE result is compared on for the audit log: same key, no new audit line
    param($Vulnerability)
    return (@($Vulnerability.Status, $Vulnerability.Cpe, $Vulnerability.DeployedVersion, $Vulnerability.DeployedCount,
              $Vulnerability.LatestCount, $Vulnerability.MaxCvss, $Vulnerability.Kev, (@($Vulnerability.KevIds) -join ' '), $Vulnerability.Error) -join '|')
}

function Get-AUPCveAuditDetail {
    # The audit text for one app's CVE result
    param($Vulnerability)
    $v = $Vulnerability
    switch ($v.Status) {
        'Checked' {
            $text = "$($v.DeployedCount) CVE(s) in $($v.DeployedVersion), max CVSS $($v.MaxCvss), max EPSS $($v.MaxEpss)"
            $text += $(if ($v.Kev) { "; KNOWN EXPLOITED: $(@($v.KevIds) -join ', ')" } else { '; none known exploited' })
            if ($v.LatestVersion) { $text += "; $($v.LatestVersion) fixes $($v.FixedCount), leaves $($v.LatestCount)" }
            $top = @(@($v.Top) | Select-Object -First 5 | ForEach-Object { "$($_.Id) ($($_.Cvss))" }) -join ', '
            if ($top) { $text += "; top: $top" }
            return "$text ($($v.Source))"
        }
        'NoCpe' { return 'Not checked: no CPE name' }
        default { return "Lookup failed: $($v.Error)" }
    }
}

function Update-AUPAppCve {
    # Looks up the CVEs of one app's deployed and latest version and stores them. An app
    # without a CPE gets one from the seed data when its name matches.
    # Returns a report row.
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)][string]$DataPath, [double]$CacheHours = 24, [datetime]$Now = (Get-AUPUtcNow))

    $vulnerability = $App.Vulnerability
    if (-not $vulnerability.Cpe) {
        $name = Get-AUPAppBaseName $App
        $found = Find-AUPCpe -AppName $name
        if (-not $found -and $name -ne $App.AppName) { $found = Find-AUPCpe -AppName $App.AppName }
        if ($found) {
            $vulnerability.Cpe = $found.Cpe
            $vulnerability.CpeSource = "Seed ($($found.How): $($found.Matched))"
            Write-AUPLog "  $($App.AppName): CPE $($found.Cpe) from the seed data ($($found.How) '$($found.Matched)')"
            Write-AUPAudit -DataPath $DataPath -Action 'Edit' -AppId $App.Id -Detail "Cpe=$($found.Cpe) (seed: $($found.Matched))"
        }
    }

    # The result before this lookup, to write an audit line only when it changes
    $before = ConvertTo-AUPCveAuditKey $vulnerability

    $vulnerability.CheckedAt = Format-AUPTime $Now
    $vulnerability.DeployedVersion = $App.ConfigMgr.DeployedVersion
    $vulnerability.LatestVersion = $App.State.LatestVersion
    if (-not $vulnerability.Cpe) {
        $vulnerability.Status = 'NoCpe'
        $vulnerability.Error = 'No CPE name: set one (Set-AUPCatalogApp -Cpe, the Cpe CSV column, or the CPE box in the window).'
        Write-AUPLog "  $($App.AppName): no CPE name; skipped" 'WARN'
    }
    else {
        try {
            $result = Get-AUPCveAssessment -Cpe $vulnerability.Cpe -DeployedVersion $App.ConfigMgr.DeployedVersion -LatestVersion $App.State.LatestVersion `
                -CacheFolder (Join-Path $DataPath 'Cache') -CacheHours $CacheHours
            $vulnerability.Status = 'Checked'
            $vulnerability.Source = $result.Source
            $vulnerability.DeployedCount = $result.DeployedCount
            $vulnerability.LatestCount = $result.LatestCount
            $vulnerability.FixedCount = $result.FixedCount
            $vulnerability.MaxCvss = $result.MaxCvss
            $vulnerability.MaxEpss = $result.MaxEpss
            $vulnerability.Kev = $result.Kev
            $vulnerability.KevIds = @($result.KevIds)
            $vulnerability.Top = @($result.Deployed | Select-Object -First 25)
            $vulnerability.Error = ''
            $level = if ($result.Kev) { 'WARN' } else { 'INFO' }
            Write-AUPLog ("  $($App.AppName) $($App.ConfigMgr.DeployedVersion): $($result.DeployedCount) CVE(s), max CVSS $($result.MaxCvss)" +
                $(if ($result.Kev) { ", KNOWN EXPLOITED: $($result.KevIds -join ', ')" }) +
                "; $($App.State.LatestVersion) fixes $($result.FixedCount), leaves $($result.LatestCount) ($($result.Source))") $level
        }
        catch {
            $vulnerability.Status = 'Failed'
            $vulnerability.Error = $_.Exception.Message
            Write-AUPLog "  $($App.AppName): CVE lookup failed: $($_.Exception.Message)" 'WARN'
        }
    }
    if ((ConvertTo-AUPCveAuditKey $vulnerability) -ne $before) {
        Write-AUPAudit -DataPath $DataPath -Action 'CveResult' -AppId $App.Id -Detail (Get-AUPCveAuditDetail $vulnerability)
    }

    [pscustomobject][ordered]@{
        Id       = $App.Id
        AppName  = $App.AppName
        Cpe      = $vulnerability.Cpe
        Deployed = $vulnerability.DeployedVersion
        Latest   = $vulnerability.LatestVersion
        Status   = $vulnerability.Status
        CVEs     = $vulnerability.DeployedCount
        Fixed    = $vulnerability.FixedCount
        Remain   = $vulnerability.LatestCount
        MaxCvss  = $vulnerability.MaxCvss
        MaxEpss  = $vulnerability.MaxEpss
        Kev      = $vulnerability.Kev
        KevIds   = @($vulnerability.KevIds) -join ' '
        TopCves  = (@($vulnerability.Top) | Select-Object -First 5 | ForEach-Object { "$($_.Id) ($($_.Cvss))" }) -join ', '
        Source   = $vulnerability.Source
        Error    = $vulnerability.Error
    }
}

function Invoke-AUPCatalogCve {
    # CVE lookups for every enabled app (or those matching -AppName). Saves the catalog and
    # writes CveReport_<timestamp>.csv. Returns one row per app.
    param([Parameter(Mandatory)]$Catalog, [string[]]$AppName, [double]$CacheHours = 24, [string]$ReportDirectory)

    $apps = @(Get-AUPCatalogApp -Catalog $Catalog -Name $AppName -EnabledOnly)
    if (-not $apps) { Write-AUPLog 'No enabled apps to check for CVEs.'; return }
    $keyNote = if ($env:NVD_API_KEY) { 'with an NVD API key' } else { 'without an NVD API key (about 6 seconds per request; store one with Set-AUPSecret NVD_API_KEY)' }
    Write-AUPLog "Looking up CVEs for $($apps.Count) app(s), $keyNote"

    $index = 0
    $rows = @(foreach ($app in $apps) {
        $index++
        Write-AUPProgress -Activity 'CVE check' -Index $index -Count $apps.Count -Item $app.AppName
        Update-AUPAppCve -App $app -DataPath $Catalog.DataPath -CacheHours $CacheHours
        Save-AUPCatalog $Catalog
    })
    Write-AUPProgress -Activity 'CVE check' -Completed
    Save-AUPCatalog $Catalog
    if ($ReportDirectory) {
        New-Item -ItemType Directory -Force -Path $ReportDirectory | Out-Null
        $path = Join-Path $ReportDirectory "CveReport_$(Get-AUPTimestamp).csv"
        $rows | Export-Csv -Path $path -NoTypeInformation
        Write-AUPLog "CVE report: $path"
    }
    $kev = @($rows | Where-Object { $_.Kev }).Count
    Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Cve' -Detail "$($rows.Count) app(s): $(@($rows | Where-Object Status -eq 'Checked').Count) checked, $(@($rows | Where-Object Status -eq 'NoCpe').Count) without CPE, $kev with known exploited CVEs"
    Write-AUPLog "CVE lookup done. $(@($rows | Where-Object Status -eq 'Checked').Count) checked, $(@($rows | Where-Object Status -eq 'NoCpe').Count) without CPE, $kev with known exploited CVEs."
    return $rows
}

#endregion

#region Reminders

function Invoke-AUPCatalogRemind {
    # Mails one digest of the apps due for a reminder (Get-AUPReminderReason) to ReminderTo and
    # records them, so each app is listed at most once per review period. Never throws for mail
    # problems: with no SmtpServer it skips, and a relay error is logged as a warning (the apps
    # are then not marked, so the next run tries again). -PreviewPath writes the mail to an
    # HTML file instead of sending it, and marks nothing.
    # Returns Due (rows), Sent ($true/$false) and Skipped (why, if not sent).
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)]$Settings, [string[]]$AppName, [string]$PreviewPath)

    $result = [pscustomobject]@{ Due = @(); Sent = $false; Skipped = '' }
    $now = (Get-AUPUtcNow).ToUniversalTime()
    $rows = foreach ($status in Get-AUPCatalogStatus -Catalog $Catalog -AppName $AppName -ReviewEveryDays $Settings.ReviewEveryDays) {
        $app = $Catalog.Apps | Where-Object { $_.Id -eq $status.Id } | Select-Object -First 1
        if (-not $app.Enabled -or -not (Test-AUPAppInScope -Catalog $Catalog -App $app)) { continue }
        $days = if ($null -ne $app.ReviewEveryDays) { [int]$app.ReviewEveryDays } else { [int]$Settings.ReviewEveryDays }
        $reason = Get-AUPReminderReason -Status $status -Reminder $app.Reminder -LatestVersion $app.State.LatestVersion `
            -Kev ([bool]$app.Vulnerability.Kev) -Days $days -IncludeKev:([bool]$Settings.ReminderIncludeKev) -Now $now
        if ($reason) { $status | Add-Member -NotePropertyName Reason -NotePropertyValue $reason -PassThru }
    }
    $result.Due = @($rows)
    if (-not $result.Due) {
        $result.Skipped = 'No app is due for a reminder.'
        Write-AUPLog $result.Skipped
        return $result
    }
    Write-AUPLog "$($result.Due.Count) app(s) due for a reminder: $(($result.Due | ForEach-Object { $_.Id }) -join ', ')"
    $message = New-AUPReminderMessage -Rows $result.Due -DataPath $Catalog.DataPath

    if ($PreviewPath) {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent ([IO.Path]::GetFullPath($PreviewPath))) | Out-Null
        [IO.File]::WriteAllText($PreviewPath, "<!-- Subject: $($message.Subject) -->`r`n" + $message.Body, (New-Object Text.UTF8Encoding($false)))
        $result.Skipped = "Preview written to $PreviewPath; nothing sent."
        Write-AUPLog $result.Skipped
        return $result
    }
    if (-not $Settings.SmtpServer -or -not $Settings.SmtpFrom -or -not @($Settings.ReminderTo).Count) {
        $result.Skipped = 'Reminders skipped: no SMTP relay configured (set SmtpServer, SmtpFrom and ReminderTo).'
        Write-AUPLog $result.Skipped
        return $result
    }

    try {
        $password = if ($Settings.SmtpUser) { Get-AUPSecret -Name 'SMTP_PASSWORD' } else { '' }
        Send-AUPMail -Settings $Settings -To @($Settings.ReminderTo) -Subject $message.Subject -Body $message.Body -Password $password
    }
    catch {
        # The innermost error names the real cause ("Unable to connect to the remote server")
        $detail = $_.Exception.GetBaseException().Message.TrimEnd('.')
        $result.Skipped = "Reminder mail not sent: $detail. Nothing else is affected; the next run tries again."
        Write-AUPLog $result.Skipped 'WARN'
        Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Reminder' -Detail "Not sent: $detail"
        return $result
    }

    foreach ($row in $result.Due) {
        $app = $Catalog.Apps | Where-Object { $_.Id -eq $row.Id } | Select-Object -First 1
        $app.Reminder.LastSentAt = Format-AUPTime $now
        $app.Reminder.LastSentVersion = $app.State.LatestVersion
        $app.Reminder.LastReason = $row.Reason
    }
    Save-AUPCatalog $Catalog
    $result.Sent = $true
    Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Reminder' -Detail "Sent to $(@($Settings.ReminderTo) -join ', '): $(($result.Due | ForEach-Object { $_.Id }) -join ', ')"
    Write-AUPLog "Reminder sent to $(@($Settings.ReminderTo) -join ', ') via $($Settings.SmtpServer): $($message.Subject)"
    return $result
}

#endregion

#region Lab VM test

function Invoke-AUPCatalogLabTest {
    # Runs the lab-VM pre-test (install, detect, uninstall, detect) for packaged apps on the lab
    # VMs in settings (or those named in -Vm). Apps already lab-tested at the packaged version
    # are skipped unless named in -AppName. Saves the catalog; returns one row per app and VM.
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)]$Settings, [string[]]$AppName, [string[]]$Vm,
          [pscredential]$Credential)

    $vms = @(Select-AUPLabVm -LabVms $Settings.LabVms -Name $Vm)
    if (-not $vms) { throw 'No lab VMs: add LabVms to settings.json, e.g. [{ "Name": "CLIENT1", "Transport": "WinRM" }].' }

    $apps = @(foreach ($app in Get-AUPCatalogApp -Catalog $Catalog -Name $AppName -EnabledOnly) {
        if (-not $app.State.PackagePath -or -not (Test-Path -LiteralPath $app.State.PackagePath)) { continue }
        if (-not $AppName -and $app.Test.LabForVersion -eq $app.State.PackagedVersion -and $app.Test.LabStatus) { continue }
        $app
    })
    if (-not $apps) {
        Write-AUPLog 'Nothing to lab-test. Package updates first, or every package has been lab-tested (name apps with -AppName to test again).'
        return
    }

    $index = 0
    $rows = foreach ($app in $apps) {
        $index++
        Write-AUPProgress -Activity 'Lab test' -Index $index -Count $apps.Count -Item $app.AppName
        Write-AUPLog "$($app.AppName) $($app.State.PackagedVersion): lab test on $(($vms | ForEach-Object { "$($_.Name) [$($_.Transport)]" }) -join ', ')"
        $codes = @($app.Recipe.SuccessExitCodes | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
        if ($codes) { $codes = @($codes + 3010, 1641 | Select-Object -Unique) }
        $results = foreach ($machine in $vms) {
            Invoke-AUPLabTest -PackagePath $app.State.PackagePath -Vm $machine -TimeoutMinutes $Settings.MaximumRuntimeMins -SuccessCodes $codes -Credential $Credential
        }
        $results = @($results)

        $app.Test.LabResults = @($results | ForEach-Object {
            [pscustomobject][ordered]@{ Vm = $_.Vm; Transport = $_.Transport; Status = $_.Status; Reason = $_.Reason; At = Format-AUPTime (Get-AUPUtcNow) }
        })
        $app.Test.LabForVersion = $app.State.PackagedVersion
        $app.Test.LabStatus = if (@($results | Where-Object { $_.Status -eq 'Failed' }).Count) { 'Failed' }
                              elseif (@($results | Where-Object { $_.Status -ne 'Passed' }).Count) { 'Inconclusive' }
                              else { 'Passed' }
        $level = if ($app.Test.LabStatus -eq 'Passed') { 'INFO' } else { 'WARN' }
        Write-AUPLog "  Lab test $($app.Test.LabStatus)" $level
        foreach ($failed in $results | Where-Object { $_.LogTail }) { $failed.LogTail | Select-Object -Last 8 | ForEach-Object { Write-AUPLog "      $_" } }
        Write-AUPAudit -DataPath $Catalog.DataPath -Action 'LabTest' -AppId $app.Id -Detail (
            "$($app.Test.LabStatus) $($app.State.PackagedVersion): " + (($results | ForEach-Object { "$($_.Vm) [$($_.Transport)] $($_.Status)$(if ($_.Reason) { " - $($_.Reason)" })" }) -join '; '))
        Save-AUPCatalog $Catalog

        foreach ($result in $results) {
            [pscustomobject][ordered]@{ Id = $app.Id; Version = $app.State.PackagedVersion; Vm = $result.Vm; Transport = $result.Transport; Status = $result.Status; Reason = $result.Reason }
        }
    }
    Write-AUPProgress -Activity 'Lab test' -Completed
    return @($rows)
}

#endregion

#region Test collection

function Get-AUPTestCandidates {
    # Published apps whose collection test has not run at the published version, or is still
    # running. With -AppName and -Force a finished test is run again.
    param([Parameter(Mandatory)]$Catalog, [string[]]$AppName, [switch]$Force)

    foreach ($app in Get-AUPCatalogApp -Catalog $Catalog -Name $AppName -EnabledOnly) {
        if (-not $app.State.PublishedName) { continue }
        $current = $app.Test.ForVersion -eq $app.State.PublishedVersion -and $app.Test.CMName -eq $app.State.PublishedName
        if ($current -and $app.Test.Status -eq 'Running') { $app; continue }
        if ($current -and $app.Test.Status -and -not ($Force -and $AppName)) { continue }
        $app
    }
}

function Start-AUPAppTest {
    # Starts the collection test of one app: deploys it Required to the test collection and asks
    # the devices to evaluate it now
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$DataPath)

    $test = $App.Test
    $test.ForVersion = $App.State.PublishedVersion
    $test.CMName = $App.State.PublishedName
    $test.Collection = $Settings.TestCollection
    $test.Started = Format-AUPTime (Get-AUPUtcNow)
    $test.Reason = ''

    $devices = @(Get-AUPCMCollectionDevices -SiteCode $Settings.SiteCode -Collection $Settings.TestCollection)
    if (-not $devices) {
        $test.Status = 'Failed'; $test.Phase = 'Done'
        $test.Reason = "The test collection '$($Settings.TestCollection)' has no devices"
        return
    }
    $test.Devices = @($devices | ForEach-Object { [pscustomobject][ordered]@{ Device = $_; Install = 'Unknown'; Uninstall = ''; Source = '' } })
    Start-AUPTestPhase -App $App -Settings $Settings -Action Install
    Write-AUPAudit -DataPath $DataPath -Action 'TestStarted' -AppId $App.Id -Detail "'$($test.CMName)' deployed Required to '$($test.Collection)' ($($devices -join ', '))"
}

function Start-AUPTestPhase {
    # Deploys the app with -Action to the test collection and nudges the devices
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)]$Settings, [ValidateSet('Install', 'Uninstall')][string]$Action)

    $test = $App.Test
    if ($Action -eq 'Uninstall') {
        [void](Remove-AUPCMDeployment -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer -AppName $test.CMName -Collection $test.Collection)
    }
    $deployment = New-AUPCMDeployment -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer -AppName $test.CMName `
        -Collection $test.Collection -Action $Action -Purpose Required -Comment "AppUpdatePipeline test ($Action)"
    $test.AssignmentID = [string]$deployment.AssignmentID
    $test.Status = 'Running'
    $test.Phase = $Action
    $test.PhaseStarted = Format-AUPTime (Get-AUPUtcNow)
    Write-AUPLog "  $($test.CMName): $Action deployment to '$($test.Collection)' created"
    Request-AUPTestDevices -App $App -Settings $Settings
}

function Request-AUPTestDevices {
    # Asks the test devices to fetch policy and evaluate deployments: through the client
    # notification channel, and over WinRM when UseClientChannel is on
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)]$Settings)

    try { Request-AUPCMPolicy -SiteCode $Settings.SiteCode -Collection $App.Test.Collection } catch { Write-AUPLog "  Policy request failed: $($_.Exception.Message)" 'WARN' }
    if ($Settings.UseClientChannel) {
        foreach ($device in $App.Test.Devices) { [void](Request-AUPClientEvaluation -ComputerName $device.Device) }
    }
}

function Update-AUPAppTest {
    # Reads the device results of a running test once and moves it on: all Success in the
    # install phase starts the uninstall phase; all Success in the uninstall phase passes the
    # test; any Error or RequirementsNotMet fails it. Test deployments are removed when the test ends.
    # Returns $true while the test is still running.
    param([Parameter(Mandatory)]$App, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$DataPath)

    $test = $App.Test
    $action = $test.Phase
    $site = @{}
    try {
        # Only the rows of this phase's deployment: the install deployment's rows must not be
        # read as the uninstall result
        foreach ($row in Get-AUPCMDeploymentResults -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer -AppName $test.CMName `
                -Collection $test.Collection -AssignmentID $test.AssignmentID) {
            $site[$row.Device] = $row.Status
        }
    }
    catch { Write-AUPLog "  Site status not available: $($_.Exception.Message)" 'WARN' }

    foreach ($device in $test.Devices) {
        $client = if ($Settings.UseClientChannel) { Get-AUPClientAppState -ComputerName $device.Device -AppName $test.CMName } else { $null }
        $siteStatus = $site[$device.Device]
        $status = Resolve-AUPDeviceStatus -Action $action -ClientState $client -SiteStatus $siteStatus
        $device.$action = $status.Status
        $device.Source = $status.Source
    }

    $states = @($test.Devices | ForEach-Object { $_.$action })
    $finish = {
        param($status, $reason)
        $test.Status = $status; $test.Phase = 'Done'; $test.Reason = $reason
        try { [void](Remove-AUPCMDeployment -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer -AppName $test.CMName -Collection $test.Collection) }
        catch { Write-AUPLog "  Could not remove the test deployment: $($_.Exception.Message)" 'WARN' }
        $level = if ($status -eq 'Passed') { 'INFO' } else { 'WARN' }
        Write-AUPLog "  $($test.CMName): test $status$(if ($reason) { " - $reason" })" $level
        Write-AUPAudit -DataPath $DataPath -Action 'Test' -AppId $App.Id -Detail "$status '$($test.CMName)' on '$($test.Collection)'$(if ($reason) { ": $reason" })"
    }

    $bad = @($test.Devices | Where-Object { $_.$action -in 'Error', 'RequirementsNotMet' })
    if ($bad) {
        & $finish 'Failed' ("$action failed on " + (($bad | ForEach-Object { "$($_.Device) ($($_.$action), from $($_.Source))" }) -join ', '))
        return $false
    }
    if (@($states | Where-Object { $_ -ne 'Success' }).Count -eq 0) {
        if ($action -eq 'Install') {
            Write-AUPLog "  $($test.CMName): installed on $(($test.Devices | ForEach-Object { $_.Device }) -join ', '); starting the uninstall test"
            foreach ($device in $test.Devices) { $device.Uninstall = 'Unknown' }
            Start-AUPTestPhase -App $App -Settings $Settings -Action Uninstall
            return $true
        }
        & $finish 'Passed' ''
        return $false
    }

    $phaseStarted = ConvertFrom-AUPTime $test.PhaseStarted
    if ($phaseStarted -and ((Get-AUPUtcNow).ToUniversalTime() - $phaseStarted).TotalMinutes -ge $Settings.TestPhaseTimeoutMinutes) {
        & $finish 'Failed' "$action phase timed out after $($Settings.TestPhaseTimeoutMinutes) minutes ($(($test.Devices | ForEach-Object { "$($_.Device): $($_.$action)" }) -join ', '))"
        return $false
    }
    return $true
}

function Invoke-AUPCatalogTest {
    # Runs the test-collection test for published apps (see Get-AUPTestCandidates): starts it,
    # then polls every TestPollSeconds for up to -WaitMinutes. A test still running then is left
    # running; the next run picks it up. The catalog is saved after every poll.
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)]$Settings, [string[]]$AppName, [int]$WaitMinutes = -1, [switch]$Force)

    foreach ($required in 'SiteCode', 'SiteServer', 'TestCollection') {
        if (-not $Settings.$required) { throw "Set $required in settings.json before testing." }
    }
    if ($WaitMinutes -lt 0) { $WaitMinutes = $Settings.TestWaitMinutes }
    $apps = @(Get-AUPTestCandidates -Catalog $Catalog -AppName $AppName -Force:$Force)
    if (-not $apps) {
        Write-AUPLog 'Nothing to test. Publish packages first, or every published version has been tested (use -AppName with -Force to test again).'
        return
    }
    Connect-AUPCMSite -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer

    foreach ($app in $apps) {
        if ($app.Test.Status -eq 'Running' -and $app.Test.ForVersion -eq $app.State.PublishedVersion -and $app.Test.CMName -eq $app.State.PublishedName) {
            Write-AUPLog "$($app.AppName): resuming the $($app.Test.Phase) phase on '$($app.Test.Collection)'"
            continue
        }
        Write-AUPLog "$($app.AppName): testing '$($app.State.PublishedName)' on '$($Settings.TestCollection)'"
        try { Start-AUPAppTest -App $app -Settings $Settings -DataPath $Catalog.DataPath }
        catch {
            $app.Test.Status = 'Failed'; $app.Test.Phase = 'Done'; $app.Test.Reason = "Could not start: $($_.Exception.Message)"
            Write-AUPLog "  $($app.Test.Reason)" 'WARN'
        }
    }
    Save-AUPCatalog $Catalog

    $deadline = (Get-Date).AddMinutes($WaitMinutes)
    $poll = 0
    while ($true) {
        $running = @($apps | Where-Object { $_.Test.Status -eq 'Running' })
        if (-not $running) { break }
        foreach ($app in $running) {
            try { [void](Update-AUPAppTest -App $app -Settings $Settings -DataPath $Catalog.DataPath) }
            catch { Write-AUPLog "  $($app.AppName): status check failed: $($_.Exception.Message)" 'WARN' }
        }
        Save-AUPCatalog $Catalog
        $running = @($apps | Where-Object { $_.Test.Status -eq 'Running' })
        if (-not $running -or (Get-Date) -ge $deadline) { break }

        $poll++
        Write-AUPLog "  Waiting ($poll): $(($running | ForEach-Object { "$($_.Test.CMName) [$($_.Test.Phase)]" }) -join ', ')"
        # Nudge the devices again every few polls; evaluation can need a second trigger once policy arrives
        if ($poll % 4 -eq 0) { foreach ($app in $running) { Request-AUPTestDevices -App $app -Settings $Settings } }
        Start-Sleep -Seconds $Settings.TestPollSeconds
    }

    $still = @($apps | Where-Object { $_.Test.Status -eq 'Running' })
    if ($still) { Write-AUPLog "Still running after $WaitMinutes minute(s): $(($still | ForEach-Object { $_.Id }) -join ', '). Run the Test stage again to keep checking." 'WARN' }
    $rows = @($apps | ForEach-Object {
        [pscustomobject][ordered]@{
            Id = $_.Id; Name = $_.Test.CMName; Status = $_.Test.Status; Phase = $_.Test.Phase
            Devices = (($_.Test.Devices | ForEach-Object { "$($_.Device): install $($_.Install), uninstall $($_.Uninstall)" }) -join '; ')
            Reason = $_.Test.Reason
        }
    })
    $summary = ($rows | Group-Object Status | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ' | '
    Write-AUPLog "Test done. $summary"
    return $rows
}

#endregion

#region Promote

function Invoke-AUPCatalogPromote {
    # Deploys apps whose test passed at the published version to the promote collection
    # (PromotePurpose: Available or Required). Only apps named in -AppName are promoted.
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string[]]$AppName)

    if (-not $Settings.PromoteCollection) { throw 'Set PromoteCollection in settings.json before promoting.' }
    $rows = foreach ($app in Get-AUPCatalogApp -Catalog $Catalog -Name $AppName -EnabledOnly) {
        $row = [pscustomobject][ordered]@{ Id = $app.Id; Name = $app.State.PublishedName; Status = ''; Reason = '' }
        if (-not $app.State.PublishedName) { $row.Status = 'Skipped'; $row.Reason = 'Not published'; $row; continue }
        if ($app.Test.Status -ne 'Passed' -or $app.Test.ForVersion -ne $app.State.PublishedVersion) {
            $row.Status = 'Skipped'
            $row.Reason = "The test of $($app.State.PublishedVersion) has not passed (test status: $(if ($app.Test.Status) { $app.Test.Status } else { 'not run' }))"
            Write-AUPLog "$($app.AppName): $($row.Reason)" 'WARN'
            $row; continue
        }
        try {
            $deployment = New-AUPCMDeployment -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer -AppName $app.State.PublishedName `
                -Collection $Settings.PromoteCollection -Action Install -Purpose $Settings.PromotePurpose -Comment 'AppUpdatePipeline promote'
            $app.Test.PromotedVersion = $app.State.PublishedVersion
            $app.Test.PromotedTo = $Settings.PromoteCollection
            $app.Test.PromotedAt = Format-AUPTime (Get-AUPUtcNow)
            $row.Status = if ($deployment.Created) { 'Promoted' } else { 'AlreadyPromoted' }
            Write-AUPLog "$($app.AppName): '$($app.State.PublishedName)' deployed $($Settings.PromotePurpose) to '$($Settings.PromoteCollection)'"
            Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Promote' -AppId $app.Id -Detail "$($row.Status) '$($app.State.PublishedName)' $($Settings.PromotePurpose) to '$($Settings.PromoteCollection)'"
        }
        catch {
            $row.Status = 'Failed'; $row.Reason = $_.Exception.Message
            Write-AUPLog "$($app.AppName): promote failed: $($row.Reason)" 'WARN'
        }
        $row
    }
    Save-AUPCatalog $Catalog
    return @($rows)
}

#endregion

#region Status

function Get-AUPApprovalState {
    # Whether the app's switches need an operator's approval: '' (not analysed), 'Not needed'
    # (MSI), 'Approved' (approved for the current switches, uninstall and detection) or 'Needed'
    param([Parameter(Mandatory)]$App)

    if (-not $App.Analysis) { return '' }
    try { $spec = Resolve-AUPPackageSpec -Analysis $App.Analysis -Recipe $App.Recipe } catch { return '' }
    if (-not $spec.NeedsConfirmation) { return 'Not needed' }
    if ($App.Approvals.SwitchesConfirmed -and $App.Approvals.SwitchKey -eq $spec.SwitchKey) { return 'Approved' }
    return 'Needed'
}

function Get-AUPCatalogStatus {
    # One summary row per app. Overdue means an update has been available for at least
    # ReviewEveryDays days (the app's own value, else -ReviewEveryDays).
    param([Parameter(Mandatory)]$Catalog, [string[]]$AppName, [int]$ReviewEveryDays = 30)

    # DateTime subtraction ignores Kind, so both sides must be UTC
    $now = (Get-AUPUtcNow).ToUniversalTime()
    foreach ($app in Get-AUPCatalogApp -Catalog $Catalog -Name $AppName) {
        $days = $null
        $firstSeen = ConvertFrom-AUPTime $app.State.LatestFirstSeen
        if ($app.State.Status -eq 'UpdateAvailable' -and $firstSeen) { $days = [int][math]::Floor(($now - $firstSeen).TotalDays) }
        $limit = if ($null -ne $app.ReviewEveryDays) { [int]$app.ReviewEveryDays } else { $ReviewEveryDays }

        [pscustomobject][ordered]@{
            Id          = $app.Id
            AppName     = $app.AppName
            Publisher   = $app.Publisher
            Enabled     = $app.Enabled
            Ignored     = Test-AUPAppIgnored -Catalog $Catalog -App $app
            Deployed    = $app.ConfigMgr.DeployedVersion
            Latest      = $app.State.LatestVersion
            Status      = $app.State.Status
            Source      = $app.State.LatestSource
            Downloaded  = $app.State.DownloadedVersion
            Scan        = $app.Security.Verdict
            Installer   = if ($app.Analysis) { Get-AUPEffectiveInstallerType $app.Analysis } else { '' }
            Confirmed   = [bool]$app.Approvals.SwitchesConfirmed
            Approval    = Get-AUPApprovalState $app
            Packaged    = $app.State.PackagedVersion
            Format      = $app.State.PackageFormat
            Published   = $app.State.PublishedVersion
            CMName      = $app.State.PublishedName
            Lab         = $app.Test.LabStatus
            Test        = if ($app.Test.Status -eq 'Running') { "Running ($($app.Test.Phase))" } else { $app.Test.Status }
            Promoted    = $app.Test.PromotedVersion
            CVEs        = $app.Vulnerability.DeployedCount
            MaxCvss     = $app.Vulnerability.MaxCvss
            KEV         = if ($app.Vulnerability.Status -eq 'Checked') { [bool]$app.Vulnerability.Kev } else { $null }
            Fixed       = $app.Vulnerability.FixedCount
            DaysPending = $days
            Overdue     = ($null -ne $days -and $days -ge $limit)
            LastChecked = $app.State.LastChecked
        }
    }
}

#endregion
