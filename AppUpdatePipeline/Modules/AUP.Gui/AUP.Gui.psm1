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
Import-Module (Join-Path $PSScriptRoot '..\AUP.Sources\AUP.Sources.psd1')   # Web source mode in the details pane
Import-Module (Join-Path $PSScriptRoot '..\AUP.Package\AUP.Package.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Test\AUP.Test.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Catalog\AUP.Catalog.psd1')
# The hubs' stores and status rows for the Drivers and BIOS tabs (UI-6); their stages run in
# Invoke-AUPDriverHub.ps1 and Invoke-AUPBiosHub.ps1 like the app stages
Import-Module (Join-Path $PSScriptRoot '..\AUP.Drivers\AUP.Drivers.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Bios\AUP.Bios.psd1')

$script:State = $null
$script:CliPath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\Invoke-AppUpdatePipeline.ps1'))
# The script each action runs, by the action's Script
$script:ScriptPaths = @{
    App     = $script:CliPath
    Drivers = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\Invoke-AUPDriverHub.ps1'))
    Bios    = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\Invoke-AUPBiosHub.ps1'))
}
$script:MaxLogLines = 5000
$script:ProgressId = Get-AUPProgressId   # Write-Progress Id of the per-app stage progress

# One value in a column filter's list; tells the list when (Select all) changes its tick
if (-not ('AUPFilterItem' -as [type])) {
    Add-Type -TypeDefinition @'
using System.ComponentModel;
public class AUPFilterItem : INotifyPropertyChanged {
    bool isChecked;
    public string Value { get; set; }
    public string Display { get; set; }
    public bool IsChecked {
        get { return isChecked; }
        set { if (isChecked == value) return; isChecked = value; if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs("IsChecked")); }
    }
    public event PropertyChangedEventHandler PropertyChanged;
}
'@
}

#region Actions

# What each button runs. Selection: None (ignores the selection), Optional (all apps, the
# selected apps or the visible ones, as "Run on" says), Any (needs at least one app), One (exactly one).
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
    Connectivity = @{ Stages = @('Connectivity'); Selection = 'None'; Label = 'Test internet access' }
    Remind     = @{ Stages = @('Remind');   Selection = 'Optional'; Label = 'Send reminders';
                    Confirm = 'Mail the reminder digest of due apps to {ReminderTo} through {SmtpServer}?' }
    Approve    = @{ Stages = @('Approve');  Selection = 'One';      Label = 'Approve switches' }
    Override   = @{ Stages = @('Override'); Selection = 'One';      Label = 'Override scan' }
    Supersede  = @{ Stages = @('Supersede'); Selection = 'One';     Label = 'Supersede' }
    Promote    = @{ Stages = @('Promote');  Selection = 'Any';      Label = 'Promote';
                    Confirm = 'Deploy the selected tested applications ({Count}) to {PromoteCollection} as {PromotePurpose}?' }

    # Drivers tab (Invoke-AUPDriverHub.ps1): models by -ModelId
    DriverImport   = @{ Script = 'Drivers'; Stages = @('Import');   Selection = 'None'; Label = 'Import models from ConfigMgr'; Extra = @{ FromSccm = $true } }
    DriverAdd      = @{ Script = 'Drivers'; Stages = @('Import');   Selection = 'None'; Label = 'Add model' }
    DriverCheck    = @{ Script = 'Drivers'; Stages = @('Check');    Selection = 'Optional'; Label = 'Check driver packs'; IdParameter = 'ModelId'; Noun = 'model' }
    DriverDownload = @{ Script = 'Drivers'; Stages = @('Download'); Selection = 'Optional'; Label = 'Download driver packs'; IdParameter = 'ModelId'; Noun = 'model' }
    DriverPackage  = @{ Script = 'Drivers'; Stages = @('Package');  Selection = 'Optional'; Label = 'Package drivers'; IdParameter = 'ModelId'; Noun = 'model'
                        Confirm = 'Extract the downloaded driver packs to {DriverSourceShare}, create them in ConfigMgr site {SiteCode} ({DriverPackageMode} mode) and distribute them to {DistributionPointGroup}?' }

    # BIOS tab (Invoke-AUPBiosHub.ps1): profiles by -ProfileId; the hub has no -Force
    BiosProfile    = @{ Script = 'Bios'; Stages = @('Profile');  Selection = 'None'; Label = 'Add BIOS profile'; NoForce = $true }
    BiosSimulate   = @{ Script = 'Bios'; Stages = @('Simulate'); Selection = 'Optional'; Label = 'Simulate BIOS profiles'; IdParameter = 'ProfileId'; Noun = 'profile'; NoForce = $true }
    BiosPackage    = @{ Script = 'Bios'; Stages = @('Package');  Selection = 'Optional'; Label = 'Package BIOS profiles'; IdParameter = 'ProfileId'; Noun = 'profile'; NoForce = $true
                        Confirm = 'Build the BIOS packages in {BiosPackageShare} (checked for your stored BIOS passwords), create them in ConfigMgr site {SiteCode} and distribute them to {DistributionPointGroup}?' }
    BiosPasswordPreview = @{ Script = 'Bios'; Stages = @('Password'); Selection = 'None'; Label = 'Preview BIOS password variables'; NoForce = $true; Extra = @{ WhatIf = $true } }
    BiosPasswordSet     = @{ Script = 'Bios'; Stages = @('Password'); Selection = 'None'; Label = 'Set BIOS password variables'; NoForce = $true
                             Confirm = 'Write your stored BIOS passwords (Your keys) to collection {BiosPasswordCollection} as the masked variables AUPBiosPassword and AUPBiosNewPassword?' }
    BiosPasswordRemove  = @{ Script = 'Bios'; Stages = @('Password'); Selection = 'None'; Label = 'Remove BIOS password variables'; NoForce = $true; Extra = @{ RemovePassword = $true }
                             Confirm = 'Delete the variables AUPBiosPassword and AUPBiosNewPassword from collection {BiosPasswordCollection}?' }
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
        # The script it runs (App, Drivers, Bios), the parameter that takes the selected ids, and
        # what one item is called in messages
        Script      = if ($definition.Script) { $definition.Script } else { 'App' }
        IdParameter = if ($definition.IdParameter) { $definition.IdParameter } else { 'AppName' }
        Noun        = if ($definition.Noun) { $definition.Noun } else { 'app' }
        NoForce     = [bool]$definition.NoForce
    }
}

