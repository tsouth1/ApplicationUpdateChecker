<#
    AUP.Download - installer downloads for AppUpdatePipeline.

    Picks an installer from the winget community manifest, a direct URL (Evergreen, Nevergreen,
    GitHub, Scoop) or winget download, then checks it: a web page served in place of the file is
    rejected, and the SHA256 from the manifest must match.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

# The progress bar slows Invoke-WebRequest downloads considerably. Set here because module
# functions do not see a preference set in the calling script.
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$script:RawManifestRoot = 'https://raw.githubusercontent.com/microsoft/winget-pkgs/master'

# Same user agent as winget. Some hosts (e.g. SourceForge) return an HTML page to browser user agents.
$script:UserAgent = 'winget-cli WindowsPackageManager/1.29 DesktopAppInstaller/Microsoft.DesktopAppInstaller'

# File extension for each winget InstallerType, used when the URL does not end in one
$script:TypeExtensions = @{
    'msi' = '.msi'; 'wix' = '.msi'; 'msix' = '.msix'; 'appx' = '.appx'
    'exe' = '.exe'; 'inno' = '.exe'; 'nullsoft' = '.exe'; 'burn' = '.exe'; 'portable' = '.exe'
    'zip' = '.zip'
}

#region Helpers

function Get-FolderName {
    # "WinSCP 6.3.4" at 6.7 becomes "WinSCP_6.7". The installed version is removed from the name
    # so the folder only carries the version being downloaded.
    param([string]$Application, [string]$Version)

    $name = $Application -replace '(?i)\bversion\s+\S+', ''
    $name = $name -replace '\bv?\d+(\.\d+)+\S*', ''
    $name = $name -replace '\(\s*\)', ''
    $name = ($name -replace '\s+', ' ').Trim(' -_')
    if (-not $name) { $name = $Application }

    $folder = "${name}_$Version"
    foreach ($char in [IO.Path]::GetInvalidFileNameChars()) { $folder = $folder.Replace([string]$char, '_') }
    return $folder.Trim()
}

function Get-ManifestFolder {
    # Manifest folder for a WinGet id and version, e.g. manifests/a/AnalogDevices/LTspice/26.1.1.1
    param([string]$Id, [string]$Version)
    $first = $Id.Substring(0, 1).ToLower()
    return "manifests/$first/" + ($Id -replace '\.', '/') + "/$Version"
}

#endregion

#region Manifest parsing

function ConvertFrom-YamlValue {
    param([string]$Value)
    $Value = $Value.Trim()
    if ($Value -match '^"(.*)"$' -or $Value -match "^'(.*)'$") { return $Matches[1] }
    return $Value
}

function Read-InstallerManifest {
    # Minimal reader for winget installer manifests. Returns the top-level values and one
    # hashtable per entry under Installers:. Scalar keys are kept, plus the scalar keys of the
    # InstallerSwitches block, as 'InstallerSwitches.Silent' and so on. Other nested blocks and
    # lists are skipped.
    param([string]$Yaml)

    $root = @{}
    $installers = New-Object System.Collections.ArrayList
    $inInstallers = $false
    $itemIndent = -1
    $current = $null
    $rootBlock = ''      # InstallerSwitches block at the top level
    $itemBlock = ''      # InstallerSwitches block inside an installer

    foreach ($line in ($Yaml -split "`r?`n")) {
        if ($line -match '^\s*(#|$)') { continue }
        $indent = $line.Length - $line.TrimStart().Length

        # Installer items can start at column 0 ("- Architecture: x64"), so check them first
        if ($inInstallers -and $line -match '^(\s*)-\s+(\w+):\s*(.*)$' -and ($itemIndent -lt 0 -or $Matches[1].Length -eq $itemIndent)) {
            $itemIndent = $Matches[1].Length
            $current = @{}
            $itemBlock = ''
            [void]$installers.Add($current)
            if ($Matches[3]) { $current[$Matches[2]] = ConvertFrom-YamlValue $Matches[3] }
            continue
        }

        if ($indent -eq 0) {
            $inInstallers = $false
            $rootBlock = ''
            if ($line -match '^Installers:\s*$') { $inInstallers = $true; $itemIndent = -1; continue }
            if ($line -match '^InstallerSwitches:\s*$') { $rootBlock = 'InstallerSwitches'; continue }
            if ($line -match '^(\w+):\s*(.*)$' -and $Matches[2]) { $root[$Matches[1]] = ConvertFrom-YamlValue $Matches[2] }
            continue
        }

        if ($rootBlock) {
            if ($line -match '^\s*(\w+):\s*(.+)$') { $root["$rootBlock.$($Matches[1])"] = ConvertFrom-YamlValue $Matches[2] }
            continue
        }
        if (-not $inInstallers -or -not $current) { continue }

        if ($indent -eq ($itemIndent + 2)) {
            $itemBlock = ''
            if ($line -match '^\s*InstallerSwitches:\s*$') { $itemBlock = 'InstallerSwitches'; continue }
            if ($line -match '^\s*(\w+):\s*(.*)$' -and $Matches[2]) { $current[$Matches[1]] = ConvertFrom-YamlValue $Matches[2] }
        }
        elseif ($itemBlock -and $indent -gt ($itemIndent + 2) -and $line -match '^\s*(\w+):\s*(.+)$') {
            $current["$itemBlock.$($Matches[1])"] = ConvertFrom-YamlValue $Matches[2]
        }
    }

    [pscustomobject]@{ Root = $root; Installers = @($installers) }
}

