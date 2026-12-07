# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
# Only the parts that do not need a ConfigMgr site; publishing itself is checked against a lab site.
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.ConfigMgr\AUP.ConfigMgr.psd1') -Force

Describe 'Application names' {
    It 'builds <Expected>' -TestCases @(
        @{ Name = '7-Zip 24.08 (x64)'; Version = '26.06'; Arch = 'x64'; Expected = '7-Zip x64 26.06' }
        @{ Name = 'WinSCP 6.3.4'; Version = '6.7.1'; Arch = 'x64'; Expected = 'WinSCP x64 6.7.1' }
        @{ Name = 'Microsoft Visual C++ 2015-2022 Redistributable (x64)'; Version = '14.52'; Arch = 'x64'; Expected = 'Microsoft Visual C++ 2015-2022 Redistributable x64 14.52' }
        @{ Name = 'PuTTY'; Version = '0.85'; Arch = 'x86'; Expected = 'PuTTY x86 0.85' }
    ) {
        param($Name, $Version, $Arch, $Expected)
        Get-AUPCMAppName -Template '{Name} {Arch} {Version}' -Name $Name -Version $Version -Arch $Arch | Should BeExactly $Expected
    }
    It 'follows other templates and collapses empty tokens' {
        Get-AUPCMAppName -Template '{Publisher} {Name} {Version}' -Name 'App 1.0' -Publisher 'Contoso' -Version '2.0' | Should BeExactly 'Contoso App 2.0'
        Get-AUPCMAppName -Template '{Name} {Arch} {Version}' -Name 'App' -Version '2.0' | Should BeExactly 'App 2.0'
        Get-AUPCMAppName -Template '' -Name 'App' -Version '2.0' -Arch 'x64' | Should BeExactly 'App x64 2.0'
    }
}

Describe 'Get-AUPContentLocation' {
    It 'builds the UNC folder from the pattern' {
        $location = Get-AUPContentLocation -ContentShare '\\gw1\Sources' -Name '7-Zip 24.08 (x64)' -Publisher 'Igor Pavlov' -Version '26.06' -Arch 'x64' -ComputerName 'OTHER'
        $location.Unc | Should BeExactly '\\gw1\Sources\Applications\Igor Pavlov\7-Zip\26.06_x64'
        $location.CopyTo | Should BeExactly $location.Unc
    }
    It 'writes through the local path on the share host' {
        $local = Join-Path $TestDrive 'Sources'
        New-Item -ItemType Directory -Path $local | Out-Null
        $location = Get-AUPContentLocation -ContentShare '\\GW1.corp.contoso.com\Sources' -ContentLocalPath $local -Name 'PuTTY' -Publisher 'Simon Tatham' -Version '0.85' -Arch 'x64' -ComputerName 'GW1'
        $location.CopyTo | Should BeExactly (Join-Path $local 'Applications\Simon Tatham\PuTTY\0.85_x64')
        $location.Unc | Should BeExactly '\\GW1.corp.contoso.com\Sources\Applications\Simon Tatham\PuTTY\0.85_x64'
    }
    It 'makes tokens safe as folder names and falls back for a blank publisher' {
        $location = Get-AUPContentLocation -ContentShare '\\srv\share' -FolderPattern '{Publisher}\{Name}\{Version}' -Name 'A/B: App' -Version '1.0' -ComputerName 'X'
        $location.Relative | Should BeExactly 'Unknown\A_B_ App\1.0'
    }
    It 'refuses a non-UNC share and a pattern that climbs out of it' {
        { Get-AUPContentLocation -ContentShare 'C:\Sources' -Name 'A' -Version '1' } | Should Throw 'UNC'
        { Get-AUPContentLocation -ContentShare '\\srv\share' -FolderPattern '..\{Name}' -Name 'A' -Version '1' } | Should Throw 'climb'
    }
}