function ConvertTo-AUPGuiParameters {
    # The Invoke-AppUpdatePipeline.ps1 parameters for an action. Throws when the selection does
    # not fit the action.
    param(
        [Parameter(Mandatory)][string]$Action,
        [string[]]$SelectedIds = @(),
        [switch]$SelectedOnly,
        # Run on: All apps, Selected apps, or the Visible ones (-VisibleIds, when -Filtered)
        [ValidateSet('All', 'Selected', 'Visible')][string]$Scope = 'All',
        [string[]]$VisibleIds = @(),
        [switch]$Filtered,
        [switch]$Force,
        [hashtable]$Extra = @{},
        [string]$DataPath
    )

    $definition = Get-AUPGuiAction $Action
    $selected = @($SelectedIds | Where-Object { $_ })
    $parameters = @{ Stage = [string[]]$definition.Stages }
    if ($DataPath) { $parameters['DataPath'] = $DataPath }
    # -AppName for apps, -ModelId for driver models, -ProfileId for BIOS profiles
    $idParameter = $definition.IdParameter
    $noun = $definition.Noun

    switch ($definition.Selection) {
        'One' {
            if ($selected.Count -ne 1) { throw "$($definition.Label) works on one $($noun): select exactly one." }
            $parameters[$idParameter] = [string[]]$selected
        }
        'Any' {
            if ($selected.Count -lt 1) { throw "$($definition.Label) needs at least one selected $noun." }
            $parameters[$idParameter] = [string[]]$selected
        }
        'Optional' {
            if ($SelectedOnly) { $Scope = 'Selected' }
            if ($Scope -eq 'Selected') {
                if ($selected.Count -lt 1) { throw "'Run on: Selected $($noun)s' is chosen, but no $noun is selected." }
                $parameters[$idParameter] = [string[]]$selected
            }
            # Only the app grid has filters
            elseif ($Scope -eq 'Visible' -and $Filtered -and $idParameter -eq 'AppName') {
                # -AppFilter, not -AppName: it only narrows the run, so up-to-date apps among
                # the visible ones are still skipped instead of being downloaded or packaged again
                $visible = @($VisibleIds | Where-Object { $_ })
                if ($visible.Count -lt 1) { throw "'Run on: Visible apps' is chosen, but the filters show no apps." }
                $parameters['AppFilter'] = [string[]]$visible
            }
        }
    }
    if ($Force -and $definition.Selection -ne 'None' -and -not $definition.NoForce) { $parameters['Force'] = $true }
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
        ProgressRead = 0
        Progress    = $null   # the latest Write-AUPProgress record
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

    # Per-app progress: only the stage records of Write-AUPProgress, not e.g. web-request progress
    $count = $streams.Progress.Count
    for ($i = $Job.ProgressRead; $i -lt $count; $i++) {
        $record = $streams.Progress[$i]
        if ($record.ActivityId -eq $script:ProgressId) { $Job.Progress = $record }
    }
    $Job.ProgressRead = $count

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
    @{ Key = 'DefaultArchitecture'; Label = 'Architecture'; Group = 'General'; Kind = 'Choice'; Choices = @('x64', 'x86', 'arm64'); Help = 'Architecture of installers to look up and download.' }
    @{ Key = 'SearchMode'; Label = 'Search mode'; Group = 'General'; Kind = 'Choice'; Choices = @('FirstMatch', 'Highest'); Help = 'FirstMatch stops at the first source that answers; Highest asks every source.' }
    @{ Key = 'Sources'; Label = 'Version sources'; Group = 'General'; Kind = 'List'; Help = 'Version sources to use, comma separated (blank: all). Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub, Scoop.' }
    @{ Key = 'NoIdLookup'; Label = 'Skip id lookup'; Group = 'General'; Kind = 'Bool'; Help = 'Skip the automatic WinGet, Evergreen and Chocolatey id lookup.' }
    @{ Key = 'Scope'; Label = 'Installer scope'; Group = 'General'; Kind = 'Choice'; Choices = @('machine', 'user'); Help = 'Installer scope preferred from winget manifests.' }
    @{ Key = 'SkipHashCheck'; Label = 'Skip hash check'; Group = 'General'; Kind = 'Bool'; Help = 'Keep downloads whose SHA256 does not match the manifest (not recommended).' }
    @{ Key = 'ReviewEveryDays'; Label = 'Overdue after (days)'; Group = 'General'; Kind = 'Number'; Help = 'An update pending this many days is overdue.' }
    @{ Key = 'RetryCount'; Label = 'Retries'; Group = 'General'; Kind = 'Number'; Help = 'Retries after a timeout, a dropped connection, HTTP 429 or a 5xx error (0 turns retries off). Interrupted downloads continue where they stopped.' }
    @{ Key = 'RetryDelaySeconds'; Label = 'First retry wait (s)'; Group = 'General'; Kind = 'Number'; Help = 'First wait before a retry; each further wait doubles. A server''s Retry-After is honoured.' }
    @{ Key = 'DownloadRoot'; Label = 'Downloads'; Group = 'Folders'; Kind = 'Text'; Help = 'Where installers are downloaded.' }
    @{ Key = 'PackageRoot'; Label = 'Packages'; Group = 'Folders'; Kind = 'Text'; Help = 'Where packages are built. Keep it short: PSADT nests files 96 characters deep.' }
    @{ Key = 'ReportRoot'; Label = 'Reports and logs'; Group = 'Folders'; Kind = 'Text'; Help = 'Where reports and logs are written.' }
    @{ Key = 'SevenZipPath'; Label = '7-Zip (7z.exe)'; Group = 'Folders'; Kind = 'Text'; Help = '7z.exe; blank finds it in Program Files or on PATH.' }
    @{ Key = 'SiteCode'; Label = 'Site code'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Site code, e.g. PS1.' }
    @{ Key = 'SiteServer'; Label = 'SMS Provider'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'SMS Provider server, e.g. cm01.contoso.local.' }
    @{ Key = 'ContentShare'; Label = 'Content share'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'UNC path ConfigMgr reads content from, e.g. \\server\Sources.' }
    @{ Key = 'ContentLocalPath'; Label = 'Content share, local path'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Optional: the same share as a local path, used when running on the share host.' }
    @{ Key = 'ContentFolderPattern'; Label = 'Content folder'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Folder below the share. Tokens: {Publisher} {Name} {Version} {Arch} {AppId}.' }
    @{ Key = 'DistributionPointGroup'; Label = 'DP group'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'DP group the content is distributed to.' }
    @{ Key = 'AppNameTemplate'; Label = 'Application name'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Application name. Tokens: {Name} {Arch} {Version} {Publisher}.' }
    @{ Key = 'SupersedenceMode'; Label = 'Supersedence'; Group = 'ConfigMgr'; Kind = 'Choice'; Choices = @('Manual', 'Automatic'); Help = 'Manual: supersede per app with the Supersede button.' }
    @{ Key = 'MsiDeploymentType'; Label = 'MSI deployment type'; Group = 'ConfigMgr'; Kind = 'Choice'; Choices = @('WindowsInstaller', 'Script'); Help = 'Plain MSI packages: WindowsInstaller publishes a native Windows Installer deployment type (msiexec, with repair and source management); Script publishes install.cmd as before.' }
    @{ Key = 'CMApplicationFolder'; Label = 'Console folder'; Group = 'ConfigMgr'; Kind = 'Text'; Help = 'Optional console folder under Application for new applications.' }
    @{ Key = 'EstimatedRuntimeMins'; Label = 'Estimated run time (min)'; Group = 'ConfigMgr'; Kind = 'Number'; Help = 'Estimated installation time of new deployment types.' }
    @{ Key = 'MaximumRuntimeMins'; Label = 'Maximum run time (min)'; Group = 'ConfigMgr'; Kind = 'Number'; Help = 'Maximum allowed run time of new deployment types (also the lab test timeout).' }
    @{ Key = 'TestCollection'; Label = 'Test collection'; Group = 'Testing'; Kind = 'Text'; Help = 'Collection the Test stage deploys to.' }
    @{ Key = 'PromoteCollection'; Label = 'Promote collection'; Group = 'Testing'; Kind = 'Text'; Help = 'Collection tested apps are promoted to.' }
    @{ Key = 'PromotePurpose'; Label = 'Promote purpose'; Group = 'Testing'; Kind = 'Choice'; Choices = @('Available', 'Required'); Help = 'Deployment purpose used when promoting.' }
    @{ Key = 'TestWaitMinutes'; Label = 'Test wait (min)'; Group = 'Testing'; Kind = 'Number'; Help = 'How long one Test run waits; a test still running continues at the next run.' }
    @{ Key = 'TestPollSeconds'; Label = 'Status check every (s)'; Group = 'Testing'; Kind = 'Number'; Help = 'Seconds between status checks during a test.' }
    @{ Key = 'TestPhaseTimeoutMinutes'; Label = 'Phase timeout (min)'; Group = 'Testing'; Kind = 'Number'; Help = 'An install or uninstall phase that takes longer fails the test.' }
    @{ Key = 'UseClientChannel'; Label = 'Use WinRM to clients'; Group = 'Testing'; Kind = 'Bool'; Help = 'Read and nudge test devices over WinRM when they answer (faster results).' }
    @{ Key = 'LabVms'; Label = 'Lab VMs'; Group = 'Testing'; Kind = 'Json'; Help = 'Lab VMs for the Lab test, as JSON: [ { "Name": "VM1", "Transport": "WinRM" }, { "Name": "VM2", "Transport": "SSH", "User": "CORP\\op" } ]' }
    @{ Key = 'AdminGroups'; Label = 'Admin groups'; Group = 'Shared mode'; Kind = 'List'; Help = 'AD groups whose members are Admins (publish, promote, approve, override, settings), e.g. CORP\AUP-Admins. With no Admin or Operator groups set, everyone is Admin.' }
    @{ Key = 'OperatorGroups'; Label = 'Operator groups'; Group = 'Shared mode'; Kind = 'List'; Help = 'AD groups whose members are Operators (check, download, package, lab test, test, recipes). Everyone else is a Viewer.' }
    @{ Key = 'LockStaleMinutes'; Label = 'Stale lock after (min)'; Group = 'Shared mode'; Kind = 'Number'; Help = 'A catalog lock without a heartbeat for this long belongs to a run that died, and is taken over.' }
    @{ Key = 'SmtpServer'; Label = 'SMTP relay'; Group = 'Reminders (optional)'; Kind = 'Text'; Help = 'SMTP relay for reminder mails. Blank: reminders are skipped and nothing else is affected.' }
    @{ Key = 'SmtpPort'; Label = 'SMTP port'; Group = 'Reminders (optional)'; Kind = 'Number'; Help = '25 for an internal relay, 587 for submission with TLS.' }
    @{ Key = 'SmtpUseSsl'; Label = 'Use TLS'; Group = 'Reminders (optional)'; Kind = 'Bool'; Help = 'Use TLS (STARTTLS) to the relay.' }
    @{ Key = 'SmtpFrom'; Label = 'Sender'; Group = 'Reminders (optional)'; Kind = 'Text'; Help = 'Sender address, e.g. appupdates@contoso.com.' }
    @{ Key = 'SmtpUser'; Label = 'SMTP user'; Group = 'Reminders (optional)'; Kind = 'Text'; Help = 'Only for a relay that needs a login; the password is your SMTP password in Your keys.' }
    @{ Key = 'ReminderTo'; Label = 'Recipients'; Group = 'Reminders (optional)'; Kind = 'List'; Help = 'Recipients, comma separated, e.g. a team mailbox.' }
    @{ Key = 'ReminderIncludeKev'; Label = 'Always list KEV apps'; Group = 'Reminders (optional)'; Kind = 'Bool'; Help = 'List apps with a known exploited CVE in the deployed version at once, not only when overdue.' }
    @{ Key = 'CveCacheHours'; Label = 'Reuse answers for (h)'; Group = 'CVE'; Kind = 'Number'; Help = 'How long NVD, EPSS and KEV answers are reused before asking again. An NVD API key in Your keys makes lookups about ten times faster.' }
    @{ Key = 'DriverOs'; Label = 'Windows version'; Group = 'Drivers hub'; Kind = 'Choice'; Choices = @('Windows11', 'Windows10'); Help = 'Windows version whose driver packs the drivers hub tracks.' }
    @{ Key = 'DriverOsRelease'; Label = 'Windows release'; Group = 'Drivers hub'; Kind = 'Text'; Help = 'Release, e.g. 24H2. Blank: the newest release a vendor has a pack for.' }
    @{ Key = 'DriverSourceShare'; Label = 'Driver source share'; Group = 'Drivers hub'; Kind = 'Text'; Help = 'UNC folder for extracted driver packs, e.g. \\server\Sources\DriverSources.' }
    @{ Key = 'DriverPackageShare'; Label = 'Driver package share'; Group = 'Drivers hub'; Kind = 'Text'; Help = 'UNC folder for driver package content (DriverPackage mode).' }
    @{ Key = 'DriverPackageMode'; Label = 'Package mode'; Group = 'Drivers hub'; Kind = 'Choice'; Choices = @('DriverPackage', 'Package'); Help = 'DriverPackage imports the drivers into the driver catalog; Package makes a standard package for DISM in a task sequence.' }
    @{ Key = 'DriverPackageNameTemplate'; Label = 'Package name'; Group = 'Drivers hub'; Kind = 'Text'; Help = 'Package name; {Make} {Model} {Os} {OsRelease} {ReleaseId}.' }
    @{ Key = 'BiosPackageShare'; Label = 'BIOS package share'; Group = 'BIOS hub'; Kind = 'Text'; Help = 'UNC folder for BIOS package content, e.g. \\server\Sources\BiosPackages.' }
    @{ Key = 'BiosPackageNameTemplate'; Label = 'Package name'; Group = 'BIOS hub'; Kind = 'Text'; Help = 'Package name; {Vendor} {Name} {Version} {Id}.' }
    @{ Key = 'BiosPasswordCollection'; Label = 'Password collection'; Group = 'BIOS hub'; Kind = 'Text'; Help = 'Device collection that gets the masked variables AUPBiosPassword / AUPBiosNewPassword from your BIOS password keys (Your keys).' }
)

# Settings sections in navigation order, with a one-line description
$script:SettingGroups = [ordered]@{
    'General'              = 'How versions are looked up, retried, and when a pending update is overdue.'
    'Folders'              = 'Where installers, packages and reports are written.'
    'ConfigMgr'            = 'The site, content share and naming that Publish uses.'
    'Testing'              = 'The test and promote collections, and the lab VMs.'
    'Shared mode'          = 'Roles and locking when several people use one data folder.'
    'Reminders (optional)' = 'Mail the digest of overdue and known-exploited apps through an SMTP relay.'
    'CVE'                  = 'CVE lookups from NVD, EPSS and the CISA KEV list.'
    'Drivers hub'          = 'Driver packs the drivers hub tracks and packages.'
    'BIOS hub'             = 'BIOS updates and the BIOS password variables.'
    'Other'                = 'Settings this version of the window has no field for, shown as text.'
}

# Per-user keys (DPAPI, never in the shared settings). Name is the secret name.
$script:KeyFields = @(
    @{ Name = 'GITHUB_TOKEN'; Label = 'GitHub token'; Help = 'Raises the GitHub API limit for version checks.' }
    @{ Name = 'NVD_API_KEY'; Label = 'NVD API key'; Help = 'About ten times faster CVE lookups.' }
    @{ Name = 'SMTP_PASSWORD'; Label = 'SMTP password'; Help = 'Only for an SMTP relay that needs a login (SMTP user in Reminders).' }
    @{ Name = 'BIOS_PASSWORD'; Label = 'BIOS password'; Help = 'The current BIOS admin password, sent to the BIOS password collection as a masked variable.' }
    @{ Name = 'BIOS_NEW_PASSWORD'; Label = 'New BIOS password'; Help = 'Only while changing the BIOS password; remove it once every device has the new one.' }
)

# Web source fields edited in the recipe box (catalog Lookup fields), shown as Recipe<Field>
$script:WebRecipeFields = @('WebUrl', 'WebVersion', 'WebVersionPattern', 'WebLinkPattern', 'WebUrlTemplate')

# The role each GUI action needs (the stage names map through Get-AUPStageRole)
$script:ActionStages = @{
    ImportCsv = 'Import'; ImportSccm = 'Import'; Export = 'Export'; Check = 'Check'; Cve = 'Cve'; Download = 'Download'; Scan = 'Scan'
    Analyze = 'Analyze'; Package = 'Package'; Pipeline = 'Package'; LabTest = 'LabTest'; Publish = 'Publish'; Test = 'Test'
    TestSite = 'TestSite'; Connectivity = 'Connectivity'; Approve = 'Approve'; Override = 'Override'; Supersede = 'Supersede'; Promote = 'Promote'
    Remind = 'Remind'
    # Hub actions use the hubs' own role stages (AUP.Shared)
    DriverImport = 'DriverImport'; DriverAdd = 'DriverImport'; DriverCheck = 'DriverCheck'; DriverDownload = 'DriverDownload'; DriverPackage = 'DriverPackage'
    BiosProfile = 'BiosProfile'; BiosSimulate = 'BiosSimulate'; BiosPackage = 'BiosPackage'
    BiosPasswordPreview = 'BiosPassword'; BiosPasswordSet = 'BiosPassword'; BiosPasswordRemove = 'BiosPassword'
}

# The window control that runs each action: Btn* buttons, and Mnu* items of the Catalog and
# Single steps menus (Dd*). Approve to Promote are in the detail pane.
$script:ActionControls = [ordered]@{
    MnuImportCsv = 'ImportCsv'; MnuImportSccm = 'ImportSccm'; MnuExport = 'Export'; MnuRemind = 'Remind'
    BtnCheck = 'Check'; BtnCve = 'Cve'; BtnPipeline = 'Pipeline'
    MnuDownload = 'Download'; MnuScan = 'Scan'; MnuAnalyze = 'Analyze'; MnuPackage = 'Package'
    BtnLabTest = 'LabTest'; BtnPublish = 'Publish'; BtnTest = 'Test'
    BtnTestSite = 'TestSite'; BtnConnectivity = 'Connectivity'
    BtnApprove = 'Approve'; BtnOverride = 'Override'; BtnSupersede = 'Supersede'; BtnPromote = 'Promote'
    # Drivers tab (Models menu: DdDriverModels) and BIOS tab (Passwords menu: DdBiosPasswords)
    MnuDriverImport = 'DriverImport'; MnuDriverAdd = 'DriverAdd'
    BtnDriverCheck = 'DriverCheck'; BtnDriverDownload = 'DriverDownload'; BtnDriverPackage = 'DriverPackage'
    BtnBiosProfile = 'BiosProfile'; BtnBiosSimulate = 'BiosSimulate'; BtnBiosPackage = 'BiosPackage'
    MnuBiosPasswordPreview = 'BiosPasswordPreview'; MnuBiosPasswordSet = 'BiosPasswordSet'; MnuBiosPasswordRemove = 'BiosPasswordRemove'
}

function Get-AUPGuiActionControls {
    # Control name -> action name, for every control that runs an action (a copy)
    $copy = [ordered]@{}
    foreach ($key in $script:ActionControls.Keys) { $copy[$key] = $script:ActionControls[$key] }
    return $copy
}

function Test-AUPGuiActionAllowed {
    # $true when -Role may run the GUI action -Name
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Role)
    return (Test-AUPRoleAllows -Role $Role -Stage $script:ActionStages[$Name])
}

function Get-AUPSettingsFields {
    # One field per setting: Key, Label, Group, Kind, Choices, Help and Value (text, or bool for
    # Bool). Settings without a field definition are shown as Text under Other, labelled by key.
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
            Label   = $(if ($definition.Label) { [string]$definition.Label } else { $key })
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
        $name = if ($field.Label -ne $field.Key) { "$($field.Label) ($($field.Key))" } else { $field.Key }
        switch ($field.Kind) {
            'Bool' { $copy.($field.Key) = [bool]$raw }
            'Number' {
                $number = 0
                if ([int]::TryParse(([string]$raw).Trim(), [ref]$number) -and $number -ge 0) { $copy.($field.Key) = $number }
                else { $errors += "$name must be a whole number of 0 or more." }
            }
            'Choice' {
                $text = ([string]$raw).Trim()
                $match = $field.Choices | Where-Object { $_ -eq $text } | Select-Object -First 1
                if ($match) { $copy.($field.Key) = $match } else { $errors += "$name must be one of: $($field.Choices -join ', ')." }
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
                catch { $errors += "$name is not valid: $($_.Exception.Message)" }
            }
            default { $copy.($field.Key) = ([string]$raw).Trim() }
        }
    }
    [pscustomobject]@{ Settings = $copy; Errors = $errors }
}

function ConvertTo-AUPSettingsCompare {
    # A form value in a form that ignores spacing the save would drop anyway
    param([string]$Kind, $Value)
    switch ($Kind) {
        'Bool' { return [string][bool]$Value }
        'List' { return ((([string]$Value) -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join ',') }
        'Json' { return (([string]$Value) -replace '\s', '') }
        default { return ([string]$Value).Trim() }
    }
}

function Get-AUPSettingsChanges {
    # The settings fields whose form value (-Values: Key -> text, or bool) differs from -Settings,
    # as Key, Label and Group. Used for the unsaved-changes marker.
    param([Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][hashtable]$Values)
    foreach ($field in Get-AUPSettingsFields -Settings $Settings) {
        if (-not $Values.ContainsKey($field.Key)) { continue }
        if ((ConvertTo-AUPSettingsCompare $field.Kind $field.Value) -cne (ConvertTo-AUPSettingsCompare $field.Kind $Values[$field.Key])) {
            [pscustomobject]@{ Key = $field.Key; Label = $field.Label; Group = $field.Group }
        }
    }
}

function Get-AUPGuiSettingGroups {
    # The settings sections that have fields, in navigation order, as Name and Description
    param([Parameter(Mandatory)][object[]]$Fields)
    $present = @($Fields | ForEach-Object { $_.Group } | Select-Object -Unique)
    $names = @($script:SettingGroups.Keys | Where-Object { $present -contains $_ }) + @($present | Where-Object { -not $script:SettingGroups.Contains($_) })
    foreach ($name in $names) {
        [pscustomobject]@{ Name = $name; Description = $(if ($script:SettingGroups.Contains($name)) { $script:SettingGroups[$name] } else { '' }) }
    }
}

function Get-AUPGuiKeyFields {
    # The per-user keys the window offers, with whether this user has stored each
    $stored = @{}
    foreach ($entry in Get-AUPSecretNames) { $stored[$entry.Name] = $entry.Stored }
    foreach ($key in $script:KeyFields) {
        [pscustomobject]@{ Name = $key.Name; Label = $key.Label; Help = $key.Help; Stored = [bool]$stored[$key.Name] }
    }
}

function Format-AUPGuiNameList {
    # "A", "A and B", "A, B and C"
    param([string[]]$Names)
    $Names = @($Names | Where-Object { $_ })
    if ($Names.Count -le 1) { return ($Names -join '') }
    return (($Names[0..($Names.Count - 2)] -join ', ') + ' and ' + $Names[-1])
}

#endregion

#region App details

function Get-AUPAppDetailSections {
    # The detail pane's content for one catalog app, as sections of rows. Section: Title, Level
    # ('Fail' for problems), Rows. Row: Label, Value, Kind (Text, Code, Path, Cve) and Level
    # (Fail, Warn, Done or ''); a Cve row also has Url, Severity and Kev. Empty values are left out.
    param([Parameter(Mandatory)]$App)

    $sections = New-Object System.Collections.Generic.List[object]
    $current = @{ Rows = $null }   # the rows of the section being filled
    $section = {
        param($title, $level = '')
        $current.Rows = New-Object System.Collections.Generic.List[object]
        $sections.Add([pscustomobject]@{ Title = $title; Level = $level; Rows = $current.Rows })
    }
    $add = {
        param($label, $value, $kind = 'Text', $level = '')
        if ($null -eq $value -or "$value" -eq '') { return }
        $current.Rows.Add([pscustomobject]@{ Label = $label; Value = [string]$value; Kind = $kind; Level = $level; Url = ''; Severity = ''; Kev = $false })
    }

    # Problems first, so they are seen without scrolling
    # (Objects, not pairs of strings: one pair alone would be unrolled into its two strings)
    # A check error while a version was still found (another source answered) is only a note
    $checkFound = [string]$App.State.Status -in 'UpdateAvailable', 'UpToDate'
    $problems = @(
        [pscustomobject]@{ Stage = 'Check'; Error = $(if (-not $checkFound) { $App.State.LastError }) }
        [pscustomobject]@{ Stage = 'Download'; Error = $App.State.DownloadError }
        [pscustomobject]@{ Stage = 'Package'; Error = $App.State.PackageError }
        [pscustomobject]@{ Stage = 'Publish'; Error = $App.State.PublishError }
    ) | Where-Object { $_.Error }
    if ($problems) {
        & $section 'Last errors' 'Fail'
        foreach ($problem in $problems) { & $add $problem.Stage $problem.Error 'Text' 'Fail' }
    }

    & $section 'Version'
    $statusLevel = switch ([string]$App.State.Status) { 'SourceBroken' { 'Fail' } 'NoSourceFound' { 'Warn' } 'Unknown' { 'Warn' } 'UpToDate' { 'Done' } default { '' } }
    $statusText = if ($script:StatusText.ContainsKey([string]$App.State.Status)) { $script:StatusText[[string]$App.State.Status] } else { $App.State.Status }
    & $add 'Status' $statusText 'Text' $statusLevel
    & $add 'Deployed' $App.ConfigMgr.DeployedVersion
    & $add 'Latest' $(if ($App.State.LatestVersion) { "$($App.State.LatestVersion) from $($App.State.LatestSource)" })
    if ($App.State.LatestSource -eq 'Web') { & $add 'Web source' "$(Get-AUPWebMode $App.Lookup) mode, found with this app's own Web settings (no published hash: the installer must be signed)" }
    & $add 'First seen' $App.State.LatestFirstSeen
    & $add 'Last checked' $App.State.LastChecked
    if ($checkFound) { & $add 'Lookup notes' $App.State.LastError 'Text' 'Warn' }

    $vulnerability = $App.Vulnerability
    if ($vulnerability -and ($vulnerability.Cpe -or $vulnerability.Status)) {
        & $section 'CVEs'
        if ($vulnerability.Status -eq 'Checked') {
            & $add 'Deployed' "$($vulnerability.DeployedVersion): $($vulnerability.DeployedCount) CVE(s), max CVSS $($vulnerability.MaxCvss), max EPSS $($vulnerability.MaxEpss)"
            & $add 'Update' "$($vulnerability.LatestVersion) fixes $($vulnerability.FixedCount), leaves $($vulnerability.LatestCount)"
            & $add 'Known exploited' $(if ($vulnerability.Kev) { "YES: $(@($vulnerability.KevIds) -join ', ')" } else { 'no' }) 'Text' $(if ($vulnerability.Kev) { 'Fail' } else { '' })
            foreach ($cve in @($vulnerability.Top) | Select-Object -First 8) {
                if (-not $cve) { continue }
                $current.Rows.Add([pscustomobject]@{
                    Label = ''; Kind = 'Cve'; Level = ''
                    Value = "$($cve.Id): CVSS $($cve.Cvss) $($cve.Severity), EPSS $($cve.Epss)$(if ($cve.Kev) { ', KEV' })"
                    Url = "https://nvd.nist.gov/vuln/detail/$($cve.Id)"; Severity = [string]$cve.Severity; Kev = [bool]$cve.Kev
                    Id = $cve.Id; Detail = "CVSS $($cve.Cvss) $($cve.Severity), EPSS $($cve.Epss)"
                })
            }
            & $add 'Checked' "$($vulnerability.CheckedAt) ($($vulnerability.Source))"
        }
        elseif ($vulnerability.Status) { & $add 'Status' "$($vulnerability.Status): $($vulnerability.Error)" 'Text' 'Warn' }
        & $add 'CPE' $(if ($vulnerability.Cpe) { "$($vulnerability.Cpe)$(if ($vulnerability.CpeSource) { "  ($($vulnerability.CpeSource))" })" }) 'Code'
    }

    & $section 'Download'
    & $add 'Version' $App.State.DownloadedVersion
    & $add 'File' $App.State.DownloadedFile 'Path'
    & $add 'Method' $(if ($App.State.DownloadMethod) { "$($App.State.DownloadMethod), hash checked: $($App.State.DownloadHashChecked)" })

    & $section 'Scan'
    $verdictLevel = switch ([string]$App.Security.Verdict) { 'Blocked' { 'Fail' } 'Review' { 'Warn' } 'Pass' { 'Done' } default { '' } }
    & $add 'Verdict' $App.Security.Verdict 'Text' $verdictLevel
    & $add 'Reason' $App.Security.Reason
    & $add 'Signer' $App.Security.Signer
    & $add 'Trusted signer' $App.Security.TrustedSigner
    & $add 'SHA256' $App.Security.Sha256 'Code'
    if ($App.Security.Override) { & $add 'Override' "$($App.Security.Override.By) at $($App.Security.Override.At): $($App.Security.Override.Reason)" 'Text' 'Warn' }

    if ($App.Analysis) {
        $spec = $null
        try { $spec = Resolve-AUPPackageSpec -Analysis $App.Analysis -Recipe $App.Recipe } catch { }
        & $section 'Analysis'
        & $add 'Installer' $(if ($App.Analysis.PayloadMode -eq 'Extract') { "$($App.Analysis.InstallerType), runs $($App.Analysis.InnerInstaller) ($($App.Analysis.InnerType))" } else { $App.Analysis.InstallerType })
        & $add 'Product' (("$($App.Analysis.ProductName) $($App.Analysis.ProductVersion)").Trim())
        & $add 'Product code' $App.Analysis.ProductCode 'Code'
        & $add 'Scope' $App.Analysis.Scope
        if ($spec) {
            & $add 'Format' (Get-AUPGuiFormatLabel $spec.Format)
            if ($spec.FormatNote) { & $add 'Format note' $spec.FormatNote 'Text' 'Warn' }
            if (@($spec.TransformNames).Count) { & $add 'Transforms' ((@($spec.TransformNames) | ForEach-Object { "Files\$_" }) -join '; ') 'Code' }
            & $add 'Install args' $(if ($spec.InstallArgs) { "$($spec.InstallArgs)  ($($App.Analysis.SwitchSource))" } else { '(none)' }) 'Code'
            & $add 'Uninstall' (("$($spec.UninstallMethod) $($spec.UninstallArgs) $($spec.UninstallCommand)").Trim()) 'Code'
            & $add 'Detection' ($spec.Detection | ConvertTo-Json -Compress -Depth 4) 'Code'
            if (-not $spec.NeedsConfirmation) { & $add 'Approved' 'not needed (MSI)' 'Text' 'Done' }
            elseif ($App.Approvals.SwitchesConfirmed -and $App.Approvals.SwitchKey -eq $spec.SwitchKey) { & $add 'Approved' "yes, by $($App.Approvals.ConfirmedBy) at $($App.Approvals.ConfirmedAt)" 'Text' 'Done' }
            else { & $add 'Approved' 'NO - review the switches, then Approve' 'Text' 'Warn' }
        }
        & $add 'Notes' $App.Analysis.Notes
    }

    & $section 'Package and publish'
    & $add 'Packaged' $(if ($App.State.PackagedVersion) { "$($App.State.PackagedVersion) ($($App.State.PackageFormat))" })
    & $add 'Package path' $App.State.PackagePath 'Path'
    & $add 'Published' $(if ($App.State.PublishedName) { "$($App.State.PublishedName) at $($App.State.LastPublished)" })
    & $add 'Content' $App.State.PublishedContent 'Path'
    & $add 'Supersedes' $App.State.SupersededName

    & $section 'Testing'
    $resultLevel = { param($status) switch ([string]$status) { 'Passed' { 'Done' } 'Failed' { 'Fail' } 'Inconclusive' { 'Warn' } default { '' } } }
    & $add 'Lab test' $(if ($App.Test.LabStatus) { "$($App.Test.LabStatus) ($($App.Test.LabForVersion))" }) 'Text' (& $resultLevel $App.Test.LabStatus)
    foreach ($result in @($App.Test.LabResults)) { if ($result) { & $add '  VM' "$($result.Vm) [$($result.Transport)] $($result.Status)$(if ($result.Reason) { ': ' + $result.Reason })" 'Text' (& $resultLevel $result.Status) } }
    & $add 'Collection test' $(if ($App.Test.Status) { "$($App.Test.Status) on $($App.Test.Collection) ($($App.Test.ForVersion))" }) 'Text' (& $resultLevel $App.Test.Status)
    foreach ($device in @($App.Test.Devices)) { if ($device) { & $add '  Device' "$($device.Device): install $($device.Install), uninstall $($device.Uninstall)" } }
    & $add 'Reason' $App.Test.Reason
    & $add 'Promoted' $(if ($App.Test.PromotedVersion) { "$($App.Test.PromotedVersion) to $($App.Test.PromotedTo) at $($App.Test.PromotedAt)" }) 'Text' 'Done'
    if ($App.PSObject.Properties['Reminder'] -and $App.Reminder.LastSentAt) {
        & $add 'Last reminder' "$($App.Reminder.LastSentAt) for $($App.Reminder.LastSentVersion): $($App.Reminder.LastReason)"
    }

    & $section 'App'
    & $add 'Id' $App.Id 'Code'
    & $add 'Publisher' $App.Publisher
    & $add 'Enabled' $App.Enabled
    & $add 'ConfigMgr app' $App.ConfigMgr.ApplicationName
    $lookup = @($App.Lookup.PSObject.Properties | Where-Object { $_.Value } | ForEach-Object { "$($_.Name)=$($_.Value)" })
    & $add 'Lookup' ($lookup -join '; ')

    # Sections with no rows are left out
    @($sections | Where-Object { $_.Rows.Count })
}

function Get-AUPAppDetailText {
    # The detail pane as plain text (Copy details, and for checks)
    param([Parameter(Mandatory)]$App)

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("$($App.AppName)")
    foreach ($section in Get-AUPAppDetailSections -App $App) {
        $lines.Add('')
        $lines.Add("-- $($section.Title)")
        foreach ($row in $section.Rows) {
            $label = if ($row.Kind -eq 'Cve') { "  $($row.Id)" } else { $row.Label }
            $value = if ($row.Kind -eq 'Cve') { $row.Detail + $(if ($row.Kev) { ', KEV' }) } else { $row.Value }
            $lines.Add(('{0,-16} {1}' -f "$label`:", $value))
        }
    }
    return ($lines -join [Environment]::NewLine)
}

function Get-AUPGuiAppActions {
    # Whether each detail-pane action fits the app: Enabled, Highlight (the app is waiting for
    # it) and Why (shown on the button). Selection count and role are checked by the caller.
    param([Parameter(Mandatory)]$App)

    $spec = $null
    if ($App.Analysis) { try { $spec = Resolve-AUPPackageSpec -Analysis $App.Analysis -Recipe $App.Recipe } catch { } }
    $needsApproval = $spec -and $spec.NeedsConfirmation -and -not ($App.Approvals.SwitchesConfirmed -and $App.Approvals.SwitchKey -eq $spec.SwitchKey)
    $verdict = [string]$App.Security.Verdict
    @{
        Approve   = [pscustomobject]@{
            Enabled = [bool]($spec -and $spec.NeedsConfirmation); Highlight = [bool]$needsApproval
            Why = if (-not $App.Analysis) { 'Run Analyze first: there are no switches to approve yet.' } elseif (-not $spec) { 'The analysis cannot be used; see the Analysis section.' }
                  elseif ($needsApproval) { 'The switches, uninstall and detection of this EXE installer wait for your approval.' }
                  elseif ($spec.NeedsConfirmation) { 'Already approved; approve again after changing the recipe.' } else { 'An MSI needs no approval.' }
        }
        Override  = [pscustomobject]@{
            Enabled = $verdict -in 'Blocked', 'Review'; Highlight = $verdict -in 'Blocked', 'Review'
            Why = if (-not $App.Security.Sha256) { 'Run Scan first.' } elseif ($verdict -eq 'Blocked') { 'The scan blocked this installer. Check it, then accept it with a reason.' }
                  elseif ($verdict -eq 'Review') { 'The scan wants a review of this installer.' } else { 'The scan passed: there is nothing to override.' }
        }
        Supersede = [pscustomobject]@{
            Enabled = [bool]$App.State.PublishedName; Highlight = $false
            Why = if ($App.State.PublishedName) { 'Make the published version supersede the previous one.' } else { 'Publish the app first.' }
        }
        Promote   = [pscustomobject]@{
            Enabled = [bool]$App.State.PublishedName; Highlight = [string]$App.Test.Status -eq 'Passed' -and $App.Test.PromotedVersion -ne $App.State.PublishedVersion
            Why = if (-not $App.State.PublishedName) { 'Publish the app first.' } elseif ([string]$App.Test.Status -eq 'Passed') { 'Tested: deploy it to the promote collection.' } else { 'Deploy the selected apps to the promote collection (best after a passed test).' }
        }
    }
}

#endregion

#region Markdown (Help > Instructions)

# A small Markdown reader for the help documents, so they are shown formatted without another
# DLL. It covers what INSTRUCTIONS.md uses: headings, paragraphs, bold and italic, inline code,
# code blocks, bullet and numbered lists (nested), tables, links, block quotes and rules.
# ConvertFrom-AUPMarkdown makes plain block objects (tested without WPF); the renderer turns them
# into a WPF FlowDocument.

$script:MdInlinePattern = '\\([\\`*_\[\]()#+\-.!|>])' +           # 1: an escaped character
    '|`([^`]+)`' +                                                # 2: inline code
    '|\[([^\]]+)\]\(([^)\s]+)\)' +                                # 3, 4: link text and target
    '|\*\*(.+?)\*\*' +                                            # 5: bold
    '|(?<![\w])__(.+?)__(?![\w])' +                               # 6: bold
    '|\*(?![\s*])(.+?)(?<![\s*])\*' +                             # 7: italic
    '|(?<![\w])_(?![\s_])(.+?)(?<![\s_])_(?![\w])'                # 8: italic (not inside words such as GITHUB_TOKEN)

function ConvertFrom-AUPMarkdownInline {
    # Splits a line of Markdown into spans: Kind Text, Code or Link, with Text, Url, Bold, Italic
    param([AllowEmptyString()][string]$Text, [bool]$Bold = $false, [bool]$Italic = $false)
    $span = { param($kind, $value, $url) [pscustomobject]@{ Kind = $kind; Text = $value; Url = $url; Bold = $Bold; Italic = $Italic } }
    $position = 0
    foreach ($match in [regex]::Matches($Text, $script:MdInlinePattern)) {
        if ($match.Index -gt $position) { & $span 'Text' $Text.Substring($position, $match.Index - $position) '' }
        $g = $match.Groups
        if ($g[1].Success) { & $span 'Text' $g[1].Value '' }
        elseif ($g[2].Success) { & $span 'Code' $g[2].Value '' }
        elseif ($g[3].Success) { & $span 'Link' $g[3].Value $g[4].Value }
        elseif ($g[5].Success -or $g[6].Success) {
            $inner = if ($g[5].Success) { $g[5].Value } else { $g[6].Value }
            ConvertFrom-AUPMarkdownInline -Text $inner -Bold $true -Italic $Italic
        }
        else {
            $inner = if ($g[7].Success) { $g[7].Value } else { $g[8].Value }
            ConvertFrom-AUPMarkdownInline -Text $inner -Bold $Bold -Italic $true
        }
        $position = $match.Index + $match.Length
    }
    if ($position -lt $Text.Length) { & $span 'Text' $Text.Substring($position) '' }
}

function Get-AUPMarkdownAnchor {
    # The anchor of a heading as GitHub makes it: "Run on and Force" -> "run-on-and-force"
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $plain = $Text -replace '\[([^\]]+)\]\([^)]*\)', '$1'
    $plain = $plain.ToLowerInvariant() -replace '[^\w\- ]', ''
    return ($plain.Trim() -replace ' ', '-')
}

function Split-AUPMarkdownRow {
    # The cells of a table row: | a | b | -> a, b
    param([Parameter(Mandatory)][string]$Line)
    $trimmed = $Line.Trim()
    if ($trimmed.StartsWith('|')) { $trimmed = $trimmed.Substring(1) }
    if ($trimmed.EndsWith('|') -and -not $trimmed.EndsWith('\|')) { $trimmed = $trimmed.Substring(0, $trimmed.Length - 1) }
    @($trimmed -split '(?<!\\)\|' | ForEach-Object { $_.Trim() -replace '\\\|', '|' })
}

$script:MdListItem = '^(\s*)([-*+]|\d+[.)])\s+(.*)$'
$script:MdHeading = '^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$'
$script:MdRule = '^\s{0,3}([-*_])(\s*\1){2,}\s*$'
$script:MdFence = '^\s*(```|~~~)\s*([\w+-]*)\s*$'
$script:MdTableSeparator = '^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?\s*$'

function Test-AUPMarkdownBlockStart {
    # $true when line $Index starts a block other than a paragraph (ends a paragraph)
    param([string[]]$Lines, [int]$Index)
    $line = $Lines[$Index]
    if ($line -match $script:MdHeading -or $line -match $script:MdFence -or $line -match $script:MdRule -or $line -match '^\s*>') { return $true }
    if ($line -match $script:MdListItem) { return $true }
    return ($line -match '^\s*\|' -and $Index + 1 -lt $Lines.Count -and $Lines[$Index + 1] -match $script:MdTableSeparator)
}

function ConvertFrom-AUPMarkdown {
    # Reads Markdown into blocks: Heading (Level, Text, Anchor), Paragraph (Text), List (Items with
    # Level, Ordered, Text), Code (Text, Language), Table (Header, Rows), Quote (Text) and Rule.
    # Text keeps the inline Markdown (ConvertFrom-AUPMarkdownInline); "`n" marks a hard line break.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $lines = @($Text -split '\r?\n')
    $count = $lines.Count
    $anchors = @{}
    $i = 0
    while ($i -lt $count) {
        $line = $lines[$i]
        if (-not $line.Trim()) { $i++; continue }

        if ($line -match $script:MdFence) {
            $fence = $Matches[1]; $language = $Matches[2]
            $code = New-Object Collections.Generic.List[string]
            $i++
            while ($i -lt $count -and $lines[$i] -notmatch "^\s*$([regex]::Escape($fence))\s*$") { $code.Add($lines[$i]); $i++ }
            $i++   # the closing fence
            [pscustomobject]@{ Type = 'Code'; Text = ($code -join "`n"); Language = $language }
            continue
        }
        if ($line -match $script:MdHeading) {
            $title = $Matches[2]
            $anchor = Get-AUPMarkdownAnchor $title
            # Repeated headings get -1, -2 ... as on GitHub
            if ($anchors.ContainsKey($anchor)) { $anchors[$anchor]++; $anchor = "$anchor-$($anchors[$anchor])" } else { $anchors[$anchor] = 0 }
            [pscustomobject]@{ Type = 'Heading'; Level = $Matches[1].Length; Text = $title; Anchor = $anchor }
            $i++; continue
        }
        if ($line -match $script:MdRule) { [pscustomobject]@{ Type = 'Rule' }; $i++; continue }
        if ($line -match '^\s*\|' -and $i + 1 -lt $count -and $lines[$i + 1] -match $script:MdTableSeparator) {
            $header = @(Split-AUPMarkdownRow $line)
            $rows = New-Object Collections.Generic.List[object]
            $i += 2
            while ($i -lt $count -and $lines[$i] -match '^\s*\|') {
                $cells = @(Split-AUPMarkdownRow $lines[$i])
                # Every row gets the header's number of cells
                $rows.Add(@(0..($header.Count - 1) | ForEach-Object { if ($_ -lt $cells.Count) { $cells[$_] } else { '' } }))
                $i++
            }
            [pscustomobject]@{ Type = 'Table'; Header = $header; Rows = $rows.ToArray() }
            continue
        }
        if ($line -match $script:MdListItem) {
            $items = New-Object Collections.Generic.List[object]
            $indents = New-Object Collections.Generic.List[int]
            while ($i -lt $count) {
                $current = $lines[$i]
                if ($current -match $script:MdListItem) {
                    $indent = $Matches[1].Replace("`t", '    ').Length
                    while ($indents.Count -and $indent -lt $indents[$indents.Count - 1]) { $indents.RemoveAt($indents.Count - 1) }
                    if (-not $indents.Count -or $indent -gt $indents[$indents.Count - 1]) { $indents.Add($indent) }
                    # Read the groups first: -match below replaces $Matches
                    $marker = $Matches[2]; $itemText = $Matches[3]
                    $items.Add([pscustomobject]@{ Level = $indents.Count - 1; Ordered = $marker -match '\d'; Text = $itemText })
                    $i++
                }
                elseif (-not $current.Trim()) {
                    # A blank line inside a list: the list goes on when the next line is an item
                    $next = $i + 1
                    while ($next -lt $count -and -not $lines[$next].Trim()) { $next++ }
                    if ($next -lt $count -and $lines[$next] -match $script:MdListItem) { $i = $next } else { break }
                }
                elseif ($current -match '^\s+\S' -and -not (Test-AUPMarkdownBlockStart -Lines $lines -Index $i)) {
                    $items[$items.Count - 1].Text += ' ' + $current.Trim()   # continuation line
                    $i++
                }
                else { break }
            }
            [pscustomobject]@{ Type = 'List'; Items = $items.ToArray() }
            continue
        }
        if ($line -match '^\s*>') {
            $quote = New-Object Collections.Generic.List[string]
            while ($i -lt $count -and $lines[$i] -match '^\s*>\s?(.*)$') { if ($Matches[1].Trim()) { $quote.Add($Matches[1].Trim()) }; $i++ }
            [pscustomobject]@{ Type = 'Quote'; Text = ($quote -join ' ') }
            continue
        }

        # A paragraph runs to a blank line or the start of another block. A line ending in two
        # spaces or a backslash breaks the line.
        $text = ''
        while ($i -lt $count -and $lines[$i].Trim()) {
            if ($text -and (Test-AUPMarkdownBlockStart -Lines $lines -Index $i)) { break }
            $part = $lines[$i]
            $break = $part.EndsWith('  ') -or $part.TrimEnd().EndsWith('\')
            $part = $part.Trim().TrimEnd('\').TrimEnd()
            $text += $part + $(if ($break) { "`n" } else { ' ' })
            $i++
        }
        [pscustomobject]@{ Type = 'Paragraph'; Text = $text.TrimEnd() }
    }
}

function Add-AUPGuiMarkdownInlines {
    # Adds the spans of a Markdown line to a FlowDocument inline collection
    param([Parameter(Mandatory)]$Inlines, [AllowEmptyString()][string]$Text)
    foreach ($span in @(ConvertFrom-AUPMarkdownInline -Text $Text)) {
        switch ($span.Kind) {
            'Code' {
                $run = New-Object Windows.Documents.Run($span.Text)
                $run.FontFamily = 'Consolas'
                $run.FontSize = 12
                $run.SetResourceReference([Windows.Documents.TextElement]::BackgroundProperty, 'AUP.Brushes.Code')
                [void]$Inlines.Add($run)
            }
            'Link' {
                $link = New-Object Windows.Documents.Hyperlink
                [void]$link.Inlines.Add((New-Object Windows.Documents.Run($span.Text)))
                $link.Tag = $span.Url
                $link.ToolTip = $span.Url
                $link.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, 'MahApps.Brushes.Accent')
                $link.Add_Click({ param($sender) Invoke-AUPGuiSafely { Invoke-AUPGuiHelpLink -Target ([string]$sender.Tag) } })
                [void]$Inlines.Add($link)
            }
            default {
                $parts = $span.Text -split "`n"
                for ($p = 0; $p -lt $parts.Count; $p++) {
                    if ($p -gt 0) { [void]$Inlines.Add((New-Object Windows.Documents.LineBreak)) }
                    if (-not $parts[$p]) { continue }
                    $run = New-Object Windows.Documents.Run($parts[$p])
                    if ($span.Bold) { $run.FontWeight = 'SemiBold' }
                    if ($span.Italic) { $run.FontStyle = 'Italic' }
                    [void]$Inlines.Add($run)
                }
            }
        }
    }
}

function New-AUPGuiMarkdownParagraph {
    param([AllowEmptyString()][string]$Text, [string]$Margin = '0,0,0,8')
    $paragraph = New-Object Windows.Documents.Paragraph
    $paragraph.Margin = $Margin
    Add-AUPGuiMarkdownInlines -Inlines $paragraph.Inlines -Text $Text
    return $paragraph
}

function ConvertTo-AUPGuiFlowDocument {
    # Renders Markdown blocks as a FlowDocument in the theme's colours. -Anchors receives each
    # heading's anchor -> paragraph, for links within the document.
    param([object[]]$Blocks, [hashtable]$Anchors = @{})
    $doc = New-Object Windows.Documents.FlowDocument
    $doc.FontFamily = 'Segoe UI'
    $doc.FontSize = 13
    $doc.PagePadding = '4,0,24,16'
    $doc.TextAlignment = 'Left'
    $doc.SetResourceReference([Windows.Documents.FlowDocument]::ForegroundProperty, 'MahApps.Brushes.ThemeForeground')
    $headingSizes = @{ 1 = 24; 2 = 19; 3 = 15.5; 4 = 14; 5 = 13; 6 = 13 }

    foreach ($block in $Blocks) {
        switch ($block.Type) {
            'Heading' {
                $margin = switch ($block.Level) { 1 { '0,2,0,10' } 2 { '0,20,0,8' } default { '0,14,0,4' } }
                $paragraph = New-AUPGuiMarkdownParagraph -Text $block.Text -Margin $margin
                $paragraph.FontSize = $headingSizes[[int]$block.Level]
                $paragraph.FontWeight = 'SemiBold'
                if ($block.Level -le 2) {
                    $paragraph.BorderThickness = '0,0,0,1'
                    $paragraph.Padding = '0,0,0,3'
                    $paragraph.SetResourceReference([Windows.Documents.Block]::BorderBrushProperty, 'MahApps.Brushes.Gray8')
                }
                $Anchors[$block.Anchor] = $paragraph
                $doc.Blocks.Add($paragraph)
            }
            'Paragraph' { $doc.Blocks.Add((New-AUPGuiMarkdownParagraph -Text $block.Text)) }
            'Quote' {
                $section = New-Object Windows.Documents.Section
                $section.BorderThickness = '3,0,0,0'
                $section.Padding = '10,2,0,2'
                $section.Margin = '0,0,0,10'
                $section.SetResourceReference([Windows.Documents.Block]::BorderBrushProperty, 'MahApps.Brushes.Accent')
                $section.Blocks.Add((New-AUPGuiMarkdownParagraph -Text $block.Text -Margin '0'))
                $doc.Blocks.Add($section)
            }
            'Rule' {
                $rule = New-Object Windows.Documents.Paragraph
                $rule.Margin = '0,4,0,12'
                $rule.FontSize = 2
                $rule.BorderThickness = '0,0,0,1'
                $rule.SetResourceReference([Windows.Documents.Block]::BorderBrushProperty, 'MahApps.Brushes.Gray7')
                $doc.Blocks.Add($rule)
            }
            'Code' {
                $paragraph = New-Object Windows.Documents.Paragraph
                $paragraph.FontFamily = 'Consolas'
                $paragraph.FontSize = 12
                $paragraph.Padding = '10,6'
                $paragraph.Margin = '0,0,0,10'
                $paragraph.SetResourceReference([Windows.Documents.TextElement]::BackgroundProperty, 'AUP.Brushes.Code')
                $codeLines = $block.Text -split "`n"
                for ($l = 0; $l -lt $codeLines.Count; $l++) {
                    if ($l -gt 0) { [void]$paragraph.Inlines.Add((New-Object Windows.Documents.LineBreak)) }
                    [void]$paragraph.Inlines.Add((New-Object Windows.Documents.Run($codeLines[$l])))
                }
                $doc.Blocks.Add($paragraph)
            }
            'List' {
                # One List per nesting level; a deeper item opens a List inside the previous item
                $stack = New-Object Collections.Generic.List[object]
                $root = $null
                foreach ($item in $block.Items) {
                    $level = [Math]::Min([int]$item.Level, $stack.Count)
                    while ($stack.Count -gt $level + 1) { $stack.RemoveAt($stack.Count - 1) }
                    if ($stack.Count -eq $level) {
                        $list = New-Object Windows.Documents.List
                        $list.MarkerStyle = if ($item.Ordered) { 'Decimal' } else { 'Disc' }
                        $list.Margin = if ($level -eq 0) { '0,0,0,8' } else { '0,2,0,0' }
                        $list.Padding = '22,0,0,0'
                        if ($level -eq 0) { $root = $list }
                        else {
                            $parent = $stack[$level - 1]
                            $parent.ListItems.LastListItem.Blocks.Add($list)
                        }
                        $stack.Add($list)
                    }
                    $listItem = New-Object Windows.Documents.ListItem
                    $listItem.Blocks.Add((New-AUPGuiMarkdownParagraph -Text $item.Text -Margin '0,0,0,3'))
                    $stack[$level].ListItems.Add($listItem)
                }
                if ($root) { $doc.Blocks.Add($root) }
            }
            'Table' {
                $table = New-Object Windows.Documents.Table
                $table.CellSpacing = 0
                $table.Margin = '0,0,0,12'
                $table.BorderThickness = '1'
                $table.SetResourceReference([Windows.Documents.Block]::BorderBrushProperty, 'MahApps.Brushes.Gray8')
                # Column widths follow the longest text in each column (within 1 to 5 parts)
                for ($col = 0; $col -lt $block.Header.Count; $col++) {
                    $longest = @(@($block.Header[$col]) + @($block.Rows | ForEach-Object { $_[$col] }) | ForEach-Object { ([string]$_).Length } | Measure-Object -Maximum).Maximum
                    $column = New-Object Windows.Documents.TableColumn
                    $column.Width = [Windows.GridLength]::new([Math]::Max(1, [Math]::Min(5, $longest / 14)), 'Star')
                    $table.Columns.Add($column)
                }
                $group = New-Object Windows.Documents.TableRowGroup
                $table.RowGroups.Add($group)
                $all = @(, @($block.Header)) + @($block.Rows)
                for ($r = 0; $r -lt $all.Count; $r++) {
                    $tableRow = New-Object Windows.Documents.TableRow
                    if ($r -eq 0) {
                        $tableRow.FontWeight = 'SemiBold'
                        $tableRow.SetResourceReference([Windows.Documents.TextElement]::BackgroundProperty, 'AUP.Brushes.GridHeader')
                    }
                    elseif ($r % 2 -eq 0) { $tableRow.SetResourceReference([Windows.Documents.TextElement]::BackgroundProperty, 'AUP.Brushes.RowAlt') }
                    foreach ($cellText in $all[$r]) {
                        $cell = New-Object Windows.Documents.TableCell
                        $cell.Padding = '6,3'
                        $cell.BorderThickness = '0,0,0,1'
                        $cell.SetResourceReference([Windows.Documents.TableCell]::BorderBrushProperty, 'MahApps.Brushes.Gray8')
                        $cell.Blocks.Add((New-AUPGuiMarkdownParagraph -Text ([string]$cellText) -Margin '0'))
                        $tableRow.Cells.Add($cell)
                    }
                    $group.Rows.Add($tableRow)
                }
                $doc.Blocks.Add($table)
            }
        }
    }
    return $doc
}

#endregion

#region Help, FAQ and questions (UI-5)

$script:InstructionsPath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\INSTRUCTIONS.md'))

# Example questions; the full guide is INSTRUCTIONS.md
$script:FaqEntries = @(
    @{ Q = 'Why is a button greyed out?'
       A = 'Hover over it to see why. A button is disabled when your role does not allow it (Viewer, Operator, Admin), while a run is in progress, or when it needs exactly one selected app.' }
    @{ Q = 'What is the difference between Check and Check to Package?'
       A = 'Check only looks up the latest version of each app. Check to Package runs Check, Download, Scan, Analyze and Package in one go. Publishing to ConfigMgr is always a separate step (Deliver > Publish).' }
    @{ Q = 'An app shows "No source found" or "Source broken". What now?'
       A = 'No version source knows the app under its name. Select it and fill in the Web source in the Recipe box (a download link or a page with the version), then run Check again. Test internet access on the Settings tab shows whether a website is blocked.' }
    @{ Q = 'What does Exclude do, and how do I undo it?'
       A = 'An excluded app stays in the catalog but is hidden, skipped by every stage and not added again by imports. Tick Show excluded, select the app and click Exclude selected again to include it.' }
    @{ Q = 'Where are my keys stored? Can other people see them?'
       A = 'Under Settings > Your keys, encrypted with Windows DPAPI in your own profile. They are never written to the shared data folder, and nobody else can read them.' }
    @{ Q = 'The status bar says the catalog is in use. What should I do?'
       A = 'Someone else is running a stage on the same data folder. Wait for it to finish; your window reloads the catalog by itself. A lock older than the stale-lock time in Shared mode settings can be taken over.' }
)

function Get-AUPGuiFaq { $script:FaqEntries | ForEach-Object { [pscustomobject]@{ Question = $_.Q; Answer = $_.A } } }

function Update-AUPGuiHelp {
    # Fills the FAQ, About and the submitted questions
    $state = $script:State
    $c = $state.Controls
    $info = Get-AUPAppInfo
    $c.AboutName.Text = $info.Name
    $c.AboutAuthor.Text = $info.Author
    $c.AboutVersion.Text = $info.Version
    $c.AboutDate.Text = $info.Date
    $c.InstructionsPath.Text = $script:InstructionsPath
    $c.FaqPanel.Children.Clear()
    foreach ($entry in Get-AUPGuiFaq) {
        $question = New-Object Windows.Controls.TextBlock
        $question.Text = $entry.Question
        $question.FontWeight = 'SemiBold'
        $question.TextWrapping = 'Wrap'
        $question.Margin = '0,8,0,2'
        $answer = New-Object Windows.Controls.TextBlock
        $answer.Text = $entry.Answer
        $answer.TextWrapping = 'Wrap'
        $answer.Opacity = 0.85
        $answer.MaxWidth = 760
        $answer.HorizontalAlignment = 'Left'
        [void]$c.FaqPanel.Children.Add($question)
        [void]$c.FaqPanel.Children.Add($answer)
    }
    Update-AUPGuiQuestions
}

function Format-AUPGuiQuestionsHeader {
    # "Submitted questions (2 open, 1 answered)"
    param([object[]]$Questions)
    $open = @($Questions | Where-Object { $_.Status -eq 'Open' }).Count
    $answered = @($Questions | Where-Object { $_.Status -eq 'Answered' }).Count
    if (-not ($open + $answered)) { return 'Submitted questions (none yet)' }
    return "Submitted questions ($open open, $answered answered)"
}

function Update-AUPGuiQuestions {
    # Lists the submitted questions, newest first; Admins get "Mark answered" on open ones
    $state = $script:State
    $c = $state.Controls
    $panel = $c.QuestionsPanel
    $panel.Children.Clear()
    $all = @()
    try { $all = @(Get-AUPQuestions -DataPath $state.DataPath) }
    catch { $c.QuestionsHeader.Text = "Submitted questions (cannot read: $($_.Exception.Message))"; return }
    $c.QuestionsHeader.Text = Format-AUPGuiQuestionsHeader -Questions $all
    $shown = @($all | Where-Object { $_.Status -eq 'Open' -or $c.ChkShowAnswered.IsChecked })
    [array]::Reverse($shown)
    $isAdmin = $state.Role -and (Test-AUPRoleAllows -Role $state.Role.Role -Stage 'AnswerQuestion')
    if (-not $shown.Count) {
        $none = New-Object Windows.Controls.TextBlock
        $none.Text = if ($all.Count) { 'No open questions.' } else { 'No questions yet.' }
        $none.Opacity = 0.7
        [void]$panel.Children.Add($none)
        return
    }
    foreach ($question in $shown) {
        $card = New-Object Windows.Controls.Border
        $card.BorderThickness = '1'
        $card.Padding = '10,6'
        $card.Margin = '0,0,0,6'
        $card.MaxWidth = 760
        $card.HorizontalAlignment = 'Left'
        $card.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, 'MahApps.Brushes.Gray8')
        $card.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, $(if ($question.Status -eq 'Open') { 'AUP.Brushes.RowAlt' } else { 'AUP.Brushes.Row' }))
        $stack = New-Object Windows.Controls.StackPanel
        $text = New-Object Windows.Controls.TextBlock
        $text.Text = $question.Text
        $text.TextWrapping = 'Wrap'
        [void]$stack.Children.Add($text)
        $meta = New-Object Windows.Controls.TextBlock
        $meta.Text = "$($question.Status)  $([char]0x00B7)  asked by $($question.User), $($question.Time)"
        $meta.FontSize = 11.5
        $meta.Opacity = 0.7
        $meta.Margin = '0,3,0,0'
        if ($question.Status -eq 'Open') { $meta.FontWeight = 'SemiBold' }
        [void]$stack.Children.Add($meta)
        if ($question.Status -eq 'Answered') {
            $answer = New-Object Windows.Controls.TextBlock
            $answer.TextWrapping = 'Wrap'
            $answer.Margin = '0,4,0,0'
            $answer.Text = if ($question.Answer) { "Answer from $($question.AnsweredBy) ($($question.AnsweredTime)): $($question.Answer)" } else { "Marked answered by $($question.AnsweredBy) ($($question.AnsweredTime))." }
            [void]$stack.Children.Add($answer)
        }
        elseif ($isAdmin) {
            $button = New-Object Windows.Controls.Button
            $button.Content = 'Mark answered...'
            $button.Style = $state.Window.FindResource('SmallButton')
            $button.Margin = '0,6,0,0'
            $button.HorizontalAlignment = 'Left'
            $button.Tag = $question.Id
            $button.ToolTip = 'Close the question, with an optional answer everyone can read here'
            [Windows.Automation.AutomationProperties]::SetName($button, "Mark answered: $($question.Text)")
            $button.Add_Click({ param($sender) Invoke-AUPGuiSafely { Set-AUPGuiQuestionAnswered -Id ([string]$sender.Tag) } })
            [void]$stack.Children.Add($button)
        }
        $card.Child = $stack
        [void]$panel.Children.Add($card)
    }
}

function Submit-AUPGuiQuestion {
    # Saves the typed question for an Admin to review
    $state = $script:State
    $c = $state.Controls
    Assert-AUPGuiRole 'Question'
    $question = Add-AUPQuestion -DataPath $state.DataPath -Text $c.QuestionBox.Text
    $c.QuestionBox.Clear()
    $c.QuestionStatus.Text = "Sent ($($question.Time)). An Admin will see it below."
    Add-AUPGuiLog "Question submitted for review ($($question.Id))."
    Update-AUPGuiQuestions
}

function Set-AUPGuiQuestionAnswered {
    param([Parameter(Mandatory)][string]$Id)
    $state = $script:State
    Assert-AUPGuiRole 'AnswerQuestion'
    $question = Get-AUPQuestions -DataPath $state.DataPath | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if (-not $question) { throw 'That question is no longer in the list.' }
    $answer = Read-AUPGuiInput -Title 'Mark answered' -Message "Question from $($question.User):`n`n$($question.Text)`n`nAnswer (optional; everyone using this data folder can read it under Help):"
    if ($null -eq $answer) { return }
    Set-AUPQuestionAnswered -DataPath $state.DataPath -Id $Id -Answer $answer
    Add-AUPGuiLog "Question $Id marked answered."
    Update-AUPGuiQuestions
}

function Show-AUPGuiHelpDocument {
    # Shows a Markdown file (INSTRUCTIONS.md by default) formatted in the Help pane
    param([string]$Path = $script:InstructionsPath, [string]$Anchor)
    $state = $script:State
    $c = $state.Controls
    if (-not (Test-Path -LiteralPath $Path)) { throw "$Path not found." }
    $anchors = @{}
    $c.HelpViewer.Document = ConvertTo-AUPGuiFlowDocument -Blocks @(ConvertFrom-AUPMarkdown -Text ([IO.File]::ReadAllText($Path))) -Anchors $anchors
    $state.HelpAnchors = $anchors
    $state.HelpPath = $Path
    $c.HelpDocTitle.Text = $Path
    $c.HelpOverview.Visibility = 'Collapsed'
    $c.HelpDocument.Visibility = 'Visible'
    if ($Anchor -and $anchors.ContainsKey($Anchor)) { $anchors[$Anchor].BringIntoView() }
}

function Hide-AUPGuiHelpDocument {
    $c = $script:State.Controls
    $c.HelpDocument.Visibility = 'Collapsed'
    $c.HelpOverview.Visibility = 'Visible'
}

function Invoke-AUPGuiHelpLink {
    # A link in a help document: #anchor scrolls to the heading, http(s) opens the browser, and a
    # relative .md file (for example OPERATIONS.md) is shown in the Help pane. Nothing else opens.
    param([Parameter(Mandatory)][string]$Target)
    $state = $script:State
    if ($Target.StartsWith('#')) {
        $paragraph = $state.HelpAnchors[$Target.Substring(1)]
        if ($paragraph) { $paragraph.BringIntoView() }
        return
    }
    if ($Target -match '^https?://') { Start-Process $Target; return }
    $file, $anchor = $Target -split '#', 2
    if ($file -match '\.md$' -and $file -notmatch '^[a-z][\w+.-]*:') {
        $base = Split-Path -Parent $(if ($state.HelpPath) { $state.HelpPath } else { $script:InstructionsPath })
        $path = [IO.Path]::GetFullPath((Join-Path $base ($file -replace '/', '\')))
        Show-AUPGuiHelpDocument -Path $path -Anchor $anchor
        return
    }
    throw "Only web links and Markdown files open from the help: $Target"
}

#endregion

#region Theme, filter help and shortcuts (UI-5)

# Our own brushes per theme (see the AUP.Brushes.* resources in MainWindow.xaml). Text on a fill
# keeps a contrast of at least 4.5:1 (Get-AUPContrastRatio, tested).
$script:ThemeBrushes = @{
    Light = [ordered]@{
        'AUP.Brushes.Button' = '#D6DDE6'; 'AUP.Brushes.ButtonBorder' = '#A9B4C2'; 'AUP.Brushes.ButtonHover' = '#C3CEDB'
        'AUP.Brushes.ButtonPressed' = '#AEBCCC'; 'AUP.Brushes.ButtonText' = '#1B1F24'
        'AUP.Brushes.ButtonDisabled' = '#ECEFF3'; 'AUP.Brushes.ButtonDisabledText' = '#8D96A1'; 'AUP.Brushes.ButtonDisabledBorder' = '#D3D9E0'
        'AUP.Brushes.Accent' = '#0063B1'; 'AUP.Brushes.AccentHover' = '#004E8C'; 'AUP.Brushes.AccentPressed' = '#003D6E'; 'AUP.Brushes.AccentText' = '#FFFFFF'
        'AUP.Brushes.Row' = '#FFFFFF'; 'AUP.Brushes.RowAlt' = '#EDF2F9'; 'AUP.Brushes.GridHeader' = '#D9E3F0'; 'AUP.Brushes.GridHeaderText' = '#1B1F24'
        'AUP.Brushes.Selection' = '#D3E5F7'; 'AUP.Brushes.SelectionText' = '#1B1F24'
        'AUP.Brushes.Code' = '#EEF1F5'
        'AUP.Brushes.Fail' = '#B3262A'; 'AUP.Brushes.Warn' = '#8F4600'; 'AUP.Brushes.Done' = '#246A27'
    }
    Dark = [ordered]@{
        'AUP.Brushes.Button' = '#3A424D'; 'AUP.Brushes.ButtonBorder' = '#596473'; 'AUP.Brushes.ButtonHover' = '#47515E'
        'AUP.Brushes.ButtonPressed' = '#54606F'; 'AUP.Brushes.ButtonText' = '#F2F2F2'
        'AUP.Brushes.ButtonDisabled' = '#2D3137'; 'AUP.Brushes.ButtonDisabledText' = '#737C87'; 'AUP.Brushes.ButtonDisabledBorder' = '#3A3F46'
        'AUP.Brushes.Accent' = '#0063B1'; 'AUP.Brushes.AccentHover' = '#1C77C3'; 'AUP.Brushes.AccentPressed' = '#004E8C'; 'AUP.Brushes.AccentText' = '#FFFFFF'
        'AUP.Brushes.Row' = '#252525'; 'AUP.Brushes.RowAlt' = '#2E343C'; 'AUP.Brushes.GridHeader' = '#353D48'; 'AUP.Brushes.GridHeaderText' = '#F2F2F2'
        'AUP.Brushes.Selection' = '#183550'; 'AUP.Brushes.SelectionText' = '#FFFFFF'
        'AUP.Brushes.Code' = '#30353C'
        'AUP.Brushes.Fail' = '#FF7377'; 'AUP.Brushes.Warn' = '#F5A55A'; 'AUP.Brushes.Done' = '#6FCF73'
    }
}

function Get-AUPContrastRatio {
    # WCAG contrast ratio of two #RRGGBB colours (1 to 21)
    param([Parameter(Mandatory)][string]$Foreground, [Parameter(Mandatory)][string]$Background)
    $luminance = {
        param($hex)
        $hex = $hex.TrimStart('#')
        $channels = foreach ($offset in 0, 2, 4) {
            $value = [Convert]::ToInt32($hex.Substring($offset, 2), 16) / 255
            if ($value -le 0.03928) { $value / 12.92 } else { [Math]::Pow(($value + 0.055) / 1.055, 2.4) }
        }
        0.2126 * $channels[0] + 0.7152 * $channels[1] + 0.0722 * $channels[2]
    }
    $a = & $luminance $Foreground
    $b = & $luminance $Background
    return ([Math]::Max($a, $b) + 0.05) / ([Math]::Min($a, $b) + 0.05)
}

# Recipe Format values and the names the window shows for them
$script:FormatLabels = [ordered]@{ Auto = 'Auto'; Plain = 'Plain'; PSADT = 'PSADT'; PSADTNoConfig = 'PSADT (no-config)' }

function Get-AUPGuiFormatLabel {
    # The name the window shows for a recipe Format value
    param([string]$Format)
    if ($script:FormatLabels.Contains($Format)) { return $script:FormatLabels[$Format] }
    return $Format
}

function ConvertFrom-AUPGuiFormatLabel {
    # The recipe Format value for a name the window shows
    param([string]$Label)
    foreach ($key in $script:FormatLabels.Keys) { if ($script:FormatLabels[$key] -eq $Label) { return $key } }
    return $Label
}

function Set-AUPGuiThemeBrushes {
    # Swaps our AUP.Brushes.* resources for the theme; DynamicResource users update at once
    param([bool]$Dark)
    $resources = $script:State.Window.Resources
    $palette = $script:ThemeBrushes[$(if ($Dark) { 'Dark' } else { 'Light' })]
    foreach ($key in $palette.Keys) {
        # [type]::new, not New-Object: a PSObject wrapper in the resource dictionary is not a Brush
        $brush = [Windows.Media.SolidColorBrush]::new([Windows.Media.ColorConverter]::ConvertFromString($palette[$key]))
        $brush.Freeze()
        $resources[$key] = $brush
    }
}

$script:FilterBoxHelp = "Shows only the apps whose name, id, publisher, status or pipeline step contains this text. " +
    "Not case-sensitive; it works together with the column filters (the funnel in each column header).`n`n" +
    "Type part of a name (fire for Firefox), a publisher, or a status such as update or to publish. * and ? work as wildcards.`n`n" +
    "Esc or the x empties it; Clear filters also removes the column filters. Ctrl+F jumps here."

function ConvertTo-AUPGuiFilterPattern {
    # The -like pattern for the filter box: the text anywhere, with [ and ] taken literally
    param([Parameter(Mandatory)][string]$Text)
    return '*' + ($Text -replace '([\[\]`])', '`$1') + '*'
}

function Get-AUPGuiShortcut {
    # The window command for a key press: Refresh (F5), Find (Ctrl+F), Cancel (Esc), or ''
    param([Parameter(Mandatory)][string]$Key, [string]$Modifiers = 'None')
    $mods = @($Modifiers -split ',\s*' | Where-Object { $_ -and $_ -ne 'None' })
    if ($Key -eq 'F5' -and -not $mods) { return 'Refresh' }
    if ($Key -eq 'F' -and $mods.Count -eq 1 -and $mods[0] -eq 'Control') { return 'Find' }
    if ($Key -eq 'Escape' -and -not $mods) { return 'Cancel' }
    return ''
}

function Invoke-AUPGuiShortcut {
    # F5 refreshes, Ctrl+F goes to the filter box, Esc empties the filter box or asks to cancel the run.
    # Returns $true when the key was used.
    param([Parameter(Mandatory)][string]$Command)
    $state = $script:State
    $c = $state.Controls
    switch ($Command) {
        'Refresh' { Update-AUPGuiCatalog; return $true }
        'Find' {
            $c.Tabs.SelectedIndex = 0
            [void]$c.FilterBox.Focus()
            $c.FilterBox.SelectAll()
            return $true
        }
        'Cancel' {
            if ($c.FilterBox.IsKeyboardFocusWithin -and $c.FilterBox.Text) { $c.FilterBox.Clear(); return $true }
            if ($state.Job) {
                if (Show-AUPGuiMessage -Title 'Cancel run' -Message "Cancel the running $($state.Job.Label)? Apps already done keep their results." -Ask) {
                    Stop-AUPGuiJob $state.Job
                    $c.StatusText.Text = 'Cancelling...'
                }
                return $true
            }
        }
    }
    return $false
}

#endregion

#region Drivers and BIOS tabs (UI-6)

# Friendly text for a driver model's check status
$script:DriverStatusText = @{
    UpdateAvailable = 'Update available'; UpToDate = 'Up to date'; NoPack = 'No pack found'; Failed = 'Check failed'; '' = 'Not checked'
}

function New-AUPGuiSectionList {
    # A detail-pane builder: Section starts a section (Title, Level), Add adds a row (Label,
    # Value, Kind, Level; empty values are left out), Result returns the sections that have rows.
    # Same shapes as Get-AUPAppDetailSections, so Update-AUPGuiDetailPanel shows them.
    $sections = New-Object System.Collections.Generic.List[object]
    $current = @{ Rows = $null }
    [pscustomobject]@{
        Section = {
            param($title, $level = '')
            $current.Rows = New-Object System.Collections.Generic.List[object]
            $sections.Add([pscustomobject]@{ Title = $title; Level = $level; Rows = $current.Rows })
        }.GetNewClosure()
        Add = {
            param($label, $value, $kind = 'Text', $level = '')
            if ($null -eq $value -or "$value" -eq '') { return }
            $current.Rows.Add([pscustomobject]@{ Label = $label; Value = [string]$value; Kind = $kind; Level = $level; Url = ''; Severity = ''; Kev = $false })
        }.GetNewClosure()
        Result = { @($sections | Where-Object { $_.Rows.Count }) }.GetNewClosure()
    }
}

function Format-AUPGuiModelName {
    # Make and model, without the make twice ("Dell Pro 14 PC14255", not "Dell Dell Pro 14 ...")
    param([Parameter(Mandatory)]$Model)
    if ([string]$Model.Model -like "$($Model.Make) *") { return [string]$Model.Model }
    "$($Model.Make) $($Model.Model)"
}

function Get-AUPGuiDriverStage {
    # The next step of a driver model and its level (Fail, Warn, Done or '') for the Next step column
    param([Parameter(Mandatory)]$Model)
    $status = [string]$Model.Status
    $downloaded = $Model.Download -and $Model.Latest -and $Model.Download.ReleaseId -eq $Model.Latest.ReleaseId
    if ($status -eq 'Failed') { return [pscustomobject]@{ Text = 'Check failed'; Level = 'Fail' } }
    if ($status -eq 'NoPack') { return [pscustomobject]@{ Text = 'No pack for this model'; Level = 'Warn' } }
    # A download or package error leaves the status at UpdateAvailable, with the error kept
    if ($Model.Error -and $status -eq 'UpdateAvailable') {
        $failed = if ($downloaded) { 'Package failed' } else { 'Download failed' }
        return [pscustomobject]@{ Text = $failed; Level = 'Fail' }
    }
    switch ($status) {
        'UpToDate'        { return [pscustomobject]@{ Text = 'Packaged'; Level = 'Done' } }
        'UpdateAvailable' { return [pscustomobject]@{ Text = $(if ($downloaded) { 'To package' } else { 'To download' }); Level = '' } }
    }
    [pscustomobject]@{ Text = 'To check'; Level = '' }
}

function ConvertTo-AUPGuiDriverRow {
    # One Drivers grid row for a model of drivers.json
    param([Parameter(Mandatory, ValueFromPipeline)]$Model)
    process {
        $status = [string]$Model.Status
        $stage = Get-AUPGuiDriverStage -Model $Model
        $release = if ($Model.Latest -and $Model.Latest.OsRelease) { $Model.Latest.OsRelease } else { $Model.OsRelease }
        [pscustomobject][ordered]@{
            Id         = $Model.Id
            Make       = $Model.Make
            Model      = $Model.Model
            Os         = ("$($Model.Os -replace '(\D)(\d)', '$1 $2') $release").Trim()
            Devices    = $(if ([int]$Model.Devices -gt 0) { [int]$Model.Devices } else { $null })
            Status     = $status
            StatusText = $(if ($script:DriverStatusText.ContainsKey($status)) { $script:DriverStatusText[$status] } else { $status })
            Latest     = $(if ($Model.Latest) { ("$($Model.Latest.ReleaseId) $($Model.Latest.Version)").Trim() } else { '' })
            Released   = $(if ($Model.Latest) { [string]$Model.Latest.Released } else { '' })
            SizeMB     = $(if ($Model.Latest -and $Model.Latest.Size) { [Math]::Round([double]$Model.Latest.Size / 1MB) } else { $null })
            Downloaded = $(if ($Model.Download) { [string]$Model.Download.ReleaseId } else { '' })
            Packaged   = $(if ($Model.Package) { "$($Model.Package.ReleaseId) ($($Model.Package.PackageId))" } else { '' })
            Stage      = $stage.Text
            StageLevel = $stage.Level
            Error      = [string]$Model.Error
        }
    }
}

function Format-AUPGuiDriverSummary {
    # The line above the Drivers grid: models, devices and what needs attention
    param([object[]]$Rows = @())
    $rows = @($Rows | Where-Object { $_ })
    if (-not $rows.Count) { return 'No models yet: Models > Import from ConfigMgr, or Add model.' }
    $devices = ($rows | Where-Object { $_.Devices } | Measure-Object -Property Devices -Sum).Sum
    $parts = @("$($rows.Count) model(s)" + $(if ($devices) { " on $devices device(s)" }))
    $counts = [ordered]@{
        'with an update'     = @($rows | Where-Object { $_.Status -eq 'UpdateAvailable' }).Count
        'without a pack'     = @($rows | Where-Object { $_.Status -eq 'NoPack' }).Count
        'with a failed step' = @($rows | Where-Object { $_.StageLevel -eq 'Fail' }).Count
        'not checked'        = @($rows | Where-Object { -not $_.Status }).Count
    }
    foreach ($key in $counts.Keys) { if ($counts[$key]) { $parts += "$($counts[$key]) $key" } }
    $parts -join "  $([char]0x00B7)  "
}

function Get-AUPDriverDetailSections {
    # The detail pane's content for one driver model (sections of rows, as for an app)
    param([Parameter(Mandatory)]$Model)
    $list = New-AUPGuiSectionList
    $section = $list.Section; $add = $list.Add
    $row = ConvertTo-AUPGuiDriverRow -Model $Model
    # A failed step first, named by the step; "no pack" is a note with the status instead
    if ($Model.Error -and $row.StageLevel -eq 'Fail') {
        & $section 'Last error' 'Fail'
        $step = switch ($row.Stage) { 'Download failed' { 'Download' } 'Package failed' { 'Package' } default { 'Check' } }
        & $add $step $Model.Error 'Text' 'Fail'
    }
    & $section 'Model'
    & $add 'Status' $row.StatusText 'Text' $(switch ($row.Status) { 'Failed' { 'Fail' } 'NoPack' { 'Warn' } 'UpToDate' { 'Done' } default { '' } })
    if ($Model.Error -and $row.StageLevel -ne 'Fail') { & $add 'Note' "$($Model.Error) Check the model name, or add its system ID (Models, Add model)." 'Text' 'Warn' }
    & $add 'Next step' $row.Stage 'Text' $row.StageLevel
    & $add 'Make' $Model.Make
    & $add 'Model' $Model.Model
    & $add 'System IDs' ((@($Model.SystemIds) | Where-Object { $_ }) -join ', ') 'Code'
    & $add 'OS' $row.Os
    & $add 'Architecture' $Model.Arch
    & $add 'Devices' $row.Devices
    & $add 'Added from' $Model.Source
    & $add 'Id' $Model.Id 'Code'
    if ($Model.Latest) {
        & $section 'Latest pack'
        & $add 'Release' $Model.Latest.ReleaseId 'Code'
        & $add 'Version' $Model.Latest.Version
        & $add 'Name' $Model.Latest.Name
        & $add 'Released' $Model.Latest.Released
        & $add 'OS release' $Model.Latest.OsRelease
        & $add 'Size' $(if ($row.SizeMB) { "$($row.SizeMB) MB" })
        & $add 'Download URL' $Model.Latest.Url 'Code'
    }
    if ($Model.Download) {
        & $section 'Download'
        & $add 'Release' $Model.Download.ReleaseId 'Code'
        & $add 'File' $Model.Download.File 'Path'
        & $add 'Downloaded' $Model.Download.At
    }
    if ($Model.Package) {
        & $section 'Package'
        & $add 'Name' $Model.Package.Name
        & $add 'Package ID' $Model.Package.PackageId 'Code'
        & $add 'Mode' $Model.Package.Mode
        & $add 'Release' $Model.Package.ReleaseId 'Code'
        & $add 'Drivers (INF)' $Model.Package.InfCount
        & $add 'Source' $Model.Package.Source 'Path'
        & $add 'Distributed' $(if ($Model.Package.Distributed) { 'Yes' } else { 'No' })
        & $add 'Packaged' $Model.Package.At
    }
    & $list.Result
}

# Friendly text for a BIOS profile's package status (Get-AUPBiosStatus)
$script:BiosStatusText = @{
    NotPackaged = @{ Text = 'Not packaged'; Level = '' }
    Changed     = @{ Text = 'Changed since packaged'; Level = 'Warn' }
    Packaged    = @{ Text = 'Packaged'; Level = 'Done' }
}

function Get-AUPGuiBiosState {
    # NotPackaged, Changed or Packaged, as Get-AUPBiosStatus says
    param([Parameter(Mandatory)]$BiosProfile)
    if (-not ($BiosProfile.Package -and $BiosProfile.Package.PackageId)) { return 'NotPackaged' }
    if ([int]$BiosProfile.Package.Version -lt [int]$BiosProfile.Version) { return 'Changed' }
    'Packaged'
}

function ConvertTo-AUPGuiBiosRow {
    # One BIOS grid row for a profile of bios.json
    param([Parameter(Mandatory, ValueFromPipeline)]$BiosProfile)
    process {
        $state = Get-AUPGuiBiosState -BiosProfile $BiosProfile
        [pscustomobject][ordered]@{
            Id           = $BiosProfile.Id
            Name         = $BiosProfile.Name
            Vendor       = $BiosProfile.Vendor
            Version      = "v$($BiosProfile.Version)"
            SettingCount = @($BiosProfile.Settings | Where-Object { $_ }).Count
            Password     = $(if ($BiosProfile.ChangePassword) { 'Sets password' } else { '' })
            Status       = $state
            Stage        = $script:BiosStatusText[$state].Text
            StageLevel   = $script:BiosStatusText[$state].Level
            Packaged     = $(if ($state -ne 'NotPackaged') { "v$($BiosProfile.Package.Version) ($($BiosProfile.Package.PackageId))" } else { '' })
            Changed      = [string]$BiosProfile.Changed
        }
    }
}

function Format-AUPGuiBiosSummary {
    # The line above the BIOS grid
    param([object[]]$Rows = @())
    $rows = @($Rows | Where-Object { $_ })
    if (-not $rows.Count) { return 'No profiles yet: Add profile... takes a profile JSON or a Get-BiosSettings.ps1 export.' }
    $parts = @("$($rows.Count) profile(s)")
    $vendors = @($rows | Group-Object Vendor | Sort-Object Name | ForEach-Object { "$($_.Count) $($_.Name)" })
    if ($vendors) { $parts[0] += " ($($vendors -join ', '))" }
    $toPackage = @($rows | Where-Object { $_.Status -ne 'Packaged' }).Count
    if ($toPackage) { $parts += "$toPackage to package" }
    $password = @($rows | Where-Object { $_.Password }).Count
    if ($password) { $parts += "$password set(s) the BIOS password" }
    $parts -join "  $([char]0x00B7)  "
}

function Get-AUPBiosDetailSections {
    # The detail pane's content for one BIOS profile. -SecretNames: the keys stored for this
    # user (to say whether the BIOS passwords are there); -Collection: BiosPasswordCollection.
    param([Parameter(Mandatory)]$BiosProfile, [string[]]$SecretNames = @(), [string]$Collection = '')
    $list = New-AUPGuiSectionList
    $section = $list.Section; $add = $list.Add
    $row = ConvertTo-AUPGuiBiosRow -BiosProfile $BiosProfile

    & $section 'Profile'
    & $add 'Status' $row.Stage 'Text' $row.StageLevel
    & $add 'Name' $BiosProfile.Name
    & $add 'Vendor' $BiosProfile.Vendor
    & $add 'Description' $BiosProfile.Description
    & $add 'Version' $row.Version
    & $add 'Changed' $BiosProfile.Changed
    & $add 'Password' $(if ($BiosProfile.ChangePassword) { 'Sets or changes the BIOS password (AUPBiosNewPassword)' } else { 'Leaves the BIOS password as it is' })
    & $add 'Id' $BiosProfile.Id 'Code'

    if ($BiosProfile.Package -and $BiosProfile.Package.PackageId) {
        & $section 'Package'
        & $add 'Name' $BiosProfile.Package.Name
        & $add 'Package ID' $BiosProfile.Package.PackageId 'Code'
        & $add 'Version' "v$($BiosProfile.Package.Version)" 'Text' $(if ($row.Status -eq 'Changed') { 'Warn' } else { '' })
        & $add 'cctk.exe' $BiosProfile.Package.CctkVersion
        & $add 'Source' $BiosProfile.Package.Source 'Path'
        & $add 'Distributed' $(if ($BiosProfile.Package.Distributed) { 'Yes' } else { 'No' })
        & $add 'Packaged' $BiosProfile.Package.At
    }

    $settings = @($BiosProfile.Settings | Where-Object { $_ })
    & $section "Settings ($($settings.Count))"
    foreach ($setting in $settings) { & $add $setting.Name $setting.Value 'Code' }

    # Whether a task sequence can get the passwords: this user's keys, and the collection
    & $section 'Password variables'
    & $add 'Collection' $(if ($Collection) { $Collection } else { 'Not set: Settings, BIOS hub section' }) 'Text' $(if (-not $Collection) { 'Warn' } else { '' })
    $stored = { param($name) if ($SecretNames -contains $name) { 'Stored (Settings, Your keys)' } else { 'Not stored (Settings, Your keys)' } }
    & $add 'Current password' (& $stored 'BIOS_PASSWORD') 'Text' $(if ($SecretNames -notcontains 'BIOS_PASSWORD') { 'Warn' } else { '' })
    if ($BiosProfile.ChangePassword) { & $add 'New password' (& $stored 'BIOS_NEW_PASSWORD') 'Text' $(if ($SecretNames -notcontains 'BIOS_NEW_PASSWORD') { 'Warn' } else { '' }) }
    & $list.Result
}

function Get-AUPGuiHubSelectedIds {
    # The ids selected in the Drivers or BIOS grid
    param([Parameter(Mandatory)][ValidateSet('Drivers', 'Bios')][string]$Hub)
    $grid = if ($Hub -eq 'Drivers') { $script:State.Controls.DriverGrid } else { $script:State.Controls.BiosGrid }
    @($grid.SelectedItems | ForEach-Object { $_.Id })
}

function Select-AUPGuiGridIds {
    # Shows -Rows in a grid and selects the rows whose Id is in -Ids again
    param([Parameter(Mandatory)]$Grid, [object[]]$Rows = @(), [string[]]$Ids = @())
    $Grid.ItemsSource = @($Rows)
    foreach ($item in @($Grid.Items)) { if ($Ids -contains $item.Id) { [void]$Grid.SelectedItems.Add($item) } }
}

function Update-AUPGuiHubs {
    # Reloads drivers.json and bios.json and refreshes both tabs
    $state = $script:State
    $c = $state.Controls
    $driverIds = @(Get-AUPGuiHubSelectedIds -Hub Drivers)
    $biosIds = @(Get-AUPGuiHubSelectedIds -Hub Bios)
    $state.DriverStore = Get-AUPDriverStore -DataPath $state.DataPath
    $state.BiosStore = Get-AUPBiosStore -DataPath $state.DataPath
    $state.DriverRows = @($state.DriverStore.Models | ConvertTo-AUPGuiDriverRow)
    $state.BiosRows = @($state.BiosStore.Profiles | ConvertTo-AUPGuiBiosRow)
    Select-AUPGuiGridIds -Grid $c.DriverGrid -Rows $state.DriverRows -Ids $driverIds
    Select-AUPGuiGridIds -Grid $c.BiosGrid -Rows $state.BiosRows -Ids $biosIds
    $c.DriverSummary.Text = Format-AUPGuiDriverSummary -Rows $state.DriverRows
    $c.BiosSummary.Text = Format-AUPGuiBiosSummary -Rows $state.BiosRows
    $os = ("$($state.Settings.DriverOs -replace '(\D)(\d)', '$1 $2') $($state.Settings.DriverOsRelease)").Trim()
    $c.DriverOsText.Text = "Packs for $(if ($os) { $os } else { 'Windows 11' }), $($state.Settings.DriverPackageMode) mode"
    $c.BiosCollectionText.Text = if ($state.Settings.BiosPasswordCollection) { "Password collection: $($state.Settings.BiosPasswordCollection)" } else { 'Password collection: not set (Settings, BIOS hub)' }
    Show-AUPGuiDriverDetail
    Show-AUPGuiBiosDetail
}

function Show-AUPGuiDriverDetail {
    # Fills the Drivers detail pane from the first selected model
    $state = $script:State
    $c = $state.Controls
    $ids = @(Get-AUPGuiHubSelectedIds -Hub Drivers)
    $model = if ($ids.Count -and $state.DriverStore) { $state.DriverStore.Models | Where-Object { $_.Id -eq $ids[0] } | Select-Object -First 1 }
    if (-not $model) {
        $c.DriverDetailTitle.Text = if (@($state.DriverRows).Count) { 'Select a model' } else { 'No models yet' }
        $c.DriverDetailSubtitle.Text = if (@($state.DriverRows).Count) { '' } else { 'Models > Import from ConfigMgr adds the Dell, HP and Lenovo models in hardware inventory; Add model adds one by hand. Then Check finds each one''s current driver pack.' }
        $c.DriverDetailPanel.Children.Clear()
        return
    }
    $row = $state.DriverRows | Where-Object { $_.Id -eq $model.Id } | Select-Object -First 1
    $c.DriverDetailTitle.Text = (Format-AUPGuiModelName -Model $model) + $(if ($ids.Count -gt 1) { "  (+$($ids.Count - 1) more selected)" })
    # The next step only where it adds to the status ("No pack found" says it all)
    $next = if ($row.Status -in 'UpdateAvailable', 'UpToDate') { $row.Stage }
    $c.DriverDetailSubtitle.Text = (@($row.Os, $row.StatusText, $next) | Where-Object { $_ }) -join "  $([char]0x00B7)  "
    Update-AUPGuiDetailPanel -Panel $c.DriverDetailPanel -Sections @(Get-AUPDriverDetailSections -Model $model)
}

function Show-AUPGuiBiosDetail {
    # Fills the BIOS detail pane from the first selected profile
    $state = $script:State
    $c = $state.Controls
    $ids = @(Get-AUPGuiHubSelectedIds -Hub Bios)
    $biosProfile = if ($ids.Count -and $state.BiosStore) { $state.BiosStore.Profiles | Where-Object { $_.Id -eq $ids[0] } | Select-Object -First 1 }
    if (-not $biosProfile) {
        $c.BiosDetailTitle.Text = if (@($state.BiosRows).Count) { 'Select a profile' } else { 'No profiles yet' }
        $c.BiosDetailSubtitle.Text = if (@($state.BiosRows).Count) { '' } else { 'Add profile... takes a profile JSON (Name, Vendor, Settings) or a Get-BiosSettings.ps1 export of a reference device. Examples are in Modules\AUP.Bios\Examples.' }
        $c.BiosDetailPanel.Children.Clear()
        return
    }
    $row = $state.BiosRows | Where-Object { $_.Id -eq $biosProfile.Id } | Select-Object -First 1
    # Profiles of different vendors may share a name, so the title has both
    $c.BiosDetailTitle.Text = "$($biosProfile.Name) ($($biosProfile.Vendor))" + $(if ($ids.Count -gt 1) { "  (+$($ids.Count - 1) more selected)" })
    $c.BiosDetailSubtitle.Text = (@($row.Version, $row.Stage, $row.Password) | Where-Object { $_ }) -join "  $([char]0x00B7)  "
    $secretNames = @(try { Get-AUPSecretNames | Where-Object Stored | ForEach-Object { $_.Name } } catch { })
    Update-AUPGuiDetailPanel -Panel $c.BiosDetailPanel -Sections @(Get-AUPBiosDetailSections -BiosProfile $biosProfile -SecretNames $secretNames -Collection ([string]$state.Settings.BiosPasswordCollection))
}

function Read-AUPGuiDriverModel {
    # Asks for a model to add: make and model in one line, then an optional system ID.
    # Returns the Invoke-AUPDriverHub.ps1 parameters, or $null when cancelled.
    # Make and model are asked apart: some model names start with the make ("Dell Pro 14 PC14255")
    $makeText = Read-AUPGuiInput -Title 'Add model' -Message 'Make: Dell, HP or Lenovo'
    if (-not $makeText) { return $null }
    $make = ConvertTo-AUPGuiMake -Text $makeText
    $model = Read-AUPGuiInput -Title 'Add model' -Message "$make model, exactly as in ConfigMgr hardware inventory (Win32_ComputerSystem.Model; for Lenovo the product name), e.g.`n  Latitude 5440, Dell Pro 14 PC14255`n  HP EliteBook 840 G10`n  ThinkPad T14 Gen 4"
    if (-not $model -or -not $model.Trim()) { return $null }
    $systemId = Read-AUPGuiInput -Title 'Add model' -Message "System ID of $make $($model.Trim()) (optional; finds the pack more reliably than the name):`n  Dell: system ID, e.g. 0C04`n  HP: board ID, e.g. 8B41`n  Lenovo: machine type, e.g. 21HD"
    $result = @{ Make = $make; Model = $model.Trim() }
    if ($systemId) { $result['SystemId'] = [string[]]@($systemId -split '[,;\s]+' | Where-Object { $_ }) }
    $result
}

function ConvertTo-AUPGuiMake {
    # "dell" -> Dell, "Hewlett-Packard" -> HP, "LENOVO" -> Lenovo; throws for another make
    param([Parameter(Mandatory)][string]$Text)
    switch -Regex ($Text.Trim()) {
        '^(?i)dell( inc\.?)?$' { return 'Dell' }
        '^(?i)(hp|hewlett[- ]packard)$' { return 'HP' }
        '^(?i)lenovo$' { return 'Lenovo' }
    }
    throw "The drivers hub knows Dell, HP and Lenovo, not '$($Text.Trim())'."
}

function Read-AUPGuiBiosProfileFile {
    # Asks for a profile file and what the hub needs with it. A Get-BiosSettings.ps1 export has
    # no Name: then a name, which settings to keep and whether it sets the password are asked.
    # Returns the Invoke-AUPBiosHub.ps1 parameters, or $null when cancelled.
    $state = $script:State
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Filter = 'BIOS profile or settings export (*.json)|*.json|All files (*.*)|*.*'
    $dialog.Title = 'Add a BIOS profile'
    $examples = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\AUP.Bios\Examples'))
    if (Test-Path -LiteralPath $examples) { $dialog.InitialDirectory = $examples }
    if (-not $dialog.ShowDialog($state.Window)) { return $null }
    $data = [IO.File]::ReadAllText($dialog.FileName) | ConvertFrom-Json
    if ($data.Vendor -notin 'Dell', 'HP', 'Lenovo') { throw "$($dialog.FileName) has no Vendor of Dell, HP or Lenovo." }
    $result = @{ ProfilePath = $dialog.FileName }
    if (-not $data.Name) {
        $count = @($data.Settings).Count
        $name = Read-AUPGuiInput -Title 'Add a BIOS profile' -Message "This is a settings export of a $($data.Vendor) $($data.Model) with $count setting(s). Name of the profile:"
        if (-not $name) { return $null }
        $result['Name'] = $name
        $include = Read-AUPGuiInput -Title 'Add a BIOS profile' -Message "Which settings to keep (names, wildcards allowed, separated by commas; * keeps all $count):" -Default '*'
        if (-not $include) { return $null }
        $result['Include'] = [string[]]@($include -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if (Show-AUPGuiMessage -Title 'Add a BIOS profile' -Message 'Should this profile also set or change the BIOS password (with the new password from Your keys)?' -Ask) { $result['ChangePassword'] = $true }
    }
    $result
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
    $state.Rows = @(Get-AUPCatalogStatus -Catalog $state.Catalog -ReviewEveryDays $state.Settings.ReviewEveryDays | ConvertTo-AUPGuiRow)
    $state.Role = Get-AUPUserRole -Settings $state.Settings
    $state.Controls.RoleText.Text = "$($state.Role.User): $($state.Role.Role)" + $(if (-not $state.Role.Configured) { ' (no role groups set)' } elseif ($state.Role.Group) { " via $($state.Role.Group)" })
    if (-not $state.Job) { Set-AUPGuiBusy -Busy $false }
    Update-AUPGuiGrid -SelectIds $selected

    $entries = @(Get-AUPAuditLog -DataPath $state.DataPath -Last 1000)
    [array]::Reverse($entries)
    $state.Controls.AuditGrid.ItemsSource = $entries
    Update-AUPGuiTitle
    Update-AUPGuiHubs
}

function Update-AUPGuiTitle {
    $state = $script:State
    $ignoredCount = @($state.Rows | Where-Object { $_.Ignored }).Count
    $shown = if (Test-AUPGuiFiltered) { ", $(@($state.VisibleRows).Count) shown by the filters" } else { '' }
    $state.Window.Title = "AppUpdatePipeline - $($state.Catalog.Apps.Count) app(s)$(if ($ignoredCount) { ", $ignoredCount excluded" })$shown - $($state.DataPath)"
}

#region Grid rows, presets and summary (UI-2)

# Friendly text for the catalog's check status
$script:StatusText = @{
    UpdateAvailable = 'Update available'; UpToDate = 'Up to date'; Unknown = 'Unknown version'
    NoSourceFound = 'No source found'; SourceBroken = 'Source broken'; '' = 'Not checked'
}

# The pipeline steps of an update, in order, with the Stage text when a step is still to do
$script:PipelineSteps = @(
    @{ Name = 'Download'; Todo = 'To download' }
    @{ Name = 'Scan';     Todo = 'To scan' }
    @{ Name = 'Approve';  Todo = 'To analyze' }
    @{ Name = 'Package';  Todo = 'To package' }
    @{ Name = 'Publish';  Todo = 'To publish' }
    @{ Name = 'Test';     Todo = 'To test' }
    @{ Name = 'Promote';  Todo = 'To promote' }
)

function Get-AUPGuiPipelineSteps {
    # The state of each pipeline step for the row's latest version: Done, Warn, Fail, Run or Todo.
    # A step's result only counts when it is for the latest version (a scan of the downloaded
    # latest installer, a test of the published latest version), so old results never look done.
    param([Parameter(Mandatory)]$Row)

    $latest = [string]$Row.Latest
    $downloaded = $latest -and [string]$Row.Downloaded -eq $latest
    $packaged = $latest -and [string]$Row.Packaged -eq $latest
    $published = $latest -and [string]$Row.Published -eq $latest

    $states = [ordered]@{}
    $states.Download = if ($downloaded) { 'Done' } else { 'Todo' }
    $states.Scan = if (-not $downloaded) { 'Todo' } else {
        switch ([string]$Row.Scan) { 'Pass' { 'Done' } 'Review' { 'Warn' } 'Blocked' { 'Fail' } default { 'Todo' } }
    }
    $states.Approve = if (-not $downloaded) { 'Todo' } else {
        switch ([string]$Row.Approval) { 'Approved' { 'Done' } 'Not needed' { 'Done' } 'Needed' { 'Warn' } default { 'Todo' } }
    }
    $states.Package = if ($packaged) { 'Done' } else { 'Todo' }
    $states.Publish = if ($published) { 'Done' } else { 'Todo' }
    $test = [string]$Row.Test
    $states.Test = if ($published -and $test -eq 'Passed') { 'Done' }
        elseif ($published -and $test -eq 'Failed') { 'Fail' }
        elseif ($published -and $test -like 'Running*') { 'Run' }
        elseif ($published -and $test -eq 'Inconclusive') { 'Warn' }
        elseif ($packaged -and [string]$Row.Lab -eq 'Failed') { 'Fail' }
        else { 'Todo' }
    $states.Promote = if ($latest -and [string]$Row.Promoted -eq $latest) { 'Done' } else { 'Todo' }

    foreach ($step in $script:PipelineSteps) {
        $state = $states[$step.Name]
        $word = @{ Done = 'done'; Warn = 'needs a look'; Fail = 'failed'; Run = 'running'; Todo = 'not done' }[$state]
        [pscustomobject]@{ Name = $step.Name; State = $state; Tip = "$($step.Name): $word" }
    }
}

function Get-AUPGuiStage {
    # One line for the Pipeline column: the first step that is not done, as a problem
    # ("Scan blocked") or as what comes next ("To package"); "Promoted" when every step is done.
    # Level: Fail, Warn, Run, Todo or Done. Blank for apps without an update.
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)]$Steps)

    if ($Row.Status -ne 'UpdateAvailable') { return [pscustomobject]@{ Text = ''; Level = '' } }
    foreach ($step in $Steps) {
        if ($step.State -eq 'Done') { continue }
        $text = switch ("$($step.Name)/$($step.State)") {
            'Scan/Fail'    { 'Scan blocked' }
            'Scan/Warn'    { 'Scan: review' }
            'Approve/Warn' { 'Needs approval' }
            'Test/Fail'    { if ([string]$Row.Test -eq 'Failed') { 'Test failed' } else { 'Lab test failed' } }
            'Test/Warn'    { 'Test inconclusive' }
            'Test/Run'     { 'Testing' }
            default        { ($script:PipelineSteps | Where-Object { $_.Name -eq $step.Name }).Todo }
        }
        return [pscustomobject]@{ Text = $text; Level = $step.State }
    }
    return [pscustomobject]@{ Text = 'Promoted'; Level = 'Done' }
}

function ConvertTo-AUPGuiRow {
    # Adds the grid's display fields to a Get-AUPCatalogStatus row: StatusText, Exploited
    # (Yes/No/blank when CVEs were not checked), OverdueText, Steps, Stage, StageLevel and
    # Attention (Yes when a step failed or needs a look). The row itself is returned.
    param([Parameter(Mandatory, ValueFromPipeline)]$Row)
    process {
        $status = [string]$Row.Status
        $text = if ($script:StatusText.ContainsKey($status)) { $script:StatusText[$status] } else { $status }
        $steps = @(Get-AUPGuiPipelineSteps -Row $Row)
        $stage = Get-AUPGuiStage -Row $Row -Steps $steps
        $exploited = if ($null -eq $Row.KEV) { '' } elseif ($Row.KEV) { 'Yes' } else { 'No' }
        $fields = [ordered]@{
            StatusText  = $text
            Exploited   = $exploited
            OverdueText = if ($Row.Overdue) { 'Yes' } else { 'No' }
            Steps       = $steps
            Stage       = $stage.Text
            StageLevel  = $stage.Level
            Attention   = if ($stage.Level -in 'Fail', 'Warn') { 'Yes' } else { 'No' }
        }
        foreach ($name in $fields.Keys) { $Row | Add-Member -NotePropertyName $name -NotePropertyValue $fields[$name] -Force }
        $Row
    }
}

# Column sets. Columns are named by their XAML header; Exclude and App are always shown.
$script:ColumnPresets = [ordered]@{
    Overview = @('Deployed', 'Latest', 'Status', 'KEV', 'Max CVSS', 'Pipeline', 'Days', 'Overdue')
    Security = @('Deployed', 'Latest', 'Status', 'CVEs', 'Max CVSS', 'KEV', 'Fixed', 'Days', 'Overdue')
    Pipeline = @('Latest', 'Status', 'Pipeline', 'Downloaded', 'Scan', 'Installer', 'Approval', 'Packaged', 'Format', 'Published', 'Lab', 'Test', 'Promoted')
    All      = @('*')
}
$script:FixedColumns = @('Exclude', 'App')

function Get-AUPGuiPresetColumns {
    # The headers a preset shows, out of -All (the grid's column headers, in order)
    param([Parameter(Mandatory)][string]$Preset, [Parameter(Mandatory)][string[]]$All)
    if (-not $script:ColumnPresets.Contains($Preset)) { throw "Unknown column preset '$Preset'." }
    $wanted = $script:ColumnPresets[$Preset]
    @($All | Where-Object { $_ -in $script:FixedColumns -or $wanted -contains '*' -or $wanted -contains $_ })
}

# Summary chips: the filter each one sets (property and allowed values)
$script:Chips = [ordered]@{
    ChipUpdates = @{ Property = 'StatusText'; Values = @('Update available'); Label = 'Updates available' }
    ChipKev     = @{ Property = 'Exploited';  Values = @('Yes'); Label = 'Known exploited' }
    ChipOverdue = @{ Property = 'OverdueText'; Values = @('Yes'); Label = 'Overdue' }
    ChipAction  = @{ Property = 'Attention';  Values = @('Yes'); Label = 'Needs action' }
    ChipSource  = @{ Property = 'StatusText'; Values = @('Source broken', 'No source found', 'Unknown version'); Label = 'Source problems' }
}

function Get-AUPGuiSummary {
    # Counts for the summary chips, over the rows that are not excluded
    param([object[]]$Rows)
    $active = @($Rows | Where-Object { -not $_.Ignored })
    $counts = [ordered]@{ Apps = $active.Count }
    foreach ($name in $script:Chips.Keys) {
        $chip = $script:Chips[$name]
        $counts[$name] = @($active | Where-Object { $chip.Values -contains [string]$_.($chip.Property) }).Count
    }
    [pscustomobject]$counts
}

function Test-AUPGuiChipActive {
    # $true when the column filters hold exactly the chip's filter
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][hashtable]$Filters)
    $chip = $script:Chips[$Name]
    $filter = $Filters[$chip.Property]
    if (-not $filter -or $null -eq $filter.Values -or $null -ne $filter.Min -or $null -ne $filter.Max) { return $false }
    if ($filter.Values.Count -ne $chip.Values.Count) { return $false }
    foreach ($value in $chip.Values) { if (-not $filter.Values.Contains($value)) { return $false } }
    return $true
}

function Set-AUPGuiChipFilter {
    # Turns a chip's filter on (replacing any filter on the same column) or off
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][bool]$On, [Parameter(Mandatory)][hashtable]$Filters)
    $chip = $script:Chips[$Name]
    if ($On) {
        $set = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($value in $chip.Values) { [void]$set.Add($value) }
        $Filters[$chip.Property] = @{ Values = $set; Min = $null; Max = $null }
    }
    else { [void]$Filters.Remove($chip.Property) }
}

