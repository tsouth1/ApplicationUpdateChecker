# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.Analysis\AUP.Analysis.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.Package\AUP.Package.psd1') -Force
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

$hasPsadt = [bool](Get-Module -ListAvailable -Name PSAppDeployToolkit | Where-Object { $_.Version.Major -ge 4 })

function New-Analysis([hashtable]$Values) {
    $analysis = [ordered]@{
        File = 'C:\in\setup.exe'; InstallerType = 'NSIS'; ProductCode = ''; Scope = 'Machine'; PayloadMode = 'Direct'
        InnerInstaller = ''; InnerType = ''; InstallArgs = '/S'; UninstallArgs = '/S'; UninstallMethod = 'Arp'
        SwitchSource = 'Database'; Packageable = $true; Architecture = 'x64'; Notes = ''
        Detection = [pscustomobject]@{ Type = 'ArpEntry'; DisplayName = 'Test App*'; Version = '2.0'; Scope = 'Machine' }
    }
    foreach ($key in $Values.Keys) { $analysis[$key] = $Values[$key] }
    [pscustomobject]$analysis
}

function New-MsiAnalysis([string]$File = 'C:\in\app.msi') {
    New-Analysis @{
        File = $File; InstallerType = 'MSI'; ProductCode = '{11111111-2222-3333-4444-555555555555}'
        InstallArgs = ''; UninstallArgs = ''; UninstallMethod = 'MsiProductCode'
        Detection = [pscustomobject]@{ Type = 'MsiProductCode'; ProductCode = '{11111111-2222-3333-4444-555555555555}'; Version = '1.2.3' }
    }
}

function New-Recipe([hashtable]$Values) {
    $recipe = [ordered]@{ Format = 'Auto'; InstallArgs = ''; UninstallArgs = ''; UninstallCommand = ''; CloseProcesses = @(); SuccessExitCodes = @()
                          PreInstall = ''; PostInstall = ''; PreUninstall = ''; PostUninstall = ''; Detection = $null }
    foreach ($key in $Values.Keys) { $recipe[$key] = $Values[$key] }
    [pscustomobject]$recipe
}

Describe 'Resolve-AUPPackageSpec' {
    It 'makes a plain package for an MSI, with no confirmation needed' {
        $spec = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{})
        $spec.Format | Should BeExactly 'Plain'
        $spec.Type | Should BeExactly 'MSI'
        $spec.InstallerFile | Should BeExactly 'app.msi'
        $spec.NeedsConfirmation | Should Be $false
    }
    It 'makes a PSADT package for an EXE, needing confirmation' {
        $spec = Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe (New-Recipe @{})
        $spec.Format | Should BeExactly 'PSADT'
        $spec.NeedsConfirmation | Should Be $true
        $spec.InstallArgs | Should BeExactly '/S'
    }
    It 'uses PSADT for an MSI with processes to close or extra steps' {
        (Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ CloseProcesses = @('app.exe') })).Format | Should BeExactly 'PSADT'
        (Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ PostInstall = 'Remove-Item x' })).Format | Should BeExactly 'PSADT'
    }
    It 'lets the recipe override switches, uninstall and format' {
        $recipe = New-Recipe @{ Format = 'PSADT'; InstallArgs = '/S /NoDesktop'; UninstallCommand = '"C:\App\un.exe" /S'; CloseProcesses = 'app.exe; helper' }
        $spec = Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe $recipe
        $spec.InstallArgs | Should BeExactly '/S /NoDesktop'
        $spec.UninstallMethod | Should BeExactly 'Command'
        ($spec.CloseProcesses -join ',') | Should BeExactly 'app,helper'
    }
    It 'changes the switch key when anything confirmed changes' {
        $a = Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe (New-Recipe @{})
        $b = Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe (New-Recipe @{ InstallArgs = '/S /D=C:\x' })
        $c = Resolve-AUPPackageSpec -Analysis (New-Analysis @{ Detection = [pscustomobject]@{ Type = 'ArpEntry'; DisplayName = 'Other*'; Version = '2.0' } }) -Recipe (New-Recipe @{})
        $a.SwitchKey | Should Not Be $b.SwitchKey
        $a.SwitchKey | Should Not Be $c.SwitchKey
    }
    It 'runs the inner installer of an unpacked self-extractor' {
        $analysis = New-Analysis @{ InstallerType = '7zSFX'; PayloadMode = 'Extract'; InnerInstaller = 'sub\inner.msi'; InnerType = 'MSI'; ProductCode = '{A}'; UninstallMethod = 'MsiProductCode' }
        $spec = Resolve-AUPPackageSpec -Analysis $analysis -Recipe (New-Recipe @{})
        $spec.Type | Should BeExactly 'MSI'
        $spec.InstallerFile | Should BeExactly 'sub\inner.msi'
    }
}

