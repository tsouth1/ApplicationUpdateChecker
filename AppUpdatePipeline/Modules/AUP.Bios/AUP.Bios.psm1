<#
    AUP.Bios - the BIOS hub for AppUpdatePipeline: BIOS settings and passwords on Dell, HP and
    Lenovo devices, through ConfigMgr task sequences.

    A profile (bios.json in the data folder) is a named list of settings for one vendor, and
    whether it sets or changes the BIOS setup password. A profile becomes a ConfigMgr package
    holding the client scripts (Modules\AUP.Bios\Scripts), profile.json and, for Dell, cctk.exe
    from Dell Command | Configure. HP and Lenovo use the BIOS WMI built into their firmware.

    Passwords are never written to a package, profile or log. The admin stores them per user
    (DPAPI: secrets BIOS_PASSWORD and BIOS_NEW_PASSWORD) and Set-AUPBiosPasswordVariable writes
    them to ConfigMgr as masked collection variables (AUPBiosPassword, AUPBiosNewPassword) that
    the scripts read at run time. Every package is scanned for the stored passwords before it
    is published.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')
# AUP.Shared before AUP.Catalog, so both use the same lock state
Import-Module (Join-Path $PSScriptRoot '..\AUP.Shared\AUP.Shared.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Catalog\AUP.Catalog.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.ConfigMgr\AUP.ConfigMgr.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Sources\AUP.Sources.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Download\AUP.Download.psd1')

$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$script:Vendors = @('Dell', 'HP', 'Lenovo')
$script:ScriptFolder = Join-Path $PSScriptRoot 'Scripts'
$script:ClientScripts = @('BiosCommon.ps1', 'Apply-BiosSettings.ps1', 'Clear-BiosPassword.ps1', 'Get-BiosSettings.ps1')
# Secret name (per-user DPAPI store) -> task sequence variable the client scripts read
$script:PasswordVariables = [ordered]@{ BIOS_PASSWORD = 'AUPBiosPassword'; BIOS_NEW_PASSWORD = 'AUPBiosNewPassword' }
$script:DccWingetId = 'Dell.CommandConfigure'

#region Profiles

