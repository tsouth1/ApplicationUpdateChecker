# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force
Import-Module (Join-Path $moduleRoot 'AUP.Sources\AUP.Sources.psd1') -Force

function New-Row {
    param([hashtable]$Values)
    $row = [ordered]@{
        AppName = ''; Publisher = ''; InstalledVersion = ''; Source = ''; SourceId = ''
        Architecture = ''; Type = ''; Channel = ''
        WinGetId = ''; IdMatch = ''; EvergreenName = ''; EvergreenMatch = ''; ChocolateyId = ''; ChocolateyMatch = ''
    }
    foreach ($key in $Values.Keys) { $row[$key] = $Values[$key] }
    [pscustomobject]$row
}

Describe 'Select-LatestCandidate' {
    It 'prefers the requested architecture over neutral and x86' {
        $candidates = @(
            [pscustomobject]@{ Version = '2.0'; Architecture = 'x86' }
            [pscustomobject]@{ Version = '1.5'; Architecture = '' }
            [pscustomobject]@{ Version = '1.0'; Architecture = 'x64' }
        )
        (Select-LatestCandidate -Candidates $candidates -Row (New-Row @{}) -Arch 'x64').Version | Should Be '1.0'
    }
    It 'falls back to x86 when the row does not pin an architecture' {
        $candidates = @([pscustomobject]@{ Version = '6.7'; Architecture = 'x86' })
        (Select-LatestCandidate -Candidates $candidates -Row (New-Row @{}) -Arch 'x64').Version | Should Be '6.7'
    }
    It 'leaves out pre-release channels unless the row asks for one' {
        $candidates = @(
            [pscustomobject]@{ Version = '2.0'; Architecture = 'x64'; Channel = 'Beta' }
            [pscustomobject]@{ Version = '1.0'; Architecture = 'x64'; Channel = 'Stable' }
        )
        (Select-LatestCandidate -Candidates $candidates -Row (New-Row @{}) -Arch 'x64').Version | Should Be '1.0'
        (Select-LatestCandidate -Candidates $candidates -Row (New-Row @{ Channel = 'Beta' }) -Arch 'x64').Version | Should Be '2.0'
    }
    It 'leaves out a pre-release channel named by word, such as Firefox "Developer"' {
        $candidates = @(
            [pscustomobject]@{ Version = '162.0b5'; Architecture = 'x64'; Channel = 'Developer'; Language = 'en-US'; Type = 'msi' }
            [pscustomobject]@{ Version = '162.0b5'; Architecture = 'x64'; Channel = 'Beta'; Language = 'en-US'; Type = 'msi' }
            [pscustomobject]@{ Version = '161.0.1'; Architecture = 'x64'; Channel = 'Current'; Language = 'en-US'; Type = 'msi' }
            [pscustomobject]@{ Version = '153.8.0'; Architecture = 'x64'; Channel = 'Extended Support'; Language = 'en-US'; Type = 'msi' }
        )
        (Select-LatestCandidate -Candidates $candidates -Row (New-Row @{}) -Arch 'x64').Version | Should BeExactly '161.0.1'
    }
    It 'prefers an English or language-neutral build (Firefox has one per language)' {
        $candidates = @(
            [pscustomobject]@{ Version = '161.0.1'; Architecture = 'x64'; Channel = 'Current'; Language = 'fur'; Type = 'msi'; URI = 'https://x/fur/Firefox.msi' }
            [pscustomobject]@{ Version = '161.0.1'; Architecture = 'x64'; Channel = 'Current'; Language = 'en-GB'; Type = 'msi'; URI = 'https://x/en-GB/Firefox.msi' }
            [pscustomobject]@{ Version = '161.0.1'; Architecture = 'x64'; Channel = 'Current'; Language = 'en-US'; Type = 'msi'; URI = 'https://x/en-US/Firefox.msi' }
            [pscustomobject]@{ Version = '161.0.1'; Architecture = 'x64'; Channel = 'Current'; Language = 'dsb'; Type = 'msi'; URI = 'https://x/dsb/Firefox.msi' }
        )
        (Select-LatestCandidate -Candidates $candidates -Row (New-Row @{}) -Arch 'x64').URI | Should BeExactly 'https://x/en-US/Firefox.msi'
    }
    It 'prefers an installer to a portable archive of the same release (Notepad++)' {
        $base = 'https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.9.9.1'
        $candidates = @(
            [pscustomobject]@{ Version = '8.9.9.1'; Architecture = 'x64'; Type = 'zip'; URI = "$base/npp.8.9.9.1.portable.x64.zip" }
            [pscustomobject]@{ Version = '8.9.9.1'; Architecture = 'x64'; Type = '7z'; URI = "$base/npp.8.9.9.1.portable.x64.7z" }
            [pscustomobject]@{ Version = '8.9.9.1'; Architecture = 'x64'; Type = 'exe'; URI = "$base/npp.8.9.9.1.Installer.x64.exe" }
            [pscustomobject]@{ Version = '8.9.9.1'; Architecture = 'x64'; Type = 'msi'; URI = "$base/npp.8.9.9.1.Installer.x64.msi" }
        )
        (Select-LatestCandidate -Candidates $candidates -Row (New-Row @{}) -Arch 'x64').URI | Should Match 'Installer\.x64\.(exe|msi)$'
        (Select-LatestCandidate -Candidates $candidates -Row (New-Row @{ Type = 'zip' }) -Arch 'x64').URI | Should Match 'portable\.x64\.zip$'
    }
    It 'throws when results exist but none fit the architecture' {
        $candidates = @([pscustomobject]@{ Version = '1.0'; Architecture = 'x64' })
        { Select-LatestCandidate -Candidates $candidates -Row (New-Row @{ Architecture = 'arm64' }) -Arch 'x64' } |
            Should Throw 'none for architecture arm64'
    }
}