Describe 'Test-AUPPackageSpec' {
    It 'accepts a complete spec' {
        @(Test-AUPPackageSpec -Spec (Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe $null) -Analysis (New-Analysis @{})).Count | Should Be 0
    }
    It 'needs silent switches for an EXE' {
        $analysis = New-Analysis @{ InstallArgs = '' }
        (Test-AUPPackageSpec -Spec (Resolve-AUPPackageSpec -Analysis $analysis -Recipe $null) -Analysis $analysis) -join ' ' | Should Match 'InstallArgs'
    }
    It 'refuses an uninstall pattern that would match every entry' {
        $analysis = New-Analysis @{ Detection = [pscustomobject]@{ Type = 'ArpEntry'; DisplayName = '*'; Version = '1' } }
        (Test-AUPPackageSpec -Spec (Resolve-AUPPackageSpec -Analysis $analysis -Recipe $null) -Analysis $analysis) -join ' ' | Should Match 'names the app'
    }
    It 'needs an uninstall command for a plain EXE wrapper' {
        $analysis = New-Analysis @{}
        $spec = Resolve-AUPPackageSpec -Analysis $analysis -Recipe (New-Recipe @{ Format = 'Plain' })
        (Test-AUPPackageSpec -Spec $spec -Analysis $analysis) -join ' ' | Should Match 'UninstallCommand'
    }
    It 'rejects types that are not packaged' {
        $analysis = New-Analysis @{ InstallerType = 'Msix'; Packageable = $false; UninstallMethod = 'None' }
        (Test-AUPPackageSpec -Spec (Resolve-AUPPackageSpec -Analysis $analysis -Recipe $null) -Analysis $analysis) -join ' ' | Should Match 'not packaged'
    }
}

