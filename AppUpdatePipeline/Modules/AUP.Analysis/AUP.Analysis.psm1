<#
    AUP.Analysis - the Analyze stage for AppUpdatePipeline.

    Works out what an installer is and how to install, uninstall and detect it:
      - installer type (MSI, NSIS, Inno Setup, InstallShield, WiX Burn, Advanced Installer,
        BitRock, Squirrel, 7-Zip and WinRAR self-extractors, MSIX)
      - PE version data and architecture, MSI properties and summary information
      - self-extractors are listed and unpacked with 7-Zip, and the installer inside is analysed
      - silent switches: the winget manifest's switches when the download came from it, else the
        switch database for the installer type
      - a detection definition (MSI product code, or the Add/Remove Programs entry)

    Portions are adapted from app-packager (Lib\InstallerAnalysisCommon), Copyright (c) 2026
    Jason Ulbright, MIT License. See THIRD-PARTY-NOTICES.md.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

# Latin-1 maps every byte to one char, so byte markers can be found with string search
$script:Latin1 = [Text.Encoding]::GetEncoding(28591)

#region File metadata

function Get-AUPPeArchitecture {
    # Machine type from the PE header: x86, x64, arm64, or '' when the file is not a PE image.
    # Adapted from app-packager Get-PeArchitecture (MIT).
    param([Parameter(Mandatory)][string]$Path)

    $stream = $null
    try {
        $stream = [IO.File]::OpenRead($Path)
        $reader = New-Object IO.BinaryReader($stream)
        if ($stream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5A4D) { return '' }
        [void]$stream.Seek(0x3C, [IO.SeekOrigin]::Begin)
        $peOffset = $reader.ReadInt32()
        if ($peOffset -le 0 -or $peOffset -gt ($stream.Length - 6)) { return '' }
        [void]$stream.Seek($peOffset, [IO.SeekOrigin]::Begin)
        if ($reader.ReadUInt32() -ne 0x00004550) { return '' }
        switch ($reader.ReadUInt16()) {
            0x014C  { return 'x86' }
            0x8664  { return 'x64' }
            0xAA64  { return 'arm64' }
            default { return '' }
        }
    }
    catch {
        return ''
    }
    finally {
        if ($stream) { $stream.Dispose() }
    }
}

function Get-AUPMsiInfo {
    # Selected Property table values and the summary Template (platform) of an MSI, read with
    # the Windows Installer COM object. Adapted from app-packager Get-MsiProperties (MIT).
    param([Parameter(Mandatory)][string]$Path)

    $wanted = 'ProductCode', 'ProductVersion', 'ProductName', 'Manufacturer', 'UpgradeCode', 'ALLUSERS', 'MSIINSTALLPERUSER'
    $info = [ordered]@{}
    foreach ($name in $wanted) { $info[$name] = '' }
    $info['Template'] = ''

    $installer = $null; $database = $null; $view = $null; $summary = $null
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        # Mode 0: read only
        $database = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @($Path, 0))
        $view = $database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $database, @('SELECT `Property`, `Value` FROM `Property`'))
        [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
        while ($true) {
            $record = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
            if ($null -eq $record) { break }
            $name = $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, 1)
            if ($wanted -contains $name) {
                $info[$name] = [string]$record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, 2)
            }
            [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($record)
        }
        [void]$view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)

        $summary = $database.GetType().InvokeMember('SummaryInformation', 'GetProperty', $null, $database, @(0))
        # Property 7 is the Template, e.g. "x64;1033"
        $info['Template'] = [string]$summary.GetType().InvokeMember('Property', 'GetProperty', $null, $summary, @(7))
    }
    finally {
        foreach ($object in @($summary, $view, $database, $installer)) {
            if ($null -ne $object -and [Runtime.InteropServices.Marshal]::IsComObject($object)) {
                [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($object)
            }
        }
        # Releases the file handle the database holds
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    }

    $platform = ($info['Template'] -split ';')[0]
    $info['Architecture'] = switch -Regex ($platform) {
        'Arm64'               { 'arm64'; break }
        'x64|Intel64|AMD64'   { 'x64'; break }
        'Intel|^$'            { 'x86'; break }
        default               { '' }
    }
    return [pscustomobject]$info
}

#endregion

#region Installer type

