<#
    AUP.Sources - latest-version lookups for AppUpdatePipeline.

    Sources: Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub, Scoop, and Web
    (a vendor's own site: a manual URL, a page read with patterns, or a permalink).
    Also holds the automatic WinGet id, Evergreen name and Chocolatey id lookups, and the
    per-row check and report functions used by Get-AppVersions1.ps1.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

$script:SourceNames = @('Evergreen', 'Nevergreen', 'WinGet', 'MSStore', 'WinGetRepo', 'Chocolatey', 'GitHub', 'Scoop', 'Web')

# Scoop buckets used by the Scoop source. Branch is master for all three.
$script:ScoopBuckets = @{
    'main'     = 'ScoopInstaller/Main'
    'extras'   = 'ScoopInstaller/Extras'
    'versions' = 'ScoopInstaller/Versions'
}

# winget search results by search name, shared by rows that clean up to the same name
$script:WinGetSearchCache = @{}

# winget's exit code for "no package found" (APPINSTALLER_CLI_ERROR_NO_APPLICATIONS_FOUND)
$script:WinGetNoResultsExitCode = -1978335212

# Time of the last Chocolatey feed request, used to space requests out
$script:ChocolateyLastCall = [datetime]::MinValue

#region Candidate selection

function Select-LatestCandidate {
    # Shared filter for name-based module sources (Evergreen, Nevergreen)
    param($Candidates, $Row, [string]$Arch)

    $architecture = if ($Row.Architecture) { $Row.Architecture } else { $Arch }

    # Without a Channel on the row, pre-release builds are left out, e.g. Chrome Canary, VS Code
    # Insider or Firefox "Developer" (matched by word, so "Developer" and "Beta Channel" count)
    $preRelease = '(?i)\b(beta|dev|developer|devedition|canary|insiders?|preview|nightly|alpha|rc|test|unstable|aurora)\b'
    $filtered = @($Candidates |
        Where-Object { $_.Version } |
        Where-Object { if ($Row.Channel) { -not $_.Channel -or $_.Channel -eq $Row.Channel } else { $_.Channel -notmatch $preRelease } } |
        Where-Object { -not $Row.Type -or -not $_.Type -or $_.Type -eq $Row.Type })

    # Prefer the requested architecture, then architecture-neutral builds, then x86 (as for
    # apps such as WinSCP that only publish x86). A row with Architecture set gets that only.
    $ranked = foreach ($candidate in $filtered) {
        $rank = if (-not $candidate.Architecture -or $candidate.Architecture -match '^(?i)(neutral|any|all)$') { 1 }
                elseif ($candidate.Architecture -eq $architecture) { 0 }
                elseif (-not $Row.Architecture -and $candidate.Architecture -eq 'x86') { 2 }
                else { continue }
        # An installer before a portable archive of the same release (Notepad++ ships both)
        $typeRank = if ([string]$candidate.Type -match '^(?i)(zip|7z|rar|tar|gz|tgz|xz)$' -or [string]$candidate.URI -match '(?i)portable|\.(zip|7z)$') { 1 } else { 0 }
        # English or language-neutral builds before other languages (Firefox has one per language)
        $language = [string]$candidate.Language
        $languageRank = if ($Row.PSObject.Properties['Language'] -and $Row.Language) { if ($language -eq $Row.Language) { 0 } else { 1 } }
                        elseif (-not $language -or $language -match '^(?i)(en|en-us|neutral|multi|multilingual|all)$') { 0 }
                        elseif ($language -match '^(?i)en-') { 1 }
                        else { 2 }
        [pscustomobject]@{ Rank = $rank; TypeRank = $typeRank; LanguageRank = $languageRank; Candidate = $candidate }
    }

    $best = $ranked |
        Sort-Object -Property Rank, TypeRank, LanguageRank, @{ Expression = { ConvertTo-ComparableVersion $_.Candidate.Version }; Descending = $true } |
        Select-Object -First 1

    if (-not $best -and @($Candidates).Count) {
        throw "$(@($Candidates).Count) result(s), none for architecture $architecture" +
            $(if ($Row.Channel) { ", channel $($Row.Channel)" } else { ' in a stable channel' }) +
            $(if ($Row.Type) { ", type $($Row.Type)" } else { '' })
    }
    if ($best) { $best.Candidate }
}

#endregion

#region Prerequisites

function Initialize-Prerequisites {
    # Prepares the modules and tools used by the sources this run will query. A missing
    # prerequisite is reported here and again in the Error column of each affected row.
    param([string[]]$UsedSources, [bool]$IdLookup)

    if ('Evergreen' -in $UsedSources -and (Install-RequiredModule -Name 'Evergreen')) {
        # Evergreen keeps app definitions in a local cache (%LocalAppData%\Evergreen) that
        # Update-Evergreen downloads and refreshes. Without it Get-EvergreenApp knows no apps.
        # At most once an hour: each GUI stage and each scheduled run is a new session, and the
        # definitions change a few times a week
        $stamp = Join-Path $env:LOCALAPPDATA 'AppUpdatePipeline\EvergreenUpdated.txt'
        $last = if (Test-Path -LiteralPath $stamp) { (Get-Item -LiteralPath $stamp).LastWriteTimeUtc } else { [datetime]::MinValue }
        try {
            if (([datetime]::UtcNow - $last).TotalMinutes -lt 60) {
                Write-AUPLog "Evergreen app definitions were updated at $($last.ToLocalTime().ToString('HH:mm')); not updating again within the hour"
            }
            else {
                Write-AUPLog 'Updating Evergreen app definitions (Update-Evergreen)'
                Update-Evergreen -ErrorAction Stop 3>$null 6>$null
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $stamp) | Out-Null
                Set-Content -LiteralPath $stamp -Value ([datetime]::UtcNow.ToString('o'))
            }
        }
        catch {
            $cache = Get-EvergreenAppsPath -ErrorAction SilentlyContinue
            if ($cache -and (Test-Path $cache)) {
                Write-AUPLog "Update-Evergreen failed, using existing cache at ${cache}: $($_.Exception.Message)" 'WARN'
            }
            else {
                Write-AUPLog "Update-Evergreen failed and no local cache exists. Evergreen lookups will fail: $($_.Exception.Message)" 'WARN'
            }
        }
    }

    # Nevergreen has its app definitions built in and needs no update step
    if ('Nevergreen' -in $UsedSources) { [void](Install-RequiredModule -Name 'Nevergreen') }

    if (($IdLookup -or @($UsedSources | Where-Object { $_ -in 'WinGet', 'MSStore' }).Count) -and
        -not (Get-AUPWinGetPath)) {
        Write-AUPLog 'winget is not installed for this account (it is not available on Windows Server 2022). The WinGet source and the ID lookup use the winget package index instead; the Microsoft Store source is unavailable.' 'WARN'
    }

    if (@($UsedSources | Where-Object { $_ -in 'GitHub', 'WinGetRepo', 'Scoop' }).Count -and -not $env:GITHUB_TOKEN) {
        Write-AUPLog 'GITHUB_TOKEN is not set. GitHub, WinGetRepo and Scoop share a limit of about 60 GitHub API requests per hour.' 'WARN'
    }
}

#endregion

#region Module-based sources

function Get-LatestFromEvergreen {
    param($Row, [string]$Arch)

    if (-not (Get-Command Get-EvergreenApp -ErrorAction SilentlyContinue)) {
        throw 'Evergreen module not installed. Run: Install-Module Evergreen'
    }

    # SourceId is an Evergreen name when Source is Evergreen; otherwise it may be another
    # source's id, so the name found by the automatic lookup comes first
    $name = if ($Row.Source -eq 'Evergreen' -and $Row.SourceId) { $Row.SourceId }
            elseif ($Row.EvergreenName) { $Row.EvergreenName }
            elseif ($Row.SourceId) { $Row.SourceId }
            else { $Row.AppName }
    # The automatic name lookup checked the Evergreen catalog and found no app for this row:
    # asking Get-EvergreenApp with the raw name would only fail (and print "not found" warnings)
    if ($Row.Source -ne 'Evergreen' -and -not $Row.EvergreenName -and $Row.EvergreenMatch -like 'No confident*') { return $null }
    $candidates = @(Get-EvergreenApp -Name $name -ErrorAction Stop -WarningAction SilentlyContinue 6>$null)

    $best = Select-LatestCandidate -Candidates $candidates -Row $Row -Arch $Arch
    if (-not $best) { return $null }

    [pscustomobject]@{ Version = $best.Version; DownloadUrl = $best.URI }
}

function Get-LatestFromNevergreen {
    param($Row, [string]$Arch)

    if (-not (Get-Command Get-NevergreenApp -ErrorAction SilentlyContinue)) {
        throw 'Nevergreen module not installed. Run: Install-Module Nevergreen'
    }

    $name = if ($Row.SourceId) { $Row.SourceId } else { $Row.AppName }
    $candidates = @(Get-NevergreenApp -Name $name -ErrorAction Stop)

    $best = Select-LatestCandidate -Candidates $candidates -Row $Row -Arch $Arch
    if (-not $best) { return $null }

    [pscustomobject]@{ Version = $best.Version; DownloadUrl = $best.URI }
}

#endregion

#region Windows Package Manager and Chocolatey sources

function Get-LatestFromWinGet {
    # Used for the 'winget' source (cdn.winget.microsoft.com) and the 'msstore' source
    param([string]$Id, [string]$Source = 'winget')

    if (-not $Id) { throw "WinGet ($Source) lookup needs SourceId." }
    if (-not (Get-AUPWinGetPath)) {
        # No winget program (Windows Server 2022): the winget source's own package index
        # answers instead. The Microsoft Store source can only be reached through winget.
        if ($Source -ne 'winget') { throw 'The Microsoft Store source needs the winget program, which this computer does not have (it is not available on Windows Server 2022).' }
        $version = Get-AUPWinGetIndexVersion -Id $Id
        if (-not $version) { return $null }
        return [pscustomobject]@{ Version = $version; DownloadUrl = "winget:$Source/$Id" }
    }

    $output = & (Get-AUPWinGetPath) show --id $Id --exact --source $Source --accept-source-agreements --disable-interactivity 2>&1
    if ($LASTEXITCODE -eq $script:WinGetNoResultsExitCode) { return $null }
    if ($LASTEXITCODE -ne 0) { throw "winget show failed (exit 0x$('{0:X8}' -f $LASTEXITCODE)): $((@($output) | Where-Object { "$_".Trim() } | Select-Object -Last 1))" }

    # "Version:" is the English label. Other Windows display languages need a different pattern.
    $version = $null
    foreach ($line in $output) {
        if ($line -match '^\s*Version:\s*(\S.*?)\s*$') {
            $version = $Matches[1]
            break
        }
    }
    if (-not $version) { return $null }

    [pscustomobject]@{ Version = $version; DownloadUrl = "winget:$Source/$Id" }
}