Describe 'Generated wrappers and PSADT code' {
    It 'writes msiexec wrappers with logs, escaping % for cmd' {
        $spec = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ InstallArgs = 'ALLUSERS=1 DIR="%ProgramFiles%\X"' })
        $wrapper = New-AUPPlainWrapper -Spec $spec -AppName 'Test App' -Version '1.2.3'
        $wrapper.Install | Should Match ([regex]::Escape('msiexec.exe /i "%~dp0Files\app.msi" /qn /norestart ALLUSERS=1 DIR="%%ProgramFiles%%\X"'))
        $wrapper.Install | Should Match 'AUP_Test_App_1.2.3_Install.log'
        $wrapper.Uninstall | Should Match ([regex]::Escape('msiexec.exe /x {11111111-2222-3333-4444-555555555555} /qn /norestart'))
        $wrapper.Install | Should Match 'exit /b %ERRORLEVEL%'
    }
    It 'installs an EXE with Start-ADTProcess and uninstalls it from Add/Remove Programs' {
        $spec = Resolve-AUPPackageSpec -Analysis (New-Analysis @{ InstallerType = 'InnoSetup'; InstallArgs = "/VERYSILENT /DIR='x'" }) -Recipe $null
        Get-AUPPsadtInstallCode -Spec $spec | Should BeExactly "    Start-ADTProcess -FilePath (Join-Path -Path `$adtSession.DirFiles -ChildPath 'setup.exe') -ArgumentList '/VERYSILENT /DIR=''x'''"
        Get-AUPPsadtUninstallCode -Spec $spec | Should BeExactly "    Uninstall-ADTApplication -Name 'Test App*' -NameMatch Wildcard -ApplicationType EXE -ArgumentList '/S'"
    }
    It 'uses Start-ADTMsiProcess for MSI install and product code uninstall' {
        $spec = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ InstallArgs = 'ALLUSERS=1'; SuccessExitCodes = @(0, 1638) })
        Get-AUPPsadtInstallCode -Spec $spec | Should Match "Start-ADTMsiProcess -Action Install .*'app.msi'\) -AdditionalArgumentList 'ALLUSERS=1' -SuccessExitCodes 0, 1638"
        Get-AUPPsadtUninstallCode -Spec $spec | Should Match "Start-ADTMsiProcess -Action Uninstall -ProductCode '\{11111111-2222-3333-4444-555555555555\}'"
    }
    It 'runs an uninstall command from the recipe' {
        $spec = Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe (New-Recipe @{ UninstallCommand = '"%ProgramFiles%\App\uninst.exe" /S' })
        Get-AUPPsadtUninstallCode -Spec $spec | Should BeExactly "    Start-ADTProcess -FilePath ([Environment]::ExpandEnvironmentVariables('%ProgramFiles%\App\uninst.exe')) -ArgumentList '/S'"
    }
    It 'splits command lines' {
        (Split-AUPCommandLine '"C:\A B\u.exe" /S /x').FilePath | Should BeExactly 'C:\A B\u.exe'
        (Split-AUPCommandLine 'C:\App\u.exe /S').Arguments | Should BeExactly '/S'
        (Split-AUPCommandLine 'MsiExec.exe /X{1}').FilePath | Should BeExactly 'MsiExec.exe'
    }
}

Describe 'Edit-AUPPsadtScript' {
    $template = @"
`$adtSession = @{
    AppVendor = ''
    AppName = ''
    AppVersion = ''
    AppArch = ''
    AppSuccessExitCodes = @(0)
    AppProcessesToClose = @()  # Example
    AppScriptAuthor = '<author name>'
}
function Install-ADTDeployment {
    ## <Perform Pre-Installation tasks here>

    ## <Perform Installation tasks here>

    ## <Perform Post-Installation tasks here>

    ## Display a message at the end of the install.
    if (!`$adtSession.UseDefaultMsi)
    {
        Show-ADTInstallationPrompt -Message 'Sample' -NoWait
    }
}
function Uninstall-ADTDeployment {
    ## <Perform Pre-Uninstallation tasks here>

    ## <Perform Uninstallation tasks here>

    ## <Perform Post-Uninstallation tasks here>
}
function Repair-ADTDeployment {
    ## <Perform Repair tasks here>
}
"@ -replace "`r?`n", "`r`n"

    $recipe = New-Recipe @{ CloseProcesses = @('app'); PreInstall = 'Write-ADTLogEntry -Message ''pre'''; SuccessExitCodes = @(0, 3010) }
    $spec = Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe $recipe
    $text = Edit-AUPPsadtScript -Template $template -Spec $spec -AppName 'Test $App' -Publisher "O'Brien" -Version '2.0' -Architecture 'x64'

    It 'fills in the session values, keeping $ and quotes literal' {
        $text | Should Match ([regex]::Escape("AppName = 'Test `$App'"))
        $text | Should Match ([regex]::Escape("AppVendor = 'O''Brien'"))
        $text | Should Match ([regex]::Escape("AppProcessesToClose = @('app')"))
        $text | Should Match ([regex]::Escape('AppSuccessExitCodes = @(0, 3010)'))
        $text | Should Match ([regex]::Escape("AppScriptAuthor = 'AppUpdatePipeline'"))
    }
    It 'inserts install, uninstall, repair and pre-install code after their markers' {
        $text | Should Match "Pre-Installation tasks here>\r\n    Write-ADTLogEntry -Message 'pre'"
        $text | Should Match 'Installation tasks here>\r\n    Start-ADTProcess'
        $text | Should Match 'Uninstallation tasks here>\r\n    Uninstall-ADTApplication'
        $text | Should Match 'Repair tasks here>\r\n    Start-ADTProcess'
    }
    It 'removes the sample end-of-install prompt' {
        $text | Should Not Match 'Show-ADTInstallationPrompt'
    }
    It 'produces a script that parses' {
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$errors)
        @($errors).Count | Should Be 0
    }
    It 'throws when a template section is missing' {
        { Edit-AUPPsadtScript -Template "AppName = ''" -Spec $spec -AppName 'x' } | Should Throw
    }
}