function New-AUPBiosProfile {
    # A BIOS profile. -Settings: a hashtable/ordered dictionary of Name = Value, or objects with
    # Name and Value (such as the Settings of a Get-BiosSettings.ps1 export).
    param([Parameter(Mandatory)][string]$Name,
          [Parameter(Mandatory)][ValidateSet('Dell', 'HP', 'Lenovo')][string]$Vendor,
          $Settings = @(),
          [switch]$ChangePassword,
          [string]$Description = '')
    $list = New-Object System.Collections.Generic.List[object]
    if ($Settings -is [Collections.IDictionary]) {
        foreach ($key in $Settings.Keys) { $list.Add([pscustomobject][ordered]@{ Name = [string]$key; Value = [string]$Settings[$key] }) }
    }
    else {
        foreach ($item in @($Settings)) { if ($item) { $list.Add([pscustomobject][ordered]@{ Name = [string]$item.Name; Value = [string]$item.Value }) } }
    }
    $slug = (($Vendor + '-' + $Name).ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    [pscustomobject][ordered]@{
        Id             = $slug
        Name           = $Name
        Vendor         = $Vendor
        Description    = $Description
        Version        = 1
        ChangePassword = [bool]$ChangePassword
        Settings       = $list.ToArray()
        Package        = $null
        Changed        = Format-AUPTime ([datetime]::UtcNow)
    }
}

function Test-AUPBiosProfile {
    # Problems with a profile, as strings (none when it is fine)
    param([Parameter(Mandatory)]$BiosProfile)
    $problems = New-Object System.Collections.Generic.List[string]
    if ($script:Vendors -notcontains $BiosProfile.Vendor) { $problems.Add("Vendor '$($BiosProfile.Vendor)' is not Dell, HP or Lenovo.") }
    if (-not @($BiosProfile.Settings).Count -and -not $BiosProfile.ChangePassword) { $problems.Add('The profile has no settings and does not set a password.') }
    $seen = @{}
    foreach ($setting in @($BiosProfile.Settings)) {
        $name = [string]$setting.Name; $value = [string]$setting.Value
        if (-not $name.Trim()) { $problems.Add('A setting has no name.'); continue }
        if ($seen.ContainsKey($name)) { $problems.Add("$name is listed twice.") }
        $seen[$name] = $true
        # Passwords only travel in masked task sequence variables
        if ($name -match '^(?i)(SetupPwd|SysPwd|OwnerPwd|AdminPwd|HddPwd|ValSetupPwd|ValSysPwd|pap|pop|smp|uhdp|mhdp|.*\bPassword)$') { $problems.Add("$name looks like a password; passwords are set with the profile's ChangePassword and the BIOS_* secrets, never as a setting.") }
        if ($value -eq '') { $problems.Add("$name has no value.") }
        if ($BiosProfile.Vendor -eq 'Lenovo' -and ($name + $value) -match '[,;]') { $problems.Add("$name`: Lenovo setting names and values cannot contain ',' or ';'.") }
        if ($BiosProfile.Vendor -eq 'Dell' -and ($name -match '[\s=]' -or $name -match '^-')) { $problems.Add("$name`: Dell cctk option names have no spaces, '=' or leading '-'.") }
    }
    return $problems.ToArray()
}

function Get-AUPBiosStore {
    # Loads bios.json from the data folder (an empty store when it does not exist)
    param([string]$DataPath)
    $dataPath = Get-AUPDataPath $DataPath
    $path = Join-Path $dataPath 'bios.json'
    $profiles = New-Object System.Collections.Generic.List[object]
    $text = ''
    if (Test-Path -LiteralPath $path) {
        $text = [IO.File]::ReadAllText($path)
        foreach ($item in @(($text | ConvertFrom-Json).Profiles)) {
            if (-not $item) { continue }
            $BiosProfile = New-AUPBiosProfile -Name $item.Name -Vendor $item.Vendor -Settings @($item.Settings) -ChangePassword:([bool]$item.ChangePassword) -Description ([string]$item.Description)
            foreach ($name in 'Id', 'Version', 'Package', 'Changed') { if ($item.PSObject.Properties[$name]) { $BiosProfile.$name = $item.$name } }
            $profiles.Add($BiosProfile)
        }
    }
    [pscustomobject]@{ DataPath = $dataPath; Path = $path; Profiles = $profiles; LoadedHash = (Get-AUPTextHash $text) }
}

function Save-AUPBiosStore {
    # Saves bios.json; refuses under another user's lock or when it changed since loading
    param([Parameter(Mandatory)]$Store)
    Assert-AUPCanWrite -DataPath $Store.DataPath
    $onDisk = if (Test-Path -LiteralPath $Store.Path) { Get-AUPTextHash ([IO.File]::ReadAllText($Store.Path)) } else { '' }
    if ($onDisk -ne $Store.LoadedHash) { throw "bios.json was changed by someone else since it was loaded; nothing was saved. Reload and repeat the change." }
    $json = [ordered]@{ SchemaVersion = 1; Saved = (Format-AUPTime ([datetime]::UtcNow)); Profiles = [object[]]$Store.Profiles.ToArray() } | ConvertTo-Json -Depth 8
    Write-AUPJsonFile -Path $Store.Path -Json $json -Backup
    $Store.LoadedHash = Get-AUPTextHash $json
}

function Set-AUPBiosProfile {
    # Adds a profile, or replaces the one with the same Id. A changed profile gets the next
    # version (so it becomes a new package). Throws when the profile has problems.
    param([Parameter(Mandatory)]$Store, [Parameter(Mandatory)]$BiosProfile)
    $problems = @(Test-AUPBiosProfile -BiosProfile $BiosProfile)
    if ($problems) { throw "Profile '$($BiosProfile.Name)': " + ($problems -join ' ') }
    $existing = $Store.Profiles | Where-Object { $_.Id -eq $BiosProfile.Id } | Select-Object -First 1
    if (-not $existing) {
        $Store.Profiles.Add($BiosProfile)
        Write-AUPAudit -DataPath $Store.DataPath -Action 'BiosProfileAdded' -AppId $BiosProfile.Id -Detail "$($BiosProfile.Vendor), $(@($BiosProfile.Settings).Count) setting(s), password change: $($BiosProfile.ChangePassword)"
        return [pscustomobject]@{ Profile = $BiosProfile; Result = 'Added' }
    }
    $before = (@($existing.Settings) | ConvertTo-Json -Compress -Depth 3) + $existing.ChangePassword
    $after = (@($BiosProfile.Settings) | ConvertTo-Json -Compress -Depth 3) + $BiosProfile.ChangePassword
    if ($before -eq $after -and $existing.Description -eq $BiosProfile.Description) { return [pscustomobject]@{ Profile = $existing; Result = 'Unchanged' } }
    $existing.Settings = $BiosProfile.Settings
    $existing.ChangePassword = $BiosProfile.ChangePassword
    $existing.Description = $BiosProfile.Description
    if ($before -ne $after) { $existing.Version = [int]$existing.Version + 1 }
    $existing.Changed = Format-AUPTime ([datetime]::UtcNow)
    Write-AUPAudit -DataPath $Store.DataPath -Action 'BiosProfileChanged' -AppId $existing.Id -Detail "now v$($existing.Version), $(@($existing.Settings).Count) setting(s), password change: $($existing.ChangePassword)"
    return [pscustomobject]@{ Profile = $existing; Result = 'Changed' }
}

function Import-AUPBiosProfileFile {
    # A profile from a JSON file: either a profile ({ Name, Vendor, Settings, ChangePassword })
    # or a Get-BiosSettings.ps1 export ({ Vendor, Model, Settings }), then -Name is required and
    # -Include picks the settings to keep (wildcards).
    param([Parameter(Mandatory)][string]$Path, [string]$Name, [string[]]$Include = @('*'), [switch]$ChangePassword)
    $data = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    $profileName = if ($Name) { $Name } elseif ($data.Name) { [string]$data.Name } else { throw "$Path has no Name; give -Name." }
    $settings = @(@($data.Settings) | Where-Object { $setting = $_; @($Include | Where-Object { $setting.Name -like $_ }).Count -gt 0 })
    New-AUPBiosProfile -Name $profileName -Vendor $data.Vendor -Settings $settings -ChangePassword:($ChangePassword -or [bool]$data.ChangePassword) -Description ([string]$data.Description)
}

#endregion

#region Dell Command | Configure

function Get-AUPDellCctk {
    # The folder holding the 64-bit cctk.exe of the newest Dell Command | Configure, from the
    # winget repository's manifest: downloaded once into Data\Cache\bios, SHA256 from the
    # manifest and a valid Dell signature required, unpacked without installing it (the
    # installer's extract switch, then an MSI administrative image).
    param([Parameter(Mandatory)][string]$DataPath, [string]$Version)
    $cacheRoot = Join-Path $DataPath 'Cache\bios\cctk'
    if (-not $Version) {
        $latest = Get-LatestFromWinGetRepo -Id $script:DccWingetId
        if (-not $latest -or -not $latest.Version) { throw "Could not find $($script:DccWingetId) in the winget repository." }
        $Version = $latest.Version
    }
    $target = Join-Path $cacheRoot "$Version\X86_64"
    if (Test-Path -LiteralPath (Join-Path $target 'cctk.exe')) { return [pscustomobject]@{ Folder = $target; Version = $Version; Cached = $true } }

    $installer = Get-InstallerFromManifest -Folder (Get-ManifestFolder -Id $script:DccWingetId -Version $Version) -Id $script:DccWingetId -Architecture x64
    if (-not $installer -or -not $installer.Url -or -not $installer.Sha256) { throw "The winget manifest of Dell Command | Configure $Version has no x64 installer with a hash." }
    $work = Join-Path ([IO.Path]::GetTempPath()) ('AUP_dcc_' + [guid]::NewGuid().ToString('N').Substring(0, 10))
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    try {
        $exe = Join-Path $work ([IO.Path]::GetFileName(([uri]$installer.Url).AbsolutePath))
        Write-AUPLog "  Downloading Dell Command | Configure $Version"
        [void](Save-AUPWebFile -Url $installer.Url -Destination $exe -UserAgent 'winget-cli WindowsPackageManager/1.29 DesktopAppInstaller/Microsoft.DesktopAppInstaller' -TimeoutSec 600)
        if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ne $installer.Sha256.ToUpperInvariant()) { throw "Dell Command | Configure: the download does not match the manifest's SHA256." }
        Assert-AUPDellSigned -Path $exe
        $process = Start-Process -FilePath $exe -ArgumentList "/s /e=`"$work\x`"" -PassThru -Wait -WindowStyle Hidden
        $msi = Get-ChildItem -LiteralPath "$work\x" -Recurse -Filter *.msi -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $msi) { throw "Extracting Dell Command | Configure (exit $($process.ExitCode)) gave no MSI." }
        $process = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList "/a `"$($msi.FullName)`" /qn TARGETDIR=`"$work\admin`"" -PassThru -Wait
        $cctk = Get-ChildItem -LiteralPath "$work\admin" -Recurse -Filter cctk.exe | Where-Object { $_.DirectoryName -match 'X86_64$' } | Select-Object -First 1
        if (-not $cctk) { throw "The Dell Command | Configure MSI (exit $($process.ExitCode)) has no X86_64\cctk.exe." }
        Assert-AUPDellSigned -Path $cctk.FullName
        if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $target | Out-Null
        Copy-Item -Path (Join-Path $cctk.DirectoryName '*') -Destination $target -Recurse -Force
        Write-AUPLog "  cctk.exe $Version ready ($('{0:N1}' -f ((Get-ChildItem -LiteralPath $target -Recurse -File | Measure-Object Length -Sum).Sum / 1MB)) MB)"
        [pscustomobject]@{ Folder = $target; Version = $Version; Cached = $false }
    }
    finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}

