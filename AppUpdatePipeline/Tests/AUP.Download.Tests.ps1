# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.Download\AUP.Download.psd1') -Force

$sampleManifest = @'
# Sample winget installer manifest
PackageIdentifier: Test.App
PackageVersion: 1.2.3
InstallerType: msi
Scope: machine
Installers:
- Architecture: x86
  InstallerUrl: https://example.test/app-x86.msi
  InstallerSha256: AAA
- Architecture: x64
  InstallerUrl: https://example.test/app-x64.msi
  InstallerSha256: BBB
  InstallerSwitches:
    Silent: /qn
- Architecture: x64
  InstallerType: exe
  InstallerLocale: de-DE
  InstallerUrl: "https://example.test/app-x64.exe"
  InstallerSha256: CCC
ManifestType: installer
ManifestVersion: 1.6.0
'@

Describe 'Read-InstallerManifest' {
    $manifest = Read-InstallerManifest -Yaml $sampleManifest

    It 'reads the top-level values' {
        $manifest.Root['PackageIdentifier'] | Should BeExactly 'Test.App'
        $manifest.Root['InstallerType'] | Should BeExactly 'msi'
        $manifest.Root['ManifestType'] | Should BeExactly 'installer'
    }
    It 'reads one entry per installer, including items at column 0' {
        $manifest.Installers.Count | Should Be 3
        $manifest.Installers[1]['InstallerUrl'] | Should BeExactly 'https://example.test/app-x64.msi'
    }
    It 'keeps InstallerSwitches values under a prefixed key and unquotes values' {
        $manifest.Installers[1].ContainsKey('Silent') | Should Be $false
        $manifest.Installers[1]['InstallerSwitches.Silent'] | Should BeExactly '/qn'
        $manifest.Installers[2]['InstallerUrl'] | Should BeExactly 'https://example.test/app-x64.exe'
    }
    It 'reads top-level InstallerSwitches and skips other nested blocks' {
        $yaml = @'
PackageIdentifier: Test.Exe
InstallerSwitches:
  Silent: /S
  Custom: /NoDesktop
AppsAndFeaturesEntries:
- DisplayName: Test
Installers:
  - Architecture: x64
    InstallerType: nullsoft
    InstallerUrl: https://example.test/setup.exe
    Dependencies:
      PackageDependencies:
      - PackageIdentifier: Other.App
ManifestType: installer
'@
        $parsed = Read-InstallerManifest -Yaml $yaml
        $parsed.Root['InstallerSwitches.Silent'] | Should BeExactly '/S'
        $parsed.Root['InstallerSwitches.Custom'] | Should BeExactly '/NoDesktop'
        $parsed.Root['ManifestType'] | Should BeExactly 'installer'
        $parsed.Installers.Count | Should Be 1
        $parsed.Installers[0]['InstallerType'] | Should BeExactly 'nullsoft'
        $parsed.Installers[0].ContainsKey('PackageIdentifier') | Should Be $false
        $parsed.Installers[0].ContainsKey('Dependencies.PackageIdentifier') | Should Be $false
    }
}

Describe 'Select-Installer' {
    $manifest = Read-InstallerManifest -Yaml $sampleManifest

    It 'prefers the requested architecture, then locale, then msi over exe' {
        (Select-Installer -Manifest $manifest -Arch 'x64' -PreferredScope 'machine').Sha256 | Should BeExactly 'BBB'
    }
    It 'falls back to x86 when the architecture is missing' {
        (Select-Installer -Manifest $manifest -Arch 'arm64' -PreferredScope 'machine').Sha256 | Should BeExactly 'AAA'
    }
    It 'inherits the top-level installer type' {
        (Select-Installer -Manifest $manifest -Arch 'x64' -PreferredScope 'machine').Type | Should BeExactly 'msi'
    }
    It 'returns the silent switches and scope of the chosen installer' {
        $chosen = Select-Installer -Manifest $manifest -Arch 'x64' -PreferredScope 'machine'
        $chosen.Silent | Should BeExactly '/qn'
        $chosen.Scope | Should BeExactly 'machine'
    }
}

Describe 'Naming helpers' {
    It 'Get-FolderName drops the installed version from the name' {
        Get-FolderName -Application 'WinSCP 6.3.4' -Version '6.7' | Should BeExactly 'WinSCP_6.7'
        Get-FolderName -Application 'Notepad++' -Version '8.9.9.1' | Should BeExactly 'Notepad++_8.9.9.1'
        Get-FolderName -Application 'App: Tool' -Version '1.0' | Should BeExactly 'App_ Tool_1.0'
    }
    It 'Get-ManifestFolder builds the winget-pkgs path' {
        Get-ManifestFolder -Id 'AnalogDevices.LTspice' -Version '26.1.1.1' | Should BeExactly 'manifests/a/AnalogDevices/LTspice/26.1.1.1'
    }
    It 'Get-InstallerFileName uses the last segment with an installer extension' {
        Get-InstallerFileName -Url 'https://sourceforge.test/WinSCP-6.7.msi/download' -Type '' -FallbackName 'x' | Should BeExactly 'WinSCP-6.7.msi'
        Get-InstallerFileName -Url 'https://example.test/My%20App.exe' -Type '' -FallbackName 'x' | Should BeExactly 'My App.exe'
    }
    It 'Get-InstallerFileName falls back to the type extension' {
        Get-InstallerFileName -Url 'https://example.test/download?id=1' -Type 'wix' -FallbackName 'App_1' | Should BeExactly 'App_1.msi'
        Get-InstallerFileName -Url 'https://example.test/download?id=1' -Type '' -FallbackName 'App_1' | Should BeExactly 'App_1.exe'
    }
}

