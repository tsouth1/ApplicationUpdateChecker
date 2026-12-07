# Pester 3.4 tests (Windows PowerShell 5.1) for the Web version source, against a local HTTP
# server (HttpListener on localhost, in a runspace). No internet is used. The source accepts
# https only; these tests allow plain http for localhost through the module's test-only list.
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
foreach ($name in 'AUP.Core', 'AUP.Sources', 'AUP.Security') { Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force }

function global:Start-TestWebServer {
    # Endpoints:
    #   /downloads.html      a download page listing versions 4.2.1 and 4.10.0, with links
    #   /changed.html        the same page after a redesign (no version, no link)
    #   /latest              302 to /files/tool-setup-3.5.2.exe
    #   /latest-noversion    302 to /files/tool.msi (an MSI with ProductVersion 7.1.2, ETag "m1")
    #   /latest-nohead       405 to HEAD, 302 to /files/tool-setup-3.5.2.exe for GET
    #   /latest-page         an HTML page instead of a file
    #   /latest-disposition  a file named by Content-Disposition (tool_9.8.7_x64.exe)
    # Returns Url, Requests and Stop().
    param([Parameter(Mandatory)][byte[]]$MsiBytes)
    $port = Get-Random -Minimum 20000 -Maximum 40000
    $state = [hashtable]::Synchronized(@{ Requests = [Collections.ArrayList]::Synchronized((New-Object Collections.ArrayList)) })
    $listener = New-Object Net.HttpListener
    $listener.Prefixes.Add("http://localhost:$port/")
    $listener.Start()
    $runspace = [runspacefactory]::CreateRunspace(); $runspace.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $runspace
    [void]$ps.AddScript({
        param($listener, $state, $msi)
        $page = @'
<html><body><h1>Example Tool downloads</h1>
<p>Current release: Version 4.10.0 (older: Version 4.2.1)</p>
<a href="/files/example-4.2.1-x64.msi">4.2.1 x64</a>
<a href="/files/example-4.10.0-x86.msi">4.10.0 x86</a>
<a href="/files/example-4.10.0-x64.msi?src=page&amp;lang=en">4.10.0 x64</a>
</body></html>
'@
        $send = {
            # Headers only for HEAD: HttpListener refuses a body there
            param($response, [string]$text, [string]$type)
            $bytes = [Text.Encoding]::UTF8.GetBytes($text)
            $response.ContentType = $type; $response.ContentLength64 = $bytes.Length
            if ($request.HttpMethod -ne 'HEAD') { $response.OutputStream.Write($bytes, 0, $bytes.Length) }
            $response.Close()
        }
        while ($listener.IsListening) {
            try { $context = $listener.GetContext() } catch { break }
            $request = $context.Request; $response = $context.Response
            $path = $request.Url.AbsolutePath
            [void]$state.Requests.Add("$($request.HttpMethod) $path")
            try {
                switch -Regex ($path) {
                    '^/downloads\.html$' { & $send $response $page 'text/html; charset=utf-8'; break }
                    '^/changed\.html$'   { & $send $response '<html><body>We moved our downloads. Sign in to get the app.</body></html>' 'text/html'; break }
                    '^/latest$'          { $response.Redirect('/files/tool-setup-3.5.2.exe'); $response.Close(); break }
                    '^/latest-noversion$' { $response.Redirect('/files/tool.msi'); $response.Close(); break }
                    '^/latest-nohead$'   {
                        if ($request.HttpMethod -eq 'HEAD') { $response.StatusCode = 405; $response.Close() }
                        else { $response.Redirect('/files/tool-setup-3.5.2.exe'); $response.Close() }
                        break
                    }
                    '^/latest-folder$'   { $response.Redirect('/prod/6.4.6.53970/x64/Installer.msi'); $response.Close(); break }
                    '^/prod/'           { & $send $response 'MZ fake' 'application/octet-stream'; break }
                    '^/latest-page$'     { & $send $response '<html><body>Choose your platform</body></html>' 'text/html'; break }
                    '^/latest-disposition$' {
                        $response.AddHeader('Content-Disposition', 'attachment; filename="tool_9.8.7_x64.exe"')
                        & $send $response 'MZ fake' 'application/octet-stream'; break
                    }
                    '^/files/tool\.msi$' {
                        $response.AddHeader('ETag', '"m1"'); $response.ContentType = 'application/x-msi'; $response.ContentLength64 = $msi.Length
                        if ($request.HttpMethod -ne 'HEAD') { $response.OutputStream.Write($msi, 0, $msi.Length) }
                        $response.Close(); break
                    }
                    '^/files/' { & $send $response 'MZ fake installer' 'application/octet-stream'; break }
                    default { $response.StatusCode = 404; $response.Close() }
                }
            }
            catch { try { $response.Abort() } catch { } }
        }
    }).AddArgument($listener).AddArgument($state).AddArgument($MsiBytes)
    [void]$ps.BeginInvoke()
    $server = [pscustomobject]@{ Url = "http://localhost:$port"; Requests = $state.Requests; Listener = $listener; PowerShell = $ps; Runspace = $runspace }
    $server | Add-Member -MemberType ScriptMethod -Name Stop -Value { $this.Listener.Stop(); $this.Listener.Close(); $this.PowerShell.Dispose(); $this.Runspace.Dispose() }
    return $server
}

