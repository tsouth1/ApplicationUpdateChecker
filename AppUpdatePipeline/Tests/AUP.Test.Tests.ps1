# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.Test\AUP.Test.psd1') -Force

function Invoke-LocalScript([string]$Script) {
    # Runs a generated remote script here and returns its AUPRESULT object
    $line = & ([scriptblock]::Create($Script)) | Where-Object { "$_".StartsWith('AUPRESULT:') } | Select-Object -Last 1
    if ($line) { return ("$line".Substring(10) | ConvertFrom-Json) }
}

Describe 'Lab VM entries' {
    It 'fills defaults and expands the key path' {
        $vm = ConvertTo-AUPLabVm @{ Name = 'VM1' }
        $vm.Transport | Should BeExactly 'WinRM'
        $vm.Port | Should Be 22
        $vm.KeyFile | Should BeExactly (Join-Path $env:USERPROFILE '.ssh\aup_lab_ed25519')
        (ConvertTo-AUPLabVm ([pscustomobject]@{ Name = 'VM2'; Transport = 'SSH'; User = 'CORP\op'; Port = 2222 })).Port | Should Be 2222
    }
    It 'rejects a missing name or an unknown transport' {
        { ConvertTo-AUPLabVm @{ Transport = 'WinRM' } } | Should Throw 'Name'
        { ConvertTo-AUPLabVm @{ Name = 'VM'; Transport = 'Telnet' } } | Should Throw 'WinRM or SSH'
    }
    It 'selects VMs by name or name:transport' {
        $all = @(@{ Name = 'VM1'; Transport = 'WinRM' }, @{ Name = 'VM1'; Transport = 'SSH' }, @{ Name = 'VM2' })
        @(Select-AUPLabVm -LabVms $all).Count | Should Be 3
        @(Select-AUPLabVm -LabVms $all -Name 'VM1').Count | Should Be 2
        @(Select-AUPLabVm -LabVms $all -Name 'VM1:SSH').Count | Should Be 1
        @(Select-AUPLabVm -LabVms @() -Name 'VM1').Count | Should Be 0
    }
    It 'uses key-only SSH options and never prompts' {
        $arguments = Get-AUPSshArguments (ConvertTo-AUPLabVm @{ Name = 'VM'; Transport = 'SSH'; User = 'CORP\op'; KeyFile = 'C:\k' })
        $text = $arguments -join ' '
        $text | Should Match 'BatchMode=yes'
        $text | Should Match 'PasswordAuthentication=no'
        $text | Should Match '-i C:\\k'
        $text | Should Match '-l CORP\\op'
    }
    It 'encodes commands for powershell -EncodedCommand' {
        [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String((ConvertTo-AUPEncodedCommand "'x'"))) | Should BeExactly "'x'"
    }
}

Describe 'Generated remote scripts (run locally)' {
    $folder = Join-Path $TestDrive "pkg folder's"
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    Set-Content -Path (Join-Path $folder 'install.cmd') -Value '@exit /b 3010' -Encoding ASCII

    It 'runs a command in the package folder and returns its exit code' {
        $result = Invoke-LocalScript (Get-AUPLabRunScript -Folder $folder -CommandLine 'install.cmd' -TimeoutMinutes 1)
        $result.ExitCode | Should Be 3010
        $result.TimedOut | Should Be $false
    }
    It 'reports detection only for output with exit code 0' {
        Set-Content -Path (Join-Path $folder 'Detect-Application.ps1') -Value "Write-Output 'Installed'; exit 0" -Encoding ASCII
        (Invoke-LocalScript (Get-AUPLabDetectScript -Folder $folder)).Detected | Should Be $true
        Set-Content -Path (Join-Path $folder 'Detect-Application.ps1') -Value 'exit 0' -Encoding ASCII
        (Invoke-LocalScript (Get-AUPLabDetectScript -Folder $folder)).Detected | Should Be $false
        Set-Content -Path (Join-Path $folder 'Detect-Application.ps1') -Value "Write-Output 'x'; exit 1" -Encoding ASCII
        (Invoke-LocalScript (Get-AUPLabDetectScript -Folder $folder)).Detected | Should Be $false
    }
    It 'fails when the detection script is missing' {
        $empty = Join-Path $TestDrive 'empty'
        New-Item -ItemType Directory -Force -Path $empty | Out-Null
        { Invoke-LocalScript (Get-AUPLabDetectScript -Folder $empty) } | Should Throw 'missing'
    }
    It 'treats 0, 3010 and 1641 as success by default' {
        Test-AUPExitCode 0 | Should Be $true
        Test-AUPExitCode 3010 | Should Be $true
        Test-AUPExitCode 1603 | Should Be $false
        Test-AUPExitCode 5 -SuccessCodes @(0, 5) | Should Be $true
    }
}

