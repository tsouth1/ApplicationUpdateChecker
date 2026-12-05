<#
    AUP.Gui - the WPF window for AppUpdatePipeline (MahApps.Metro).

    The window never runs a pipeline stage itself. Each button runs Invoke-AppUpdatePipeline.ps1
    in a background runspace, with the same stages and parameters as the command line, so the
    GUI and the CLI behave the same way. The log pane shows the run's output as it happens.
    The catalog is reloaded when a run ends. Recipe and settings edits are made directly, and
    only while no run is active, so the catalog has one writer at a time.

    Needs an STA thread (Start-AppUpdatePipeline.ps1 takes care of that) and the MahApps.Metro,
    ControlzEx and Microsoft.Xaml.Behaviors DLLs in AppUpdatePipeline\Lib.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')
# AUP.Shared before AUP.Catalog, so both use the same lock state
Import-Module (Join-Path $PSScriptRoot '..\AUP.Shared\AUP.Shared.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Package\AUP.Package.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Test\AUP.Test.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Catalog\AUP.Catalog.psd1')

$script:State = $null
$script:CliPath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\Invoke-AppUpdatePipeline.ps1'))
$script:MaxLogLines = 5000

#region Actions

# What each button runs. Selection: None (ignores the selection), Optional (the selection is
# used when "selected apps only" is ticked), Any (needs at least one app), One (exactly one).
$script:Actions = [ordered]@{
    ImportCsv  = @{ Stages = @('Import');   Selection = 'None';     Label = 'Import CSV' }
    ImportSccm = @{ Stages = @('Import');   Selection = 'None';     Label = 'Import from ConfigMgr'; Extra = @{ FromSccm = $true } }
    Export     = @{ Stages = @('Export');   Selection = 'None';     Label = 'Export CSV' }
    Check      = @{ Stages = @('Check');    Selection = 'Optional'; Label = 'Check' }
    Cve        = @{ Stages = @('Cve');      Selection = 'Optional'; Label = 'CVE check' }
    Download   = @{ Stages = @('Download'); Selection = 'Optional'; Label = 'Download' }
    Scan       = @{ Stages = @('Scan');     Selection = 'Optional'; Label = 'Scan' }
    Analyze    = @{ Stages = @('Analyze');  Selection = 'Optional'; Label = 'Analyze' }
    Package    = @{ Stages = @('Package');  Selection = 'Optional'; Label = 'Package' }
    Pipeline   = @{ Stages = @('Check', 'Download', 'Scan', 'Analyze', 'Package'); Selection = 'Optional'; Label = 'Check to Package' }
    LabTest    = @{ Stages = @('LabTest');  Selection = 'Optional'; Label = 'Lab test';
                    Confirm = 'Install and uninstall the packages on the lab VMs in Settings ({LabVms})?' }
    Publish    = @{ Stages = @('Publish');  Selection = 'Optional'; Label = 'Publish';
                    Confirm = 'Create the applications in ConfigMgr site {SiteCode}, copy their content to {ContentShare} and distribute it to {DistributionPointGroup}?' }
    Test       = @{ Stages = @('Test');     Selection = 'Optional'; Label = 'Test';
                    Confirm = 'Deploy the published applications as Required to {TestCollection}, then uninstall them again?' }
    TestSite   = @{ Stages = @('TestSite'); Selection = 'None';     Label = 'Test ConfigMgr connection' }
    Remind     = @{ Stages = @('Remind');   Selection = 'Optional'; Label = 'Send reminders';
                    Confirm = 'Mail the reminder digest of due apps to {ReminderTo} through {SmtpServer}?' }
    Approve    = @{ Stages = @('Approve');  Selection = 'One';      Label = 'Approve switches' }
    Override   = @{ Stages = @('Override'); Selection = 'One';      Label = 'Override scan' }
    Supersede  = @{ Stages = @('Supersede'); Selection = 'One';     Label = 'Supersede' }
    Promote    = @{ Stages = @('Promote');  Selection = 'Any';      Label = 'Promote';
                    Confirm = 'Deploy the selected tested applications ({Count}) to {PromoteCollection} as {PromotePurpose}?' }
}

function Get-AUPGuiAction {
    # The definition of one GUI action, as a copy
    param([Parameter(Mandatory)][string]$Name)

    if (-not $script:Actions.Contains($Name)) { throw "Unknown GUI action '$Name'." }
    $definition = $script:Actions[$Name]
    [pscustomobject]@{
        Name      = $Name
        Stages    = @($definition.Stages)
        Selection = $definition.Selection
        Label     = $definition.Label
        Confirm   = [string]$definition.Confirm
        Extra     = if ($definition.Extra) { $definition.Extra.Clone() } else { @{} }
    }
}

function ConvertTo-AUPGuiParameters {
    # The Invoke-AppUpdatePipeline.ps1 parameters for an action. Throws when the selection does
    # not fit the action.
    param(
        [Parameter(Mandatory)][string]$Action,
        [string[]]$SelectedIds = @(),
        [switch]$SelectedOnly,
        [switch]$Force,
        [hashtable]$Extra = @{},
        [string]$DataPath
    )

    $definition = Get-AUPGuiAction $Action
    $selected = @($SelectedIds | Where-Object { $_ })
    $parameters = @{ Stage = [string[]]$definition.Stages }
    if ($DataPath) { $parameters['DataPath'] = $DataPath }

    switch ($definition.Selection) {
        'One' {
            if ($selected.Count -ne 1) { throw "$($definition.Label) works on one app: select exactly one." }
            $parameters['AppName'] = [string[]]$selected
        }
        'Any' {
            if ($selected.Count -lt 1) { throw "$($definition.Label) needs at least one selected app." }
            $parameters['AppName'] = [string[]]$selected
        }
        'Optional' {
            if ($SelectedOnly) {
                if ($selected.Count -lt 1) { throw "'Run stages on selected apps only' is ticked, but no app is selected." }
                $parameters['AppName'] = [string[]]$selected
            }
        }
    }
    if ($Force -and $definition.Selection -ne 'None') { $parameters['Force'] = $true }
    foreach ($key in $definition.Extra.Keys) { $parameters[$key] = $definition.Extra[$key] }
    foreach ($key in $Extra.Keys) { $parameters[$key] = $Extra[$key] }
    return $parameters
}

function Format-AUPGuiConfirm {
    # Fills {Setting} placeholders in a confirmation message from the settings
    param([string]$Message, $Settings, [int]$Count = 0)

    $text = $Message.Replace('{Count}', [string]$Count)
    foreach ($match in [regex]::Matches($Message, '\{(\w+)\}')) {
        $name = $match.Groups[1].Value
        if ($name -eq 'Count') { continue }
        $value = if ($Settings -and $Settings.PSObject.Properties[$name]) { $Settings.$name } else { $null }
        if ($name -eq 'LabVms') { $value = (@($value) | ForEach-Object { $vm = ConvertTo-AUPLabVm $_; "$($vm.Name) [$($vm.Transport)]" }) -join ', ' }
        if (-not $value) { $value = "(no $name set)" }
        $text = $text.Replace("{$name}", [string]$value)
    }
    return $text
}

#endregion

#region Background jobs

function Start-AUPGuiJob {
    # Runs a script (Invoke-AppUpdatePipeline.ps1) with parameters in a background runspace.
    # Read its progress with Receive-AUPGuiJob.
    param([Parameter(Mandatory)][string]$ScriptPath, [hashtable]$Parameters = @{}, [string]$Label = '')

    $sessionState = [initialsessionstate]::CreateDefault()
    $sessionState.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass
    $runspace = [runspacefactory]::CreateRunspace($sessionState)
    $runspace.Open()
    $shell = [powershell]::Create()
    $shell.Runspace = $runspace
    [void]$shell.AddCommand($ScriptPath)
    foreach ($key in $Parameters.Keys) { [void]$shell.AddParameter($key, $Parameters[$key]) }
    # Tables the script prints arrive as text, as in a console
    [void]$shell.AddCommand('Out-String').AddParameter('Stream', $true).AddParameter('Width', 220)

    # ($input is an automatic variable, so the input collection gets another name)
    $inputData = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $inputData.Complete()
    $output = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $handle = $shell.BeginInvoke($inputData, $output)

    [pscustomobject]@{
        Label       = $Label
        Shell       = $shell
        Runspace    = $runspace
        Handle      = $handle
        Output      = $output
        Started     = Get-Date
        InfoRead    = 0
        OutputRead  = 0
        ErrorRead   = 0
        WarningRead = 0
        Completed   = $false
        Failed      = $false
        Stopped     = $false
    }
}