function Update-AUPGuiSummary {
    # Fills the chips' counts, marks the active ones, and shows how many rows the filters leave
    $state = $script:State
    $c = $state.Controls
    $summary = Get-AUPGuiSummary -Rows $state.Rows
    $c.SummaryApps.Text = "$($summary.Apps) app(s)"
    foreach ($name in $script:Chips.Keys) {
        $count = $summary.$name
        $active = Test-AUPGuiChipActive -Name $name -Filters $state.ColumnFilters
        $c[$name].Content = if ($active) { "$([char]0x2713) $($script:Chips[$name].Label)  $count" } else { "$($script:Chips[$name].Label)  $count" }
        $c[$name].IsChecked = $active
        # A chip with nothing to show is hidden, unless its filter is on (so it can be turned off)
        $c[$name].Visibility = if ($count -gt 0 -or $active) { 'Visible' } else { 'Collapsed' }
    }
    $c.SummaryFiltered.Text = if (Test-AUPGuiFiltered) { "Showing $(@($state.VisibleRows).Count) of $(@(Select-AUPGuiRows -Unfiltered).Count)" } else { '' }
}

function Invoke-AUPGuiChip {
    # A chip click: toggles its filter and refreshes the grid
    param([Parameter(Mandatory)][string]$Name)
    $state = $script:State
    $on = -not (Test-AUPGuiChipActive -Name $Name -Filters $state.ColumnFilters)
    Set-AUPGuiChipFilter -Name $Name -On $on -Filters $state.ColumnFilters
    Update-AUPGuiGrid -SelectIds @(Get-AUPGuiSelectedIds)
}

