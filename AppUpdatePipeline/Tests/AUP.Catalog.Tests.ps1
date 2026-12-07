# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
foreach ($name in 'AUP.Core', 'AUP.Sources', 'AUP.Download', 'AUP.Security', 'AUP.Analysis', 'AUP.Package', 'AUP.ConfigMgr', 'AUP.Catalog') {
    Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force
}
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

function New-UtcTime([int]$Year, [int]$Month, [int]$Day) {
    New-Object DateTime($Year, $Month, $Day, 0, 0, 0, [DateTimeKind]::Utc)
}

function New-TestCatalog {
    # An empty catalog in a fresh folder under TestDrive
    $path = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    Get-AUPCatalog -DataPath $path
}

function New-InputRow([hashtable]$Values) {
    $row = [ordered]@{ AppName = ''; Publisher = ''; InstalledVersion = ''; Source = ''; SourceId = '' }
    foreach ($key in $Values.Keys) { $row[$key] = $Values[$key] }
    [pscustomobject]$row
}

Describe 'Ids and records' {
    It 'New-AUPAppId makes a slug and keeps ids unique' {
        New-AUPAppId -AppName 'Notepad++ (64-bit)' -ExistingIds @() | Should BeExactly 'notepad-64-bit'
        New-AUPAppId -AppName '7-Zip' -ExistingIds @('7-zip', '7-zip-2') | Should BeExactly '7-zip-3'
        New-AUPAppId -AppName '+++' -ExistingIds @() | Should BeExactly 'app'
    }
    It 'ConvertTo-AUPAppRecord fills missing fields with defaults and drops unknown ones' {
        $old = [pscustomobject]@{ Id = 'a'; AppName = 'A'; Unknown = 1; State = [pscustomobject]@{ LatestVersion = '2.0' } }
        $record = ConvertTo-AUPAppRecord $old
        $record.State.LatestVersion | Should BeExactly '2.0'
        $record.State.DownloadedVersion | Should BeExactly ''
        $record.Enabled | Should Be $true
        $record.Lookup.WinGetId | Should BeExactly ''
        $record.PSObject.Properties['Unknown'] | Should BeNullOrEmpty
    }
}

Describe 'Catalog storage' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }

    It 'saves and loads a catalog with a single app as a list' {
        $catalog = New-TestCatalog
        $catalog.Apps.Add((New-AUPAppRecord -Id 'one' -AppName 'One'))
        Save-AUPCatalog $catalog

        $loaded = Get-AUPCatalog -DataPath $catalog.DataPath
        $loaded.Apps.Count | Should Be 1
        $loaded.Apps[0].Id | Should BeExactly 'one'
        (Get-Content $catalog.Path -Raw) | Should Match '"Apps":\s*\['
    }
    It 'keeps the previous file as catalog.json.bak' {
        $catalog = New-TestCatalog
        Save-AUPCatalog $catalog
        $catalog.Apps.Add((New-AUPAppRecord -Id 'two' -AppName 'Two'))
        Save-AUPCatalog $catalog
        $backup = Get-Content "$($catalog.Path).bak" -Raw | ConvertFrom-Json
        @($backup.Apps).Count | Should Be 0
    }
    It 'refuses to load a damaged catalog and leaves it in place' {
        $catalog = New-TestCatalog
        New-Item -ItemType Directory -Force -Path $catalog.DataPath | Out-Null
        Set-Content -Path $catalog.Path -Value '{ not json'
        { Get-AUPCatalog -DataPath $catalog.DataPath } | Should Throw 'not valid JSON'
        Get-Content $catalog.Path -Raw | Should Match 'not json'
    }
    It 'refuses a catalog from a newer schema' {
        $catalog = New-TestCatalog
        New-Item -ItemType Directory -Force -Path $catalog.DataPath | Out-Null
        Set-Content -Path $catalog.Path -Value '{ "SchemaVersion": 99, "Apps": [] }'
        { Get-AUPCatalog -DataPath $catalog.DataPath } | Should Throw 'schema 99'
    }
}

Describe 'Import-AUPCatalogRows' {
    It 'adds new apps with their lookup fields and deployed version' {
        $catalog = New-TestCatalog
        $summary = Import-AUPCatalogRows -Catalog $catalog -Rows @(
            New-InputRow @{ AppName = '7-Zip'; Publisher = 'Igor Pavlov'; InstalledVersion = '24.08'; Source = 'WinGetRepo'; SourceId = '7zip.7zip' }
        )
        $summary.Added | Should Be 1
        $app = $catalog.Apps[0]
        $app.Id | Should BeExactly '7-zip'
        $app.ConfigMgr.DeployedVersion | Should BeExactly '24.08'
        $app.Lookup.Source | Should BeExactly 'WinGetRepo'
        $app.Lookup.SourceId | Should BeExactly '7zip.7zip'
    }
    It 'never clears existing values with blank ones' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'A'; Publisher = 'P'; SourceId = 'x/y' }))
        $summary = Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'A' })
        $summary.Unchanged | Should Be 1
        $catalog.Apps[0].Publisher | Should BeExactly 'P'
        $catalog.Apps[0].Lookup.SourceId | Should BeExactly 'x/y'
    }
    It 'matches ConfigMgr rows on the application name and records it' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'Git'; InstalledVersion = '2.40' }) -Origin ConfigMgr)
        $catalog.Apps[0].ConfigMgr.ApplicationName | Should BeExactly 'Git'
        $summary = Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'Git'; InstalledVersion = '2.41' }) -Origin ConfigMgr
        $summary.Updated | Should Be 1
        $catalog.Apps.Count | Should Be 1
        $catalog.Apps[0].ConfigMgr.DeployedVersion | Should BeExactly '2.41'
    }
    It 'matches on the Id column, so a renamed app in an export stays the same record' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'Old Name' }))
        $row = New-InputRow @{ AppName = 'New Name' }
        $row | Add-Member -NotePropertyName Id -NotePropertyValue 'old-name'
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @($row))
        $catalog.Apps.Count | Should Be 1
    }
    It 'reads report CSVs but does not import their Source column' {
        $catalog = New-TestCatalog
        $reportRow = [pscustomobject]@{ Application = 'WinSCP 6.3.4'; Publisher = 'Martin Prikryl'; InstalledVersion = '6.3.4'
            Source = 'WinGetRepo'; WinGetId = 'WinSCP.WinSCP'; Status = 'UpdateAvailable' }
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @($reportRow))
        $catalog.Apps[0].AppName | Should BeExactly 'WinSCP 6.3.4'
        $catalog.Apps[0].Lookup.Source | Should BeExactly ''
        $catalog.Apps[0].Lookup.WinGetId | Should BeExactly 'WinSCP.WinSCP'
    }
    It 'reads the Enabled column' {
        $catalog = New-TestCatalog
        $row = New-InputRow @{ AppName = 'A' }
        $row | Add-Member -NotePropertyName Enabled -NotePropertyValue 'False'
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @($row))
        $catalog.Apps[0].Enabled | Should Be $false
    }
    It 'recomputes the status when the deployed version changes' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'A'; InstalledVersion = '1.0' }))
        $catalog.Apps[0].State.LatestVersion = '2.0'
        $catalog.Apps[0].State.Status = 'UpdateAvailable'
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'A'; InstalledVersion = '2.0' }))
        $catalog.Apps[0].State.Status | Should BeExactly 'UpToDate'
    }
    It 'writes Added and Import entries to the audit log' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'A' }) -Label 'apps.csv')
        $log = @(Get-AUPAuditLog -DataPath $catalog.DataPath)
        $log[0].Action | Should BeExactly 'Added'
        $log[0].AppId | Should BeExactly 'a'
        $log[1].Detail | Should BeExactly 'Csv apps.csv: 1 added, 0 updated, 0 unchanged'
    }
}

