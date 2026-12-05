<#
.SYNOPSIS
    BIOS hub: BIOS settings and passwords for Dell, HP and Lenovo devices, delivered as
    ConfigMgr packages for task sequences.

.DESCRIPTION
    Profiles are kept in bios.json in the AppUpdatePipeline data folder (shared with the
    application catalog, its settings, lock and roles).

    Stages (run in this order):
      Profile   Adds or updates a profile from -ProfilePath: a profile JSON
                ({ Name, Vendor, Settings: [ { Name, Value } ], ChangePassword }) or a
                Get-BiosSettings.ps1 export from a reference device (give -Name, and -Include
                to keep only some settings). A changed profile gets the next version.
      Simulate  Builds each profile's package in a temp folder and runs its Apply script with
                -Simulate as that vendor and as another vendor, with dummy passwords: shows what
                would be set and proves no password reaches the output or the log.
      Package   Builds the package content in BiosPackageShare (Dell: cctk.exe from Dell
                Command | Configure, downloaded and signature-checked), scans it for your stored
                BIOS passwords, creates the ConfigMgr package and distributes it.
      Password  Writes your stored BIOS_PASSWORD / BIOS_NEW_PASSWORD keys to the collection
                -Collection (or BiosPasswordCollection) as masked variables AUPBiosPassword /
                AUPBiosNewPassword. -RemovePassword deletes them. Supports -WhatIf.
      Status    One line per profile.

    Store your passwords first (per user, DPAPI):
      Set-AUPSecret -Name BIOS_PASSWORD -Value (Read-Host -AsSecureString 'Current BIOS password')
      Set-AUPSecret -Name BIOS_NEW_PASSWORD -Value (Read-Host -AsSecureString 'New BIOS password')

    Roles: Status for Viewers; Profile and Simulate for Operators; Package and Password for Admins.

.EXAMPLE
    .\Invoke-AUPBiosHub.ps1 -Stage Profile, Simulate, Status -ProfilePath .\dell-baseline.json

.EXAMPLE
    .\Invoke-AUPBiosHub.ps1 -Stage Package -ProfileId dell-baseline

.EXAMPLE
    .\Invoke-AUPBiosHub.ps1 -Stage Password -Collection 'BIOS - Dell Latitude' -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Profile', 'Simulate', 'Package', 'Password', 'Status')]
    [string[]]$Stage,
    [string]$DataPath,
    [string]$ProfilePath,
    [string]$Name,
    [string[]]$Include = @('*'),
    [switch]$ChangePassword,
    [string[]]$ProfileId,
    [string]$Collection,
    [switch]$RemovePassword,
    [int]$LockWaitSeconds = 0
)

if ($PSVersionTable.PSEdition -ne 'Desktop') { Write-Warning 'Run this with Windows PowerShell 5.1 (powershell.exe).' }
$moduleRoot = Join-Path $PSScriptRoot 'Modules'
foreach ($module in 'AUP.Core', 'AUP.Shared', 'AUP.Catalog', 'AUP.ConfigMgr', 'AUP.Bios') {
    Import-Module (Join-Path $moduleRoot "$module\$module.psd1") -Force
}

$settings = Get-AUPSettings -DataPath $DataPath

Set-AUPRetryPolicy -Count $settings.RetryCount -DelaySeconds $settings.RetryDelaySeconds
$userRole = Get-AUPUserRole -Settings $settings
Write-AUPLog "User: $($userRole.User), role $($userRole.Role)"
Assert-AUPRole -UserRole $userRole -Stage @($Stage | ForEach-Object { "Bios$_" })

