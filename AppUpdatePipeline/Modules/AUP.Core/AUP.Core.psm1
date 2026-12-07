<#
    AUP.Core - shared helpers for AppUpdatePipeline: logging, version comparison, name matching,
    GitHub request headers and PSGallery module installation.
#>

# Optional extra log receiver, e.g. the GUI log pane. Called with Time, Level and Message.
$script:LogHandler = $null
# Write-Progress Id of the per-app stage progress (Write-AUPProgress)
$script:AUPProgressId = 7801

function Write-AUPLog {
    param([string]$Message, [string]$Level = 'INFO')

    $time = Get-Date -Format 'HH:mm:ss'
    Write-Host ("[{0}] [{1}] {2}" -f $time, $Level, $Message)
    if ($script:LogHandler) {
        try { & $script:LogHandler $time $Level $Message } catch { }
    }
}

function Write-AUPProgress {
    # Per-app progress of a stage, as a Write-Progress record with a fixed -Id: a progress bar in
    # a console, and the "app 3 of 12" text in the GUI, which reads only records with this Id.
    # -Completed ends the stage's progress.
    param(
        [Parameter(Mandatory)][string]$Activity,
        [int]$Index,
        [int]$Count,
        [string]$Item,
        [switch]$Completed
    )

    if ($Completed) { Write-Progress -Id $script:AUPProgressId -Activity $Activity -Completed; return }
    $percent = if ($Count -gt 0) { [Math]::Min(100, [int](100 * ($Index - 1) / $Count)) } else { 0 }
    Write-Progress -Id $script:AUPProgressId -Activity $Activity -Status "$Index of $Count`: $Item" -PercentComplete $percent
}

function Get-AUPProgressId {
    # The Write-Progress Id Write-AUPProgress uses, for readers of the progress stream
    return $script:AUPProgressId
}

