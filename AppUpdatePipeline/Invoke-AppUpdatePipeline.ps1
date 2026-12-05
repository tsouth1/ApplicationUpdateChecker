<#
.SYNOPSIS
    Runs AppUpdatePipeline stages against the application catalog.

.DESCRIPTION
    The catalog (catalog.json in the data folder) keeps every application, its lookup ids, the
    version deployed in ConfigMgr, and its state: latest version, download and packaging.
    Each stage reads and updates it, so results carry over between runs.

    Stages (run in this order, whatever order they are given in):
      Import    Merges apps from -CsvPath or -FromSccm into the catalog. Blank CSV values never
                clear what the catalog has. -CsvPath accepts the Get-AppVersions1.ps1 input CSV,
                its MappedImport or UpdateStatus output, or a CSV from -Stage Export.
      Check     Looks up the latest version of each enabled app. Automatic WinGet, Evergreen and
                Chocolatey id matches are stored in the catalog, so later runs reuse them.
                Writes UpdateStatus, UpdatesRequired and UpdateReport files to the report folder.
      Cve       Looks up the CVEs of each app's deployed and latest version (NVD, with CVEDB as
                fallback), with CVSS, EPSS and CISA's Known Exploited list, from the app's CPE
                name (set by hand, by CSV, or from the bundled seed data). Writes
                CveReport_<timestamp>.csv. Store an NVD_API_KEY with Set-AUPSecret for speed.
      Download  Downloads installers for apps with an update that is not downloaded yet.
                Writes DownloadLog_<timestamp>.csv to the report folder.
      Scan      Checks the Authenticode signature of each downloaded installer. A changed signer
                or an invalid signature blocks packaging; an unsigned installer is flagged for
                review. The first valid signer seen becomes the app's trusted signer.
      Ignore    Puts the apps named with -AppName on the ignore list (ignore.json in the data
                folder), with an optional -Reason. Ignored apps stay in the catalog but are
                hidden, skipped by every stage and not added again by imports. The list matches
                the name without its version, so later versions of the app stay ignored.
      Unignore  Takes the apps named with -AppName off the ignore list.
      Override  Accepts a blocked or flagged installer after an operator has checked it.
                Needs -AppName (one app) and -Reason. Applies to that exact file only.
      Analyze   Works out the installer type, silent switches, uninstall method and detection.
                Self-extractors are unpacked with 7-Zip.
      Approve   Confirms the analysed switches, uninstall and detection of an EXE installer.
                Needs -AppName. EXE installers are packaged only after this; MSI need no approval.
      Package   Builds a package folder for each downloaded update in the package folder:
                plain msiexec wrappers for MSI, PSAppDeployToolkit 4 for EXE (or as the app's
                recipe says), with Files\, Detect-Application.ps1, stage-manifest.json and
                icon.png, then dry-checks it. Writes PackageLog_<timestamp>.csv.
      LabTest   Pre-tests packages on the lab VMs in settings (LabVms; -LabVm to pick some):
                copies the package over WinRM or SSH, installs, detects, uninstalls, detects.
                Leaves the VM as it was. Apps already lab-tested at the packaged version are
                skipped unless named with -AppName.
      Connectivity  Tests every host the tool uses (version sources, CVE data, driver and BIOS
                catalogs, and the download hosts of the apps in the catalog) as the account
                running it, and writes Connectivity_<timestamp>.csv. Changes nothing.
      TestSite  Checks the ConfigMgr settings: site, content share (reachable, writable, readable
                by the site server), DP group, test and promote collections. Changes nothing.
      Publish   Copies each new package to ContentShare (folder from ContentFolderPattern,
                verified by SHA256), creates the application (name from AppNameTemplate) with a
                Script deployment type and detection, and distributes it to
                DistributionPointGroup. Existing applications are never changed.
                Writes PublishLog_<timestamp>.csv. With SupersedenceMode Automatic the new
                application also supersedes the previous one.
      Supersede Makes the published application of one app (-AppName) supersede the version
                before it, or -Supersedes '<application name>'. -UninstallPrevious removes the
                old version first.
      Test      Tests published apps on TestCollection: deploys Required, waits until every
                device has installed it, then deploys an uninstall and waits until it is gone,
                then removes the test deployments. Polls for up to -WaitMinutes (TestWaitMinutes);
                a test still running is picked up by the next run. Any device error fails it.
      Promote   Deploys apps named in -AppName whose test passed to PromoteCollection
                (PromotePurpose: Available or Required).
      Remind    Optional. Mails one digest of the apps whose update has been pending for their
                review period (and, with ReminderIncludeKev, apps with a known exploited CVE)
                to ReminderTo through SmtpServer; each app at most once per review period.
                With no SmtpServer it is skipped with a log line; a relay error is a warning.
                -ReminderPreview <file.html> writes the mail instead of sending it.
                Register-AUPReminderTask schedules a daily Check, Cve, Remind run.
      Export    Writes the catalog as an editable CSV to -ExportPath, for re-import.
      Status    Shows one line per app: deployed, latest, downloaded, scan, packaged, overdue.

    Data folder: -DataPath, else $env:AUP_DATA, else the folder chosen with
    Set-AUPDefaultDataPath (per user), else AppUpdatePipeline\Data.

    Shared mode (a data folder on a file share used by several people):
      - Stages that change the catalog hold catalog.lock for the whole run; another user's
        run fails at once naming the holder (or waits -LockWaitSeconds).
      - Roles come from settings AdminGroups and OperatorGroups (AD groups). Viewers may run
        Status and Export; Operators also Import, Check, Download, Scan, Analyze, Package,
        LabTest, TestSite and Test; Admins also Approve, Override, Publish, Supersede,
        Promote and settings changes. With no groups set everyone is Admin.
      - Per-user keys (GITHUB_TOKEN, NVD_API_KEY) set with Set-AUPSecret are loaded for the run.
    Defaults come from settings.json in the data folder; parameters given here override them.
    -SiteCode and -SiteServer given with -FromSccm are saved to settings.json for later runs.