function Get-AUPInstallerType {
    # Installer framework from the extension and binary markers in the first 4 MB:
    # MSI, MSP, Msix, MsixBundle, Zip, Squirrel, WixBurn, NSIS, InnoSetup, InstallShield,
    # AdvancedInstaller, BitRock, 7zSFX, WinRarSFX, or Unknown.
    # Marker list adapted from app-packager Get-InstallerType (MIT).
    param([Parameter(Mandatory)][string]$Path)

    $extension = [IO.Path]::GetExtension($Path).ToLowerInvariant()
    switch ($extension) {
        '.msi'        { return 'MSI' }
        '.msp'        { return 'MSP' }
        '.msix'       { return 'Msix' }
        '.appx'       { return 'Msix' }
        '.msixbundle' { return 'MsixBundle' }
        '.appxbundle' { return 'MsixBundle' }
        '.zip'        { return 'Zip' }
    }

    $stream = [IO.File]::OpenRead($Path)
    try {
        $size = [int][Math]::Min(4MB, $stream.Length)
        $bytes = New-Object byte[] $size
        $read = 0
        while ($read -lt $size) {
            $n = $stream.Read($bytes, $read, $size - $read)
            if ($n -le 0) { break }
            $read += $n
        }
    }
    finally {
        $stream.Dispose()
    }

    $text = $script:Latin1.GetString($bytes, 0, $read)
    $wide = [Text.Encoding]::Unicode.GetString($bytes, 0, $read - ($read % 2))
    $has = { param($marker) $text.IndexOf($marker, [StringComparison]::Ordinal) -ge 0 }
    $hasAny = { param($marker) $text.IndexOf($marker, [StringComparison]::Ordinal) -ge 0 -or $wide.IndexOf($marker, [StringComparison]::Ordinal) -ge 0 }

    # An OLE compound document is an MSI with another extension
    if ($read -ge 4 -and $bytes[0] -eq 0xD0 -and $bytes[1] -eq 0xCF -and $bytes[2] -eq 0x11 -and $bytes[3] -eq 0xE0) { return 'MSI' }

    # Squirrel (Electron) needs two lifecycle markers, or one plus Update.exe; they can be UTF-16
    $squirrelHits = @('SquirrelTemp', 'squirrel-install', 'squirrel-updated', 'squirrel-uninstall', 'squirrel-firstrun', 'squirrel-obsolete' |
        Where-Object { & $hasAny $_ }).Count
    if ($squirrelHits -ge 2 -or ($squirrelHits -ge 1 -and (& $hasAny 'Update.exe'))) { return 'Squirrel' }

    if ((& $has 'WixBundleManifest') -or (& $has '.wixburn')) { return 'WixBurn' }

    if ((& $has 'NullsoftInst') -or (& $has 'Nullsoft.NSIS')) { return 'NSIS' }
    # NSIS first-header signature 0xDEADBEEF (little endian), within the first 64 KB
    $deadbeef = [string][char]0xEF + [char]0xBE + [char]0xAD + [char]0xDE
    $nsisAt = $text.IndexOf($deadbeef, [StringComparison]::Ordinal)
    if ($nsisAt -ge 0 -and $nsisAt -lt 64KB) { return 'NSIS' }

    if (& $has 'Inno Setup') { return 'InnoSetup' }
    if (& $has 'InstallShield') { return 'InstallShield' }
    if (& $has 'Advanced Installer') { return 'AdvancedInstaller' }
    if (& $has 'BitRock') { return 'BitRock' }

    $sevenZip = '7z' + [char]0xBC + [char]0xAF + [char]0x27 + [char]0x1C
    if ((& $has $sevenZip) -or (& $has '!@InstallEnd@!')) { return '7zSFX' }

    $rar = 'Rar!' + [char]0x1A + [char]0x07
    if (& $has $rar) { return 'WinRarSFX' }

    return 'Unknown'
}

function ConvertFrom-AUPWinGetType {
    # winget InstallerType to the type names used here
    param([string]$Type)

    switch ($Type) {
        'msi'      { return 'MSI' }
        'wix'      { return 'MSI' }
        'nullsoft' { return 'NSIS' }
        'inno'     { return 'InnoSetup' }
        'burn'     { return 'WixBurn' }
        'msix'     { return 'Msix' }
        'appx'     { return 'Msix' }
        'zip'      { return 'Zip' }
        'exe'      { return 'Exe' }
        'portable' { return 'Portable' }
        default    { return '' }
    }
}

#endregion

#region Silent switches