function Assert-AUPDellSigned {
    param([Parameter(Mandatory)][string]$Path)
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'CN=Dell') {
        throw "$([IO.Path]::GetFileName($Path)) is not validly signed by Dell ($($signature.Status), $($signature.SignerCertificate.Subject))."
    }
}

#endregion

#region Package content

function Get-AUPBiosPasswordSecrets {
    # The BIOS passwords the current user has stored (DPAPI), for scanning packages
    @($script:PasswordVariables.Keys | ForEach-Object { Get-AUPSecret -Name $_ } | Where-Object { $_ })
}

function Test-AUPBiosPackageSecrets {
    # Throws when any file under -Path contains one of -Secrets (as text, or as UTF-16 text)
    param([Parameter(Mandatory)][string]$Path, [string[]]$Secrets)
    $secrets = @($Secrets | Where-Object { $_ })
    if (-not $secrets) { return }
    foreach ($file in Get-ChildItem -LiteralPath $Path -Recurse -File) {
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        $texts = @([Text.Encoding]::UTF8.GetString($bytes), [Text.Encoding]::Unicode.GetString($bytes))
        foreach ($secret in $secrets) {
            if (@($texts | Where-Object { $_.Contains($secret) }).Count) {
                throw "A BIOS password was found in $($file.FullName.Substring($Path.Length).TrimStart('\')); the package was not published."
            }
        }
    }
}