.PARAMETER Stage
    One or more of Import, Check, Download, Scan, Override, Analyze, Approve, Package, Export,
    Status.

.PARAMETER AppFilter
    Limits every stage to apps whose Id or name matches (wildcards allowed), like a filter:
    unlike -AppName, apps that are up to date or already done are still skipped. The window
    passes the apps visible in its filtered grid this way.

.PARAMETER AppName
    Limits the stages to apps whose Id or name matches (wildcards allowed). With Download and
    Package, a named app is processed even when it is not marked UpdateAvailable. Override and
    Approve need it, and it must match exactly one app.

.PARAMETER Reason
    Why the scan result is overridden; recorded in the catalog and the audit log.

.PARAMETER LabVm
    With LabTest: the lab VMs to use, by Name or "Name:Transport" (default: every entry in LabVms).

.PARAMETER WaitMinutes
    With Test: how long to poll before leaving running tests for the next run.

.PARAMETER LockWaitSeconds
    How long to wait when another user's run holds the catalog lock (default: fail at once,
    naming the holder).

.PARAMETER BreakLock
    Takes the catalog lock even when another run holds it (Admin role). A lock whose run died
    is taken over automatically after LockStaleMinutes.

.PARAMETER Supersedes
    With Supersede: the ConfigMgr application to supersede, when it is not the previous
    version this tool published or the application the app was imported from.

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Import -CsvPath .\apps.csv

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Import, Check, Download, Status -FromSccm -SiteCode PS1 -SiteServer cm01.contoso.local

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Check, Status -SearchMode Highest -Sources WinGet, WinGetRepo

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Download -AppName '7-Zip*' -Force

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Scan, Analyze, Package, Status
    Scans, analyses and packages every downloaded update. EXE installers wait for approval.

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Approve, Package -AppName winmerge

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Override, Package -AppName 7-zip -Reason 'Unsigned upstream; hash matches the winget manifest'

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage TestSite, Publish, Status

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Supersede -AppName 7-zip -UninstallPrevious

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage LabTest, Publish, Test, Status -AppName putty

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Promote -AppName putty

