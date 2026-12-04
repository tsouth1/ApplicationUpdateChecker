# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1). No BIOS is touched: the
# client scripts run with -Simulate, or on this machine, which is not a Dell, HP or Lenovo.
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
foreach ($name in 'AUP.Core', 'AUP.Shared', 'AUP.Catalog', 'AUP.Bios') {
    Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force
}

function global:New-TestCctkFolder {
    param([string]$Root)
    $folder = Join-Path $Root 'cctk'
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    Set-Content -LiteralPath (Join-Path $folder 'cctk.exe') -Value 'placeholder'
    return $folder
}

Describe 'Profiles' {
    It 'builds profiles from a hashtable or from Name/Value objects' {
        $a = New-AUPBiosProfile -Name 'Baseline' -Vendor Dell -Settings ([ordered]@{ SecureBoot = 'Enabled'; WakeOnLan = 'Disabled' })
        $a.Id | Should BeExactly 'dell-baseline'
        @($a.Settings).Count | Should Be 2
        $a.Settings[1].Name | Should BeExactly 'WakeOnLan'
        $b = New-AUPBiosProfile -Name 'Kiosk Devices' -Vendor HP -Settings @([pscustomobject]@{ Name = 'TPM State'; Value = 'Enable' }) -ChangePassword
        $b.Id | Should BeExactly 'hp-kiosk-devices'
        $b.ChangePassword | Should Be $true
    }
    It 'refuses passwords as settings, duplicates, blanks and separators Lenovo cannot take' {
        Test-AUPBiosProfile -BiosProfile (New-AUPBiosProfile -Name x -Vendor Dell -Settings @{ SetupPwd = 'secret' }) | Should Match 'looks like a password'
        Test-AUPBiosProfile -BiosProfile (New-AUPBiosProfile -Name x -Vendor HP -Settings @{ 'Power-On Password' = 'x' }) | Should Match 'looks like a password'
        Test-AUPBiosProfile -BiosProfile (New-AUPBiosProfile -Name x -Vendor HP -Settings @{ 'Prompt for Admin password on F9 (Boot Menu)' = 'Enable' }) | Should BeNullOrEmpty
        Test-AUPBiosProfile -BiosProfile (New-AUPBiosProfile -Name x -Vendor Lenovo -Settings @{ BootOrder = 'USB,HDD' }) | Should Match "cannot contain"
        Test-AUPBiosProfile -BiosProfile (New-AUPBiosProfile -Name x -Vendor Dell -Settings @{ 'Secure Boot' = 'Enabled' }) | Should Match 'no spaces'
        Test-AUPBiosProfile -BiosProfile (New-AUPBiosProfile -Name x -Vendor Dell -Settings @{ SecureBoot = '' }) | Should Match 'no value'
        Test-AUPBiosProfile -BiosProfile (New-AUPBiosProfile -Name x -Vendor Dell) | Should Match 'no settings'
        Test-AUPBiosProfile -BiosProfile (New-AUPBiosProfile -Name x -Vendor Dell -ChangePassword) | Should BeNullOrEmpty
    }
    It 'keeps profiles in bios.json, versions changes and refuses lost edits' {
        Mock -ModuleName AUP.Bios Write-AUPAudit { }
        $data = Join-Path $TestDrive 'store'
        $store = Get-AUPBiosStore -DataPath $data
        (Set-AUPBiosProfile -Store $store -BiosProfile (New-AUPBiosProfile -Name 'Baseline' -Vendor Dell -Settings @{ SecureBoot = 'Enabled' })).Result | Should BeExactly 'Added'
        (Set-AUPBiosProfile -Store $store -BiosProfile (New-AUPBiosProfile -Name 'Baseline' -Vendor Dell -Settings @{ SecureBoot = 'Enabled' })).Result | Should BeExactly 'Unchanged'
        $changed = Set-AUPBiosProfile -Store $store -BiosProfile (New-AUPBiosProfile -Name 'Baseline' -Vendor Dell -Settings @{ SecureBoot = 'Enabled'; WakeOnLan = 'Disabled' })
        $changed.Result | Should BeExactly 'Changed'
        $changed.Profile.Version | Should Be 2
        { Set-AUPBiosProfile -Store $store -BiosProfile (New-AUPBiosProfile -Name 'Bad' -Vendor Dell -Settings @{ SysPwd = 'x' }) } | Should Throw 'looks like a password'
        Save-AUPBiosStore $store

        $reloaded = Get-AUPBiosStore -DataPath $data
        $reloaded.Profiles[0].Version | Should Be 2
        @($reloaded.Profiles[0].Settings).Count | Should Be 2
        $reloaded.Profiles[0].Package = [pscustomobject]@{ Version = 2; PackageId = 'CHQ00001' }
        Save-AUPBiosStore $reloaded
        $store.Profiles[0].Description = 'edit'
        { Save-AUPBiosStore $store } | Should Throw 'changed by someone else'
        (Get-AUPBiosStatus -Store $reloaded).Status | Should BeExactly 'Packaged'
    }
    It 'imports a Get-BiosSettings export, keeping only the included settings' {
        $file = Join-Path $TestDrive 'export.json'
        [pscustomobject]@{ Vendor = 'Lenovo'; Model = '21HD'; Settings = @(
            [pscustomobject]@{ Name = 'SecureBoot'; Value = 'Enable' }, [pscustomobject]@{ Name = 'WakeOnLAN'; Value = 'AC Only' }, [pscustomobject]@{ Name = 'BootMode'; Value = 'Quick' }) } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $file
        $imported = Import-AUPBiosProfileFile -Path $file -Name 'T14 baseline' -Include 'Secure*', 'Wake*'
        $imported.Id | Should BeExactly 'lenovo-t14-baseline'
        @($imported.Settings).Name -join ',' | Should BeExactly 'SecureBoot,WakeOnLAN'
        { Import-AUPBiosProfileFile -Path $file } | Should Throw 'give -Name'
    }
    It 'names packages from the template' {
        $p = New-AUPBiosProfile -Name 'Baseline' -Vendor HP -Settings @{ 'TPM State' = 'Enable' }
        Get-AUPBiosPackageName -BiosProfile $p | Should BeExactly 'BIOS - HP - Baseline v1'
        Get-AUPBiosPackageName -BiosProfile $p -Template '{Id} {Version}' | Should BeExactly 'hp-baseline 1'
    }
}