function Select-WinGetRepoVersion {
    # Picks the latest version from the folder names in a winget-pkgs package folder.
    # The folder can also hold related packages, e.g. DesktopRuntime/8/x86 or
    # SQLServerManagementStudio/22. Version folders start with a digit, and when any
    # dotted version exists, dotless names like 22 are treated as package folders.
    param([string[]]$FolderNames)

    $versions = @()
    foreach ($name in $FolderNames) {
        if ($name -notmatch '^v?\d') { continue }
        $parsed = ConvertTo-ComparableVersion $name
        if ($parsed) { $versions += [pscustomobject]@{ Name = $name; Parsed = $parsed } }
    }
    $dotted = @($versions | Where-Object { $_.Name -match '\.' })
    if ($dotted.Count) { $versions = $dotted }

    $latest = $versions | Sort-Object -Property Parsed -Descending | Select-Object -First 1
    if ($latest) { return $latest.Name }
    return $null
}

function Get-LatestFromWinGetRepo {
    # Reads the community manifest folders in microsoft/winget-pkgs via the GitHub API.
    # Each version is a folder, so the highest folder name is the latest published version.
    param([string]$Id)

    if (-not $Id -or $Id -notmatch '\.') {
        throw 'WinGetRepo needs SourceId as a WinGet identifier, e.g. Google.Chrome'
    }

    $segments = @($Id -split '\.')
    $first = $segments[0].Substring(0, 1).ToLower()
    $path = "manifests/$first/" + ($segments -join '/')

    $listing = Invoke-AUPWebRequest -Rest -Uri "https://api.github.com/repos/microsoft/winget-pkgs/contents/$path" -Headers (Get-GitHubHeaders)

    $folders = @($listing | Where-Object { $_.type -eq 'dir' } | ForEach-Object { [string]$_.name })
    $latest = Select-WinGetRepoVersion -FolderNames $folders
    if (-not $latest) { return $null }

    [pscustomobject]@{
        Version     = $latest
        DownloadUrl = "https://github.com/microsoft/winget-pkgs/tree/master/$path/$latest"
    }
}

function Invoke-ChocolateyFeed {
    # Queries the Chocolatey community feed (OData v2) directly, so choco does not need to be
    # installed. Returns Id, Title, Version and Authors for each latest stable package.
    # The feed limits request rates, so calls are spaced out.
    param([string]$Query)

    $elapsed = ((Get-Date) - $script:ChocolateyLastCall).TotalMilliseconds
    if ($elapsed -lt 500) { Start-Sleep -Milliseconds (500 - $elapsed) }
    $script:ChocolateyLastCall = Get-Date

    $content = (Invoke-AUPWebRequest -Uri "https://community.chocolatey.org/api/v2/$Query" -TimeoutSec 60).Content
    $feed = [xml]$content

    foreach ($entry in @($feed.feed.entry)) {
        if (-not $entry) { continue }
        [pscustomobject]@{
            Id      = [string]$entry.title.'#text'
            Title   = [string]$entry.properties.Title
            Version = [string]$entry.properties.Version
            Authors = [string]$entry.author.name
        }
    }
}

function Remove-PackageFixDate {
    # Chocolatey republishes a package by adding a date as the fourth part, e.g. LAPS 6.2.0 becomes
    # 6.2.0.20260126. The date is not part of the application version, so it is removed.
    param([string]$Version)
    return ($Version -replace '^(\d+\.\d+\.\d+)\.(19|20)\d{6}$', '$1')
}

function Get-LatestFromChocolatey {
    param([string]$Id)

    if (-not $Id) { throw 'Chocolatey lookup needs SourceId (package id, e.g. googlechrome).' }

    $escaped = [uri]::EscapeDataString($Id.Replace("'", "''"))
    $package = Invoke-ChocolateyFeed -Query "Packages()?`$filter=Id%20eq%20'$escaped'%20and%20IsLatestVersion&`$top=1" |
        Select-Object -First 1
    if (-not $package -or -not $package.Version) { return $null }

    [pscustomobject]@{ Version = (Remove-PackageFixDate $package.Version); DownloadUrl = "choco:$($package.Id)" }
}

#endregion

#region GitHub and Scoop sources

function Get-LatestFromGitHub {
    param([string]$Id)

    if ($Id -notmatch '^[^/\s]+/[^/\s]+$') {
        throw 'GitHub needs SourceId in the form owner/repo, e.g. microsoft/terminal'
    }

    # /releases/latest excludes drafts and prereleases
    $release = Invoke-AUPWebRequest -Rest -Uri "https://api.github.com/repos/$Id/releases/latest" -Headers (Get-GitHubHeaders)

    $asset = $release.assets |
        Where-Object { $_.name -match '(x64|amd64|x86_64).*\.(msi|exe|msix)$' } |
        Select-Object -First 1

    $url = if ($asset) { $asset.browser_download_url } else { $release.html_url }

    [pscustomobject]@{
        Version     = ($release.tag_name -replace '^[vV]', '')
        DownloadUrl = $url
    }
}

function Get-LatestFromScoop {
    # SourceId is "app" (main bucket) or "bucket/app".
    # main and extras hold the current manifest, so its version field is the latest.
    # versions holds pinned older releases, so the highest pinned version is returned.
    param([string]$Id)

    if (-not $Id) { throw 'Scoop lookup needs SourceId: app or bucket/app, e.g. extras/notepad2' }

    $bucket = 'main'
    $app = $Id
    if ($Id -match '^([^/]+)/(.+)$') {
        $bucket = $Matches[1].ToLower()
        $app = $Matches[2]
    }
    if (-not $script:ScoopBuckets.ContainsKey($bucket)) {
        throw "Unknown Scoop bucket '$bucket'. Use main, extras or versions."
    }
    $repo = $script:ScoopBuckets[$bucket]

    if ($bucket -eq 'versions') {
        $listing = Invoke-AUPWebRequest -Rest -Uri "https://api.github.com/repos/$repo/contents/bucket" -Headers (Get-GitHubHeaders)
        $pattern = '^' + [regex]::Escape($app) + '[@-](.+)\.json$'

        $pinned = @()
        foreach ($item in $listing) {
            if ($item.name -match $pattern) {
                $pinned += [pscustomobject]@{ Version = $Matches[1]; Url = $item.download_url }
            }
        }
        $latest = $pinned |
            Sort-Object -Property @{ Expression = { ConvertTo-ComparableVersion $_.Version }; Descending = $true } |
            Select-Object -First 1
        if (-not $latest) { return $null }

        return [pscustomobject]@{ Version = $latest.Version; DownloadUrl = $latest.Url }
    }

    $manifestUrl = "https://raw.githubusercontent.com/$repo/master/bucket/$app.json"
    $manifest = Get-JsonFromUrl -Url $manifestUrl

    $download = $manifest.url
    if (-not $download -and $manifest.architecture) { $download = $manifest.architecture.'64bit'.url }
    if ($download -is [array]) { $download = $download[0] }
    if (-not $download) { $download = $manifestUrl }

    [pscustomobject]@{ Version = [string]$manifest.version; DownloadUrl = $download }
}

#endregion

#region Automatic ID lookup

#region winget package index (for computers without winget, such as Windows Server 2022)

# winget itself reads this signed package: an MSIX holding Public\index.db (SQLite). It is
# downloaded once every few hours, verified (Microsoft signature, block map, every block of
# index.db) and read with Windows' own SQLite library (winsqlite3.dll), so the automatic ID
# lookup and the WinGet version source also work where the winget program is not installed.
$script:WinGetIndexUrl = 'https://cdn.winget.microsoft.com/cache/source.msix'
$script:WinGetIndexFolder = Join-Path $env:LOCALAPPDATA 'AppUpdatePipeline\WinGetIndex'
$script:WinGetIndexMaxAgeHours = 6
$script:WinGetIndexPath = $null