function Get-AUPGuiColumnHeader {
    # A grid column's name: its XAML header (kept in Tag once the filter button replaces it)
    param([Parameter(Mandatory)]$Column)
    if ($Column.Header -is [string]) { return $Column.Header }
    return [string]$Column.Header.Tag
}

function Set-AUPGuiColumnPreset {
    # Shows the columns of a preset (or, for Custom, leaves them) and remembers it for the user
    param([Parameter(Mandatory)][string]$Preset, [switch]$NoSave)
    $state = $script:State
    $c = $state.Controls
    if ($Preset -ne 'Custom') {
        $all = @($c.AppGrid.Columns | ForEach-Object { Get-AUPGuiColumnHeader $_ })
        $shown = Get-AUPGuiPresetColumns -Preset $Preset -All $all
        foreach ($column in $c.AppGrid.Columns) {
            $column.Visibility = if ((Get-AUPGuiColumnHeader $column) -in $shown) { 'Visible' } else { 'Collapsed' }
        }
        if (-not $NoSave) {
            try { Set-AUPUserPreference -Name 'GridPreset' -Value $Preset } catch { }
        }
    }
    $state.Preset = $Preset
    $state.SettingPreset = $true
    try { $c.ColumnPreset.SelectedItem = $Preset } finally { $state.SettingPreset = $false }
    Update-AUPGuiColumnMenu
}