Describe 'Version helpers' {
    It 'Remove-PackageFixDate strips a Chocolatey date suffix only' {
        Remove-PackageFixDate '6.2.0.20260126' | Should BeExactly '6.2.0'
        Remove-PackageFixDate '1.2.3.4' | Should BeExactly '1.2.3.4'
    }
    It 'Select-WinGetRepoVersion ignores package subfolders when dotted versions exist' {
        Select-WinGetRepoVersion -FolderNames @('8', '9', '10.0.1', '10.0.2', 'v10.0.10', 'x86', '.validation') |
            Should BeExactly 'v10.0.10'
    }
    It 'Select-WinGetRepoVersion uses dotless versions when there are no dotted ones' {
        Select-WinGetRepoVersion -FolderNames @('22', '23') | Should BeExactly '23'
        Select-WinGetRepoVersion -FolderNames @('x64') | Should BeNullOrEmpty
    }
}

Describe 'Get-SkipReason' {
    It 'skips rows without a publisher' {
        Get-SkipReason (New-Row @{ AppName = 'Tool' }) | Should BeExactly 'Skipped: no publisher'
    }
    It 'skips publishers matching *lear*' {
        Get-SkipReason (New-Row @{ AppName = 'Tool'; Publisher = 'Contoso Clear' }) | Should BeExactly "Skipped: publisher 'Contoso Clear'"
    }
    It 'never skips rows mapped by hand' {
        Get-SkipReason (New-Row @{ AppName = 'Tool'; SourceId = 'owner/repo' }) | Should BeNullOrEmpty
    }
}