Describe 'Set-AUPCatalogApp and Remove-AUPCatalogApp' {
    It 'changes only the given fields and marks hand-set ids' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'A'; Publisher = 'P' }))
        $catalog.Apps[0].Lookup.IdMatch = 'No confident WinGet match'

        [void](Set-AUPCatalogApp -Catalog $catalog -Id 'a' -WinGetId 'Vendor.App' -Enabled $false)
        $app = $catalog.Apps[0]
        $app.Lookup.WinGetId | Should BeExactly 'Vendor.App'
        $app.Lookup.IdMatch | Should BeExactly 'Set by hand'
        $app.Enabled | Should Be $false
        $app.Publisher | Should BeExactly 'P'
        (Get-AUPAuditLog -DataPath $catalog.DataPath -Last 1).Detail | Should BeExactly 'Enabled=False; WinGetId=Vendor.App'
    }
    It 'throws for an unknown id' {
        $catalog = New-TestCatalog
        { Set-AUPCatalogApp -Catalog $catalog -Id 'nope' -Enabled $true } | Should Throw "No app with Id 'nope'"
    }
    It 'removes an app' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @((New-InputRow @{ AppName = 'A' }), (New-InputRow @{ AppName = 'B' })))
        Remove-AUPCatalogApp -Catalog $catalog -Id 'a'
        ($catalog.Apps | ForEach-Object { $_.Id }) -join ',' | Should BeExactly 'b'
    }
}

Describe 'Export-AUPCatalogCsv' {
    It 'writes a CSV that imports back without changes' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(
            New-InputRow @{ AppName = 'A'; Publisher = 'P'; InstalledVersion = '1.0'; Source = 'GitHub'; SourceId = 'a/b' }
            New-InputRow @{ AppName = 'B'; Publisher = 'Q' }
        ))
        $path = Join-Path $catalog.DataPath 'export.csv'
        Export-AUPCatalogCsv -Catalog $catalog -Path $path
        $summary = Import-AUPCatalogRows -Catalog $catalog -Rows @(Import-Csv $path)
        $summary.Unchanged | Should Be 2
        (Import-Csv $path)[0].SourceId | Should BeExactly 'a/b'
    }
}

Describe 'Update-AUPAppCheckState' {
    It 'records when a new latest version first appeared' {
        $app = New-AUPAppRecord -Id 'a' -AppName 'A'
        $result = [pscustomobject]@{ Status = 'UpdateAvailable'; LatestVersion = '2.0'; Source = 'WinGet'; DownloadUrl = 'u'; Candidates = 'WinGet=2.0'; Error = '' }

        Update-AUPAppCheckState -App $app -Result $result -Now (New-UtcTime 2026 1 1) | Should Be $true
        $app.State.LatestFirstSeen | Should BeExactly '2026-01-01T00:00:00Z'

        Update-AUPAppCheckState -App $app -Result $result -Now (New-UtcTime 2026 1 5) | Should Be $false
        $app.State.LatestFirstSeen | Should BeExactly '2026-01-01T00:00:00Z'
        $app.State.LastChecked | Should BeExactly '2026-01-05T00:00:00Z'
    }
    It 'keeps the last version found when a check finds none' {
        $app = New-AUPAppRecord -Id 'a' -AppName 'A'
        $app.State.LatestVersion = '2.0'
        $result = [pscustomobject]@{ Status = 'NoSourceFound'; LatestVersion = $null; Source = $null; DownloadUrl = $null; Candidates = ''; Error = 'WinGet: offline' }
        Update-AUPAppCheckState -App $app -Result $result | Should Be $false
        $app.State.LatestVersion | Should BeExactly '2.0'
        $app.State.Status | Should BeExactly 'NoSourceFound'
        $app.State.LastError | Should BeExactly 'WinGet: offline'
    }
}

Describe 'Get-AUPCatalogStatus' {
    Mock -ModuleName AUP.Catalog Get-AUPUtcNow { New-Object DateTime(2026, 3, 1, 0, 0, 0, [DateTimeKind]::Utc) }

    $catalog = New-TestCatalog
    foreach ($id in 'old', 'new', 'own', 'current') { $catalog.Apps.Add((New-AUPAppRecord -Id $id -AppName $id)) }
    foreach ($app in $catalog.Apps) { $app.State.Status = 'UpdateAvailable' }
    $catalog.Apps[0].State.LatestFirstSeen = '2026-01-01T00:00:00Z'
    $catalog.Apps[1].State.LatestFirstSeen = '2026-02-20T00:00:00Z'
    $catalog.Apps[2].State.LatestFirstSeen = '2026-02-20T00:00:00Z'
    $catalog.Apps[2].ReviewEveryDays = 7
    $catalog.Apps[3].State.Status = 'UpToDate'
    $catalog.Apps[3].State.LatestFirstSeen = '2026-01-01T00:00:00Z'

    $status = @(Get-AUPCatalogStatus -Catalog $catalog -ReviewEveryDays 30)

    It 'counts the days an update has been pending' {
        $status[0].DaysPending | Should Be 59
        $status[1].DaysPending | Should Be 9
    }
    It 'flags overdue apps using the app value before the default' {
        ($status | ForEach-Object { "$($_.Id)=$($_.Overdue)" }) -join ',' | Should BeExactly 'old=True,new=False,own=True,current=False'
    }
}

Describe 'Invoke-AUPCatalogCheck' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }
    Mock -ModuleName AUP.Catalog Initialize-Prerequisites { }
    Mock -ModuleName AUP.Catalog Invoke-IdLookup { foreach ($row in $Rows) { if (-not $row.SourceId) { $row.WinGetId = 'Found.Id'; $row.IdMatch = 'test match' } } }
    Mock -ModuleName AUP.Catalog Invoke-AppVersionCheck {
        [pscustomobject]@{ Application = $Row.AppName; Status = 'UpdateAvailable'; LatestVersion = '9.0'; Source = 'WinGet'
            Candidates = 'WinGet=9.0'; DownloadUrl = 'winget:winget/Found.Id'; Error = '' }
    }

    $catalog = New-TestCatalog
    [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(
        New-InputRow @{ AppName = 'Mapped'; Publisher = 'P'; InstalledVersion = '1.0'; SourceId = 'a/b' }
        New-InputRow @{ AppName = 'Unmapped'; Publisher = 'P'; InstalledVersion = '1.0' }
        New-InputRow @{ AppName = 'Disabled'; Publisher = 'P'; InstalledVersion = '1.0' }
    ))
    $catalog.Apps[2].Enabled = $false

    $check = Invoke-AUPCatalogCheck -Catalog $catalog -ReportDirectory (Join-Path $catalog.DataPath 'Reports')

    It 'checks enabled apps only' {
        $check.Results.Count | Should Be 2
        Assert-MockCalled -ModuleName AUP.Catalog Invoke-AppVersionCheck -Times 2 -Exactly
    }
    It 'stores the automatic id lookup in the saved catalog' {
        $saved = Get-AUPCatalog -DataPath $catalog.DataPath
        ($saved.Apps | Where-Object Id -eq 'unmapped').Lookup.WinGetId | Should BeExactly 'Found.Id'
        ($saved.Apps | Where-Object Id -eq 'mapped').Lookup.WinGetId | Should BeExactly ''
    }
    It 'stores the check result in the saved catalog' {
        $saved = Get-AUPCatalog -DataPath $catalog.DataPath
        $app = $saved.Apps | Where-Object Id -eq 'mapped'
        $app.State.LatestVersion | Should BeExactly '9.0'
        $app.State.Status | Should BeExactly 'UpdateAvailable'
        ($saved.Apps | Where-Object Id -eq 'disabled').State.LatestVersion | Should BeExactly ''
    }
    It 'writes the reports and a NewVersion audit entry per app' {
        Test-Path $check.Report.StatusCsv | Should Be $true
        @(Get-AUPAuditLog -DataPath $catalog.DataPath | Where-Object Action -eq 'NewVersion').Count | Should Be 2
    }
    It 'writes a CheckResult audit entry per app on the first check, and none when nothing changed' {
        $results = @(Get-AUPAuditLog -DataPath $catalog.DataPath | Where-Object Action -eq 'CheckResult')
        $results.Count | Should Be 2
        ($results | Where-Object AppId -eq 'mapped').Detail | Should BeExactly 'UpdateAvailable (first check): deployed 1.0, latest 9.0 from WinGet'
        [void](Invoke-AUPCatalogCheck -Catalog $catalog -NoIdLookup)
        @(Get-AUPAuditLog -DataPath $catalog.DataPath | Where-Object Action -eq 'CheckResult').Count | Should Be 2
    }
    It 'Get-AUPCheckAuditDetail names the old status and the error when the result changes' {
        $app = New-AUPAppRecord -Id 'z' -AppName '7-Zip 25.00 (x64 edition)'
        $app.ConfigMgr.DeployedVersion = '25.00'
        $app.State.Status = 'NoSourceFound'; $app.State.LastError = 'Nevergreen: Unknown application name'
        $detail = & (Get-Module AUP.Catalog) { param($a) Get-AUPCheckAuditDetail -App $a -PreviousStatus 'UpdateAvailable' -PreviousError '' } $app
        $detail | Should BeExactly 'NoSourceFound (was UpdateAvailable): deployed 25.00; Nevergreen: Unknown application name'
        (& (Get-Module AUP.Catalog) { param($a) Get-AUPCheckAuditDetail -App $a -PreviousStatus 'NoSourceFound' -PreviousError 'Nevergreen: Unknown application name' } $app) | Should BeExactly ''
    }
    It 'limits the check to -AppName' {
        $again = Invoke-AUPCatalogCheck -Catalog $catalog -AppName 'unm*' -NoIdLookup
        $again.Results.Count | Should Be 1
    }
}