Describe 'Package content' {
    It 'holds the scripts and profile, and cctk only for Dell' {
        $hp = New-AUPBiosPackageContent -BiosProfile (New-AUPBiosProfile -Name 'Baseline' -Vendor HP -Settings @{ 'TPM State' = 'Enable' }) -Destination (Join-Path $TestDrive 'hp')
        @(Get-ChildItem -LiteralPath $hp.Folder -File).Name -join ',' | Should Match 'Apply-BiosSettings\.ps1.*profile\.json'
        Test-Path (Join-Path $hp.Folder 'Dell') | Should Be $false
        ([IO.File]::ReadAllText((Join-Path $hp.Folder 'profile.json')) | ConvertFrom-Json).Vendor | Should BeExactly 'HP'

        $dellProfile = New-AUPBiosProfile -Name 'Baseline' -Vendor Dell -Settings @{ SecureBoot = 'Enabled' }
        { New-AUPBiosPackageContent -BiosProfile $dellProfile -Destination (Join-Path $TestDrive 'dell0') } | Should Throw 'CctkFolder'
        $dell = New-AUPBiosPackageContent -BiosProfile $dellProfile -Destination (Join-Path $TestDrive 'dell') -CctkFolder (New-TestCctkFolder $TestDrive)
        Test-Path (Join-Path $dell.Folder 'Dell\X86_64\cctk.exe') | Should Be $true
    }
    It 'refuses a package that contains a stored password' {
        $folder = Join-Path $TestDrive 'scan'
        New-Item -ItemType Directory -Force -Path $folder | Out-Null
        [IO.File]::WriteAllText((Join-Path $folder 'a.txt'), 'nothing here')
        { Test-AUPBiosPackageSecrets -Path $folder -Secrets @('S3cret!Pw') } | Should Not Throw
        [IO.File]::WriteAllText((Join-Path $folder 'b.ini'), 'pw=S3cret!Pw', [Text.Encoding]::Unicode)
        { Test-AUPBiosPackageSecrets -Path $folder -Secrets @('S3cret!Pw') } | Should Throw 'b.ini'
        { New-AUPBiosPackageContent -BiosProfile (New-AUPBiosProfile -Name 'Baseline' -Vendor HP -Settings @{ 'Asset Tag' = 'S3cret!Pw' }) -Destination (Join-Path $TestDrive 'leak') -Secrets 'S3cret!Pw' } | Should Throw 'password was found'
    }
}

