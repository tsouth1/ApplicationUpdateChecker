# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.Analysis\AUP.Analysis.psd1') -Force
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Get-AUPInstallerType' {
    It 'detects <Expected> from its marker' -TestCases @(
        @{ Marker = 'NullsoftInst'; Expected = 'NSIS' }
        @{ Marker = 'Inno Setup Setup Data (6.2.0)'; Expected = 'InnoSetup' }
        @{ Marker = 'InstallShield'; Expected = 'InstallShield' }
        @{ Marker = '.wixburn'; Expected = 'WixBurn' }
        @{ Marker = 'Advanced Installer'; Expected = 'AdvancedInstaller' }
        @{ Marker = 'BitRock InstallBuilder'; Expected = 'BitRock' }
        @{ Marker = 'squirrel-install squirrel-uninstall'; Expected = 'Squirrel' }
        @{ Marker = ''; Expected = 'Unknown' }
    ) {
        param($Marker, $Expected)
        $file = New-TestInstallerFile -Path (Join-Path $TestDrive "t$([guid]::NewGuid().ToString('N')).exe") -Marker $Marker
        Get-AUPInstallerType -Path $file | Should BeExactly $Expected
    }
    It 'detects byte signatures: NSIS DEADBEEF, 7-Zip and RAR archives' {
        $nsis = New-TestInstallerFile -Path (Join-Path $TestDrive 'nsis.exe') -Bytes ([byte[]](0xEF, 0xBE, 0xAD, 0xDE))
        Get-AUPInstallerType -Path $nsis | Should BeExactly 'NSIS'
        $sevenZip = New-TestInstallerFile -Path (Join-Path $TestDrive '7z.exe') -Bytes ([byte[]](0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C))
        Get-AUPInstallerType -Path $sevenZip | Should BeExactly '7zSFX'
        $rar = New-TestInstallerFile -Path (Join-Path $TestDrive 'rar.exe') -Bytes ([byte[]](0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00))
        Get-AUPInstallerType -Path $rar | Should BeExactly 'WinRarSFX'
    }
    It 'detects an MSI by its extension or its OLE header' {
        $msi = New-TestMsi -Path (Join-Path $TestDrive 'app.msi')
        Get-AUPInstallerType -Path $msi | Should BeExactly 'MSI'
        $disguised = Join-Path $TestDrive 'app-msi.exe'
        Copy-Item $msi $disguised
        Get-AUPInstallerType -Path $disguised | Should BeExactly 'MSI'
    }
    It 'maps winget installer types' {
        ConvertFrom-AUPWinGetType 'nullsoft' | Should BeExactly 'NSIS'
        ConvertFrom-AUPWinGetType 'wix' | Should BeExactly 'MSI'
        ConvertFrom-AUPWinGetType 'burn' | Should BeExactly 'WixBurn'
        ConvertFrom-AUPWinGetType 'other' | Should BeExactly ''
    }
}

Describe 'File metadata' {
    It 'reads the PE architecture' {
        Get-AUPPeArchitecture -Path "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" | Should BeExactly 'x64'
        Get-AUPPeArchitecture -Path "$env:SystemRoot\SysWOW64\cmd.exe" | Should BeExactly 'x86'
        $text = Join-Path $TestDrive 'notpe.txt'
        Set-Content -Path $text -Value 'hello' -Encoding ASCII
        Get-AUPPeArchitecture -Path $text | Should BeExactly ''
    }
    It 'reads MSI properties and the platform' {
        $msi = New-TestMsi -Path (Join-Path $TestDrive 'props.msi') -Template 'Intel;1033'
        $info = Get-AUPMsiInfo -Path $msi
        $info.ProductCode | Should BeExactly '{11111111-2222-3333-4444-555555555555}'
        $info.ProductVersion | Should BeExactly '1.2.3'
        $info.Architecture | Should BeExactly 'x86'
    }
}