function Select-Installer {
    # Picks the installer that best fits -Arch and -PreferredScope. Values missing on an
    # installer fall back to the manifest's top-level values.
    param($Manifest, [string]$Arch, [string]$PreferredScope)

    $typeRank = @{ 'msi' = 0; 'wix' = 0; 'msix' = 1; 'appx' = 1; 'burn' = 2; 'exe' = 2; 'inno' = 2; 'nullsoft' = 2; 'zip' = 3; 'portable' = 4 }
    $archRank = @{ 'x86' = 2; 'neutral' = 1 }
    $archRank[$Arch] = 0

    $options = foreach ($installer in $Manifest.Installers) {
        $value = { param($key) if ($installer[$key]) { $installer[$key] } else { $Manifest.Root[$key] } }

        $url = & $value 'InstallerUrl'
        $installerArch = & $value 'Architecture'
        if (-not $url -or -not $archRank.ContainsKey($installerArch)) { continue }

        $type = (& $value 'InstallerType')
        $installerScope = & $value 'Scope'
        $locale = & $value 'InstallerLocale'

        [pscustomobject]@{
            Url       = $url
            Sha256    = & $value 'InstallerSha256'
            Type      = $type
            Scope     = $installerScope
            ProductCode = & $value 'ProductCode'
            Silent    = & $value 'InstallerSwitches.Silent'
            SilentWithProgress = & $value 'InstallerSwitches.SilentWithProgress'
            Custom    = & $value 'InstallerSwitches.Custom'
            ArchRank  = $archRank[$installerArch]
            ScopeRank = if ($installerScope -eq $PreferredScope) { 0 } elseif (-not $installerScope) { 1 } else { 2 }
            LocaleRank = if (-not $locale -or $locale -eq 'en-US') { 0 } elseif ($locale -like 'en*') { 1 } else { 2 }
            TypeRank  = if ($type -and $typeRank.ContainsKey($type)) { $typeRank[$type] } else { 5 }
        }
    }

    $options |
        Sort-Object -Property ArchRank, ScopeRank, LocaleRank, TypeRank |
        Select-Object -First 1
}

function Get-InstallerFromManifest {
    # Returns the selected installer for a manifest folder, or $null when no installer fits.
    # Throws when the manifest does not exist.
    param([string]$Folder, [string]$Id, [string]$Architecture = 'x64', [string]$Scope = 'machine')

    # Newer manifests use <Id>.installer.yaml; older single-file manifests use <Id>.yaml
    $found = $false
    foreach ($fileName in "$Id.installer.yaml", "$Id.yaml") {
        $url = "$script:RawManifestRoot/$Folder/$fileName"
        try {
            $yaml = (Invoke-AUPWebRequest -Uri $url -UserAgent $script:UserAgent).Content
        }
        catch {
            continue
        }
        $found = $true

        $manifest = Read-InstallerManifest -Yaml $yaml
        $installer = Select-Installer -Manifest $manifest -Arch $Architecture -PreferredScope $Scope
        if ($installer) {
            $installer | Add-Member -NotePropertyName ManifestUrl -NotePropertyValue $url
            return $installer
        }
    }
    if (-not $found) { throw "Manifest not found: $script:RawManifestRoot/$Folder" }
    return $null
}

#endregion

#region Downloads

function Get-InstallerFileName {
    # Uses the last URL segment with an installer extension, e.g. WinSCP-6.7.msi from
    # .../WinSCP-6.7.msi/download. Otherwise builds a name from the id, version and type.
    param([string]$Url, [string]$Type, [string]$FallbackName)

    $path = ([uri]$Url).AbsolutePath
    $segments = @($path -split '/' | Where-Object { $_ } | ForEach-Object { [uri]::UnescapeDataString($_) })
    [array]::Reverse($segments)
    foreach ($segment in $segments) {
        if ($segment -match '\.(msi|msix|msixbundle|appx|appxbundle|exe|zip|7z)$') { return $segment }
    }

    $extension = if ($Type -and $script:TypeExtensions.ContainsKey($Type)) { $script:TypeExtensions[$Type] } else { '.exe' }
    return "$FallbackName$extension"
}