Describe 'New-AUPDetectionScript' {
    It 'writes a script that parses for each detection type' {
        foreach ($detection in @(
            [pscustomobject]@{ Type = 'MsiProductCode'; ProductCode = '{A}'; Version = '1.0' }
            [pscustomobject]@{ Type = 'ArpEntry'; DisplayName = "O'Brien*"; Version = '1.0'; Scope = 'User' }
            [pscustomobject]@{ Type = 'File'; Path = '%ProgramFiles%\x.exe'; Version = '1.0' })) {
            $errors = $null
            [void][Management.Automation.Language.Parser]::ParseInput((New-AUPDetectionScript -Detection $detection -AppName 'A' -Version '1'), [ref]$null, [ref]$errors)
            @($errors).Count | Should Be 0
        }
    }
    It 'detects a file at or above the version, and nothing below it' {
        $script = Join-Path $TestDrive 'detect.ps1'
        $found = [pscustomobject]@{ Type = 'File'; Path = '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe'; Version = '1.0' }
        [IO.File]::WriteAllText($script, (New-AUPDetectionScript -Detection $found))
        & $script | Should BeExactly 'Installed'
        $tooNew = [pscustomobject]@{ Type = 'File'; Path = '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe'; Version = '999.0' }
        [IO.File]::WriteAllText($script, (New-AUPDetectionScript -Detection $tooNew))
        & $script | Should BeNullOrEmpty
    }
    It 'rejects an unknown detection type' {
        { New-AUPDetectionScript -Detection ([pscustomobject]@{ Type = 'Magic'; Version = '1' }) } | Should Throw
    }
}

Describe 'New-AUPPackage and Test-AUPPackage (plain MSI)' {
    $msi = New-TestMsi -Path (Join-Path $TestDrive 'app.msi')
    $analysis = New-MsiAnalysis -File $msi
    $spec = Resolve-AUPPackageSpec -Analysis $analysis -Recipe $null
    $destination = Join-Path $TestDrive 'Packages\Test App_1.2.3_x64'
    $package = New-AUPPackage -InstallerPath $msi -Analysis $analysis -Spec $spec -Destination $destination -AppName 'Test App' -Publisher 'Test' -Version '1.2.3' -ManifestData @{ AppId = 'test-app' }

    It 'builds the folder with wrappers, Files, detection and manifest' {
        $package.Format | Should BeExactly 'Plain'
        foreach ($file in 'install.cmd', 'uninstall.cmd', 'Files\app.msi', 'Detect-Application.ps1', 'stage-manifest.json') {
            Test-Path (Join-Path $destination $file) | Should Be $true
        }
        $package.Commands.Install | Should BeExactly 'install.cmd'
    }
    It 'records the package in stage-manifest.json' {
        $manifest = Get-Content (Join-Path $destination 'stage-manifest.json') -Raw | ConvertFrom-Json
        $manifest.AppId | Should BeExactly 'test-app'
        $manifest.ProductCode | Should BeExactly '{11111111-2222-3333-4444-555555555555}'
        $manifest.InstallerFile | Should BeExactly 'Files\app.msi'
        $manifest.Sha256 | Should BeExactly (Get-FileHash $msi -Algorithm SHA256).Hash
        $manifest.Detection.Type | Should BeExactly 'MsiProductCode'
        $manifest.Msi.File | Should BeExactly 'Files\app.msi'
        $manifest.Msi.Install | Should Match '^msiexec\.exe /i "app\.msi" /qn /norestart'
    }
    It 'passes the dry check' {
        @(Test-AUPPackage -Path $destination).Count | Should Be 0
    }
    It 'refuses to replace an existing folder without -Force' {
        { New-AUPPackage -InstallerPath $msi -Analysis $analysis -Spec $spec -Destination $destination -AppName 'Test App' -Version '1.2.3' } | Should Throw
    }
    It 'reports a missing or changed installer' {
        Set-Content -Path (Join-Path $destination 'Files\app.msi') -Value 'changed' -Encoding ASCII
        (Test-AUPPackage -Path $destination) -join ' ' | Should Match 'SHA256'
        Remove-Item (Join-Path $destination 'Files\app.msi')
        (Test-AUPPackage -Path $destination) -join ' ' | Should Match 'Installer missing'
    }
    It 'leaves no folder behind when the spec cannot be packaged' {
        $bad = New-Analysis @{ File = $msi; InstallArgs = '' }
        $badSpec = Resolve-AUPPackageSpec -Analysis $bad -Recipe $null
        $target = Join-Path $TestDrive 'Packages\Bad'
        { New-AUPPackage -InstallerPath $msi -Analysis $bad -Spec $badSpec -Destination $target -AppName 'Bad' -Version '1' } | Should Throw
        Test-Path $target | Should Be $false
    }
    It 'stops before Windows path limits are hit' {
        $deep = Join-Path $TestDrive ('x' * 200)
        $psadtSpec = Resolve-AUPPackageSpec -Analysis $analysis -Recipe (New-Recipe @{ Format = 'PSADT' })
        { New-AUPPackage -InstallerPath $msi -Analysis $analysis -Spec $psadtSpec -Destination $deep -AppName 'X' -Version '1' } | Should Throw 'too long'
    }
}