function Get-AUPAppInfo {
    # The application's name, author, version and version date (shown in the GUI's About).
    # Update Version and Date here for each release.
    [pscustomobject]@{
        Name    = 'AppUpdatePipeline'
        Author  = 'TSouth'
        Version = '0.1.1'
        Date    = '2026-12-07'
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

$script:WinGetPath = $null

function Get-AUPWinGetPath {
    # The winget.exe to run, or '' when there is none. The per-user App Execution Alias is
    # used when it exists; otherwise the machine-wide App Installer package under
    # Program Files\WindowsApps, which accounts without the alias (a second admin account, a
    # service account, SYSTEM) can still run. Found once per session.
    if ($null -ne $script:WinGetPath) { return $script:WinGetPath }
    $command = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { $script:WinGetPath = $command.Source; return $script:WinGetPath }
    $packaged = @(Resolve-Path -Path (Join-Path $env:ProgramFiles 'WindowsApps\Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe\winget.exe') -ErrorAction SilentlyContinue |
        Sort-Object -Property @{ Expression = { $v = $null; [void][version]::TryParse(($_.Path -replace '^.*DesktopAppInstaller_([\d.]+)_.*$', '$1'), [ref]$v); $v }; Descending = $true })
    $script:WinGetPath = if ($packaged) { $packaged[0].Path } else { '' }
    return $script:WinGetPath
}

function Get-JsonFromUrl {
    param([string]$Url)
    $response = Invoke-AUPWebRequest -Uri $Url -Headers (Get-GitHubHeaders)
    return ($response.Content | ConvertFrom-Json)
}

#region Retries and resumable downloads

# Retries for transient network failures. Set-AUPRetryPolicy applies the RetryCount and
# RetryDelaySeconds settings; every module shares this one AUP.Core instance.
$script:RetryPolicy = @{ Count = 3; DelaySeconds = 5; MaxDelaySeconds = 120 }
$script:TransientStatusCodes = @(408, 425, 429, 500, 502, 503, 504)
# Not NameResolutionFailure: an unknown host name is nearly always a wrong URL, not a blip
$script:TransientWebStatus = @('Timeout', 'ConnectFailure', 'ReceiveFailure', 'SendFailure',
    'ConnectionClosed', 'KeepAliveFailure', 'PipelineFailure', 'UnknownError')

function Set-AUPRetryPolicy {
    # Retries after a transient failure (0 turns retries off), and the first wait in seconds;
    # each further wait doubles, up to MaxDelaySeconds. A server's Retry-After is honoured.
    param([int]$Count = 3, [double]$DelaySeconds = 5, [double]$MaxDelaySeconds = 120)
    $script:RetryPolicy = @{ Count = [Math]::Max(0, $Count); DelaySeconds = [Math]::Max(0, $DelaySeconds); MaxDelaySeconds = [Math]::Max(1, $MaxDelaySeconds) }
}

function Get-AUPRetryPolicy { [pscustomobject]$script:RetryPolicy }

function Get-AUPWebErrorInfo {
    # HTTP status, WebException status and Retry-After seconds of a failure, from an ErrorRecord
    # or an exception (nested exceptions are searched)
    param([Parameter(Mandatory)]$ErrorObject)
    $exception = if ($ErrorObject -is [Management.Automation.ErrorRecord]) { $ErrorObject.Exception } else { $ErrorObject }
    $info = [ordered]@{ StatusCode = 0; WebStatus = ''; RetryAfter = 0; Incomplete = $false }
    while ($exception) {
        if ($exception -is [Net.WebException]) {
            $info.WebStatus = [string]$exception.Status
            if ($exception.Response) {
                try { $info.StatusCode = [int]$exception.Response.StatusCode } catch { }
                try {
                    $after = [string]$exception.Response.Headers['Retry-After']
                    $seconds = 0
                    if ([int]::TryParse($after, [ref]$seconds)) { $info.RetryAfter = $seconds }
                } catch { }
            }
            break
        }
        if ($exception -is [IO.IOException] -or $exception -is [TimeoutException]) { $info.Incomplete = $true }
        if ($exception.PSObject.Properties['Response'] -and $exception.Response -and $exception.Response.PSObject.Properties['StatusCode']) {
            try { $info.StatusCode = [int]$exception.Response.StatusCode } catch { }
        }
        $exception = $exception.InnerException
    }
    [pscustomobject]$info
}

function Test-AUPTransientError {
    # True for failures worth retrying: timeouts, dropped connections, an incomplete download,
    # HTTP 408, 425, 429 and 5xx gateway or availability errors. Not for 4xx like 401, 403, 404.
    param([Parameter(Mandatory)]$ErrorObject)
    $info = Get-AUPWebErrorInfo -ErrorObject $ErrorObject
    if ($info.StatusCode) { return ($script:TransientStatusCodes -contains $info.StatusCode) }
    if ($info.WebStatus) { return ($script:TransientWebStatus -contains $info.WebStatus) }
    return $info.Incomplete
}

function Invoke-AUPWithRetry {
    # Runs -ScriptBlock and returns its output; after a transient failure it waits and tries
    # again, up to the retry policy's count. Other failures are thrown at once.
    param([Parameter(Mandatory)][scriptblock]$ScriptBlock, [string]$Description = 'request', [int]$RetryCount = -1)
    $retries = if ($RetryCount -ge 0) { $RetryCount } else { $script:RetryPolicy.Count }
    for ($attempt = 1; ; $attempt++) {
        try { return (& $ScriptBlock) }
        catch {
            if ($attempt -gt $retries -or -not (Test-AUPTransientError -ErrorObject $_)) { throw }
            $info = Get-AUPWebErrorInfo -ErrorObject $_
            $wait = [Math]::Min($script:RetryPolicy.MaxDelaySeconds, $script:RetryPolicy.DelaySeconds * [Math]::Pow(2, $attempt - 1))
            if ($info.RetryAfter -gt 0) { $wait = [Math]::Min($script:RetryPolicy.MaxDelaySeconds, [double]$info.RetryAfter) }
            $reason = if ($info.StatusCode) { "HTTP $($info.StatusCode)" } elseif ($info.WebStatus) { $info.WebStatus } else { $_.Exception.Message }
            Write-AUPLog "  $Description failed ($reason); retry $attempt of $retries in $wait s" 'WARN'
            Start-Sleep -Milliseconds ([int]($wait * 1000))
        }
    }
}

function Invoke-AUPWebRequest {
    # Invoke-WebRequest (or Invoke-RestMethod with -Rest) with retries for transient failures
    param([Parameter(Mandatory)][string]$Uri, [hashtable]$Headers, [string]$UserAgent, [int]$TimeoutSec = 120, [switch]$Rest)
    $parameters = @{ Uri = $Uri; UseBasicParsing = $true; TimeoutSec = $TimeoutSec; ErrorAction = 'Stop' }
    if ($Headers) { $parameters.Headers = $Headers }
    if ($UserAgent) { $parameters.UserAgent = $UserAgent }
    Invoke-AUPWithRetry -Description "GET $Uri" -ScriptBlock {
        if ($Rest) { Invoke-RestMethod @parameters } else { Invoke-WebRequest @parameters }
    }
}

function Save-AUPWebFile {
    # Downloads -Url to -Destination with retries. The download goes to <Destination>.partial;
    # after a failure the next attempt (or the next run) continues from the bytes already there,
    # but only when the server confirms with If-Range that the file has not changed (by ETag or
    # Last-Modified); otherwise it starts over. -NoResume always starts over.
    # Returns the destination path.
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Destination, [string]$UserAgent = 'AppUpdatePipeline',
          [hashtable]$Headers, [int]$TimeoutSec = 300, [switch]$NoResume)
    $partial = "$Destination.partial"
    $meta = "$partial.json"
    if ($NoResume) { Remove-Item -LiteralPath $partial, $meta -Force -ErrorAction SilentlyContinue }
    $folder = Split-Path -Parent $Destination
    if ($folder) { New-Item -ItemType Directory -Force -Path $folder | Out-Null }

    Invoke-AUPWithRetry -Description "download $Url" -ScriptBlock {
        $offset = 0L; $validator = ''
        if (-not $NoResume -and (Test-Path -LiteralPath $partial) -and (Test-Path -LiteralPath $meta)) {
            $saved = try { [IO.File]::ReadAllText($meta) | ConvertFrom-Json } catch { $null }
            if ($saved -and $saved.Url -eq $Url -and $saved.Validator) { $offset = (Get-Item -LiteralPath $partial).Length; $validator = [string]$saved.Validator }
        }
        $request = [Net.HttpWebRequest]::Create($Url)
        $request.UserAgent = $UserAgent
        $request.Timeout = $TimeoutSec * 1000
        $request.ReadWriteTimeout = $TimeoutSec * 1000
        $request.AllowAutoRedirect = $true
        # Keeps cookies across redirects, as Invoke-WebRequest does (some vendor download links need it)
        $request.CookieContainer = New-Object Net.CookieContainer
        if ($Headers) { foreach ($key in $Headers.Keys) { if ($key -ne 'User-Agent') { $request.Headers[$key] = [string]$Headers[$key] } } }
        if ($offset -gt 0) { $request.AddRange([long]$offset); $request.Headers['If-Range'] = $validator }
        try { $response = $request.GetResponse() }
        catch {
            # 416: the partial file is not a prefix of the current file; start over next attempt
            $status = (Get-AUPWebErrorInfo -ErrorObject $_).StatusCode
            if ($status -eq 416) { Remove-Item -LiteralPath $partial, $meta -Force -ErrorAction SilentlyContinue; throw (New-Object IO.IOException('The partial download did not fit the file on the server; starting over.')) }
            throw
        }
        try {
            $append = $offset -gt 0 -and [int]$response.StatusCode -eq 206
            if ($append) { Write-AUPLog ("  resuming {0} at {1:N0} MB" -f [IO.Path]::GetFileName($Destination), ($offset / 1MB)) }
            elseif ($offset -gt 0) { Write-AUPLog "  $([IO.Path]::GetFileName($Destination)) changed on the server; starting over" 'WARN' }
            if (-not $append) {
                $offset = 0L
                $etag = [string]$response.Headers['ETag']
                $newValidator = if ($etag -and $etag -notmatch '^W/') { $etag } else { [string]$response.Headers['Last-Modified'] }
                [IO.File]::WriteAllText($meta, ([pscustomobject]@{ Url = $Url; Validator = $newValidator } | ConvertTo-Json -Compress))
            }
            $mode = if ($append) { [IO.FileMode]::Append } else { [IO.FileMode]::Create }
            $stream = $response.GetResponseStream()
            $file = New-Object IO.FileStream($partial, $mode, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try { $stream.CopyTo($file, 1MB) } finally { $file.Dispose(); $stream.Dispose() }
            if ($response.ContentLength -ge 0) {
                $expected = $offset + $response.ContentLength
                $actual = (Get-Item -LiteralPath $partial).Length
                if ($actual -ne $expected) { throw (New-Object IO.IOException("Incomplete download: $actual of $expected bytes.")) }
            }
        }
        finally { $response.Close() }
    }
    Move-Item -LiteralPath $partial -Destination $Destination -Force
    Remove-Item -LiteralPath $meta -Force -ErrorAction SilentlyContinue
    return $Destination
}

#endregion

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
    # A bracket that names an architecture goes whole, words and all: "7-Zip 25.00 (x64 edition)"
    # is "7-Zip", not "7-Zip edition)"
    $name = $name -replace '(?i)\([^()]*\b(x64|x86|amd64|arm64|64[- ]?bit|32[- ]?bit)\b[^()]*\)', ''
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