function global:New-WebRow {
    param([hashtable]$Values)
    $row = [ordered]@{ AppName = 'Example Tool'; Publisher = 'Example'; InstalledVersion = '1.0'; Source = ''; SourceId = ''
        Architecture = ''; Type = ''; Channel = ''; WinGetId = ''; IdMatch = ''; EvergreenName = ''; EvergreenMatch = ''
        ChocolateyId = ''; ChocolateyMatch = ''; WebUrl = ''; WebVersion = ''; WebVersionPattern = ''; WebLinkPattern = ''; WebUrlTemplate = '' }
    foreach ($key in $Values.Keys) { $row[$key] = $Values[$key] }
    [pscustomobject]$row
}

Describe 'Web source settings' {
    It 'works out the mode from the fields that are set' {
        Get-AUPWebMode (New-WebRow @{}) | Should BeExactly ''
        Get-AUPWebMode (New-WebRow @{ WebUrl = 'https://x.test/a.msi'; WebVersion = '1.2' }) | Should BeExactly 'Manual'
        Get-AUPWebMode (New-WebRow @{ WebUrl = 'https://x.test/'; WebVersionPattern = 'v(\d+\.\d+)'; WebLinkPattern = 'href="([^"]+)"' }) | Should BeExactly 'Page'
        Get-AUPWebMode (New-WebRow @{ WebUrl = 'https://x.test/'; WebVersionPattern = 'v(\d+\.\d+)'; WebUrlTemplate = 'https://x.test/{version}.msi' }) | Should BeExactly 'Page'
        Get-AUPWebMode (New-WebRow @{ WebUrl = 'https://x.test/latest' }) | Should BeExactly 'Permalink'
    }
    It 'refuses http, broken patterns, a page without a version pattern and a template without a placeholder' {
        Test-AUPWebSettings (New-WebRow @{ WebUrl = 'http://vendor.test/latest' }) | Should Match 'https'
        Test-AUPWebSettings (New-WebRow @{ WebUrl = 'https://vendor.test/'; WebVersionPattern = '(\d+'; WebLinkPattern = 'x' }) | Should Match 'not a valid regular expression'
        Test-AUPWebSettings (New-WebRow @{ WebUrl = 'https://vendor.test/'; WebLinkPattern = 'href="([^"]+)"' }) | Should Match 'needs WebVersionPattern'
        Test-AUPWebSettings (New-WebRow @{ WebUrl = 'https://vendor.test/'; WebVersionPattern = '(\d+\.\d+)'; WebUrlTemplate = 'https://vendor.test/app.msi' }) | Should Match 'placeholder'
        Test-AUPWebSettings (New-WebRow @{ WebUrl = 'https://vendor.test/'; WebVersionPattern = '(\d+\.\d+)'; WebUrlTemplate = 'http://vendor.test/{version}.msi' }) | Should Match 'WebUrlTemplate must start with https'
        Test-AUPWebSettings (New-WebRow @{ WebUrl = 'https://vendor.test/a.msi'; WebVersion = 'latest' }) | Should Match 'not a version number'
        Test-AUPWebSettings (New-WebRow @{ WebVersionPattern = '(\d+)' }) | Should Match 'WebUrl is required'
        Test-AUPWebSettings (New-WebRow @{ WebUrl = 'https://vendor.test/a.msi'; WebVersion = '2.0' }) | Should BeNullOrEmpty
    }
    It 'fills URL templates' {
        Expand-AUPUrlTemplate -Template 'https://x.test/{major}/app-{version}-{versionNoDots}-{majorMinor}.msi' -Version '26.06.1' |
            Should BeExactly 'https://x.test/26/app-26.06.1-26061-26.06.msi'
    }
    It 'takes the highest version a pattern finds, and the link with that version' {
        $text = 'Version 4.2.1 ... Version 4.10.0 ... Version 4_9_3'
        Find-AUPWebVersion -Text $text -Pattern 'Version ([\d._]+)' | Should BeExactly '4.10.0'
        Find-AUPWebVersion -Text 'nothing here' -Pattern 'Version ([\d._]+)' | Should BeNullOrEmpty
        $links = '<a href="old/app-4.2.1.msi"></a><a href="https://cdn.test/app-4.10.0.msi?a=1&amp;b=2"></a>'
        Find-AUPWebLink -Text $links -Pattern 'href="([^"]+\.msi[^"]*)"' -BaseUrl 'https://vendor.test/dl/' -Version '4.10.0' | Should BeExactly 'https://cdn.test/app-4.10.0.msi?a=1&b=2'
        Find-AUPWebLink -Text $links -Pattern 'href="([^"]+\.msi[^"]*)"' -BaseUrl 'https://vendor.test/dl/' -Version '9.9' | Should BeExactly 'https://vendor.test/dl/old/app-4.2.1.msi'
    }
}