Describe 'Invoke-AUPCatalogDownload' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }
    Mock -ModuleName AUP.Catalog Save-AppInstaller {
        $folder = Join-Path $OutputDirectory "$($Row.Application)_$($Row.LatestVersion)"
        New-Item -ItemType Directory -Force -Path $folder | Out-Null
        $file = Join-Path $folder 'setup.msi'
        Set-Content -Path $file -Value 'x'
        [pscustomobject]@{ Application = $Row.Application; Version = $Row.LatestVersion; Folder = $folder; Method = 'WinGetManifest'
            File = $file; HashChecked = $true; Status = 'Downloaded'; Error = '' }
    }

    $catalog = New-TestCatalog
    foreach ($name in 'Update', 'Current', 'Unchecked') { $catalog.Apps.Add((New-AUPAppRecord -Id $name.ToLower() -AppName $name)) }
    $catalog.Apps[0].State.Status = 'UpdateAvailable'; $catalog.Apps[0].State.LatestVersion = '2.0'
    $catalog.Apps[1].State.Status = 'UpToDate'; $catalog.Apps[1].State.LatestVersion = '1.0'
    $out = Join-Path $catalog.DataPath 'Downloads'

    It 'downloads apps with an update and records the file' {
        $results = @(Invoke-AUPCatalogDownload -Catalog $catalog -OutputDirectory $out)
        $results.Count | Should Be 1
        $state = (Get-AUPCatalog -DataPath $catalog.DataPath).Apps[0].State
        $state.DownloadedVersion | Should BeExactly '2.0'
        $state.DownloadHashChecked | Should Be $true
        Test-Path $state.DownloadedFile | Should Be $true
    }
    It 'skips an update that is already downloaded unless -Force' {
        @(Get-AUPDownloadCandidates -Catalog $catalog).Count | Should Be 0
        @(Get-AUPDownloadCandidates -Catalog $catalog -Force).Count | Should Be 1
    }
    It 'downloads a named app even when it is up to date' {
        (@(Get-AUPDownloadCandidates -Catalog $catalog -AppName 'current') | ForEach-Object { $_.Id }) -join ',' | Should BeExactly 'current'
        @(Get-AUPDownloadCandidates -Catalog $catalog -AppName 'unchecked').Count | Should Be 0
    }
    It 'records a failed download without changing the downloaded version' {
        $app = $catalog.Apps[0]
        Update-AUPAppDownloadState -App $app -Result ([pscustomobject]@{ Status = 'Failed'; Version = '3.0'; Folder = 'x'; Error = 'Direct: 404' })
        $app.State.DownloadedVersion | Should BeExactly '2.0'
        $app.State.DownloadError | Should BeExactly 'Direct: 404'
    }
    It 'keeps the apps it finished when a run stops partway, and the next run does only the rest' {
        $resume = New-TestCatalog
        foreach ($name in 'First', 'Second', 'Third') {
            $record = New-AUPAppRecord -Id $name.ToLower() -AppName $name
            $record.State.Status = 'UpdateAvailable'; $record.State.LatestVersion = '5.0'
            $resume.Apps.Add($record)
        }
        Save-AUPCatalog $resume
        # The run stops at the second app (a crash or a killed process, not a per-app failure)
        $global:StopAt = 'Second'
        Mock -ModuleName AUP.Catalog Save-AppInstaller -ParameterFilter { $Row.Application -eq $global:StopAt } { throw 'run stopped' }
        { Invoke-AUPCatalogDownload -Catalog (Get-AUPCatalog -DataPath $resume.DataPath) -OutputDirectory (Join-Path $resume.DataPath 'Downloads') } | Should Throw 'run stopped'

        $saved = Get-AUPCatalog -DataPath $resume.DataPath
        ($saved.Apps | Where-Object Id -eq 'first').State.DownloadedVersion | Should BeExactly '5.0'
        (@(Get-AUPDownloadCandidates -Catalog $saved) | ForEach-Object { $_.Id }) -join ',' | Should BeExactly 'second,third'

        $global:StopAt = 'none'
        $again = @(Invoke-AUPCatalogDownload -Catalog $saved -OutputDirectory (Join-Path $resume.DataPath 'Downloads'))
        ($again | ForEach-Object { $_.Application }) -join ',' | Should BeExactly 'Second,Third'
    }
}

Describe 'Web source fields' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }
    It 'imports the Web settings from a CSV and exports them again' {
        $catalog = New-TestCatalog
        $rows = @([pscustomobject]@{ AppName = 'Vendor Tool'; Publisher = 'Vendor'; InstalledVersion = '1.0'; Source = 'Web'
            WebUrl = 'https://vendor.test/downloads'; WebVersionPattern = 'Version (\d+(\.\d+)+)'; WebUrlTemplate = 'https://vendor.test/dl/tool-{version}.msi' })
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows $rows)
        $app = $catalog.Apps[0]
        $app.Lookup.Source | Should BeExactly 'Web'
        $app.Lookup.WebUrlTemplate | Should BeExactly 'https://vendor.test/dl/tool-{version}.msi'
        (ConvertTo-AUPCheckRow $app).WebVersionPattern | Should BeExactly 'Version (\d+(\.\d+)+)'
        $csv = Join-Path $TestDrive 'web-export.csv'
        Export-AUPCatalogCsv -Catalog $catalog -Path $csv
        (Import-Csv $csv)[0].WebUrl | Should BeExactly 'https://vendor.test/downloads'
    }
    It 'warns on import about Web settings that will fail' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @([pscustomobject]@{ AppName = 'Old Tool'; Publisher = 'X'; WebUrl = 'http://vendor.test/latest' }))
        Assert-MockCalled -ModuleName AUP.Catalog Write-AUPLog -ParameterFilter { $Message -match 'Old Tool: Web source settings will fail until fixed: WebUrl must be an https' }
    }
    It 'refuses Web settings that would fail, and keeps the old ones' {
        $catalog = New-TestCatalog
        $catalog.Apps.Add((New-AUPAppRecord -Id 'tool' -AppName 'Tool'))
        Mock -ModuleName AUP.Catalog Write-AUPAudit { }
        [void](Set-AUPCatalogApp -Catalog $catalog -Id 'tool' -WebUrl 'https://vendor.test/a.msi' -WebVersion '2.0')
        { Set-AUPCatalogApp -Catalog $catalog -Id 'tool' -WebUrl 'http://vendor.test/a.msi' } | Should Throw 'WebUrl must be an https'
        { Set-AUPCatalogApp -Catalog $catalog -Id 'tool' -WebVersion '' -WebLinkPattern 'href="([^"]+)"' } | Should Throw 'needs WebVersionPattern'
        $catalog.Apps[0].Lookup.WebUrl | Should BeExactly 'https://vendor.test/a.msi'
        $catalog.Apps[0].Lookup.WebVersion | Should BeExactly '2.0'
        [void](Set-AUPCatalogApp -Catalog $catalog -Id 'tool' -WebUrl '' -WebVersion '')
        $catalog.Apps[0].Lookup.WebUrl | Should BeExactly ''
    }
    It 'loads an older catalog without Web fields' {
        $old = [pscustomobject]@{ Id = 'legacy'; AppName = 'Legacy'; Lookup = [pscustomobject]@{ Source = 'WinGet'; SourceId = 'Legacy.App' } }
        $record = ConvertTo-AUPAppRecord -InputObject $old
        $record.Lookup.SourceId | Should BeExactly 'Legacy.App'
        $record.Lookup.WebUrl | Should BeExactly ''
    }
}
Describe 'Settings' {
    It 'returns defaults with folders inside the data folder' {
        $data = Join-Path $TestDrive 'settings1'
        $settings = Get-AUPSettings -DataPath $data
        $settings.SearchMode | Should BeExactly 'FirstMatch'
        $settings.ReviewEveryDays | Should Be 30
        $settings.DownloadRoot | Should BeExactly (Join-Path ([IO.Path]::GetFullPath($data)) 'Downloads')
        @($settings.Sources).Count | Should Be 0
    }
    It 'saves changes and keeps default folders relative' {
        $data = Join-Path $TestDrive 'settings2'
        $settings = Get-AUPSettings -DataPath $data
        $settings.SiteCode = 'PS1'
        $settings.Sources = @('WinGet', 'GitHub')
        Save-AUPSettings $settings

        $raw = Get-Content (Join-Path $data 'settings.json') -Raw | ConvertFrom-Json
        $raw.DownloadRoot | Should BeExactly ''
        $reloaded = Get-AUPSettings -DataPath $data
        $reloaded.SiteCode | Should BeExactly 'PS1'
        (@($reloaded.Sources) -join ',') | Should BeExactly 'WinGet,GitHub'
    }
    It 'refuses damaged settings' {
        $data = Join-Path $TestDrive 'settings3'
        New-Item -ItemType Directory -Force -Path $data | Out-Null
        Set-Content -Path (Join-Path $data 'settings.json') -Value '{ bad'
        { Get-AUPSettings -DataPath $data } | Should Throw 'settings.json is not valid JSON'
    }
    It 'puts packages in the data folder unless PackageRoot is set' {
        $data = Join-Path $TestDrive 'settings4'
        $settings = Get-AUPSettings -DataPath $data
        $settings.PackageRoot | Should BeExactly (Join-Path ([IO.Path]::GetFullPath($data)) 'Packages')
        Save-AUPSettings $settings
        (Get-Content (Join-Path $data 'settings.json') -Raw | ConvertFrom-Json).PackageRoot | Should BeExactly ''
    }
}