Describe 'Self-extractor with 7-Zip' {
    $sevenZip = Find-AUP7Zip
    $sfxModule = if ($sevenZip) { Join-Path (Split-Path $sevenZip) '7z.sfx' } else { '' }
    if (-not $sfxModule -or -not (Test-Path $sfxModule)) {
        It 'needs 7-Zip with its 7z.sfx module' -Skip { }
        return
    }

    # A real 7-Zip self-extractor around a test MSI and a text file
    $content = Join-Path $TestDrive 'sfx-content'
    New-Item -ItemType Directory -Force -Path (Join-Path $content 'docs') | Out-Null
    [void](New-TestMsi -Path (Join-Path $content 'inner.msi'))
    Set-Content -Path (Join-Path $content 'docs\readme.txt') -Value 'readme' -Encoding ASCII
    $archive = Join-Path $TestDrive 'payload.7z'
    & $sevenZip a $archive (Join-Path $content '*') | Out-Null
    $sfx = Join-Path $TestDrive 'app-sfx.exe'
    [IO.File]::WriteAllBytes($sfx, [byte[]]([IO.File]::ReadAllBytes($sfxModule) + [IO.File]::ReadAllBytes($archive)))

    $analysis = Get-AUPInstallerAnalysis -Path $sfx -AppName 'Sfx App' -Version '1.2.3' -WorkFolder (Join-Path $TestDrive 'work')

    It 'unpacks the self-extractor and analyses the MSI inside' {
        $analysis.InstallerType | Should BeExactly '7zSFX'
        $analysis.PayloadMode | Should BeExactly 'Extract'
        $analysis.InnerInstaller | Should BeExactly 'inner.msi'
        $analysis.ProductCode | Should BeExactly '{11111111-2222-3333-4444-555555555555}'
        $analysis.Detection.Type | Should BeExactly 'MsiProductCode'
    }
    It 'removes the unpacked files after the analysis' {
        @(Get-ChildItem (Join-Path $TestDrive 'work') -ErrorAction SilentlyContinue).Count | Should Be 0
    }
    It 'packages the whole payload and runs the inner MSI' {
        $spec = Resolve-AUPPackageSpec -Analysis $analysis -Recipe $null
        $destination = Join-Path $TestDrive 'SfxPkg'
        [void](New-AUPPackage -InstallerPath $sfx -Analysis $analysis -Spec $spec -Destination $destination -AppName 'Sfx App' -Version '1.2.3')
        Test-Path (Join-Path $destination 'Files\inner.msi') | Should Be $true
        Test-Path (Join-Path $destination 'Files\docs\readme.txt') | Should Be $true
        Get-Content (Join-Path $destination 'install.cmd') -Raw | Should Match ([regex]::Escape('"%~dp0Files\inner.msi"'))
        @(Test-AUPPackage -Path $destination).Count | Should Be 0
    }
}