Describe 'Web source against a local server' {
    $msiPath = Join-Path $TestDrive 'tool.msi'
    New-TestMsi -Path $msiPath -Properties @{ ProductVersion = '7.1.2' }
    $server = Start-TestWebServer -MsiBytes ([IO.File]::ReadAllBytes($msiPath))
    $base = $server.Url
    & (Get-Module AUP.Sources) { param($cache) $script:WebTestHttpHosts = @('localhost'); $script:WebVersionCachePath = $cache } (Join-Path $TestDrive 'webcache.json')
    Mock -ModuleName AUP.Sources Write-AUPLog { }
    Mock -ModuleName AUP.Core Write-AUPLog { }

    try {
        It 'Manual: returns the version and URL as given, without a request' {
            $before = @($server.Requests).Count
            $hit = Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/files/fixed-2.0.msi"; WebVersion = 'v2.0' })
            $hit.Version | Should BeExactly '2.0'
            $hit.DownloadUrl | Should BeExactly "$base/files/fixed-2.0.msi"
            @($server.Requests).Count | Should Be $before
        }
        It 'Page: finds the highest version and the x64 link for it' {
            $hit = Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/downloads.html"; WebVersionPattern = 'Version (\d+(\.\d+)+)'; WebLinkPattern = 'href="([^"]+x64\.msi[^"]*)"' })
            $hit.Version | Should BeExactly '4.10.0'
            $hit.DownloadUrl | Should BeExactly "$base/files/example-4.10.0-x64.msi?src=page&lang=en"
        }
        It 'Page: builds the link from a template' {
            $hit = Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/downloads.html"; WebVersionPattern = 'Version (\d+(\.\d+)+)'; WebUrlTemplate = "$base/files/example-{version}-x64.msi" })
            $hit.DownloadUrl | Should BeExactly "$base/files/example-4.10.0-x64.msi"
        }
        It 'Page: says the page changed when the pattern no longer matches' {
            { Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/changed.html"; WebVersionPattern = 'Version (\d+(\.\d+)+)'; WebLinkPattern = 'href="([^"]+)"' }) } |
                Should Throw 'found no version'
        }
        It 'Permalink: follows the redirect and reads the version from the file name' {
            $hit = Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/latest" })
            $hit.Version | Should BeExactly '3.5.2'
            $hit.DownloadUrl | Should BeExactly "$base/files/tool-setup-3.5.2.exe"
            @($server.Requests) | Where-Object { $_ -eq 'GET /files/tool-setup-3.5.2.exe' } | Should BeNullOrEmpty
        }
        It 'Permalink: finds the version in the folder when the file name has none' {
            (Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/latest-folder" })).Version | Should BeExactly '6.4.6.53970'
        }
        It 'Permalink: falls back to GET when the server refuses HEAD' {
            (Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/latest-nohead" })).Version | Should BeExactly '3.5.2'
        }
        It 'Permalink: uses the Content-Disposition file name' {
            (Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/latest-disposition" })).Version | Should BeExactly '9.8.7'
        }
        It 'Permalink: reads the version from the file when the name has none, once per server validator' {
            $hit = Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/latest-noversion" })
            $hit.Version | Should BeExactly '7.1.2'
            $downloads = @($server.Requests | Where-Object { $_ -eq 'GET /files/tool.msi' }).Count
            $downloads | Should Be 1
            (Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/latest-noversion" })).Version | Should BeExactly '7.1.2'
            @($server.Requests | Where-Object { $_ -eq 'GET /files/tool.msi' }).Count | Should Be $downloads
        }
        It 'Permalink: refuses a link that returns a web page' {
            { Get-LatestFromWeb -Row (New-WebRow @{ WebUrl = "$base/latest-page" }) } | Should Throw 'returns a web page'
        }
        It 'runs last in the automatic order, and alone when pinned' {
            (Get-SourceOrder -Row (New-WebRow @{ WebUrl = "$base/latest"; WinGetId = 'Example.Tool' }) -CommandLineSources @()) -join ',' |
                Should BeExactly 'Evergreen,Nevergreen,WinGet,WinGetRepo,Web'
            (Get-SourceOrder -Row (New-WebRow @{ WebUrl = "$base/latest"; Source = 'Web' }) -CommandLineSources @()) -join ',' | Should BeExactly 'Web'
            (Get-SourceOrder -Row (New-WebRow @{}) -CommandLineSources @()) -join ',' | Should BeExactly 'Evergreen,Nevergreen'
        }
        It 'shows SourceBroken with the reason when the Web source fails' {
            $result = Invoke-AppVersionCheck -Row (New-WebRow @{ Source = 'Web'; WebUrl = "$base/changed.html"; WebVersionPattern = 'Version (\d+(\.\d+)+)'; WebLinkPattern = 'href="([^"]+)"' })
            $result.Status | Should BeExactly 'SourceBroken'
            $result.Error | Should Match 'Web: WebVersionPattern found no version'
            $ok = Invoke-AppVersionCheck -Row (New-WebRow @{ Source = 'Web'; WebUrl = "$base/latest" })
            $ok.Status | Should BeExactly 'UpdateAvailable'
            $ok.Source | Should BeExactly 'Web'
        }
    }
    finally {
        $server.Stop()
        & (Get-Module AUP.Sources) { $script:WebTestHttpHosts = @(); $script:WebVersionCachePath = Join-Path $env:LOCALAPPDATA 'AppUpdatePipeline\WebVersionCache.json' }
    }
}

Describe 'Scan rule for Web-sourced installers' {
    It 'blocks an unsigned installer from the Web source, but only flags others' {
        $unsigned = [pscustomobject]@{ Status = 'NotSigned'; StatusMessage = ''; Signer = '' }
        (Get-AUPScanVerdict -Signature $unsigned).Verdict | Should BeExactly 'Review'
        $web = Get-AUPScanVerdict -Signature $unsigned -RequireSignature
        $web.Verdict | Should BeExactly 'Blocked'
        $web.Reason | Should Match 'Web source must be signed'
        $override = [pscustomobject]@{ Sha256 = 'AB'; By = 'CORP\op'; Reason = 'checked' }
        (Get-AUPScanVerdict -Signature $unsigned -Sha256 'AB' -Override $override -RequireSignature).Verdict | Should BeExactly 'Pass'
    }
}