function New-DownloadedApp {
    # A catalog app with an update downloaded to -File
    param($Catalog, [string]$Id, [string]$AppName, [string]$File, [string]$Version = '2.0')
    $app = New-AUPAppRecord -Id $Id -AppName $AppName -Publisher 'Test'
    $app.ConfigMgr.DeployedVersion = '1.0'
    $app.State.Status = 'UpdateAvailable'
    $app.State.LatestVersion = $Version
    $app.State.DownloadedVersion = $Version
    $app.State.DownloadedFile = $File
    $Catalog.Apps.Add($app)
    return $app
}

# Global: mock bodies run inside the module, where functions of this file are not visible
function global:New-ScanResult([string]$File, [string]$Status, [string]$Signer, [string]$Sha256 = 'AA', [string]$TrustedSigner, $Override) {
    $signature = [pscustomobject]@{ Status = $Status; StatusMessage = ''; Signer = $Signer; Thumbprint = 'T' }
    $verdict = Get-AUPScanVerdict -Signature $signature -Sha256 $Sha256 -TrustedSigner $TrustedSigner -Override $Override
    [pscustomobject]@{ File = $File; Sha256 = $Sha256; Signature = $signature; Verdict = $verdict.Verdict; Reason = $verdict.Reason }
}

Describe 'Recipes' {
    It 'new records have empty recipe, security and approval sections' {
        $record = New-AUPAppRecord -Id 'a' -AppName 'A'
        $record.Recipe.Format | Should BeExactly 'Auto'
        ,$record.Recipe.CloseProcesses | Should BeOfType [array]
        $record.Security.Verdict | Should BeExactly ''
        $record.Approvals.SwitchesConfirmed | Should Be $false
        $record.Analysis | Should BeNullOrEmpty
    }
    It 'keeps one-item lists as lists through a save and load' {
        $catalog = New-TestCatalog
        $catalog.Apps.Add((New-AUPAppRecord -Id 'a' -AppName 'A'))
        [void](Set-AUPAppRecipe -Catalog $catalog -Id 'a' -CloseProcesses 'app.exe' -InstallArgs '/S')
        Save-AUPCatalog $catalog
        $loaded = (Get-AUPCatalog -DataPath $catalog.DataPath).Apps[0]
        ,$loaded.Recipe.CloseProcesses | Should BeOfType [array]
        $loaded.Recipe.CloseProcesses[0] | Should BeExactly 'app.exe'
        $loaded.Recipe.InstallArgs | Should BeExactly '/S'
        (Get-AUPAuditLog -DataPath $catalog.DataPath -AppId 'a' -Last 1).Action | Should BeExactly 'RecipeEdit'
    }
    It 'imports and exports the recipe columns' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(
            New-InputRow @{ AppName = 'A'; Format = 'psadt'; InstallArgs = '/S'; CloseProcesses = 'a.exe;b' }
        ))
        $app = $catalog.Apps[0]
        $app.Recipe.Format | Should BeExactly 'PSADT'
        ($app.Recipe.CloseProcesses -join ',') | Should BeExactly 'a.exe,b'
        $path = Join-Path $catalog.DataPath 'export.csv'
        Export-AUPCatalogCsv -Catalog $catalog -Path $path
        $row = (Import-Csv $path)[0]
        $row.Format | Should BeExactly 'PSADT'
        $row.CloseProcesses | Should BeExactly 'a.exe;b'
        (Import-AUPCatalogRows -Catalog $catalog -Rows @(Import-Csv $path)).Unchanged | Should Be 1
    }
    It 'stores PSADT (no-config) and transforms from Set-AUPAppRecipe and the CSV columns' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(
            New-InputRow @{ AppName = 'A'; Format = 'PSADT (no-config)'; Transforms = 'Transforms\a.mst;\\srv\share\b.mst' }
        ))
        $app = $catalog.Apps[0]
        $app.Recipe.Format | Should BeExactly 'PSADTNoConfig'
        ($app.Recipe.Transforms -join '|') | Should BeExactly 'Transforms\a.mst|\\srv\share\b.mst'
        $path = Join-Path $catalog.DataPath 'export-mst.csv'
        Export-AUPCatalogCsv -Catalog $catalog -Path $path
        (Import-Csv $path)[0].Transforms | Should BeExactly 'Transforms\a.mst;\\srv\share\b.mst'
        [void](Set-AUPAppRecipe -Catalog $catalog -Id $app.Id -Format PSADT -Transforms 'C:\t\c.mst')
        Save-AUPCatalog $catalog
        $loaded = (Get-AUPCatalog -DataPath $catalog.DataPath).Apps[0]
        $loaded.Recipe.Format | Should BeExactly 'PSADT'
        ,$loaded.Recipe.Transforms | Should BeOfType [array]
        $loaded.Recipe.Transforms[0] | Should BeExactly 'C:\t\c.mst'
        { Set-AUPAppRecipe -Catalog $catalog -Id $app.Id -Format 'NoSuchFormat' } | Should Throw
    }
}