Describe 'Source selection' {
    It 'Get-IdBasedSources picks sources from the SourceId format' {
        (Get-IdBasedSources 'microsoft/terminal') -join ',' | Should BeExactly 'GitHub'
        (Get-IdBasedSources 'Google.Chrome') -join ',' | Should BeExactly 'WinGet,WinGetRepo'
        (Get-IdBasedSources 'vlc') -join ',' | Should BeExactly 'Chocolatey'
    }
    It 'Get-SourceOrder applies row Source, then -Sources, then automatic choice' {
        (Get-SourceOrder -Row (New-Row @{ Source = 'Scoop' }) -CommandLineSources 'GitHub') -join ',' | Should BeExactly 'Scoop'
        (Get-SourceOrder -Row (New-Row @{}) -CommandLineSources 'GitHub', 'Scoop') -join ',' | Should BeExactly 'GitHub,Scoop'
        (Get-SourceOrder -Row (New-Row @{ SourceId = 'a/b' })) -join ',' | Should BeExactly 'Evergreen,Nevergreen,GitHub'
        (Get-SourceOrder -Row (New-Row @{ WinGetId = 'A.B'; ChocolateyId = 'ab' })) -join ',' |
            Should BeExactly 'Evergreen,Nevergreen,WinGet,WinGetRepo,Chocolatey'
        (Get-SourceOrder -Row (New-Row @{})) -join ',' | Should BeExactly 'Evergreen,Nevergreen'
    }
    It 'Get-UsedSources ignores skipped rows and adds lookup sources' {
        $rows = @(
            New-Row @{ AppName = 'A'; Publisher = 'P'; Source = 'Scoop'; SourceId = 'git' }
            New-Row @{ AppName = 'B'; Publisher = 'P' }
            New-Row @{ AppName = 'C' }
        )
        (Get-UsedSources -Rows $rows -NoIdLookup $false) -join ',' | Should BeExactly 'Scoop,Evergreen,Nevergreen,WinGet,WinGetRepo'
        (Get-UsedSources -Rows $rows -NoIdLookup $true) -join ',' | Should BeExactly 'Scoop,Evergreen,Nevergreen'
    }
}

Describe 'Resolve-LatestVersion' {
    Mock -ModuleName AUP.Sources Invoke-SourceLookup { [pscustomobject]@{ Version = '1.2'; DownloadUrl = 'u1' } } -ParameterFilter { $Source -eq 'WinGet' }
    Mock -ModuleName AUP.Sources Invoke-SourceLookup { [pscustomobject]@{ Version = '1.10'; DownloadUrl = 'u2' } } -ParameterFilter { $Source -eq 'WinGetRepo' }
    Mock -ModuleName AUP.Sources Invoke-SourceLookup { throw 'boom' } -ParameterFilter { $Source -eq 'Chocolatey' }

    $row = New-Row @{ AppName = 'App'; Publisher = 'P' }
    $sources = 'WinGet', 'WinGetRepo', 'Chocolatey'

    It 'Highest returns the highest version and lists every candidate and error' {
        $result = Resolve-LatestVersion -Row $row -Arch 'x64' -Mode 'Highest' -CommandLineSources $sources
        $result.Version | Should BeExactly '1.10'
        $result.Source | Should BeExactly 'WinGetRepo'
        $result.Candidates | Should BeExactly 'WinGet=1.2; WinGetRepo=1.10'
        $result.Error | Should BeExactly 'Chocolatey: boom'
    }
    It 'FirstMatch stops at the first source that answers' {
        $result = Resolve-LatestVersion -Row $row -Arch 'x64' -Mode 'FirstMatch' -CommandLineSources $sources
        $result.Version | Should BeExactly '1.2'
        $result.Candidates | Should BeExactly 'WinGet=1.2'
    }
    It 'returns the errors when no source answers' {
        $result = Resolve-LatestVersion -Row $row -Arch 'x64' -Mode 'Highest' -CommandLineSources 'Chocolatey'
        $result.Version | Should BeNullOrEmpty
        $result.Error | Should BeExactly 'Chocolatey: boom'
    }
}