if (-not ('AUPSqlite' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class AUPSqlite {
    const string Lib = "winsqlite3.dll";
    [DllImport(Lib, EntryPoint = "sqlite3_open_v2", CallingConvention = CallingConvention.StdCall)] static extern int Open(byte[] file, out IntPtr db, int flags, IntPtr vfs);
    [DllImport(Lib, EntryPoint = "sqlite3_close", CallingConvention = CallingConvention.StdCall)] static extern int Close(IntPtr db);
    [DllImport(Lib, EntryPoint = "sqlite3_prepare_v2", CallingConvention = CallingConvention.StdCall)] static extern int Prepare(IntPtr db, byte[] sql, int bytes, out IntPtr stmt, IntPtr tail);
    [DllImport(Lib, EntryPoint = "sqlite3_bind_text", CallingConvention = CallingConvention.StdCall)] static extern int BindText(IntPtr stmt, int index, byte[] text, int bytes, IntPtr destructor);
    [DllImport(Lib, EntryPoint = "sqlite3_step", CallingConvention = CallingConvention.StdCall)] static extern int Step(IntPtr stmt);
    [DllImport(Lib, EntryPoint = "sqlite3_finalize", CallingConvention = CallingConvention.StdCall)] static extern int Finalize(IntPtr stmt);
    [DllImport(Lib, EntryPoint = "sqlite3_column_count", CallingConvention = CallingConvention.StdCall)] static extern int ColumnCount(IntPtr stmt);
    [DllImport(Lib, EntryPoint = "sqlite3_column_text", CallingConvention = CallingConvention.StdCall)] static extern IntPtr ColumnText(IntPtr stmt, int index);
    [DllImport(Lib, EntryPoint = "sqlite3_column_bytes", CallingConvention = CallingConvention.StdCall)] static extern int ColumnBytes(IntPtr stmt, int index);
    // Runs a read-only query with text parameters bound (?1, ?2, ...); SQL is never built from values
    public static List<string[]> Query(string path, string sql, string[] parameters) {
        IntPtr db; var rows = new List<string[]>();
        if (Open(Encoding.UTF8.GetBytes(path + "\0"), out db, 1, IntPtr.Zero) != 0) { Close(db); throw new Exception("Cannot open " + path); }
        try {
            IntPtr stmt;
            int rc = Prepare(db, Encoding.UTF8.GetBytes(sql + "\0"), -1, out stmt, IntPtr.Zero);
            if (rc != 0) throw new Exception("SQLite prepare failed (" + rc + ")");
            try {
                for (int i = 0; parameters != null && i < parameters.Length; i++) {
                    byte[] value = Encoding.UTF8.GetBytes(parameters[i] ?? "");
                    BindText(stmt, i + 1, value, value.Length, new IntPtr(-1));   // SQLITE_TRANSIENT: SQLite copies the value
                }
                while ((rc = Step(stmt)) == 100) {
                    int n = ColumnCount(stmt); var row = new string[n];
                    for (int c = 0; c < n; c++) {
                        IntPtr p = ColumnText(stmt, c); if (p == IntPtr.Zero) continue;
                        byte[] b = new byte[ColumnBytes(stmt, c)]; Marshal.Copy(p, b, 0, b.Length); row[c] = Encoding.UTF8.GetString(b);
                    }
                    rows.Add(row);
                }
                if (rc != 101) throw new Exception("SQLite step failed (" + rc + ")");
            }
            finally { Finalize(stmt); }
        }
        finally { Close(db); }
        return rows;
    }
}
'@
}

function Test-AUPMsixPackage {
    # Verifies an unpacked MSIX: AppxSignature.p7x is validly signed by Microsoft (chain to a
    # trusted root), it covers AppxBlockMap.xml (AXBM digest), and every 64 KB block of -File
    # matches the block map. Throws on any mismatch.
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$File)
    Add-Type -AssemblyName System.Security
    $p7x = [IO.File]::ReadAllBytes((Join-Path $Folder 'AppxSignature.p7x'))
    if ([Text.Encoding]::ASCII.GetString($p7x, 0, 4) -ne 'PKCX') { throw 'The package signature is not an MSIX signature.' }
    $cms = New-Object Security.Cryptography.Pkcs.SignedCms
    $cms.Decode($p7x[4..($p7x.Length - 1)])
    $cms.CheckSignature($true)
    $signer = $cms.SignerInfos[0].Certificate
    if ($signer.Subject -notmatch '^CN=Microsoft Corporation,') { throw "The package is signed by '$($signer.Subject)', not Microsoft." }
    $chain = New-Object Security.Cryptography.X509Certificates.X509Chain
    $chain.ChainPolicy.RevocationMode = 'NoCheck'
    if (-not $chain.Build($signer)) { throw "The package signature does not chain to a trusted root: $(($chain.ChainStatus | ForEach-Object { $_.StatusInformation.Trim() }) -join '; ')" }

    $content = $cms.ContentInfo.Content
    $at = [Text.Encoding]::ASCII.GetString($content).IndexOf('APPX')
    if ($at -lt 0) { throw 'The package signature has no APPX digests.' }
    $digests = @{}
    for ($i = $at + 4; $i + 36 -le $content.Length; $i += 36) {
        $tag = [Text.Encoding]::ASCII.GetString($content, $i, 4)
        if ($tag -notmatch '^AX[A-Z]{2}$') { break }
        $digests[$tag] = ([BitConverter]::ToString($content, $i + 4, 32) -replace '-', '')
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $mapPath = Join-Path $Folder 'AppxBlockMap.xml'
        if (([BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($mapPath))) -replace '-', '') -ne $digests['AXBM']) { throw 'The block map does not match the package signature.' }
        $map = [xml][IO.File]::ReadAllText($mapPath)
        $entry = @($map.BlockMap.File | Where-Object { $_.Name -eq $File })[0]
        if (-not $entry) { throw "$File is not in the package block map." }
        $path = Join-Path $Folder $File
        if ((Get-Item -LiteralPath $path).Length -ne [long]$entry.Size) { throw "$File has the wrong size." }
        $stream = [IO.File]::OpenRead($path)
        $buffer = New-Object byte[] 65536
        try {
            foreach ($block in @($entry.Block)) {
                $read = 0
                while ($read -lt $buffer.Length) { $n = $stream.Read($buffer, $read, $buffer.Length - $read); if ($n -le 0) { break }; $read += $n }
                if ([Convert]::ToBase64String($sha.ComputeHash($buffer, 0, $read)) -ne $block.Hash) { throw "$File does not match the signed block map." }
            }
        }
        finally { $stream.Close() }
    }
    finally { $sha.Dispose() }
}

function Get-AUPWinGetIndex {
    # The path of a verified winget index.db, downloaded when the cached one is older than
    # $script:WinGetIndexMaxAgeHours (or with -Force). Kept per user in %LOCALAPPDATA%.
    param([switch]$Force)
    if ($script:WinGetIndexPath -and -not $Force -and (Test-Path -LiteralPath $script:WinGetIndexPath)) { return $script:WinGetIndexPath }
    $database = Join-Path $script:WinGetIndexFolder 'index.db'
    $fresh = (Test-Path -LiteralPath $database) -and (([datetime]::UtcNow - (Get-Item -LiteralPath $database).LastWriteTimeUtc).TotalHours -lt $script:WinGetIndexMaxAgeHours)
    if ($fresh -and -not $Force) { $script:WinGetIndexPath = $database; return $database }

    Write-AUPLog 'Downloading the winget package index (cdn.winget.microsoft.com)'
    New-Item -ItemType Directory -Force -Path $script:WinGetIndexFolder | Out-Null
    $work = Join-Path $script:WinGetIndexFolder ('new_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $package = Save-AUPWebFile -Url $script:WinGetIndexUrl -Destination (Join-Path $work 'source.msix') -TimeoutSec 300 -NoResume
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $unpacked = Join-Path $work 'x'
        [IO.Compression.ZipFile]::ExtractToDirectory($package, $unpacked)
        Test-AUPMsixPackage -Folder $unpacked -File 'Public\index.db'
        Move-Item -LiteralPath (Join-Path $unpacked 'Public\index.db') -Destination $database -Force
        (Get-Item -LiteralPath $database).LastWriteTimeUtc = [datetime]::UtcNow
        Write-AUPLog '  winget package index verified (Microsoft signature and block map)'
    }
    finally { if (Test-Path -LiteralPath $work) { [IO.Directory]::Delete($work, $true) } }
    $script:WinGetIndexPath = $database
    return $database
}