Describe 'Invoke-AUPCatalogScan and Set-AUPScanOverride' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }

    It 'records the first signer, blocks a new one, and accepts an override' {
        $catalog = New-TestCatalog
        $file = Join-Path $TestDrive 'scan-setup.exe'
        Set-Content -Path $file -Value 'x' -Encoding ASCII
        $app = New-DownloadedApp -Catalog $catalog -Id 'a' -AppName 'A' -File $file

        Mock -ModuleName AUP.Catalog Invoke-AUPFileScan { New-ScanResult $Path 'Valid' 'Contoso' 'AA' $TrustedSigner $Override }
        $rows = Invoke-AUPCatalogScan -Catalog $catalog
        $rows[0].Verdict | Should BeExactly 'Pass'
        $app.Security.TrustedSigner | Should BeExactly 'Contoso'

        Mock -ModuleName AUP.Catalog Invoke-AUPFileScan { New-ScanResult $Path 'Valid' 'Fabrikam' 'BB' $TrustedSigner $Override }
        [void](Invoke-AUPCatalogScan -Catalog $catalog)
        $app.Security.Verdict | Should BeExactly 'Blocked'
        $app.Security.TrustedSigner | Should BeExactly 'Contoso'

        [void](Set-AUPScanOverride -Catalog $catalog -Id 'a' -Reason 'Vendor changed certificate')
        $app.Security.Verdict | Should BeExactly 'Pass'
        $app.Security.TrustedSigner | Should BeExactly 'Fabrikam'
        $app.Security.Override.Sha256 | Should BeExactly 'BB'
        (Get-AUPAuditLog -DataPath $catalog.DataPath -AppId 'a' -Last 1).Action | Should BeExactly 'ScanOverride'

        # A rescan of the same file keeps the override
        [void](Invoke-AUPCatalogScan -Catalog $catalog)
        $app.Security.Verdict | Should BeExactly 'Pass'
    }
    It 'needs a scan before an override' {
        $catalog = New-TestCatalog
        $catalog.Apps.Add((New-AUPAppRecord -Id 'b' -AppName 'B'))
        { Set-AUPScanOverride -Catalog $catalog -Id 'b' -Reason 'x' } | Should Throw 'run the Scan stage first'
    }
}

Describe 'Analyze, Approve and Package' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }
    Mock -ModuleName AUP.Catalog Get-AUPManifestHint { $null }
    Mock -ModuleName AUP.Analysis Find-AUP7Zip { $null }

    It 'packages an MSI without approval, and records it' {
        $catalog = New-TestCatalog
        $msi = New-TestMsi -Path (Join-Path $TestDrive 'pkg-app.msi')
        $app = New-DownloadedApp -Catalog $catalog -Id 'msi-app' -AppName 'Msi App 1.0' -File $msi -Version '1.2.3'
        $root = Join-Path $TestDrive 'pk1'

        $rows = @(Invoke-AUPCatalogPackage -Catalog $catalog -PackageRoot $root -ReportDirectory (Join-Path $TestDrive 'rep1'))
        $rows[0].Status | Should BeExactly 'Packaged'
        $rows[0].Format | Should BeExactly 'Plain'
        $app.State.PackagedVersion | Should BeExactly '1.2.3'
        $app.State.PackagePath | Should BeExactly (Join-Path $root 'Msi App_1.2.3_x64')
        Test-Path (Join-Path $app.State.PackagePath 'install.cmd') | Should Be $true
        $app.Security.Verdict | Should BeExactly 'Review'   # the test MSI is unsigned
        $app.Analysis.ProductCode | Should BeExactly '{11111111-2222-3333-4444-555555555555}'
        @(Get-ChildItem (Join-Path $TestDrive 'rep1') -Filter 'PackageLog_*.csv').Count | Should Be 1

        # Already packaged at this version: nothing to do without -Force
        @(Get-AUPPackageCandidates -Catalog $catalog).Count | Should Be 0
        @(Get-AUPPackageCandidates -Catalog $catalog -Force).Count | Should Be 1
    }
    It 'holds an EXE until its switches are approved, and again when they change' {
        Mock -ModuleName AUP.Catalog New-AUPPackage {
            New-Item -ItemType Directory -Force -Path $Destination | Out-Null
            [pscustomobject]@{ Path = $Destination; Format = $Spec.Format; ManifestPath = ''; Icon = ''; Commands = $null }
        }
        Mock -ModuleName AUP.Catalog Test-AUPPackage { @() }
        # The fake EXE is not a valid PE file, so a real scan would block it
        Mock -ModuleName AUP.Catalog Invoke-AUPFileScan { New-ScanResult $Path 'Valid' 'Contoso' (Get-FileHash $Path -Algorithm SHA256).Hash $TrustedSigner $Override }

        $catalog = New-TestCatalog
        $exe = New-TestInstallerFile -Path (Join-Path $TestDrive 'nsis-app.exe') -Marker 'NullsoftInst'
        $app = New-DownloadedApp -Catalog $catalog -Id 'exe-app' -AppName 'Exe App' -File $exe
        $root = Join-Path $TestDrive 'pk2'

        $analysis = @(Invoke-AUPCatalogAnalyze -Catalog $catalog)
        $analysis[0].Type | Should BeExactly 'NSIS'
        $analysis[0].NeedsConfirmation | Should Be $true

        $first = @(Invoke-AUPCatalogPackage -Catalog $catalog -PackageRoot $root)
        $first[0].Status | Should BeExactly 'Skipped'
        $first[0].Reason | Should Match 'Switches not confirmed'

        $spec = Approve-AUPAppSwitches -Catalog $catalog -Id 'exe-app'
        $spec.InstallArgs | Should BeExactly '/S'
        $app.Approvals.ConfirmedBy | Should BeExactly "$env:USERDOMAIN\$env:USERNAME"
        $second = @(Invoke-AUPCatalogPackage -Catalog $catalog -PackageRoot $root)
        $second[0].Reason | Should BeNullOrEmpty
        $second[0].Status | Should BeExactly 'Packaged'
        $second[0].Format | Should BeExactly 'PSADT'

        # A recipe change after approval needs a new approval
        [void](Set-AUPAppRecipe -Catalog $catalog -Id 'exe-app' -InstallArgs '/S /NCRC')
        $third = @(Invoke-AUPCatalogPackage -Catalog $catalog -PackageRoot $root -Force)
        $third[0].Status | Should BeExactly 'Skipped'
        [void](Invoke-AUPCatalogAnalyze -Catalog $catalog)
        $app.Approvals.SwitchesConfirmed | Should Be $false
    }
    It 'skips an installer whose scan is blocked' {
        Mock -ModuleName AUP.Catalog Invoke-AUPFileScan { New-ScanResult $Path 'HashMismatch' 'Contoso' (Get-FileHash $Path -Algorithm SHA256).Hash }
        $catalog = New-TestCatalog
        $msi = New-TestMsi -Path (Join-Path $TestDrive 'blocked.msi')
        $app = New-DownloadedApp -Catalog $catalog -Id 'blocked' -AppName 'Blocked' -File $msi
        $rows = @(Invoke-AUPCatalogPackage -Catalog $catalog -PackageRoot (Join-Path $TestDrive 'pk3'))
        $rows[0].Status | Should BeExactly 'Skipped'
        $rows[0].Reason | Should Match 'Blocked'
        $app.State.PackagedVersion | Should BeExactly ''
        $app.State.PackageError | Should Match 'Override'
    }
    It 'refuses to approve an app that has not been analysed or cannot be packaged' {
        $catalog = New-TestCatalog
        $catalog.Apps.Add((New-AUPAppRecord -Id 'none' -AppName 'None'))
        { Approve-AUPAppSwitches -Catalog $catalog -Id 'none' } | Should Throw 'Analyze stage first'

        $exe = New-TestInstallerFile -Path (Join-Path $TestDrive 'unknown-app.exe')
        [void](New-DownloadedApp -Catalog $catalog -Id 'unknown' -AppName 'Unknown App' -File $exe)
        [void](Invoke-AUPCatalogAnalyze -Catalog $catalog -AppName 'unknown')
        { Approve-AUPAppSwitches -Catalog $catalog -Id 'unknown' } | Should Throw 'InstallArgs'
    }
}

