<#
    Shared helpers for the AppUpdatePipeline BIOS scripts (dot-sourced). Runs on clients, in a
    ConfigMgr task sequence, in Windows PowerShell 5.1.

    Passwords are never stored in these files. They are read at run time from task sequence
    variables (set as masked collection or task sequence variables):
      AUPBiosPassword      the current BIOS setup/admin password (blank when none is set)
      AUPBiosNewPassword   the password to set (only for profiles that change it)
    Every log line is redacted: any password value is replaced with ********.
#>

$script:AUPSecrets = @()
$script:AUPLogPath = ''

function Initialize-AUPBiosLog {
    param([string]$Name, [string]$LogPath)
    if (-not $LogPath) {
        $folder = $env:SystemRoot + '\Temp'
        try {
            $ts = New-Object -ComObject Microsoft.SMS.TSEnvironment
            if ($ts.Value('_SMSTSLogPath')) { $folder = $ts.Value('_SMSTSLogPath') }
        } catch { }
        $LogPath = Join-Path $folder "AUP_BIOS_$Name.log"
    }
    $script:AUPLogPath = $LogPath
}

function Write-AUPBiosLog {
    # Writes a line to the log and the console, with every known password replaced
    param([string]$Message, [string]$Level = 'INFO')
    $text = [string]$Message
    foreach ($secret in $script:AUPSecrets) {
        if ($secret) { $text = $text.Replace($secret, '********') }
    }
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $text
    Write-Output $line
    if ($script:AUPLogPath) { Add-Content -LiteralPath $script:AUPLogPath -Value $line -Encoding UTF8 }
}

function Get-AUPBiosPasswords {
    # Current and new password from the task sequence variables. -Simulate also accepts the test
    # environment variables AUP_BIOS_TEST_PASSWORD / AUP_BIOS_TEST_NEW_PASSWORD (never used otherwise).
    param([switch]$Simulate)
    $current = ''; $new = ''; $source = 'none'
    try {
        $ts = New-Object -ComObject Microsoft.SMS.TSEnvironment
        $current = [string]$ts.Value('AUPBiosPassword')
        $new = [string]$ts.Value('AUPBiosNewPassword')
        $source = 'task sequence variables'
    }
    catch {
        if ($Simulate) {
            $current = [string]$env:AUP_BIOS_TEST_PASSWORD
            $new = [string]$env:AUP_BIOS_TEST_NEW_PASSWORD
            $source = 'test environment variables (simulation)'
        }
    }
    $script:AUPSecrets = @($current, $new | Where-Object { $_ })
    [pscustomobject]@{ Current = $current; New = $new; Source = $source }
}

function Get-AUPBiosVendor {
    # Dell, HP or Lenovo for this device, else '' (-Override only for simulations)
    param([string]$Override)
    if ($Override) { return $Override }
    $manufacturer = [string](Get-CimInstance -ClassName Win32_ComputerSystem).Manufacturer
    switch -Regex ($manufacturer) {
        '(?i)^dell'           { return 'Dell' }
        '(?i)^(hp|hewlett)'   { return 'HP' }
        '(?i)^lenovo'         { return 'Lenovo' }
        default               { return '' }
    }
}

function Read-AUPBiosProfile {
    $path = Join-Path $PSScriptRoot 'profile.json'
    if (-not (Test-Path -LiteralPath $path)) { throw "profile.json is missing next to the script." }
    return ([IO.File]::ReadAllText($path) | ConvertFrom-Json)
}

function Invoke-AUPCctk {
    # Runs Dell cctk.exe with arguments; the arguments are never logged as given (they can hold passwords)
    param([string[]]$Arguments, [string]$Describe)
    $cctk = Join-Path $PSScriptRoot 'Dell\X86_64\cctk.exe'
    if (-not (Test-Path -LiteralPath $cctk)) { throw 'Dell\X86_64\cctk.exe is missing from the package.' }
    $process = Start-Process -FilePath $cctk -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden
    Write-AUPBiosLog "cctk $Describe -> exit $($process.ExitCode)"
    return $process.ExitCode
}
