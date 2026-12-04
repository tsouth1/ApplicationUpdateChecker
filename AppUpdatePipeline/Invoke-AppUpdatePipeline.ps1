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
      Download  Downloads installers for apps with an update that is not downloaded yet.
                Writes DownloadLog_<timestamp>.csv to the report folder.
      Export    Writes the catalog as an editable CSV to -ExportPath, for re-import.
      Status    Shows one line per app: deployed, latest, downloaded, days pending, overdue.

    Data folder: -DataPath, else $env:AUP_DATA, else AppUpdatePipeline\Data.
    Defaults come from settings.json in the data folder; parameters given here override them.
    -SiteCode and -SiteServer given with -FromSccm are saved to settings.json for later runs.

.PARAMETER Stage
    One or more of Import, Check, Download, Export, Status.

.PARAMETER AppName
    Limits Check, Download and Status to apps whose Id or name matches (wildcards allowed).
    With Download, a named app is downloaded even when it is not marked UpdateAvailable.

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Import -CsvPath .\apps.csv

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Import, Check, Download, Status -FromSccm -SiteCode PS1 -SiteServer cm01.contoso.local

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Check, Status -SearchMode Highest -Sources WinGet, WinGetRepo

.EXAMPLE
    .\Invoke-AppUpdatePipeline.ps1 -Stage Download -AppName '7-Zip*' -Force

.NOTES
    Requires PowerShell 5.1 or later. Prerequisites are those of Get-AppVersions1.ps1 and
    Save-AppInstallers.ps1.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Import', 'Check', 'Download', 'Export', 'Status')]
    [string[]]$Stage,

    [string]$DataPath,

    # Import
    [string]$CsvPath,
    [switch]$FromSccm,
    [string]$SiteCode,
    [string]$SiteServer,

    # Check, Download, Status
    [string[]]$AppName,
    [ValidateSet('FirstMatch', 'Highest')]
    [string]$SearchMode,
    [ValidateSet('Evergreen', 'Nevergreen', 'WinGet', 'MSStore', 'WinGetRepo', 'Chocolatey', 'GitHub', 'Scoop')]
    [string[]]$Sources,
    [switch]$NoIdLookup,
    [ValidateSet('x64', 'x86', 'arm64')]
    [string]$Architecture,
    [ValidateSet('machine', 'user')]
    [string]$Scope,
    [switch]$Force,
    [switch]$SkipHashCheck,

    # Export
    [string]$ExportPath
)

$moduleRoot = Join-Path $PSScriptRoot 'Modules'
foreach ($name in 'AUP.Core', 'AUP.Sources', 'AUP.Download', 'AUP.ConfigMgr', 'AUP.Catalog') {
    Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force
}

$settings = Get-AUPSettings -DataPath $DataPath
$catalog = Get-AUPCatalog -DataPath $settings.DataPath
Write-AUPLog "Data folder: $($settings.DataPath) ($($catalog.Apps.Count) app(s) in the catalog)"

# Parameters override settings.json
$effective = @{
    SearchMode    = if ($SearchMode) { $SearchMode } else { $settings.SearchMode }
    Sources       = if ($Sources) { $Sources } else { @($settings.Sources) }
    NoIdLookup    = $NoIdLookup.IsPresent -or [bool]$settings.NoIdLookup
    Architecture  = if ($Architecture) { $Architecture } else { $settings.DefaultArchitecture }
    Scope         = if ($Scope) { $Scope } else { $settings.Scope }
    SkipHashCheck = $SkipHashCheck.IsPresent -or [bool]$settings.SkipHashCheck
}

$order = 'Import', 'Check', 'Download', 'Export', 'Status'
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
            Write-AUPLog "Import done. $($summary.Added) added, $($summary.Updated) updated, $($summary.Unchanged) unchanged. $($catalog.Apps.Count) app(s) in the catalog."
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
        'Export' {
            $path = if ($ExportPath) { $ExportPath } else { Join-Path $settings.ReportRoot "CatalogExport_$(Get-AUPTimestamp).csv" }
            $folder = Split-Path -Parent ([IO.Path]::GetFullPath($path))
            New-Item -ItemType Directory -Force -Path $folder | Out-Null
            Export-AUPCatalogCsv -Catalog $catalog -Path $path
            Write-AUPLog "Catalog exported to $path"
        }
        'Status' {
            Get-AUPCatalogStatus -Catalog $catalog -AppName $AppName -ReviewEveryDays $settings.ReviewEveryDays |
                Format-Table Id, Deployed, Latest, Status, Source, Downloaded, DaysPending, Overdue -AutoSize |
                Out-String -Width 250
        }
    }
}