function Search-AUPWinGetIndex {
    # Name/Id pairs whose package name contains -Name (case-insensitive), like
    # "winget search --name"; the latest name of each package
    param([Parameter(Mandatory)][string]$Name)
    $escaped = $Name.Replace('\', '\\').Replace('%', '\%').Replace('_', '\_')
    $sql = "SELECT ids.id, names.name, versions.version FROM manifest JOIN ids ON ids.rowid = manifest.id JOIN names ON names.rowid = manifest.name JOIN versions ON versions.rowid = manifest.version WHERE names.name LIKE ?1 ESCAPE '\'"
    $rows = [AUPSqlite]::Query((Get-AUPWinGetIndex), $sql, @("%$escaped%"))
    $rows | Group-Object { $_[0] } | ForEach-Object {
        $latest = $_.Group | Sort-Object -Property @{ Expression = { ConvertTo-ComparableVersion $_[2] }; Descending = $true } | Select-Object -First 1
        [pscustomobject]@{ Name = $latest[1]; Id = $latest[0] }
    }
}

function Get-AUPWinGetIndexVersion {
    # The highest version of a package id in the index, or $null
    param([Parameter(Mandatory)][string]$Id)
    $sql = 'SELECT versions.version FROM manifest JOIN ids ON ids.rowid = manifest.id JOIN versions ON versions.rowid = manifest.version WHERE ids.id = ?1 COLLATE NOCASE'
    $versions = @([AUPSqlite]::Query((Get-AUPWinGetIndex), $sql, @($Id)) | ForEach-Object { $_[0] })
    return @($versions | Sort-Object -Property @{ Expression = { ConvertTo-ComparableVersion $_ }; Descending = $true } | Select-Object -First 1)[0]
}

#endregion

#region Connectivity: which sources this account can reach

# The hosts the tool uses, by area. A test passes when the host answers over HTTPS at all
# (any HTTP status from the real server); it fails on DNS, connection, timeout, TLS or proxy errors.
$script:ConnectivityEndpoints = @(
    @{ Area = 'Version sources'; Name = 'winget package index (WinGet source, ID lookup)'; Url = 'https://cdn.winget.microsoft.com/cache/source.msix' }
    @{ Area = 'Version sources'; Name = 'Microsoft Store (MSStore source)'; Url = 'https://storeedgefd.dsx.mp.microsoft.com/v9.0/manifestSearch' }
    @{ Area = 'Version sources'; Name = 'GitHub API (WinGetRepo, GitHub, Scoop, Evergreen)'; Url = 'https://api.github.com/rate_limit' }
    @{ Area = 'Version sources'; Name = 'GitHub raw files (winget manifests, Scoop)'; Url = 'https://raw.githubusercontent.com/microsoft/winget-pkgs/master/README.md' }
    @{ Area = 'Version sources'; Name = 'GitHub releases (downloads, Evergreen definitions)'; Url = 'https://github.com/EUCPilots/evergreen-apps/releases/latest' }
    @{ Area = 'Version sources'; Name = 'Chocolatey community feed'; Url = 'https://community.chocolatey.org/api/v2/' }
    @{ Area = 'Modules';         Name = 'PowerShell Gallery (Evergreen, Nevergreen, PSADT)'; Url = 'https://www.powershellgallery.com/api/v2/' }
    @{ Area = 'CVE';             Name = 'NVD'; Url = 'https://services.nvd.nist.gov/rest/json/cves/2.0?cveId=CVE-2021-44228' }
    @{ Area = 'CVE';             Name = 'EPSS (FIRST)'; Url = 'https://api.first.org/data/v1/epss?cve=CVE-2021-44228' }
    @{ Area = 'CVE';             Name = 'CISA KEV'; Url = 'https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json' }
    @{ Area = 'CVE';             Name = 'CVEDB (fallback)'; Url = 'https://cvedb.shodan.io/cve/CVE-2021-44228' }
    @{ Area = 'Drivers and BIOS'; Name = 'Dell driver pack catalog'; Url = 'https://downloads.dell.com/catalog/DriverPackCatalog.cab' }
    @{ Area = 'Drivers and BIOS'; Name = 'Dell downloads (packs, Command | Configure)'; Url = 'https://dl.dell.com/' }
    @{ Area = 'Drivers and BIOS'; Name = 'HP driver pack catalog'; Url = 'https://hpia.hpcloud.hp.com/downloads/driverpackcatalog/HPClientDriverPackCatalog.cab' }
    @{ Area = 'Drivers and BIOS'; Name = 'HP SoftPaqs'; Url = 'https://ftp.hp.com/pub/softpaq/' }
    @{ Area = 'Drivers and BIOS'; Name = 'Lenovo catalog'; Url = 'https://download.lenovo.com/cdrt/td/catalogv2.xml' }
)

function Test-AUPEndpoint {
    # One HTTPS request (HEAD, else GET) without retries. Returns whether the real server
    # answered, the HTTP status, the certificate issuer and whether a proxy was used.
    param([Parameter(Mandatory)][string]$Url, [int]$TimeoutSec = 20)
    $uri = [uri]$Url
    $proxy = [Net.WebRequest]::DefaultWebProxy
    $via = if ($proxy -and -not $proxy.IsBypassed($uri)) { [string]$proxy.GetProxy($uri).Authority } else { '' }
    $result = [ordered]@{ Reachable = $false; Status = ''; Detail = ''; Issuer = ''; Proxy = $via; Seconds = 0 }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    foreach ($method in 'HEAD', 'GET') {
        $request = [Net.HttpWebRequest]::Create($uri)
        $request.Method = $method
        $request.Timeout = $TimeoutSec * 1000
        $request.ReadWriteTimeout = $TimeoutSec * 1000
        $request.AllowAutoRedirect = $false
        $request.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppUpdatePipeline'
        $response = $null
        try { $response = $request.GetResponse() }
        catch [Net.WebException] {
            $response = $_.Exception.Response
            if (-not $response) {
                $status = [string]$_.Exception.Status
                $result.Status = $status
                $result.Detail = switch ($status) {
                    'NameResolutionFailure'      { "DNS cannot resolve $($uri.Host)" }
                    'ProxyNameResolutionFailure' { 'DNS cannot resolve the proxy' }
                    'ConnectFailure'             { 'No connection (firewall, or the proxy refused it)' }
                    'Timeout'                    { "No answer within $TimeoutSec s" }
                    'TrustFailure'               { 'The certificate is not trusted (TLS inspection with a certificate this computer does not trust?)' }
                    'SecureChannelFailure'       { 'TLS could not be set up (TLS version, or inspection)' }
                    default                      { $_.Exception.Message }
                }
            }
        }
        catch { $result.Status = 'Error'; $result.Detail = $_.Exception.Message }
        if ($response) {
            try {
                $code = [int]$response.StatusCode
                $result.Status = "HTTP $code"
                if ($code -eq 405 -and $method -eq 'HEAD') { continue }
                $result.Reachable = $code -ne 407
                $result.Detail = if ($code -eq 407) { 'The proxy needs authentication for this account' }
                                 elseif ($code -in 401, 403) { 'Reachable, but refused (by the server, or by a proxy block page)' }
                                 else { 'OK' }
                $certificate = $request.ServicePoint.Certificate
                if ($certificate) { $result.Issuer = (($certificate.Issuer -split ',\s*') | Where-Object { $_ -like 'CN=*' } | Select-Object -First 1) -replace '^CN=', '' }
            }
            finally { $response.Close() }
        }
        break
    }
    $result.Seconds = [Math]::Round($watch.Elapsed.TotalSeconds, 1)
    [pscustomobject]$result
}

function Test-AUPConnectivity {
    # Tests every host the tool uses, as the account running it, plus the download hosts of
    # the apps in -Catalog (when given). Also reports the winget program and SQLite.
    param($Catalog, [int]$TimeoutSec = 20)
    $endpoints = @($script:ConnectivityEndpoints | ForEach-Object { [pscustomobject]$_ })
    if ($Catalog) {
        $seen = @{}
        foreach ($app in $Catalog.Apps) {
            foreach ($url in @([string]$app.State.DownloadUrl, [string]$app.Lookup.WebUrl)) {
                if ($url -notmatch '^https?://([^/:]+)') { continue }
                $hostName = $Matches[1]
                if ($seen.ContainsKey($hostName) -or $hostName -match '(^|\.)github\.com$|githubusercontent\.com$') { continue }
                $seen[$hostName] = $true
                $endpoints += [pscustomobject]@{ Area = 'Downloads (from the catalog)'; Name = "$hostName ($($app.AppName))"; Url = "https://$hostName/" }
            }
        }
    }
    $rows = foreach ($endpoint in $endpoints) {
        $test = Test-AUPEndpoint -Url $endpoint.Url -TimeoutSec $TimeoutSec
        [pscustomobject][ordered]@{
            Area = $endpoint.Area; Name = $endpoint.Name; Host = ([uri]$endpoint.Url).Host
            Result = if ($test.Reachable) { 'OK' } else { 'FAILED' }; Status = $test.Status; Detail = $test.Detail
            Issuer = $test.Issuer; Proxy = $test.Proxy; Seconds = $test.Seconds
        }
    }
    $rows = @($rows)

    # The same issuer on hosts of different companies points to TLS inspection by a proxy
    $issuers = @($rows | Where-Object { $_.Issuer } | Group-Object Issuer | Sort-Object Count -Descending)
    $inspection = ''
    if ($issuers -and $issuers[0].Count -ge 6 -and $issuers[0].Count -ge (@($rows | Where-Object Issuer).Count * 0.6)) { $inspection = $issuers[0].Name }

    $winget = Get-AUPWinGetPath
    [pscustomobject]@{
        Rows        = $rows
        WinGet      = if ($winget) { $winget } else { 'not installed (expected on Windows Server 2022); the winget package index is used instead' }
        Sqlite      = Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\winsqlite3.dll')
        Inspection  = $inspection
        Account     = "$env:USERDOMAIN\$env:USERNAME"
    }
}

#endregion

#region Web source: a version and download link from a vendor's own site

# Some vendor sites refuse non-browser user agents for their pages
$script:WebUserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppUpdatePipeline'
# A dotted (or underscored) version with two to four parts, e.g. 4.2.1 or 4_2_1
$script:WebDefaultVersionPattern = '(\d+(?:[._]\d+){1,3})'
# Versions read from files behind a permalink, by URL and server validator, so the file is
# downloaded again only when it changes
$script:WebVersionCachePath = Join-Path $env:LOCALAPPDATA 'AppUpdatePipeline\WebVersionCache.json'
$script:WebUrlFields = @('WebUrl', 'WebVersion', 'WebVersionPattern', 'WebLinkPattern', 'WebUrlTemplate')
# Tests only: hosts allowed over plain http (the local test server). Empty in normal use, and
# not settable from settings or the catalog.
$script:WebTestHttpHosts = @()

function Test-AUPWebUrlSecure {
    # True for an https:// URL (or a test host over http)
    param([string]$Url)
    if ($Url -match '^https://[^\s/]+') { return $true }
    if ($script:WebTestHttpHosts -and $Url -match '^http://([^/:\s]+)') { return ($script:WebTestHttpHosts -contains $Matches[1]) }
    return $false
}

function Get-AUPWebMode {
    # Manual (WebVersion set), Page (WebLinkPattern or WebUrlTemplate set), Permalink (only
    # WebUrl, optionally WebVersionPattern), or '' when the row has no WebUrl
    param($Row)
    if (-not $Row.WebUrl) { return '' }
    if ($Row.WebVersion) { return 'Manual' }
    if ($Row.WebLinkPattern -or $Row.WebUrlTemplate) { return 'Page' }
    return 'Permalink'
}

function Test-AUPWebSettings {
    # Problems with a row's Web source settings, as strings (none when they are fine or unused)
    param($Row)
    $problems = New-Object System.Collections.Generic.List[string]
    $mode = Get-AUPWebMode $Row
    $any = @($script:WebUrlFields | Where-Object { $Row.PSObject.Properties[$_] -and $Row.$_ }).Count
    if (-not $mode) {
        if ($any) { $problems.Add('WebUrl is required for the Web source.') }
        return $problems.ToArray()
    }
    if (-not (Test-AUPWebUrlSecure $Row.WebUrl)) { $problems.Add("WebUrl must be an https:// URL ('$($Row.WebUrl)').") }
    foreach ($name in 'WebVersionPattern', 'WebLinkPattern') {
        if (-not $Row.$name) { continue }
        try { [void][regex]::new($Row.$name) } catch { $problems.Add("$name is not a valid regular expression: $($_.Exception.InnerException.Message)") }
    }
    if ($Row.WebUrlTemplate) {
        if (-not (Test-AUPWebUrlSecure $Row.WebUrlTemplate)) { $problems.Add('WebUrlTemplate must start with https://.') }
        if ($Row.WebUrlTemplate -notmatch '(?i)\{(version|major|minor|build|revision|versionNoDots|majorMinor)\}') { $problems.Add('WebUrlTemplate needs a placeholder such as {version}.') }
    }
    if ($mode -eq 'Page' -and -not $Row.WebVersionPattern) { $problems.Add('A page needs WebVersionPattern to find the version.') }
    if ($mode -eq 'Manual' -and -not (ConvertTo-ComparableVersion $Row.WebVersion)) { $problems.Add("WebVersion '$($Row.WebVersion)' is not a version number.") }
    return $problems.ToArray()
}

function Get-AUPPatternValue {
    # The named group (when the pattern has it), else the first group, else the whole match
    param([Parameter(Mandatory)][Text.RegularExpressions.Match]$Match, [string]$Name)
    if ($Name -and $Match.Groups[$Name].Success) { return $Match.Groups[$Name].Value }
    if ($Match.Groups.Count -gt 1 -and $Match.Groups[1].Success) { return $Match.Groups[1].Value }
    return $Match.Value
}

function ConvertTo-AUPWebVersion {
    # "v4_2_1 " becomes "4.2.1"
    param([string]$Text)
    return (([string]$Text).Trim() -replace '^(?i)v(?=\d)', '' -replace '_', '.')
}

function Find-AUPWebVersion {
    # The highest version a pattern finds in a text, or $null
    param([string]$Text, [string]$Pattern)
    $versions = foreach ($match in [regex]::Matches($Text, $Pattern, 'IgnoreCase')) {
        $version = ConvertTo-AUPWebVersion (Get-AUPPatternValue -Match $match -Name 'version')
        if (ConvertTo-ComparableVersion $version) { $version }
    }
    return @($versions | Sort-Object -Property @{ Expression = { ConvertTo-ComparableVersion $_ }; Descending = $true } | Select-Object -First 1)[0]
}

function Expand-AUPUrlTemplate {
    # Fills {version}, {major}, {minor}, {build}, {revision}, {majorMinor} and {versionNoDots}
    param([Parameter(Mandatory)][string]$Template, [Parameter(Mandatory)][string]$Version)
    $parts = @($Version -split '\.') + @('', '', '', '')
    $values = [ordered]@{
        version = $Version; major = $parts[0]; minor = $parts[1]; build = $parts[2]; revision = $parts[3]
        majorMinor = (@($parts[0], $parts[1]) | Where-Object { $_ }) -join '.'; versionNoDots = $Version -replace '\.', ''
    }
    $url = $Template
    foreach ($key in $values.Keys) { $url = [regex]::Replace($url, "(?i)\{$key\}", [string]$values[$key]) }
    return $url
}

function Find-AUPWebLink {
    # The download link a pattern finds on a page, made absolute. With several links, the first
    # one that contains the version (or the version without dots) wins, else the first link.
    param([string]$Text, [string]$Pattern, [Parameter(Mandatory)][string]$BaseUrl, [string]$Version)
    $links = @(foreach ($match in [regex]::Matches($Text, $Pattern, 'IgnoreCase')) {
        $raw = [Net.WebUtility]::HtmlDecode((Get-AUPPatternValue -Match $match -Name 'url')).Trim()
        if (-not $raw) { continue }
        try { ([uri]::new([uri]$BaseUrl, $raw)).AbsoluteUri } catch { }
    })
    if (-not $links) { return $null }
    if ($Version) {
        $withVersion = @($links | Where-Object { $_.Contains($Version) -or $_.Contains(($Version -replace '\.', '')) })
        if ($withVersion) { return $withVersion[0] }
    }
    return $links[0]
}

function Resolve-AUPPermalink {
    # Follows a link's redirects without downloading the file. Returns the final URL, the file
    # name (Content-Disposition, else the last part of the final URL), the content type and a
    # validator (ETag, Last-Modified or size). Falls back to GET when a server refuses HEAD.
    param([Parameter(Mandatory)][string]$Url)
    Invoke-AUPWithRetry -Description "resolve $Url" -ScriptBlock {
        $response = $null
        foreach ($method in 'HEAD', 'GET') {
            $request = [Net.HttpWebRequest]::Create($Url)
            $request.Method = $method
            $request.AllowAutoRedirect = $true
            $request.UserAgent = $script:WebUserAgent
            $request.Timeout = 60000
            $request.CookieContainer = New-Object Net.CookieContainer
            try { $response = $request.GetResponse(); break }
            catch {
                $status = (Get-AUPWebErrorInfo -ErrorObject $_).StatusCode
                if ($method -eq 'HEAD' -and $status -in 400, 403, 405, 501) { continue }
                throw
            }
        }
        try {
            $name = ''
            $disposition = [string]$response.Headers['Content-Disposition']
            if ($disposition -match "(?i)filename\*\s*=\s*(?:UTF-8'[^']*')?([^;]+)") { $name = [uri]::UnescapeDataString($Matches[1].Trim().Trim('"')) }
            elseif ($disposition -match '(?i)filename\s*=\s*"?([^";]+)"?') { $name = $Matches[1].Trim() }
            if (-not $name) { $name = [uri]::UnescapeDataString([IO.Path]::GetFileName($response.ResponseUri.AbsolutePath)) }
            $etag = [string]$response.Headers['ETag']
            $validator = if ($etag) { $etag } elseif ($response.Headers['Last-Modified']) { [string]$response.Headers['Last-Modified'] } elseif ($response.ContentLength -gt 0) { "size:$($response.ContentLength)" } else { '' }
            [pscustomobject]@{ FinalUrl = $response.ResponseUri.AbsoluteUri; FileName = $name; ContentType = [string]$response.ContentType; Validator = $validator }
        }
        finally { $response.Close() }
    }
}

function Read-AUPInstallerVersion {
    # The ProductVersion of an MSI, or the product (else file) version of an EXE
    param([Parameter(Mandatory)][string]$Path)
    if ($Path -match '(?i)\.msi$') {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @($Path, 0))
        try {
            $view = $database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $database, @("SELECT Value FROM Property WHERE Property = 'ProductVersion'"))
            [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
            $record = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
            $version = if ($record) { $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @(1)) } else { '' }
            [void]$view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)
            return [string]$version
        }
        finally {
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($database)
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($installer)
        }
    }
    $info = (Get-Item -LiteralPath $Path).VersionInfo
    foreach ($candidate in $info.ProductVersion, $info.FileVersion) {
        if ([string]$candidate -match '\d+(\.\d+)+') { return $Matches[0] }
    }
    return ''
}

