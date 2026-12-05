<#
.SYNOPSIS
    Drivers hub: tracks Dell, HP and Lenovo driver packs per hardware model and publishes them
    to ConfigMgr.

.DESCRIPTION
    The models are kept in drivers.json in the AppUpdatePipeline data folder (shared with the
    application catalog, its settings, lock and roles).

    Stages (run in this order):
      Import    Adds models: -FromSccm reads Dell, HP and Lenovo models from ConfigMgr hardware
                inventory (with device counts); or -Make and -Model (and -SystemId: Dell system
                ID, HP board ID, Lenovo machine type) add one by hand.
      Check     Finds each model's current pack in the vendor's catalog (Dell DriverPackCatalog,
                HP HPClientDriverPackCatalog, Lenovo catalogv2) without downloading the pack.
                A model has UpdateAvailable when the newest pack is not the one packaged.
      Download  Downloads the packs of models with an update, checks the vendor hash and requires
                a valid signature from the vendor.
      Package   Extracts each downloaded pack to DriverSourceShare and creates a ConfigMgr driver
                package (DriverPackageMode DriverPackage: drivers imported with a model category)
                or a standard package (Package), then distributes it to DistributionPointGroup.
      Status    One line per model.

    OS: -Os (Windows11 or Windows10) and -OsRelease (e.g. 24H2), else settings DriverOs and
    DriverOsRelease. Roles: Status for Viewers; Import, Check, Download for Operators; Package
    (changes ConfigMgr) for Admins.

.EXAMPLE
    .\Invoke-AUPDriverHub.ps1 -Stage Import, Check, Status -FromSccm

.EXAMPLE
    .\Invoke-AUPDriverHub.ps1 -Stage Import, Check -Make Dell -Model 'Latitude 5440'

.EXAMPLE
    .\Invoke-AUPDriverHub.ps1 -Stage Download, Package -ModelId dell-latitude-5440-windows11
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Import', 'Check', 'Download', 'Package', 'Status')]
    [string[]]$Stage,
    [string]$DataPath,
    [switch]$FromSccm,
    [ValidateSet('Dell', 'HP', 'Lenovo')][string]$Make,
    [string]$Model,
    [string[]]$SystemId,
    [ValidateSet('Windows11', 'Windows10')][string]$Os,
    [string]$OsRelease,
    [string[]]$ModelId,
    [switch]$Force,
    [int]$LockWaitSeconds = 0
)

if ($PSVersionTable.PSEdition -ne 'Desktop') { Write-Warning 'Run this with Windows PowerShell 5.1 (powershell.exe).' }
$moduleRoot = Join-Path $PSScriptRoot 'Modules'
foreach ($name in 'AUP.Core', 'AUP.Shared', 'AUP.Catalog', 'AUP.ConfigMgr', 'AUP.Drivers') {
    Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force
}

$settings = Get-AUPSettings -DataPath $DataPath

Set-AUPRetryPolicy -Count $settings.RetryCount -DelaySeconds $settings.RetryDelaySeconds
$userRole = Get-AUPUserRole -Settings $settings
Write-AUPLog "User: $($userRole.User), role $($userRole.Role)"
Assert-AUPRole -UserRole $userRole -Stage @($Stage | ForEach-Object { "Driver$_" })
$os = if ($Os) { $Os } else { $settings.DriverOs }
$osRelease = if ($PSBoundParameters.ContainsKey('OsRelease')) { $OsRelease } else { $settings.DriverOsRelease }

$writes = @($Stage | Where-Object { $_ -ne 'Status' }).Count -gt 0
if ($writes) { [void](Enter-AUPLock -DataPath $settings.DataPath -Purpose ("Drivers: " + ($Stage -join ', ')) -WaitSeconds $LockWaitSeconds -StaleMinutes $settings.LockStaleMinutes) }
try {
    $store = Get-AUPDriverStore -DataPath $settings.DataPath
    Write-AUPLog "Data folder: $($settings.DataPath) ($($store.Models.Count) driver model(s))"

    foreach ($current in @('Import', 'Check', 'Download', 'Package', 'Status') | Where-Object { $_ -in $Stage }) {
        Write-AUPLog "=== $current ==="
        switch ($current) {
            'Import' {
                if (-not $FromSccm -and -not ($Make -and $Model)) { throw 'Import needs -FromSccm, or -Make and -Model.' }
                $candidates = @()
                if ($FromSccm) {
                    if (-not $settings.SiteCode -or -not $settings.SiteServer) { throw 'Set SiteCode and SiteServer in settings.json first.' }
                    $candidates += @(Get-AUPCMFleetModels -SiteCode $settings.SiteCode -SiteServer $settings.SiteServer -Os $os -OsRelease $osRelease)
                    Write-AUPLog "ConfigMgr inventory: $($candidates.Count) Dell, HP or Lenovo model(s)"
                }
                if ($Make -and $Model) { $candidates += New-AUPDriverModel -Make $Make -Model $Model -SystemIds @($SystemId) -Os $os -OsRelease $osRelease }
                $added = @($candidates | Where-Object { $_ } | ForEach-Object { Add-AUPDriverModel -Store $store -Model $_ } | Where-Object Added).Count
                Save-AUPDriverStore $store
                Write-AUPLog "Import done. $added added, $($candidates.Count - $added) already tracked. $($store.Models.Count) model(s)."
            }
            'Check'    { [void](Invoke-AUPDriverCheck -Store $store -ModelId $ModelId -CacheHours $settings.CveCacheHours) }
            'Download' { Invoke-AUPDriverDownload -Store $store -ModelId $ModelId -DownloadRoot $settings.DownloadRoot -Force:$Force }
            'Package'  { Invoke-AUPDriverPackage -Store $store -ModelId $ModelId -Settings $settings }
            'Status'   { Get-AUPDriverStatus -Store $store | Format-Table Id, Os, Devices, Status, Latest, Released, SizeMB, Downloaded, Packaged -AutoSize | Out-String -Width 250 }
        }
    }
}
finally {
    Exit-AUPLock
}