function Test-FileIsWebPage {
    # True when the first bytes of a file are an HTML document
    param([string]$Path)

    $stream = [IO.File]::OpenRead($Path)
    try {
        $buffer = New-Object byte[] 512
        $read = $stream.Read($buffer, 0, $buffer.Length)
    }
    finally {
        $stream.Dispose()
    }
    $head = [Text.Encoding]::ASCII.GetString($buffer, 0, $read).TrimStart()
    return ($head -match '^(?i)(<!doctype html|<html)')
}

function Save-FromUrl {
    # Downloads a file and checks it. Throws when the server returns a web page instead of a
    # file or when the SHA256 does not match. With -SkipHashCheck a mismatched file is kept.
    # Returns HashChecked (the SHA256 was verified) and Warning (the kept mismatch, if any).
    param([string]$Url, [string]$Destination, [string]$Sha256, [switch]$SkipHashCheck)

    # No -PassThru: in Windows PowerShell 5.1 it also loads the whole file into memory, which
    # fails for installers over about 1 GB. A web page is detected from the file's first bytes.
    # Retries transient failures and resumes an interrupted download when the server confirms the file is unchanged
    [void](Save-AUPWebFile -Url $Url -Destination $Destination -UserAgent $script:UserAgent -TimeoutSec 600)

    if (Test-FileIsWebPage -Path $Destination) {
        Remove-Item -Path $Destination -Force
        throw "Server returned a web page instead of a file: $Url"
    }

    if ($Sha256) {
        $actual = (Get-FileHash -Path $Destination -Algorithm SHA256).Hash
        if ($actual -ne $Sha256) {
            $message = "SHA256 mismatch for $Url (expected $Sha256, got $actual)"
            if ($SkipHashCheck) {
                $warning = "$message, kept because of -SkipHashCheck"
                Write-AUPLog "  $warning" 'WARN'
                return [pscustomobject]@{ HashChecked = $false; Warning = $warning }
            }
            Remove-Item -Path $Destination -Force
            throw $message
        }
        return [pscustomobject]@{ HashChecked = $true; Warning = '' }
    }
    return [pscustomobject]@{ HashChecked = $false; Warning = '' }
}

function Save-WithWinGet {
    # winget download writes the installer and its manifest into the folder
    param([string]$Id, [string]$Version, [string]$Source, [string]$Folder,
          [string]$Architecture = 'x64', [string]$Scope = 'machine')

    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'winget not found. Install App Installer from the Microsoft Store.'
    }

    $arguments = @('download', '--id', $Id, '--exact', '--source', $Source, '--download-directory', $Folder,
        '--accept-source-agreements', '--accept-package-agreements', '--disable-interactivity')
    if ($Source -eq 'winget') {
        $arguments += @('--architecture', $Architecture, '--scope', $Scope)
        if ($Version) { $arguments += @('--version', $Version) }
    }
    else {
        $arguments += '--skip-license'
    }

    $output = & winget @arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        $message = ($output | ForEach-Object { [string]$_ } | Where-Object { $_ -match '\w' } | Select-Object -Last 1)
        throw "winget download ($Source) failed with exit code $LASTEXITCODE. $message"
    }

    $file = Get-ChildItem -Path $Folder -File |
        Where-Object { $_.Extension -notin '.yaml', '.yml' } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    if (-not $file) { throw "winget download ($Source) finished but no installer was saved" }
    return $file.FullName
}

function Resolve-DownloadPlan {
    # Works out how a row can be downloaded: its WinGet id, the community manifest folder, a
    # direct URL, and whether only the msstore source applies.
    param($Row)

    $url = [string]$Row.DownloadUrl
    $id = if ($Row.WinGetId) { $Row.WinGetId } elseif ($Row.SourceId -match '^[^/\s]+\.[^/\s]+$') { $Row.SourceId } else { '' }
    $manifestFolder = ''
    $directUrl = ''
    $storeOnly = $false

    if ($url -match '^https://github\.com/microsoft/winget-pkgs/(tree|blob)/master/(manifests/./.+?)/?$') {
        $manifestFolder = $Matches[2] -replace '/[^/]+\.yaml$', ''
        # Id is every folder between manifests/<letter>/ and the version folder
        $parts = @($manifestFolder -split '/')
        if (-not $id) { $id = $parts[2..($parts.Count - 2)] -join '.' }
    }
    elseif ($url -match '^winget:(winget|msstore)/(.+)$') {
        $id = $Matches[2]
        if ($Matches[1] -eq 'msstore') { $storeOnly = $true }
        else { $manifestFolder = Get-ManifestFolder -Id $id -Version $Row.LatestVersion }
    }
    elseif ($url -match '^https?://') {
        $directUrl = $url -replace '#.*$', ''   # Scoop urls can carry a #/rename suffix
    }
    elseif ($id) {
        $manifestFolder = Get-ManifestFolder -Id $id -Version $Row.LatestVersion
    }

    [pscustomobject]@{ Id = $id; ManifestFolder = $manifestFolder; DirectUrl = $directUrl; StoreOnly = $storeOnly }
}