Describe 'Invoke-AppVersionCheck' {
    Mock -ModuleName AUP.Sources Write-AUPLog { }
    Mock -ModuleName AUP.Sources Resolve-LatestVersion {
        [pscustomobject]@{ Source = 'WinGet'; Version = '2.0'; DownloadUrl = 'u'; Candidates = 'WinGet=2.0'; Error = '' }
    }

    It 'returns a Skipped row without querying sources' {
        $result = Invoke-AppVersionCheck -Row (New-Row @{ AppName = 'Tool'; InstalledVersion = '1.0' })
        $result.Status | Should BeExactly 'Skipped'
        $result.Error | Should BeExactly 'Skipped: no publisher'
        Assert-MockCalled -ModuleName AUP.Sources Resolve-LatestVersion -Times 0 -Exactly
    }
    It 'sets the status from the installed and latest versions' {
        (Invoke-AppVersionCheck -Row (New-Row @{ AppName = 'A'; Publisher = 'P'; InstalledVersion = '1.0' })).Status | Should BeExactly 'UpdateAvailable'
        (Invoke-AppVersionCheck -Row (New-Row @{ AppName = 'A'; Publisher = 'P'; InstalledVersion = '2.0' })).Status | Should BeExactly 'UpToDate'
        (Invoke-AppVersionCheck -Row (New-Row @{ AppName = 'A'; Publisher = 'P' })).Status | Should BeExactly 'Unknown'
    }
    It 'returns nothing for rows without an AppName' {
        Invoke-AppVersionCheck -Row (New-Row @{ Publisher = 'P' }) | Should BeNullOrEmpty
    }
}

Describe 'ConvertFrom-WinGetSearchOutput' {
    It 'cuts the fixed-width table at the header positions and skips truncated ids' {
        $lines = @(
            'Name                Id                   Version  Source'
            '--------------------------------------------------------'
            'WinSCP              WinSCP.WinSCP        6.7.1    winget'
            'WinSCP Portable     WinSCP.Portable      6.7.1    winget'
            'Long name           Vendor.Truncat' + [char]0x2026 + '      1.0      winget'
        )
        $result = @(ConvertFrom-WinGetSearchOutput -Lines $lines)
        $result.Count | Should Be 2
        $result[0].Name | Should BeExactly 'WinSCP'
        $result[0].Id | Should BeExactly 'WinSCP.WinSCP'
        $result[1].Id | Should BeExactly 'WinSCP.Portable'
    }
    It 'returns nothing when there is no table' {
        @(ConvertFrom-WinGetSearchOutput -Lines @('No package found matching input criteria.')).Count | Should Be 0
    }
}

Describe 'Find-WinGetId' {
    It 'picks the exact name and rejects beta editions' {
        Mock -ModuleName AUP.Sources Search-WinGetByName {
            @(
                [pscustomobject]@{ Name = 'WinSCP Beta'; Id = 'WinSCP.WinSCP.Beta' }
                [pscustomobject]@{ Name = 'WinSCP'; Id = 'WinSCP.WinSCP' }
            )
        }
        $match = Find-WinGetId -Row (New-Row @{ AppName = 'WinSCP 6.3.4'; Publisher = 'Martin Prikryl' })
        $match.Id | Should BeExactly 'WinSCP.WinSCP'
        $match.Detail | Should BeExactly "winget search 'WinSCP': exact name 'WinSCP'"
    }
    It 'rejects ids pinned to another major version' {
        Mock -ModuleName AUP.Sources Search-WinGetByName {
            @(
                [pscustomobject]@{ Name = 'Microsoft Windows Desktop Runtime 9.0'; Id = 'Microsoft.DotNet.DesktopRuntime.9' }
                [pscustomobject]@{ Name = 'Microsoft Windows Desktop Runtime 8.0'; Id = 'Microsoft.DotNet.DesktopRuntime.8' }
            )
        }
        $match = Find-WinGetId -Row (New-Row @{ AppName = 'Microsoft Windows Desktop Runtime - 8.0.24 (x64)'; Publisher = 'Microsoft Corporation' })
        $match.Id | Should BeExactly 'Microsoft.DotNet.DesktopRuntime.8'
    }
    It 'takes the (en-US) package as the plain name, not another language edition (Firefox)' {
        Mock -ModuleName AUP.Sources Search-WinGetByName {
            @(
                [pscustomobject]@{ Name = 'Mozilla Firefox (id)'; Id = 'Mozilla.Firefox.id' }
                [pscustomobject]@{ Name = 'Mozilla Firefox (de)'; Id = 'Mozilla.Firefox.de' }
                [pscustomobject]@{ Name = 'Mozilla Firefox ESR (en-US)'; Id = 'Mozilla.Firefox.ESR' }
                [pscustomobject]@{ Name = 'Mozilla Firefox (en-US)'; Id = 'Mozilla.Firefox' }
                [pscustomobject]@{ Name = 'Mozilla Firefox (MSIX)'; Id = 'Mozilla.Firefox.MSIX' }
            )
        }
        $match = Find-WinGetId -Row (New-Row @{ AppName = 'Mozilla Firefox'; Publisher = 'Mozilla' })
        $match.Id | Should BeExactly 'Mozilla.Firefox'
        $match.Detail | Should Match "exact name 'Mozilla Firefox \(en-US\)'"
        (Find-WinGetId -Row (New-Row @{ AppName = 'Mozilla Firefox (de)'; Publisher = 'Mozilla' })).Id | Should BeExactly 'Mozilla.Firefox.de'
    }
    It 'does not take a locale edition as the only match' {
        Mock -ModuleName AUP.Sources Search-WinGetByName { @([pscustomobject]@{ Name = 'Mozilla Firefox (id)'; Id = 'Mozilla.Firefox.id' }) }
        Find-WinGetId -Row (New-Row @{ AppName = 'Mozilla Firefox'; Publisher = 'Mozilla' }) | Should BeNullOrEmpty
    }
    It 'returns null when nothing scores high enough' {
        Mock -ModuleName AUP.Sources Search-WinGetByName { @([pscustomobject]@{ Name = 'Something Else'; Id = 'Other.Thing' }) }
        Find-WinGetId -Row (New-Row @{ AppName = 'KeePass Password Safe 2.55'; Publisher = 'Dominik Reichl' }) | Should BeNullOrEmpty
    }
}