.NOTES
    Publishing needs the ConfigMgr console on this machine and the ConfigMgr settings in
    settings.json (SiteCode, SiteServer, ContentShare, DistributionPointGroup, ...).
    Requires PowerShell 5.1 or later. Prerequisites are those of Get-AppVersions1.ps1 and
    Save-AppInstallers.ps1. PSADT packages need the PSAppDeployToolkit module (installed from
    PSGallery when missing). Self-extracting installers need 7-Zip.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Connectivity', 'Import', 'Ignore', 'Unignore', 'Check', 'Cve', 'Download', 'Scan', 'Override', 'Analyze', 'Approve', 'Package', 'LabTest', 'TestSite', 'Publish', 'Supersede', 'Test', 'Promote', 'Remind', 'Export', 'Status')]
    [string[]]$Stage,

    [string]$DataPath,

    # Import
    [string]$CsvPath,
    [switch]$FromSccm,
    [string]$SiteCode,
    [string]$SiteServer,

    # Check, Download, Status
    [string[]]$AppName,
    # Limits the run to these apps without naming them (up-to-date apps are still skipped)
    [string[]]$AppFilter,
    [ValidateSet('FirstMatch', 'Highest')]
    [string]$SearchMode,
    [ValidateSet('Evergreen', 'Nevergreen', 'WinGet', 'MSStore', 'WinGetRepo', 'Chocolatey', 'GitHub', 'Scoop', 'Web')]
    [string[]]$Sources,
    [switch]$NoIdLookup,
    [ValidateSet('x64', 'x86', 'arm64')]
    [string]$Architecture,
    [ValidateSet('machine', 'user')]
    [string]$Scope,
    [switch]$Force,
    [switch]$SkipHashCheck,

    # Override, Ignore
    [string]$Reason,

    # LabTest, Test
    [string[]]$LabVm,
    [int]$WaitMinutes = -1,

    # Supersede
    [string]$Supersedes,
    [switch]$UninstallPrevious,

    # Export
    [string]$ExportPath,

    # Remind
    [string]$ReminderPreview,

    # Shared mode
    [int]$LockWaitSeconds = 0,
    [switch]$BreakLock
)

if ($PSVersionTable.PSEdition -ne 'Desktop') {
    Write-Warning 'AppUpdatePipeline is built and tested for Windows PowerShell 5.1 (powershell.exe); the ConfigMgr console module also needs it. Run it with powershell.exe.'
}

$moduleRoot = Join-Path $PSScriptRoot 'Modules'
# AUP.Shared before AUP.Catalog, so both use the same lock state
foreach ($name in 'AUP.Core', 'AUP.Shared', 'AUP.Sources', 'AUP.Download', 'AUP.ConfigMgr', 'AUP.Security', 'AUP.Analysis', 'AUP.Package', 'AUP.Test', 'AUP.Vulnerability', 'AUP.Notify', 'AUP.Catalog') {
    Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force
}

$settings = Get-AUPSettings -DataPath $DataPath

Set-AUPRetryPolicy -Count $settings.RetryCount -DelaySeconds $settings.RetryDelaySeconds

# Role: stages the user's AD groups do not allow stop here, before anything changes
$userRole = Get-AUPUserRole -Settings $settings
$roleText = if ($userRole.Configured) { "$($userRole.Role)$(if ($userRole.Group) { " via $($userRole.Group)" })" } else { 'Admin (no role groups set)' }
Write-AUPLog "User: $($userRole.User), role $roleText"
Assert-AUPRole -UserRole $userRole -Stage $(if ($BreakLock) { @($Stage) + 'BreakLock' } else { $Stage })

# Per-user keys (GITHUB_TOKEN, NVD_API_KEY) stored with Set-AUPSecret
$loadedSecrets = @(Import-AUPSecrets)
if ($loadedSecrets) { Write-AUPLog "Loaded your stored key(s): $($loadedSecrets -join ', ')" }