Describe 'Copy-AUPPackageContent' {
    $source = Join-Path $TestDrive 'pkg'
    New-Item -ItemType Directory -Force -Path (Join-Path $source 'Files') | Out-Null
    Set-Content -Path (Join-Path $source 'install.cmd') -Value 'install' -Encoding ASCII
    Set-Content -Path (Join-Path $source 'Files\app.msi') -Value 'msi' -Encoding ASCII
    $destination = Join-Path $TestDrive 'share\App\1.0_x64'

    It 'copies and verifies every file' {
        $result = Copy-AUPPackageContent -Source $source -Destination $destination
        $result.Copied | Should Be $true
        $result.Files | Should Be 2
        Test-Path (Join-Path $destination 'Files\app.msi') | Should Be $true
    }
    It 'accepts the same content again without copying' {
        (Copy-AUPPackageContent -Source $source -Destination $destination).Copied | Should Be $false
    }
    It 'refuses different content unless -Force' {
        Set-Content -Path (Join-Path $destination 'install.cmd') -Value 'changed' -Encoding ASCII
        { Copy-AUPPackageContent -Source $source -Destination $destination } | Should Throw 'already exists with other files'
        (Copy-AUPPackageContent -Source $source -Destination $destination -Force).Copied | Should Be $true
        Get-Content (Join-Path $destination 'install.cmd') | Should BeExactly 'install'
    }
    It 'reports missing, changed and extra files' {
        $differences = Compare-AUPFolderHashes -Expected @{ a = '1'; b = '2' } -Actual @{ b = '3'; c = '4' }
        ($differences | Sort-Object) -join ',' | Should BeExactly 'different b,extra c,missing a'
    }
}