Describe 'Find-EvergreenName' {
    $catalog = @(
        [pscustomobject]@{ Name = 'GoogleChrome'; Application = 'Google Chrome' }
        [pscustomobject]@{ Name = '1Password7'; Application = '1Password 7' }
        [pscustomobject]@{ Name = 'VideoLanVlcPlayer'; Application = 'VideoLAN VLC Media Player' }
    )
    It 'matches with the publisher name prefixed' {
        (Find-EvergreenName -Row (New-Row @{ AppName = 'VLC media player'; Publisher = 'VideoLAN' }) -Catalog $catalog).Name |
            Should BeExactly 'VideoLanVlcPlayer'
    }
    It 'does not count a publisher that is just the start of the app name (Git is not GitHub CLI)' {
        $gitCatalog = @(
            [pscustomobject]@{ Name = 'GitHubCLI'; Application = 'GitHub CLI' }
            [pscustomobject]@{ Name = 'GitHubDesktop'; Application = 'GitHub Desktop' }
            [pscustomobject]@{ Name = 'GitForWindows'; Application = 'Git for Windows' }
            [pscustomobject]@{ Name = 'GitKraken'; Application = 'GitKraken' }
        )
        Find-EvergreenName -Row (New-Row @{ AppName = 'Git'; Publisher = 'The Git Development Community' }) -Catalog $gitCatalog | Should BeNullOrEmpty
        (Find-EvergreenName -Row (New-Row @{ AppName = 'Git for Windows'; Publisher = 'The Git Development Community' }) -Catalog $gitCatalog).Name |
            Should BeExactly 'GitForWindows'
    }
    It 'still matches an exact name when the publisher starts the name (Mozilla Firefox)' {
        $mozillaCatalog = @(
            [pscustomobject]@{ Name = 'MozillaThunderbird'; Application = 'Mozilla Thunderbird' }
            [pscustomobject]@{ Name = 'MozillaFirefox'; Application = 'Mozilla Firefox' }
        )
        (Find-EvergreenName -Row (New-Row @{ AppName = 'Mozilla Firefox'; Publisher = 'Mozilla' }) -Catalog $mozillaCatalog).Name | Should BeExactly 'MozillaFirefox'
    }
    It 'rejects entries with numbers the AppName lacks' {
        Find-EvergreenName -Row (New-Row @{ AppName = '1Password'; Publisher = 'AgileBits' }) -Catalog $catalog | Should BeNullOrEmpty
    }
}