function Update-AUPGuiColumnMenu {
    # Ticks the Columns menu items of the visible columns
    $c = $script:State.Controls
    foreach ($item in $c.DdColumns.Items) {
        $column = $item.Tag
        $item.IsChecked = $column.Visibility -eq 'Visible'
    }
}

function Initialize-AUPGuiColumnChooser {
    # The Columns menu: one tickable item per column (not Exclude and App, which always show)
    $state = $script:State
    $c = $state.Controls
    foreach ($preset in @($script:ColumnPresets.Keys) + 'Custom') { [void]$c.ColumnPreset.Items.Add($preset) }
    foreach ($column in $c.AppGrid.Columns) {
        $header = Get-AUPGuiColumnHeader $column
        if ($header -in $script:FixedColumns) { continue }
        $item = New-Object Windows.Controls.MenuItem
        $item.Header = $header
        $item.IsCheckable = $true
        $item.StaysOpenOnClick = $true
        $item.Tag = $column
        $item.Add_Click({
            param($sender)
            Invoke-AUPGuiSafely {
                $sender.Tag.Visibility = if ($sender.IsChecked) { 'Visible' } else { 'Collapsed' }
                Set-AUPGuiColumnPreset -Preset 'Custom'
            }
        })
        [void]$c.DdColumns.Items.Add($item)
    }
    $c.ColumnPreset.Add_SelectionChanged({
        $state = $script:State
        if ($state.SettingPreset -or -not $state.Controls.ColumnPreset.SelectedItem) { return }
        Invoke-AUPGuiSafely { Set-AUPGuiColumnPreset -Preset ([string]$script:State.Controls.ColumnPreset.SelectedItem) }
    })
    foreach ($name in $script:Chips.Keys) {
        $c[$name].Tag = $name
        $c[$name].Add_Click({ param($sender) Invoke-AUPGuiSafely { Invoke-AUPGuiChip -Name $sender.Tag } })
    }
    $saved = (Get-ItemProperty -Path 'HKCU:\Software\AppUpdatePipeline' -Name GridPreset -ErrorAction SilentlyContinue).GridPreset
    $preset = if ($saved -and $script:ColumnPresets.Contains([string]$saved)) { [string]$saved } else { 'Overview' }
    Set-AUPGuiColumnPreset -Preset $preset -NoSave
}