function Get-AUPWebFileVersion {
    # The version inside the file behind a resolved permalink, read once per server validator
    param([Parameter(Mandatory)]$Resolved)
    $cache = @{}
    if (Test-Path -LiteralPath $script:WebVersionCachePath) {
        try { foreach ($entry in @([IO.File]::ReadAllText($script:WebVersionCachePath) | ConvertFrom-Json)) { if ($entry.Key) { $cache[$entry.Key] = $entry.Version } } } catch { }
    }
    $key = "$($Resolved.FinalUrl)|$($Resolved.Validator)"
    if ($Resolved.Validator -and $cache.ContainsKey($key)) { return $cache[$key] }

    $folder = Join-Path ([IO.Path]::GetTempPath()) ('AUP_web_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $name = if ($Resolved.FileName -match '\.(msi|exe)$') { $Resolved.FileName } else { 'installer.exe' }
        $file = Save-AUPWebFile -Url $Resolved.FinalUrl -Destination (Join-Path $folder $name) -UserAgent $script:WebUserAgent -TimeoutSec 600 -NoResume
        $version = Read-AUPInstallerVersion -Path $file
    }
    finally { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
    if ($version -and $Resolved.Validator) {
        $cache[$key] = $version
        $entries = @($cache.Keys | Select-Object -Last 200 | ForEach-Object { [pscustomobject]@{ Key = $_; Version = $cache[$_] } })
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:WebVersionCachePath) | Out-Null
        [IO.File]::WriteAllText($script:WebVersionCachePath, (ConvertTo-Json -InputObject $entries -Depth 3))
    }
    return $version
}

function Get-LatestFromWeb {
    # The "Web" source, set per app:
    #   Manual     WebVersion and WebUrl (the download URL), kept up to date by hand
    #   Page       WebUrl is a page. WebVersionPattern finds the version (the highest match;
    #              group 'version', else the first group). WebLinkPattern finds the download
    #              link (group 'url', else the first group; relative links are fine), or
    #              WebUrlTemplate builds it from the version ({version}, {major}, {minor},
    #              {build}, {revision}, {majorMinor}, {versionNoDots}).
    #   Permalink  WebUrl is a stable link that redirects to the current file. The version comes
    #              from the final file name, else the final address's path (WebVersionPattern if
    #              set, else a dotted number), else from the file itself.
    # Only https:// is accepted, also after redirects. A pattern that no longer matches throws,
    # so the app shows SourceBroken with the reason.
    param($Row)

    $problems = @(Test-AUPWebSettings $Row)
    if ($problems) { throw ($problems -join ' ') }
    $mode = Get-AUPWebMode $Row
    $url = [string]$Row.WebUrl

    switch ($mode) {
        'Manual' {
            return [pscustomobject]@{ Version = ConvertTo-AUPWebVersion $Row.WebVersion; DownloadUrl = $url }
        }
        'Page' {
            $response = Invoke-AUPWebRequest -Uri $url -UserAgent $script:WebUserAgent -TimeoutSec 60
            $content = if ($response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($response.Content) } else { [string]$response.Content }
            $version = Find-AUPWebVersion -Text $content -Pattern $Row.WebVersionPattern
            if (-not $version) { throw "WebVersionPattern found no version on $url (the page may have changed)." }
            $link = if ($Row.WebUrlTemplate) { Expand-AUPUrlTemplate -Template $Row.WebUrlTemplate -Version $version }
                    else { Find-AUPWebLink -Text $content -Pattern $Row.WebLinkPattern -BaseUrl $url -Version $version }
            if (-not $link) { throw "WebLinkPattern found no download link on $url (the page may have changed)." }
            if (-not (Test-AUPWebUrlSecure $link)) { throw "The download link is not https: $link" }
            return [pscustomobject]@{ Version = $version; DownloadUrl = $link }
        }
        'Permalink' {
            $resolved = Resolve-AUPPermalink -Url $url
            if (-not (Test-AUPWebUrlSecure $resolved.FinalUrl)) { throw "$url redirects to a non-https address: $($resolved.FinalUrl)" }
            if ($resolved.ContentType -match '(?i)text/html') { throw "$url returns a web page, not a file. For a download page, set WebVersionPattern with WebLinkPattern or WebUrlTemplate." }
            $pattern = if ($Row.WebVersionPattern) { $Row.WebVersionPattern } else { $script:WebDefaultVersionPattern }
            $version = Find-AUPWebVersion -Text $resolved.FileName -Pattern $pattern
            # Some vendors put the version in the folder, e.g. .../prod/6.4.6.53970/x64/Installer.msi
            if (-not $version) { $version = Find-AUPWebVersion -Text ([uri]::UnescapeDataString(([uri]$resolved.FinalUrl).AbsolutePath)) -Pattern $pattern }
            if (-not $version -and $Row.WebVersionPattern) { throw "WebVersionPattern found no version in the file name '$($resolved.FileName)' or the address $($resolved.FinalUrl)." }
            if (-not $version) {
                Write-AUPLog "  No version in the file name '$($resolved.FileName)'; reading it from the file"
                $version = Get-AUPWebFileVersion -Resolved $resolved
                if (-not $version) { throw "No version in the file name '$($resolved.FileName)' or in the file's version information. Set WebVersionPattern, or use a page." }
            }
            return [pscustomobject]@{ Version = $version; DownloadUrl = $resolved.FinalUrl }
        }
    }
}