function New-AUPBiosPackageContent {
    # Builds a package folder for a profile: the client scripts, profile.json, README.txt and,
    # for Dell, Dell\X86_64 (cctk.exe). Then scans it for the stored BIOS passwords.
    param([Parameter(Mandatory)]$BiosProfile, [Parameter(Mandatory)][string]$Destination, [string]$CctkFolder, [string[]]$Secrets)
    $problems = @(Test-AUPBiosProfile -BiosProfile $BiosProfile)
    if ($problems) { throw "Profile '$($BiosProfile.Name)': " + ($problems -join ' ') }
    if ($BiosProfile.Vendor -eq 'Dell' -and -not ($CctkFolder -and (Test-Path -LiteralPath (Join-Path $CctkFolder 'cctk.exe')))) { throw 'A Dell profile needs -CctkFolder with cctk.exe (Get-AUPDellCctk).' }

    if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    foreach ($name in $script:ClientScripts) { Copy-Item -LiteralPath (Join-Path $script:ScriptFolder $name) -Destination $Destination }
    if ($BiosProfile.Vendor -eq 'Dell') {
        $dell = Join-Path $Destination 'Dell\X86_64'
        New-Item -ItemType Directory -Force -Path $dell | Out-Null
        Copy-Item -Path (Join-Path $CctkFolder '*') -Destination $dell -Recurse -Force
    }
    $profileJson = [ordered]@{
        Name = $BiosProfile.Name; Vendor = $BiosProfile.Vendor; Version = $BiosProfile.Version; Description = $BiosProfile.Description
        ChangePassword = [bool]$BiosProfile.ChangePassword; Settings = @($BiosProfile.Settings); Built = (Format-AUPTime ([datetime]::UtcNow))
    } | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText((Join-Path $Destination 'profile.json'), $profileJson, (New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText((Join-Path $Destination 'README.txt'), (Get-AUPBiosReadme -BiosProfile $BiosProfile), (New-Object Text.UTF8Encoding($false)))
    Test-AUPBiosPackageSecrets -Path $Destination -Secrets $Secrets
    [pscustomobject]@{ Folder = $Destination; Files = @(Get-ChildItem -LiteralPath $Destination -Recurse -File).Count }
}

function Get-AUPBiosReadme {
    param([Parameter(Mandatory)]$BiosProfile)
    $lines = @(
        "AppUpdatePipeline BIOS package: $($BiosProfile.Vendor) - $($BiosProfile.Name) v$($BiosProfile.Version)"
        ''
        'Use it in a ConfigMgr task sequence, step "Run PowerShell Script", this package, execution policy Bypass:'
        '  Apply-BiosSettings.ps1    applies the settings in profile.json' + $(if ($BiosProfile.ChangePassword) { ' and sets the BIOS password' } else { '' })
        '                            exit 0 nothing to do or another vendor, 3010 applied (restart next), 1 failed'
        '  Clear-BiosPassword.ps1    removes the BIOS password'
        '  Get-BiosSettings.ps1      saves the current settings to a JSON file (to build a profile)'
        ''
        'Passwords are not in this package. They are read from the task sequence variables'
        '  AUPBiosPassword      the current BIOS password (leave unset when the device has none)'
        '  AUPBiosNewPassword   the password to set (profiles with ChangePassword)'
        'Set them as masked collection variables (Invoke-AUPBiosHub.ps1 -Stage Password) or as'
        'hidden task sequence variables. Logs go to _SMSTSLogPath\AUP_BIOS_*.log, with passwords redacted.'
        'Add a Restart Computer step after Apply-BiosSettings.ps1; most settings apply at the next start.'
        ''
        'Settings:'
    ) + @(@($BiosProfile.Settings) | ForEach-Object { "  $($_.Name) = $($_.Value)" })
    return ($lines -join "`r`n") + "`r`n"
}

function Get-AUPBiosPackageName {
    param([Parameter(Mandatory)]$BiosProfile, [string]$Template = 'BIOS - {Vendor} - {Name} v{Version}')
    if (-not $Template) { $Template = 'BIOS - {Vendor} - {Name} v{Version}' }
    $Template.Replace('{Vendor}', $BiosProfile.Vendor).Replace('{Name}', $BiosProfile.Name).Replace('{Version}', [string]$BiosProfile.Version).Replace('{Id}', $BiosProfile.Id)
}

#endregion

#region Simulation

function Invoke-AUPBiosSimulation {
    # Runs a package's Apply-BiosSettings.ps1 -Simulate (no BIOS change) as the device vendor
    # -Vendor, with test passwords given only through the child process's environment, and
    # returns its output, exit code and whether every password stayed out of the output and log.
    param([Parameter(Mandatory)][string]$PackageFolder, [Parameter(Mandatory)][ValidateSet('Dell', 'HP', 'Lenovo', 'Other')][string]$Vendor,
          [string]$TestPassword, [string]$TestNewPassword, [ValidateSet('Apply-BiosSettings.ps1', 'Clear-BiosPassword.ps1')][string]$Script = 'Apply-BiosSettings.ps1')
    $log = Join-Path ([IO.Path]::GetTempPath()) ('AUP_bios_sim_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.log')
    $simulateVendor = if ($Vendor -eq 'Other') { '' } else { $Vendor }
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $info.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$(Join-Path $PackageFolder $Script)`" -Simulate -LogPath `"$log`"" + $(if ($simulateVendor) { " -SimulateVendor $simulateVendor" } else { '' })
    $info.UseShellExecute = $false; $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true; $info.CreateNoWindow = $true
    $info.EnvironmentVariables['AUP_BIOS_TEST_PASSWORD'] = [string]$TestPassword
    $info.EnvironmentVariables['AUP_BIOS_TEST_NEW_PASSWORD'] = [string]$TestNewPassword
    $process = [Diagnostics.Process]::Start($info)
    $stdout = $process.StandardOutput.ReadToEnd(); $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    $logText = if (Test-Path -LiteralPath $log) { [IO.File]::ReadAllText($log) } else { '' }
    Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
    $all = $stdout + $stderr + $logText
    $leaked = @(@($TestPassword, $TestNewPassword) | Where-Object { $_ -and $all.Contains($_) }).Count -gt 0
    [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $stdout.TrimEnd(); Errors = $stderr.TrimEnd(); Log = $logText.TrimEnd(); PasswordLeaked = $leaked }
}

#endregion

#region ConfigMgr

function Publish-AUPBiosPackage {
    # Builds the profile's package content in BiosPackageShare\<Vendor>\<Name>\v<Version>,
    # creates a ConfigMgr package (no program: used by task sequence steps) and distributes it to
    # DistributionPointGroup. A package of this profile version that exists is reused.
    param([Parameter(Mandatory)]$BiosProfile, [Parameter(Mandatory)]$Settings)
    $ErrorActionPreference = 'Stop'
    foreach ($required in 'SiteCode', 'SiteServer', 'BiosPackageShare') { if (-not $Settings.$required) { throw "Set $required in settings.json first." } }
    $cctk = $null
    if ($BiosProfile.Vendor -eq 'Dell') { $cctk = Get-AUPDellCctk -DataPath $Settings.DataPath }
    $safeName = $BiosProfile.Name -replace '[\\/:*?"<>|]', '_'
    $source = Join-Path $Settings.BiosPackageShare (Join-Path $BiosProfile.Vendor (Join-Path $safeName "v$($BiosProfile.Version)"))
    $content = New-AUPBiosPackageContent -BiosProfile $BiosProfile -Destination $source -CctkFolder $(if ($cctk) { $cctk.Folder } else { '' }) -Secrets (Get-AUPBiosPasswordSecrets)
    Write-AUPLog "  Content: $source ($($content.Files) files$(if ($cctk) { ", cctk $($cctk.Version)" }))"

    $name = Get-AUPBiosPackageName -BiosProfile $BiosProfile -Template $Settings.BiosPackageNameTemplate
    Connect-AUPCMSite -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer
    Push-Location "$($Settings.SiteCode):\"
    try {
        $package = Get-CMPackage -Name $name -Fast | Select-Object -First 1
        if ($package) {
            Write-AUPLog "  $name exists ($($package.PackageID)); updating its content"
            Invoke-CMContentRedistribution -InputObject $package -ErrorAction SilentlyContinue | Out-Null
            Update-CMDistributionPoint -PackageId $package.PackageID
        }
        else {
            $package = New-CMPackage -Name $name -Manufacturer $BiosProfile.Vendor -Version "v$($BiosProfile.Version)" -Path $source `
                -Description "AppUpdatePipeline BIOS profile $($BiosProfile.Id) v$($BiosProfile.Version). Passwords: task sequence variables AUPBiosPassword / AUPBiosNewPassword."
        }
        $distributed = $false
        if ($Settings.DistributionPointGroup) {
            try { Start-CMContentDistribution -PackageId $package.PackageID -DistributionPointGroupName $Settings.DistributionPointGroup -ErrorAction Stop; $distributed = $true }
            catch {
                if ($_.Exception.Message -match '(?i)already') { $distributed = $true }
                else { Write-AUPLog "    Distribution failed: $($_.Exception.Message)" 'WARN' }
            }
        }
    }
    finally { Pop-Location }
    Write-AUPLog "  $name ($($package.PackageID))$(if ($distributed) { ", distributed to $($Settings.DistributionPointGroup)" })"
    [pscustomobject][ordered]@{
        Version = $BiosProfile.Version; PackageId = $package.PackageID; Name = $name; Source = $source
        CctkVersion = $(if ($cctk) { $cctk.Version } else { '' }); Distributed = $distributed; At = Format-AUPTime ([datetime]::UtcNow)
    }
}

function Set-AUPBiosPasswordVariable {
    # Writes the current user's stored BIOS passwords (secrets BIOS_PASSWORD, BIOS_NEW_PASSWORD)
    # to a device collection as masked collection variables AUPBiosPassword / AUPBiosNewPassword.
    # Masked values cannot be read back in the console. -Remove deletes the variables instead.
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$CollectionName, [Parameter(Mandatory)]$Settings, [switch]$Remove)
    $ErrorActionPreference = 'Stop'
    $values = [ordered]@{}
    foreach ($secret in $script:PasswordVariables.Keys) { $values[$script:PasswordVariables[$secret]] = Get-AUPSecret -Name $secret }
    if (-not $Remove -and -not ($values.Values | Where-Object { $_ })) { throw 'Store BIOS_PASSWORD and/or BIOS_NEW_PASSWORD first: Set-AUPSecret -Name BIOS_PASSWORD -Value (Read-Host -AsSecureString).' }
    Connect-AUPCMSite -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer
    Push-Location "$($Settings.SiteCode):\"
    try {
        $collection = Get-CMDeviceCollection -Name $CollectionName
        if (-not $collection) { throw "Device collection '$CollectionName' was not found." }
        foreach ($variable in $values.Keys) {
            $existing = Get-CMDeviceCollectionVariable -CollectionId $collection.CollectionID -VariableName $variable
            if ($Remove -or -not $values[$variable]) {
                if ($existing -and $PSCmdlet.ShouldProcess($CollectionName, "Remove collection variable $variable")) {
                    Remove-CMDeviceCollectionVariable -CollectionId $collection.CollectionID -VariableName $variable -Force
                    [pscustomobject]@{ Collection = $CollectionName; Variable = $variable; Action = 'Removed' }
                }
                continue
            }
            if ($PSCmdlet.ShouldProcess($CollectionName, "Set masked collection variable $variable")) {
                if ($existing) { Set-CMDeviceCollectionVariable -CollectionId $collection.CollectionID -VariableName $variable -NewVariableValue $values[$variable] -IsMask $true }
                else { New-CMDeviceCollectionVariable -CollectionId $collection.CollectionID -VariableName $variable -Value $values[$variable] -IsMask $true | Out-Null }
                [pscustomobject]@{ Collection = $CollectionName; Variable = $variable; Action = $(if ($existing) { 'Updated' } else { 'Created' }) }
            }
        }
    }
    finally { Pop-Location }
}

#endregion

#region Status

function Get-AUPBiosStatus {
    param([Parameter(Mandatory)]$Store)
    foreach ($BiosProfile in $Store.Profiles) {
        $packaged = if ($BiosProfile.Package -and $BiosProfile.Package.PackageId) { "v$($BiosProfile.Package.Version) ($($BiosProfile.Package.PackageId))" } else { '' }
        $status = if (-not $packaged) { 'NotPackaged' } elseif ([int]$BiosProfile.Package.Version -lt [int]$BiosProfile.Version) { 'Changed' } else { 'Packaged' }
        [pscustomobject][ordered]@{
            Id = $BiosProfile.Id; Vendor = $BiosProfile.Vendor; Version = $BiosProfile.Version; Settings = @($BiosProfile.Settings).Count
            Password = $(if ($BiosProfile.ChangePassword) { 'Sets' } else { '' }); Status = $status; Packaged = $packaged
        }
    }
}

#endregion