Describe 'Client scripts' {
    $dellFolder = Join-Path $TestDrive 'sim-dell'
    [void](New-AUPBiosPackageContent -BiosProfile (New-AUPBiosProfile -Name 'Baseline' -Vendor Dell -Settings ([ordered]@{ SecureBoot = 'Enabled'; WakeOnLan = 'Disabled' }) -ChangePassword) -Destination $dellFolder -CctkFolder (New-TestCctkFolder $TestDrive))

    It 'simulates every setting and the password change with the passwords redacted' {
        $run = Invoke-AUPBiosSimulation -PackageFolder $dellFolder -Vendor Dell -TestPassword 'Old-Pw-123' -TestNewPassword 'New-Pw-456'
        $run.ExitCode | Should Be 0
        $run.PasswordLeaked | Should Be $false
        $run.Output | Should Match 'WOULD SET SecureBoot = Enabled'
        $run.Output | Should Match 'WOULD SET WakeOnLan = Disabled'
        $run.Output | Should Match 'BIOS password to \*{8} \(current: \*{8}\)'
        $run.Log | Should Match 'Done: 2 applied, 0 failed'
    }
    It 'fails when the profile sets a password and none is given' {
        $run = Invoke-AUPBiosSimulation -PackageFolder $dellFolder -Vendor Dell -TestPassword 'Old-Pw-123'
        $run.ExitCode | Should Be 1
        $run.Output | Should Match 'AUPBiosNewPassword is empty'
    }
    It 'does nothing on a device of another vendor, also when not simulating' {
        (Invoke-AUPBiosSimulation -PackageFolder $dellFolder -Vendor HP -TestPassword 'a' -TestNewPassword 'b').Output | Should Match 'not a Dell; nothing to do'
        $output = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dellFolder 'Apply-BiosSettings.ps1') -LogPath (Join-Path $TestDrive 'real.log')
        $LASTEXITCODE | Should Be 0
        ($output -join "`n") | Should Match 'nothing to do'
    }
    It 'simulates clearing the password with it redacted' {
        $run = Invoke-AUPBiosSimulation -PackageFolder $dellFolder -Vendor Dell -TestPassword 'Old-Pw-123' -Script 'Clear-BiosPassword.ps1'
        $run.ExitCode | Should Be 0
        $run.PasswordLeaked | Should Be $false
        $run.Output | Should Match 'WOULD CLEAR the BIOS password \*{8}'
    }
}

Describe 'Password variables' {
    It 'needs a stored password, and sets masked variables with -WhatIf honoured' {
        Mock -ModuleName AUP.Bios Get-AUPSecret { '' }
        { Set-AUPBiosPasswordVariable -CollectionName 'C' -Settings ([pscustomobject]@{ SiteCode = 'X'; SiteServer = 'y' }) } | Should Throw 'Store BIOS_PASSWORD'

        Mock -ModuleName AUP.Bios Get-AUPSecret { if ($Name -eq 'BIOS_PASSWORD') { 'pw1' } else { '' } }
        Mock -ModuleName AUP.Bios Connect-AUPCMSite { }
        Mock -ModuleName AUP.Bios Push-Location { }
        Mock -ModuleName AUP.Bios Pop-Location { }
        Mock -ModuleName AUP.Bios Get-CMDeviceCollection { [pscustomobject]@{ CollectionID = 'CHQ00010' } }
        Mock -ModuleName AUP.Bios Get-CMDeviceCollectionVariable { }
        Mock -ModuleName AUP.Bios New-CMDeviceCollectionVariable { }
        Mock -ModuleName AUP.Bios Remove-CMDeviceCollectionVariable { }
        $settings = [pscustomobject]@{ SiteCode = 'X'; SiteServer = 'y' }

        @(Set-AUPBiosPasswordVariable -CollectionName 'C' -Settings $settings -WhatIf).Count | Should Be 0
        Assert-MockCalled -ModuleName AUP.Bios New-CMDeviceCollectionVariable -Times 0 -Exactly

        $result = @(Set-AUPBiosPasswordVariable -CollectionName 'C' -Settings $settings)
        $result.Count | Should Be 1
        $result[0].Variable | Should BeExactly 'AUPBiosPassword'
        Assert-MockCalled -ModuleName AUP.Bios New-CMDeviceCollectionVariable -Times 1 -Exactly -ParameterFilter { $IsMask -eq $true -and $Value -eq 'pw1' -and $VariableName -eq 'AUPBiosPassword' }
    }
}
