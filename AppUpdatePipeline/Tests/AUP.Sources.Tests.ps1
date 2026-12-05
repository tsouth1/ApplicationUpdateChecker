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