#endregion
function Get-SkipReason {
    # Rows that are mapped by hand are never skipped
    param($Row)

    if ($Row.Source -or $Row.SourceId -or ($Row.PSObject.Properties['WebUrl'] -and $Row.WebUrl)) { return $null }
    if ([string]::IsNullOrWhiteSpace($Row.Publisher)) { return 'Skipped: no publisher' }
    if ($Row.Publisher -like '*lear*') { return "Skipped: publisher '$($Row.Publisher)'" }
    return $null
}

function Search-WinGetByName {
    # Cached wrapper around Invoke-WinGetSearch
    param([string]$Name)

    if ($script:WinGetSearchCache.ContainsKey($Name)) { return $script:WinGetSearchCache[$Name] }
    $results = if (Get-AUPWinGetPath) { @(Invoke-WinGetSearch -Name $Name) } else { @(Search-AUPWinGetIndex -Name $Name) }
    $script:WinGetSearchCache[$Name] = $results
    return $results
}

function ConvertFrom-WinGetSearchOutput {
    # Returns Name/Id pairs from "winget search --name" output. The output is a fixed-width
    # table, so columns are cut at the positions of the header words above the dashed line.
    param([string[]]$Lines)

    $output = @($Lines)
    $dashIndex = -1
    for ($i = 1; $i -lt $output.Count; $i++) {
        if ($output[$i] -match '^-{10,}\s*$') { $dashIndex = $i; break }
    }
    if ($dashIndex -lt 1) { return @() }

    $columns = [regex]::Matches($output[$dashIndex - 1], '\S+')
    if ($columns.Count -lt 3) { return @() }
    $idStart = $columns[1].Index
    $versionStart = $columns[2].Index

    foreach ($line in $output[($dashIndex + 1)..($output.Count - 1)]) {
        if ($line.Length -le $versionStart) { continue }
        $id = $line.Substring($idStart, $versionStart - $idStart).Trim()
        # Skip truncated ids and rows misaligned by wide characters in the name
        if ($id -notmatch '^[^\s.]+(\.[^\s.]+)+$' -or $id.Contains([char]0x2026)) { continue }
        [pscustomobject]@{ Name = $line.Substring(0, $idStart).Trim(); Id = $id }
    }
}

function Invoke-WinGetSearch {
    param([string]$Name)

    $output = @(& (Get-AUPWinGetPath) search --name $Name --source winget --accept-source-agreements --disable-interactivity 2>&1 |
        ForEach-Object { [string]$_ })
    # "No package found" has its own exit code; anything else (a blocked or failing source,
    # a proxy, a broken install) is an error, not "no match"
    if ($LASTEXITCODE -eq $script:WinGetNoResultsExitCode) { return @() }
    if ($LASTEXITCODE -ne 0) {
        $last = @($output | Where-Object { $_.Trim() -and $_ -notmatch '^[\s\-\\|/]+$' } | Select-Object -Last 1)
        throw "winget search failed (exit 0x$('{0:X8}' -f $LASTEXITCODE)): $last"
    }

    ConvertFrom-WinGetSearchOutput -Lines $output
}

function Find-WinGetId {
    # Picks the best WinGet package for a row. Returns $null when nothing is confident enough.
    param($Row)

    $query = Get-SearchName $Row.AppName
    if ($query.Length -lt 3) { return $null }

    $candidates = @(Search-WinGetByName -Name $query)
    if ($candidates.Count -eq 0) {
        # Second try without a trailing number, e.g. "FormingSuite 2018" becomes "FormingSuite"
        $shorter = ($query -replace '\s+\d+$', '').Trim()
        if ($shorter -ne $query -and $shorter.Length -ge 3) {
            $query = $shorter
            $candidates = @(Search-WinGetByName -Name $query)
        }
    }
    if ($candidates.Count -eq 0) { return $null }

    $queryKey = ConvertTo-MatchKey $query
    $publisherKey = Get-PublisherKey $Row.Publisher

    # Numbers in the original name (".NET 8.0.24" gives 8, 0, 24) and its architecture, used to
    # reject ids pinned to another major version or architecture, e.g. DesktopRuntime.9 or VCRedist.2013.x86
    $nameNumbers = @([regex]::Matches($Row.AppName, '\d+') | ForEach-Object { $_.Value.TrimStart('0') })
    $nameArch = if ($Row.AppName -match '(?i)\b(x86|32[- ]?bit)\b') { 'x86' }
                elseif ($Row.AppName -match '(?i)\b(x64|amd64|64[- ]?bit)\b') { 'x64' }
                elseif ($Row.AppName -match '(?i)\barm64\b') { 'arm64' }
                else { '' }

    $scored = foreach ($candidate in $candidates) {
        # Locale variants: "Mozilla Firefox (en-US)" is the plain name, "Mozilla Firefox (id)"
        # (Mozilla.Firefox.id) another language edition, unless the AppName names that language
        $candidateName = $candidate.Name
        $localeConflict = $false
        # Case-sensitive: a lower-case language tag, not e.g. (ARM) or (MSIX)
        if ($candidateName -cmatch '^(.*\S)\s*\(([a-z]{2,3}(?:-[A-Za-z]{2,4})?)\)$') {
            $baseName = $Matches[1]; $tag = $Matches[2]
            if ($tag -match '^(?i)en(-us)?$') { $candidateName = $baseName }
            elseif ($Row.AppName -notmatch "(?i)\b$([regex]::Escape($tag))\b") { $localeConflict = $true }
        }
        $nameKey = ConvertTo-MatchKey $candidateName
        $idSegments = @($candidate.Id -split '\.')
        $idPublisherKey = ConvertTo-MatchKey $idSegments[0]

        $conflict = $false
        foreach ($segment in $idSegments[1..($idSegments.Count - 1)]) {
            if ($segment -match '^\d+$' -and $segment.TrimStart('0') -notin $nameNumbers) { $conflict = $true }
            # Years inside a segment, e.g. AccessDatabaseEngine2016
            foreach ($year in [regex]::Matches($segment, '(19|20)\d\d')) {
                if ($year.Value -notin $nameNumbers) { $conflict = $true }
            }
            # 32-bit/64-bit in an id mean x86/x64 (Adobe.Acrobat.Reader.32-bit)
            $segmentArch = switch -Regex ($segment) { '^(?i)(x86|32-?bit)$' { 'x86' } '^(?i)(x64|64-?bit)$' { 'x64' } '^(?i)arm64$' { 'arm64' } default { '' } }
            if ($segmentArch -and $nameArch -and $segmentArch -ne $nameArch) { $conflict = $true }
            if ($segment -match '^(?i)(beta|preview|nightly|weekly|dev|canary|insiders?|alpha|rc)$' -and
                $Row.AppName -notmatch "(?i)\b$segment\b") { $conflict = $true }
        }

        $nameMatch = if ($nameKey -eq $queryKey) { 'exact' } elseif ($nameKey.StartsWith($queryKey)) { 'prefix' } else { '' }
        $publisherMatch = $publisherKey.Length -ge 3 -and $idPublisherKey -and
            ($idPublisherKey.Contains($publisherKey) -or $publisherKey.Contains($idPublisherKey))

        # Exact name wins; a prefix name only counts when the publisher also matches
        $score = 0
        if ($nameMatch -eq 'exact')  { $score += 6 }
        if ($nameMatch -eq 'prefix') { $score += 2 }
        if ($publisherMatch)         { $score += 3 }
        if ($conflict -or $localeConflict) { $score -= 6 }

        [pscustomobject]@{
            Id = $candidate.Id; Name = $candidate.Name; Score = $score
            NameMatch = $nameMatch; PublisherMatch = $publisherMatch
        }
    }

    $best = $scored |
        Where-Object { $_.Score -ge 5 } |
        Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = { $_.Name.Length } }, @{ Expression = { $_.Id.Length } } |
        Select-Object -First 1
    if (-not $best) { return $null }

    $detail = "$($best.NameMatch) name '$($best.Name)'"
    if ($best.PublisherMatch) { $detail += ', publisher match' }
    $via = if (Get-AUPWinGetPath) { 'winget search' } else { 'winget index search' }
    [pscustomobject]@{ Id = $best.Id; Detail = "$via '$query': $detail" }
}

function Find-EvergreenName {
    # Matches a row against the Evergreen catalog from Find-EvergreenApp, comparing the cleaned
    # AppName with each entry's Name (e.g. GoogleChrome) and Application (e.g. Google Chrome Enterprise).
    # Returns $null when nothing is confident enough.
    param($Row, $Catalog)

    $query = Get-SearchName $Row.AppName
    $queryKey = ConvertTo-MatchKey $query
    if ($queryKey.Length -lt 3) { return $null }

    $publisherKey = Get-PublisherKey $Row.Publisher
    # "VLC Media Player" from VideoLAN also matches "VideoLAN VLC Media Player"
    $withPublisher = if ($publisherKey -and -not $queryKey.StartsWith($publisherKey)) { $publisherKey + $queryKey } else { '' }
    $nameNumbers = @([regex]::Matches($Row.AppName, '\d+') | ForEach-Object { $_.Value.TrimStart('0') })

    $scored = foreach ($entry in $Catalog) {
        $nameKey = ConvertTo-MatchKey $entry.Name
        $appKey = ConvertTo-MatchKey $entry.Application

        $match = if ($queryKey -in $nameKey, $appKey -or ($withPublisher -and $withPublisher -in $nameKey, $appKey)) { 'exact' }
                 elseif ($appKey.StartsWith($queryKey) -or $nameKey.StartsWith($queryKey) -or
                         ($withPublisher -and ($appKey.StartsWith($withPublisher) -or $nameKey.StartsWith($withPublisher)))) { 'prefix' }
                 else { '' }
        if (-not $match) { continue }

        # The publisher only counts as evidence when it is not just the start of the app name:
        # for "Git" by "The Git Development Community" every "Git..." entry would match (GitHub CLI)
        $publisherMatch = $publisherKey.Length -ge 3 -and -not $queryKey.StartsWith($publisherKey) -and
            ($appKey.StartsWith($publisherKey) -or $nameKey.StartsWith($publisherKey))

        # Numbers in the Evergreen name that the AppName lacks point to another edition, e.g. 1Password7
        $conflict = @([regex]::Matches($entry.Name, '\d+') | Where-Object { $_.Value.TrimStart('0') -notin $nameNumbers }).Count -gt 0

        $score = 0
        if ($match -eq 'exact')  { $score += 6 }
        if ($match -eq 'prefix') { $score += 2 }
        if ($publisherMatch)     { $score += 3 }
        if ($conflict)           { $score -= 6 }

        [pscustomobject]@{ Name = $entry.Name; Application = $entry.Application; Score = $score; Match = $match; PublisherMatch = $publisherMatch }
    }

    $best = $scored |
        Where-Object { $_.Score -ge 5 } |
        Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = { $_.Application.Length } } |
        Select-Object -First 1
    if (-not $best) { return $null }

    $detail = "$($best.Match) name '$($best.Application)'"
    if ($best.PublisherMatch) { $detail += ', publisher match' }
    [pscustomobject]@{ Name = $best.Name; Detail = "Find-EvergreenApp '$query': $detail" }
}

