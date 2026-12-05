<#
    AUP.Sources - latest-version lookups for AppUpdatePipeline.

    Sources: Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub, Scoop.
    Also holds the automatic WinGet id, Evergreen name and Chocolatey id lookups, and the
    per-row check and report functions used by Get-AppVersions1.ps1.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

$script:SourceNames = @('Evergreen', 'Nevergreen', 'WinGet', 'MSStore', 'WinGetRepo', 'Chocolatey', 'GitHub', 'Scoop')

# Scoop buckets used by the Scoop source. Branch is master for all three.
$script:ScoopBuckets = @{
    'main'     = 'ScoopInstaller/Main'
    'extras'   = 'ScoopInstaller/Extras'
    'versions' = 'ScoopInstaller/Versions'
}

# winget search results by search name, shared by rows that clean up to the same name
$script:WinGetSearchCache = @{}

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
        try {
            Write-AUPLog 'Updating Evergreen app definitions (Update-Evergreen)'
            Update-Evergreen -ErrorAction Stop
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
        -not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-AUPLog 'winget not found. WinGet/MSStore lookups and the automatic ID lookup need App Installer from the Microsoft Store.' 'WARN'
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
    $candidates = @(Get-EvergreenApp -Name $name -ErrorAction Stop)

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

    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'winget not found. Install App Installer from the Microsoft Store.'
    }
    if (-not $Id) { throw "WinGet ($Source) lookup needs SourceId." }

    $output = & winget show --id $Id --exact --source $Source --accept-source-agreements --disable-interactivity 2>&1
    if ($LASTEXITCODE -ne 0) { return $null }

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

function Get-SkipReason {
    # Rows that are mapped by hand are never skipped
    param($Row)

    if ($Row.Source -or $Row.SourceId) { return $null }
    if ([string]::IsNullOrWhiteSpace($Row.Publisher)) { return 'Skipped: no publisher' }
    if ($Row.Publisher -like '*lear*') { return "Skipped: publisher '$($Row.Publisher)'" }
    return $null
}

function Search-WinGetByName {
    # Cached wrapper around Invoke-WinGetSearch
    param([string]$Name)

    if ($script:WinGetSearchCache.ContainsKey($Name)) { return $script:WinGetSearchCache[$Name] }
    $script:WinGetSearchCache[$Name] = @(Invoke-WinGetSearch -Name $Name)
    return $script:WinGetSearchCache[$Name]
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

    $output = @(& winget search --name $Name --source winget --accept-source-agreements --disable-interactivity 2>&1 |
        ForEach-Object { [string]$_ })
    if ($LASTEXITCODE -ne 0) { return @() }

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
            if ($segment -match '^(?i)(x86|x64|arm64)$' -and $nameArch -and $segment -ne $nameArch) { $conflict = $true }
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
    [pscustomobject]@{ Id = $best.Id; Detail = "winget search '$query': $detail" }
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

    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-AUPLog 'winget not found, skipping automatic ID lookup' 'WARN'
    }
    else {
        $lookupRows = @($Rows | Where-Object {
            $_.AppName -and -not $_.SourceId -and -not $_.WinGetId -and
            (-not $_.Source -or $_.Source -in @('WinGet', 'WinGetRepo')) -and
            -not (Get-SkipReason $_)
        })
        Write-AUPLog "Looking up WinGet IDs for $($lookupRows.Count) application(s)"

        $found = 0
        foreach ($row in $lookupRows) {
            $match = $null
            try {
                $match = Find-WinGetId -Row $row
            }
            catch {
                Write-AUPLog "ID lookup failed for $($row.AppName): $($_.Exception.Message)" 'WARN'
            }

            if ($match) {
                $row.WinGetId = $match.Id
                $row.IdMatch = $match.Detail
                $found++
                Write-AUPLog "  $($row.AppName) -> $($match.Id)"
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
    $chocolateyRequested = 'Chocolatey' -in $Sources -or @($Rows | Where-Object { $_.Source -eq 'Chocolatey' }).Count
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
        default      { throw "Unknown source '$Source'. Use Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub or Scoop." }
    }
}

function Get-SourceOrder {
    # Precedence: the row's Source column, then -Sources on the command line, then automatic choice
    param($Row, [string[]]$CommandLineSources)

    if ($Row.Source) {
        return @($Row.Source)
    }
    if ($CommandLineSources) {
        return @($CommandLineSources)
    }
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

    $status = if (-not $latest.Version) {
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
    $review  = @($Results | Where-Object { $_.Status -in @('NoSourceFound', 'Unknown') })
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
