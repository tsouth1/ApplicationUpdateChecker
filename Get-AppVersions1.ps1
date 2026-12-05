<#
.SYNOPSIS
    Reports which third-party applications have a newer version available from the vendor.

.DESCRIPTION
    Builds a list of applications from a CSV file or from applications deployed in
    Configuration Manager (ConfigMgr), then looks up the latest version of each one.

    Sources (value for the Source column):
      Evergreen   Evergreen PowerShell module. Matched on AppName, or SourceId if supplied.
      Nevergreen  Nevergreen PowerShell module. Matched on AppName, or SourceId if supplied.
      WinGet      Windows Package Manager default source (cdn.winget.microsoft.com).
                  SourceId = package identifier, e.g. Google.Chrome
      MSStore     Windows Package Manager msstore source. SourceId = Store product ID.
      WinGetRepo  Community repository on GitHub (microsoft/winget-pkgs), read via the GitHub API.
                  SourceId = package identifier, e.g. Google.Chrome
      Chocolatey  Chocolatey community feed, queried directly (choco is not needed).
                  SourceId = package id, e.g. googlechrome
      GitHub      Latest non-prerelease GitHub release. SourceId = owner/repo, e.g. microsoft/terminal
      Scoop       Scoop buckets (main, extras, versions). SourceId = app or bucket/app,
                  e.g. git or extras/notepad2

    When Source is blank the script tries Evergreen and Nevergreen by name. If SourceId is
    also supplied it adds other sources based on its format: owner/repo goes to GitHub, a dotted
    identifier goes to WinGet and WinGetRepo, and a plain name goes to Chocolatey. Scoop and
    MSStore are never tried automatically; set Source explicitly for those.

    Rows with a blank Publisher, or a Publisher matching *lear*, are skipped (status Skipped)
    unless the row already has Source or SourceId filled in.

    For other rows with a blank SourceId, the script searches the WinGet source by name
    (winget search --name) and stores the best match in a WinGetId column. A match is kept
    when the cleaned-up AppName equals the package name, or when the package name starts with
    it and the package Id matches the Publisher. WinGet and WinGetRepo use WinGetId when
    SourceId is blank. The mapped list is written to MappedImport_<timestamp>.csv so matches
    can be reviewed and corrected; rows that already have a WinGetId are not searched again.

    When Evergreen is in use, the same rows are also matched against the Evergreen catalog
    (Find-EvergreenApp) by Name, e.g. GoogleChrome, or Application, e.g. Google Chrome Enterprise.
    The match is stored in an EvergreenName column, which Evergreen uses in place of AppName.
    Rows that already have an EvergreenName are not matched again.

    When Chocolatey is requested (in -Sources or a row's Source), rows that neither lookup
    matched are searched on the Chocolatey community feed and the match is stored in a
    ChocolateyId column. Requests are spaced 500 ms apart to respect the feed's rate limits.
    Use -NoIdLookup to turn off all three lookups.

    -SearchMode FirstMatch (default) returns the first source that answers.
    -SearchMode Highest queries every applicable source and reports the highest version.
    The Candidates column shows what each source returned.

    Outputs written to -OutputDirectory:
      UpdateStatus_<timestamp>.csv    every application and its status
      UpdatesRequired_<timestamp>.csv applications that need an update only
      UpdateReport_<timestamp>.html   summary with the update list and items needing review
      MappedImport_<timestamp>.csv    input rows with WinGetId and IdMatch (when lookup ran)

    With -FromSccm the script only reads from ConfigMgr. It writes an import CSV you can edit
    (fill in Source and SourceId for apps that did not map) and re-run with -CsvPath.

.PARAMETER CsvPath
    CSV describing the applications. Columns:
      AppName          (required) Display name, or Evergreen/Nevergreen name when Source is one of those
      Publisher        (optional) Informational only
      InstalledVersion (optional) Version currently deployed. Blank results in status Unknown
      Source           (optional) One of the source names above. Blank = automatic
      SourceId         (optional) Identifier for the chosen source (see above)
      Architecture     (optional) x64 | x86 | arm64. Defaults to -DefaultArchitecture
      Type             (optional) Evergreen/Nevergreen type filter, e.g. msi, exe, msix
      Channel          (optional) Evergreen/Nevergreen channel filter, e.g. stable
      WinGetId         (optional) WinGet identifier found by the automatic lookup
      EvergreenName    (optional) Evergreen app name found by the automatic lookup
      ChocolateyId     (optional) Chocolatey package id found by the automatic lookup

.PARAMETER FromSccm
    Read applications targeted by deployments in ConfigMgr. Requires the console on this machine.

.PARAMETER SiteCode
    ConfigMgr site code, e.g. PS1. Required with -FromSccm.

.PARAMETER SiteServer
    ConfigMgr site server FQDN. Required with -FromSccm.

.PARAMETER OutputDirectory
    Folder for reports. Defaults to .\UpdateReports

.PARAMETER DefaultArchitecture
    Architecture used when a row does not specify one. Defaults to x64.

.PARAMETER SearchMode
    FirstMatch (default) or Highest. See DESCRIPTION.

.PARAMETER Sources
    One or more source names to try, in the order given, for rows whose Source column is blank.
    Example: -Sources GitHub,Scoop,WinGetRepo. A row's own Source value always takes precedence.
    Each source needs its identifier: SourceId for WinGet, WinGetRepo, Chocolatey, GitHub and Scoop,
    or AppName/SourceId for Evergreen and Nevergreen. Rows missing that identifier are recorded
    in the Error column. When -Sources is omitted, the automatic selection described above applies.

.PARAMETER NoIdLookup
    Do not look up WinGet ids, Evergreen names or Chocolatey ids for rows with a blank SourceId.

.EXAMPLE
    .\Get-ThirdPartyUpdateReport.ps1 -CsvPath .\apps-sample.csv

.EXAMPLE
    .\Get-ThirdPartyUpdateReport.ps1 -CsvPath .\apps-sample.csv -SearchMode Highest

.EXAMPLE
    .\Get-ThirdPartyUpdateReport.ps1 -CsvPath .\apps-sample.csv -Sources Evergreen,WinGetRepo,GitHub -SearchMode Highest

.EXAMPLE
    .\Get-ThirdPartyUpdateReport.ps1 -FromSccm -SiteCode PS1 -SiteServer cm01.contoso.local

.NOTES
    Requires PowerShell 5.1 or later.
    Before checking, the script prepares what the sources in use need: it installs the Evergreen
    and Nevergreen modules from PSGallery when missing (CurrentUser scope, or AllUsers when
    elevated), imports them, and runs Update-Evergreen to refresh Evergreen's app definitions.
    It warns when winget (App Installer) or GITHUB_TOKEN are missing but needed.
    GitHub-based sources (GitHub, WinGetRepo, Scoop) are rate-limited to about 60 unauthenticated
    requests per hour. Set the GITHUB_TOKEN environment variable to raise the limit.
    The logic lives in the AUP.Core, AUP.Sources and AUP.ConfigMgr modules under
    AppUpdatePipeline\Modules, which must stay next to this script.
#>
[CmdletBinding()]
param(
    [string]$CsvPath,
    [switch]$FromSccm,
    [string]$SiteCode,
    [string]$SiteServer,
    [string]$OutputDirectory = (Join-Path (Get-Location) 'UpdateReports'),
    [ValidateSet('x64', 'x86', 'arm64')]
    [string]$DefaultArchitecture = 'x64',
    [ValidateSet('FirstMatch', 'Highest')]
    [string]$SearchMode = 'FirstMatch',
    [ValidateSet('Evergreen', 'Nevergreen', 'WinGet', 'MSStore', 'WinGetRepo', 'Chocolatey', 'GitHub', 'Scoop', 'Web')]
    [string[]]$Sources,
    [switch]$NoIdLookup
)

# The logic lives in AppUpdatePipeline\Modules; this script keeps the original command line.
$moduleRoot = Join-Path $PSScriptRoot 'AppUpdatePipeline\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.Sources\AUP.Sources.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.ConfigMgr\AUP.ConfigMgr.psd1') -Force