function Find-ChocolateyId {
    # Searches the Chocolatey feed by name and picks the best package for a row, scored like
    # Find-WinGetId. Returns $null when nothing is confident enough.
    param($Row)

    $query = Get-SearchName $Row.AppName
    $queryKey = ConvertTo-MatchKey $query
    if ($queryKey.Length -lt 3) { return $null }

    $search = {
        param($Text)
        $escaped = [uri]::EscapeDataString($Text.Replace("'", "''"))
        @(Invoke-ChocolateyFeed -Query "Search()?searchTerm='$escaped'&targetFramework=''&includePrerelease=false&`$filter=IsLatestVersion&`$top=20")
    }

    $candidates = @(& $search $query)
    if ($candidates.Count -eq 0) {
        # Second try without a trailing number, e.g. "Citrix Workspace LTSR 2402" becomes "Citrix Workspace LTSR"
        $shorter = ($query -replace '\s+\d+$', '').Trim()
        if ($shorter -ne $query -and $shorter.Length -ge 3) {
            $query = $shorter
            $queryKey = ConvertTo-MatchKey $query
            $candidates = @(& $search $query)
        }
    }
    if ($candidates.Count -eq 0) { return $null }

    $publisherKey = Get-PublisherKey $Row.Publisher
    $nameNumbers = @([regex]::Matches($Row.AppName, '\d+') | ForEach-Object { $_.Value.TrimStart('0') })

    $scored = foreach ($candidate in $candidates) {
        $titleKey = ConvertTo-MatchKey $candidate.Title
        $idKey = ConvertTo-MatchKey $candidate.Id

        # Prefix matches use the title only. Ids are often short and generic, so "Office" would
        # otherwise match office-online-chrome.
        $match = if ($queryKey -in $titleKey, $idKey) { 'exact' }
                 elseif ($titleKey.StartsWith($queryKey)) { 'prefix' }
                 else { '' }
        if (-not $match) { continue }

        $publisherMatch = $publisherKey.Length -ge 3 -and (
            (ConvertTo-MatchKey $candidate.Authors).Contains($publisherKey) -or $titleKey.StartsWith($publisherKey))

        # Numbers or suffixes in the package id that the AppName lacks point to another edition,
        # e.g. python2, firefox-nightly, or a .portable / .install variant of the same package
        $conflict = @([regex]::Matches($candidate.Id, '\d+') | Where-Object { $_.Value.TrimStart('0') -notin $nameNumbers }).Count -gt 0
        if ($candidate.Id -match '(?i)[.-](beta|dev|nightly|preview|insiders?|canary|alpha|portable|commandline)$' -and
            $Row.AppName -notmatch "(?i)\b$($Matches[1])\b") { $conflict = $true }
        # A version that starts with a year is a release date (made2010 is 2024.4.13) or another
        # yearly edition (DWG TrueView 2027 for 2025), unless the AppName has that year
        $versionMajor = ((Remove-PackageFixDate $candidate.Version) -split '\.')[0]
        if ($versionMajor -match '^(19|20)\d\d$' -and $versionMajor -notin $nameNumbers) { $conflict = $true }

        $score = 0
        if ($match -eq 'exact')  { $score += 6 }
        if ($match -eq 'prefix') { $score += 2 }
        if ($publisherMatch)     { $score += 3 }
        if ($conflict)           { $score -= 6 }

        [pscustomobject]@{ Id = $candidate.Id; Title = $candidate.Title; Score = $score; Match = $match; PublisherMatch = $publisherMatch }
    }

    $best = $scored |
        Where-Object { $_.Score -ge 5 } |
        Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = { $_.Id.Length } } |
        Select-Object -First 1
    if (-not $best) { return $null }

    $detail = "$($best.Match) name '$($best.Title)'"
    if ($best.PublisherMatch) { $detail += ', publisher match' }
    [pscustomobject]@{ Id = $best.Id; Detail = "Chocolatey search '$query': $detail" }
}

function Initialize-LookupColumns {
    # Every row gets the lookup columns so the mapped CSV has consistent columns
    param($Rows)

    foreach ($row in $Rows) {
        foreach ($column in 'WinGetId', 'IdMatch', 'EvergreenName', 'EvergreenMatch', 'ChocolateyId', 'ChocolateyMatch') {
            if (-not $row.PSObject.Properties[$column]) {
                $row | Add-Member -NotePropertyName $column -NotePropertyValue ''
            }
        }
    }
}

function Invoke-IdLookup {
    # Fills WinGetId, EvergreenName and ChocolateyId (and their *Match columns) on rows that have
    # no SourceId. Rows are updated in place. Call Initialize-LookupColumns first.
    param($Rows, [string[]]$UsedSources, [string[]]$Sources)

    $lookupRows = @($Rows | Where-Object {
        $_.AppName -and -not $_.SourceId -and -not $_.WinGetId -and
        (-not $_.Source -or $_.Source -in @('WinGet', 'WinGetRepo')) -and
        -not (Get-SkipReason $_)
    })
    $useIndex = -not (Get-AUPWinGetPath)
    $indexError = ''
    if ($useIndex -and $lookupRows) {
        Write-AUPLog 'winget is not installed for this account (it is not available on Windows Server 2022); using the winget package index instead'
        try { [void](Get-AUPWinGetIndex) } catch { $indexError = $_.Exception.Message; Write-AUPLog "The winget package index could not be loaded: $indexError" 'WARN' }
    }
    if ($indexError) {
        # Recorded on each app, so the catalog and the details pane show why no WinGet id was found
        foreach ($row in $lookupRows) { $row.IdMatch = "Lookup failed: no winget program, and the winget package index could not be loaded ($indexError)" }
    }
    else {
        Write-AUPLog "Looking up WinGet IDs for $($lookupRows.Count) application(s)"

        $found = 0
        foreach ($row in $lookupRows) {
            $match = $null
            $failure = ''
            try {
                $match = Find-WinGetId -Row $row
            }
            catch {
                $failure = $_.Exception.Message
                Write-AUPLog "ID lookup failed for $($row.AppName): $failure" 'WARN'
            }

            if ($match) {
                $row.WinGetId = $match.Id
                $row.IdMatch = $match.Detail
                $found++
                Write-AUPLog "  $($row.AppName) -> $($match.Id)"
            }
            elseif ($failure) {
                $row.IdMatch = "Lookup failed: $failure"
            }
            else {
                $row.IdMatch = 'No confident WinGet match'
            }
        }

        Write-AUPLog "Matched $found of $($lookupRows.Count) to a WinGet id"
    }

    # Evergreen names, matched against the catalog Find-EvergreenApp returns in one call
    if ('Evergreen' -in $UsedSources -and (Get-Command Find-EvergreenApp -ErrorAction SilentlyContinue)) {
        $lookupRows = @($Rows | Where-Object {
            $_.AppName -and -not $_.EvergreenName -and
            (-not $_.Source -or ($_.Source -eq 'Evergreen' -and -not $_.SourceId)) -and
            -not (Get-SkipReason $_)
        })
        Write-AUPLog "Looking up Evergreen names for $($lookupRows.Count) application(s)"

        try {
            $catalog = @(Find-EvergreenApp -WarningAction SilentlyContinue -InformationAction SilentlyContinue -ErrorAction Stop)
        }
        catch {
            Write-AUPLog "Find-EvergreenApp failed, skipping Evergreen name lookup: $($_.Exception.Message)" 'WARN'
            $catalog = @()
        }

        $found = 0
        if ($catalog.Count) {
            foreach ($row in $lookupRows) {
                $match = Find-EvergreenName -Row $row -Catalog $catalog
                if ($match) {
                    $row.EvergreenName = $match.Name
                    $row.EvergreenMatch = $match.Detail
                    $found++
                    Write-AUPLog "  $($row.AppName) -> $($match.Name)"
                }
                else {
                    $row.EvergreenMatch = 'No confident Evergreen match'
                }
            }
            Write-AUPLog "Matched $found of $($lookupRows.Count) to an Evergreen name"
        }
    }

    # Chocolatey ids, only when Chocolatey is requested and only for rows the other lookups
    # could not match, to keep requests to the community feed down
    # Requested by name, or automatic (no -Sources): then only for rows nothing else matched
    $chocolateyRequested = -not $Sources -or 'Chocolatey' -in $Sources -or @($Rows | Where-Object { $_.Source -eq 'Chocolatey' }).Count
    if ($chocolateyRequested) {
        $lookupRows = @($Rows | Where-Object {
            $_.AppName -and -not $_.SourceId -and -not $_.ChocolateyId -and
            -not $_.WinGetId -and -not $_.EvergreenName -and
            (-not $_.Source -or $_.Source -eq 'Chocolatey') -and
            -not (Get-SkipReason $_)
        })
        Write-AUPLog "Looking up Chocolatey ids for $($lookupRows.Count) application(s)"

        # Rows that clean up to the same name and publisher share one search
        $cache = @{}
        $found = 0
        foreach ($row in $lookupRows) {
            $key = (Get-SearchName $row.AppName) + '|' + (Get-PublisherKey $row.Publisher)
            if (-not $cache.ContainsKey($key)) {
                try {
                    $cache[$key] = Find-ChocolateyId -Row $row
                }
                catch {
                    Write-AUPLog "Chocolatey lookup failed for $($row.AppName): $($_.Exception.Message)" 'WARN'
                    $cache[$key] = $null
                }
            }

            $match = $cache[$key]
            if ($match) {
                $row.ChocolateyId = $match.Id
                $row.ChocolateyMatch = $match.Detail
                $found++
                Write-AUPLog "  $($row.AppName) -> $($match.Id)"
            }
            else {
                $row.ChocolateyMatch = 'No confident Chocolatey match'
            }
        }
        Write-AUPLog "Matched $found of $($lookupRows.Count) to a Chocolatey id"
    }
}