Describe 'Publish and supersede' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }
    Mock -ModuleName AUP.Catalog Publish-AUPCMApplication {
        [pscustomobject]@{ Name = "$Name $Arch $Version"; ContentUnc = "\\srv\share\$Name\$Version\"; Created = $true; Distributed = $true; ContentCopied = $true }
    }
    Mock -ModuleName AUP.Catalog Set-AUPCMSupersedence { [pscustomobject]@{ NewName = $NewName; OldName = $OldName; Pairs = 1; Uninstall = [bool]$Uninstall } }

    function New-PackagedApp($Catalog, [string]$Id, [string]$Version) {
        $folder = Join-Path $TestDrive "pkg-$Id-$Version"
        New-Item -ItemType Directory -Force -Path $folder | Out-Null
        $app = New-AUPAppRecord -Id $Id -AppName 'App 1.0' -Publisher 'Test'
        $app.ConfigMgr.ApplicationName = 'App 1.0'
        $app.State.PackagedVersion = $Version
        $app.State.PackagePath = $folder
        $Catalog.Apps.Add($app)
        return $app
    }
    $settings = [pscustomobject]@{ SiteCode = 'TST'; SiteServer = 'cm'; SupersedenceMode = 'Manual'; DistributionPointGroup = 'DPs' }

    It 'publishes a packaged app once and records it' {
        $catalog = New-TestCatalog
        $app = New-PackagedApp $catalog 'app' '2.0'
        $rows = @(Invoke-AUPCatalogPublish -Catalog $catalog -Settings $settings)
        $rows[0].Status | Should BeExactly 'Published'
        $app.State.PublishedVersion | Should BeExactly '2.0'
        $app.State.PublishedName | Should BeExactly 'App 1.0 x64 2.0'
        @(Get-AUPPublishCandidates -Catalog $catalog).Count | Should Be 0
        Assert-MockCalled -ModuleName AUP.Catalog Set-AUPCMSupersedence -Times 0 -Exactly
        (Get-AUPAuditLog -DataPath $catalog.DataPath -AppId 'app' -Last 1).Action | Should BeExactly 'Publish'
    }
    It 'keeps the previous name and supersedes it on request' {
        $catalog = New-TestCatalog
        $app = New-PackagedApp $catalog 'app' '2.0'
        [void](Invoke-AUPCatalogPublish -Catalog $catalog -Settings $settings)
        $app.State.PackagedVersion = '3.0'
        [void](Invoke-AUPCatalogPublish -Catalog $catalog -Settings $settings)
        $app.State.PreviousPublishedName | Should BeExactly 'App 1.0 x64 2.0'
        $result = Set-AUPCatalogSupersedence -App $app -Settings $settings -DataPath $catalog.DataPath -Uninstall
        $result.OldName | Should BeExactly 'App 1.0 x64 2.0'
        $result.Uninstall | Should Be $true
        $app.State.SupersededName | Should BeExactly 'App 1.0 x64 2.0'
    }
    It 'supersedes the imported ConfigMgr application automatically when asked to' {
        $catalog = New-TestCatalog
        $app = New-PackagedApp $catalog 'auto' '2.0'
        $auto = [pscustomobject]@{ SiteCode = 'TST'; SiteServer = 'cm'; SupersedenceMode = 'Automatic'; DistributionPointGroup = 'DPs' }
        $rows = @(Invoke-AUPCatalogPublish -Catalog $catalog -Settings $auto)
        $rows[0].Superseded | Should BeExactly 'App 1.0'
    }
    It 'records a failed publish without marking it published' {
        Mock -ModuleName AUP.Catalog Publish-AUPCMApplication { throw 'site down' }
        $catalog = New-TestCatalog
        $app = New-PackagedApp $catalog 'fail' '2.0'
        $rows = @(Invoke-AUPCatalogPublish -Catalog $catalog -Settings $settings)
        $rows[0].Status | Should BeExactly 'Failed'
        $app.State.PublishedVersion | Should BeExactly ''
        $app.State.PublishError | Should BeExactly 'site down'
    }
    It 'needs a published app before superseding' {
        $catalog = New-TestCatalog
        $app = New-PackagedApp $catalog 'none' '2.0'
        { Set-AUPCatalogSupersedence -App $app -Settings $settings -DataPath $catalog.DataPath } | Should Throw 'Publish stage first'
    }
}

Describe 'Collection test and promote' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }
    Mock -ModuleName AUP.Catalog Connect-AUPCMSite { }
    Mock -ModuleName AUP.Catalog Get-AUPCMCollectionDevices { @('DEV1') }
    Mock -ModuleName AUP.Catalog New-AUPCMDeployment { $global:Deployments += "$Action"; [pscustomobject]@{ AssignmentID = $global:Deployments.Count; Created = $true } }
    Mock -ModuleName AUP.Catalog Remove-AUPCMDeployment { $global:Removed++; 1 }
    Mock -ModuleName AUP.Catalog Request-AUPCMPolicy { }
    Mock -ModuleName AUP.Catalog Request-AUPClientEvaluation { $true }
    Mock -ModuleName AUP.Catalog Get-AUPCMDeploymentResults { }
    # The fake client answers from $global:ClientState
    Mock -ModuleName AUP.Catalog Get-AUPClientAppState { [pscustomobject]@{ Found = $true; InstallState = $global:ClientState; EvaluationState = $global:ClientEvaluation; ErrorCode = 0 } }

    $settings = [pscustomobject]@{
        SiteCode = 'TST'; SiteServer = 'cm'; TestCollection = 'Pilot'; PromoteCollection = 'Prod'; PromotePurpose = 'Available'
        TestWaitMinutes = 0; TestPollSeconds = 0; TestPhaseTimeoutMinutes = 180; UseClientChannel = $true
    }
    function New-PublishedApp($Catalog, [string]$Id) {
        $app = New-AUPAppRecord -Id $Id -AppName $Id
        $app.State.PublishedVersion = '2.0'
        $app.State.PublishedName = "$Id x64 2.0"
        $Catalog.Apps.Add($app)
        return $app
    }

    It 'installs, then uninstalls, then passes and removes the test deployments' {
        $global:Deployments = @(); $global:Removed = 0
        $catalog = New-TestCatalog
        $app = New-PublishedApp $catalog 'good'

        $global:ClientState = 'NotInstalled'; $global:ClientEvaluation = 7
        [void](Invoke-AUPCatalogTest -Catalog $catalog -Settings $settings -WaitMinutes 0)
        $app.Test.Status | Should BeExactly 'Running'
        $app.Test.Phase | Should BeExactly 'Install'
        $app.Test.Devices[0].Install | Should BeExactly 'InProgress'

        # The next run resumes the running test
        $global:ClientState = 'Installed'
        [void](Invoke-AUPCatalogTest -Catalog $catalog -Settings $settings -WaitMinutes 0)
        $app.Test.Phase | Should BeExactly 'Uninstall'
        ($global:Deployments -join ',') | Should BeExactly 'Install,Uninstall'

        $global:ClientState = 'NotInstalled'; $global:ClientEvaluation = 1
        [void](Invoke-AUPCatalogTest -Catalog $catalog -Settings $settings -WaitMinutes 0)
        $app.Test.Status | Should BeExactly 'Passed'
        $app.Test.Devices[0].Uninstall | Should BeExactly 'Success'
        $global:Removed | Should Be 2
        @(Get-AUPTestCandidates -Catalog $catalog).Count | Should Be 0
    }
    It 'fails on a device error and removes the deployment' {
        $global:Deployments = @(); $global:Removed = 0
        $catalog = New-TestCatalog
        $app = New-PublishedApp $catalog 'bad'
        $global:ClientState = 'NotInstalled'; $global:ClientEvaluation = 13
        [void](Invoke-AUPCatalogTest -Catalog $catalog -Settings $settings -WaitMinutes 0)
        $app.Test.Status | Should BeExactly 'Failed'
        $app.Test.Reason | Should Match 'Install failed on DEV1'
        $global:Removed | Should Be 1
    }
    It 'fails when the test collection is empty' {
        Mock -ModuleName AUP.Catalog Get-AUPCMCollectionDevices { @() }
        $catalog = New-TestCatalog
        $app = New-PublishedApp $catalog 'empty'
        [void](Invoke-AUPCatalogTest -Catalog $catalog -Settings $settings -WaitMinutes 0)
        $app.Test.Status | Should BeExactly 'Failed'
        $app.Test.Reason | Should Match 'no devices'
    }
    It 'promotes only an app whose test passed at the published version' {
        Mock -ModuleName AUP.Catalog New-AUPCMDeployment { [pscustomobject]@{ AssignmentID = 9; Created = $true } }
        $catalog = New-TestCatalog
        $passed = New-PublishedApp $catalog 'passed'
        $passed.Test.Status = 'Passed'; $passed.Test.ForVersion = '2.0'
        $untested = New-PublishedApp $catalog 'untested'

        $rows = @(Invoke-AUPCatalogPromote -Catalog $catalog -Settings $settings -AppName 'passed', 'untested')
        ($rows | Where-Object { $_.Id -eq 'passed' }).Status | Should BeExactly 'Promoted'
        ($rows | Where-Object { $_.Id -eq 'untested' }).Status | Should BeExactly 'Skipped'
        $passed.Test.PromotedVersion | Should BeExactly '2.0'
        $passed.Test.PromotedTo | Should BeExactly 'Prod'
    }
}