#endregion

#region Column filters (Excel-style)

# Columns with numbers get "at least / at most" boxes besides the value list
$script:NumericColumns = @('CVEs', 'MaxCvss', 'Fixed', 'DaysPending')

function ConvertTo-AUPGuiCellText {
    # The text a filter compares for one cell: '' for blanks, True/False for booleans
    param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [bool]) { if ($Value) { return 'True' } else { return 'False' } }
    return [string]$Value
}

function Test-AUPGuiRowFilter {
    # $true when -Row passes every column filter except the one on -Except (for building that
    # column's value list, as Excel does). A filter has Values (allowed texts, or $null for all)
    # and Min / Max (numbers, or $null).
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][hashtable]$Filters, [string]$Except)
    foreach ($property in $Filters.Keys) {
        if ($property -eq $Except) { continue }
        $filter = $Filters[$property]
        $text = ConvertTo-AUPGuiCellText $Row.$property
        if ($null -ne $filter.Values -and -not $filter.Values.Contains($text)) { return $false }
        if ($null -ne $filter.Min -or $null -ne $filter.Max) {
            $number = 0.0
            if (-not [double]::TryParse($text, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number)) { return $false }
            if ($null -ne $filter.Min -and $number -lt $filter.Min) { return $false }
            if ($null -ne $filter.Max -and $number -gt $filter.Max) { return $false }
        }
    }
    return $true
}

function Select-AUPGuiRows {
    # The rows the grid shows: Show ignored, the filter box, then the column filters.
    # -Unfiltered: only Show ignored (the rows the filters choose from).
    param([string]$Except, [switch]$Unfiltered)
    $state = $script:State
    $rows = $state.Rows
    # Ignored apps are hidden unless "Show ignored" is ticked
    if (-not $state.Controls.ChkShowIgnored.IsChecked) { $rows = @($rows | Where-Object { -not $_.Ignored }) }
    if ($Unfiltered) { return $rows }
    $filter = $state.Controls.FilterBox.Text
    if ($filter) {
        $pattern = ConvertTo-AUPGuiFilterPattern $filter
        $rows = @($rows | Where-Object { $_.Id -like $pattern -or $_.AppName -like $pattern -or $_.StatusText -like $pattern -or $_.Publisher -like $pattern -or $_.Stage -like $pattern })
    }
    if ($state.ColumnFilters.Count) {
        $filters = $state.ColumnFilters
        $rows = @($rows | Where-Object { Test-AUPGuiRowFilter -Row $_ -Filters $filters -Except $Except })
    }
    $rows
}

function Test-AUPGuiFiltered {
    # $true when the filter box or a column filter limits the grid
    $state = $script:State
    return [bool]($state.ColumnFilters.Count -or $state.Controls.FilterBox.Text)
}

function Initialize-AUPGuiColumnFilters {
    # Gives every grid column a filter button in its header
    $state = $script:State
    $state.FilterButtons = @{}
    foreach ($column in $state.Controls.AppGrid.Columns) {
        $property = if ($column -is [Windows.Controls.DataGridBoundColumn]) { $column.Binding.Path.Path } else { $column.SortMemberPath }
        # The Exclude column needs no filter: excluded apps are hidden anyway ("Show excluded")
        if (-not $property -or $property -eq 'Ignored') { continue }
        $title = [string]$column.Header
        $panel = New-Object Windows.Controls.StackPanel
        $panel.Orientation = 'Horizontal'
        $panel.Tag = $title   # the column's name for presets (Get-AUPGuiColumnHeader)
        $label = New-Object Windows.Controls.TextBlock
        $label.Text = $title.ToUpper()
        $label.VerticalAlignment = 'Center'
        $button = [Windows.Markup.XamlReader]::Parse('<Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Margin="4,0,0,0" Cursor="Hand" Focusable="False" ToolTip="Filter this column"><Button.Template><ControlTemplate TargetType="Button"><Border Background="Transparent" Padding="3,1"><ContentPresenter /></Border></ControlTemplate></Button.Template></Button>')
        $glyph = New-Object Windows.Controls.TextBlock
        $glyph.FontFamily = 'Segoe MDL2 Assets'
        $glyph.Text = [string][char]0xE71C   # the filter (funnel) icon
        $glyph.FontSize = 11
        $glyph.Opacity = 0.45
        $button.Content = $glyph
        $button.Tag = @{ Property = $property; Title = $title }
        [Windows.Automation.AutomationProperties]::SetName($button, "Filter the $title column")
        $button.Add_Click({ param($sender, $eventArgs) $eventArgs.Handled = $true; Invoke-AUPGuiSafely { Show-AUPGuiColumnFilter -Button $sender } })
        [void]$panel.Children.Add($label)
        [void]$panel.Children.Add($button)
        $column.Header = $panel
        $state.FilterButtons[$property] = $glyph
    }
}

function Update-AUPGuiFilterGlyphs {
    # A filtered column shows its filter icon solid and in the accent colour
    $state = $script:State
    foreach ($property in $state.FilterButtons.Keys) {
        $glyph = $state.FilterButtons[$property]
        if ($state.ColumnFilters.ContainsKey($property)) {
            $glyph.Opacity = 1
            $glyph.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'MahApps.Brushes.Accent')
        }
        else {
            $glyph.Opacity = 0.45
            $glyph.ClearValue([Windows.Controls.TextBlock]::ForegroundProperty)
        }
    }
}

function Show-AUPGuiColumnFilter {
    # Opens the filter popup under a column header: the column's values (of the rows the other
    # filters leave) with checkboxes, a search box, and at least / at most for numbers
    param([Parameter(Mandatory)]$Button)
    $state = $script:State
    $c = $state.Controls
    $property = $Button.Tag.Property
    $current = $state.ColumnFilters[$property]

    $counts = @{}
    foreach ($row in @(Select-AUPGuiRows -Except $property)) {
        $text = ConvertTo-AUPGuiCellText $row.$property
        $counts[$text] = 1 + [int]$counts[$text]
    }
    # Values the current filter allows but no row has any more stay listed, so OK keeps them
    if ($current -and $current.Values) { foreach ($value in $current.Values) { if (-not $counts.ContainsKey($value)) { $counts[$value] = 0 } } }
    $numeric = $property -in $script:NumericColumns
    $sorted = if ($numeric) {
        $counts.Keys | Sort-Object { $n = 0.0; if ([double]::TryParse($_, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { $n } else { [double]::MinValue } }
    } else { $counts.Keys | Sort-Object }
    $items = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
    foreach ($value in $sorted) {
        $item = New-Object AUPFilterItem
        $item.Value = $value
        $item.Display = "$(if ($value -eq '') { '(Blanks)' } else { $value })  ($($counts[$value]))"
        $item.IsChecked = (-not $current -or $null -eq $current.Values -or $current.Values.Contains($value))
        $items.Add($item)
    }

    $state.FilterEdit = @{ Property = $property; Items = $items }
    $c.FilterTitle.Text = "Filter: $($Button.Tag.Title)"
    $c.FilterRange.Visibility = if ($numeric) { 'Visible' } else { 'Collapsed' }
    $c.FilterMin.Text = if ($current -and $null -ne $current.Min) { [string]$current.Min } else { '' }
    $c.FilterMax.Text = if ($current -and $null -ne $current.Max) { [string]$current.Max } else { '' }
    $c.FilterSearch.Text = ''
    $c.FilterList.ItemsSource = $items
    [Windows.Data.CollectionViewSource]::GetDefaultView($items).Filter = $null
    $c.FilterAll.IsChecked = -not @($items | Where-Object { -not $_.IsChecked }).Count
    $c.FilterPopup.PlacementTarget = $Button
    $c.FilterPopup.IsOpen = $true
    [void]$c.FilterSearch.Focus()
}

function Set-AUPGuiFilterSearch {
    # Narrows the popup's value list to values containing the search text
    $state = $script:State
    if (-not $state.FilterEdit) { return }
    $text = $state.Controls.FilterSearch.Text
    $view = [Windows.Data.CollectionViewSource]::GetDefaultView($state.FilterEdit.Items)
    $view.Filter = if ($text) { [Predicate[object]]{ param($item) $item.Display -like "*$text*" }.GetNewClosure() } else { $null }
}

function Get-AUPGuiFilterListed {
    # The value items the search leaves in the popup
    $state = $script:State
    $text = $state.Controls.FilterSearch.Text
    @($state.FilterEdit.Items | Where-Object { -not $text -or $_.Display -like "*$text*" })
}

function Set-AUPGuiFilterAll {
    # (Select all) ticks or clears the listed values
    param([bool]$Checked)
    foreach ($item in Get-AUPGuiFilterListed) { $item.IsChecked = $Checked }
}

function Read-AUPGuiFilterNumber {
    param([string]$Text, [string]$Label)
    if (-not $Text.Trim()) { return $null }
    $number = 0.0
    if (-not [double]::TryParse($Text.Trim(), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number)) { throw "$Label must be a number (for example 7 or 7.5)." }
    return $number
}

function Save-AUPGuiColumnFilter {
    # OK in the popup: keeps the ticked values (only those the search lists, as in Excel) and
    # the number range; a column with everything ticked and no range has no filter
    $state = $script:State
    $c = $state.Controls
    $edit = $state.FilterEdit
    $min = Read-AUPGuiFilterNumber $c.FilterMin.Text 'At least'
    $max = Read-AUPGuiFilterNumber $c.FilterMax.Text 'At most'
    $listed = Get-AUPGuiFilterListed
    $allowed = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($item in $listed) { if ($item.IsChecked) { [void]$allowed.Add($item.Value) } }
    $everything = $allowed.Count -eq @($edit.Items).Count
    if ($everything -and $null -eq $min -and $null -eq $max) { [void]$state.ColumnFilters.Remove($edit.Property) }
    else {
        $state.ColumnFilters[$edit.Property] = @{ Values = $(if ($everything) { $null } else { $allowed }); Min = $min; Max = $max }
    }
    $c.FilterPopup.IsOpen = $false
    Update-AUPGuiGrid -SelectIds @(Get-AUPGuiSelectedIds)
}

function Clear-AUPGuiFilters {
    # Removes one column's filter (-Property), or every filter and the filter box text
    param([string]$Property)
    $state = $script:State
    if ($Property) { [void]$state.ColumnFilters.Remove($Property) }
    else { $state.ColumnFilters.Clear(); $state.Controls.FilterBox.Text = '' }
    $state.Controls.FilterPopup.IsOpen = $false
    Update-AUPGuiGrid -SelectIds @(Get-AUPGuiSelectedIds)
}

#endregion

function Update-AUPGuiGrid {
    # Shows the catalog rows that pass the filters, keeping the selection
    param([string[]]$SelectIds)
    $state = $script:State
    $rows = @(Select-AUPGuiRows)
    $state.VisibleRows = $rows
    $grid = $state.Controls.AppGrid
    $grid.ItemsSource = $rows
    if ($SelectIds) {
        foreach ($row in $grid.Items) { if ($SelectIds -contains $row.Id) { [void]$grid.SelectedItems.Add($row) } }
    }
    Update-AUPGuiFilterGlyphs
    Update-AUPGuiSummary
    if ($state.Catalog) { Update-AUPGuiTitle }
    Show-AUPGuiDetail
}

# Colours of a detail value's level (the same as the grid's status colours)
# Level -> theme brush (AUP.Brushes.Fail / Warn / Done), so the colours follow the theme
$script:LevelBrushes = @{ Fail = 'AUP.Brushes.Fail'; Warn = 'AUP.Brushes.Warn'; Done = 'AUP.Brushes.Done' }

function New-AUPGuiDetailValue {
    # One value cell of the detail pane: selectable text, monospaced for Code, with Copy and
    # Open buttons for a Path, or an NVD link with severity and KEV for a Cve
    param([Parameter(Mandatory)]$Row)

    if ($Row.Kind -eq 'Cve') {
        $block = New-Object Windows.Controls.TextBlock
        $block.TextWrapping = 'Wrap'
        $block.Margin = '0,1,0,1'
        $link = New-Object Windows.Documents.Hyperlink
        $link.Inlines.Add($Row.Id)
        $link.NavigateUri = [Uri]$Row.Url
        $link.ToolTip = "Open $($Row.Url)"
        $link.Add_RequestNavigate({ param($sender, $eventArgs) Invoke-AUPGuiSafely { Start-Process $eventArgs.Uri.AbsoluteUri }; $eventArgs.Handled = $true })
        $block.Inlines.Add($link)
        $detail = New-Object Windows.Documents.Run("  $($Row.Detail)")
        if ($Row.Severity -in 'CRITICAL', 'HIGH') { $detail.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, $script:LevelBrushes.Fail) }
        elseif ($Row.Severity -eq 'MEDIUM') { $detail.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, $script:LevelBrushes.Warn) }
        $block.Inlines.Add($detail)
        if ($Row.Kev) {
            $kev = New-Object Windows.Documents.Run('  KEV')
            $kev.FontWeight = 'Bold'
            $kev.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, $script:LevelBrushes.Fail)
            $block.Inlines.Add($kev)
        }
        return $block
    }

    # A borderless read-only box, so the value can be selected and copied
    $box = New-Object Windows.Controls.TextBox
    $box.Text = $Row.Value
    $box.IsReadOnly = $true
    $box.TextWrapping = 'Wrap'
    $box.BorderThickness = 0
    $box.Background = 'Transparent'
    $box.Padding = '0'
    $box.MinHeight = 0
    $box.Margin = '0,1,0,1'
    $box.VerticalAlignment = 'Center'
    if ($Row.Kind -eq 'Code') { $box.FontFamily = 'Consolas'; $box.FontSize = 11.5 }
    if ($script:LevelBrushes.ContainsKey([string]$Row.Level)) {
        $box.SetResourceReference([Windows.Controls.Control]::ForegroundProperty, $script:LevelBrushes[[string]$Row.Level])
        if ($Row.Level -ne 'Done') { $box.FontWeight = 'SemiBold' }
    }
    if ($Row.Kind -ne 'Path') { return $box }

    $dock = New-Object Windows.Controls.DockPanel
    $copy = New-Object Windows.Controls.Button
    $copy.Content = 'Copy'
    $copy.Tag = $Row.Value
    $copy.ToolTip = 'Copy the path'
    [Windows.Automation.AutomationProperties]::SetName($copy, "Copy $(([string]$Row.Label).Trim())")
    $copy.Add_Click({ param($sender) Invoke-AUPGuiSafely { [Windows.Clipboard]::SetText([string]$sender.Tag) } })
    $open = New-Object Windows.Controls.Button
    $open.Content = 'Open'
    $open.Tag = $Row.Value
    $open.ToolTip = 'Open the folder in File Explorer'
    [Windows.Automation.AutomationProperties]::SetName($open, "Open $(([string]$Row.Label).Trim()) in File Explorer")
    $open.Add_Click({ param($sender) Invoke-AUPGuiSafely { Open-AUPGuiFolder -Path ([string]$sender.Tag) } })
    foreach ($button in $open, $copy) {
        $button.Style = $script:State.Window.FindResource('SmallButton')
        $button.VerticalAlignment = 'Top'
        [Windows.Controls.DockPanel]::SetDock($button, 'Right')
        [void]$dock.Children.Add($button)
    }
    [void]$dock.Children.Add($box)
    return $dock
}

function Open-AUPGuiFolder {
    # Opens File Explorer at a file (selected) or folder
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Leaf) { Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$Path`"" }
    elseif (Test-Path -LiteralPath $Path -PathType Container) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$Path`"" }
    else { throw "$Path does not exist (any more)." }
}

function Update-AUPGuiDetailPanel {
    # Builds the detail pane's sections: a heading each, then label / value rows. -Panel: the
    # Drivers or BIOS detail panel instead of the app one.
    param([object[]]$Sections, $Panel)
    $panel = if ($Panel) { $Panel } else { $script:State.Controls.DetailPanel }
    $panel.Children.Clear()
    foreach ($section in $Sections) {
        $heading = New-Object Windows.Controls.TextBlock
        $heading.Text = $section.Title
        $heading.FontSize = 13.5
        $heading.FontWeight = 'SemiBold'
        $heading.Margin = '0,12,0,4'
        if ($section.Level -eq 'Fail') { $heading.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $script:LevelBrushes.Fail) }
        $rule = New-Object Windows.Controls.Border
        $rule.BorderThickness = '0,0,0,1'
        $rule.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, 'MahApps.Brushes.Gray8')
        $rule.Child = $heading
        [void]$panel.Children.Add($rule)

        $grid = New-Object Windows.Controls.Grid
        $grid.Margin = '0,2,0,0'
        $labelColumn = New-Object Windows.Controls.ColumnDefinition
        $labelColumn.Width = [Windows.GridLength]::new(112)
        $grid.ColumnDefinitions.Add($labelColumn)
        $grid.ColumnDefinitions.Add((New-Object Windows.Controls.ColumnDefinition))
        $index = 0
        foreach ($row in $section.Rows) {
            $grid.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition -Property @{ Height = [Windows.GridLength]::Auto }))
            $label = New-Object Windows.Controls.TextBlock
            $label.Text = ([string]$row.Label).Trim()
            $label.Opacity = 0.7
            $label.Margin = if ($row.Label -like '  *') { '12,1,8,1' } else { '0,1,8,1' }
            $label.VerticalAlignment = 'Top'
            $label.TextWrapping = 'Wrap'
            [Windows.Controls.Grid]::SetRow($label, $index)
            $value = New-AUPGuiDetailValue -Row $row
            [Windows.Controls.Grid]::SetRow($value, $index)
            [Windows.Controls.Grid]::SetColumn($value, 1)
            # A CVE line uses the whole width
            if ($row.Kind -eq 'Cve') { [Windows.Controls.Grid]::SetColumn($value, 0); [Windows.Controls.Grid]::SetColumnSpan($value, 2); $value.Margin = '12,1,0,1' }
            else { [void]$grid.Children.Add($label) }
            [void]$grid.Children.Add($value)
            $index++
        }
        [void]$panel.Children.Add($grid)
    }
}

function Show-AUPGuiDetail {
    # Fills the detail pane, its actions and the recipe editor from the first selected app
    $state = $script:State
    $c = $state.Controls
    $ids = @(Get-AUPGuiSelectedIds)
    $app = if ($ids.Count) { Get-AUPGuiApp $ids[0] } else { $null }
    if (-not $app) {
        $c.DetailTitle.Text = if ($state.Catalog.Apps.Count) { 'Select an app' } else { 'The catalog is empty: import apps from a CSV or from ConfigMgr' }
        $c.DetailSubtitle.Text = ''
        $c.DetailActions.Visibility = 'Collapsed'
        $c.DetailPanel.Children.Clear()
        # Hidden, not just disabled, so no other app's recipe is left on screen
        $c.RecipeBox.Visibility = 'Collapsed'
        $c.RecipeBox.IsEnabled = $false
        return
    }
    $c.DetailActions.Visibility = 'Visible'
    $c.RecipeBox.Visibility = 'Visible'

    # Actions: fit the app (Get-AUPGuiAppActions), the selection, the role, and no run going on.
    # The action the app waits for is highlighted.
    $role = if ($state.Role) { $state.Role.Role } else { 'Viewer' }
    $fit = Get-AUPGuiAppActions -App $app
    foreach ($name in 'BtnApprove', 'BtnOverride', 'BtnSupersede', 'BtnPromote') {
        $action = $script:ActionControls[$name]
        $fitAction = $fit[$action]
        $single = (Get-AUPGuiAction $action).Selection -eq 'One'
        $allowed = Test-AUPGuiActionAllowed -Name $action -Role $role
        # Promote runs on every selected app, so it is usable when it fits any of them
        $fits = if ($single) { $ids.Count -eq 1 -and $fitAction.Enabled } else { $fitAction.Enabled -or $ids.Count -gt 1 }
        $c[$name].IsEnabled = $fits -and $allowed -and -not $state.Job
        $c[$name].ToolTip = if (-not $allowed) { "Needs the $(Get-AUPStageRole $script:ActionStages[$action]) role." }
                            elseif ($single -and $ids.Count -ne 1) { 'Works on one app: select only one.' }
                            else { $fitAction.Why }
        $style = if ($fitAction.Highlight -and $c[$name].IsEnabled) { 'AccentButton' } else { 'ActionButton' }
        $c[$name].Style = $state.Window.FindResource($style)
    }

    $c.DetailTitle.Text = if ($ids.Count -gt 1) { "$($app.AppName)  (+$($ids.Count - 1) more selected)" } else { $app.AppName }
    $row = $state.Rows | Where-Object { $_.Id -eq $app.Id } | Select-Object -First 1
    $versions = if ($app.State.LatestVersion -and $app.State.LatestVersion -ne $app.ConfigMgr.DeployedVersion) { "$($app.ConfigMgr.DeployedVersion) -> $($app.State.LatestVersion)" } else { $app.ConfigMgr.DeployedVersion }
    $c.DetailSubtitle.Text = (@($app.Publisher, $versions, $(if ($row) { $row.StatusText }), $(if ($row -and $row.Stage) { $row.Stage })) | Where-Object { $_ }) -join "  $([char]0x00B7)  "
    Update-AUPGuiDetailPanel -Sections @(Get-AUPAppDetailSections -App $app)

    $c.RecipeFormat.SelectedItem = Get-AUPGuiFormatLabel $(if ($app.Recipe.Format) { [string]$app.Recipe.Format } else { 'Auto' })
    $c.RecipeInstallArgs.Text = [string]$app.Recipe.InstallArgs
    $c.RecipeUninstallArgs.Text = [string]$app.Recipe.UninstallArgs
    $c.RecipeUninstallCommand.Text = [string]$app.Recipe.UninstallCommand
    $c.RecipeCloseProcesses.Text = (@($app.Recipe.CloseProcesses) | Where-Object { $_ }) -join ', '
    $c.RecipeTransforms.Text = (@($app.Recipe.Transforms) | Where-Object { $_ }) -join '; '
    $c.RecipeCpe.Text = [string]$app.Vulnerability.Cpe
    foreach ($field in $script:WebRecipeFields) { $c."Recipe$field".Text = [string]$app.Lookup.$field }
    $c.RecipeBox.IsEnabled = ($ids.Count -eq 1 -and -not $state.Job -and $state.Role -and (Test-AUPRoleAllows -Role $state.Role.Role -Stage 'Recipe'))
}

