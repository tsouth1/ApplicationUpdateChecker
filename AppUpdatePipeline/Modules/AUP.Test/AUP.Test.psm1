<#
    AUP.Test - the lab-VM pre-test for AppUpdatePipeline.

    Runs a staged package on a lab VM the way ConfigMgr would, and checks the result:
      1. the app is not detected before the test (otherwise the result means nothing)
      2. the install command exits with a success code (0, 3010, 1641 by default)
      3. the detection script finds the app
      4. the uninstall command exits with a success code
      5. the detection script no longer finds the app
    The package is copied to the VM first, so the VM needs no access to the content share.

    Transports: WinRM (PowerShell remoting, the default) or SSH (the Windows built-in ssh.exe
    and scp.exe with key-based login; no password is ever used). Each lab VM is a settings entry:
      @{ Name = 'CLIENT1'; Transport = 'WinRM' }
      @{ Name = 'CLIENT1'; Transport = 'SSH'; User = 'CORP\LabAdmin'; KeyFile = '~\.ssh\aup_lab_ed25519'; Port = 22 }
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

$script:ResultMarker = 'AUPRESULT:'
$script:DefaultSuccessCodes = @(0, 3010, 1641)

#region Lab VM settings

function ConvertTo-AUPLabVm {
    # A complete lab VM entry with defaults: Transport WinRM, Port 22, KeyFile ~\.ssh\aup_lab_ed25519
    param([Parameter(Mandatory)]$Vm)

    $get = { param($name, $default) if ($Vm.PSObject.Properties[$name] -and $Vm.$name) { $Vm.$name } elseif ($Vm -is [hashtable] -and $Vm[$name]) { $Vm[$name] } else { $default } }
    $name = [string](& $get 'Name' '')
    if (-not $name) { throw 'A lab VM entry needs a Name.' }
    $transport = [string](& $get 'Transport' 'WinRM')
    if ($transport -notin 'WinRM', 'SSH') { throw "Lab VM $name has Transport '$transport'; use WinRM or SSH." }
    $keyFile = [string](& $get 'KeyFile' '~\.ssh\aup_lab_ed25519')
    if ($keyFile.StartsWith('~')) { $keyFile = Join-Path $env:USERPROFILE $keyFile.Substring(1).TrimStart('\', '/') }

    [pscustomobject][ordered]@{
        Name      = $name
        Transport = $transport
        User      = [string](& $get 'User' '')
        KeyFile   = $keyFile
        Port      = [int](& $get 'Port' 22)
    }
}

function Select-AUPLabVm {
    # The lab VM entries to use: those named in -Name (by Name or "Name:Transport"), else all
    param([object[]]$LabVms, [string[]]$Name)

    $vms = @($LabVms | Where-Object { $_ } | ForEach-Object { ConvertTo-AUPLabVm $_ })
    if (-not $Name) { return $vms }
    @($vms | Where-Object { $vm = $_; @($Name | Where-Object { $_ -eq $vm.Name -or $_ -eq "$($vm.Name):$($vm.Transport)" }).Count })
}

#endregion

#region Transport

function ConvertTo-AUPEncodedCommand {
    # Base64 UTF-16 text for powershell.exe -EncodedCommand
    param([Parameter(Mandatory)][string]$Script)
    return [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script))
}

function Get-AUPSshArguments {
    # ssh.exe options for a lab VM: key-only, never a password prompt
    param([Parameter(Mandatory)]$Vm)

    $arguments = @('-i', $Vm.KeyFile, '-p', [string]$Vm.Port,
        '-o', 'BatchMode=yes', '-o', 'PasswordAuthentication=no', '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=20')
    if ($Vm.User) { $arguments += @('-l', $Vm.User) }
    return $arguments
}

function Open-AUPLabConnection {
    # Opens a connection to a lab VM. For WinRM a PSSession; for SSH a checked target.
    param([Parameter(Mandatory)]$Vm, [pscredential]$Credential)

    $Vm = ConvertTo-AUPLabVm $Vm
    if ($Vm.Transport -eq 'WinRM') {
        $parameters = @{ ComputerName = $Vm.Name; ErrorAction = 'Stop' }
        if ($Credential) { $parameters['Credential'] = $Credential }
        $session = New-PSSession @parameters
        return [pscustomobject]@{ Vm = $Vm; Session = $session }
    }

    if (-not (Get-Command ssh.exe -ErrorAction SilentlyContinue)) { throw 'ssh.exe was not found. It ships with Windows as the OpenSSH Client feature.' }
    if (-not (Test-Path -LiteralPath $Vm.KeyFile)) { throw "SSH key $($Vm.KeyFile) not found. Lab VMs use key-based login only." }
    $connection = [pscustomobject]@{ Vm = $Vm; Session = $null }
    $probe = Invoke-AUPLabScript -Connection $connection -Script "'ok'"
    if ($probe.Output -notcontains 'ok') { throw "SSH login to $($Vm.Name) failed: $($probe.Output -join ' ')" }
    return $connection
}

function Close-AUPLabConnection {
    param($Connection)
    if ($Connection -and $Connection.Session) { Remove-PSSession -Session $Connection.Session -ErrorAction SilentlyContinue }
}

function Invoke-AUPLabScript {
    # Runs PowerShell script text on the VM. Returns Output (the lines written) and Result (the
    # object a script writes as one 'AUPRESULT:<json>' line, or $null).
    param([Parameter(Mandatory)]$Connection, [Parameter(Mandatory)][string]$Script)

    if ($Connection.Vm.Transport -eq 'WinRM') {
        $output = @(Invoke-Command -Session $Connection.Session -ScriptBlock ([scriptblock]::Create($Script)) -ErrorAction Stop | ForEach-Object { [string]$_ })
    }
    else {
        $encoded = ConvertTo-AUPEncodedCommand $Script
        $arguments = @(Get-AUPSshArguments $Connection.Vm) + @($Connection.Vm.Name, "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded")
        $output = @(& ssh.exe @arguments 2>&1 | ForEach-Object { [string]$_ })
        if ($LASTEXITCODE -eq 255) { throw "SSH to $($Connection.Vm.Name) failed: $($output -join ' ')" }
    }

    $result = $null
    $line = $output | Where-Object { $_.StartsWith($script:ResultMarker) } | Select-Object -Last 1
    if ($line) { $result = $line.Substring($script:ResultMarker.Length) | ConvertFrom-Json }
    [pscustomobject]@{ Output = @($output | Where-Object { -not $_.StartsWith($script:ResultMarker) }); Result = $result }
}

function Copy-AUPLabContent {
    # Copies a package folder to -Destination (a path on the VM), replacing what is there
    param([Parameter(Mandatory)]$Connection, [Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination)

    $prepare = "if (Test-Path -LiteralPath '$Destination') { Remove-Item -LiteralPath '$Destination' -Recurse -Force }; New-Item -ItemType Directory -Force -Path '$Destination' | Out-Null"
    [void](Invoke-AUPLabScript -Connection $Connection -Script $prepare)

    if ($Connection.Vm.Transport -eq 'WinRM') {
        Copy-Item -Path (Join-Path $Source '*') -Destination $Destination -ToSession $Connection.Session -Recurse -Force -ErrorAction Stop
        return
    }
    # scp copies a folder into the target folder, so copy each top-level item
    $target = $Destination.Replace('\', '/')
    foreach ($item in Get-ChildItem -LiteralPath $Source -Force) {
        $arguments = @('-r', '-q', '-i', $Connection.Vm.KeyFile, '-P', [string]$Connection.Vm.Port,
            '-o', 'BatchMode=yes', '-o', 'PasswordAuthentication=no', '-o', 'StrictHostKeyChecking=accept-new')
        $remote = if ($Connection.Vm.User) { "$($Connection.Vm.User)@$($Connection.Vm.Name):$target/" } else { "$($Connection.Vm.Name):$target/" }
        $output = & scp.exe @arguments $item.FullName $remote 2>&1
        if ($LASTEXITCODE -ne 0) { throw "scp of $($item.Name) to $($Connection.Vm.Name) failed: $($output -join ' ')" }
    }
}

#endregion

#region Remote steps

function Get-AUPLabRunScript {
    # Script text that runs a package command line from the package folder with a timeout and
    # writes AUPRESULT with ExitCode, TimedOut and Seconds
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$CommandLine, [int]$TimeoutMinutes = 60)

    $folderLiteral = "'" + $Folder.Replace("'", "''") + "'"
    # cmd.exe does not look in the current folder when NoDefaultCurrentDirectoryInExePath is
    # set, so a bare command such as install.cmd gets an explicit .\
    if ($CommandLine -notmatch '^\s*"?([A-Za-z]:|\\|\.)') { $CommandLine = '.\' + $CommandLine.TrimStart() }
    $commandLiteral = "'" + ('/c "' + $CommandLine + '"').Replace("'", "''") + "'"
    return @"
`$ErrorActionPreference = 'Stop'
`$started = Get-Date
`$process = Start-Process -FilePath `$env:ComSpec -ArgumentList $commandLiteral -WorkingDirectory $folderLiteral -WindowStyle Hidden -PassThru
`$null = `$process.Handle
`$timedOut = -not `$process.WaitForExit($($TimeoutMinutes * 60000))
if (`$timedOut) { try { `$process.Kill() } catch { } ; `$code = -1 } else { `$code = `$process.ExitCode }
'$script:ResultMarker' + (@{ ExitCode = `$code; TimedOut = `$timedOut; Seconds = [int]((Get-Date) - `$started).TotalSeconds } | ConvertTo-Json -Compress)
"@
}