function Get-AUPSwitchDatabase {
    # Known silent switches per installer type. Uninstall is how the package removes the app:
    #   MsiProductCode   msiexec /x with the product code
    #   Arp              the Add/Remove Programs entry's uninstaller, with UninstallArgs
    #                    (blank UninstallArgs: the entry's QuietUninstallString, or msiexec for MSI entries)
    #   Payload          depends on the installer inside a self-extractor
    #   None             not packaged automatically
    # Switches adapted from app-packager Get-SilentSwitchDatabase (MIT).
    return @{
        # For MSI, InstallArgs holds extra properties only; the package adds /qn /norestart itself
        'MSI'               = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'MsiProductCode'; Notes = '' }
        'NSIS'              = @{ InstallArgs = '/S'; UninstallArgs = '/S'; Uninstall = 'Arp'; Notes = '/S is case sensitive.' }
        'InnoSetup'         = @{ InstallArgs = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-'; UninstallArgs = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'; Uninstall = 'Arp'; Notes = '' }
        'InstallShield'     = @{ InstallArgs = '/s /v"/qn /norestart"'; UninstallArgs = ''; Uninstall = 'Arp'; Notes = 'Some InstallShield installers need a response file (-s -f1setup.iss).' }
        'WixBurn'           = @{ InstallArgs = '/quiet /norestart'; UninstallArgs = '/uninstall /quiet /norestart'; Uninstall = 'Arp'; Notes = 'Burn bundle; chained packages are installed by the bundle.' }
        'AdvancedInstaller' = @{ InstallArgs = '/exenoui /qn /norestart'; UninstallArgs = ''; Uninstall = 'Arp'; Notes = 'MSI-based; the Add/Remove Programs entry is usually the MSI.' }
        'BitRock'           = @{ InstallArgs = '--mode unattended --unattendedmodeui none'; UninstallArgs = '--mode unattended --unattendedmodeui none'; Uninstall = 'Arp'; Notes = '' }
        'Squirrel'          = @{ InstallArgs = '--silent'; UninstallArgs = '--uninstall -s'; Uninstall = 'Arp'; Notes = 'Installs per user into %LOCALAPPDATA%; deploy it in the user context.' }
        '7zSFX'             = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'Payload'; Notes = 'Self-extracting archive; the installer inside is packaged.' }
        'WinRarSFX'         = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'Payload'; Notes = 'Self-extracting archive; the installer inside is packaged.' }
        'Exe'               = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'Arp'; Notes = 'Custom installer; switches come from the winget manifest or the recipe.' }
        'Unknown'           = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'Arp'; Notes = 'Installer type not recognised; set InstallArgs in the recipe. Common switches: /S, /silent, /quiet, /VERYSILENT.' }
        'Msix'              = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'None'; Notes = 'MSIX packages are not packaged in this version.' }
        'MsixBundle'        = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'None'; Notes = 'MSIX packages are not packaged in this version.' }
        'MSP'               = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'None'; Notes = 'Patches are not packaged in this version.' }
        'Zip'               = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'None'; Notes = 'Archives are not packaged in this version.' }
        'Portable'          = @{ InstallArgs = ''; UninstallArgs = ''; Uninstall = 'None'; Notes = 'Portable apps are not packaged in this version.' }
    }
}

#endregion

#region 7-Zip payloads

function Find-AUP7Zip {
    # 7z.exe: -PreferredPath when it exists, then Program Files, then PATH.
    # Adapted from app-packager Find-7ZipPath (MIT).
    param([string]$PreferredPath)

    if ($PreferredPath -and (Test-Path -LiteralPath $PreferredPath -PathType Leaf)) { return $PreferredPath }
    $candidates = @(
        (Join-Path $env:ProgramFiles '7-Zip\7z.exe')
        $(if (${env:ProgramFiles(x86)}) { Join-Path ${env:ProgramFiles(x86)} '7-Zip\7z.exe' })
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $candidate }
    }
    $command = Get-Command 7z.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    return $null
}

function ConvertFrom-AUP7ZipListing {
    # Parses 'Path = ...' blocks from 7z l -slt output into Name, Size, IsDirectory
    param([string[]]$Lines)

    $entries = New-Object System.Collections.ArrayList
    $inEntries = $false
    $current = $null
    foreach ($line in $Lines) {
        if ($line -match '^-{10,}\s*$') { $inEntries = $true; continue }
        if (-not $inEntries) { continue }
        if ($line -match '^Path = (.*)$') {
            $current = [pscustomobject]@{ Name = $Matches[1]; Size = 0L; IsDirectory = $false }
            [void]$entries.Add($current)
        }
        elseif ($current -and $line -match '^Size = (\d+)') { $current.Size = [long]$Matches[1] }
        elseif ($current -and $line -match '^Folder = \+') { $current.IsDirectory = $true }
        elseif ($current -and $line -match '^Attributes = (\S*)' -and $Matches[1] -match 'D') { $current.IsDirectory = $true }
    }
    return @($entries)
}