function Receive-AUPGuiJob {
    # New log lines from a job since the last call: Write-Host lines (the AUP log), printed
    # tables, warnings and errors. When the run has ended, sets Completed, and Failed when it
    # ended with an error. Returns the new lines.
    param([Parameter(Mandatory)]$Job)

    $lines = New-Object System.Collections.Generic.List[string]
    $streams = $Job.Shell.Streams

    $count = $streams.Information.Count
    for ($i = $Job.InfoRead; $i -lt $count; $i++) { $lines.Add([string]$streams.Information[$i].MessageData) }
    $Job.InfoRead = $count

    $count = $Job.Output.Count
    for ($i = $Job.OutputRead; $i -lt $count; $i++) {
        $text = ([string]$Job.Output[$i]).TrimEnd()
        if ($text) { $lines.Add($text) }
    }
    $Job.OutputRead = $count

    $count = $streams.Warning.Count
    for ($i = $Job.WarningRead; $i -lt $count; $i++) { $lines.Add("WARNING: $($streams.Warning[$i].Message)") }
    $Job.WarningRead = $count

    $count = $streams.Error.Count
    for ($i = $Job.ErrorRead; $i -lt $count; $i++) { $lines.Add("ERROR: $($streams.Error[$i].Exception.Message)"); $Job.Failed = $true }
    $Job.ErrorRead = $count

    if (-not $Job.Completed -and $Job.Handle.IsCompleted) {
        $Job.Completed = $true
        try { [void]$Job.Shell.EndInvoke($Job.Handle) }
        catch {
            $message = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }
            if ($Job.Stopped) { $lines.Add('Stopped.') }
            else { $lines.Add("ERROR: $message"); $Job.Failed = $true }
        }
        if ($Job.Shell.InvocationStateInfo.State -eq 'Failed' -and -not $Job.Stopped) { $Job.Failed = $true }
    }
    return $lines.ToArray()
}

function Stop-AUPGuiJob {
    # Asks a running job to stop. Its state is read by Receive-AUPGuiJob as usual.
    param([Parameter(Mandatory)]$Job)
    $Job.Stopped = $true
    [void]$Job.Shell.BeginStop($null, $null)
}

function Close-AUPGuiJob {
    # Releases a finished job's runspace
    param([Parameter(Mandatory)]$Job)
    try { $Job.Shell.Dispose() } catch { }
    try { $Job.Runspace.Dispose() } catch { }
}

#endregion

#region Settings form