function Get-AUPLabDetectScript {
    # Script text that runs the package's Detect-Application.ps1 the way ConfigMgr does (in its
    # own powershell.exe with execution policy bypass) and writes AUPRESULT with Detected
    param([Parameter(Mandatory)][string]$Folder)

    $file = "'" + (Join-Path $Folder 'Detect-Application.ps1').Replace("'", "''") + "'"
    # As in ConfigMgr, the app counts as installed only when the script exits 0 and writes output
    return @"
if (-not (Test-Path -LiteralPath $file)) { throw 'Detect-Application.ps1 is missing from the package' }
`$output = & "`$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $file 2>`$null
`$code = `$LASTEXITCODE
`$text = (@(`$output) | Where-Object { `$_ -and "`$_".Trim() }) -join ' '
'$script:ResultMarker' + (@{ Detected = (`$code -eq 0 -and [bool]`$text); Output = `$text; ExitCode = `$code } | ConvertTo-Json -Compress)
"@
}

function Get-AUPLabLogTailScript {
    # Script text that returns the last lines of the newest install log written since -Since:
    # PSADT logs in C:\Windows\Logs\Software, msiexec logs from the plain wrappers in C:\Windows\Temp
    param([datetime]$Since, [int]$Lines = 15)

    $ticks = $Since.ToUniversalTime().Ticks
    return @"
`$since = New-Object DateTime($ticks, 'Utc')
`$logs = @(Get-ChildItem -Path "`$env:SystemRoot\Logs\Software", "`$env:SystemRoot\Temp" -Filter *.log -File -ErrorAction SilentlyContinue |
    Where-Object { `$_.LastWriteTimeUtc -ge `$since -and (`$_.DirectoryName -like '*Logs\Software' -or `$_.Name -like 'AUP_*') } |
    Sort-Object LastWriteTimeUtc -Descending)
if (`$logs) { '$script:ResultMarker' + (@{ Log = `$logs[0].FullName; Tail = @(Get-Content -LiteralPath `$logs[0].FullName -Tail $Lines) } | ConvertTo-Json -Compress) }
"@
}

#endregion

#region Lab test

function Test-AUPExitCode {
    param([int]$ExitCode, [int[]]$SuccessCodes)
    if (-not $SuccessCodes) { $SuccessCodes = $script:DefaultSuccessCodes }
    return ($SuccessCodes -contains $ExitCode)
}

function Invoke-AUPLabTest {
    # Installs, detects, uninstalls and detects a staged package on one lab VM. Returns
    # Vm, Transport, Passed, Status (Passed, Failed or Inconclusive), Reason, Steps, LogTail.
    param(
        [Parameter(Mandatory)][string]$PackagePath,
        [Parameter(Mandatory)]$Vm,
        [int]$TimeoutMinutes = 60,
        [int[]]$SuccessCodes,
        [pscredential]$Credential
    )

    $manifestPath = Join-Path $PackagePath 'stage-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw "No stage-manifest.json in $PackagePath." }
    $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
    $Vm = ConvertTo-AUPLabVm $Vm

    $steps = New-Object System.Collections.Generic.List[object]
    $result = [pscustomobject][ordered]@{
        Vm = $Vm.Name; Transport = $Vm.Transport; App = "$($manifest.AppName) $($manifest.Version)"
        Passed = $false; Status = 'Failed'; Reason = ''; Steps = $null; LogTail = @(); Started = [datetime]::UtcNow
    }
    $addStep = {
        param($name, $passed, $detail)
        $steps.Add([pscustomobject][ordered]@{ Step = $name; Passed = [bool]$passed; Detail = [string]$detail })
        $level = if ($passed) { 'INFO' } else { 'WARN' }
        Write-AUPLog "    $($Vm.Name) [$($Vm.Transport)] $name`: $(if ($passed) { 'ok' } else { 'FAILED' }) $detail" $level
    }

    $connection = $null
    $folder = "C:\Windows\Temp\AUP_Test\" + [guid]::NewGuid().ToString('N').Substring(0, 12)
    try {
        $connection = Open-AUPLabConnection -Vm $Vm -Credential $Credential
        Copy-AUPLabContent -Connection $connection -Source $PackagePath -Destination $folder
        & $addStep 'Copy' $true $folder

        $before = (Invoke-AUPLabScript -Connection $connection -Script (Get-AUPLabDetectScript $folder)).Result
        if ($before.Detected) {
            & $addStep 'Detect before' $false "already installed ($($before.Output)); remove it from the VM and test again"
            $result.Status = 'Inconclusive'
            $result.Reason = 'The app was already detected before the install'
            return $result
        }
        & $addStep 'Detect before' $true 'not installed'

        $install = (Invoke-AUPLabScript -Connection $connection -Script (Get-AUPLabRunScript $folder $manifest.InstallCommand $TimeoutMinutes)).Result
        $installOk = $install -and -not $install.TimedOut -and (Test-AUPExitCode $install.ExitCode $SuccessCodes)
        & $addStep 'Install' $installOk $(if (-not $install) { 'no result' } elseif ($install.TimedOut) { "timed out after $TimeoutMinutes min" } else { "exit $($install.ExitCode) in $($install.Seconds)s" })

        $afterInstall = (Invoke-AUPLabScript -Connection $connection -Script (Get-AUPLabDetectScript $folder)).Result
        & $addStep 'Detect after install' ([bool]$afterInstall.Detected) $(if ($afterInstall.Detected) { 'installed' } else { 'not detected' })

        if (-not $installOk -or -not $afterInstall.Detected) {
            $result.Reason = if (-not $installOk) { "Install failed: $($steps[-2].Detail)" } else { 'Install reported success but the app is not detected' }
            if ($afterInstall.Detected) {
                # Leave the VM clean even when the test failed
                [void](Invoke-AUPLabScript -Connection $connection -Script (Get-AUPLabRunScript $folder $manifest.UninstallCommand $TimeoutMinutes))
            }
            return $result
        }

        $uninstall = (Invoke-AUPLabScript -Connection $connection -Script (Get-AUPLabRunScript $folder $manifest.UninstallCommand $TimeoutMinutes)).Result
        $uninstallOk = $uninstall -and -not $uninstall.TimedOut -and (Test-AUPExitCode $uninstall.ExitCode $SuccessCodes)
        & $addStep 'Uninstall' $uninstallOk $(if (-not $uninstall) { 'no result' } elseif ($uninstall.TimedOut) { "timed out after $TimeoutMinutes min" } else { "exit $($uninstall.ExitCode) in $($uninstall.Seconds)s" })

        $afterUninstall = (Invoke-AUPLabScript -Connection $connection -Script (Get-AUPLabDetectScript $folder)).Result
        & $addStep 'Detect after uninstall' (-not $afterUninstall.Detected) $(if ($afterUninstall.Detected) { 'still installed' } else { 'removed' })

        if ($uninstallOk -and -not $afterUninstall.Detected) {
            $result.Passed = $true
            $result.Status = 'Passed'
        }
        else {
            $result.Reason = if (-not $uninstallOk) { "Uninstall failed: $($steps[-2].Detail)" } else { 'Uninstall reported success but the app is still detected' }
        }
        return $result
    }
    catch {
        $result.Reason = $_.Exception.Message
        Write-AUPLog "    $($Vm.Name) [$($Vm.Transport)]: $($result.Reason)" 'WARN'
        return $result
    }
    finally {
        $result.Steps = $steps.ToArray()
        if ($connection) {
            if (-not $result.Passed) {
                try {
                    $tail = (Invoke-AUPLabScript -Connection $connection -Script (Get-AUPLabLogTailScript -Since $result.Started)).Result
                    if ($tail) { $result.LogTail = @("$($tail.Log):") + @($tail.Tail) }
                } catch { }
            }
            try { [void](Invoke-AUPLabScript -Connection $connection -Script "Remove-Item -LiteralPath '$folder' -Recurse -Force -ErrorAction SilentlyContinue") } catch { }
            Close-AUPLabConnection $connection
        }
    }
}

#endregion

#region ConfigMgr client channel

function Get-AUPClientAppState {
    # The ConfigMgr client's own view of an application (CCM_Application over WinRM):
    # Found, InstallState, EvaluationState, ErrorCode. $null when the device cannot be reached.
    param([Parameter(Mandatory)][string]$ComputerName, [Parameter(Mandatory)][string]$AppName, [pscredential]$Credential)

    $parameters = @{ ComputerName = $ComputerName; ErrorAction = 'Stop'; ArgumentList = @($AppName) }
    if ($Credential) { $parameters['Credential'] = $Credential }
    try {
        Invoke-Command @parameters -ScriptBlock {
            param($name)
            $app = Get-CimInstance -Namespace root\ccm\ClientSDK -ClassName CCM_Application -ErrorAction Stop | Where-Object { $_.Name -eq $name } | Select-Object -First 1
            [pscustomobject]@{
                Found           = [bool]$app
                InstallState    = if ($app) { [string]$app.InstallState } else { '' }
                EvaluationState = if ($app) { [int]$app.EvaluationState } else { -1 }
                ErrorCode       = if ($app) { [int64]$app.ErrorCode } else { 0 }
            }
        } | Select-Object Found, InstallState, EvaluationState, ErrorCode
    }
    catch {
        return $null
    }
}

function Request-AUPClientEvaluation {
    # Asks a ConfigMgr client over WinRM to download machine policy and evaluate application
    # deployments now. Returns $false when the device cannot be reached.
    param([Parameter(Mandatory)][string]$ComputerName, [pscredential]$Credential)

    $parameters = @{ ComputerName = $ComputerName; ErrorAction = 'Stop' }
    if ($Credential) { $parameters['Credential'] = $Credential }
    try {
        Invoke-Command @parameters -ScriptBlock {
            # Machine policy retrieval, then the application deployment evaluation cycle
            foreach ($schedule in '{00000000-0000-0000-0000-000000000021}', '{00000000-0000-0000-0000-000000000121}') {
                Invoke-CimMethod -Namespace root\ccm -ClassName SMS_Client -MethodName TriggerSchedule -Arguments @{ sScheduleID = $schedule } | Out-Null
            }
        }
        return $true
    }
    catch {
        return $false
    }
}

function Resolve-AUPDeviceStatus {
    # One device's result for an install or uninstall deployment, from the client's view when
    # it is available, else the site's. Returns Status (Success, InProgress, Error,
    # RequirementsNotMet, Unknown) and Source.
    param([ValidateSet('Install', 'Uninstall')][string]$Action, $ClientState, $SiteStatus)

    if ($ClientState -and $ClientState.Found) {
        $wanted = if ($Action -eq 'Install') { 'Installed' } else { 'NotInstalled' }
        if ($ClientState.InstallState -eq $wanted) { return [pscustomobject]@{ Status = 'Success'; Source = 'Client' } }
        # EvaluationState 13 is an enforcement error
        if ($ClientState.EvaluationState -eq 13 -or $ClientState.ErrorCode -ne 0) {
            return [pscustomobject]@{ Status = 'Error'; Source = 'Client' }
        }
        # The site may already know the outcome while the client is still settling
        if ($SiteStatus -in 'Error', 'RequirementsNotMet') { return [pscustomobject]@{ Status = $SiteStatus; Source = 'Site' } }
        return [pscustomobject]@{ Status = 'InProgress'; Source = 'Client' }
    }
    if ($SiteStatus) { return [pscustomobject]@{ Status = $SiteStatus; Source = 'Site' } }
    return [pscustomobject]@{ Status = 'Unknown'; Source = 'None' }
}

#endregion
