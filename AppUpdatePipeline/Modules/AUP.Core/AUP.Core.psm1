<#
    AUP.Core - shared helpers for AppUpdatePipeline: logging, version comparison, name matching,
    GitHub request headers and PSGallery module installation.
#>

# Optional extra log receiver, e.g. the GUI log pane. Called with Time, Level and Message.
$script:LogHandler = $null

function Write-AUPLog {
    param([string]$Message, [string]$Level = 'INFO')

    $time = Get-Date -Format 'HH:mm:ss'
    Write-Host ("[{0}] [{1}] {2}" -f $time, $Level, $Message)
    if ($script:LogHandler) {
        try { & $script:LogHandler $time $Level $Message } catch { }
    }
}

function Set-AUPLogHandler {
    # Registers a script block that receives every log line (Time, Level, Message). $null removes it.
    param([scriptblock]$Handler)
    $script:LogHandler = $Handler
}

function ConvertTo-ComparableVersion {
    # Pulls the first numeric version out of a string such as "24.4.0.0 (3)" or "v126.0.6478.127"
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }

    $match = [regex]::Match($Text, '\d+(\.\d+){0,3}')
    if (-not $match.Success) { return $null }

    $parts = @($match.Value -split '\.')
    while ($parts.Count -lt 4) { $parts += '0' }

    $parsed = $null
    if ([version]::TryParse(($parts -join '.'), [ref]$parsed)) { return $parsed }
    return $null
}

function Compare-AppVersion {
    # Returns UpdateAvailable, UpToDate, or Unknown when either version cannot be read
    param([string]$Installed, [string]$Latest)

    $installedVersion = ConvertTo-ComparableVersion $Installed
    $latestVersion    = ConvertTo-ComparableVersion $Latest

    if (-not $latestVersion)    { return 'Unknown' }
    if (-not $installedVersion) { return 'Unknown' }

    if ($latestVersion -gt $installedVersion) { return 'UpdateAvailable' }
    return 'UpToDate'
}

function Get-GitHubHeaders {
    $headers = @{
        'User-Agent' = 'Get-ThirdPartyUpdateReport'
        'Accept'     = 'application/vnd.github+json'
    }
    if ($env:GITHUB_TOKEN) { $headers['Authorization'] = "Bearer $env:GITHUB_TOKEN" }
    return $headers
}

function Get-JsonFromUrl {
    param([string]$Url)
    $response = Invoke-WebRequest -Uri $Url -UseBasicParsing -Headers (Get-GitHubHeaders)
    return ($response.Content | ConvertFrom-Json)
}

function ConvertTo-MatchKey {
    # Lowercase letters and digits only, so "Notepad++ (64-bit)" and "notepad 64bit" compare cleanly
    param([string]$Text)
    if (-not $Text) { return '' }
    return ($Text.ToLower() -replace '[^a-z0-9]', '')
}

function Get-SearchName {
    # Strips installer wording, versions and architecture from a ConfigMgr display name,
    # e.g. "TortoiseSVN 1.14.9.29743 (64 bit)" becomes "TortoiseSVN"
    param([string]$AppName)

    $name = $AppName -replace '(?i)^\s*(install|uninstall)\s+', ''
    $name = $name -replace '(?i)\bversion\s+\S+', ''
    $name = $name -replace '\bv?\d+(\.\d+)+\S*', ''
    $name = $name -replace '(?i)\(?\b(x64|x86|amd64|arm64|64[- ]?bit|32[- ]?bit)\b\)?', ''
    $name = $name -replace '\(\s*\)', ''
    $name = $name -replace '\s+-\s+.*$', ''
    return ($name -replace '\s+', ' ').Trim(' -_')
}

function Get-PublisherKey {
    # First significant word of the publisher, e.g. "Microsoft Corporation" becomes "microsoft"
    param([string]$Publisher)

    $words = @($Publisher -split '[\s,\.]+' | Where-Object {
        $_ -and $_ -notmatch '^(?i)(inc|corp|corporation|llc|ltd|limited|gmbh|ag|co|company|the|s\.?a)$'
    })
    if ($words.Count -eq 0) { return '' }
    return (ConvertTo-MatchKey $words[0])
}

function Install-RequiredModule {
    # Installs a PSGallery module when missing, then imports it globally so every AUP module and
    # the calling script can use it. Returns $true when it is loaded.
    param([string]$Name)

    # Already loaded: importing again is not needed, and some modules (PSAppDeployToolkit)
    # define read-only functions that make a second import fail
    if (Get-Module -Name $Name) { return $true }

    if (-not (Get-Module -ListAvailable -Name $Name)) {
        Write-AUPLog "$Name module not found, installing from PSGallery"
        try {
            # Windows PowerShell 5.1 defaults to TLS 1.0, which PSGallery rejects
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

            $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
                [Security.Principal.WindowsBuiltInRole]::Administrator)
            $scope = if ($isAdmin) { 'AllUsers' } else { 'CurrentUser' }

            # Install-Module needs the NuGet provider; installing it here avoids an interactive prompt
            $nuget = Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue |
                Where-Object { $_.Version -ge [version]'2.8.5.201' }
            if (-not $nuget) {
                Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope $scope -Force -ErrorAction Stop | Out-Null
            }

            # -Force installs from PSGallery without changing its trust setting
            Install-Module -Name $Name -Repository PSGallery -Scope $scope -Force -AllowClobber -ErrorAction Stop
            Write-AUPLog "Installed $Name for $scope"
        }
        catch {
            Write-AUPLog "Could not install $Name module: $($_.Exception.Message)" 'WARN'
            return $false
        }
    }

    try {
        # -Global: imported from inside a module it would otherwise be visible to this module only
        Import-Module -Name $Name -Global -ErrorAction Stop
        $version = (Get-Module -Name $Name).Version
        Write-AUPLog "$Name module $version loaded"
        return $true
    }
    catch {
        Write-AUPLog "Could not import $Name module: $($_.Exception.Message)" 'WARN'
        return $false
    }
}

function Get-AUPTimestamp {
    # Timestamp used in report and log file names
    return (Get-Date -Format 'yyyyMMdd_HHmm')
}