Describe 'Get-AUPDeploymentTypeParameters' {
    $plain = [pscustomobject]@{
        Format = 'Plain'; SourceFile = 'app.msi'; Sha256 = 'AB'; Scope = 'Machine'
        InstallCommand = 'install.cmd'; UninstallCommand = 'uninstall.cmd'; RepairCommand = ''
        Detection = [pscustomobject]@{ Type = 'MsiProductCode'; ProductCode = '{A}'; Version = '1.0' }
    }
    $psadt = [pscustomobject]@{
        Format = 'PSADT'; SourceFile = 'setup.exe'; Sha256 = 'CD'; Scope = 'User'
        InstallCommand = 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
        UninstallCommand = 'Invoke-AppDeployToolkit.exe -DeploymentType Uninstall -DeployMode Silent'
        RepairCommand = 'Invoke-AppDeployToolkit.exe -DeploymentType Repair -DeployMode Silent'
        Detection = [pscustomobject]@{ Type = 'ArpEntry'; DisplayName = 'App*'; Version = '2.0' }
    }

    It 'uses an MSI product code clause and the system context for a plain MSI package' {
        $dt = Get-AUPDeploymentTypeParameters -Manifest $plain -ApplicationName 'App x64 1.0' -ContentLocation '\\s\c\'
        $dt.DetectionClause | Should BeExactly '{A}'
        $dt.Parameters.DeploymentTypeName | Should BeExactly 'App x64 1.0 - Script'
        $dt.Parameters.InstallCommand | Should BeExactly 'install.cmd'
        $dt.Parameters.InstallationBehaviorType | Should BeExactly 'InstallForSystem'
        $dt.Parameters.Contains('RepairCommand') | Should Be $false
        $dt.Parameters.Contains('ScriptText') | Should Be $false
    }
    It 'uses script detection, repair and the user context for a per-user PSADT package' {
        $dt = Get-AUPDeploymentTypeParameters -Manifest $psadt -ApplicationName 'App x64 2.0' -ContentLocation '\\s\c\' -DetectionScript 'Write-Output 1'
        $dt.DetectionClause | Should BeNullOrEmpty
        $dt.Parameters.ScriptLanguage | Should BeExactly 'PowerShell'
        $dt.Parameters.ScriptText | Should BeExactly 'Write-Output 1'
        $dt.Parameters.RepairCommand | Should Match 'Repair'
        $dt.Parameters.InstallationBehaviorType | Should BeExactly 'InstallForUser'
        $dt.Parameters.LogonRequirementType | Should BeExactly 'OnlyWhenUserLoggedOn'
    }
    It 'needs a detection script when there is no product code' {
        { Get-AUPDeploymentTypeParameters -Manifest $psadt -ApplicationName 'A' -ContentLocation '\\s\c\' } | Should Throw 'Detect-Application.ps1'
    }
}

Describe 'Windows Installer deployment type' {
    $msi = [pscustomobject]@{
        Format = 'Plain'; SourceFile = 'app.msi'; Sha256 = 'AB'; Scope = 'Machine'
        InstallCommand = 'install.cmd'; UninstallCommand = 'uninstall.cmd'; RepairCommand = ''
        Detection = [pscustomobject]@{ Type = 'MsiProductCode'; ProductCode = '{A}'; Version = '1.0' }
        Msi = [pscustomobject]@{ File = 'Files\app.msi'; ProductCode = '{A}'; Install = 'msiexec.exe /i "app.msi" /qn'; Uninstall = 'msiexec.exe /x {A} /qn'; Repair = 'msiexec.exe /fomus {A} /qn' }
    }
    It 'is used for a Plain MSI package unless MsiDeploymentType is Script' {
        Test-AUPMsiDeploymentType -Manifest $msi -Settings ([pscustomobject]@{ MsiDeploymentType = 'WindowsInstaller' }) | Should Be $true
        Test-AUPMsiDeploymentType -Manifest $msi -Settings $null | Should Be $true
        Test-AUPMsiDeploymentType -Manifest $msi -Settings ([pscustomobject]@{ MsiDeploymentType = 'Script' }) | Should Be $false
        $noMsi = $msi.PSObject.Copy(); $noMsi.Msi = $null
        Test-AUPMsiDeploymentType -Manifest $noMsi -Settings $null | Should Be $false
        $arp = $msi.PSObject.Copy(); $arp.Detection = [pscustomobject]@{ Type = 'ArpEntry'; DisplayName = 'App*' }
        Test-AUPMsiDeploymentType -Manifest $arp -Settings $null | Should Be $false
    }
    It 'points at the MSI in Files and carries the msiexec commands, repair and source management' {
        $p = Get-AUPMsiDeploymentTypeParameters -Manifest $msi -ApplicationName 'App x64 1.0' -ContentLocation '\\s\c\Files\'
        $p.ContentLocation | Should BeExactly '\\s\c\Files\app.msi'
        $p.DeploymentTypeName | Should BeExactly 'App x64 1.0 - Windows Installer'
        $p.InstallCommand | Should BeExactly 'msiexec.exe /i "app.msi" /qn'
        $p.UninstallCommand | Should BeExactly 'msiexec.exe /x {A} /qn'
        $p.RepairCommand | Should BeExactly 'msiexec.exe /fomus {A} /qn'
        $p.SourceUpdateProductCode | Should BeExactly '{A}'
        $p.InstallationBehaviorType | Should BeExactly 'InstallForSystem'
        $p.UserInteractionMode | Should BeExactly 'Hidden'
        $p.Force | Should Be $true
        # Every key is a real Add-CMMsiDeploymentType parameter, when the console module is here
        $cmModule = if ($env:SMS_ADMIN_UI_PATH) { Join-Path (Split-Path $env:SMS_ADMIN_UI_PATH -Parent) 'ConfigurationManager.psd1' } else { '' }
        if ($cmModule -and (Test-Path $cmModule)) {
            Import-Module $cmModule -ErrorAction Stop
            $known = (Get-Command Add-CMMsiDeploymentType).Parameters.Keys
            foreach ($key in $p.Keys) { $known -contains $key | Should Be $true }
        }
    }
}