Describe 'Automatic lookups' {
    Mock -ModuleName AUP.Sources Write-AUPLog { }

    It 'looks up Chocolatey ids automatically, only for apps nothing else matched' {
        Mock -ModuleName AUP.Sources Get-AUPWinGetPath { 'C:\winget.exe' }
        Mock -ModuleName AUP.Sources Find-WinGetId { if ($Row.AppName -eq 'Matched App') { [pscustomobject]@{ Id = 'Vendor.Matched'; Detail = 'exact' } } }
        Mock -ModuleName AUP.Sources Find-ChocolateyId { [pscustomobject]@{ Id = 'embrava-connect'; Detail = 'choco exact' } }
        $rows = @((New-Row @{ AppName = 'Matched App'; Publisher = 'Vendor' }), (New-Row @{ AppName = 'Embrava Connect 5.5.41'; Publisher = 'Embrava' }))
        Invoke-IdLookup -Rows $rows -UsedSources @() -Sources @()
        $rows[0].ChocolateyId | Should BeExactly ''
        $rows[1].ChocolateyId | Should BeExactly 'embrava-connect'
        Assert-MockCalled -ModuleName AUP.Sources Find-ChocolateyId -Times 1 -Exactly -Scope It
        (Get-SourceOrder -Row $rows[1] -CommandLineSources @()) -join ',' | Should BeExactly 'Evergreen,Nevergreen,Chocolatey'
    }
    It 'does not look up Chocolatey ids when -Sources names other sources only' {
        Mock -ModuleName AUP.Sources Get-AUPWinGetPath { '' }
        Mock -ModuleName AUP.Sources Find-ChocolateyId { [pscustomobject]@{ Id = 'x'; Detail = 'x' } }
        $rows = @(New-Row @{ AppName = 'Some Tool'; Publisher = 'Vendor' })
        Invoke-IdLookup -Rows $rows -UsedSources @('WinGet') -Sources @('WinGet')
        Assert-MockCalled -ModuleName AUP.Sources Find-ChocolateyId -Times 0 -Exactly -Scope It
    }
    It 'skips Evergreen for an app the name lookup found no match for, unless Evergreen is pinned' {
        Mock -ModuleName AUP.Sources Get-Command { $true } -ParameterFilter { $Name -eq 'Get-EvergreenApp' }
        function global:Get-EvergreenApp { param($Name) [pscustomobject]@{ Version = '9.9'; URI = 'https://x.test/a.msi'; Architecture = 'x64' } }
        try {
            Get-LatestFromEvergreen -Row (New-Row @{ AppName = 'RealVNC Viewer'; EvergreenMatch = 'No confident Evergreen match' }) -Arch 'x64' | Should BeNullOrEmpty
            (Get-LatestFromEvergreen -Row (New-Row @{ AppName = 'Pinned'; Source = 'Evergreen'; SourceId = 'Pinned'; EvergreenMatch = 'No confident Evergreen match' }) -Arch 'x64').Version | Should BeExactly '9.9'
            (Get-LatestFromEvergreen -Row (New-Row @{ AppName = 'No lookup ran' }) -Arch 'x64').Version | Should BeExactly '9.9'
        }
        finally { Remove-Item Function:\Get-EvergreenApp -ErrorAction SilentlyContinue }
    }
}
Describe 'Without the winget program (Windows Server 2022)' {
    Mock -ModuleName AUP.Sources Write-AUPLog { }
    It 'searches the winget package index instead' {
        Mock -ModuleName AUP.Sources Get-AUPWinGetPath { '' }
        Mock -ModuleName AUP.Sources Search-AUPWinGetIndex { @([pscustomobject]@{ Name = 'TortoiseSVN'; Id = 'TortoiseSVN.TortoiseSVN' }) }
        & (Get-Module AUP.Sources) { $script:WinGetSearchCache = @{} }
        $match = Find-WinGetId -Row (New-Row @{ AppName = 'TortoiseSVN 1.14.9.29743 (64 bit)'; Publisher = 'TortoiseSVN' })
        $match.Id | Should BeExactly 'TortoiseSVN.TortoiseSVN'
        $match.Detail | Should Match "^winget index search 'TortoiseSVN'"
    }
    It 'answers the WinGet source from the index, and refuses the Microsoft Store source with the reason' {
        Mock -ModuleName AUP.Sources Get-AUPWinGetPath { '' }
        Mock -ModuleName AUP.Sources Get-AUPWinGetIndexVersion { '3.0.24' }
        $hit = Get-LatestFromWinGet -Id 'VideoLAN.VLC'
        $hit.Version | Should BeExactly '3.0.24'
        $hit.DownloadUrl | Should BeExactly 'winget:winget/VideoLAN.VLC'
        { Get-LatestFromWinGet -Id '9WZDNCRFJ3PV' -Source 'msstore' } | Should Throw 'not available on Windows Server 2022'
    }
    It 'records on each app when neither winget nor its index is available' {
        Mock -ModuleName AUP.Sources Get-AUPWinGetPath { '' }
        Mock -ModuleName AUP.Sources Get-AUPWinGetIndex { throw 'cdn.winget.microsoft.com is blocked' }
        $rows = @(New-Row @{ AppName = 'Some Tool'; Publisher = 'Vendor' })
        Invoke-IdLookup -Rows $rows -UsedSources @('WinGet') -Sources @('WinGet')
        $rows[0].IdMatch | Should Match '^Lookup failed: no winget program, and the winget package index could not be loaded \(cdn\.winget\.microsoft\.com is blocked\)'
    }
}