Describe 'New-AUPPackage (PSADT 4)' {
    if (-not $hasPsadt) {
        It 'needs the PSAppDeployToolkit 4 module' -Skip { }
        return
    }
    $exe = New-TestInstallerFile -Path (Join-Path $TestDrive 'setup.exe') -Marker 'NullsoftInst'
    $analysis = New-Analysis @{ File = $exe }
    $spec = Resolve-AUPPackageSpec -Analysis $analysis -Recipe (New-Recipe @{ CloseProcesses = @('testapp') })
    $destination = Join-Path $TestDrive 'Psadt\Test App_2.0_x64'
    $package = New-AUPPackage -InstallerPath $exe -Analysis $analysis -Spec $spec -Destination $destination -AppName 'Test App' -Publisher 'Test' -Version '2.0'

    It 'builds a PSADT 4 folder with the generated script' {
        $package.Format | Should BeExactly 'PSADT'
        foreach ($file in 'Invoke-AppDeployToolkit.exe', 'Invoke-AppDeployToolkit.ps1', 'PSAppDeployToolkit\PSAppDeployToolkit.psd1', 'Files\setup.exe', 'Detect-Application.ps1') {
            Test-Path (Join-Path $destination $file) | Should Be $true
        }
        $package.Commands.Install | Should BeExactly 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
        $script = Get-Content (Join-Path $destination 'Invoke-AppDeployToolkit.ps1') -Raw
        $script | Should Match "AppName = 'Test App'"
        $script | Should Match "AppProcessesToClose = @\('testapp'\)"
    }
    It 'passes the dry check against the bundled toolkit' {
        @(Test-AUPPackage -Path $destination).Count | Should Be 0
    }
    It 'fails the dry check when the script uses a parameter the toolkit lacks' {
        $script = Join-Path $destination 'Invoke-AppDeployToolkit.ps1'
        $text = [IO.File]::ReadAllText($script).Replace('-NameMatch Wildcard', '-NameMatching Wildcard')
        [IO.File]::WriteAllText($script, $text, (New-Object Text.UTF8Encoding($true)))
        (Test-AUPPackage -Path $destination) -join ' ' | Should Match 'NameMatching'
    }
}