Describe 'Invoke-AUPLabTest (transport mocked)' {
    $package = Join-Path $TestDrive 'package'
    New-Item -ItemType Directory -Force -Path $package | Out-Null
    '{ "AppName": "App", "Version": "1.0", "InstallCommand": "install.cmd", "UninstallCommand": "uninstall.cmd" }' | Set-Content (Join-Path $package 'stage-manifest.json')

    Mock -ModuleName AUP.Test Write-AUPLog { }
    Mock -ModuleName AUP.Test Open-AUPLabConnection { [pscustomobject]@{ Vm = (ConvertTo-AUPLabVm $Vm); Session = $null } }
    Mock -ModuleName AUP.Test Copy-AUPLabContent { }
    Mock -ModuleName AUP.Test Close-AUPLabConnection { }

    # A fake VM: install.cmd sets the app installed, uninstall.cmd removes it
    function global:Invoke-FakeVm([string]$Script) {
        $result = $null
        if ($Script -match 'Detect-Application') { $result = @{ Detected = $global:FakeInstalled } }
        elseif ($Script -match 'uninstall\.cmd') { $result = @{ ExitCode = 0; TimedOut = $false; Seconds = 1 }; if (-not $global:FakeStuck) { $global:FakeInstalled = $false } }
        elseif ($Script -match 'install\.cmd') { $result = @{ ExitCode = $global:FakeInstallCode; TimedOut = $false; Seconds = 1 }; if ($global:FakeInstallCode -eq 0) { $global:FakeInstalled = $true } }
        [pscustomobject]@{ Output = @(); Result = if ($result) { [pscustomobject]$result } else { $null } }
    }
    Mock -ModuleName AUP.Test Invoke-AUPLabScript { Invoke-FakeVm $Script }

    It 'passes a package that installs, is detected and uninstalls cleanly' {
        $global:FakeInstalled = $false; $global:FakeInstallCode = 0; $global:FakeStuck = $false
        $result = Invoke-AUPLabTest -PackagePath $package -Vm @{ Name = 'VM1' }
        $result.Status | Should BeExactly 'Passed'
        @($result.Steps).Count | Should Be 6
    }
    It 'fails a package whose install fails, without uninstalling' {
        $global:FakeInstalled = $false; $global:FakeInstallCode = 1603; $global:FakeStuck = $false
        $result = Invoke-AUPLabTest -PackagePath $package -Vm @{ Name = 'VM1' }
        $result.Status | Should BeExactly 'Failed'
        $result.Reason | Should Match '1603'
        @($result.Steps | Where-Object { $_.Step -eq 'Uninstall' }).Count | Should Be 0
    }
    It 'fails a package that is still detected after the uninstall' {
        $global:FakeInstalled = $false; $global:FakeInstallCode = 0; $global:FakeStuck = $true
        (Invoke-AUPLabTest -PackagePath $package -Vm @{ Name = 'VM1' }).Reason | Should Match 'still detected'
    }
    It 'is inconclusive when the app is already installed' {
        $global:FakeInstalled = $true; $global:FakeInstallCode = 0; $global:FakeStuck = $false
        (Invoke-AUPLabTest -PackagePath $package -Vm @{ Name = 'VM1' }).Status | Should BeExactly 'Inconclusive'
    }
    It 'fails cleanly when the VM cannot be reached' {
        Mock -ModuleName AUP.Test Open-AUPLabConnection { throw 'host unreachable' }
        $result = Invoke-AUPLabTest -PackagePath $package -Vm @{ Name = 'VM1' }
        $result.Status | Should BeExactly 'Failed'
        $result.Reason | Should Match 'unreachable'
    }
}

Describe 'Resolve-AUPDeviceStatus' {
    $client = { param($state, $evaluation = 1, $code = 0) [pscustomobject]@{ Found = $true; InstallState = $state; EvaluationState = $evaluation; ErrorCode = $code } }

    It 'uses the client view first' {
        (Resolve-AUPDeviceStatus -Action Install -ClientState (& $client 'Installed') -SiteStatus 'InProgress').Status | Should BeExactly 'Success'
        (Resolve-AUPDeviceStatus -Action Uninstall -ClientState (& $client 'NotInstalled')).Status | Should BeExactly 'Success'
        (Resolve-AUPDeviceStatus -Action Install -ClientState (& $client 'NotInstalled' 13)).Status | Should BeExactly 'Error'
        (Resolve-AUPDeviceStatus -Action Install -ClientState (& $client 'NotInstalled' 7)).Status | Should BeExactly 'InProgress'
    }
    It 'falls back to the site when the client cannot be read' {
        (Resolve-AUPDeviceStatus -Action Install -ClientState $null -SiteStatus 'Error').Status | Should BeExactly 'Error'
        (Resolve-AUPDeviceStatus -Action Install -ClientState $null -SiteStatus 'Success').Source | Should BeExactly 'Site'
        (Resolve-AUPDeviceStatus -Action Install -ClientState $null).Status | Should BeExactly 'Unknown'
    }
    It 'lets the site report an error the client has not shown yet' {
        (Resolve-AUPDeviceStatus -Action Install -ClientState (& $client 'NotInstalled' 3) -SiteStatus 'Error').Status | Should BeExactly 'Error'
    }
}