Describe '7-Zip payloads' {
    $listing = @(
        '7-Zip 26.06 (x64) : Copyright (c) 1999-2026 Igor Pavlov'
        ''
        'Listing archive: setup.exe'
        '--'
        'Path = setup.exe'
        'Type = 7z'
        '----------'
        'Path = docs'
        'Folder = +'
        'Size = 0'
        ''
        'Path = docs\readme.txt'
        'Folder = -'
        'Size = 120'
        ''
        'Path = app.msi'
        'Folder = -'
        'Size = 5000'
        ''
        'Path = tools\helper.exe'
        'Folder = -'
        'Size = 900'
    )

    It 'parses 7z l -slt output' {
        $entries = @(ConvertFrom-AUP7ZipListing -Lines $listing)
        $entries.Count | Should Be 4
        ($entries | Where-Object { $_.Name -eq 'docs' }).IsDirectory | Should Be $true
        ($entries | Where-Object { $_.Name -eq 'app.msi' }).Size | Should Be 5000
    }
    It 'prefers an MSI inside a self-extractor' {
        Select-AUPInnerInstaller -Entries (ConvertFrom-AUP7ZipListing -Lines $listing) | Should BeExactly 'app.msi'
    }
    It 'otherwise takes setup.exe, or the only EXE, or nothing' {
        $entry = { param($name, $size) [pscustomobject]@{ Name = $name; Size = $size; IsDirectory = $false } }
        Select-AUPInnerInstaller -Entries @((& $entry 'bin\tool.exe' 10), (& $entry 'Setup.exe' 5)) | Should BeExactly 'Setup.exe'
        Select-AUPInnerInstaller -Entries @((& $entry 'bin\only.exe' 10), (& $entry 'a.txt' 5)) | Should BeExactly 'bin\only.exe'
        Select-AUPInnerInstaller -Entries @((& $entry '7zFM.exe' 10), (& $entry '7zG.exe' 5)) | Should BeExactly ''
    }
}

Describe 'Get-AUPArpNamePattern' {
    It 'turns versions into wildcards and keeps the architecture: <Name>' -TestCases @(
        @{ Name = '7-Zip 24.08 (x64)'; Expected = '7-Zip*(x64)*' }
        @{ Name = 'WinSCP 6.3.4'; Expected = 'WinSCP*' }
        @{ Name = 'Microsoft Visual C++ 2015-2022 Redistributable (x64)'; Expected = 'Microsoft Visual C++ 2015-2022 Redistributable (x64)*' }
        @{ Name = 'Install Foo version 2.1'; Expected = 'Foo*' }
        @{ Name = 'Odd [name] 1.0'; Expected = 'Odd ?name?*' }
    ) {
        param($Name, $Expected)
        Get-AUPArpNamePattern $Name | Should BeExactly $Expected
    }
}