Describe 'Resolve-DownloadPlan' {
    It 'reads the id and folder from a winget-pkgs tree URL' {
        $plan = Resolve-DownloadPlan -Row ([pscustomobject]@{ DownloadUrl = 'https://github.com/microsoft/winget-pkgs/tree/master/manifests/7/7zip/7zip/26.06'; LatestVersion = '26.06' })
        $plan.Id | Should BeExactly '7zip.7zip'
        $plan.ManifestFolder | Should BeExactly 'manifests/7/7zip/7zip/26.06'
    }
    It 'maps winget: URLs to the manifest folder, and msstore to store only' {
        $plan = Resolve-DownloadPlan -Row ([pscustomobject]@{ DownloadUrl = 'winget:winget/Notepad++.Notepad++'; LatestVersion = '8.9' })
        $plan.ManifestFolder | Should BeExactly 'manifests/n/Notepad++/Notepad++/8.9'
        $plan = Resolve-DownloadPlan -Row ([pscustomobject]@{ DownloadUrl = 'winget:msstore/9NBLGGH4NNS1'; LatestVersion = '1' })
        $plan.StoreOnly | Should Be $true
        $plan.ManifestFolder | Should BeExactly ''
    }
    It 'strips the Scoop rename suffix from direct URLs' {
        $plan = Resolve-DownloadPlan -Row ([pscustomobject]@{ DownloadUrl = 'https://example.test/git.7z.exe#/dl.7z'; LatestVersion = '2' })
        $plan.DirectUrl | Should BeExactly 'https://example.test/git.7z.exe'
    }
    It 'uses a dotted SourceId when there is no URL' {
        $plan = Resolve-DownloadPlan -Row ([pscustomobject]@{ DownloadUrl = ''; SourceId = 'WinSCP.WinSCP'; LatestVersion = '6.7.1' })
        $plan.ManifestFolder | Should BeExactly 'manifests/w/WinSCP/WinSCP/6.7.1'
    }
}

Describe 'Save-FromUrl' {
    Mock -ModuleName AUP.Download Write-AUPLog { }
    $content = 'installer bytes'
    $tempFile = Join-Path $TestDrive 'hash.bin'
    [IO.File]::WriteAllText($tempFile, $content)
    $goodHash = (Get-FileHash $tempFile -Algorithm SHA256).Hash

    Mock -ModuleName AUP.Download Save-AUPWebFile { [IO.File]::WriteAllText($Destination, 'installer bytes'); $Destination } -ParameterFilter { $Url -like '*file*' }
    Mock -ModuleName AUP.Download Save-AUPWebFile { [IO.File]::WriteAllText($Destination, "  <!DOCTYPE html><html></html>"); $Destination } -ParameterFilter { $Url -like '*page*' }

    It 'reports HashChecked when the SHA256 matches' {
        $dest = Join-Path $TestDrive 'ok.msi'
        $result = Save-FromUrl -Url 'https://example.test/file' -Destination $dest -Sha256 $goodHash
        $result.HashChecked | Should Be $true
        Test-Path $dest | Should Be $true
    }
    It 'deletes the file and throws on a hash mismatch' {
        $dest = Join-Path $TestDrive 'bad.msi'
        { Save-FromUrl -Url 'https://example.test/file' -Destination $dest -Sha256 ('0' * 64) } | Should Throw 'SHA256 mismatch'
        Test-Path $dest | Should Be $false
    }
    It 'keeps a mismatched file with -SkipHashCheck and returns a warning' {
        $dest = Join-Path $TestDrive 'kept.msi'
        $result = Save-FromUrl -Url 'https://example.test/file' -Destination $dest -Sha256 ('0' * 64) -SkipHashCheck
        $result.HashChecked | Should Be $false
        $result.Warning | Should Match 'kept because of -SkipHashCheck$'
        Test-Path $dest | Should Be $true
    }
    It 'rejects a web page served in place of the file' {
        $dest = Join-Path $TestDrive 'page.exe'
        { Save-FromUrl -Url 'https://example.test/page' -Destination $dest -Sha256 '' } | Should Throw 'web page instead of a file'
        Test-Path $dest | Should Be $false
    }
}

Describe 'Save-AppInstaller' {
    Mock -ModuleName AUP.Download Write-AUPLog { }

    It 'skips a folder that already has an installer unless -Force' {
        $out = Join-Path $TestDrive 'dl'
        New-Item -ItemType Directory -Path (Join-Path $out 'Tool_1.0') -Force | Out-Null
        Set-Content -Path (Join-Path $out 'Tool_1.0\setup.exe') -Value 'x'
        $result = Save-AppInstaller -Row ([pscustomobject]@{ Application = 'Tool'; LatestVersion = '1.0'; DownloadUrl = '' }) -OutputDirectory $out
        $result.Status | Should BeExactly 'AlreadyDownloaded'
    }
    It 'fails cleanly and removes the empty folder when nothing can be downloaded' {
        $out = Join-Path $TestDrive 'dl2'
        $result = Save-AppInstaller -Row ([pscustomobject]@{ Application = 'NoSuchApp'; LatestVersion = '1.0'; DownloadUrl = '' }) -OutputDirectory $out
        $result.Status | Should BeExactly 'Failed'
        $result.Error | Should BeExactly 'No download URL or WinGet id for this row'
        Test-Path (Join-Path $out 'NoSuchApp_1.0') | Should Be $false
    }
}