Describe 'CVE stage' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }
    Mock -ModuleName AUP.Catalog Get-AUPCveAssessment {
        if ($Cpe -like '*broken*') { throw 'NVD and CVEDB unavailable' }
        [pscustomobject]@{ Source = 'NVD'; Cpe = $Cpe; Deployed = @([pscustomobject]@{ Id = 'CVE-1'; Cvss = 9.8; Severity = 'CRITICAL'; Epss = 0.5; Kev = $true })
            LatestIds = @(); DeployedCount = 1; LatestCount = 0; FixedCount = 1; MaxCvss = 9.8; MaxEpss = 0.5; Kev = $true; KevIds = @('CVE-1') }
    }

    It 'takes the CPE from the seed, stores the results and writes a report' {
        $catalog = New-TestCatalog
        $app = New-AUPAppRecord -Id '7zip' -AppName '7-Zip 24.08 (x64)'
        $app.ConfigMgr.DeployedVersion = '24.08'; $app.State.LatestVersion = '26.06'
        $catalog.Apps.Add($app)
        $unknown = New-AUPAppRecord -Id 'inhouse' -AppName 'Contoso Internal Tool'
        $catalog.Apps.Add($unknown)

        $rows = @(Invoke-AUPCatalogCve -Catalog $catalog -ReportDirectory (Join-Path $TestDrive 'cverep'))
        $app.Vulnerability.Cpe | Should BeExactly 'cpe:2.3:a:7-zip:7-zip:*:*:*:*:*:*:*:*'
        $app.Vulnerability.CpeSource | Should Match '^Seed'
        $app.Vulnerability.Status | Should BeExactly 'Checked'
        $app.Vulnerability.DeployedCount | Should Be 1
        $app.Vulnerability.Kev | Should Be $true
        @($app.Vulnerability.Top)[0].Id | Should BeExactly 'CVE-1'
        $unknown.Vulnerability.Status | Should BeExactly 'NoCpe'
        ($rows | Where-Object Id -eq '7zip').KevIds | Should BeExactly 'CVE-1'
        @(Get-ChildItem (Join-Path $TestDrive 'cverep') -Filter 'CveReport_*.csv').Count | Should Be 1

        $status = Get-AUPCatalogStatus -Catalog $catalog | Where-Object Id -eq '7zip'
        $status.CVEs | Should Be 1
        $status.KEV | Should Be $true
        (Get-AUPCatalogStatus -Catalog $catalog | Where-Object Id -eq 'inhouse').KEV | Should BeNullOrEmpty

        # One CveResult line per app with its findings; a second run with the same result adds none
        $audit = @(Get-AUPAuditLog -DataPath $catalog.DataPath | Where-Object Action -eq 'CveResult')
        $audit.Count | Should Be 2
        ($audit | Where-Object AppId -eq '7zip').Detail | Should BeExactly '1 CVE(s) in 24.08, max CVSS 9.8, max EPSS 0.5; KNOWN EXPLOITED: CVE-1; 26.06 fixes 1, leaves 0; top: CVE-1 (9.8) (NVD)'
        ($audit | Where-Object AppId -eq 'inhouse').Detail | Should BeExactly 'Not checked: no CPE name'
        [void](Invoke-AUPCatalogCve -Catalog $catalog)
        @(Get-AUPAuditLog -DataPath $catalog.DataPath | Where-Object Action -eq 'CveResult').Count | Should Be 2
    }
    It 'keeps a hand-set CPE and records a failed lookup' {
        $catalog = New-TestCatalog
        $app = New-AUPAppRecord -Id 'tool' -AppName '7-Zip'
        $catalog.Apps.Add($app)
        [void](Set-AUPCatalogApp -Catalog $catalog -Id 'tool' -Cpe 'cpe:2.3:a:acme:broken:*:*:*:*:*:*:*:*')
        [void](Invoke-AUPCatalogCve -Catalog $catalog)
        $app.Vulnerability.Cpe | Should BeExactly 'cpe:2.3:a:acme:broken:*:*:*:*:*:*:*:*'
        $app.Vulnerability.CpeSource | Should BeExactly 'Manual'
        $app.Vulnerability.Status | Should BeExactly 'Failed'
        $app.Vulnerability.Error | Should Match 'unavailable'
    }
    It 'rejects a CPE that is not a CPE 2.3 name, and imports and exports the Cpe column' {
        $catalog = New-TestCatalog
        $catalog.Apps.Add((New-AUPAppRecord -Id 'a' -AppName 'A'))
        { Set-AUPCatalogApp -Catalog $catalog -Id 'a' -Cpe 'acme tool' } | Should Throw 'not a CPE 2.3 name'
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'A'; Cpe = 'cpe:2.3:a:acme:tool:*:*:*:*:*:*:*:*' }))
        $catalog.Apps[0].Vulnerability.CpeSource | Should BeExactly 'Csv'
        $path = Join-Path $catalog.DataPath 'cpe.csv'
        Export-AUPCatalogCsv -Catalog $catalog -Path $path
        (Import-Csv $path)[0].Cpe | Should BeExactly 'cpe:2.3:a:acme:tool:*:*:*:*:*:*:*:*'
    }
}