function Copy-AUPGuiDetails {
    # Copies the selected app's details as text (e.g. for a change request)
    $ids = @(Get-AUPGuiSelectedIds)
    if (-not $ids) { throw 'Select an app first.' }
    [Windows.Clipboard]::SetText((Get-AUPAppDetailText -App (Get-AUPGuiApp $ids[0])))
    Add-AUPGuiLog "Copied the details of $((Get-AUPGuiApp $ids[0]).AppName) to the clipboard."
}

function Set-AUPGuiIgnored {
    # Puts apps on the ignore list or takes them off. Asks for an optional reason when ignoring.
    param([Parameter(Mandatory)][string[]]$Ids, [Parameter(Mandatory)][bool]$Ignored)
    $state = $script:State
    if ($state.Job) { throw 'A run is in progress; change exclusions when it has finished.' }
    Assert-AUPGuiRole $(if ($Ignored) { 'Ignore' } else { 'Unignore' })
    $names = @($Ids | ForEach-Object { (Get-AUPGuiApp $_).AppName })
    $reason = ''
    if ($Ignored) {
        $shown = if ($names.Count -gt 10) { (($names | Select-Object -First 10) -join "`n") + "`n... and $($names.Count - 10) more" } else { $names -join "`n" }
        $reason = Read-AUPGuiInput -Title 'Exclude apps' -Message "Exclude these $($names.Count) app(s)? They stay in the catalog but are hidden, skipped by every stage and not added again by imports; later versions of the same app stay excluded.`n`n$shown`n`nReason (optional, recorded in the audit log):"
        if ($null -eq $reason) { Update-AUPGuiGrid -SelectIds $Ids; return }
    }
    Invoke-AUPGuiLocked -Purpose 'Ignore list edit' -Action {
        $catalog = Get-AUPCatalog -DataPath $state.DataPath
        $count = Set-AUPAppIgnored -Catalog $catalog -Id $Ids -Ignored $Ignored -Reason $reason
        Add-AUPGuiLog "$(if ($Ignored) { 'Excluded' } else { 'Included again' }): $count app(s) ($($names -join ', '))"
    }
    Update-AUPGuiCatalog
}

function Invoke-AUPGuiIgnoreSelected {
    # The bulk button: ignores the selected apps, or takes them off the list when all are ignored
    $ids = @(Get-AUPGuiSelectedIds)
    if (-not $ids) { throw 'Select the apps to exclude first.' }
    $allIgnored = @($script:State.Controls.AppGrid.SelectedItems | Where-Object { -not $_.Ignored }).Count -eq 0
    Set-AUPGuiIgnored -Ids $ids -Ignored (-not $allIgnored)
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
        Format           = ConvertFrom-AUPGuiFormatLabel ([string]$c.RecipeFormat.SelectedItem)
        InstallArgs      = $c.RecipeInstallArgs.Text.Trim()
        UninstallArgs    = $c.RecipeUninstallArgs.Text.Trim()
        UninstallCommand = $c.RecipeUninstallCommand.Text.Trim()
    }
    $changes = @{}
    foreach ($key in $wanted.Keys) { if ([string]$app.Recipe.$key -ne $wanted[$key]) { $changes[$key] = $wanted[$key] } }
    $processes = @(ConvertTo-AUPStringArray $c.RecipeCloseProcesses.Text)
    if ((@($app.Recipe.CloseProcesses) -join ',') -ne ($processes -join ',')) { $changes['CloseProcesses'] = [string[]]$processes }
    $transforms = @(ConvertTo-AUPStringArray ($c.RecipeTransforms.Text -replace ';', ',') | Where-Object { $_ })
    if ((@($app.Recipe.Transforms | Where-Object { $_ }) -join ';') -ne ($transforms -join ';')) { $changes['Transforms'] = [string[]]$transforms }
    $cpe = $c.RecipeCpe.Text.Trim()
    $cpeChanged = $cpe -ne [string]$app.Vulnerability.Cpe
    $webChanges = @{}
    foreach ($field in $script:WebRecipeFields) {
        $text = $c."Recipe$field".Text.Trim()
        if ($text -ne [string]$app.Lookup.$field) { $webChanges[$field] = $text }
    }
    if (-not $changes.Count -and -not $cpeChanged -and -not $webChanges.Count) { Add-AUPGuiLog "$($app.Id): recipe unchanged"; return }

    # Web settings first: they are checked together and refused with the reason when wrong
    if ($webChanges.Count) { [void](Set-AUPCatalogApp -Catalog $catalog -Id $app.Id @webChanges); foreach ($key in $webChanges.Keys) { $changes[$key] = $webChanges[$key] } }
    if ($cpeChanged) { [void](Set-AUPCatalogApp -Catalog $catalog -Id $app.Id -Cpe $cpe); $changes['Cpe'] = $cpe }
    $recipeChanges = @{} + $changes
    $recipeChanges.Remove('Cpe')
    foreach ($key in $webChanges.Keys) { $recipeChanges.Remove($key) }
    if ($recipeChanges.Count) { [void](Set-AUPAppRecipe -Catalog $catalog -Id $app.Id @recipeChanges) }
    Save-AUPCatalog $catalog
    $next = if ($webChanges.Count -and -not $recipeChanges.Count) { 'Run Check to try the Web source.' } else { 'Run Analyze or Package; changed switches need a new approval.' }
    Add-AUPGuiLog "$($app.Id): recipe saved ($(($changes.Keys | Sort-Object) -join ', ')). $next"
    Update-AUPGuiCatalog
}

$script:Bullet = [string][char]0x25CF

function New-AUPGuiSectionHeader {
    # The title and one-line description at the top of a settings section
    param([string]$Title, [string]$Description)
    $panel = New-Object Windows.Controls.StackPanel
    $header = New-Object Windows.Controls.TextBlock
    $header.Text = $Title
    $header.FontSize = 16
    $header.FontWeight = 'SemiBold'
    $header.Margin = '0,4,0,2'
    [void]$panel.Children.Add($header)
    if ($Description) {
        $text = New-Object Windows.Controls.TextBlock
        $text.Text = $Description
        $text.TextWrapping = 'Wrap'
        $text.Opacity = 0.7
        $text.Margin = '0,0,0,8'
        [void]$panel.Children.Add($text)
    }
    return $panel
}

function New-AUPGuiSettingRow {
    # One setting: friendly label (raw key as tooltip), the input, and its help below the input.
    # Registers the input in State.SettingControls and marks unsaved changes as it is edited.
    param([Parameter(Mandatory)]$Field)
    $state = $script:State

    $row = New-Object Windows.Controls.Grid
    $row.Margin = '0,4,0,6'
    foreach ($width in 220, '*') { $column = New-Object Windows.Controls.ColumnDefinition; $column.Width = $width; $row.ColumnDefinitions.Add($column) }

    $label = New-Object Windows.Controls.TextBlock
    $label.Text = $Field.Label
    $label.ToolTip = "Setting: $($Field.Key)"
    $label.Margin = '0,5,10,0'
    $label.TextWrapping = 'Wrap'
    [void]$row.Children.Add($label)

    $control = switch ($Field.Kind) {
        'Bool' { $box = New-Object Windows.Controls.CheckBox; $box.IsChecked = $Field.Value; $box.Margin = '0,4,0,0'; $box }
        'Choice' { $box = New-Object Windows.Controls.ComboBox; foreach ($choice in $Field.Choices) { [void]$box.Items.Add($choice) }; $box.SelectedItem = $Field.Value; $box.Width = 220; $box }
        'Number' { $box = New-Object Windows.Controls.TextBox; $box.Text = $Field.Value; $box.Width = 120; $box }
        'Json' { $box = New-Object Windows.Controls.TextBox; $box.Text = $Field.Value; $box.AcceptsReturn = $true; $box.Height = 90; $box.Width = 480; $box.FontFamily = 'Consolas'; $box.VerticalScrollBarVisibility = 'Auto'; $box }
        default { $box = New-Object Windows.Controls.TextBox; $box.Text = $Field.Value; $box.Width = 480; $box }
    }
    $control.HorizontalAlignment = 'Left'
    $control.ToolTip = "Setting: $($Field.Key)"
    [Windows.Automation.AutomationProperties]::SetName($control, $Field.Label)
    [Windows.Automation.AutomationProperties]::SetHelpText($control, $Field.Help)
    switch ($Field.Kind) {
        'Bool'   { $control.Add_Click({ Invoke-AUPGuiSafely { Update-AUPGuiSettingsDirty } }) }
        'Choice' { $control.Add_SelectionChanged({ Invoke-AUPGuiSafely { Update-AUPGuiSettingsDirty } }) }
        default  { $control.Add_TextChanged({ Invoke-AUPGuiSafely { Update-AUPGuiSettingsDirty } }) }
    }

    $stack = New-Object Windows.Controls.StackPanel
    [void]$stack.Children.Add($control)
    if ($Field.Help) {
        $help = New-Object Windows.Controls.TextBlock
        $help.Text = $Field.Help
        $help.TextWrapping = 'Wrap'
        $help.FontSize = 12
        $help.Opacity = 0.7
        $help.Margin = '0,2,0,0'
        $help.MaxWidth = 620
        $help.HorizontalAlignment = 'Left'
        [void]$stack.Children.Add($help)
    }
    [Windows.Controls.Grid]::SetColumn($stack, 1)
    [void]$row.Children.Add($stack)

    $state.SettingControls[$Field.Key] = @{ Kind = $Field.Kind; Control = $control; Label = $label; Text = $Field.Label }
    return $row
}

function Add-AUPGuiSettingsNavItem {
    param([Parameter(Mandatory)][string]$Name, [string]$Margin = '0')
    $item = New-Object Windows.Controls.ListBoxItem
    $item.Content = $Name
    $item.Tag = $Name
    $item.Margin = $Margin
    [void]$script:State.Controls.SettingsNav.Items.Add($item)
}

function Show-AUPGuiSettingsSection {
    # Shows the section picked in the settings navigation and hides the others
    $state = $script:State
    $c = $state.Controls
    $item = $c.SettingsNav.SelectedItem
    if (-not $item) { return }
    $help = [string]$item.Tag -eq 'Help'
    $c.HelpHost.Visibility = if ($help) { 'Visible' } else { 'Collapsed' }
    $c.SettingsScroll.Visibility = if ($help) { 'Collapsed' } else { 'Visible' }
    if ($help) { Hide-AUPGuiHelpDocument; Update-AUPGuiQuestions; return }
    foreach ($name in @($state.SettingSections.Keys)) {
        $state.SettingSections[$name].Visibility = if ($name -eq [string]$item.Tag) { 'Visible' } else { 'Collapsed' }
    }
    $state.Controls.SettingsScroll.ScrollToTop()
}

function Update-AUPGuiSettingsForm {
    # Builds the settings sections and their navigation from the current settings. The form is
    # compared with these settings (the baseline) for the unsaved-changes marker.
    $state = $script:State
    $c = $state.Controls
    $state.BuildingSettings = $true
    try {
        $c.SettingsPanel.Children.Clear()
        $state.SettingControls = @{}
        $state.SettingSections = [ordered]@{}
        $state.SettingsBaseline = $state.Settings
        $c.DataPathText.Text = "Data folder: $($state.DataPath)"
        $previous = if ($c.SettingsNav.SelectedItem) { [string]$c.SettingsNav.SelectedItem.Tag } else { '' }
        $c.SettingsNav.Items.Clear()

        $fields = @(Get-AUPSettingsFields -Settings $state.Settings)
        foreach ($group in Get-AUPGuiSettingGroups -Fields $fields) {
            $section = New-Object Windows.Controls.StackPanel
            $section.Visibility = 'Collapsed'
            [void]$section.Children.Add((New-AUPGuiSectionHeader -Title $group.Name -Description $group.Description))
            foreach ($field in @($fields | Where-Object { $_.Group -eq $group.Name })) {
                [void]$section.Children.Add((New-AUPGuiSettingRow -Field $field))
            }
            [void]$c.SettingsPanel.Children.Add($section)
            $state.SettingSections[$group.Name] = $section
            Add-AUPGuiSettingsNavItem -Name $group.Name
        }
        # Your keys are per user and saved on their own, so they come last, set apart
        $state.SettingSections['Your keys'] = $c.KeysSection
        Add-AUPGuiSettingsNavItem -Name 'Your keys' -Margin '0,14,0,0'
        # Help is not a settings section: it has its own pane (Instructions, FAQ, About)
        Add-AUPGuiSettingsNavItem -Name 'Help' -Margin '0,14,0,0'

        $select = @($c.SettingsNav.Items | Where-Object { [string]$_.Tag -eq $previous }) + @($c.SettingsNav.Items) | Select-Object -First 1
        $c.SettingsNav.SelectedItem = $select
    }
    finally { $state.BuildingSettings = $false }
    Show-AUPGuiSettingsSection
    Update-AUPGuiSettingsDirty
}

function Get-AUPGuiSettingsValues {
    # The settings form's values: Key -> text, or bool for Bool fields
    $values = @{}
    foreach ($key in $script:State.SettingControls.Keys) {
        $entry = $script:State.SettingControls[$key]
        $values[$key] = switch ($entry.Kind) {
            'Bool'   { [bool]$entry.Control.IsChecked }
            'Choice' { [string]$entry.Control.SelectedItem }
            default  { $entry.Control.Text }
        }
    }
    return $values
}

function Update-AUPGuiSettingsDirty {
    # Marks changed settings (label, section, tab header and a count next to Save settings)
    $state = $script:State
    if ($state.BuildingSettings -or -not $state.SettingsBaseline) { return }
    $c = $state.Controls
    $changes = @(Get-AUPSettingsChanges -Settings $state.SettingsBaseline -Values (Get-AUPGuiSettingsValues))
    $state.SettingsChanges = $changes
    $changed = @{}
    foreach ($change in $changes) { $changed[$change.Key] = $true }

    foreach ($key in $state.SettingControls.Keys) {
        $entry = $state.SettingControls[$key]
        if ($changed[$key]) {
            $entry.Label.Text = "$($entry.Text) $script:Bullet"
            $entry.Label.FontWeight = 'SemiBold'
            $entry.Label.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'MahApps.Brushes.Accent')
        }
        else {
            $entry.Label.Text = $entry.Text
            $entry.Label.FontWeight = 'Normal'
            $entry.Label.ClearValue([Windows.Controls.TextBlock]::ForegroundProperty)
        }
    }
    foreach ($item in $c.SettingsNav.Items) {
        $count = @($changes | Where-Object { $_.Group -eq [string]$item.Tag }).Count
        $item.Content = if ($count) { "$($item.Tag)  $script:Bullet $count" } else { [string]$item.Tag }
        $item.FontWeight = if ($count) { 'SemiBold' } else { 'Normal' }
    }
    $c.SettingsDirty.Visibility = if ($changes.Count) { 'Visible' } else { 'Collapsed' }
    $c.SettingsDirtyText.Text = if ($changes.Count -eq 1) { '1 unsaved change' } else { "$($changes.Count) unsaved changes" }
    $c.SettingsDirty.ToolTip = if ($changes.Count) { 'Not saved yet: ' + (Format-AUPGuiNameList @($changes | ForEach-Object { $_.Label })) } else { $null }
    $c.SettingsTab.Header = if ($changes.Count) { "Settings $script:Bullet" } else { 'Settings' }
}

function Format-AUPGuiUnsavedSettings {
    # The prompt before unsaved settings changes are discarded, or '' when there are none
    param([object[]]$Changes, [Parameter(Mandatory)][string]$Doing)
    $labels = @($Changes | ForEach-Object { $_.Label })
    if (-not $labels.Count) { return '' }
    $shown = if ($labels.Count -gt 5) { @($labels[0..3]) + "$($labels.Count - 4) more" } else { $labels }
    $what = if ($labels.Count -eq 1) { 'a setting' } else { "$($labels.Count) settings" }
    return "You changed $what on the Settings tab without saving: $(Format-AUPGuiNameList $shown).`n`n$Doing and discard the changes?"
}

function Confirm-AUPGuiDiscardSettings {
    # $true when nothing is unsaved, or the user agrees to discard the changes
    param([Parameter(Mandatory)][string]$Doing)
    $message = Format-AUPGuiUnsavedSettings -Changes @($script:State.SettingsChanges) -Doing $Doing
    if (-not $message) { return $true }
    return [bool](Show-AUPGuiMessage -Title 'Unsaved settings' -Message $message -Ask)
}

function Save-AUPGuiSettings {
    Assert-AUPGuiRole 'Settings'
    Invoke-AUPGuiLocked -Purpose 'Settings edit' -Action { Save-AUPGuiSettingsCore }
}

function Save-AUPGuiSettingsCore {
    # Saves only the settings changed in the form, onto the settings as they are now on disk,
    # so a change someone else saved meanwhile to another setting is kept
    $state = $script:State
    $values = Get-AUPGuiSettingsValues
    $changes = @(Get-AUPSettingsChanges -Settings $state.SettingsBaseline -Values $values)
    if (-not $changes.Count) { Add-AUPGuiLog 'No settings changed; nothing saved.'; return }
    $changedValues = @{}
    foreach ($change in $changes) { $changedValues[$change.Key] = $values[$change.Key] }
    $result = ConvertFrom-AUPSettingsFields -Settings (Get-AUPSettings -DataPath $state.DataPath) -Values $changedValues
    if ($result.Errors) { throw ("Settings not saved:`n" + ($result.Errors -join "`n")) }
    Save-AUPSettings $result.Settings
    $keys = ($changes | ForEach-Object { $_.Key }) -join ', '
    Write-AUPAudit -DataPath $state.DataPath -Action 'Settings' -Detail "Settings changed in the GUI: $keys"
    Add-AUPGuiLog "Settings saved: $keys."
    Update-AUPGuiCatalog
    Update-AUPGuiSettingsForm
}

function Set-AUPGuiBusy {
    # Enables what the user's role allows while no run is active; disables changes during a run
    param([bool]$Busy, [string]$Text)
    $state = $script:State
    $c = $state.Controls
    $role = if ($state.Role) { $state.Role.Role } else { 'Viewer' }
    foreach ($name in @($c.Keys | Where-Object { ($_ -like 'Btn*' -or $_ -like 'Mnu*') -and $_ -notin 'BtnCancel', 'BtnClearLog', 'BtnRefresh', 'BtnDriversRefresh', 'BtnBiosRefresh', 'BtnClearFilters', 'BtnReloadSettings', 'BtnDataFolder', 'BtnSaveKeys', 'BtnRemoveKeys', 'BtnShowInstructions', 'BtnHelpBack', 'BtnSubmitQuestion' })) {
        $allowed = switch ($name) {
            'BtnSaveSettings' { Test-AUPRoleAllows -Role $role -Stage 'Settings' }
            'BtnSaveRecipe'   { Test-AUPRoleAllows -Role $role -Stage 'Recipe' }
            'BtnIgnore'       { Test-AUPRoleAllows -Role $role -Stage 'Ignore' }
            default           { if ($c[$name].Tag) { Test-AUPGuiActionAllowed -Name $c[$name].Tag -Role $role } else { $true } }
        }
        $c[$name].IsEnabled = $allowed -and -not $Busy
    }
    # A menu is usable when any of its items is
    foreach ($name in @($c.Keys | Where-Object { $_ -like 'Dd*' })) {
        $c[$name].IsEnabled = @($c[$name].Items | Where-Object { $_ -is [Windows.Controls.MenuItem] -and $_.IsEnabled }).Count -gt 0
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
    # Changes when catalog.json, drivers.json or bios.json is written
    $stamps = foreach ($name in 'catalog.json', 'drivers.json', 'bios.json') {
        $item = Get-Item -LiteralPath (Join-Path $script:State.DataPath $name) -ErrorAction SilentlyContinue
        if ($item) { "$($item.LastWriteTimeUtc.Ticks)|$($item.Length)" } else { '' }
    }
    return ($stamps -join ';')
}

function Update-AUPGuiKeys {
    # Builds the key rows: friendly name (secret name as tooltip), a password box with help,
    # whether the key is stored, and a Remove button for a stored key
    $state = $script:State
    $panel = $state.Controls.KeysPanel
    $panel.Children.Clear()
    $state.KeyControls = [ordered]@{}
    foreach ($key in Get-AUPGuiKeyFields) {
        $row = New-Object Windows.Controls.Grid
        $row.Margin = '0,4,0,6'
        foreach ($width in 220, 320, '*') { $column = New-Object Windows.Controls.ColumnDefinition; $column.Width = $width; $row.ColumnDefinitions.Add($column) }

        $label = New-Object Windows.Controls.TextBlock
        $label.Text = $key.Label
        $label.ToolTip = "Key: $($key.Name)"
        $label.Margin = '0,5,10,0'
        [void]$row.Children.Add($label)

        $stack = New-Object Windows.Controls.StackPanel
        $box = New-Object Windows.Controls.PasswordBox
        $box.ToolTip = "Key: $($key.Name)"
        [Windows.Automation.AutomationProperties]::SetName($box, $key.Label)
        [void]$stack.Children.Add($box)
        $help = New-Object Windows.Controls.TextBlock
        $help.Text = $key.Help
        $help.TextWrapping = 'Wrap'
        $help.FontSize = 12
        $help.Opacity = 0.7
        $help.Margin = '0,2,0,0'
        [void]$stack.Children.Add($help)
        [Windows.Controls.Grid]::SetColumn($stack, 1)
        [void]$row.Children.Add($stack)

        $status = New-Object Windows.Controls.StackPanel
        $status.Orientation = 'Horizontal'
        $status.VerticalAlignment = 'Top'
        $status.Margin = '12,5,0,0'
        $text = New-Object Windows.Controls.TextBlock
        if ($key.Stored) {
            $text.Text = "$([char]0x2713) Stored"
            $text.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $script:LevelBrushes.Done)
        }
        else {
            $text.Text = 'Not stored'
            $text.Opacity = 0.6
        }
        [void]$status.Children.Add($text)
        if ($key.Stored) {
            $remove = New-Object Windows.Controls.Button
            $remove.Content = 'Remove'
            $remove.Style = $state.Window.FindResource('SmallButton')
            $remove.Margin = '10,0,0,0'
            $remove.Tag = $key.Name
            $remove.ToolTip = "Remove your stored $($key.Label)"
            [Windows.Automation.AutomationProperties]::SetName($remove, "Remove $($key.Label)")
            $remove.Add_Click({ param($sender) Invoke-AUPGuiSafely { Remove-AUPGuiKey -Names @([string]$sender.Tag) } })
            [void]$status.Children.Add($remove)
        }
        [Windows.Controls.Grid]::SetColumn($status, 2)
        [void]$row.Children.Add($status)

        [void]$panel.Children.Add($row)
        $state.KeyControls[$key.Name] = $box
    }
}