function Save-AppInstaller {
    # Downloads the installer for one UpdatesRequired row into <OutputDirectory>\<App>_<Version>
    # and returns the DownloadLog row. Tries the community manifest, then the direct URL, then
    # winget download from the winget source and the msstore source.
    param($Row, [string]$OutputDirectory, [string]$Architecture = 'x64', [string]$Scope = 'machine',
          [switch]$Force, [switch]$SkipHashCheck)

    $folderName = Get-FolderName -Application $Row.Application -Version $Row.LatestVersion
    $folder = Join-Path $OutputDirectory $folderName
    Write-AUPLog "$($Row.Application) $($Row.LatestVersion) -> $folderName"

    $result = [pscustomobject]@{
        Application = $Row.Application
        Version     = $Row.LatestVersion
        Folder      = $folder
        Method      = ''
        File        = ''
        HashChecked = $false
        Status      = ''
        Error       = ''
    }

    if (-not $Force -and (Test-Path $folder) -and (Get-ChildItem -Path $folder -File | Where-Object { $_.Extension -notin '.yaml', '.yml' })) {
        $result.Status = 'AlreadyDownloaded'
        Write-AUPLog '  Folder already has an installer, skipping (use -Force to download again)'
        return $result
    }
    New-Item -ItemType Directory -Force -Path $folder | Out-Null

    $plan = Resolve-DownloadPlan -Row $Row
    $id = $plan.Id
    $errors = @()

    # 1. Installer URL from the community manifest
    if ($plan.ManifestFolder) {
        try {
            $installer = Get-InstallerFromManifest -Folder $plan.ManifestFolder -Id $id -Architecture $Architecture -Scope $Scope
            if (-not $installer) { throw "No $Architecture installer found in manifest folder $($plan.ManifestFolder)" }

            $fileName = Get-InstallerFileName -Url $installer.Url -Type $installer.Type -FallbackName "$($id)_$($Row.LatestVersion)"
            $destination = Join-Path $folder $fileName
            Write-AUPLog "  Manifest installer: $($installer.Url)"
            $saved = Save-FromUrl -Url $installer.Url -Destination $destination -Sha256 $installer.Sha256 -SkipHashCheck:$SkipHashCheck
            $result.HashChecked = $saved.HashChecked
            $result.Method = 'WinGetManifest'
            $result.File = $destination
            if ($saved.Warning) { $errors += $saved.Warning }
        }
        catch {
            $errors += "Manifest: $($_.Exception.Message)"
        }
    }

    # 2. Direct download URL from Evergreen, Nevergreen, GitHub or Scoop
    if (-not $result.File -and $plan.DirectUrl) {
        try {
            $fileName = Get-InstallerFileName -Url $plan.DirectUrl -Type '' -FallbackName $folderName
            $destination = Join-Path $folder $fileName
            Write-AUPLog "  Direct download: $($plan.DirectUrl)"
            [void](Save-FromUrl -Url $plan.DirectUrl -Destination $destination -Sha256 '')
            $result.Method = 'DirectUrl'
            $result.File = $destination
        }
        catch {
            $errors += "Direct: $($_.Exception.Message)"
        }
    }

    # 3. winget download, then msstore
    if (-not $result.File -and $id) {
        $wingetSources = if ($plan.StoreOnly) { @('msstore') } else { @('winget', 'msstore') }
        foreach ($source in $wingetSources) {
            try {
                Write-AUPLog "  Falling back to winget download from $source"
                $result.File = Save-WithWinGet -Id $id -Version $Row.LatestVersion -Source $source -Folder $folder -Architecture $Architecture -Scope $Scope
                $result.Method = "winget:$source"
                break
            }
            catch {
                $errors += "${source}: $($_.Exception.Message)"
            }
        }
    }

    if ($result.File) {
        $result.Status = 'Downloaded'
        Write-AUPLog "  Saved $($result.File)"
    }
    else {
        if (-not $id -and -not $plan.DirectUrl) { $errors += 'No download URL or WinGet id for this row' }
        $result.Status = 'Failed'
        Write-AUPLog "  Failed: $($errors -join '; ')" 'WARN'
        # Leave no empty folder behind
        if (-not (Get-ChildItem -Path $folder -Force)) { Remove-Item -Path $folder -Force }
    }
    $result.Error = $errors -join '; '
    return $result
}

#endregion