Describe 'winget search failures' {
    Mock -ModuleName AUP.Sources Write-AUPLog { }
    $global:FakeWinget = Join-Path $TestDrive 'winget.cmd'
    It 'treats "no package found" as no candidates' {
        Set-Content -LiteralPath $global:FakeWinget -Value "@echo off`r`necho No package found matching input criteria.`r`nexit /b -1978335212"
        Mock -ModuleName AUP.Sources Get-AUPWinGetPath { $global:FakeWinget }
        @(& (Get-Module AUP.Sources) { Invoke-WinGetSearch -Name 'Nothing' }).Count | Should Be 0
    }
    It 'reports any other failure, and the ID lookup records it on the app instead of "no match"' {
        Set-Content -LiteralPath $global:FakeWinget -Value "@echo off`r`necho Failed when searching source: winget`r`necho An unexpected error occurred while executing the command:`r`necho 0x80072efd : The connection to the server could not be established`r`nexit /b -1978335217"
        Mock -ModuleName AUP.Sources Get-AUPWinGetPath { $global:FakeWinget }
        { & (Get-Module AUP.Sources) { Invoke-WinGetSearch -Name 'RealVNC' } } | Should Throw 'winget search failed (exit 0x8A15000F): 0x80072efd'
        & (Get-Module AUP.Sources) { $script:WinGetSearchCache = @{} }
        $rows = @(New-Row @{ AppName = 'RealVNC Viewer 7.18.3 64-bit'; Publisher = 'RealVNC' })
        Mock -ModuleName AUP.Sources Find-ChocolateyId { $null }
        Invoke-IdLookup -Rows $rows -UsedSources @('WinGet') -Sources @('WinGet')
        $rows[0].IdMatch | Should Match '^Lookup failed: winget search failed'
    }
    It 'treats 32-bit and 64-bit in a package id as architectures' {
        Mock -ModuleName AUP.Sources Search-WinGetByName {
            @([pscustomobject]@{ Name = 'Adobe Acrobat Reader DC MUI'; Id = 'Adobe.Acrobat.Reader.32-bit' })
        }
        Find-WinGetId -Row (New-Row @{ AppName = 'Adobe Acrobat Reader DC MUI (x64) 26.003'; Publisher = 'Adobe' }) | Should BeNullOrEmpty
        (Find-WinGetId -Row (New-Row @{ AppName = 'Adobe Acrobat Reader DC MUI (32-bit) 26.003'; Publisher = 'Adobe' })).Id | Should BeExactly 'Adobe.Acrobat.Reader.32-bit'
    }
}

