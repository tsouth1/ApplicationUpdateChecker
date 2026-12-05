# Pester 3.4 tests (Windows PowerShell 5.1) for retries and resumable downloads, against a small
# local HTTP server (HttpListener on localhost, in a runspace). No internet is used.
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force

function global:Start-TestHttpServer {
    # Endpoints:
    #   /flaky/<n>   503 with Retry-After: 1 for the first <n> requests, then 200 "ok"
    #   /status/<c>  always HTTP <c>
    #   /file        $Size bytes, ETag "v1", Range and If-Range supported
    #   /drop        like /file, but the first request sends half the bytes and drops the connection
    #   /changing    like /drop, but the ETag (and content) changes after the first request
    # Returns Url, Requests (synchronized list of "METHOD path range") and Stop().
    param([int]$Size = 3MB)
    $port = Get-Random -Minimum 20000 -Maximum 40000
    $state = [hashtable]::Synchronized(@{ Requests = [Collections.ArrayList]::Synchronized((New-Object Collections.ArrayList)); Counts = @{}; Stop = $false })
    $listener = New-Object Net.HttpListener
    $listener.Prefixes.Add("http://localhost:$port/")
    $listener.Start()
    $runspace = [runspacefactory]::CreateRunspace(); $runspace.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $runspace
    [void]$ps.AddScript({
        param($listener, $state, $size)
        $data1 = New-Object byte[] $size; for ($i = 0; $i -lt $size; $i++) { $data1[$i] = [byte]($i % 251) }
        $data2 = New-Object byte[] $size; for ($i = 0; $i -lt $size; $i++) { $data2[$i] = [byte](($i * 7) % 253) }
        while ($listener.IsListening) {
            try { $context = $listener.GetContext() } catch { break }
            $request = $context.Request; $response = $context.Response
            $path = $request.Url.AbsolutePath
            [void]$state.Requests.Add("$($request.HttpMethod) $path $($request.Headers['Range']) $($request.Headers['If-Range'])")
            $count = 1 + [int]$state.Counts[$path]; $state.Counts[$path] = $count
            try {
                if ($path -match '^/flaky/(\d+)$') {
                    if ($count -le [int]$Matches[1]) { $response.StatusCode = 503; $response.AddHeader('Retry-After', '1'); $response.Close(); continue }
                    $bytes = [Text.Encoding]::ASCII.GetBytes('ok'); $response.ContentType = 'text/plain'; $response.OutputStream.Write($bytes, 0, $bytes.Length); $response.Close(); continue
                }
                if ($path -match '^/status/(\d+)$') { $response.StatusCode = [int]$Matches[1]; $response.Close(); continue }
                if ($path -in '/file', '/drop', '/changing') {
                    $data = $data1; $etag = '"v1"'
                    if ($path -eq '/changing' -and $count -gt 1) { $data = $data2; $etag = '"v2"' }
                    $response.AddHeader('ETag', $etag)
                    $start = 0
                    $range = $request.Headers['Range']; $ifRange = $request.Headers['If-Range']
                    if ($range -match '^bytes=(\d+)-$' -and (-not $ifRange -or $ifRange -eq $etag)) {
                        $start = [int]$Matches[1]
                        $response.StatusCode = 206
                        $response.AddHeader('Content-Range', "bytes $start-$($data.Length - 1)/$($data.Length)")
                    }
                    $response.ContentLength64 = $data.Length - $start
                    if ($path -in '/drop', '/changing' -and $count -eq 1) {
                        $response.OutputStream.Write($data, $start, [int](($data.Length - $start) / 2)); $response.OutputStream.Flush()
                        $response.Abort(); continue
                    }
                    $response.OutputStream.Write($data, $start, $data.Length - $start); $response.Close(); continue
                }
                $response.StatusCode = 404; $response.Close()
            }
            catch { try { $response.Abort() } catch { } }
        }
    }).AddArgument($listener).AddArgument($state).AddArgument($Size)
    $handle = $ps.BeginInvoke()
    $server = [pscustomobject]@{ Url = "http://localhost:$port"; Requests = $state.Requests; Listener = $listener; PowerShell = $ps; Runspace = $runspace }
    $server | Add-Member -MemberType ScriptMethod -Name Stop -Value { $this.Listener.Stop(); $this.Listener.Close(); $this.PowerShell.Dispose(); $this.Runspace.Dispose() }
    return $server
}

function global:Get-TestBytesHash {
    param([int]$Size, [int]$Variant = 1)
    $data = New-Object byte[] $Size
    for ($i = 0; $i -lt $Size; $i++) { $data[$i] = if ($Variant -eq 1) { [byte]($i % 251) } else { [byte](($i * 7) % 253) } }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($data)) -replace '-', '') } finally { $sha.Dispose() }
}

