<#
.SYNOPSIS
    Applies the BIOS settings in profile.json (and, when the profile says so, sets or changes the
    BIOS password) on a Dell, HP or Lenovo device. Generated package script of AppUpdatePipeline.

.DESCRIPTION
    Run it in a ConfigMgr task sequence ("Run PowerShell Script", execution policy Bypass).
    Passwords come only from the masked task sequence variables AUPBiosPassword (current) and
    AUPBiosNewPassword (new); none is stored in the package, and the log is redacted.
      Dell    Dell Command | Configure (cctk.exe, in the package)
      HP      HP_BIOSSettingInterface (BIOS WMI, built into HP firmware)
      Lenovo  Lenovo_SetBiosSetting / Lenovo_SaveBiosSettings / Lenovo_SetBiosPassword (BIOS WMI)
    On a device from another vendor it does nothing and exits 0.
    Exit codes: 0 nothing to do, 3010 settings applied (they take effect after a restart),
    1 a setting failed.

.PARAMETER Simulate
    Logs what would be done without touching the BIOS. -SimulateVendor picks the vendor path to
    simulate; test passwords may then come from AUP_BIOS_TEST_PASSWORD / AUP_BIOS_TEST_NEW_PASSWORD.
#>
[CmdletBinding()]
param([string]$LogPath, [switch]$Simulate, [ValidateSet('', 'Dell', 'HP', 'Lenovo')][string]$SimulateVendor = '')

. (Join-Path $PSScriptRoot 'BiosCommon.ps1')
Initialize-AUPBiosLog -Name 'Apply' -LogPath $LogPath
$profileData = Read-AUPBiosProfile
$vendor = Get-AUPBiosVendor -Override $(if ($Simulate) { $SimulateVendor } else { '' })
Write-AUPBiosLog "Profile '$($profileData.Name)' v$($profileData.Version) for $($profileData.Vendor); device vendor '$vendor'$(if ($Simulate) { ' (SIMULATION)' })"
if ($vendor -ne $profileData.Vendor) {
    Write-AUPBiosLog "This device is not a $($profileData.Vendor); nothing to do."
    exit 0
}
$passwords = Get-AUPBiosPasswords -Simulate:$Simulate
Write-AUPBiosLog "Passwords from: $($passwords.Source); current password given: $([bool]$passwords.Current); new password given: $([bool]$passwords.New)"
if ($profileData.ChangePassword -and -not $passwords.New) {
    Write-AUPBiosLog 'The profile sets a BIOS password, but AUPBiosNewPassword is empty.' 'ERROR'
    exit 1
}

$failed = 0; $applied = 0
foreach ($setting in @($profileData.Settings)) {
    $name = [string]$setting.Name; $value = [string]$setting.Value
    if ($Simulate) { Write-AUPBiosLog "WOULD SET $name = $value"; $applied++; continue }
    try {
        switch ($vendor) {
            'Dell' {
                $arguments = @("--$name=$value")
                if ($passwords.Current) { $arguments += "--ValSetupPwd=$($passwords.Current)" }
                $code = Invoke-AUPCctk -Arguments $arguments -Describe "--$name=$value"
                if ($code -ne 0) { throw "cctk exit $code" }
            }
            'HP' {
                $interface = Get-CimInstance -Namespace 'root/HP/InstrumentedBIOS' -ClassName HP_BIOSSettingInterface
                $result = Invoke-CimMethod -InputObject $interface -MethodName SetBIOSSetting -Arguments @{ Name = $name; Value = $value; Password = '<utf-16/>' + $passwords.Current }
                if ($result.Return -ne 0) { throw "SetBIOSSetting returned $($result.Return)" }
            }
            'Lenovo' {
                $parameter = if ($passwords.Current) { "$name,$value,$($passwords.Current),ascii,us" } else { "$name,$value" }
                $result = Invoke-CimMethod -Namespace 'root/WMI' -ClassName Lenovo_SetBiosSetting -MethodName SetBiosSetting -Arguments @{ parameter = $parameter }
                if ($result.return -ne 'Success') { throw "SetBiosSetting returned $($result.return)" }
            }
        }
        Write-AUPBiosLog "Set $name = $value"
        $applied++
    }
    catch { Write-AUPBiosLog "Could not set $name = $value`: $($_.Exception.Message)" 'ERROR'; $failed++ }
}

if (-not $Simulate -and $vendor -eq 'Lenovo' -and $applied) {
    $parameter = if ($passwords.Current) { "$($passwords.Current),ascii,us" } else { '' }
    $result = Invoke-CimMethod -Namespace 'root/WMI' -ClassName Lenovo_SaveBiosSettings -MethodName SaveBiosSettings -Arguments @{ parameter = $parameter }
    Write-AUPBiosLog "SaveBiosSettings -> $($result.return)"
    if ($result.return -ne 'Success') { $failed++ }
}

if ($profileData.ChangePassword) {
    if ($Simulate) { Write-AUPBiosLog "WOULD SET the BIOS password to $($passwords.New) (current: $(if ($passwords.Current) { $passwords.Current } else { 'none' }))" }
    else {
        try {
            switch ($vendor) {
                'Dell' {
                    $arguments = @("--SetupPwd=$($passwords.New)")
                    if ($passwords.Current) { $arguments += "--ValSetupPwd=$($passwords.Current)" }
                    $code = Invoke-AUPCctk -Arguments $arguments -Describe '--SetupPwd (password change)'
                    if ($code -ne 0) { throw "cctk exit $code" }
                }
                'HP' {
                    $interface = Get-CimInstance -Namespace 'root/HP/InstrumentedBIOS' -ClassName HP_BIOSSettingInterface
                    $result = Invoke-CimMethod -InputObject $interface -MethodName SetBIOSSetting -Arguments @{ Name = 'Setup Password'; Value = '<utf-16/>' + $passwords.New; Password = '<utf-16/>' + $passwords.Current }
                    if ($result.Return -ne 0) { throw "SetBIOSSetting returned $($result.Return)" }
                }
                'Lenovo' {
                    $result = Invoke-CimMethod -Namespace 'root/WMI' -ClassName Lenovo_SetBiosPassword -MethodName SetBiosPassword -Arguments @{ parameter = "pap,$($passwords.Current),$($passwords.New),ascii,us" }
                    if ($result.return -ne 'Success') { throw "SetBiosPassword returned $($result.return)" }
                }
            }
            Write-AUPBiosLog 'BIOS password set.'
            $applied++
        }
        catch { Write-AUPBiosLog "Could not set the BIOS password: $($_.Exception.Message)" 'ERROR'; $failed++ }
    }
}

Write-AUPBiosLog "Done: $applied applied, $failed failed$(if ($Simulate) { ' (simulation, nothing changed)' })."
if ($failed) { exit 1 }
if ($applied -and -not $Simulate) { exit 3010 }
exit 0