function Get-AUPArchiveListing {
    # Entries in an archive or self-extractor, read with 7z l -slt. Returns @() when 7-Zip
    # cannot open the file.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$SevenZipPath)

    $output = & $SevenZipPath l -slt -ba:off -- $Path 2>$null
    if ($LASTEXITCODE -ne 0) {
        # Older 7-Zip versions do not know -ba:off
        $output = & $SevenZipPath l -slt -- $Path 2>$null
    }
    if ($LASTEXITCODE -ne 0) { return @() }
    return @(ConvertFrom-AUP7ZipListing -Lines $output)
}

function Select-AUPInnerInstaller {
    # Picks the installer to run from a self-extractor's file list: an MSI, else setup.exe or
    # install.exe, else the only EXE. Prefers the shallowest path, then the largest file.
    # Returns the relative path, or '' when none fits.
    param([object[]]$Entries)

    $files = @($Entries | Where-Object { -not $_.IsDirectory -and $_.Name })
    $depth = { param($entry) ($entry.Name -split '[\\/]').Count }
    $pick = {
        param($list)
        $list | Sort-Object @{ Expression = { & $depth $_ } }, @{ Expression = { $_.Size }; Descending = $true } | Select-Object -First 1
    }

    $msi = @($files | Where-Object { $_.Name -match '\.msi$' })
    if ($msi.Count) { return (& $pick $msi).Name }

    $setup = @($files | Where-Object { [IO.Path]::GetFileName($_.Name) -match '^(setup|install|installer)\.exe$' })
    if ($setup.Count) { return (& $pick $setup).Name }

    $exe = @($files | Where-Object { $_.Name -match '\.exe$' })
    if ($exe.Count -eq 1) { return $exe[0].Name }
    return ''
}

function Expand-AUPArchive {
    # Extracts an archive or self-extractor with full paths into -Destination
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Destination, [Parameter(Mandatory)][string]$SevenZipPath)

    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    $output = & $SevenZipPath x -y "-o$Destination" -- $Path 2>&1
    if ($LASTEXITCODE -ne 0) {
        $message = ($output | ForEach-Object { [string]$_ } | Where-Object { $_ -match '\w' } | Select-Object -Last 1)
        throw "7-Zip could not extract $Path (exit code $LASTEXITCODE). $message"
    }
}

#endregion

#region Analysis

function Get-AUPArpNamePattern {
    # Add/Remove Programs display name pattern for an app. Versions become wildcards and the
    # rest is kept, so the architecture still tells x64 and x86 entries apart:
    # "7-Zip 24.08 (x64)" -> "7-Zip*(x64)*", "WinSCP 6.3.4" -> "WinSCP*"
    param([string]$AppName)

    # Wildcard characters in the name itself would change the match
    $name = $AppName -replace '[\[\]\*\?]', '?'
    $name = $name -replace '(?i)^\s*(install|uninstall)\s+', ''
    $name = $name -replace '(?i)\bversion\s+\S+', '*'
    $name = $name -replace '\bv?\d+(\.\d+)+\S*', '*'
    $name = $name -replace '\s*\*\s*', '*' -replace '\*+', '*'
    $name = ($name -replace '\s+', ' ').Trim(' -_')
    if (-not $name.Trim('*')) { $name = $AppName }
    if (-not $name.EndsWith('*')) { $name += '*' }
    return $name
}