Describe 'Get-AUPInstallerAnalysis' {
    Mock -ModuleName AUP.Analysis Find-AUP7Zip { $null }

    It 'analyses an MSI: product code detection, no confirmation-type switches' {
        $msi = New-TestMsi -Path (Join-Path $TestDrive 'a.msi')
        $analysis = Get-AUPInstallerAnalysis -Path $msi -AppName 'Test App 1.0' -Version '1.2.3'
        $analysis.InstallerType | Should BeExactly 'MSI'
        $analysis.ProductCode | Should BeExactly '{11111111-2222-3333-4444-555555555555}'
        $analysis.InstallArgs | Should BeExactly ''
        $analysis.UninstallMethod | Should BeExactly 'MsiProductCode'
        $analysis.Detection.Type | Should BeExactly 'MsiProductCode'
        $analysis.Detection.Version | Should BeExactly '1.2.3'
    }
    It 'adds ALLUSERS=1 to a per-user MSI' {
        $msi = New-TestMsi -Path (Join-Path $TestDrive 'peruser.msi') -Properties @{ ALLUSERS = '' }
        $analysis = Get-AUPInstallerAnalysis -Path $msi -AppName 'Test' -Version '1.2.3'
        $analysis.InstallArgs | Should BeExactly 'ALLUSERS=1'
        $analysis.Notes | Should Match 'per-user'
    }
    It 'uses the switch database for NSIS, with an Add/Remove Programs detection' {
        $exe = New-TestInstallerFile -Path (Join-Path $TestDrive 'nsis-setup.exe') -Marker 'NullsoftInst'
        $analysis = Get-AUPInstallerAnalysis -Path $exe -AppName 'Notepad++ 8.6 (64-bit x64)' -Version '8.9'
        $analysis.InstallArgs | Should BeExactly '/S'
        $analysis.UninstallArgs | Should BeExactly '/S'
        $analysis.UninstallMethod | Should BeExactly 'Arp'
        $analysis.SwitchSource | Should BeExactly 'Database'
        $analysis.Detection.Type | Should BeExactly 'ArpEntry'
        $analysis.Detection.DisplayName | Should BeExactly 'Notepad++*(64-bit x64)*'
        $analysis.Detection.Version | Should BeExactly '8.9'
    }
    It 'takes silent switches from a matching winget manifest' {
        $exe = New-TestInstallerFile -Path (Join-Path $TestDrive 'custom.exe')
        $hint = [pscustomobject]@{ Type = 'exe'; Silent = '/quiet'; SilentWithProgress = ''; Custom = '/nodesktop'; Scope = 'machine' }
        $analysis = Get-AUPInstallerAnalysis -Path $exe -AppName 'Custom' -Version '1.0' -ManifestHint $hint
        $analysis.InstallArgs | Should BeExactly '/quiet /nodesktop'
        $analysis.SwitchSource | Should BeExactly 'WinGetManifest'
    }
    It 'names the framework from the manifest when the binary scan cannot' {
        $exe = New-TestInstallerFile -Path (Join-Path $TestDrive 'plain.exe')
        $hint = [pscustomobject]@{ Type = 'inno'; Silent = ''; SilentWithProgress = ''; Custom = ''; Scope = '' }
        $analysis = Get-AUPInstallerAnalysis -Path $exe -AppName 'Plain' -Version '1.0' -ManifestHint $hint
        $analysis.InstallerType | Should BeExactly 'InnoSetup'
        $analysis.InstallArgs | Should Match 'VERYSILENT'
    }
    It 'ignores a manifest that describes a different installer type' {
        $exe = New-TestInstallerFile -Path (Join-Path $TestDrive 'nsis2.exe') -Marker 'NullsoftInst'
        $hint = [pscustomobject]@{ Type = 'inno'; Silent = '/VERYSILENT'; SilentWithProgress = ''; Custom = ''; Scope = '' }
        $analysis = Get-AUPInstallerAnalysis -Path $exe -AppName 'X' -Version '1.0' -ManifestHint $hint
        $analysis.InstallArgs | Should BeExactly '/S'
        $analysis.Notes | Should Match 'manifest switches not used'
    }
    It 'leaves an unknown EXE without switches, and says so' {
        $exe = New-TestInstallerFile -Path (Join-Path $TestDrive 'mystery.exe')
        $analysis = Get-AUPInstallerAnalysis -Path $exe -AppName 'Mystery' -Version '1.0'
        $analysis.InstallerType | Should BeExactly 'Unknown'
        $analysis.InstallArgs | Should BeExactly ''
        $analysis.Notes | Should Match 'set InstallArgs'
    }
    It 'runs a self-extractor as a custom installer when 7-Zip is missing' {
        $exe = New-TestInstallerFile -Path (Join-Path $TestDrive 'sfx.exe') -Bytes ([byte[]](0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C))
        $analysis = Get-AUPInstallerAnalysis -Path $exe -AppName 'Sfx' -Version '1.0'
        $analysis.PayloadMode | Should BeExactly 'Direct'
        $analysis.UninstallMethod | Should BeExactly 'Arp'
        Get-AUPEffectiveInstallerType $analysis | Should BeExactly '7zSFX'
        $analysis.Notes | Should Match '7-Zip is not installed'
    }
    It 'marks MSIX and ZIP files as not packageable' {
        $zip = Join-Path $TestDrive 'app.zip'
        Set-Content -Path $zip -Value 'x' -Encoding ASCII
        (Get-AUPInstallerAnalysis -Path $zip -AppName 'Zip' -Version '1').Packageable | Should Be $false
    }
}
