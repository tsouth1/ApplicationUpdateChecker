<#
.SYNOPSIS
    Downloads the installers for applications listed in an UpdatesRequired CSV.

.DESCRIPTION
    Reads the UpdatesRequired_<timestamp>.csv written by Get-AppVersions1.ps1 and downloads the
    installer for each row into <OutputDirectory>\<AppName>_<LatestVersion>.

    How each row is downloaded, based on its DownloadUrl:
      github.com/microsoft/winget-pkgs/tree/...   Reads <Id>.installer.yaml from that manifest folder
      winget:winget/<Id>                          Reads the community manifest for <Id> at LatestVersion
      winget:msstore/<Id>                         winget download from the msstore source
      http(s)://...                               Downloads the URL directly (Evergreen, GitHub, Scoop)

    From the installer manifest the script picks one installer, preferring -Architecture, then
    neutral, then x86; -Scope machine; en-US or no locale; and msi/wix over msix over exe types.
    The file is checked against InstallerSha256 and removed if the hash does not match.

    When no installer URL can be found or the download fails, the script falls back to
    winget download from the winget source, then the msstore source.

    Manifests are read from raw.githubusercontent.com, not the GitHub API, so the API rate limit
    does not apply.

    Writes DownloadLog_<timestamp>.csv to -OutputDirectory with the result for each row.

.PARAMETER CsvPath
    UpdatesRequired CSV. Defaults to the newest UpdatesRequired_*.csv in .\UpdateReports.

.PARAMETER OutputDirectory
    Folder that receives one subfolder per application. Defaults to .\Downloads

.PARAMETER Architecture
    Preferred installer architecture. Defaults to x64.

.PARAMETER Scope
    Preferred installer scope. Defaults to machine.

.PARAMETER Force
    Download again even when the application folder already contains files.

.PARAMETER SkipHashCheck
    Keep a manifest download whose SHA256 does not match InstallerSha256 instead of deleting it.
    The mismatch is still reported in the log and the Error column, and HashChecked is False.
    It does not apply to the winget download fallback, which always checks the hash.
    Use this only for vendors that replace files at a fixed URL.

.EXAMPLE
    .\Save-AppInstallers.ps1

.EXAMPLE
    .\Save-AppInstallers.ps1 -CsvPath .\UpdateReports\UpdatesRequired_20261022_1313.csv -Architecture x86

.NOTES
    Requires PowerShell 5.1 or later. The winget fallback needs winget 1.8 or later (winget download).
    msstore downloads require signing in with a Microsoft Entra ID account and may fail unattended.
    The logic lives in the AUP.Core and AUP.Download modules under AppUpdatePipeline\Modules,
    which must stay next to this script.
#>
[CmdletBinding()]
param(
    [string]$CsvPath,
    [string]$OutputDirectory = (Join-Path (Get-Location) 'Downloads'),
    [ValidateSet('x64', 'x86', 'arm64')]
    [string]$Architecture = 'x64',
    [ValidateSet('machine', 'user')]
    [string]$Scope = 'machine',
    [switch]$Force,
    [switch]$SkipHashCheck
)

# The logic lives in AppUpdatePipeline\Modules; this script keeps the original command line.
$moduleRoot = Join-Path $PSScriptRoot 'AppUpdatePipeline\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.Download\AUP.Download.psd1') -Force

if (-not $CsvPath) {
    $latest = Get-ChildItem -Path (Join-Path (Get-Location) 'UpdateReports') -Filter 'UpdatesRequired_*.csv' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    if (-not $latest) { throw 'No -CsvPath given and no UpdatesRequired_*.csv found in .\UpdateReports' }
    $CsvPath = $latest.FullName
}
if (-not (Test-Path $CsvPath)) { throw "CSV not found: $CsvPath" }

New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$stamp = Get-AUPTimestamp

$rows = @(Import-Csv -Path $CsvPath | Where-Object { $_.Application -and $_.LatestVersion })
Write-AUPLog "Downloading installers for $($rows.Count) application(s) from $CsvPath"

$results = foreach ($row in $rows) {
    Save-AppInstaller -Row $row -OutputDirectory $OutputDirectory -Architecture $Architecture -Scope $Scope -Force:$Force -SkipHashCheck:$SkipHashCheck
}

$results = @($results)
$logPath = Join-Path $OutputDirectory "DownloadLog_$stamp.csv"
$results | Export-Csv -Path $logPath -NoTypeInformation

$summary = ($results | Group-Object Status | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ' | '
Write-AUPLog "Done. $summary"
Write-AUPLog "Download log: $logPath"