if ([bool]$CsvPath -eq [bool]$FromSccm) {
    throw 'Specify either -CsvPath or -FromSccm (with -SiteCode and -SiteServer), not both.'
}
if ($FromSccm -and (-not $SiteCode -or -not $SiteServer)) {
    throw '-FromSccm requires -SiteCode and -SiteServer.'
}
if ($CsvPath -and -not (Test-Path $CsvPath)) {
    throw "CSV not found: $CsvPath"
}

New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$stamp = Get-AUPTimestamp

if ($FromSccm) {
    Write-AUPLog "Reading deployed applications from ConfigMgr site $SiteCode ($SiteServer)"
    $rows = @(Get-SccmDeployedApplications -SiteCode $SiteCode -SiteServer $SiteServer)

    $importPath = Join-Path $OutputDirectory "SccmImport_$stamp.csv"
    $rows | Export-Csv -Path $importPath -NoTypeInformation
    Write-AUPLog "Import list written to $importPath. Fill in Source and SourceId for unmapped apps, then re-run with -CsvPath."
}
else {
    Write-AUPLog "Reading application list from $CsvPath"
    $rows = @(Import-Csv -Path $CsvPath)
}

$usedSources = Get-UsedSources -Rows $rows -Sources $Sources -NoIdLookup $NoIdLookup.IsPresent
Write-AUPLog "Checking prerequisites for: $($usedSources -join ', ')"
Initialize-Prerequisites -UsedSources $usedSources -IdLookup (-not $NoIdLookup)

Initialize-LookupColumns -Rows $rows

if (-not $NoIdLookup) {
    Invoke-IdLookup -Rows $rows -UsedSources $usedSources -Sources $Sources

    $mappedPath = Join-Path $OutputDirectory "MappedImport_$stamp.csv"
    $rows | Export-Csv -Path $mappedPath -NoTypeInformation
    Write-AUPLog "Mapped list written to $mappedPath"
}

Write-AUPLog "Checking $($rows.Count) application(s) using $SearchMode mode"

$results = foreach ($row in $rows) {
    Invoke-AppVersionCheck -Row $row -DefaultArchitecture $DefaultArchitecture -SearchMode $SearchMode -Sources $Sources
}

$report = Export-UpdateReport -Results $results -OutputDirectory $OutputDirectory -Stamp $stamp -SearchMode $SearchMode

Write-AUPLog "Done. $($report.UpdateCount) update(s) required, $($report.ReviewCount) item(s) need review, $($report.SkippedCount) skipped."
Write-AUPLog "Full status:      $($report.StatusCsv)"
Write-AUPLog "Updates required: $($report.UpdatesCsv)"
Write-AUPLog "HTML report:      $($report.HtmlReport)"