Describe 'MSI transforms and PSADT (no-config)' {
    It 'keeps PSADT (no-config) for a plain MSI and names its transform after the MSI' {
        $spec = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ Format = 'PSADTNoConfig'; Transforms = @('\\server\share\Custom Settings.mst') })
        $spec.Format | Should BeExactly 'PSADTNoConfig'
        $spec.FormatNote | Should BeExactly ''
        @($spec.TransformNames) -join ';' | Should BeExactly 'app.mst'
        $spec.SwitchKey | Should Match 'app\.mst$'
    }
    It 'falls back to PSADT, with the reason, when no-config cannot do what the recipe asks' {
        $exe = Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe (New-Recipe @{ Format = 'PSADTNoConfig' })
        $exe.Format | Should BeExactly 'PSADT'
        $exe.FormatNote | Should Match 'not an MSI'
        $args = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ Format = 'PSADTNoConfig'; InstallArgs = 'ADDLOCAL=ALL' })
        $args.Format | Should BeExactly 'PSADT'
        $args.FormatNote | Should Match 'install arguments'
        $two = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ Format = 'PSADTNoConfig'; Transforms = @('C:\t\a.mst', 'C:\t\b.mst') })
        $two.Format | Should BeExactly 'PSADT'
        $two.FormatNote | Should Match 'more than one transform'
        @($two.TransformNames) -join ';' | Should BeExactly 'a.mst;b.mst'
    }
    It 'refuses transforms for an EXE and files that are not .mst' {
        $exe = Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe (New-Recipe @{ Transforms = @('C:\t\a.mst') })
        (Test-AUPPackageSpec -Spec $exe -Analysis (New-Analysis @{})) -join ' ' | Should Match 'only to MSI'
        $msi = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ Transforms = @('C:\t\a.txt') })
        (Test-AUPPackageSpec -Spec $msi -Analysis (New-MsiAnalysis)) -join ' ' | Should Match 'not an \.mst'
    }
    It 'gives a Plain MSI msiexec commands for a Windows Installer deployment type, and nothing else' {
        $spec = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ Transforms = @('C:\t\a.mst'); InstallArgs = 'ADDLOCAL=ALL' })
        $msi = Get-AUPMsiCommands -Spec $spec -AppName 'Test App' -Version '1.2.3'
        $msi.File | Should BeExactly 'Files\app.msi'
        $msi.Install | Should BeExactly 'msiexec.exe /i "app.msi" /qn /norestart TRANSFORMS="a.mst" ADDLOCAL=ALL /l*v "%WINDIR%\Temp\AUP_Test_App_1.2.3_Install.log"'
        $msi.Uninstall | Should BeExactly 'msiexec.exe /x {11111111-2222-3333-4444-555555555555} /qn /norestart /l*v "%WINDIR%\Temp\AUP_Test_App_1.2.3_Uninstall.log"'
        $msi.Repair | Should BeExactly 'msiexec.exe /fomus {11111111-2222-3333-4444-555555555555} /qn /norestart /l*v "%WINDIR%\Temp\AUP_Test_App_1.2.3_Repair.log"'
        $custom = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ UninstallCommand = 'msiexec.exe /x {X} /qn' })
        (Get-AUPMsiCommands -Spec $custom -AppName 'A' -Version '1').Uninstall | Should BeExactly 'msiexec.exe /x {X} /qn'
        $psadt = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ Format = 'PSADT' })
        Get-AUPMsiCommands -Spec $psadt -AppName 'A' -Version '1' | Should BeNullOrEmpty
        $exe = Resolve-AUPPackageSpec -Analysis (New-Analysis @{}) -Recipe (New-Recipe @{ Format = 'Plain'; UninstallCommand = 'x' })
        Get-AUPMsiCommands -Spec $exe -AppName 'A' -Version '1' | Should BeNullOrEmpty
    }
    It 'applies the transforms in the Plain wrapper and in the PSADT script' {
        $spec = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ Transforms = @('C:\t\a.mst', 'C:\t\b.mst') })
        (New-AUPPlainWrapper -Spec $spec -AppName 'App' -Version '1').Install | Should Match ([regex]::Escape('/qn /norestart TRANSFORMS="%~dp0Files\a.mst;%~dp0Files\b.mst"'))
        Get-AUPPsadtInstallCode -Spec $spec | Should Match ([regex]::Escape("-Transforms 'a.mst', 'b.mst'"))
    }
    It 'leaves AppName blank and adds no install code in a no-config script' {
        $template = @"
`$adtSession = @{
    AppVendor = ''
    AppName = ''
    AppVersion = ''
    AppArch = ''
    AppSuccessExitCodes = @(0)
    AppProcessesToClose = @()
    AppScriptAuthor = '<author name>'
}
function Install-ADTDeployment {
    if (`$adtSession.UseDefaultMsi) { Start-ADTMsiProcess -Action Install -FilePath `$adtSession.DefaultMsiFile }
    ## <Perform Pre-Installation tasks here>

    ## <Perform Installation tasks here>
}
function Uninstall-ADTDeployment {
    ## <Perform Uninstallation tasks here>
}
function Repair-ADTDeployment {
    ## <Perform Repair tasks here>
}
"@ -replace "`r?`n", "`r`n"
        $spec = Resolve-AUPPackageSpec -Analysis (New-MsiAnalysis) -Recipe (New-Recipe @{ Format = 'PSADTNoConfig'; CloseProcesses = @('helper'); PreInstall = 'Write-ADTLogEntry -Message ''pre''' })
        $text = Edit-AUPPsadtScript -Template $template -Spec $spec -AppName 'App' -Publisher 'Vendor' -Version '1.0' -Architecture 'x64'
        $text | Should Match "(?m)^\s*AppName = ''"
        $text | Should Match "AppProcessesToClose = @\('helper'\)"
        $text | Should Match "Message 'pre'"
        @([regex]::Matches($text, 'Start-ADTMsiProcess')).Count | Should Be 1
        { Edit-AUPPsadtScript -Template ($template -replace 'UseDefaultMsi', 'Other') -Spec $spec -AppName 'App' } | Should Throw 'Zero-Config'
    }
    It 'copies the transforms into Files and checks them in the dry check' {
        New-Item -ItemType Directory -Force (Join-Path $TestDrive 'tr') | Out-Null
        $msi = New-TestMsi -Path (Join-Path $TestDrive 'tr\app.msi')
        $mst = Join-Path $TestDrive 'tr\settings.mst'
        Set-Content -Path $mst -Value 'transform' -Encoding ASCII
        $analysis = New-MsiAnalysis -File $msi
        $spec = Resolve-AUPPackageSpec -Analysis $analysis -Recipe (New-Recipe @{ Transforms = @($mst) })
        $destination = Join-Path $TestDrive 'tr\pkg'
        [void](New-AUPPackage -InstallerPath $msi -Analysis $analysis -Spec $spec -Destination $destination -AppName 'App' -Version '1.2.3')
        Test-Path (Join-Path $destination 'Files\settings.mst') | Should Be $true
        (Get-Content (Join-Path $destination 'stage-manifest.json') -Raw | ConvertFrom-Json).Transforms | Should BeExactly 'Files\settings.mst'
        @(Test-AUPPackage -Path $destination).Count | Should Be 0
        Remove-Item (Join-Path $destination 'Files\settings.mst')
        (Test-AUPPackage -Path $destination) -join ' ' | Should Match 'Transform missing'
        $spec.Transforms = @(Join-Path $TestDrive 'tr\none.mst')
        { New-AUPPackage -InstallerPath $msi -Analysis $analysis -Spec $spec -Destination $destination -AppName 'App' -Version '1.2.3' -Force } | Should Throw 'Transform not found'
    }
    if ($hasPsadt) {
        It 'builds a PSADT (no-config) package that passes the dry check' {
            New-Item -ItemType Directory -Force (Join-Path $TestDrive 'nc') | Out-Null
            $msi = New-TestMsi -Path (Join-Path $TestDrive 'nc\app.msi')
            $mst = Join-Path $TestDrive 'nc\custom.mst'
            Set-Content -Path $mst -Value 'transform' -Encoding ASCII
            $analysis = New-MsiAnalysis -File $msi
            $spec = Resolve-AUPPackageSpec -Analysis $analysis -Recipe (New-Recipe @{ Format = 'PSADTNoConfig'; Transforms = @($mst) })
            $destination = Join-Path $TestDrive 'nc\App_1.2.3_x64'
            $package = New-AUPPackage -InstallerPath $msi -Analysis $analysis -Spec $spec -Destination $destination -AppName 'App' -Publisher 'Vendor' -Version '1.2.3'
            $package.Format | Should BeExactly 'PSADTNoConfig'
            $package.Commands.Install | Should BeExactly 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
            Test-Path (Join-Path $destination 'Files\app.mst') | Should Be $true
            $script = [IO.File]::ReadAllText((Join-Path $destination 'Invoke-AppDeployToolkit.ps1'))
            $script | Should Match "(?m)^\s*AppName = ''"
            $script | Should Not Match 'Start-ADTMsiProcess -Action Install -FilePath \(Join-Path'
            @(Test-AUPPackage -Path $destination).Count | Should Be 0
        }
    }
}