Describe 'Connectivity check' {
    $port = Get-Random -Minimum 20000 -Maximum 40000
    $listener = New-Object Net.HttpListener; $listener.Prefixes.Add("http://localhost:$port/"); $listener.Start()
    $runspace = [runspacefactory]::CreateRunspace(); $runspace.Open(); $ps = [powershell]::Create(); $ps.Runspace = $runspace
    [void]$ps.AddScript({
        param($listener)
        while ($listener.IsListening) {
            try { $context = $listener.GetContext() } catch { break }
            $request = $context.Request; $response = $context.Response
            switch ($request.Url.AbsolutePath) {
                '/ok'      { $response.StatusCode = 200 }
                '/nohead'  { $response.StatusCode = $(if ($request.HttpMethod -eq 'HEAD') { 405 } else { 200 }) }
                '/proxy'   { $response.StatusCode = 407 }
                '/blocked' { $response.StatusCode = 403 }
                default    { $response.StatusCode = 404 }
            }
            $response.Close()
        }
    }).AddArgument($listener)
    [void]$ps.BeginInvoke()
    try {
        It 'calls a host reachable for any answer from the server, and explains the rest' {
            $ok = Test-AUPEndpoint -Url "http://localhost:$port/ok"
            $ok.Reachable | Should Be $true; $ok.Status | Should BeExactly 'HTTP 200'
            (Test-AUPEndpoint -Url "http://localhost:$port/nohead").Status | Should BeExactly 'HTTP 200'
            $proxy = Test-AUPEndpoint -Url "http://localhost:$port/proxy"
            $proxy.Reachable | Should Be $false; $proxy.Detail | Should Match 'proxy needs authentication'
            (Test-AUPEndpoint -Url "http://localhost:$port/blocked").Detail | Should Match 'refused'
            $dns = Test-AUPEndpoint -Url 'https://aup-connectivity-test.invalid/' -TimeoutSec 10
            $dns.Reachable | Should Be $false; $dns.Detail | Should Match 'DNS cannot resolve'
        }
        It 'adds the download hosts of the catalog apps, once each' {
            Mock -ModuleName AUP.Sources Test-AUPEndpoint { [pscustomobject]@{ Reachable = $true; Status = 'HTTP 200'; Detail = 'OK'; Issuer = ''; Proxy = ''; Seconds = 0 } }
            $catalog = [pscustomobject]@{ Apps = @(
                [pscustomobject]@{ AppName = 'A'; State = [pscustomobject]@{ DownloadUrl = 'https://dl.vendor.test/a.msi' }; Lookup = [pscustomobject]@{ WebUrl = '' } }
                [pscustomobject]@{ AppName = 'B'; State = [pscustomobject]@{ DownloadUrl = 'https://dl.vendor.test/b.msi' }; Lookup = [pscustomobject]@{ WebUrl = 'https://www.other.test/downloads' } }
                [pscustomobject]@{ AppName = 'C'; State = [pscustomobject]@{ DownloadUrl = 'winget:winget/Vendor.C' }; Lookup = [pscustomobject]@{ WebUrl = '' } }) }
            $result = Test-AUPConnectivity -Catalog $catalog
            @($result.Rows | Where-Object Area -eq 'Downloads (from the catalog)').Host -join ',' | Should BeExactly 'dl.vendor.test,www.other.test'
            @($result.Rows | Where-Object Result -eq 'OK').Count | Should Be $result.Rows.Count
        }
    }
    finally { $listener.Stop(); $listener.Close(); $ps.Dispose(); $runspace.Dispose() }
}
Describe 'Find-ChocolateyId' {
    It 'prefers the exact package and rejects portable variants' {
        Mock -ModuleName AUP.Sources Invoke-ChocolateyFeed {
            @(
                [pscustomobject]@{ Id = 'keepass.portable'; Title = 'KeePass Password Safe (Portable)'; Version = '2.58'; Authors = 'Dominik Reichl' }
                [pscustomobject]@{ Id = 'keepass'; Title = 'KeePass Password Safe'; Version = '2.58'; Authors = 'Dominik Reichl' }
            )
        }
        (Find-ChocolateyId -Row (New-Row @{ AppName = 'KeePass Password Safe 2.55'; Publisher = 'Dominik Reichl' })).Id |
            Should BeExactly 'keepass'
    }
}