function Get-AUPInstallerAnalysis {
    # Analyses one installer. -ManifestHint is the installer chosen from the winget manifest
    # (Type, Silent, SilentWithProgress, Scope, ProductCode), used when it describes this file.
    # -WorkFolder is where self-extractors are unpacked (the temp folder by default; the
    # unpacked files are removed afterwards).
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$AppName,
        [string]$Version,
        [string]$SevenZipPath,
        $ManifestHint,
        [string]$WorkFolder
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Installer not found: $Path" }
    if (-not $AppName) { $AppName = [IO.Path]::GetFileNameWithoutExtension($Path) }
    $sevenZip = Find-AUP7Zip -PreferredPath $SevenZipPath
    $notes = New-Object System.Collections.Generic.List[string]

    $item = Get-Item -LiteralPath $Path
    $versionInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($item.FullName)
    $type = Get-AUPInstallerType -Path $item.FullName

    $analysis = [ordered]@{
        File            = $item.FullName
        InstallerType   = $type
        FileVersion     = ([string]$versionInfo.FileVersion).Trim()
        ProductName     = ([string]$versionInfo.ProductName).Trim()
        ProductVersion  = ([string]$versionInfo.ProductVersion).Trim()
        Manufacturer    = ([string]$versionInfo.CompanyName).Trim()
        Architecture    = ''
        ProductCode     = ''
        UpgradeCode     = ''
        Scope           = 'Machine'
        PayloadMode     = 'Direct'
        InnerInstaller  = ''
        InnerType       = ''
        Embedded        = @()
        InstallArgs     = ''
        UninstallArgs   = ''
        UninstallMethod = ''
        SwitchSource    = 'None'
        Detection       = $null
        Packageable     = $true
        Notes           = ''
    }

    # Self-extractors: list them and analyse the installer inside
    $extractTo = $null
    $effectivePath = $item.FullName
    $effectiveType = $type
    if ($type -in '7zSFX', 'WinRarSFX', 'Unknown', 'Exe' -and $sevenZip) {
        $entries = @(Get-AUPArchiveListing -Path $item.FullName -SevenZipPath $sevenZip)
        $analysis.Embedded = @($entries | Where-Object { -not $_.IsDirectory -and $_.Name -match '\.(msi|msp|exe)$' } |
            Select-Object -First 20 | ForEach-Object { $_.Name })
        $inner = Select-AUPInnerInstaller -Entries $entries
        if ($inner -and $type -in '7zSFX', 'WinRarSFX') {
            $parent = if ($WorkFolder) { $WorkFolder } else { [IO.Path]::GetTempPath() }
            $extractTo = Join-Path $parent ('AUP_payload_' + [guid]::NewGuid().ToString('N').Substring(0, 12))
            try {
                Expand-AUPArchive -Path $item.FullName -Destination $extractTo -SevenZipPath $sevenZip
                $effectivePath = Join-Path $extractTo $inner
                $effectiveType = Get-AUPInstallerType -Path $effectivePath
                $analysis.PayloadMode = 'Extract'
                $analysis.InnerInstaller = $inner
                $analysis.InnerType = $effectiveType
                $notes.Add("Self-extractor: the package unpacks it and runs $inner ($effectiveType).")
            }
            catch {
                $notes.Add("Could not unpack the self-extractor: $($_.Exception.Message)")
                $effectivePath = $item.FullName
                $effectiveType = $type
            }
        }
    }
    elseif ($type -in '7zSFX', 'WinRarSFX') {
        $notes.Add('7-Zip is not installed, so the self-extractor could not be opened. Install 7-Zip, or set SevenZipPath in settings.')
    }
    if ($type -in '7zSFX', 'WinRarSFX' -and $analysis.PayloadMode -ne 'Extract') {
        # No installer inside (e.g. 7-Zip's own setup): a custom installer, run as it is
        $effectiveType = 'Exe'
        if ($sevenZip) { $notes.Add('No installer found inside the self-extractor, so it is run as a custom installer.') }
    }

    try {
        if ($effectiveType -eq 'MSI') {
            $msi = Get-AUPMsiInfo -Path $effectivePath
            $analysis.ProductCode = $msi.ProductCode
            $analysis.UpgradeCode = $msi.UpgradeCode
            $analysis.ProductName = $msi.ProductName
            $analysis.ProductVersion = $msi.ProductVersion
            $analysis.Manufacturer = $msi.Manufacturer
            $analysis.Architecture = $msi.Architecture
            # ConfigMgr installs in the system context, where a per-user MSI would install for SYSTEM
            $perUser = $msi.ALLUSERS -eq '' -or ($msi.ALLUSERS -eq '2' -and $msi.MSIINSTALLPERUSER -eq '1')
            if ($perUser) {
                $analysis.InstallArgs = 'ALLUSERS=1'
                $notes.Add('The MSI defaults to a per-user install, so ALLUSERS=1 is added to install it per machine.')
            }
        }
        else {
            $analysis.Architecture = Get-AUPPeArchitecture -Path $effectivePath
            if ($effectivePath -ne $item.FullName) {
                $innerInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($effectivePath)
                if ($innerInfo.ProductName) { $analysis.ProductName = [string]$innerInfo.ProductName }
                if ($innerInfo.ProductVersion) { $analysis.ProductVersion = [string]$innerInfo.ProductVersion }
                if ($innerInfo.CompanyName) { $analysis.Manufacturer = [string]$innerInfo.CompanyName }
            }
        }
    }
    finally {
        if ($extractTo -and (Test-Path -LiteralPath $extractTo)) {
            Remove-Item -LiteralPath $extractTo -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    if ($effectiveType -eq 'Squirrel') { $analysis.Scope = 'User' }

    # Switches: the winget manifest's own when it describes this installer, else the database
    $database = Get-AUPSwitchDatabase
    $entry = if ($database.ContainsKey($effectiveType)) { $database[$effectiveType] } else { $database['Unknown'] }
    if ($effectiveType -ne 'MSI') { $analysis.InstallArgs = $entry.InstallArgs }
    $analysis.UninstallArgs = $entry.UninstallArgs
    $analysis.UninstallMethod = $entry.Uninstall
    if ($entry.Uninstall -eq 'None') { $analysis.Packageable = $false }
    if ($entry.Notes) { $notes.Add($entry.Notes) }
    if ($effectiveType -eq 'MSI' -or $analysis.InstallArgs) { $analysis.SwitchSource = 'Database' }

    if ($ManifestHint -and $analysis.PayloadMode -eq 'Direct') {
        $hintType = ConvertFrom-AUPWinGetType $ManifestHint.Type
        $fits = $hintType -eq $effectiveType -or $hintType -eq 'Exe' -or ($effectiveType -in 'Unknown', 'Exe' -and $hintType)
        if ($fits) {
            if ($effectiveType -in 'Unknown', 'Exe' -and $hintType -and $hintType -ne 'Exe') {
                # The manifest names the framework that the binary scan missed
                $effectiveType = $hintType
                $analysis.InstallerType = $hintType
                $known = $database[$hintType]
                if ($known) {
                    $analysis.InstallArgs = $known.InstallArgs; $analysis.UninstallArgs = $known.UninstallArgs
                    $analysis.UninstallMethod = $known.Uninstall; $analysis.SwitchSource = 'Database'
                }
            }
            $silent = if ($ManifestHint.Silent) { $ManifestHint.Silent } else { $ManifestHint.SilentWithProgress }
            if ($silent -and $effectiveType -ne 'MSI') {
                $analysis.InstallArgs = ("$silent $($ManifestHint.Custom)").Trim()
                $analysis.SwitchSource = 'WinGetManifest'
            }
            if ($ManifestHint.Scope -eq 'user') { $analysis.Scope = 'User' }
        }
        else {
            $notes.Add("The winget manifest lists a $($ManifestHint.Type) installer, but this file looks like $effectiveType; manifest switches not used.")
        }
    }
    if (-not $analysis.InstallArgs -and $effectiveType -ne 'MSI' -and $analysis.Packageable) {
        $notes.Add('No silent switches known: set InstallArgs in the recipe before packaging.')
    }

    # Detection
    $detectVersion = if ($effectiveType -eq 'MSI' -and $analysis.ProductVersion) { $analysis.ProductVersion } else { $Version }
    if ($effectiveType -eq 'MSI' -and $analysis.ProductCode) {
        $analysis.Detection = [pscustomobject][ordered]@{ Type = 'MsiProductCode'; ProductCode = $analysis.ProductCode; Version = $detectVersion }
    }
    else {
        $analysis.Detection = [pscustomobject][ordered]@{
            Type        = 'ArpEntry'
            DisplayName = Get-AUPArpNamePattern $AppName
            Version     = $detectVersion
            Scope       = $analysis.Scope
        }
    }

    if ($analysis.PayloadMode -eq 'Extract') { $analysis.InnerType = $effectiveType }
    $analysis.Notes = ($notes | Select-Object -Unique) -join ' '
    return [pscustomobject]$analysis
}

function Get-AUPEffectiveInstallerType {
    # The type that is actually installed: the inner installer of a self-extractor, else the file's
    param([Parameter(Mandatory)]$Analysis)
    if ($Analysis.PayloadMode -eq 'Extract' -and $Analysis.InnerType) { return $Analysis.InnerType }
    return $Analysis.InstallerType
}

#endregion