#endregion

#region Source resolution

function Get-IdBasedSources {
    # Chooses sources for a SourceId when Source is not set
    param([string]$Id)

    if ($Id -match '^[^/\s]+/[^/\s]+$') { return @('GitHub') }
    if ($Id -match '\.')                { return @('WinGet', 'WinGetRepo') }
    return @('Chocolatey')
}

function Get-UsedSources {
    # Works out which sources a run can reach, so only their prerequisites are prepared.
    # Rows with a Source value use it; other rows use -Sources, or the automatic choice, which
    # starts with Evergreen and Nevergreen and adds sources based on SourceId or WinGetId.
    param($Rows, [string[]]$Sources, [bool]$NoIdLookup)

    $used = @()
    foreach ($row in $Rows) {
        if (-not $row.AppName -or (Get-SkipReason $row)) { continue }
        if ($row.Source) { $used += $row.Source; continue }
        if ($Sources) { $used += $Sources; continue }
        $used += 'Evergreen', 'Nevergreen'
        if ($row.SourceId) { $used += Get-IdBasedSources -Id $row.SourceId }
        elseif ($row.WinGetId -or -not $NoIdLookup) { $used += 'WinGet', 'WinGetRepo' }
        if ($row.ChocolateyId) { $used += 'Chocolatey' }
        if ($row.PSObject.Properties['WebUrl'] -and $row.WebUrl) { $used += 'Web' }
    }
    return @($used | Select-Object -Unique)
}

function Invoke-SourceLookup {
    param([string]$Source, $Row, [string]$Arch)

    # The automatic lookup fills WinGetId, used when SourceId is blank
    $winGetId = if ($Row.SourceId) { $Row.SourceId } else { $Row.WinGetId }

    switch ($Source) {
        'Evergreen'  { Get-LatestFromEvergreen -Row $Row -Arch $Arch }
        'Nevergreen' { Get-LatestFromNevergreen -Row $Row -Arch $Arch }
        'WinGet'     { Get-LatestFromWinGet -Id $winGetId -Source 'winget' }
        'MSStore'    { Get-LatestFromWinGet -Id $Row.SourceId -Source 'msstore' }
        'WinGetRepo' { Get-LatestFromWinGetRepo -Id $winGetId }
        'Chocolatey' { Get-LatestFromChocolatey -Id $(if ($Row.SourceId) { $Row.SourceId } else { $Row.ChocolateyId }) }
        'GitHub'     { Get-LatestFromGitHub -Id $Row.SourceId }
        'Scoop'      { Get-LatestFromScoop -Id $Row.SourceId }
        'Web'        { Get-LatestFromWeb -Row $Row }
        default      { throw "Unknown source '$Source'. Use Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub, Scoop or Web." }
    }
}

function Get-SourceOrder {
    # Precedence: the row's Source column, then -Sources on the command line, then automatic
    # choice. A row with a WebUrl gets the Web source last in the automatic order.
    param($Row, [string[]]$CommandLineSources)

    if ($Row.Source) {
        return @($Row.Source)
    }
    if ($CommandLineSources) {
        return @($CommandLineSources)
    }
    $web = if ($Row.PSObject.Properties['WebUrl'] -and $Row.WebUrl) { @('Web') } else { @() }
    return @(Get-AutomaticSourceOrder -Row $Row) + $web
}

function Get-AutomaticSourceOrder {
    param($Row)
    if ($Row.SourceId) {
        return @('Evergreen', 'Nevergreen') + @(Get-IdBasedSources -Id $Row.SourceId)
    }
    if ($Row.WinGetId -or $Row.ChocolateyId) {
        return @('Evergreen', 'Nevergreen') +
            $(if ($Row.WinGetId) { @('WinGet', 'WinGetRepo') } else { @() }) +
            $(if ($Row.ChocolateyId) { @('Chocolatey') } else { @() })
    }
    return @('Evergreen', 'Nevergreen')
}

function Resolve-LatestVersion {
    param($Row, [string]$Arch, [string]$Mode, [string[]]$CommandLineSources)

    $order = Get-SourceOrder -Row $Row -CommandLineSources $CommandLineSources

    $hits = @()
    $errors = @()

    foreach ($src in $order) {
        try {
            $hit = Invoke-SourceLookup -Source $src -Row $Row -Arch $Arch
            if ($hit -and $hit.Version) {
                $hits += [pscustomobject]@{ Source = $src; Version = $hit.Version; DownloadUrl = $hit.DownloadUrl }
                if ($Mode -eq 'FirstMatch') { break }
            }
        }
        catch {
            $errors += "${src}: $($_.Exception.Message)"
        }
    }

    if ($hits.Count -eq 0) {
        return [pscustomobject]@{
            Source = $null; Version = $null; DownloadUrl = $null
            Candidates = ''; Error = ($errors -join '; ')
        }
    }

    $best = $hits |
        Sort-Object -Property @{ Expression = { ConvertTo-ComparableVersion $_.Version }; Descending = $true } |
        Select-Object -First 1

    [pscustomobject]@{
        Source      = $best.Source
        Version     = $best.Version
        DownloadUrl = $best.DownloadUrl
        Candidates  = (($hits | ForEach-Object { "$($_.Source)=$($_.Version)" }) -join '; ')
        Error       = ($errors -join '; ')
    }
}

#endregion

#region Per-row check and report

function Invoke-AppVersionCheck {
    # Checks one input row and returns the result row written to UpdateStatus_<timestamp>.csv.
    # Returns nothing for rows without an AppName.
    param($Row, [string]$DefaultArchitecture = 'x64', [string]$SearchMode = 'FirstMatch', [string[]]$Sources)

    if (-not $Row.AppName) { return }

    $skipReason = Get-SkipReason $Row
    if ($skipReason) {
        return [pscustomobject]@{
            Application      = $Row.AppName
            Publisher        = $Row.Publisher
            InstalledVersion = $Row.InstalledVersion
            LatestVersion    = $null
            Status           = 'Skipped'
            Source           = $null
            Candidates       = ''
            SourceId         = $Row.SourceId
            WinGetId         = ''
            IdMatch          = ''
            EvergreenName    = ''
            EvergreenMatch   = ''
            ChocolateyId     = ''
            ChocolateyMatch  = ''
            DownloadUrl      = $null
            Error            = $skipReason
            CheckedUtc       = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
    }

    Write-AUPLog "Checking $($Row.AppName)"
    $latest = Resolve-LatestVersion -Row $Row -Arch $DefaultArchitecture -Mode $SearchMode -CommandLineSources $Sources

    $status = if (-not $latest.Version -and $latest.Error -match '(^|; )Web: ') {
        # The app's own Web settings failed: a page or link that changed needs attention
        'SourceBroken'
    }
    elseif (-not $latest.Version) {
        'NoSourceFound'
    }
    else {
        Compare-AppVersion -Installed $Row.InstalledVersion -Latest $latest.Version
    }

    [pscustomobject]@{
        Application      = $Row.AppName
        Publisher        = $Row.Publisher
        InstalledVersion = $Row.InstalledVersion
        LatestVersion    = $latest.Version
        Status           = $status
        Source           = $latest.Source
        Candidates       = $latest.Candidates
        SourceId         = $Row.SourceId
        WinGetId         = $Row.WinGetId
        IdMatch          = $Row.IdMatch
        EvergreenName    = $Row.EvergreenName
        EvergreenMatch   = $Row.EvergreenMatch
        ChocolateyId     = $Row.ChocolateyId
        ChocolateyMatch  = $Row.ChocolateyMatch
        DownloadUrl      = $latest.DownloadUrl
        Error            = $latest.Error
        CheckedUtc       = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
}

function Export-UpdateReport {
    # Writes UpdateStatus, UpdatesRequired and UpdateReport files and returns their paths
    # together with the update, review and skipped counts.
    param($Results, [string]$OutputDirectory, [string]$Stamp, [string]$SearchMode)

    $Results = @($Results)
    $updates = @($Results | Where-Object { $_.Status -eq 'UpdateAvailable' })
    $review  = @($Results | Where-Object { $_.Status -in @('NoSourceFound', 'SourceBroken', 'Unknown') })
    $skipped = @($Results | Where-Object { $_.Status -eq 'Skipped' })

    $fullCsv    = Join-Path $OutputDirectory "UpdateStatus_$Stamp.csv"
    $updatesCsv = Join-Path $OutputDirectory "UpdatesRequired_$Stamp.csv"
    $htmlPath   = Join-Path $OutputDirectory "UpdateReport_$Stamp.html"

    $Results | Export-Csv -Path $fullCsv -NoTypeInformation
    $updates | Export-Csv -Path $updatesCsv -NoTypeInformation

    $summary = ($Results | Group-Object Status | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ' | '
    $preContent = @(
        "<h2>Applications requiring update: $($updates.Count) of $($Results.Count)</h2>",
        "<p>Generated $(Get-Date -Format 'yyyy-MM-dd HH:mm') using $SearchMode mode</p>",
        "<p>Status counts: $summary</p>",
        '<h3>Updates available</h3>'
    )

    $updateTable = $updates | Select-Object Application, Publisher, InstalledVersion, LatestVersion, Source, WinGetId, DownloadUrl
    $reviewTable = $review  | Select-Object Application, Publisher, InstalledVersion, Status, WinGetId, EvergreenName, Error

    $htmlBody = @()
    $htmlBody += $updateTable | ConvertTo-Html -Fragment
    $htmlBody += '<h3>Needs review (no source found or installed version unknown)</h3>'
    $htmlBody += $reviewTable | ConvertTo-Html -Fragment

    ConvertTo-Html -Title 'Third-party application update report' -PreContent $preContent -Body $htmlBody |
        Set-Content -Path $htmlPath -Encoding UTF8

    [pscustomobject]@{
        StatusCsv    = $fullCsv
        UpdatesCsv   = $updatesCsv
        HtmlReport   = $htmlPath
        UpdateCount  = $updates.Count
        ReviewCount  = $review.Count
        SkippedCount = $skipped.Count
    }
}

#endregion