# How each setting is shown. Kinds: Text, Number, Bool, Choice, List (comma separated), Json.
$script:SettingFields = @(
    @{ Key = 'DefaultArchitecture'; Group = 'General'; Kind = 'Choice'; Choices = @('x64', 'x86', 'arm64'); Help = 'Architecture of installers to look up and download.' }
    @{ Key = 'SearchMode'; Group = 'General'; Kind = 'Choice'; Choices = @('FirstMatch', 'Highest'); Help = 'FirstMatch stops at the first source that answers; Highest asks every source.' }
    @{ Key = 'Sources'; Group = 'General'; Kind = 'List'; Help = 'Version sources to use, comma separated (blank: all). Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub, Scoop.' }
    @{ Key = 'NoIdLookup'; Group = 'General'; Kind = 'Bool'; Help = 'Skip the automatic WinGet, Evergreen and Chocolatey id lookup.' }
    @{ Key = 'Scope'; Group = 'General'; Kind = 'Choice'; Choices = @('machine', 'user'); Help = 'Installer scope preferred from winget manifests.' }
    @{ Key = 'SkipHashCheck'; Group = 'General'; Kind = 'Bool'; Help = 'Keep downloads whose SHA256 does not match the manifest (not recommended).' }
    @{ Key = 'ReviewEveryDays'; Group = 'General'; Kind = 'Number'; Help = 'An update pending this many days is overdue.' }
    @{ Key = 'DownloadRoot'; Group = 'Folders'; Kind = 'Text'; Help = 'Where installers are downloaded.' }
    @{ Key = 'PackageRoot'; Group = 'Folders'; Kind = 'Text'; Help = 'Where packages are built. Keep it short: PSADT nests files 96 characters deep.' }
    @{ Key = 'ReportRoot'; Group = 'Folders'; Kind = 'Text'; Help = 'Where reports and logs are written.' }
    @{ Key = 'SevenZipPath'; Group = 'Folders'; Kind = 'Text'; Help = '7z.exe; blank finds it in Program Files or on PATH.' }
    @{ Key = 'SiteCode'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Site code, e.g. PS1.' }
    @{ Key = 'SiteServer'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'SMS Provider server, e.g. cm01.contoso.local.' }
    @{ Key = 'ContentShare'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'UNC path ConfigMgr reads content from, e.g. \\server\Sources.' }
    @{ Key = 'ContentLocalPath'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Optional: the same share as a local path, used when running on the share host.' }
    @{ Key = 'ContentFolderPattern'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Folder below the share. Tokens: {Publisher} {Name} {Version} {Arch} {AppId}.' }
    @{ Key = 'DistributionPointGroup'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'DP group the content is distributed to.' }
    @{ Key = 'AppNameTemplate'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Application name. Tokens: {Name} {Arch} {Version} {Publisher}.' }
    @{ Key = 'SupersedenceMode'; Group = 'ConfigMgr'; Kind = 'Choice'; Choices = @('Manual', 'Automatic'); Help = 'Manual: supersede per app with the Supersede button.' }
    @{ Key = 'CMApplicationFolder'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Optional console folder under Application for new applications.' }
    @{ Key = 'EstimatedRuntimeMins'; Group = 'ConfigMgr'; Kind = 'Number'; Help = 'Estimated installation time of new deployment types.' }
    @{ Key = 'MaximumRuntimeMins'; Group = 'ConfigMgr'; Kind = 'Number'; Help = 'Maximum allowed run time of new deployment types (also the lab test timeout).' }
    @{ Key = 'TestCollection'; Group = 'Testing'; Kind = 'Text'; Help = 'Collection the Test stage deploys to.' }
    @{ Key = 'PromoteCollection'; Group = 'Testing'; Kind = 'Text'; Help = 'Collection tested apps are promoted to.' }
    @{ Key = 'PromotePurpose'; Group = 'Testing'; Kind = 'Choice'; Choices = @('Available', 'Required'); Help = 'Deployment purpose used when promoting.' }
    @{ Key = 'TestWaitMinutes'; Group = 'Testing'; Kind = 'Number'; Help = 'How long one Test run waits; a test still running continues at the next run.' }
    @{ Key = 'TestPollSeconds'; Group = 'Testing'; Kind = 'Number'; Help = 'Seconds between status checks during a test.' }
    @{ Key = 'TestPhaseTimeoutMinutes'; Group = 'Testing'; Kind = 'Number'; Help = 'An install or uninstall phase that takes longer fails the test.' }
    @{ Key = 'UseClientChannel'; Group = 'Testing'; Kind = 'Bool'; Help = 'Read and nudge test devices over WinRM when they answer (faster results).' }
    @{ Key = 'LabVms'; Group = 'Testing'; Kind = 'Json'; Help = 'Lab VMs for the Lab test, as JSON: [ { "Name": "VM1", "Transport": "WinRM" }, { "Name": "VM2", "Transport": "SSH", "User": "CORP\\op" } ]' }
    @{ Key = 'AdminGroups'; Group = 'Shared mode'; Kind = 'List'; Help = 'AD groups whose members are Admins (publish, promote, approve, override, settings), e.g. CORP\AUP-Admins. With no Admin or Operator groups set, everyone is Admin.' }
    @{ Key = 'OperatorGroups'; Group = 'Shared mode'; Kind = 'List'; Help = 'AD groups whose members are Operators (check, download, package, lab test, test, recipes). Everyone else is a Viewer.' }
    @{ Key = 'SmtpServer'; Group = 'Reminders (optional)'; Kind = 'Text'; Help = 'SMTP relay for reminder mails. Blank: reminders are skipped and nothing else is affected.' }
    @{ Key = 'SmtpPort'; Group = 'Reminders (optional)'; Kind = 'Number'; Help = '25 for an internal relay, 587 for submission with TLS.' }
    @{ Key = 'SmtpUseSsl'; Group = 'Reminders (optional)'; Kind = 'Bool'; Help = 'Use TLS (STARTTLS) to the relay.' }
    @{ Key = 'SmtpFrom'; Group = 'Reminders (optional)'; Kind = 'Text'; Help = 'Sender address, e.g. appupdates@contoso.com.' }
    @{ Key = 'SmtpUser'; Group = 'Reminders (optional)'; Kind = 'Text'; Help = 'Only for a relay that needs a login; the password is your SMTP_PASSWORD key above.' }
    @{ Key = 'ReminderTo'; Group = 'Reminders (optional)'; Kind = 'List'; Help = 'Recipients, comma separated, e.g. a team mailbox.' }
    @{ Key = 'ReminderIncludeKev'; Group = 'Reminders (optional)'; Kind = 'Bool'; Help = 'List apps with a known exploited CVE in the deployed version at once, not only when overdue.' }
    @{ Key = 'CveCacheHours'; Group = 'CVE'; Kind = 'Number'; Help = 'How long NVD, EPSS and KEV answers are reused before asking again. Your NVD_API_KEY (Your keys, above) makes lookups about ten times faster.' }
    @{ Key = 'LockStaleMinutes'; Group = 'Shared mode'; Kind = 'Number'; Help = 'A catalog lock without a heartbeat for this long belongs to a run that died, and is taken over.' }
    @{ Key = 'RetryCount'; Group = 'General'; Kind = 'Number'; Help = 'Retries after a timeout, a dropped connection, HTTP 429 or a 5xx error (0 turns retries off). Interrupted downloads continue where they stopped.' }
    @{ Key = 'RetryDelaySeconds'; Group = 'General'; Kind = 'Number'; Help = 'First wait before a retry; each further wait doubles. A server''s Retry-After is honoured.' }
    @{ Key = 'DriverOs'; Group = 'Drivers hub'; Kind = 'Choice'; Choices = @('Windows11', 'Windows10'); Help = 'Windows version whose driver packs the drivers hub tracks.' }
    @{ Key = 'DriverOsRelease'; Group = 'Drivers hub'; Kind = 'Text'; Help = 'Release, e.g. 24H2. Blank: the newest release a vendor has a pack for.' }
    @{ Key = 'DriverSourceShare'; Group = 'Drivers hub'; Kind = 'Text'; Help = 'UNC folder for extracted driver packs, e.g. \\server\Sources\DriverSources.' }
    @{ Key = 'DriverPackageShare'; Group = 'Drivers hub'; Kind = 'Text'; Help = 'UNC folder for driver package content (DriverPackage mode).' }
    @{ Key = 'DriverPackageMode'; Group = 'Drivers hub'; Kind = 'Choice'; Choices = @('DriverPackage', 'Package'); Help = 'DriverPackage imports the drivers into the driver catalog; Package makes a standard package for DISM in a task sequence.' }
    @{ Key = 'DriverPackageNameTemplate'; Group = 'Drivers hub'; Kind = 'Text'; Help = 'Package name; {Make} {Model} {Os} {OsRelease} {ReleaseId}.' }
    @{ Key = 'BiosPackageShare'; Group = 'BIOS hub'; Kind = 'Text'; Help = 'UNC folder for BIOS package content, e.g. \\server\Sources\BiosPackages.' }
    @{ Key = 'BiosPackageNameTemplate'; Group = 'BIOS hub'; Kind = 'Text'; Help = 'Package name; {Vendor} {Name} {Version} {Id}.' }
    @{ Key = 'BiosPasswordCollection'; Group = 'BIOS hub'; Kind = 'Text'; Help = 'Device collection that gets the masked variables AUPBiosPassword / AUPBiosNewPassword from your BIOS_PASSWORD / BIOS_NEW_PASSWORD keys.' }
)

# The role each GUI action needs (the stage names map through Get-AUPStageRole)
$script:ActionStages = @{
    ImportCsv = 'Import'; ImportSccm = 'Import'; Export = 'Export'; Check = 'Check'; Cve = 'Cve'; Download = 'Download'; Scan = 'Scan'
    Analyze = 'Analyze'; Package = 'Package'; Pipeline = 'Package'; LabTest = 'LabTest'; Publish = 'Publish'; Test = 'Test'
    TestSite = 'TestSite'; Approve = 'Approve'; Override = 'Override'; Supersede = 'Supersede'; Promote = 'Promote'
    Remind = 'Remind'
}

function Test-AUPGuiActionAllowed {
    # $true when -Role may run the GUI action -Name
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Role)
    return (Test-AUPRoleAllows -Role $Role -Stage $script:ActionStages[$Name])
}

function Get-AUPSettingsFields {
    # One field per setting: Key, Group, Kind, Choices, Help and Value (text, or bool for Bool).
    # Settings without a field definition are shown as Text under Other.
    param([Parameter(Mandatory)]$Settings)

    $known = @{}
    foreach ($field in $script:SettingFields) { $known[$field.Key] = $field }
    $keys = @($Settings.PSObject.Properties.Name | Where-Object { $_ -ne 'DataPath' })
    $ordered = @($script:SettingFields | ForEach-Object { $_.Key } | Where-Object { $keys -contains $_ }) + @($keys | Where-Object { -not $known.ContainsKey($_) })

    foreach ($key in $ordered) {
        $definition = if ($known.ContainsKey($key)) { $known[$key] } else { @{ Key = $key; Group = 'Other'; Kind = 'Text'; Help = '' } }
        $value = $Settings.$key
        $display = switch ($definition.Kind) {
            'Bool'   { [bool]$value }
            'List'   { (@($value) | Where-Object { $_ }) -join ', ' }
            'Json'   { if (@($value).Count) { ConvertTo-Json -InputObject @($value) -Depth 4 } else { '[]' } }
            default  { [string]$value }
        }
        [pscustomobject][ordered]@{
            Key     = $key
            Group   = $definition.Group
            Kind    = $definition.Kind
            Choices = @($definition.Choices)
            Help    = [string]$definition.Help
            Value   = $display
        }
    }
}

function ConvertFrom-AUPSettingsFields {
    # Applies form values (Key -> text, or bool for Bool fields) to a copy of the settings.
    # Returns Settings and Errors; save only when Errors is empty.
    param([Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][hashtable]$Values)

    $copy = $Settings.PSObject.Copy()
    $errors = @()
    foreach ($field in Get-AUPSettingsFields -Settings $Settings) {
        if (-not $Values.ContainsKey($field.Key)) { continue }
        $raw = $Values[$field.Key]
        switch ($field.Kind) {
            'Bool' { $copy.($field.Key) = [bool]$raw }
            'Number' {
                $number = 0
                if ([int]::TryParse(([string]$raw).Trim(), [ref]$number) -and $number -ge 0) { $copy.($field.Key) = $number }
                else { $errors += "$($field.Key) must be a whole number of 0 or more." }
            }
            'Choice' {
                $text = ([string]$raw).Trim()
                $match = $field.Choices | Where-Object { $_ -eq $text } | Select-Object -First 1
                if ($match) { $copy.($field.Key) = $match } else { $errors += "$($field.Key) must be one of: $($field.Choices -join ', ')." }
            }
            'List' { $copy.($field.Key) = @(([string]$raw) -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
            'Json' {
                $text = ([string]$raw).Trim()
                if (-not $text) { $text = '[]' }
                try {
                    # Windows PowerShell 5.1 emits a JSON array as one object; foreach unrolls it
                    $parsed = ConvertFrom-Json -InputObject $text
                    $items = @(foreach ($entry in $parsed) { if ($entry) { $entry } })
                    foreach ($item in $items) { [void](ConvertTo-AUPLabVm $item) }
                    $copy.($field.Key) = $items
                }
                catch { $errors += "$($field.Key) is not valid: $($_.Exception.Message)" }
            }
            default { $copy.($field.Key) = ([string]$raw).Trim() }
        }
    }
    [pscustomobject]@{ Settings = $copy; Errors = $errors }
}

#endregion

#region App details

function Get-AUPAppDetailText {
    # A readable summary of one catalog app for the detail pane
    param([Parameter(Mandatory)]$App)

    $lines = New-Object System.Collections.Generic.List[string]
    $add = { param($label, $value) if ($null -ne $value -and "$value" -ne '') { $lines.Add(('{0,-16} {1}' -f "$label`:", $value)) } }
    $section = { param($title) if ($lines.Count) { $lines.Add('') }; $lines.Add("-- $title") }

    & $section 'App'
    & $add 'Id' $App.Id
    & $add 'Publisher' $App.Publisher
    & $add 'Enabled' $App.Enabled
    & $add 'ConfigMgr app' $App.ConfigMgr.ApplicationName
    & $add 'Deployed' $App.ConfigMgr.DeployedVersion

    & $section 'Version'
    & $add 'Status' $App.State.Status
    & $add 'Latest' $(if ($App.State.LatestVersion) { "$($App.State.LatestVersion) from $($App.State.LatestSource)" })
    & $add 'First seen' $App.State.LatestFirstSeen
    & $add 'Last checked' $App.State.LastChecked
    $lookup = @($App.Lookup.PSObject.Properties | Where-Object { $_.Value } | ForEach-Object { "$($_.Name)=$($_.Value)" })
    & $add 'Lookup' ($lookup -join '; ')

    $vulnerability = $App.Vulnerability
    if ($vulnerability -and ($vulnerability.Cpe -or $vulnerability.Status)) {
        & $section 'CVEs'
        & $add 'CPE' $(if ($vulnerability.Cpe) { "$($vulnerability.Cpe)$(if ($vulnerability.CpeSource) { "  ($($vulnerability.CpeSource))" })" })
        if ($vulnerability.Status -eq 'Checked') {
            & $add 'Deployed' "$($vulnerability.DeployedVersion): $($vulnerability.DeployedCount) CVE(s), max CVSS $($vulnerability.MaxCvss), max EPSS $($vulnerability.MaxEpss)"
            & $add 'Update' "$($vulnerability.LatestVersion) fixes $($vulnerability.FixedCount), leaves $($vulnerability.LatestCount)"
            & $add 'Known exploited' $(if ($vulnerability.Kev) { "YES: $(@($vulnerability.KevIds) -join ', ')" } else { 'no' })
            foreach ($cve in @($vulnerability.Top) | Select-Object -First 8) {
                if ($cve) { & $add "  $($cve.Id)" ("CVSS $($cve.Cvss) $($cve.Severity), EPSS $($cve.Epss)" + $(if ($cve.Kev) { ', KEV' })) }
            }
            & $add 'Checked' "$($vulnerability.CheckedAt) ($($vulnerability.Source))"
        }
        elseif ($vulnerability.Status) { & $add 'Status' "$($vulnerability.Status): $($vulnerability.Error)" }
    }

    & $section 'Download'
    & $add 'Version' $App.State.DownloadedVersion
    & $add 'File' $App.State.DownloadedFile
    & $add 'Method' $(if ($App.State.DownloadMethod) { "$($App.State.DownloadMethod), hash checked: $($App.State.DownloadHashChecked)" })

    & $section 'Scan'
    & $add 'Verdict' $App.Security.Verdict
    & $add 'Reason' $App.Security.Reason
    & $add 'Signer' $App.Security.Signer
    & $add 'Trusted signer' $App.Security.TrustedSigner
    & $add 'SHA256' $App.Security.Sha256
    if ($App.Security.Override) { & $add 'Override' "$($App.Security.Override.By) at $($App.Security.Override.At): $($App.Security.Override.Reason)" }

    if ($App.Analysis) {
        $spec = $null
        try { $spec = Resolve-AUPPackageSpec -Analysis $App.Analysis -Recipe $App.Recipe } catch { }
        & $section 'Analysis'
        & $add 'Installer' $(if ($App.Analysis.PayloadMode -eq 'Extract') { "$($App.Analysis.InstallerType), runs $($App.Analysis.InnerInstaller) ($($App.Analysis.InnerType))" } else { $App.Analysis.InstallerType })
        & $add 'Product' (("$($App.Analysis.ProductName) $($App.Analysis.ProductVersion)").Trim())
        & $add 'Product code' $App.Analysis.ProductCode
        & $add 'Scope' $App.Analysis.Scope
        if ($spec) {
            & $add 'Format' $spec.Format
            & $add 'Install args' $(if ($spec.InstallArgs) { "$($spec.InstallArgs)  ($($App.Analysis.SwitchSource))" } else { '(none)' })
            & $add 'Uninstall' (("$($spec.UninstallMethod) $($spec.UninstallArgs) $($spec.UninstallCommand)").Trim())
            & $add 'Detection' ($spec.Detection | ConvertTo-Json -Compress -Depth 4)
            & $add 'Approved' $(if (-not $spec.NeedsConfirmation) { 'not needed (MSI)' }
                                 elseif ($App.Approvals.SwitchesConfirmed -and $App.Approvals.SwitchKey -eq $spec.SwitchKey) { "yes, by $($App.Approvals.ConfirmedBy) at $($App.Approvals.ConfirmedAt)" }
                                 else { 'NO - review the switches, then Approve' })
        }
        & $add 'Notes' $App.Analysis.Notes
    }

    & $section 'Package and publish'
    & $add 'Packaged' $(if ($App.State.PackagedVersion) { "$($App.State.PackagedVersion) ($($App.State.PackageFormat))" })
    & $add 'Package path' $App.State.PackagePath
    & $add 'Published' $(if ($App.State.PublishedName) { "$($App.State.PublishedName) at $($App.State.LastPublished)" })
    & $add 'Content' $App.State.PublishedContent
    & $add 'Supersedes' $App.State.SupersededName

    & $section 'Testing'
    & $add 'Lab test' $(if ($App.Test.LabStatus) { "$($App.Test.LabStatus) ($($App.Test.LabForVersion))" })
    foreach ($result in @($App.Test.LabResults)) { if ($result) { & $add '  VM' "$($result.Vm) [$($result.Transport)] $($result.Status)$(if ($result.Reason) { ': ' + $result.Reason })" } }
    & $add 'Collection test' $(if ($App.Test.Status) { "$($App.Test.Status) on $($App.Test.Collection) ($($App.Test.ForVersion))" })
    foreach ($device in @($App.Test.Devices)) { if ($device) { & $add '  Device' "$($device.Device): install $($device.Install), uninstall $($device.Uninstall)" } }
    & $add 'Reason' $App.Test.Reason
    & $add 'Promoted' $(if ($App.Test.PromotedVersion) { "$($App.Test.PromotedVersion) to $($App.Test.PromotedTo) at $($App.Test.PromotedAt)" })
    if ($App.PSObject.Properties['Reminder'] -and $App.Reminder.LastSentAt) {
        & $add 'Last reminder' "$($App.Reminder.LastSentAt) for $($App.Reminder.LastSentVersion): $($App.Reminder.LastReason)"
    }

    $problems = @(
        @('Check', $App.State.LastError), @('Download', $App.State.DownloadError),
        @('Package', $App.State.PackageError), @('Publish', $App.State.PublishError)
    ) | Where-Object { $_[1] }
    if ($problems) {
        & $section 'Last errors'
        foreach ($problem in $problems) { & $add $problem[0] $problem[1] }
    }
    return ($lines -join [Environment]::NewLine)
}

#endregion

#region Window

function Import-AUPGuiLibraries {
    # Loads WPF and the MahApps.Metro, ControlzEx and Xaml.Behaviors DLLs
    param([string]$LibPath = (Join-Path $PSScriptRoot '..\..\Lib'))

    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
    foreach ($dll in 'Microsoft.Xaml.Behaviors.dll', 'ControlzEx.dll', 'MahApps.Metro.dll') {
        $name = [IO.Path]::GetFileNameWithoutExtension($dll)
        if ([AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq $name }) { continue }
        $path = Join-Path $LibPath $dll
        if (-not (Test-Path -LiteralPath $path)) { throw "$dll not found in $LibPath." }
        Add-Type -Path $path
    }
}

function New-AUPMainWindow {
    # Loads MainWindow.xaml and returns Window and Controls (every x:Name element)
    param([string]$XamlPath = (Join-Path $PSScriptRoot 'MainWindow.xaml'))

    $xaml = [IO.File]::ReadAllText($XamlPath)
    $window = [Windows.Markup.XamlReader]::Parse($xaml)
    $controls = @{}
    foreach ($match in [regex]::Matches($xaml, 'x:Name="(\w+)"')) {
        $name = $match.Groups[1].Value
        $controls[$name] = $window.FindName($name)
    }
    [pscustomobject]@{ Window = $window; Controls = $controls }
}

function Add-AUPGuiLog {
    param([string[]]$Lines)
    if (-not $Lines) { return }
    $box = $script:State.Controls.LogBox
    $box.AppendText(($Lines -join [Environment]::NewLine) + [Environment]::NewLine)
    if ($box.LineCount -gt $script:MaxLogLines) {
        $text = $box.Text
        $cut = $text.IndexOf("`n", [Math]::Max(0, $text.Length - 400000))
        if ($cut -gt 0) { $box.Text = $text.Substring($cut + 1) }
    }
    $box.ScrollToEnd()
}

function Show-AUPGuiMessage {
    # A MahApps message dialog. -Ask shows Yes/No and returns $true for Yes.
    param([string]$Title, [string]$Message, [switch]$Ask)

    $style = if ($Ask) { [MahApps.Metro.Controls.Dialogs.MessageDialogStyle]::AffirmativeAndNegative } else { [MahApps.Metro.Controls.Dialogs.MessageDialogStyle]::Affirmative }
    $settings = New-Object MahApps.Metro.Controls.Dialogs.MetroDialogSettings
    if ($Ask) { $settings.AffirmativeButtonText = 'Yes'; $settings.NegativeButtonText = 'No' }
    $result = [MahApps.Metro.Controls.Dialogs.DialogManager]::ShowModalMessageExternal($script:State.Window, $Title, $Message, $style, $settings)
    return ($result -eq [MahApps.Metro.Controls.Dialogs.MessageDialogResult]::Affirmative)
}

function Read-AUPGuiInput {
    # A MahApps input dialog; returns the text, or $null when cancelled
    param([string]$Title, [string]$Message, [string]$Default = '')
    $settings = New-Object MahApps.Metro.Controls.Dialogs.MetroDialogSettings
    $settings.DefaultText = $Default
    return [MahApps.Metro.Controls.Dialogs.DialogManager]::ShowModalInputExternal($script:State.Window, $Title, $Message, $settings)
}

function Invoke-AUPGuiSafely {
    # Runs a UI handler; an error is shown in a dialog and the log instead of being lost
    param([scriptblock]$Action)
    try { & $Action }
    catch {
        Add-AUPGuiLog "ERROR: $($_.Exception.Message)"
        [void](Show-AUPGuiMessage -Title 'AppUpdatePipeline' -Message $_.Exception.Message)
    }
}

function Get-AUPGuiSelectedIds {
    @($script:State.Controls.AppGrid.SelectedItems | ForEach-Object { $_.Id })
}

function Get-AUPGuiApp {
    param([string]$Id)
    $script:State.Catalog.Apps | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
}

function Update-AUPGuiCatalog {
    # Reloads catalog.json and settings, then refreshes the grid, audit log and detail pane
    $state = $script:State
    $selected = @(Get-AUPGuiSelectedIds)
    $state.Settings = Get-AUPSettings -DataPath $state.DataPath
    $state.Catalog = Get-AUPCatalog -DataPath $state.DataPath
    $state.CatalogStamp = Get-AUPGuiCatalogStamp
    $state.Rows = @(Get-AUPCatalogStatus -Catalog $state.Catalog -ReviewEveryDays $state.Settings.ReviewEveryDays)
    $state.Role = Get-AUPUserRole -Settings $state.Settings
    $state.Controls.RoleText.Text = "$($state.Role.User): $($state.Role.Role)" + $(if (-not $state.Role.Configured) { ' (no role groups set)' } elseif ($state.Role.Group) { " via $($state.Role.Group)" })
    if (-not $state.Job) { Set-AUPGuiBusy -Busy $false }
    Update-AUPGuiGrid -SelectIds $selected

    $entries = @(Get-AUPAuditLog -DataPath $state.DataPath -Last 1000)
    [array]::Reverse($entries)
    $state.Controls.AuditGrid.ItemsSource = $entries
    $state.Window.Title = "AppUpdatePipeline - $($state.Catalog.Apps.Count) app(s) - $($state.DataPath)"
}

function Update-AUPGuiGrid {
    # Shows the catalog rows that match the filter box, keeping the selection
    param([string[]]$SelectIds)
    $state = $script:State
    $filter = $state.Controls.FilterBox.Text
    $rows = if ($filter) {
        @($state.Rows | Where-Object { $_.Id -like "*$filter*" -or $_.AppName -like "*$filter*" -or $_.Status -like "*$filter*" })
    } else { $state.Rows }
    $grid = $state.Controls.AppGrid
    $grid.ItemsSource = @($rows)
    if ($SelectIds) {
        foreach ($row in $grid.Items) { if ($SelectIds -contains $row.Id) { [void]$grid.SelectedItems.Add($row) } }
    }
    Show-AUPGuiDetail
}

function Show-AUPGuiDetail {
    # Fills the detail pane and recipe editor from the first selected app
    $state = $script:State
    $c = $state.Controls
    $ids = @(Get-AUPGuiSelectedIds)
    $app = if ($ids.Count) { Get-AUPGuiApp $ids[0] } else { $null }
    if (-not $app) {
        $c.DetailTitle.Text = if ($state.Catalog.Apps.Count) { 'Select an app' } else { 'The catalog is empty: import apps from a CSV or from ConfigMgr' }
        $c.DetailText.Text = ''
        $c.RecipeBox.IsEnabled = $false
        return
    }
    $c.DetailTitle.Text = if ($ids.Count -gt 1) { "$($app.AppName)  (+$($ids.Count - 1) more selected)" } else { $app.AppName }
    $c.DetailText.Text = Get-AUPAppDetailText -App $app
    $c.RecipeFormat.SelectedItem = if ($app.Recipe.Format) { [string]$app.Recipe.Format } else { 'Auto' }
    $c.RecipeInstallArgs.Text = [string]$app.Recipe.InstallArgs
    $c.RecipeUninstallArgs.Text = [string]$app.Recipe.UninstallArgs
    $c.RecipeUninstallCommand.Text = [string]$app.Recipe.UninstallCommand
    $c.RecipeCloseProcesses.Text = (@($app.Recipe.CloseProcesses) | Where-Object { $_ }) -join ', '
    $c.RecipeCpe.Text = [string]$app.Vulnerability.Cpe
    $c.RecipeBox.IsEnabled = ($ids.Count -eq 1 -and -not $state.Job -and $state.Role -and (Test-AUPRoleAllows -Role $state.Role.Role -Stage 'Recipe'))
}

function Assert-AUPGuiRole {
    # Throws when the user's role may not run -Stage
    param([Parameter(Mandatory)][string]$Stage)
    $role = $script:State.Role
    if (-not (Test-AUPRoleAllows -Role $role.Role -Stage $Stage)) {
        throw "$($role.User) has the $($role.Role) role; this needs $(Get-AUPStageRole $Stage)."
    }
}

function Invoke-AUPGuiLocked {
    # Runs a quick catalog or settings edit while holding the data folder's lock, so it never
    # overlaps another user's run; the edit reloads the catalog inside the lock
    param([Parameter(Mandatory)][string]$Purpose, [Parameter(Mandatory)][scriptblock]$Action)
    $state = $script:State
    [void](Enter-AUPLock -DataPath $state.DataPath -Purpose $Purpose -WaitSeconds 10 -StaleMinutes $state.Settings.LockStaleMinutes)
    try { & $Action }
    finally { Exit-AUPLock }
}

function Save-AUPGuiRecipe {
    # Saves the recipe editor into the catalog; only fields that changed are written
    Assert-AUPGuiRole 'Recipe'
    Invoke-AUPGuiLocked -Purpose 'Recipe edit' -Action { Save-AUPGuiRecipeCore }
}

function Save-AUPGuiRecipeCore {
    $state = $script:State
    $c = $state.Controls
    $ids = @(Get-AUPGuiSelectedIds)
    if ($ids.Count -ne 1) { throw 'Select one app to change its recipe.' }
    $catalog = Get-AUPCatalog -DataPath $state.DataPath
    $app = $catalog.Apps | Where-Object { $_.Id -eq $ids[0] } | Select-Object -First 1
    if (-not $app) { throw "App $($ids[0]) is no longer in the catalog." }

    $wanted = @{
        Format           = [string]$c.RecipeFormat.SelectedItem
        InstallArgs      = $c.RecipeInstallArgs.Text.Trim()
        UninstallArgs    = $c.RecipeUninstallArgs.Text.Trim()
        UninstallCommand = $c.RecipeUninstallCommand.Text.Trim()
    }
    $changes = @{}
    foreach ($key in $wanted.Keys) { if ([string]$app.Recipe.$key -ne $wanted[$key]) { $changes[$key] = $wanted[$key] } }
    $processes = @(ConvertTo-AUPStringArray $c.RecipeCloseProcesses.Text)
    if ((@($app.Recipe.CloseProcesses) -join ',') -ne ($processes -join ',')) { $changes['CloseProcesses'] = [string[]]$processes }
    $cpe = $c.RecipeCpe.Text.Trim()
    $cpeChanged = $cpe -ne [string]$app.Vulnerability.Cpe
    if (-not $changes.Count -and -not $cpeChanged) { Add-AUPGuiLog "$($app.Id): recipe unchanged"; return }

    if ($cpeChanged) { [void](Set-AUPCatalogApp -Catalog $catalog -Id $app.Id -Cpe $cpe); $changes['Cpe'] = $cpe }
    $recipeChanges = @{} + $changes
    $recipeChanges.Remove('Cpe')
    if ($recipeChanges.Count) { [void](Set-AUPAppRecipe -Catalog $catalog -Id $app.Id @recipeChanges) }
    Save-AUPCatalog $catalog
    Add-AUPGuiLog "$($app.Id): recipe saved ($(($changes.Keys | Sort-Object) -join ', ')). Run Analyze or Package; changed switches need a new approval."
    Update-AUPGuiCatalog
}

function Update-AUPGuiSettingsForm {
    # Builds the settings form from the current settings
    $state = $script:State
    $panel = $state.Controls.SettingsPanel
    $panel.Children.Clear()
    $state.SettingControls = @{}
    $state.Controls.DataPathText.Text = "Data folder: $($state.DataPath)"
    $group = ''
    foreach ($field in Get-AUPSettingsFields -Settings $state.Settings) {
        if ($field.Group -ne $group) {
            $group = $field.Group
            $header = New-Object Windows.Controls.TextBlock
            $header.Text = $group
            $header.FontSize = 16
            $header.FontWeight = 'SemiBold'
            $header.Margin = '0,14,0,4'
            [void]$panel.Children.Add($header)
        }
        $row = New-Object Windows.Controls.Grid
        $row.Margin = '0,3,0,3'
        foreach ($width in 220, 480) { $column = New-Object Windows.Controls.ColumnDefinition; $column.Width = $width; $row.ColumnDefinitions.Add($column) }
        $column = New-Object Windows.Controls.ColumnDefinition; $column.Width = '*'; $row.ColumnDefinitions.Add($column)

        $label = New-Object Windows.Controls.TextBlock
        $label.Text = $field.Key
        $label.VerticalAlignment = 'Center'
        [void]$row.Children.Add($label)

        $control = switch ($field.Kind) {
            'Bool' { $box = New-Object Windows.Controls.CheckBox; $box.IsChecked = $field.Value; $box.VerticalAlignment = 'Center'; $box }
            'Choice' { $box = New-Object Windows.Controls.ComboBox; foreach ($choice in $field.Choices) { [void]$box.Items.Add($choice) }; $box.SelectedItem = $field.Value; $box }
            'Json' { $box = New-Object Windows.Controls.TextBox; $box.Text = $field.Value; $box.AcceptsReturn = $true; $box.Height = 90; $box.FontFamily = 'Consolas'; $box.VerticalScrollBarVisibility = 'Auto'; $box }
            default { $box = New-Object Windows.Controls.TextBox; $box.Text = $field.Value; $box }
        }
        if ($field.Kind -ne 'Json') { $control.VerticalAlignment = 'Center' }
        [Windows.Controls.Grid]::SetColumn($control, 1)
        [void]$row.Children.Add($control)

        $help = New-Object Windows.Controls.TextBlock
        $help.Text = $field.Help
        $help.TextWrapping = 'Wrap'
        $help.Margin = '10,0,0,0'
        $help.VerticalAlignment = 'Center'
        $help.Opacity = 0.7
        [Windows.Controls.Grid]::SetColumn($help, 2)
        [void]$row.Children.Add($help)

        [void]$panel.Children.Add($row)
        $state.SettingControls[$field.Key] = @{ Kind = $field.Kind; Control = $control }
    }
}

function Save-AUPGuiSettings {
    Assert-AUPGuiRole 'Settings'
    Invoke-AUPGuiLocked -Purpose 'Settings edit' -Action { Save-AUPGuiSettingsCore }
}

function Save-AUPGuiSettingsCore {
    $state = $script:State
    $values = @{}
    foreach ($key in $state.SettingControls.Keys) {
        $entry = $state.SettingControls[$key]
        $values[$key] = switch ($entry.Kind) {
            'Bool'   { [bool]$entry.Control.IsChecked }
            'Choice' { [string]$entry.Control.SelectedItem }
            default  { $entry.Control.Text }
        }
    }
    $result = ConvertFrom-AUPSettingsFields -Settings (Get-AUPSettings -DataPath $state.DataPath) -Values $values
    if ($result.Errors) { throw ("Settings not saved:`n" + ($result.Errors -join "`n")) }
    Save-AUPSettings $result.Settings
    Write-AUPAudit -DataPath $state.DataPath -Action 'Settings' -Detail 'Settings changed in the GUI'
    Add-AUPGuiLog 'Settings saved.'
    Update-AUPGuiCatalog
    Update-AUPGuiSettingsForm
}

function Set-AUPGuiBusy {
    # Enables what the user's role allows while no run is active; disables changes during a run
    param([bool]$Busy, [string]$Text)
    $state = $script:State
    $c = $state.Controls
    $role = if ($state.Role) { $state.Role.Role } else { 'Viewer' }
    foreach ($name in @($c.Keys | Where-Object { $_ -like 'Btn*' -and $_ -notin 'BtnCancel', 'BtnClearLog', 'BtnRefresh', 'BtnReloadSettings', 'BtnDataFolder', 'BtnSaveKeys', 'BtnRemoveKeys' })) {
        $allowed = switch ($name) {
            'BtnSaveSettings' { Test-AUPRoleAllows -Role $role -Stage 'Settings' }
            'BtnSaveRecipe'   { Test-AUPRoleAllows -Role $role -Stage 'Recipe' }
            default           { if ($c[$name].Tag) { Test-AUPGuiActionAllowed -Name $c[$name].Tag -Role $role } else { $true } }
        }
        $c[$name].IsEnabled = $allowed -and -not $Busy
    }
    $c.BtnDataFolder.IsEnabled = -not $Busy
    $c.BtnCancel.IsEnabled = $Busy
    $c.Busy.IsActive = $Busy
    if ($Text) { $c.StatusText.Text = $Text }
    Show-AUPGuiDetail
}

function Update-AUPGuiSharedState {
    # Shows who holds the catalog lock, and reloads the catalog when someone else changed it
    $state = $script:State
    $c = $state.Controls
    $lock = Get-AUPLockInfo -DataPath $state.DataPath -StaleMinutes $state.Settings.LockStaleMinutes
    $c.LockText.Text = if ($lock -and -not $lock.Mine -and -not ($state.Job)) {
        if ($lock.Stale) { "Stale lock: $(Format-AUPLockInfo $lock)" } else { "In use: $(Format-AUPLockInfo $lock)" }
    } else { '' }

    if (-not $state.Job -and (Get-AUPGuiCatalogStamp) -ne $state.CatalogStamp) {
        Add-AUPGuiLog 'The catalog was changed by another run or user; reloaded.'
        Update-AUPGuiCatalog
    }
}

function Get-AUPGuiCatalogStamp {
    $path = Join-Path $script:State.DataPath 'catalog.json'
    $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    if ($item) { return "$($item.LastWriteTimeUtc.Ticks)|$($item.Length)" }
    return ''
}

function Update-AUPGuiKeys {
    # Shows which per-user keys are stored
    $c = $script:State.Controls
    $stored = @{}
    foreach ($entry in Get-AUPSecretNames) { $stored[$entry.Name] = $entry.Stored }
    $c.KeyGitHubState.Text = if ($stored['GITHUB_TOKEN']) { 'Stored for you' } else { 'Not stored' }
    $c.KeyNvdState.Text = if ($stored['NVD_API_KEY']) { 'Stored for you' } else { 'Not stored' }
    $c.KeySmtpState.Text = if ($stored['SMTP_PASSWORD']) { 'Stored for you' } else { 'Not stored' }
    $c.KeyGitHub.Clear(); $c.KeyNvd.Clear(); $c.KeySmtp.Clear()
}

function Save-AUPGuiKeys {
    $c = $script:State.Controls
    $saved = @()
    foreach ($pair in @(@('GITHUB_TOKEN', $c.KeyGitHub), @('NVD_API_KEY', $c.KeyNvd), @('SMTP_PASSWORD', $c.KeySmtp))) {
        if ($pair[1].SecurePassword.Length -gt 0) { Set-AUPSecret -Name $pair[0] -Value $pair[1].SecurePassword; $saved += $pair[0] }
    }
    Add-AUPGuiLog $(if ($saved) { "Saved your key(s): $($saved -join ', ')." } else { 'No key typed; nothing saved.' })
    Update-AUPGuiKeys
}

function Set-AUPGuiDataFolder {
    # Switches to another data folder and remembers it for this user
    $state = $script:State
    $path = Read-AUPGuiInput -Title 'Data folder' -Message "Data folder to use (a local folder or a UNC path such as \\server\AUP\Data). It is remembered for you.`n`nCurrent: $($state.DataPath)" -Default $state.DataPath
    if (-not $path -or $path -eq $state.DataPath) { return }
    if (-not (Test-Path -LiteralPath $path)) {
        if (-not (Show-AUPGuiMessage -Title 'Data folder' -Message "$path does not exist. Create it?" -Ask)) { return }
        New-Item -ItemType Directory -Force -Path $path | Out-Null
    }
    Set-AUPDefaultDataPath -DataPath $path
    $state.DataPath = Get-AUPDataPath $path
    Add-AUPGuiLog "Data folder changed to $($state.DataPath) (remembered for you)."
    Update-AUPGuiCatalog
    Update-AUPGuiSettingsForm
}

function Invoke-AUPGuiAction {
    # Runs one action: checks the selection, confirms changes to ConfigMgr or lab machines,
    # asks for anything the action needs, then starts the background run
    param([Parameter(Mandatory)][string]$Name)

    $state = $script:State
    if ($state.Job) { throw 'A run is already in progress. Wait for it, or cancel it.' }
    Assert-AUPGuiRole $script:ActionStages[$Name]
    if ($Name -notin 'Export', 'TestSite') {
        $lock = Get-AUPLockInfo -DataPath $state.DataPath -StaleMinutes $state.Settings.LockStaleMinutes
        if ($lock -and -not $lock.Mine -and -not $lock.Stale) { throw "The catalog is in use by $(Format-AUPLockInfo $lock). Try again when that run has finished." }
    }
    $definition = Get-AUPGuiAction $Name
    $selected = @(Get-AUPGuiSelectedIds)
    $extra = @{}

    switch ($Name) {
        'ImportCsv' {
            $dialog = New-Object Microsoft.Win32.OpenFileDialog
            $dialog.Filter = 'CSV files (*.csv)|*.csv|All files (*.*)|*.*'
            $dialog.Title = 'Import apps from a CSV'
            if (-not $dialog.ShowDialog($state.Window)) { return }
            $extra['CsvPath'] = $dialog.FileName
        }
        'Export' {
            $dialog = New-Object Microsoft.Win32.SaveFileDialog
            $dialog.Filter = 'CSV files (*.csv)|*.csv'
            $dialog.FileName = "CatalogExport_$(Get-AUPTimestamp).csv"
            if (-not $dialog.ShowDialog($state.Window)) { return }
            $extra['ExportPath'] = $dialog.FileName
        }
        'ImportSccm' {
            if (-not $state.Settings.SiteCode -or -not $state.Settings.SiteServer) { throw 'Set SiteCode and SiteServer on the Settings tab first.' }
        }
        'Approve' {
            if ($selected.Count -ne 1) { throw 'Approve switches works on one app: select exactly one.' }
            $app = Get-AUPGuiApp $selected[0]
            if (-not $app.Analysis) { throw "$($app.AppName) has not been analysed yet. Run Analyze first." }
            $spec = Resolve-AUPPackageSpec -Analysis $app.Analysis -Recipe $app.Recipe
            $message = "Approve these for $($app.AppName) $($app.Analysis.ForVersion)?`n`n" +
                "Installer: $($spec.Type) ($($spec.Format) package)`nInstall arguments: $($spec.InstallArgs)`n" +
                "Uninstall: $($spec.UninstallMethod) $($spec.UninstallArgs) $($spec.UninstallCommand)`n" +
                "Detection: $($spec.Detection | ConvertTo-Json -Compress -Depth 4)"
            if (-not (Show-AUPGuiMessage -Title 'Approve switches' -Message $message -Ask)) { return }
        }
        'Override' {
            if ($selected.Count -ne 1) { throw 'Override scan works on one app: select exactly one.' }
            $app = Get-AUPGuiApp $selected[0]
            $reason = Read-AUPGuiInput -Title 'Override scan' -Message "Scan result for $($app.AppName): $($app.Security.Verdict) - $($app.Security.Reason)`n`nWhy is this installer acceptable? (recorded in the audit log)"
            if (-not $reason) { return }
            $extra['Reason'] = $reason
        }
        'Supersede' {
            if ($selected.Count -ne 1) { throw 'Supersede works on one app: select exactly one.' }
            $app = Get-AUPGuiApp $selected[0]
            if (-not $app.State.PublishedName) { throw "$($app.AppName) has not been published yet." }
            $default = Get-AUPSupersedeTarget -App $app
            $old = Read-AUPGuiInput -Title 'Supersede' -Message "'$($app.State.PublishedName)' will supersede this ConfigMgr application:" -Default $default
            if (-not $old) { return }
            $extra['Supersedes'] = $old
            if (Show-AUPGuiMessage -Title 'Supersede' -Message "Uninstall '$old' before installing the new version?" -Ask) { $extra['UninstallPrevious'] = $true }
        }
    }

    $parameters = ConvertTo-AUPGuiParameters -Action $Name -SelectedIds $selected -SelectedOnly:([bool]$state.Controls.ChkSelectedOnly.IsChecked) `
        -Force:([bool]$state.Controls.ChkForce.IsChecked) -Extra $extra -DataPath $state.DataPath
    if ($definition.Confirm) {
        $count = if ($parameters.ContainsKey('AppName')) { @($parameters.AppName).Count } else { 0 }
        $scope = if ($parameters.ContainsKey('AppName')) { "`n`nApps: $(@($parameters.AppName) -join ', ')" } else { "`n`nApps: every app the stage applies to" }
        if (-not (Show-AUPGuiMessage -Title $definition.Label -Message ((Format-AUPGuiConfirm -Message $definition.Confirm -Settings $state.Settings -Count $count) + $scope) -Ask)) { return }
    }

    Add-AUPGuiLog ("=== $($definition.Label): " + (($parameters.GetEnumerator() | Where-Object { $_.Key -ne 'DataPath' } | Sort-Object Key | ForEach-Object { "-$($_.Key) $(@($_.Value) -join ',')" }) -join ' '))
    $state.Job = Start-AUPGuiJob -ScriptPath $script:CliPath -Parameters $parameters -Label $definition.Label
    Set-AUPGuiBusy -Busy $true -Text "$($definition.Label) running..."
}

function Update-AUPGuiJob {
    # Timer tick: moves new job output to the log, and finishes the job when it has ended.
    # About every 10 seconds it also refreshes the lock status and picks up other users' changes.
    $state = $script:State
    $state.Ticks++
    if ($state.Ticks % 25 -eq 0) { Update-AUPGuiSharedState }
    if (-not $state.Job) { return }
    $job = $state.Job
    Add-AUPGuiLog (Receive-AUPGuiJob -Job $job)
    if (-not $job.Completed) {
        $state.Controls.StatusText.Text = "$($job.Label) running... $([int]((Get-Date) - $job.Started).TotalSeconds)s"
        return
    }
    $outcome = if ($job.Stopped) { 'cancelled' } elseif ($job.Failed) { 'finished with errors' } else { 'done' }
    Add-AUPGuiLog "=== $($job.Label) $outcome ($([int]((Get-Date) - $job.Started).TotalSeconds)s)"
    Close-AUPGuiJob $job
    $state.Job = $null
    Set-AUPGuiBusy -Busy $false -Text "$($job.Label) $outcome"
    Update-AUPGuiCatalog
}

function Set-AUPGuiTheme {
    param([bool]$Dark)
    $theme = if ($Dark) { 'Dark.Blue' } else { 'Light.Blue' }
    [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($script:State.Window, $theme)
    # A per-user preference, kept out of the shared settings
    try {
        New-Item -Path 'HKCU:\Software\AppUpdatePipeline' -Force | Out-Null
        Set-ItemProperty -Path 'HKCU:\Software\AppUpdatePipeline' -Name 'Theme' -Value $theme
    } catch { }
}

function Save-AUPGuiScreenshot {
    # Renders the window to a PNG
    param([Parameter(Mandatory)][string]$Path)
    $window = $script:State.Window
    $window.UpdateLayout()
    [void]$window.Dispatcher.Invoke([Action] { }, [Windows.Threading.DispatcherPriority]::ApplicationIdle)
    $bitmap = New-Object Windows.Media.Imaging.RenderTargetBitmap([int]$window.ActualWidth, [int]$window.ActualHeight, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window)
    $encoder = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream = [IO.File]::Create($Path)
    try { $encoder.Save($stream) } finally { $stream.Close() }
}

function Show-AUPMainWindow {
    # Opens the main window on the data folder (-DataPath, else $env:AUP_DATA, else
    # AppUpdatePipeline\Data). -ScreenshotPath renders the loaded window to a PNG and closes it
    # instead of showing it (used for checks and documentation).
    param([string]$DataPath, [string]$ScreenshotPath, [int]$ScreenshotTab = 0, [switch]$Dark)

    Initialize-AUPMainWindow -DataPath $DataPath -Dark:$Dark
    $state = $script:State
    if ($ScreenshotPath) {
        Show-AUPGuiOffscreen
        if ($state.Rows.Count -gt 2) { $state.Controls.AppGrid.SelectedIndex = 2 }
        $state.Controls.Tabs.SelectedIndex = $ScreenshotTab
        Save-AUPGuiScreenshot -Path $ScreenshotPath
        $state.Window.Close()
        return
    }
    $state.Timer.Start()
    [void]$state.Window.ShowDialog()
    $state.Timer.Stop()
}

function Show-AUPGuiOffscreen {
    # Shows the window off screen, for rendering and automated checks
    $window = $script:State.Window
    $window.WindowStartupLocation = 'Manual'
    $window.Left = -4000; $window.Top = -4000
    $window.ShowInTaskbar = $false
    $window.Show()
}

function Initialize-AUPMainWindow {
    # Loads the window, wires its events and fills it from the data folder
    param([string]$DataPath, [switch]$Dark)

    if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'The window needs an STA thread. Start it with Start-AppUpdatePipeline.ps1.' }
    Import-AUPGuiLibraries
    $loaded = New-AUPMainWindow
    $script:State = @{
        DataPath        = Get-AUPDataPath $DataPath
        Window          = $loaded.Window
        Controls        = $loaded.Controls
        Settings        = $null
        Catalog         = $null
        Rows            = @()
        Job             = $null
        SettingControls = @{}
        Role            = $null
        CatalogStamp    = ''
        Ticks           = 0
    }
    $state = $script:State
    $c = $state.Controls
    $window = $state.Window

    foreach ($format in 'Auto', 'Plain', 'PSADT') { [void]$c.RecipeFormat.Items.Add($format) }

    # Stage buttons
    $buttons = @{
        BtnImportCsv = 'ImportCsv'; BtnImportSccm = 'ImportSccm'; BtnExport = 'Export'; BtnCheck = 'Check'; BtnCve = 'Cve'; BtnDownload = 'Download'
        BtnScan = 'Scan'; BtnAnalyze = 'Analyze'; BtnPackage = 'Package'; BtnPipeline = 'Pipeline'; BtnLabTest = 'LabTest'
        BtnPublish = 'Publish'; BtnTest = 'Test'; BtnTestSite = 'TestSite'; BtnApprove = 'Approve'; BtnOverride = 'Override'
        BtnSupersede = 'Supersede'; BtnPromote = 'Promote'; BtnRemind = 'Remind'
    }
    foreach ($button in $buttons.Keys) {
        $c[$button].Tag = $buttons[$button]
        $c[$button].Add_Click({ param($sender) Invoke-AUPGuiSafely { Invoke-AUPGuiAction -Name $sender.Tag } })
    }
    $c.BtnRefresh.Add_Click({ Invoke-AUPGuiSafely { Update-AUPGuiCatalog } })
    $c.BtnCancel.Add_Click({ if ($script:State.Job) { Stop-AUPGuiJob $script:State.Job; $script:State.Controls.StatusText.Text = 'Cancelling...' } })
    $c.BtnClearLog.Add_Click({ $script:State.Controls.LogBox.Clear() })
    $c.BtnSaveRecipe.Add_Click({ Invoke-AUPGuiSafely { Save-AUPGuiRecipe } })
    $c.BtnSaveSettings.Add_Click({ Invoke-AUPGuiSafely { Save-AUPGuiSettings } })
    $c.BtnReloadSettings.Add_Click({ Invoke-AUPGuiSafely { Update-AUPGuiCatalog; Update-AUPGuiSettingsForm } })
    $c.BtnDataFolder.Add_Click({ Invoke-AUPGuiSafely { Set-AUPGuiDataFolder } })
    $c.BtnSaveKeys.Add_Click({ Invoke-AUPGuiSafely { Save-AUPGuiKeys } })
    $c.BtnRemoveKeys.Add_Click({ Invoke-AUPGuiSafely {
        if (Show-AUPGuiMessage -Title 'Your keys' -Message 'Remove your stored GITHUB_TOKEN and NVD_API_KEY?' -Ask) {
            Remove-AUPSecret -Name 'GITHUB_TOKEN'; Remove-AUPSecret -Name 'NVD_API_KEY'; Remove-AUPSecret -Name 'SMTP_PASSWORD'
            Add-AUPGuiLog 'Removed your stored keys.'
            Update-AUPGuiKeys
        } } })
    $c.AppGrid.Add_SelectionChanged({ Invoke-AUPGuiSafely { Show-AUPGuiDetail } })
    $c.FilterBox.Add_TextChanged({ Invoke-AUPGuiSafely { Update-AUPGuiGrid -SelectIds @(Get-AUPGuiSelectedIds) } })
    $c.ThemeSwitch.Add_Toggled({ Set-AUPGuiTheme -Dark ([bool]$script:State.Controls.ThemeSwitch.IsOn) })

    $window.Add_Closing({
        param($sender, $eventArgs)
        if ($script:State.Job) {
            if (Show-AUPGuiMessage -Title 'AppUpdatePipeline' -Message 'A run is still in progress. Cancel it and close?' -Ask) {
                Stop-AUPGuiJob $script:State.Job
            }
            else { $eventArgs.Cancel = $true }
        }
    })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(400)
    $timer.Add_Tick({ Invoke-AUPGuiSafely { Update-AUPGuiJob } })
    $state.Timer = $timer

    $savedTheme = (Get-ItemProperty -Path 'HKCU:\Software\AppUpdatePipeline' -Name Theme -ErrorAction SilentlyContinue).Theme
    $c.ThemeSwitch.IsOn = [bool]($Dark -or $savedTheme -eq 'Dark.Blue')
    if ($c.ThemeSwitch.IsOn) { [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($window, 'Dark.Blue') }

    Update-AUPGuiCatalog
    Update-AUPGuiSettingsForm
    Update-AUPGuiKeys
    Update-AUPGuiSharedState
    Add-AUPGuiLog "Data folder: $($state.DataPath) ($($state.Catalog.Apps.Count) app(s)). Signed in as $($state.Role.User) with the $($state.Role.Role) role."
}

#endregion
