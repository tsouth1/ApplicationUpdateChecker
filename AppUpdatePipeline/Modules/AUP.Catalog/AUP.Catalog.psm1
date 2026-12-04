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
Import-Module (Join-Path $PSScriptRoot '..\AUP.Sources\AUP.Sources.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Download\AUP.Download.psd1')

$script:CatalogSchemaVersion = 1

# Per-app fields that select and identify the version source, in input CSV column order
$script:LookupFields = @('Source', 'SourceId', 'Architecture', 'Type', 'Channel',
    'WinGetId', 'IdMatch', 'EvergreenName', 'EvergreenMatch', 'ChocolateyId', 'ChocolateyMatch')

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
    ReviewEveryDays     = 30
    SiteCode            = ''
    SiteServer          = ''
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
    # The data folder: -DataPath, then $env:AUP_DATA, then AppUpdatePipeline\Data
    param([string]$DataPath)

    $path = if ($DataPath) { $DataPath }
            elseif ($env:AUP_DATA) { $env:AUP_DATA }
            else { Join-Path $PSScriptRoot '..\..\Data' }
    return [IO.Path]::GetFullPath($path)
}

function Write-AUPJsonFile {
    # Writes UTF-8 without BOM through a temporary file, so a failed write never leaves a
    # truncated file. With -Backup the previous file is kept as <name>.bak.
    param([string]$Path, [string]$Json, [switch]$Backup)

    $folder = Split-Path -Parent $Path
    if (-not (Test-Path $folder)) { New-Item -ItemType Directory -Force -Path $folder | Out-Null }

    $temp = "$Path.tmp"
    [IO.File]::WriteAllText($temp, $Json, (New-Object Text.UTF8Encoding($false)))
    if ($Backup -and (Test-Path $Path)) { Copy-Item -Path $Path -Destination "$Path.bak" -Force }
    Move-Item -Path $temp -Destination $Path -Force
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
    $settings['DataPath'] = $dataPath
    if (-not $settings.DownloadRoot) { $settings.DownloadRoot = Join-Path $dataPath 'Downloads' }
    if (-not $settings.ReportRoot)   { $settings.ReportRoot = Join-Path $dataPath 'Reports' }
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
    $out.Sources = @($out.Sources)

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

#region Records

function New-AUPAppRecord {
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$AppName, [string]$Publisher = '')

    $lookup = [ordered]@{}
    foreach ($field in $script:LookupFields) { $lookup[$field] = '' }
    $state = [ordered]@{}
    foreach ($key in $script:StateFields.Keys) { $state[$key] = $script:StateFields[$key] }

    [pscustomobject][ordered]@{
        Id              = $Id
        AppName         = $AppName
        Publisher       = $Publisher
        Enabled         = $true
        Added           = Format-AUPTime (Get-AUPUtcNow)
        ReviewEveryDays = $null
        Lookup          = [pscustomobject]$lookup
        ConfigMgr       = [pscustomobject][ordered]@{ ApplicationName = ''; DeployedVersion = '' }
        State           = [pscustomobject]$state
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
    foreach ($section in 'Lookup', 'ConfigMgr', 'State') {
        $source = $InputObject.$section
        if (-not $source) { continue }
        foreach ($property in $record.$section.PSObject.Properties) {
            if ($source.PSObject.Properties[$property.Name] -and $null -ne $source.($property.Name)) {
                $record.$section.($property.Name) = $source.($property.Name)
            }
        }
    }
    return $record
}

function New-AUPAppId {
    # Short id from the name, e.g. "Notepad++ (64-bit)" becomes notepad-64-bit, made unique
    param([string]$AppName, [string[]]$ExistingIds)

    $slug = ($AppName.ToLower() -replace '[^a-z0-9]+', '-').Trim('-')
    if (-not $slug) { $slug = 'app' }
    $id = $slug
    $n = 2
    while ($ExistingIds -contains $id) { $id = "$slug-$n"; $n++ }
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

    if (Test-Path $path) {
        try {
            $saved = [IO.File]::ReadAllText($path) | ConvertFrom-Json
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

    [pscustomobject]@{ DataPath = $dataPath; Path = $path; Apps = $apps }
}

function Save-AUPCatalog {
    param([Parameter(Mandatory)]$Catalog)

    # ToArray(), not @(): in Windows PowerShell 5.1, @() on a generic List inside a hashtable
    # literal fails with "Argument types do not match"
    $document = [ordered]@{
        SchemaVersion = $script:CatalogSchemaVersion
        Saved         = Format-AUPTime (Get-AUPUtcNow)
        Apps          = [object[]]$Catalog.Apps.ToArray()
    }
    try {
        Write-AUPJsonFile -Path $Catalog.Path -Json ($document | ConvertTo-Json -Depth 10) -Backup
    }
    catch {
        # throw stops the caller's script, so later stages never run on an unsaved catalog
        throw "Could not save the catalog to $($Catalog.Path): $($_.Exception.Message)"
    }
}

function Get-AUPCatalogApp {
    # Returns apps whose Id or AppName matches any -Name pattern (wildcards allowed).
    # Without -Name returns every app. -EnabledOnly leaves out disabled apps.
    param([Parameter(Mandatory)]$Catalog, [string[]]$Name, [switch]$EnabledOnly)

    foreach ($app in $Catalog.Apps) {
        if ($EnabledOnly -and -not $app.Enabled) { continue }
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

    $added = 0; $updated = 0; $unchanged = 0

    foreach ($row in @($Rows)) {
        $value = { param($name) if ($row.PSObject.Properties[$name]) { [string]$row.$name } else { '' } }

        $appName = & $value 'AppName'
        # UpdateStatus and UpdatesRequired reports name the app in Application, and their Source
        # column is the source that answered, not one chosen by hand, so it is not imported
        $isReport = -not $appName -and $row.PSObject.Properties['Application']
        if ($isReport) { $appName = & $value 'Application' }
        if (-not $appName) { continue }

        $app = Find-AUPCatalogMatch -Catalog $Catalog -Id (& $value 'Id') -AppName $appName
        $isNew = -not $app
        if ($isNew) {
            $id = New-AUPAppId -AppName $appName -ExistingIds @($Catalog.Apps | ForEach-Object { $_.Id })
            $app = New-AUPAppRecord -Id $id -AppName $appName
            $Catalog.Apps.Add($app)
        }
        $before = $app | ConvertTo-Json -Depth 5 -Compress

        if ($Origin -eq 'ConfigMgr') { $app.ConfigMgr.ApplicationName = $appName }
        $publisher = & $value 'Publisher'
        if ($publisher) { $app.Publisher = $publisher }
        $installed = & $value 'InstalledVersion'
        if ($installed) { $app.ConfigMgr.DeployedVersion = $installed }
        foreach ($field in $script:LookupFields) {
            if ($isReport -and $field -eq 'Source') { continue }
            $text = & $value $field
            if ($text) { $app.Lookup.$field = $text }
        }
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

    $summary = [pscustomobject]@{ Added = $added; Updated = $updated; Unchanged = $unchanged }
    Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Import' -Detail ("$Origin $Label".Trim() + ": $added added, $updated updated, $unchanged unchanged")
    return $summary
}

function Set-AUPCatalogApp {
    # Changes settings of one app. Only the parameters given are changed; pass '' to clear a
    # lookup field. Call Save-AUPCatalog afterwards.
    param(
        [Parameter(Mandatory)]$Catalog,
        [Parameter(Mandatory)][string]$Id,
        [string]$AppName, [string]$Publisher, [bool]$Enabled,
        [ValidateSet('', 'Evergreen', 'Nevergreen', 'WinGet', 'MSStore', 'WinGetRepo', 'Chocolatey', 'GitHub', 'Scoop')]
        [string]$Source,
        [string]$SourceId, [string]$Architecture, [string]$Type, [string]$Channel,
        [string]$WinGetId, [string]$EvergreenName, [string]$ChocolateyId,
        [string]$DeployedVersion, [Nullable[int]]$ReviewEveryDays
    )

    $app = $Catalog.Apps | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
    if (-not $app) { throw "No app with Id '$Id' in the catalog." }

    $changes = @()
    foreach ($name in 'AppName', 'Publisher', 'Enabled', 'ReviewEveryDays') {
        if ($PSBoundParameters.ContainsKey($name)) { $app.$name = $PSBoundParameters[$name]; $changes += "$name=$($PSBoundParameters[$name])" }
    }
    foreach ($name in 'Source', 'SourceId', 'Architecture', 'Type', 'Channel', 'WinGetId', 'EvergreenName', 'ChocolateyId') {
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

    if ($changes) { Write-AUPAudit -DataPath $Catalog.DataPath -Action 'Edit' -AppId $Id -Detail ($changes -join '; ') }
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
        $row['Enabled'] = $app.Enabled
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
        $result = Invoke-AppVersionCheck -Row $rows[$i] -DefaultArchitecture $DefaultArchitecture -SearchMode $SearchMode -Sources $Sources
        if (-not $result) { continue }
        $results += $result

        $previous = $apps[$i].State.LatestVersion
        if (Update-AUPAppCheckState -App $apps[$i] -Result $result) {
            $newVersions++
            $detail = if ($previous) { "$previous -> $($result.LatestVersion) from $($result.Source)" } else { "$($result.LatestVersion) from $($result.Source)" }
            Write-AUPAudit -DataPath $Catalog.DataPath -Action 'NewVersion' -AppId $apps[$i].Id -Detail $detail
        }
    }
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

    $results = foreach ($app in $apps) {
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
        $result
    }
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

#region Status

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
            Enabled     = $app.Enabled
            Deployed    = $app.ConfigMgr.DeployedVersion
            Latest      = $app.State.LatestVersion
            Status      = $app.State.Status
            Source      = $app.State.LatestSource
            Downloaded  = $app.State.DownloadedVersion
            Packaged    = $app.State.PackagedVersion
            DaysPending = $days
            Overdue     = ($null -ne $days -and $days -ge $limit)
            LastChecked = $app.State.LastChecked
        }
    }
}

#endregion
