<#
.SYNOPSIS
    Saves the current BIOS settings of a Dell, HP or Lenovo device to a JSON file, to build or
    check a profile. Needs no password. Generated package script of AppUpdatePipeline.
#>
[CmdletBinding()]
param([string]$OutFile, [string]$LogPath)

. (Join-Path $PSScriptRoot 'BiosCommon.ps1')
Initialize-AUPBiosLog -Name 'GetSettings' -LogPath $LogPath
$vendor = Get-AUPBiosVendor
$model = [string](Get-CimInstance -ClassName Win32_ComputerSystem).Model
if (-not $OutFile) { $OutFile = Join-Path ($env:SystemRoot + '\Temp') ("AUP_BIOS_Settings_" + ($model -replace '[^A-Za-z0-9]+', '_') + '.json') }

$settings = switch ($vendor) {
    'Dell' {
        $ini = Join-Path $env:TEMP 'AUP_cctk_settings.ini'
        [void](Invoke-AUPCctk -Arguments @("-O `"$ini`"") -Describe '-O (export)')
        Get-Content -LiteralPath $ini | Where-Object { $_ -match '^([^;\[][^=]*)=(.*)$' } | ForEach-Object { [pscustomobject]@{ Name = $Matches[1].Trim(); Value = $Matches[2].Trim() } }
    }
    'HP' {
        Get-CimInstance -Namespace 'root/HP/InstrumentedBIOS' -ClassName HP_BIOSEnumeration |
            ForEach-Object { [pscustomobject]@{ Name = $_.Name; Value = $_.CurrentValue; Choices = ($_.PossibleValues -join '|') } }
    }
    'Lenovo' {
        Get-CimInstance -Namespace 'root/WMI' -ClassName Lenovo_BiosSetting | Where-Object { $_.CurrentSetting } |
            ForEach-Object { $parts = $_.CurrentSetting -split ',', 2; [pscustomobject]@{ Name = $parts[0]; Value = ($parts[1] -split ';')[0] } }
    }
    default { Write-AUPBiosLog 'Not a Dell, HP or Lenovo device; nothing to read.' 'WARN'; exit 0 }
}
[pscustomobject]@{ Vendor = $vendor; Model = $model; Read = (Get-Date).ToString('s'); Settings = @($settings) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $OutFile -Encoding UTF8
Write-AUPBiosLog "$(@($settings).Count) setting(s) saved to $OutFile"
exit 0
