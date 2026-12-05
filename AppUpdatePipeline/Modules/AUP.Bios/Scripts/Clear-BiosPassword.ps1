<#
.SYNOPSIS
    Removes the BIOS setup/admin password on a Dell, HP or Lenovo device. Generated package
    script of AppUpdatePipeline. The current password comes only from the masked task sequence
    variable AUPBiosPassword; the log is redacted. Exit codes: 0 done or not applicable, 1 failed.
#>
[CmdletBinding()]
param([string]$LogPath, [switch]$Simulate, [ValidateSet('', 'Dell', 'HP', 'Lenovo')][string]$SimulateVendor = '')

. (Join-Path $PSScriptRoot 'BiosCommon.ps1')
Initialize-AUPBiosLog -Name 'ClearPassword' -LogPath $LogPath
$profileData = Read-AUPBiosProfile
$vendor = Get-AUPBiosVendor -Override $(if ($Simulate) { $SimulateVendor } else { '' })
if ($vendor -ne $profileData.Vendor) { Write-AUPBiosLog "This device is not a $($profileData.Vendor); nothing to do."; exit 0 }
$passwords = Get-AUPBiosPasswords -Simulate:$Simulate
if (-not $passwords.Current) { Write-AUPBiosLog 'AUPBiosPassword is empty: nothing to clear.' 'WARN'; exit 0 }
if ($Simulate) { Write-AUPBiosLog "WOULD CLEAR the BIOS password $($passwords.Current) on $vendor (SIMULATION)"; exit 0 }

try {
    switch ($vendor) {
        'Dell' { $code = Invoke-AUPCctk -Arguments @('--SetupPwd=', "--ValSetupPwd=$($passwords.Current)") -Describe '--SetupPwd= (clear)'; if ($code -ne 0) { throw "cctk exit $code" } }
        'HP' {
            $interface = Get-CimInstance -Namespace 'root/HP/InstrumentedBIOS' -ClassName HP_BIOSSettingInterface
            $result = Invoke-CimMethod -InputObject $interface -MethodName SetBIOSSetting -Arguments @{ Name = 'Setup Password'; Value = '<utf-16/>'; Password = '<utf-16/>' + $passwords.Current }
            if ($result.Return -ne 0) { throw "SetBIOSSetting returned $($result.Return)" }
        }
        'Lenovo' {
            $result = Invoke-CimMethod -Namespace 'root/WMI' -ClassName Lenovo_SetBiosPassword -MethodName SetBiosPassword -Arguments @{ parameter = "pap,$($passwords.Current),,ascii,us" }
            if ($result.return -ne 'Success') { throw "SetBiosPassword returned $($result.return)" }
        }
    }
    Write-AUPBiosLog 'BIOS password cleared.'
    exit 0
}
catch { Write-AUPBiosLog "Could not clear the BIOS password: $($_.Exception.Message)" 'ERROR'; exit 1 }