Describe 'Transient error classification' {
    It 'retries timeouts, dropped connections and 408/429/5xx, but not 4xx' {
        Test-AUPTransientError (New-Object Net.WebException('t', [Net.WebExceptionStatus]::Timeout)) | Should Be $true
        Test-AUPTransientError (New-Object Net.WebException('c', [Net.WebExceptionStatus]::ConnectFailure)) | Should Be $true
        Test-AUPTransientError (New-Object Net.WebException('x', [Net.WebExceptionStatus]::TrustFailure)) | Should Be $false
        Test-AUPTransientError (New-Object Net.WebException('d', [Net.WebExceptionStatus]::NameResolutionFailure)) | Should Be $false
        Test-AUPTransientError (New-Object IO.IOException('Incomplete download')) | Should Be $true
        Test-AUPTransientError (New-Object InvalidOperationException('bug')) | Should Be $false
    }
}

Describe 'Retries and resumable downloads against a local server' {
    $server = Start-TestHttpServer -Size 3MB
    Set-AUPRetryPolicy -Count 3 -DelaySeconds 0.2 -MaxDelaySeconds 2
    Mock -ModuleName AUP.Core Write-AUPLog { }

    try {
        It 'retries 503 answers and honours Retry-After' {
            $watch = [Diagnostics.Stopwatch]::StartNew()
            (Invoke-AUPWebRequest -Uri "$($server.Url)/flaky/2").Content | Should BeExactly 'ok'
            $watch.Elapsed.TotalSeconds | Should BeGreaterThan 1.8
            @($server.Requests | Where-Object { $_ -like 'GET /flaky/2*' }).Count | Should Be 3
            Assert-MockCalled -ModuleName AUP.Core Write-AUPLog -Times 2 -ParameterFilter { $Message -match '\(HTTP 503\); retry \d of 3 in 1 s' }
        }
        It 'gives up after the retry count' {
            { Invoke-AUPWebRequest -Uri "$($server.Url)/flaky/9" } | Should Throw '503'
            @($server.Requests | Where-Object { $_ -like 'GET /flaky/9*' }).Count | Should Be 4
        }
        It 'does not retry a 404' {
            { Invoke-AUPWebRequest -Uri "$($server.Url)/status/404" -Rest } | Should Throw
            @($server.Requests | Where-Object { $_ -like 'GET /status/404*' }).Count | Should Be 1
        }
        It 'downloads a file whole' {
            $file = Save-AUPWebFile -Url "$($server.Url)/file" -Destination (Join-Path $TestDrive 'a\file.bin')
            (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash | Should BeExactly (Get-TestBytesHash -Size 3MB)
            Test-Path "$file.partial" | Should Be $false
            Test-Path "$file.partial.json" | Should Be $false
        }
        It 'resumes a dropped download from where it stopped' {
            $file = Save-AUPWebFile -Url "$($server.Url)/drop" -Destination (Join-Path $TestDrive 'b\drop.bin')
            (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash | Should BeExactly (Get-TestBytesHash -Size 3MB)
            $requests = @($server.Requests | Where-Object { $_ -like 'GET /drop*' })
            $requests.Count | Should Be 2
            $requests[1] | Should Match 'bytes=\d+- "v1"'
        }
        It 'starts over when the file changed on the server' {
            $file = Save-AUPWebFile -Url "$($server.Url)/changing" -Destination (Join-Path $TestDrive 'c\changing.bin')
            (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash | Should BeExactly (Get-TestBytesHash -Size 3MB -Variant 2)
            @($server.Requests | Where-Object { $_ -like 'GET /changing*' })[1] | Should Match 'bytes=\d+- "v1"'
        }
        It 'continues a partial file left by an earlier run' {
            $destination = Join-Path $TestDrive 'd\file.bin'
            New-Item -ItemType Directory -Force -Path (Split-Path $destination) | Out-Null
            $head = New-Object byte[] 1MB; for ($i = 0; $i -lt $head.Length; $i++) { $head[$i] = [byte]($i % 251) }
            [IO.File]::WriteAllBytes("$destination.partial", $head)
            [IO.File]::WriteAllText("$destination.partial.json", ('{"Url":"' + $server.Url + '/file","Validator":"\"v1\""}'))
            $before = @($server.Requests).Count
            [void](Save-AUPWebFile -Url "$($server.Url)/file" -Destination $destination)
            (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash | Should BeExactly (Get-TestBytesHash -Size 3MB)
            @($server.Requests)[$before] | Should Match "bytes=$(1MB)- `"v1`""
        }
        It 'with -NoResume ignores a partial file' {
            $destination = Join-Path $TestDrive 'e\file.bin'
            New-Item -ItemType Directory -Force -Path (Split-Path $destination) | Out-Null
            [IO.File]::WriteAllBytes("$destination.partial", (New-Object byte[] 100))
            [IO.File]::WriteAllText("$destination.partial.json", ('{"Url":"' + $server.Url + '/file","Validator":"\"v1\""}'))
            $before = @($server.Requests).Count
            [void](Save-AUPWebFile -Url "$($server.Url)/file" -Destination $destination -NoResume)
            (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash | Should BeExactly (Get-TestBytesHash -Size 3MB)
            @($server.Requests)[$before] | Should Not Match 'bytes='
        }
    }
    finally {
        $server.Stop()
        Set-AUPRetryPolicy
    }
}