$writes = @($Stage | Where-Object { $_ -in 'Profile', 'Package' }).Count -gt 0
if ($writes) { [void](Enter-AUPLock -DataPath $settings.DataPath -Purpose ("BIOS: " + ($Stage -join ', ')) -WaitSeconds $LockWaitSeconds -StaleMinutes $settings.LockStaleMinutes) }
try {
    $store = Get-AUPBiosStore -DataPath $settings.DataPath
    Write-AUPLog "Data folder: $($settings.DataPath) ($($store.Profiles.Count) BIOS profile(s))"
    $selected = { @($store.Profiles | Where-Object { -not $ProfileId -or $ProfileId -contains $_.Id }) }

    foreach ($current in @('Profile', 'Simulate', 'Package', 'Password', 'Status') | Where-Object { $_ -in $Stage }) {
        Write-AUPLog "=== $current ==="
        switch ($current) {
            'Profile' {
                if (-not $ProfilePath) { throw 'Profile needs -ProfilePath.' }
                $new = Import-AUPBiosProfileFile -Path $ProfilePath -Name $Name -Include $Include -ChangePassword:$ChangePassword
                $result = Set-AUPBiosProfile -Store $store -BiosProfile $new
                Save-AUPBiosStore $store
                Write-AUPLog "$($result.Profile.Id): $($result.Result), v$($result.Profile.Version), $(@($result.Profile.Settings).Count) setting(s)$(if ($result.Profile.ChangePassword) { ', sets the BIOS password' })"
                if (-not $ProfileId) { $ProfileId = @($result.Profile.Id) }
            }
            'Simulate' {
                foreach ($biosProfile in & $selected) {
                    $folder = Join-Path ([IO.Path]::GetTempPath()) ('AUP_bios_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
                    try {
                        # A stand-in for cctk.exe: the simulation never runs it
                        $cctk = ''
                        if ($biosProfile.Vendor -eq 'Dell') { $cctk = Join-Path $folder '_cctk'; New-Item -ItemType Directory -Force -Path $cctk | Out-Null; Set-Content -LiteralPath (Join-Path $cctk 'cctk.exe') -Value 'placeholder' }
                        [void](New-AUPBiosPackageContent -BiosProfile $biosProfile -Destination (Join-Path $folder 'pkg') -CctkFolder $cctk -Secrets (Get-AUPBiosPasswordSecrets))
                        $simPassword = 'Sim-Current-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
                        $newPassword = 'Sim-New-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
                        foreach ($vendor in @($biosProfile.Vendor, 'Other')) {
                            $run = Invoke-AUPBiosSimulation -PackageFolder (Join-Path $folder 'pkg') -Vendor $vendor -TestPassword $simPassword -TestNewPassword $newPassword
                            Write-AUPLog "$($biosProfile.Id) as $vendor device: exit $($run.ExitCode), password in output or log: $($run.PasswordLeaked)" $(if ($run.PasswordLeaked) { 'ERROR' } else { 'INFO' })
                            $run.Output -split "`r?`n" | Where-Object { $_ } | ForEach-Object { Write-AUPLog "    $_" }
                            if ($run.Errors) { Write-AUPLog "    $($run.Errors)" 'WARN' }
                            if ($run.PasswordLeaked) { throw "A test password reached the output of $($biosProfile.Id)'s script." }
                        }
                    }
                    finally { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
            'Package' {
                foreach ($biosProfile in & $selected) {
                    if ($biosProfile.Package -and [int]$biosProfile.Package.Version -eq [int]$biosProfile.Version -and -not $ProfileId) { Write-AUPLog "$($biosProfile.Id): v$($biosProfile.Version) is packaged ($($biosProfile.Package.PackageId))"; continue }
                    Write-AUPLog "$($biosProfile.Id): packaging v$($biosProfile.Version)"
                    try {
                        $biosProfile.Package = Publish-AUPBiosPackage -BiosProfile $biosProfile -Settings $settings
                        Write-AUPAudit -DataPath $settings.DataPath -Action 'BiosPackaged' -AppId $biosProfile.Id -Detail "v$($biosProfile.Version) as $($biosProfile.Package.PackageId)"
                        Save-AUPBiosStore $store
                    }
                    catch { Write-AUPLog "  failed: $($_.Exception.Message)" 'WARN' }
                }
            }
            'Password' {
                $target = if ($Collection) { $Collection } else { $settings.BiosPasswordCollection }
                if (-not $target) { throw 'Password needs -Collection, or BiosPasswordCollection in the settings.' }
                $changes = @(Set-AUPBiosPasswordVariable -CollectionName $target -Settings $settings -Remove:$RemovePassword -WhatIf:$WhatIfPreference)
                foreach ($change in $changes) { Write-AUPLog "$($change.Collection): $($change.Variable) $($change.Action) (masked)" }
                if ($changes -and -not $WhatIfPreference) { Write-AUPAudit -DataPath $settings.DataPath -Action 'BiosPasswordVariables' -AppId $target -Detail (($changes | ForEach-Object { "$($_.Variable) $($_.Action)" }) -join ', ') }
            }
            'Status' { Get-AUPBiosStatus -Store $store | Format-Table -AutoSize | Out-String -Width 200 }
        }
    }
}
finally {
    Exit-AUPLock
}