# Stages that change the catalog hold the data folder's lock for the whole run
$writesCatalog = @($Stage | Where-Object { $_ -notin 'Status', 'Export', 'TestSite', 'Connectivity' }).Count -gt 0
if ($writesCatalog) {
    $lock = Enter-AUPLock -DataPath $settings.DataPath -Purpose ($Stage -join ', ') -WaitSeconds $LockWaitSeconds `
        -StaleMinutes $settings.LockStaleMinutes -Break:$BreakLock
    if ($lock.TookOver) {
        $how = if ($BreakLock) { 'Broke' } else { 'Took over stale' }
        Write-AUPLog "$how lock of $(Format-AUPLockInfo $lock.TookOver)" 'WARN'
        Write-AUPAudit -DataPath $settings.DataPath -Action 'LockTakeover' -Detail "$how lock of $(Format-AUPLockInfo $lock.TookOver)"
    }
}

try {
$catalog = Get-AUPCatalog -DataPath $settings.DataPath
Write-AUPLog "Data folder: $($settings.DataPath) ($($catalog.Apps.Count) app(s) in the catalog)"
if ($AppFilter) {
    $inScope = Set-AUPCatalogScope -Catalog $catalog -AppFilter $AppFilter
    Write-AUPLog "Limited to $inScope app(s) by -AppFilter"
    if (-not $inScope) { throw '-AppFilter matches no app in the catalog.' }
}

# Parameters override settings.json
$effective = @{
    SearchMode    = if ($SearchMode) { $SearchMode } else { $settings.SearchMode }
    Sources       = if ($Sources) { $Sources } else { @($settings.Sources) }
    NoIdLookup    = $NoIdLookup.IsPresent -or [bool]$settings.NoIdLookup
    Architecture  = if ($Architecture) { $Architecture } else { $settings.DefaultArchitecture }
    Scope         = if ($Scope) { $Scope } else { $settings.Scope }
    SkipHashCheck = $SkipHashCheck.IsPresent -or [bool]$settings.SkipHashCheck
}

function Get-SingleApp {
    # Override and Approve act on one app, named exactly enough to match only it
    param([string]$StageName)
    if (-not $AppName) { throw "$StageName needs -AppName for the app to act on." }
    $matched = @(Get-AUPCatalogApp -Catalog $catalog -Name $AppName)
    if ($matched.Count -ne 1) { throw "$StageName needs -AppName to match exactly one app; it matches $($matched.Count)." }
    return $matched[0]
}

# Check that the single-app stages have what they need before any stage runs
foreach ($name in 'Ignore', 'Unignore') {
    if ($name -in $Stage -and -not $AppName) { throw "$name needs -AppName for the apps to act on." }
}
if ('Override' -in $Stage) {
    if (-not $Reason) { throw 'Override needs -Reason.' }
    [void](Get-SingleApp 'Override')
}
if ('Approve' -in $Stage) { [void](Get-SingleApp 'Approve') }
if ('Supersede' -in $Stage) { [void](Get-SingleApp 'Supersede') }
if ('Promote' -in $Stage -and -not $AppName) { throw 'Promote needs -AppName for the apps to promote.' }

$order = 'Connectivity', 'Import', 'Ignore', 'Unignore', 'Check', 'Cve', 'Download', 'Scan', 'Override', 'Analyze', 'Approve', 'Package', 'LabTest', 'TestSite', 'Publish', 'Supersede', 'Test', 'Promote', 'Remind', 'Export', 'Status'
foreach ($current in ($order | Where-Object { $_ -in $Stage })) {
    Write-AUPLog "=== $current ==="
    switch ($current) {
        'Import' {
            if ([bool]$CsvPath -eq [bool]$FromSccm) { throw 'Import needs either -CsvPath or -FromSccm, not both.' }

            if ($CsvPath) {
                if (-not (Test-Path $CsvPath)) { throw "CSV not found: $CsvPath" }
                $rows = @(Import-Csv -Path $CsvPath)
                $summary = Import-AUPCatalogRows -Catalog $catalog -Rows $rows -Origin Csv -Label (Split-Path -Leaf $CsvPath)
            }
            else {
                $site = if ($SiteCode) { $SiteCode } else { $settings.SiteCode }
                $server = if ($SiteServer) { $SiteServer } else { $settings.SiteServer }
                if (-not $site -or -not $server) { throw '-FromSccm needs -SiteCode and -SiteServer (or SiteCode and SiteServer in settings.json).' }

                Write-AUPLog "Reading deployed applications from ConfigMgr site $site ($server)"
                $rows = @(Get-SccmDeployedApplications -SiteCode $site -SiteServer $server)
                $summary = Import-AUPCatalogRows -Catalog $catalog -Rows $rows -Origin ConfigMgr -Label $site

                if ($site -ne $settings.SiteCode -or $server -ne $settings.SiteServer) {
                    $settings.SiteCode = $site
                    $settings.SiteServer = $server
                    Save-AUPSettings $settings
                    Write-AUPLog "Saved site $site ($server) to settings.json"
                }
            }
            Save-AUPCatalog $catalog
            Write-AUPLog "Import done. $($summary.Added) added, $($summary.Updated) updated, $($summary.Unchanged) unchanged, $($summary.Ignored) not added (excluded)$(if ($summary.ExcludeChanges) { "; Exclude column changed $($summary.ExcludeChanges) exclusion(s)" }). $($catalog.Apps.Count) app(s) in the catalog."
        }
        'Check' {
            $check = Invoke-AUPCatalogCheck -Catalog $catalog -AppName $AppName -DefaultArchitecture $effective.Architecture `
                -SearchMode $effective.SearchMode -Sources $effective.Sources -NoIdLookup:$effective.NoIdLookup -ReportDirectory $settings.ReportRoot
            if ($check -and $check.Report) {
                Write-AUPLog "Full status:      $($check.Report.StatusCsv)"
                Write-AUPLog "Updates required: $($check.Report.UpdatesCsv)"
                Write-AUPLog "HTML report:      $($check.Report.HtmlReport)"
            }
        }
        'Download' {
            [void](Invoke-AUPCatalogDownload -Catalog $catalog -AppName $AppName -OutputDirectory $settings.DownloadRoot `
                -Architecture $effective.Architecture -Scope $effective.Scope -Force:$Force -SkipHashCheck:$effective.SkipHashCheck `
                -ReportDirectory $settings.ReportRoot)
        }
        'Cve' {
            $rows = @(Invoke-AUPCatalogCve -Catalog $catalog -AppName $AppName -CacheHours $settings.CveCacheHours -ReportDirectory $settings.ReportRoot)
            if ($rows) { $rows | Format-Table Id, Deployed, Latest, Status, CVEs, Fixed, Remain, MaxCvss, MaxEpss, Kev, KevIds -AutoSize | Out-String -Width 250 }
        }
        'Scan' {
            [void](Invoke-AUPCatalogScan -Catalog $catalog -AppName $AppName)
        }
        { $_ -in 'Ignore', 'Unignore' } {
            $apps = @(Get-AUPCatalogApp -Catalog $catalog -Name $AppName)
            if (-not $apps) { throw "${current}: no app matches -AppName $($AppName -join ', ')." }
            $count = Set-AUPAppIgnored -Catalog $catalog -Id @($apps | ForEach-Object { $_.Id }) -Ignored ($current -eq 'Ignore') -Reason $Reason
            Write-AUPLog "${current}: $count of $($apps.Count) app(s) changed ($(($apps | ForEach-Object { $_.AppName }) -join ', '))"
        }
        'Override' {
            $app = Get-SingleApp 'Override'
            [void](Set-AUPScanOverride -Catalog $catalog -Id $app.Id -Reason $Reason)
            Save-AUPCatalog $catalog
            Write-AUPLog "Scan result for $($app.AppName) overridden: $($app.Security.Reason)"
        }
        'Analyze' {
            [void](Invoke-AUPCatalogAnalyze -Catalog $catalog -AppName $AppName -SevenZipPath $settings.SevenZipPath `
                -Architecture $effective.Architecture -Scope $effective.Scope)
        }
        'Approve' {
            $app = Get-SingleApp 'Approve'
            $spec = Approve-AUPAppSwitches -Catalog $catalog -Id $app.Id
            Save-AUPCatalog $catalog
            Write-AUPLog "Confirmed for $($app.AppName): $($spec.Type), install '$($spec.InstallArgs)', uninstall $($spec.UninstallMethod) '$($spec.UninstallArgs)$($spec.UninstallCommand)', detection $($spec.Detection | ConvertTo-Json -Compress -Depth 4)"
        }
        'Package' {
            [void](Invoke-AUPCatalogPackage -Catalog $catalog -AppName $AppName -PackageRoot $settings.PackageRoot `
                -SevenZipPath $settings.SevenZipPath -Architecture $effective.Architecture -Scope $effective.Scope -Force:$Force `
                -ReportDirectory $settings.ReportRoot)
        }
        'LabTest' {
            $rows = @(Invoke-AUPCatalogLabTest -Catalog $catalog -Settings $settings -AppName $AppName -Vm $LabVm)
            if ($rows) { $rows | Format-Table Id, Version, Vm, Transport, Status, Reason -AutoSize | Out-String -Width 250 }
        }
        'Connectivity' {
            $connectivity = Test-AUPConnectivity -Catalog $catalog
            Write-AUPLog "Account: $($connectivity.Account); winget program: $($connectivity.WinGet); Windows SQLite (winget index): $(if ($connectivity.Sqlite) { 'present' } else { 'MISSING' })"
            $connectivity.Rows | Format-Table Result, Area, Name, Status, Detail, Issuer, Proxy, Seconds -AutoSize | Out-String -Width 300
            New-Item -ItemType Directory -Force -Path $settings.ReportRoot | Out-Null
            $report = Join-Path $settings.ReportRoot "Connectivity_$(Get-AUPTimestamp).csv"
            $connectivity.Rows | Export-Csv -Path $report -NoTypeInformation
            $failed = @($connectivity.Rows | Where-Object { $_.Result -ne 'OK' })
            if ($connectivity.Inspection) { Write-AUPLog "Most hosts present certificates issued by '$($connectivity.Inspection)': the connection is probably TLS-inspected by a proxy. The Microsoft Store source pins its certificate and fails under inspection." 'WARN' }
            if ($failed) { Write-AUPLog "$($failed.Count) of $($connectivity.Rows.Count) host(s) failed for this account: $(($failed | ForEach-Object { $_.Host }) -join ', '). Report: $report" 'WARN' }
            else { Write-AUPLog "All $($connectivity.Rows.Count) hosts are reachable for this account. Report: $report" }
        }
        'TestSite' {
            $checks = @(Test-AUPCMEnvironment -Settings $settings)
            $checks | Format-Table Check, Ok, Detail -AutoSize | Out-String -Width 250
            $failed = @($checks | Where-Object { -not $_.Ok })
            if ($failed) { Write-AUPLog "$($failed.Count) check(s) failed: $(($failed | ForEach-Object { $_.Check }) -join ', ')" 'WARN' }
            else { Write-AUPLog 'All ConfigMgr checks passed.' }
        }
        'Publish' {
            [void](Invoke-AUPCatalogPublish -Catalog $catalog -Settings $settings -AppName $AppName -Architecture $effective.Architecture `
                -Force:$Force -ReportDirectory $settings.ReportRoot)
        }
        'Supersede' {
            $app = Get-SingleApp 'Supersede'
            [void](Set-AUPCatalogSupersedence -App $app -Settings $settings -DataPath $catalog.DataPath -Supersedes $Supersedes -Uninstall:$UninstallPrevious)
            Save-AUPCatalog $catalog
        }
        'Test' {
            $rows = @(Invoke-AUPCatalogTest -Catalog $catalog -Settings $settings -AppName $AppName -WaitMinutes $WaitMinutes -Force:$Force)
            if ($rows) { $rows | Format-Table Id, Name, Status, Phase, Devices, Reason -AutoSize -Wrap | Out-String -Width 250 }
        }
        'Promote' {
            $rows = @(Invoke-AUPCatalogPromote -Catalog $catalog -Settings $settings -AppName $AppName)
            if ($rows) { $rows | Format-Table Id, Name, Status, Reason -AutoSize | Out-String -Width 250 }
        }
        'Remind' {
            [void](Invoke-AUPCatalogRemind -Catalog $catalog -Settings $settings -AppName $AppName -PreviewPath $ReminderPreview)
        }
        'Export' {
            $path = if ($ExportPath) { $ExportPath } else { Join-Path $settings.ReportRoot "CatalogExport_$(Get-AUPTimestamp).csv" }
            $folder = Split-Path -Parent ([IO.Path]::GetFullPath($path))
            New-Item -ItemType Directory -Force -Path $folder | Out-Null
            Export-AUPCatalogCsv -Catalog $catalog -Path $path
            Write-AUPLog "Catalog exported to $path"
        }
        'Status' {
            $statusRows = @(Get-AUPCatalogStatus -Catalog $catalog -AppName $AppName -ReviewEveryDays $settings.ReviewEveryDays)
            $hidden = @($statusRows | Where-Object { $_.Ignored }).Count
            if ($hidden) { Write-AUPLog "$hidden ignored app(s) not shown (ignore.json; -Stage Unignore to bring one back)" }
            $statusRows | Where-Object { -not $_.Ignored } |
                Format-Table Id, Deployed, Latest, Status, CVEs, MaxCvss, KEV, Scan, Installer, Approval, Packaged, Published, Lab, Test, Promoted, DaysPending, Overdue -AutoSize |
                Out-String -Width 250
        }
    }
}
}
finally {
    # Also runs when the run fails or is stopped (Ctrl+C, Cancel in the window)
    Exit-AUPLock
}