Describe 'Ignore list' {
    It 'Get-AUPIgnoreKey drops versions and architecture, so later versions share the key' {
        Get-AUPIgnoreKey 'Contoso Timesheet 3.2 (x64)' | Should BeExactly 'contosotimesheet'
        Get-AUPIgnoreKey 'Contoso Timesheet 3.3' | Should BeExactly 'contosotimesheet'
        Get-AUPIgnoreKey 'RealVNC Server 7.19.1 x64-Domain' | Should BeExactly (Get-AUPIgnoreKey 'RealVNC Server 7.20.0 x64-Domain')
        Get-AUPIgnoreKey '2024' | Should BeExactly '2024'
    }
    It 'Ignored apps stay in the catalog, are hidden from stages and are listed as Ignored' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @((New-InputRow @{ AppName = 'Inhouse Tool 1.0' }), (New-InputRow @{ AppName = 'Git' })))
        $id = ($catalog.Apps | Where-Object AppName -eq 'Inhouse Tool 1.0').Id
        Set-AUPAppIgnored -Catalog $catalog -Id $id -Reason 'Internal' | Should Be 1
        Set-AUPAppIgnored -Catalog $catalog -Id $id | Should Be 0
        $catalog.Apps.Count | Should Be 2
        @(Get-AUPCatalogApp -Catalog $catalog -EnabledOnly).AppName | Should BeExactly 'Git'
        @(Get-AUPCatalogApp -Catalog $catalog).Count | Should Be 2
        (Get-AUPCatalogStatus -Catalog $catalog | Where-Object Id -eq $id).Ignored | Should Be $true
        $list = Get-AUPIgnoreList -DataPath $catalog.DataPath
        $list.Entries[0].Reason | Should BeExactly 'Internal'
        $list.Entries[0].Name | Should BeExactly 'Inhouse Tool 1.0'
        @(Get-AUPAuditLog -DataPath $catalog.DataPath | Where-Object Action -eq 'Ignore').Count | Should Be 1
    }
    It 'Survives a new catalog: imports do not add ignored apps, including later versions' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'Inhouse Tool 1.0' }))
        [void](Set-AUPAppIgnored -Catalog $catalog -Id $catalog.Apps[0].Id)
        Remove-Item (Join-Path $catalog.DataPath 'catalog.json') -ErrorAction SilentlyContinue
        $fresh = Get-AUPCatalog -DataPath $catalog.DataPath
        $summary = Import-AUPCatalogRows -Catalog $fresh -Rows @((New-InputRow @{ AppName = 'Inhouse Tool 1.1' }), (New-InputRow @{ AppName = 'Git' }))
        $summary.Added | Should Be 1
        $summary.Ignored | Should Be 1
        $fresh.Apps.Count | Should Be 1
        $fresh.Apps[0].AppName | Should BeExactly 'Git'
    }
    It 'An ignored app already in the catalog is still updated by imports and stays hidden' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'Inhouse Tool'; InstalledVersion = '1.0' }))
        [void](Set-AUPAppIgnored -Catalog $catalog -Id $catalog.Apps[0].Id)
        $summary = Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'Inhouse Tool'; InstalledVersion = '1.1' })
        $summary.Updated | Should Be 1
        $catalog.Apps[0].ConfigMgr.DeployedVersion | Should BeExactly '1.1'
        Test-AUPAppIgnored -Catalog $catalog -App $catalog.Apps[0] | Should Be $true
    }
    It 'Un-ignoring brings the app back with its history' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @(New-InputRow @{ AppName = 'Inhouse Tool' }))
        $catalog.Apps[0].State.LatestVersion = '9.9'
        [void](Set-AUPAppIgnored -Catalog $catalog -Id $catalog.Apps[0].Id)
        Set-AUPAppIgnored -Catalog $catalog -Id $catalog.Apps[0].Id -Ignored $false | Should Be 1
        @(Get-AUPCatalogApp -Catalog $catalog -EnabledOnly)[0].State.LatestVersion | Should BeExactly '9.9'
        (Get-AUPIgnoreList -DataPath $catalog.DataPath).Entries.Count | Should Be 0
    }
    It 'Refuses to save over an ignore list changed by someone else' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @((New-InputRow @{ AppName = 'A' }), (New-InputRow @{ AppName = 'B' })))
        $list = Get-AUPIgnoreList -DataPath $catalog.DataPath
        [void](Set-AUPAppIgnored -Catalog $catalog -Id $catalog.Apps[0].Id)
        $list.Entries.Add([pscustomobject]@{ Key = 'b'; Name = 'B'; Added = ''; By = ''; Reason = '' })
        { Save-AUPIgnoreList $list } | Should Throw 'changed by someone else'
    }
}

Describe 'Run scope (-AppFilter)' {
    It 'limits the stages to the scope without treating apps as named' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @((New-InputRow @{ AppName = 'A' }), (New-InputRow @{ AppName = 'B' }), (New-InputRow @{ AppName = 'C' })))
        Set-AUPCatalogScope -Catalog $catalog -AppFilter @('a', 'c') | Should Be 2
        (@(Get-AUPCatalogApp -Catalog $catalog -EnabledOnly).Id -join ',') | Should BeExactly 'a,c'
        @(Get-AUPCatalogApp -Catalog $catalog).Count | Should Be 3
        # Up-to-date apps in scope are still skipped by Download (unlike -AppName)
        foreach ($app in $catalog.Apps) { $app.State.Status = 'UpToDate'; $app.State.DownloadUrl = 'https://x.test/a.msi'; $app.State.LatestVersion = '1' }
        @(Get-AUPDownloadCandidates -Catalog $catalog).Count | Should Be 0
    }
}

Describe 'Exclude column in CSV export and import' {
    It 'exports TRUE for excluded apps, and TRUE / FALSE typed in the file change exclusions on import' {
        $catalog = New-TestCatalog
        [void](Import-AUPCatalogRows -Catalog $catalog -Rows @((New-InputRow @{ AppName = 'A' }), (New-InputRow @{ AppName = 'B' }), (New-InputRow @{ AppName = 'C' })))
        [void](Set-AUPAppIgnored -Catalog $catalog -Id 'a')
        $path = Join-Path $catalog.DataPath 'export.csv'
        Export-AUPCatalogCsv -Catalog $catalog -Path $path
        $rows = @(Import-Csv $path)
        ($rows | Where-Object Id -eq 'a').Exclude | Should BeExactly 'TRUE'
        ($rows | Where-Object Id -eq 'b').Exclude | Should BeExactly ''

        ($rows | Where-Object Id -eq 'b').Exclude = 'TRUE'
        ($rows | Where-Object Id -eq 'a').Exclude = 'FALSE'
        $summary = Import-AUPCatalogRows -Catalog $catalog -Rows $rows -Label 'export.csv'
        $summary.ExcludeChanges | Should Be 2
        (@(Get-AUPCatalogApp -Catalog $catalog -EnabledOnly).Id -join ',') | Should BeExactly 'a,c'
        # Saved to ignore.json, so it holds for later runs
        (Get-AUPIgnoreList -DataPath $catalog.DataPath).Keys.Contains('b') | Should Be $true
    }
    It 'does not add a new app marked TRUE, but remembers the exclusion' {
        $catalog = New-TestCatalog
        $summary = Import-AUPCatalogRows -Catalog $catalog -Rows @([pscustomobject]@{ AppName = 'Inhouse 2.0'; Exclude = 'true' })
        $summary.Added | Should Be 0
        $catalog.Apps.Count | Should Be 0
        (Get-AUPIgnoreList -DataPath $catalog.DataPath).Keys.Contains('inhouse') | Should Be $true
    }
}

Describe 'Help questions (questions.jsonl)' {
    It 'stores a question, lists it as open, and closes it with an answer' {
        $data = Join-Path $TestDrive 'q1'
        New-Item -ItemType Directory -Path $data | Out-Null
        $question = Add-AUPQuestion -DataPath $data -Text '  How do I add a Web source?  '
        $question.Text | Should BeExactly 'How do I add a Web source?'
        $question.User | Should BeExactly "$env:USERDOMAIN\$env:USERNAME"
        $open = @(Get-AUPQuestions -DataPath $data -Open)
        $open.Count | Should Be 1
        $open[0].Status | Should BeExactly 'Open'

        Set-AUPQuestionAnswered -DataPath $data -Id $question.Id -Answer 'Recipe box, Web URL.'
        @(Get-AUPQuestions -DataPath $data -Open).Count | Should Be 0
        $all = @(Get-AUPQuestions -DataPath $data)
        $all[0].Status | Should BeExactly 'Answered'
        $all[0].Answer | Should BeExactly 'Recipe box, Web URL.'
        # Two lines, appended; the audit log names the question only
        @(Get-Content (Join-Path $data 'questions.jsonl')).Count | Should Be 2
        (Get-AUPAuditLog -DataPath $data | ForEach-Object { $_.Action }) -join ',' | Should BeExactly 'Question,QuestionAnswered'
    }
    It 'refuses empty and over-long questions and unknown ids' {
        $data = Join-Path $TestDrive 'q2'
        New-Item -ItemType Directory -Path $data | Out-Null
        { Add-AUPQuestion -DataPath $data -Text '   ' } | Should Throw 'Type a question first'
        { Add-AUPQuestion -DataPath $data -Text ('x' * 2001) } | Should Throw 'at most 2000'
        { Set-AUPQuestionAnswered -DataPath $data -Id 'nope' } | Should Throw 'not found'
        Test-Path (Join-Path $data 'questions.jsonl') | Should Be $false
    }
    It 'skips broken lines and answers to unknown questions' {
        $data = Join-Path $TestDrive 'q3'
        New-Item -ItemType Directory -Path $data | Out-Null
        Set-Content -Path (Join-Path $data 'questions.jsonl') -Encoding UTF8 -Value @(
            ([ordered]@{ Type = 'Question'; Id = 'a1'; Time = 't'; User = 'CORP\user1'; Text = 'One' } | ConvertTo-Json -Compress)
            'not json'
            ([ordered]@{ Type = 'Answer'; Id = 'zz'; Time = 't'; User = 'CORP\admin'; Text = 'lost' } | ConvertTo-Json -Compress)
        )
        $all = @(Get-AUPQuestions -DataPath $data)
        $all.Count | Should Be 1
        $all[0].Status | Should BeExactly 'Open'
        $all[0].User | Should BeExactly 'CORP\user1'
    }
}