function Format-AUPGuiRemoveKeys {
    # The prompt to remove the stored keys among -Keys (from Get-AUPGuiKeyFields), or ''
    param([object[]]$Keys)
    $stored = @($Keys | Where-Object { $_.Stored } | ForEach-Object { $_.Label })
    if (-not $stored.Count) { return '' }
    $noun = if ($stored.Count -eq 1) { 'key' } else { 'keys' }
    return "Remove your stored $noun ($(Format-AUPGuiNameList $stored))? Runs that need them will work without them, or fail, until you store them again."
}

function Remove-AUPGuiKey {
    # Removes the named stored keys (all stored keys without -Names) after asking
    param([string[]]$Names)
    $keys = @(Get-AUPGuiKeyFields | Where-Object { -not $Names -or $Names -contains $_.Name })
    $message = Format-AUPGuiRemoveKeys -Keys $keys
    if (-not $message) { Add-AUPGuiLog 'You have no stored keys to remove.'; return }
    if (-not (Show-AUPGuiMessage -Title 'Your keys' -Message $message -Ask)) { return }
    $removed = @($keys | Where-Object { $_.Stored })
    foreach ($key in $removed) { Remove-AUPSecret -Name $key.Name }
    Add-AUPGuiLog "Removed your stored $(Format-AUPGuiNameList @($removed | ForEach-Object { $_.Label }))."
    Update-AUPGuiKeys
}

function Save-AUPGuiKeys {
    $saved = @()
    foreach ($name in @($script:State.KeyControls.Keys)) {
        $box = $script:State.KeyControls[$name]
        if ($box.SecurePassword.Length -gt 0) { Set-AUPSecret -Name $name -Value $box.SecurePassword; $saved += $name }
    }
    Add-AUPGuiLog $(if ($saved) { "Saved your key(s): $($saved -join ', ')." } else { 'No key typed; nothing saved.' })
    Update-AUPGuiKeys
}

function Set-AUPGuiDataFolder {
    # Switches to another data folder and remembers it for this user
    $state = $script:State
    if (-not (Confirm-AUPGuiDiscardSettings -Doing 'Change the data folder')) { return }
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
    if ($Name -notin 'Export', 'TestSite', 'Connectivity') {
        $lock = Get-AUPLockInfo -DataPath $state.DataPath -StaleMinutes $state.Settings.LockStaleMinutes
        if ($lock -and -not $lock.Mine -and -not $lock.Stale) { throw "The catalog is in use by $(Format-AUPLockInfo $lock). Try again when that run has finished." }
    }
    $definition = Get-AUPGuiAction $Name
    # Each tab has its own grid, Run on and Force
    $c = $state.Controls
    switch ($definition.Script) {
        'Drivers' { $selected = @(Get-AUPGuiHubSelectedIds -Hub Drivers); $scopeBox = $c.DriverRunScope; $forceBox = $c.ChkDriverForce }
        'Bios'    { $selected = @(Get-AUPGuiHubSelectedIds -Hub Bios); $scopeBox = $c.BiosRunScope; $forceBox = $null }
        default   { $selected = @(Get-AUPGuiSelectedIds); $scopeBox = $c.RunScope; $forceBox = $c.ChkForce }
    }
    $extra = @{}

    switch ($Name) {
        'DriverImport' {
            if (-not $state.Settings.SiteCode -or -not $state.Settings.SiteServer) { throw 'Set SiteCode and SiteServer on the Settings tab first.' }
        }
        'DriverAdd' {
            $model = Read-AUPGuiDriverModel
            if (-not $model) { return }
            foreach ($key in $model.Keys) { $extra[$key] = $model[$key] }
        }
        'BiosProfile' {
            $file = Read-AUPGuiBiosProfileFile
            if (-not $file) { return }
            foreach ($key in $file.Keys) { $extra[$key] = $file[$key] }
        }
        { $_ -like 'BiosPassword*' } {
            if (-not $state.Settings.BiosPasswordCollection) { throw 'Set the BIOS password collection on the Settings tab (BIOS hub section) first.' }
        }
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

    $scope = @('All', 'Selected', 'Visible')[[Math]::Max(0, $scopeBox.SelectedIndex)]
    $parameters = ConvertTo-AUPGuiParameters -Action $Name -SelectedIds $selected -Scope $scope `
        -VisibleIds @($state.VisibleRows | ForEach-Object { $_.Id }) -Filtered:(Test-AUPGuiFiltered) `
        -Force:([bool]($forceBox -and $forceBox.IsChecked)) -Extra $extra -DataPath $state.DataPath
    if ($definition.Confirm) {
        $idParameter = $definition.IdParameter
        $nouns = (Get-Culture).TextInfo.ToTitleCase("$($definition.Noun)s")
        $count = if ($parameters.ContainsKey($idParameter)) { @($parameters[$idParameter]).Count } else { 0 }
        $scope = if ($definition.Selection -eq 'None') { '' }
                 elseif ($parameters.ContainsKey($idParameter)) { "`n`n$($nouns): $(@($parameters[$idParameter]) -join ', ')" }
                 elseif ($parameters.ContainsKey('AppFilter')) { "`n`nApps: the $(@($parameters.AppFilter).Count) shown by the filters (those the stage applies to)" }
                 else { "`n`n$($nouns): every $($definition.Noun) the stage applies to" }
        if (-not (Show-AUPGuiMessage -Title $definition.Label -Message ((Format-AUPGuiConfirm -Message $definition.Confirm -Settings $state.Settings -Count $count) + $scope) -Ask)) { return }
    }

    Add-AUPGuiLog ("=== $($definition.Label): " + (($parameters.GetEnumerator() | Where-Object { $_.Key -ne 'DataPath' } | Sort-Object Key | ForEach-Object {
        if ($_.Key -eq 'AppFilter') { "-AppFilter <$(@($_.Value).Count) visible apps>" } else { "-$($_.Key) $(@($_.Value) -join ',')" } }) -join ' '))
    $state.Job = Start-AUPGuiJob -ScriptPath $script:ScriptPaths[$definition.Script] -Parameters $parameters -Label $definition.Label
    Set-AUPGuiBusy -Busy $true -Text "$($definition.Label) running..."
    Set-AUPGuiLogVisible -Visible $true
}

# Details pane width per tab as MainWindow.xaml sets it, for Reset-AUPGuiPaneLayout
$script:PaneWidths = [ordered]@{ AppSplitter = 460; DriverSplitter = 420; BiosSplitter = 460 }
$script:DefaultLogHeight = 220

function Reset-AUPGuiPaneLayout {
    # Puts the grid and details pane of every tab, and the log, back to their starting sizes
    # (double-click on any divider)
    $state = $script:State
    $c = $state.Controls
    foreach ($name in $script:PaneWidths.Keys) {
        $columns = $c[$name].Parent.ColumnDefinitions
        $columns[0].Width = [Windows.GridLength]::new(1, [Windows.GridUnitType]::Star)
        $columns[2].Width = [Windows.GridLength]::new($script:PaneWidths[$name])
    }
    $state.LogHeight = $script:DefaultLogHeight
    $rows = $c.RootGrid.RowDefinitions
    $rows[0].Height = [Windows.GridLength]::new(1, [Windows.GridUnitType]::Star)
    if ($state.LogVisible) { $rows[3].Height = [Windows.GridLength]::new($script:DefaultLogHeight) }
}

function Limit-AUPGuiPaneWidth {
    # Keeps each details pane inside the window: no wider than the room left once the grid has
    # its minimum width. A long drag to the left, or a smaller window, otherwise sets the pane
    # wider than the window and cuts off its right side.
    $c = $script:State.Controls
    foreach ($name in $script:PaneWidths.Keys) {
        $grid = $c[$name].Parent
        if (-not $grid -or $grid.ActualWidth -le 0) { continue }
        $columns = $grid.ColumnDefinitions
        $room = $grid.ActualWidth - $columns[1].ActualWidth - $columns[0].MinWidth
        $limit = [Math]::Max($columns[2].MinWidth, [Math]::Floor($room))
        if ($columns[2].Width.IsAbsolute -and $columns[2].Width.Value -gt $limit) { $columns[2].Width = [Windows.GridLength]::new($limit) }
        # The grid column takes the rest of the room again
        if (-not $columns[0].Width.IsStar) { $columns[0].Width = [Windows.GridLength]::new(1, [Windows.GridUnitType]::Star) }
    }
}

function Set-AUPGuiLogVisible {
    # Shows or hides the log pane below the status bar, keeping the height the user dragged it to
    param([bool]$Visible)
    $state = $script:State
    $c = $state.Controls
    $rows = $c.RootGrid.RowDefinitions
    if ($Visible) {
        $rows[2].Height = [Windows.GridLength]::new(7)
        $rows[3].Height = [Windows.GridLength]::new($state.LogHeight)
        $rows[3].MinHeight = 80
        $c.LogSplitter.Visibility = 'Visible'
        $c.LogPanel.Visibility = 'Visible'
    }
    else {
        if ($rows[3].ActualHeight -ge 80) { $state.LogHeight = $rows[3].ActualHeight }
        $rows[3].MinHeight = 0
        $rows[2].Height = [Windows.GridLength]::new(0)
        $rows[3].Height = [Windows.GridLength]::new(0)
        $c.LogSplitter.Visibility = 'Collapsed'
        $c.LogPanel.Visibility = 'Collapsed'
    }
    $state.LogVisible = $Visible
    $c.BtnClearLog.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' }
    $c.LogToggle.Content = if ($Visible) { 'Hide log' } else { 'Show log' }
}

function Format-AUPGuiProgress {
    # Status-bar text and percentage for a Write-AUPProgress record, or $null when there is none
    param($Record)
    if (-not $Record -or $Record.RecordType -eq 'Completed') { return $null }
    [pscustomobject]@{ Text = "$($Record.Activity): $($Record.StatusDescription)"; Percent = [Math]::Max(0, $Record.PercentComplete) }
}

function Update-AUPGuiProgress {
    # Shows the running stage's per-app progress in the status bar (hidden when there is none)
    param($Job)
    $c = $script:State.Controls
    $progress = if ($Job) { Format-AUPGuiProgress $Job.Progress } else { $null }
    if ($progress) {
        $c.RunProgress.Value = $progress.Percent
        $c.RunProgress.Visibility = 'Visible'
        $c.ProgressText.Text = $progress.Text
    }
    else {
        $c.RunProgress.Visibility = 'Collapsed'
        $c.ProgressText.Text = ''
    }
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
        Update-AUPGuiProgress -Job $job
        return
    }
    Update-AUPGuiProgress -Job $null
    $outcome = if ($job.Stopped) { 'cancelled' } elseif ($job.Failed) { 'finished with errors' } else { 'done' }
    Add-AUPGuiLog "=== $($job.Label) $outcome ($([int]((Get-Date) - $job.Started).TotalSeconds)s)"
    Close-AUPGuiJob $job
    $state.Job = $null
    Set-AUPGuiBusy -Busy $false -Text "$($job.Label) $outcome"
    Update-AUPGuiCatalog
}

function Set-AUPGuiTheme {
    # -NoSave applies a theme without remembering it (the starting theme, or -Dark for one session)
    param([bool]$Dark, [switch]$NoSave)
    $theme = if ($Dark) { 'Dark.Blue' } else { 'Light.Blue' }
    [void][ControlzEx.Theming.ThemeManager]::Current.ChangeTheme($script:State.Window, $theme)
    Set-AUPGuiThemeBrushes -Dark $Dark
    # A per-user preference, kept out of the shared settings
    if (-not $NoSave) { try { Set-AUPUserPreference -Name 'Theme' -Value $theme } catch { } }
}

function Save-AUPGuiScreenshot {
    # Renders the window to a PNG
    # -Dpi renders as a display at that scaling would (120 for 125%, 144 for 150%)
    param([Parameter(Mandatory)][string]$Path, [int]$Dpi = 96)
    $window = $script:State.Window
    $window.UpdateLayout()
    [void]$window.Dispatcher.Invoke([Action] { }, [Windows.Threading.DispatcherPriority]::ApplicationIdle)
    $scale = $Dpi / 96
    $bitmap = New-Object Windows.Media.Imaging.RenderTargetBitmap([int]($window.ActualWidth * $scale), [int]($window.ActualHeight * $scale), $Dpi, $Dpi, [Windows.Media.PixelFormats]::Pbgra32)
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
    $area = [Windows.SystemParameters]::WorkArea
    if ($state.Window.Width -gt $area.Width) { $state.Window.Width = $area.Width }
    if ($state.Window.Height -gt $area.Height) { $state.Window.Height = $area.Height }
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
        SettingSections = [ordered]@{}
        SettingsBaseline = $null
        SettingsChanges = @()
        BuildingSettings = $false
        KeyControls     = [ordered]@{}
        Role            = $null
        CatalogStamp    = ''
        Ticks           = 0
        ColumnFilters   = @{}
        FilterButtons   = @{}
        FilterEdit      = $null
        VisibleRows     = @()
        LogHeight       = $script:DefaultLogHeight
        LogVisible      = $false
        Preset          = 'Overview'
        HelpAnchors     = @{}
        HelpPath        = ''
        SettingPreset   = $false
        DriverStore     = $null
        BiosStore       = $null
        DriverRows      = @()
        BiosRows        = @()
    }
    $state = $script:State
    $c = $state.Controls
    $window = $state.Window

    foreach ($label in $script:FormatLabels.Values) { [void]$c.RecipeFormat.Items.Add($label) }
    # Run on: filters start clean every time, so a forgotten filter never limits a run
    foreach ($scope in 'All apps', 'Selected apps', 'Visible apps (filtered)') { [void]$c.RunScope.Items.Add($scope) }
    $c.RunScope.SelectedIndex = 0
    # The hubs have no filters, so their Run on is All or Selected
    foreach ($scope in 'All models', 'Selected models') { [void]$c.DriverRunScope.Items.Add($scope) }
    foreach ($scope in 'All profiles', 'Selected profiles') { [void]$c.BiosRunScope.Items.Add($scope) }
    $c.DriverRunScope.SelectedIndex = 0
    $c.BiosRunScope.SelectedIndex = 0
    $c.DriverGrid.Add_SelectionChanged({ Invoke-AUPGuiSafely { Show-AUPGuiDriverDetail } })
    $c.BiosGrid.Add_SelectionChanged({ Invoke-AUPGuiSafely { Show-AUPGuiBiosDetail } })
    $c.BtnDriversRefresh.Add_Click({ Invoke-AUPGuiSafely { Update-AUPGuiCatalog } })
    $c.BtnBiosRefresh.Add_Click({ Invoke-AUPGuiSafely { Update-AUPGuiCatalog } })
    Initialize-AUPGuiColumnFilters
    Initialize-AUPGuiColumnChooser
    $c.FilterOk.Add_Click({ Invoke-AUPGuiSafely { Save-AUPGuiColumnFilter } })
    $c.FilterCancel.Add_Click({ $script:State.Controls.FilterPopup.IsOpen = $false })
    $c.FilterClear.Add_Click({ Invoke-AUPGuiSafely { Clear-AUPGuiFilters -Property $script:State.FilterEdit.Property } })
    $c.FilterSearch.Add_TextChanged({ Invoke-AUPGuiSafely { Set-AUPGuiFilterSearch } })
    $c.FilterAll.Add_Click({ Invoke-AUPGuiSafely { Set-AUPGuiFilterAll -Checked ([bool]$script:State.Controls.FilterAll.IsChecked) } })
    $c.BtnClearFilters.Add_Click({ Invoke-AUPGuiSafely { Clear-AUPGuiFilters } })

    # Stage buttons and menu items: the Tag names the action
    foreach ($control in $script:ActionControls.Keys) {
        $c[$control].Tag = $script:ActionControls[$control]
        $c[$control].Add_Click({ param($sender) Invoke-AUPGuiSafely { Invoke-AUPGuiAction -Name $sender.Tag } })
    }
    $c.CopyDetails.Add_Click({ Invoke-AUPGuiSafely { Copy-AUPGuiDetails } })
    $c.LogToggle.Add_Click({ Invoke-AUPGuiSafely { Set-AUPGuiLogVisible -Visible (-not $script:State.LogVisible) } })
    $c.BtnRefresh.Add_Click({ Invoke-AUPGuiSafely { Update-AUPGuiCatalog } })
    $c.BtnCancel.Add_Click({ if ($script:State.Job) { Stop-AUPGuiJob $script:State.Job; $script:State.Controls.StatusText.Text = 'Cancelling...' } })
    $c.BtnClearLog.Add_Click({ $script:State.Controls.LogBox.Clear() })
    foreach ($splitter in 'AppSplitter', 'DriverSplitter', 'BiosSplitter', 'LogSplitter') {
        $c[$splitter].Add_MouseDoubleClick({ Invoke-AUPGuiSafely { Reset-AUPGuiPaneLayout } })
    }
    foreach ($splitter in $script:PaneWidths.Keys) {
        $c[$splitter].Add_DragCompleted({ Invoke-AUPGuiSafely { Limit-AUPGuiPaneWidth } })
        # A tab not yet shown has no width; limit it when it first gets one
        $c[$splitter].Parent.Add_SizeChanged({ Invoke-AUPGuiSafely { Limit-AUPGuiPaneWidth } })
    }
    $c.BtnSaveRecipe.Add_Click({ Invoke-AUPGuiSafely { Save-AUPGuiRecipe } })
    $c.BtnSaveSettings.Add_Click({ Invoke-AUPGuiSafely { Save-AUPGuiSettings } })
    $c.BtnReloadSettings.Add_Click({ Invoke-AUPGuiSafely { if (Confirm-AUPGuiDiscardSettings -Doing 'Reload the settings') { Update-AUPGuiCatalog; Update-AUPGuiSettingsForm } } })
    $c.SettingsNav.Add_SelectionChanged({ Invoke-AUPGuiSafely { Show-AUPGuiSettingsSection } })
    $c.BtnDataFolder.Add_Click({ Invoke-AUPGuiSafely { Set-AUPGuiDataFolder } })
    $c.BtnSaveKeys.Add_Click({ Invoke-AUPGuiSafely { Save-AUPGuiKeys } })
    $c.BtnRemoveKeys.Add_Click({ Invoke-AUPGuiSafely { Remove-AUPGuiKey } })
    $c.AppGrid.Add_SelectionChanged({ Invoke-AUPGuiSafely { Show-AUPGuiDetail } })
    $c.BtnIgnore.Add_Click({ Invoke-AUPGuiSafely { Invoke-AUPGuiIgnoreSelected } })
    $c.ChkShowIgnored.Add_Click({ Invoke-AUPGuiSafely { Update-AUPGuiGrid -SelectIds @(Get-AUPGuiSelectedIds) } })
    # The Ignore checkbox of a row: clicks bubble up to the grid, the box carries the app id
    $c.AppGrid.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($sender, $eventArgs)
        $box = $eventArgs.OriginalSource
        if ($box -isnot [Windows.Controls.CheckBox] -or -not $box.Tag) { return }
        $eventArgs.Handled = $true
        Invoke-AUPGuiSafely { Set-AUPGuiIgnored -Ids @([string]$box.Tag) -Ignored ([bool]$box.IsChecked) }
        # Shows the saved state again when the change was refused or cancelled
        Invoke-AUPGuiSafely { Update-AUPGuiGrid -SelectIds @(Get-AUPGuiSelectedIds) }
    })
    $c.FilterBox.Add_TextChanged({ Invoke-AUPGuiSafely { Update-AUPGuiGrid -SelectIds @(Get-AUPGuiSelectedIds) } })
    $c.FilterBox.ToolTip = $script:FilterBoxHelp
    [Windows.Automation.AutomationProperties]::SetHelpText($c.FilterBox, $script:FilterBoxHelp)
    $c.BtnShowInstructions.Add_Click({ Invoke-AUPGuiSafely { Show-AUPGuiHelpDocument } })
    $c.BtnHelpBack.Add_Click({ Invoke-AUPGuiSafely { Hide-AUPGuiHelpDocument } })
    $c.BtnSubmitQuestion.Add_Click({ Invoke-AUPGuiSafely { Submit-AUPGuiQuestion } })
    $c.ChkShowAnswered.Add_Click({ Invoke-AUPGuiSafely { Update-AUPGuiQuestions } })
    # Shortcuts: KeyDown bubbles, so an open drop-down or popup handles Esc first
    $window.Add_KeyDown({
        param($sender, $eventArgs)
        $command = Get-AUPGuiShortcut -Key ([string]$eventArgs.Key) -Modifiers ([string][Windows.Input.Keyboard]::Modifiers)
        if ($command) { Invoke-AUPGuiSafely { if (Invoke-AUPGuiShortcut -Command $command) { $eventArgs.Handled = $true } } }
    })

    $window.Add_Closing({
        param($sender, $eventArgs)
        if ($script:State.Job) {
            if (Show-AUPGuiMessage -Title 'AppUpdatePipeline' -Message 'A run is still in progress. Cancel it and close?' -Ask) {
                Stop-AUPGuiJob $script:State.Job
            }
            else { $eventArgs.Cancel = $true }
        }
        if (-not $eventArgs.Cancel -and -not (Confirm-AUPGuiDiscardSettings -Doing 'Close the window')) { $eventArgs.Cancel = $true }
    })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(400)
    $timer.Add_Tick({ Invoke-AUPGuiSafely { Update-AUPGuiJob } })
    $state.Timer = $timer

    # The starting theme is applied before the switch is wired, so starting with -Dark (one
    # session, e.g. a screenshot) does not save Dark as the user's theme; only a toggle saves
    $savedTheme = (Get-ItemProperty -Path 'HKCU:\Software\AppUpdatePipeline' -Name Theme -ErrorAction SilentlyContinue).Theme
    $startDark = [bool]($Dark -or $savedTheme -eq 'Dark.Blue')
    Set-AUPGuiTheme -Dark $startDark -NoSave
    $c.ThemeSwitch.IsOn = $startDark
    $c.ThemeSwitch.Add_Toggled({ Set-AUPGuiTheme -Dark ([bool]$script:State.Controls.ThemeSwitch.IsOn) })

    Update-AUPGuiCatalog
    Update-AUPGuiSettingsForm
    Update-AUPGuiKeys
    Update-AUPGuiHelp
    Update-AUPGuiSharedState
    Add-AUPGuiLog "Data folder: $($state.DataPath) ($($state.Catalog.Apps.Count) app(s)). Signed in as $($state.Role.User) with the $($state.Role.Role) role."
}

#endregion
