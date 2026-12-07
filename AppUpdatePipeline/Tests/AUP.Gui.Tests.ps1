# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
# The window itself needs an STA thread and a desktop; these tests cover the logic behind it
# and load the XAML in a separate STA process.
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
# AUP.Shared before AUP.Catalog (shared lock state); AUP.Gui does not re-export catalog functions
foreach ($name in 'AUP.Shared', 'AUP.Catalog', 'AUP.Gui') { Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force }

Describe 'GUI actions' {
    It 'knows every button action and rejects others' {
        (Get-AUPGuiAction 'Pipeline').Stages -join ',' | Should BeExactly 'Check,Download,Scan,Analyze,Package'
        { Get-AUPGuiAction 'Nope' } | Should Throw 'Unknown GUI action'
    }
    It 'runs optional-selection stages on every app unless asked to use the selection' {
        $all = ConvertTo-AUPGuiParameters -Action Check -SelectedIds @('a', 'b')
        $all.ContainsKey('AppName') | Should Be $false
        $some = ConvertTo-AUPGuiParameters -Action Check -SelectedIds @('a', 'b') -SelectedOnly
        ($some.AppName -join ',') | Should BeExactly 'a,b'
        { ConvertTo-AUPGuiParameters -Action Check -SelectedOnly } | Should Throw 'no app is selected'
    }
    It 'needs exactly one app for single-app actions and at least one for Promote' {
        { ConvertTo-AUPGuiParameters -Action Approve -SelectedIds @('a', 'b') } | Should Throw 'exactly one'
        { ConvertTo-AUPGuiParameters -Action Override -SelectedIds @() } | Should Throw 'exactly one'
        (ConvertTo-AUPGuiParameters -Action Approve -SelectedIds @('a')).AppName | Should BeExactly 'a'
        { ConvertTo-AUPGuiParameters -Action Promote } | Should Throw 'at least one'
    }
    It 'adds Force, extra parameters and the data folder' {
        $parameters = ConvertTo-AUPGuiParameters -Action Override -SelectedIds @('a') -Force -Extra @{ Reason = 'ok' } -DataPath 'C:\d'
        $parameters.Force | Should Be $true
        $parameters.Reason | Should BeExactly 'ok'
        $parameters.DataPath | Should BeExactly 'C:\d'
        (ConvertTo-AUPGuiParameters -Action ImportSccm -Force).ContainsKey('Force') | Should Be $false
        (ConvertTo-AUPGuiParameters -Action ImportSccm).FromSccm | Should Be $true
    }
    It 'enables each button only for the roles allowed to use it' {
        Test-AUPGuiActionAllowed -Name Export -Role Viewer | Should Be $true
        Test-AUPGuiActionAllowed -Name Check -Role Viewer | Should Be $false
        Test-AUPGuiActionAllowed -Name Pipeline -Role Operator | Should Be $true
        Test-AUPGuiActionAllowed -Name Publish -Role Operator | Should Be $false
        Test-AUPGuiActionAllowed -Name Approve -Role Operator | Should Be $false
        Test-AUPGuiActionAllowed -Name Promote -Role Admin | Should Be $true
    }
    It 'fills confirmation messages from the settings' {
        $settings = [pscustomobject]@{ SiteCode = 'PS1'; ContentShare = '\\s\c'; DistributionPointGroup = ''; LabVms = @(@{ Name = 'VM1'; Transport = 'SSH' }) }
        $text = Format-AUPGuiConfirm -Message (Get-AUPGuiAction Publish).Confirm -Settings $settings
        $text | Should Match 'site PS1'
        $text | Should Match '\\\\s\\c'
        $text | Should Match '\(no DistributionPointGroup set\)'
        Format-AUPGuiConfirm -Message (Get-AUPGuiAction LabTest).Confirm -Settings $settings | Should Match 'VM1 \[SSH\]'
        Format-AUPGuiConfirm -Message 'Deploy {Count} apps' -Count 3 | Should BeExactly 'Deploy 3 apps'
    }
}

Describe 'Settings form' {
    $settings = [pscustomobject][ordered]@{
        DefaultArchitecture = 'x64'; Sources = @('WinGet'); NoIdLookup = $false; ReviewEveryDays = 30
        SupersedenceMode = 'Manual'; LabVms = @([pscustomobject]@{ Name = 'VM1'; Transport = 'WinRM' }); FutureSetting = 'x'; DataPath = 'C:\d'
    }
    $fields = @(Get-AUPSettingsFields -Settings $settings)

    It 'shows every setting except DataPath, with its kind' {
        ($fields | Where-Object Key -eq 'DataPath') | Should BeNullOrEmpty
        ($fields | Where-Object Key -eq 'NoIdLookup').Kind | Should BeExactly 'Bool'
        ($fields | Where-Object Key -eq 'SupersedenceMode').Choices -join ',' | Should BeExactly 'Manual,Automatic'
        ($fields | Where-Object Key -eq 'FutureSetting').Group | Should BeExactly 'Other'
        ($fields | Where-Object Key -eq 'Sources').Value | Should BeExactly 'WinGet'
    }
    It 'shows a single lab VM as a JSON array' {
        ($fields | Where-Object Key -eq 'LabVms').Value | Should Match '^\['
    }
    It 'reads the form back into settings' {
        $values = @{ Sources = 'WinGet, GitHub'; NoIdLookup = $true; ReviewEveryDays = ' 14 '; SupersedenceMode = 'Automatic'
                     LabVms = '[{"Name":"VM2","Transport":"SSH","User":"CORP\\op"}]'; FutureSetting = ' y ' }
        $result = ConvertFrom-AUPSettingsFields -Settings $settings -Values $values
        @($result.Errors).Count | Should Be 0
        ($result.Settings.Sources -join ',') | Should BeExactly 'WinGet,GitHub'
        $result.Settings.NoIdLookup | Should Be $true
        $result.Settings.ReviewEveryDays | Should Be 14
        $result.Settings.SupersedenceMode | Should BeExactly 'Automatic'
        @($result.Settings.LabVms)[0].Name | Should BeExactly 'VM2'
        $result.Settings.FutureSetting | Should BeExactly 'y'
        $settings.SupersedenceMode | Should BeExactly 'Manual'   # the original is not changed
    }
    It 'reports values it cannot use' {
        $result = ConvertFrom-AUPSettingsFields -Settings $settings -Values @{ ReviewEveryDays = 'soon'; SupersedenceMode = 'Sometimes'; LabVms = '[{"Name":"VM","Transport":"Telnet"}]' }
        @($result.Errors).Count | Should Be 3
        ($result.Errors -join ' ') | Should Match 'whole number'
        ($result.Errors -join ' ') | Should Match 'Manual, Automatic'
        ($result.Errors -join ' ') | Should Match 'WinRM or SSH'
    }
}

Describe 'App details' {
    It 'summarises an app, including a missing approval' {
        $app = New-AUPAppRecord -Id 'app' -AppName 'App' -Publisher 'Pub'
        $app.State.LatestVersion = '2.0'; $app.State.LatestSource = 'WinGet'
        $app.Security.Verdict = 'Pass'
        $app.Analysis = [pscustomobject]@{
            File = 'C:\setup.exe'; InstallerType = 'NSIS'; PayloadMode = 'Direct'; ProductCode = ''; ProductName = 'App'; ProductVersion = '2.0'
            Scope = 'Machine'; InstallArgs = '/S'; UninstallArgs = '/S'; UninstallMethod = 'Arp'; SwitchSource = 'Database'; Packageable = $true
            Detection = [pscustomobject]@{ Type = 'ArpEntry'; DisplayName = 'App*'; Version = '2.0' }; Notes = ''; ForVersion = '2.0'
        }
        $text = Get-AUPAppDetailText -App $app
        $text | Should Match '2\.0 from WinGet'
        $text | Should Match 'Install args:\s+/S'
        $text | Should Match 'NO - review the switches'
        $text | Should Not Match 'Last errors'
    }
}

Describe 'Background jobs' {
    $script = Join-Path $TestDrive 'job.ps1'

    function Wait-Job([object]$Job) {
        $lines = @()
        $deadline = (Get-Date).AddSeconds(60)
        do { $lines += @(Receive-AUPGuiJob -Job $Job); Start-Sleep -Milliseconds 100 } while (-not $Job.Completed -and (Get-Date) -lt $deadline)
        $lines += @(Receive-AUPGuiJob -Job $Job)
        Close-AUPGuiJob $Job
        return $lines
    }

    It 'streams log lines, printed output and errors, with parameters' {
        Set-Content -Path $script -Encoding ASCII -Value @'
param([string[]]$Stage, [switch]$Force)
Write-Host "stages $($Stage -join '+') force $Force"
[pscustomobject]@{ Name = 'row' } | Format-Table | Out-String
Write-Warning 'careful'
Write-Error 'something failed'
'@
        $job = Start-AUPGuiJob -ScriptPath $script -Parameters @{ Stage = [string[]]@('Check', 'Scan'); Force = $true }
        $lines = Wait-Job $job
        ($lines -join "`n") | Should Match 'stages Check\+Scan force True'
        ($lines -join "`n") | Should Match 'row'
        ($lines -join "`n") | Should Match 'WARNING: careful'
        ($lines -join "`n") | Should Match 'ERROR: something failed'
        $job.Completed | Should Be $true
        $job.Failed | Should Be $true
    }
    It 'reports a script that throws' {
        Set-Content -Path $script -Encoding ASCII -Value "throw 'Import needs either -CsvPath or -FromSccm'"
        $job = Start-AUPGuiJob -ScriptPath $script
        $lines = Wait-Job $job
        ($lines -join "`n") | Should Match 'Import needs either'
        $job.Failed | Should Be $true
    }
    It 'finishes cleanly when nothing goes wrong' {
        Set-Content -Path $script -Encoding ASCII -Value "Write-Host 'fine'"
        $job = Start-AUPGuiJob -ScriptPath $script
        $lines = Wait-Job $job
        $job.Failed | Should Be $false
        $lines | Should Be 'fine'
    }
    It 'stops a running script on request' {
        Set-Content -Path $script -Encoding ASCII -Value "Write-Host 'start'; Start-Sleep -Seconds 60; Write-Host 'never'"
        $job = Start-AUPGuiJob -ScriptPath $script
        Start-Sleep -Milliseconds 800
        Stop-AUPGuiJob $job
        $lines = Wait-Job $job
        $job.Stopped | Should Be $true
        ($lines -join "`n") | Should Not Match 'never'
    }
}

Describe 'Main window XAML' {
    It 'loads in an STA process with every named control and the MahApps theme' {
        $check = Join-Path $TestDrive 'xaml-check.ps1'
        Set-Content -Path $check -Encoding ASCII -Value @"
Import-Module '$((Join-Path $moduleRoot 'AUP.Gui\AUP.Gui.psd1'))' -Force
Import-AUPGuiLibraries
`$loaded = New-AUPMainWindow
`$missing = @(`$loaded.Controls.Keys | Where-Object { -not `$loaded.Controls[`$_] })
"type=`$(`$loaded.Window.GetType().Name) controls=`$(`$loaded.Controls.Count) missing=`$(`$missing.Count)"
"@
        $output = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -STA -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $check 2>&1
        ($output -join ' ') | Should Match 'type=MetroWindow controls=\d+ missing=0'
    }
}

Describe 'Run on and column filters' {
    It 'runs on the visible apps through -AppFilter only when the grid is filtered' {
        $p = ConvertTo-AUPGuiParameters -Action Cve -Scope Visible -VisibleIds @('a', 'c') -Filtered
        ($p.AppFilter -join ',') | Should BeExactly 'a,c'
        $p.ContainsKey('AppName') | Should Be $false
        (ConvertTo-AUPGuiParameters -Action Check -Scope Visible -VisibleIds @('a')).ContainsKey('AppFilter') | Should Be $false
        { ConvertTo-AUPGuiParameters -Action Check -Scope Visible -Filtered } | Should Throw 'filters show no apps'
        (ConvertTo-AUPGuiParameters -Action Check -Scope Selected -SelectedIds @('b')).AppName | Should BeExactly 'b'
        (ConvertTo-AUPGuiParameters -Action Approve -Scope Visible -VisibleIds @('a', 'b') -Filtered -SelectedIds @('b')).AppName | Should BeExactly 'b'
    }
    It 'filters rows by allowed values, blanks and number ranges, Excel style' {
        InModuleScope AUP.Gui {
            $rows = @(
                [pscustomobject]@{ Id = 'a'; Publisher = 'Contoso'; MaxCvss = 9.8; KEV = $true }
                [pscustomobject]@{ Id = 'b'; Publisher = '';        MaxCvss = $null; KEV = $false }
                [pscustomobject]@{ Id = 'c'; Publisher = 'Fabrikam'; MaxCvss = 5.0; KEV = $null }
            )
            $set = New-Object 'System.Collections.Generic.HashSet[string]'
            [void]$set.Add(''); [void]$set.Add('Fabrikam')
            $filters = @{ Publisher = @{ Values = $set; Min = $null; Max = $null } }
            (@($rows | Where-Object { Test-AUPGuiRowFilter -Row $_ -Filters $filters }).Id -join ',') | Should BeExactly 'b,c'
            $filters = @{ MaxCvss = @{ Values = $null; Min = 7.0; Max = $null } }
            (@($rows | Where-Object { Test-AUPGuiRowFilter -Row $_ -Filters $filters }).Id -join ',') | Should BeExactly 'a'
            $kev = New-Object 'System.Collections.Generic.HashSet[string]'; [void]$kev.Add('True')
            $filters = @{ KEV = @{ Values = $kev; Min = $null; Max = $null } }
            (@($rows | Where-Object { Test-AUPGuiRowFilter -Row $_ -Filters $filters }).Id -join ',') | Should BeExactly 'a'
            # The column being edited ignores its own filter, as Excel lists its values
            @($rows | Where-Object { Test-AUPGuiRowFilter -Row $_ -Filters $filters -Except 'KEV' }).Count | Should Be 3
        }
    }
}

Describe 'Command bar and progress (UI-1)' {
    Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1')   # Get-AUPProgressId
    It 'has a window control for every action, and only for known actions' {
        $controls = Get-AUPGuiActionControls
        foreach ($action in $controls.Values) { { Get-AUPGuiAction $action } | Should Not Throw }
        $actions = InModuleScope AUP.Gui { @($script:Actions.Keys) }
        foreach ($action in $actions) { @($controls.Values) -contains $action | Should Be $true }
        @($controls.Keys | Where-Object { $_ -notlike 'Btn*' -and $_ -notlike 'Mnu*' }).Count | Should Be 0
    }
    It 'puts every action control in the XAML, with the one-app actions in the detail pane' {
        [xml]$xaml = Get-Content -Raw -Path (Join-Path $moduleRoot 'AUP.Gui\MainWindow.xaml')
        $names = @($xaml.SelectNodes('//*[@*[local-name()="Name"]]') | ForEach-Object { $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') })
        foreach ($control in (Get-AUPGuiActionControls).Keys) { $names -contains $control | Should Be $true }
        $detail = $xaml.SelectSingleNode('//*[@*[local-name()="Name" and .="DetailActions"]]')
        $inDetail = @($detail.ChildNodes | ForEach-Object { $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') })
        ($inDetail -join ',') | Should BeExactly 'BtnApprove,BtnOverride,BtnSupersede,BtnPromote'
    }
    It 'shows stage progress text and percentage, and nothing once the stage completes' {
        $record = New-Object System.Management.Automation.ProgressRecord((Get-AUPProgressId), 'Download', '3 of 7: PuTTY')
        $record.PercentComplete = 28
        $progress = Format-AUPGuiProgress $record
        $progress.Text | Should BeExactly 'Download: 3 of 7: PuTTY'
        $progress.Percent | Should Be 28
        $record.RecordType = 'Completed'
        Format-AUPGuiProgress $record | Should BeNullOrEmpty
        Format-AUPGuiProgress $null | Should BeNullOrEmpty
    }
    It 'reads only the stage progress records of a run' {
        $script = Join-Path $TestDrive 'progress.ps1'
        Set-Content -Path $script -Encoding ASCII -Value @"
Import-Module '$((Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1'))'
Write-AUPProgress -Activity Check -Index 2 -Count 5 -Item 'Git'
Write-Progress -Id 1 -Activity 'Web request' -Status 'Reading stream'
"@
        $job = Start-AUPGuiJob -ScriptPath $script
        $deadline = (Get-Date).AddSeconds(60)
        do { [void](Receive-AUPGuiJob -Job $job); Start-Sleep -Milliseconds 100 } while (-not $job.Completed -and (Get-Date) -lt $deadline)
        [void](Receive-AUPGuiJob -Job $job)
        Close-AUPGuiJob $job
        $job.Progress.Activity | Should BeExactly 'Check'
        $job.Progress.StatusDescription | Should BeExactly '2 of 5: Git'
    }
}

Describe 'Grid rows, presets and summary (UI-2)' {
    It 'counts pipeline steps only when they are for the latest version' {
        InModuleScope AUP.Gui {
            $row = [pscustomobject]@{ Status = 'UpdateAvailable'; Latest = '2.0'; Downloaded = '1.0'; Scan = 'Pass'; Approval = 'Approved'
                Packaged = '1.0'; Published = '1.0'; Test = 'Passed'; Lab = ''; Promoted = '1.0' }
            (@(Get-AUPGuiPipelineSteps -Row $row) | Where-Object { $_.State -ne 'Todo' }).Count | Should Be 0
            (Get-AUPGuiStage -Row $row -Steps @(Get-AUPGuiPipelineSteps -Row $row)).Text | Should BeExactly 'To download'
        }
    }
    It 'names the first step that is stuck or still to do' {
        InModuleScope AUP.Gui {
            function Stage([hashtable]$Values) {
                $base = @{ Status = 'UpdateAvailable'; Latest = '2.0'; Downloaded = '2.0'; Scan = 'Pass'; Approval = 'Not needed'
                    Packaged = '2.0'; Published = '2.0'; Test = 'Passed'; Lab = ''; Promoted = '2.0' }
                foreach ($key in $Values.Keys) { $base[$key] = $Values[$key] }
                $row = [pscustomobject]$base
                Get-AUPGuiStage -Row $row -Steps @(Get-AUPGuiPipelineSteps -Row $row)
            }
            (Stage @{}).Text | Should BeExactly 'Promoted'
            (Stage @{}).Level | Should BeExactly 'Done'
            (Stage @{ Scan = 'Blocked' }).Text | Should BeExactly 'Scan blocked'
            (Stage @{ Scan = 'Blocked' }).Level | Should BeExactly 'Fail'
            (Stage @{ Approval = 'Needed' }).Text | Should BeExactly 'Needs approval'
            (Stage @{ Approval = '' }).Text | Should BeExactly 'To analyze'
            (Stage @{ Test = 'Failed' }).Text | Should BeExactly 'Test failed'
            (Stage @{ Test = 'Running (Install)' }).Text | Should BeExactly 'Testing'
            (Stage @{ Published = ''; Test = ''; Lab = 'Failed' }).Text | Should BeExactly 'To publish'
            (Stage @{ Promoted = '' }).Text | Should BeExactly 'To promote'
            (Stage @{ Status = 'UpToDate' }).Text | Should BeExactly ''
        }
    }
    It 'adds friendly status, KEV, overdue and attention fields to a status row' {
        $row = [pscustomobject]@{ Status = 'SourceBroken'; Latest = ''; KEV = $true; Overdue = $false }
        $out = & (Get-Module AUP.Gui) { param($Row) $Row | ConvertTo-AUPGuiRow } $row
        $out.StatusText | Should BeExactly 'Source broken'
        $out.Exploited | Should BeExactly 'Yes'
        $out.OverdueText | Should BeExactly 'No'
        $out.Stage | Should BeExactly ''
        $out.Attention | Should BeExactly 'No'
        $blank = InModuleScope AUP.Gui { [pscustomobject]@{ Status = ''; KEV = $null; Overdue = $true } | ConvertTo-AUPGuiRow }
        $blank.StatusText | Should BeExactly 'Not checked'
        $blank.Exploited | Should BeExactly ''
        $blank.OverdueText | Should BeExactly 'Yes'
    }
    It 'shows the preset columns plus Exclude and App, in grid order' {
        InModuleScope AUP.Gui {
            $all = @('Exclude', 'App', 'Id', 'Publisher', 'Deployed', 'Latest', 'Status', 'Pipeline', 'CVEs', 'KEV', 'Downloaded')
            (Get-AUPGuiPresetColumns -Preset Overview -All $all) -join ',' | Should BeExactly 'Exclude,App,Deployed,Latest,Status,Pipeline,KEV'
            (Get-AUPGuiPresetColumns -Preset All -All $all).Count | Should Be $all.Count
            { Get-AUPGuiPresetColumns -Preset Nope -All $all } | Should Throw 'Unknown column preset'
        }
    }
    It 'names only columns the grid has in its presets, and has a control for every chip' {
        [xml]$xaml = Get-Content -Raw -Path (Join-Path $moduleRoot 'AUP.Gui\MainWindow.xaml')
        $headers = @($xaml.SelectNodes('//*[local-name()="DataGrid"]//*[@Header]') | ForEach-Object { $_.Header })
        $names = @($xaml.SelectNodes('//*[@*[local-name()="Name"]]') | ForEach-Object { $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') })
        & (Get-Module AUP.Gui) {
            param($Headers, $Names)
            foreach ($preset in $script:ColumnPresets.Values) { foreach ($column in $preset) { if ($column -ne '*') { $Headers -contains $column | Should Be $true } } }
            foreach ($column in $script:FixedColumns) { $Headers -contains $column | Should Be $true }
            foreach ($chip in $script:Chips.Keys) { $Names -contains $chip | Should Be $true }
        } $headers $names
    }
    It 'counts the summary over apps that are not excluded, and toggles chip filters' {
        InModuleScope AUP.Gui {
            $rows = @(
                [pscustomobject]@{ Ignored = $false; StatusText = 'Update available'; Exploited = 'Yes'; OverdueText = 'Yes'; Attention = 'No' }
                [pscustomobject]@{ Ignored = $false; StatusText = 'Source broken';    Exploited = '';    OverdueText = 'No';  Attention = 'No' }
                [pscustomobject]@{ Ignored = $true;  StatusText = 'Update available'; Exploited = 'Yes'; OverdueText = 'Yes'; Attention = 'Yes' }
            )
            $summary = Get-AUPGuiSummary -Rows $rows
            $summary.Apps | Should Be 2
            $summary.ChipUpdates | Should Be 1
            $summary.ChipKev | Should Be 1
            $summary.ChipAction | Should Be 0
            $summary.ChipSource | Should Be 1

            $filters = @{}
            Set-AUPGuiChipFilter -Name ChipSource -On $true -Filters $filters
            Test-AUPGuiChipActive -Name ChipSource -Filters $filters | Should Be $true
            Test-AUPGuiChipActive -Name ChipUpdates -Filters $filters | Should Be $false   # same column, other values
            (@($rows | Where-Object { Test-AUPGuiRowFilter -Row $_ -Filters $filters })).Count | Should Be 1
            Set-AUPGuiChipFilter -Name ChipUpdates -On $true -Filters $filters   # replaces the Status filter
            Test-AUPGuiChipActive -Name ChipSource -Filters $filters | Should Be $false
            Set-AUPGuiChipFilter -Name ChipUpdates -On $false -Filters $filters
            $filters.Count | Should Be 0
        }
    }
}

Describe 'Detail pane (UI-3)' {
    function New-TestApp {
        $app = New-AUPAppRecord -Id 'app' -AppName 'App' -Publisher 'Pub'
        $app.State.LatestVersion = '2.0'; $app.State.LatestSource = 'WinGet'; $app.State.Status = 'UpdateAvailable'
        $app.Analysis = [pscustomobject]@{
            File = 'C:\setup.exe'; InstallerType = 'NSIS'; PayloadMode = 'Direct'; ProductCode = ''; ProductName = 'App'; ProductVersion = '2.0'
            Scope = 'Machine'; InstallArgs = '/S'; UninstallArgs = '/S'; UninstallMethod = 'Arp'; SwitchSource = 'Database'; Packageable = $true
            Detection = [pscustomobject]@{ Type = 'ArpEntry'; DisplayName = 'App*'; Version = '2.0' }; Notes = ''; ForVersion = '2.0'
        }
        $app
    }
    It 'lists a single error under its stage, not split into letters' {
        $app = New-TestApp
        $app.State.DownloadError = 'HTTP 403'
        $errors = @(Get-AUPAppDetailSections -App $app)[0]
        $errors.Title | Should BeExactly 'Last errors'
        $errors.Rows.Count | Should Be 1
        $errors.Rows[0].Label | Should BeExactly 'Download'
        $errors.Rows[0].Value | Should BeExactly 'HTTP 403'
    }
    It 'shows a check error as a lookup note when a version was still found' {
        $app = New-TestApp
        $app.State.LastError = 'Evergreen: no manifest'
        $sections = @(Get-AUPAppDetailSections -App $app)
        @($sections | Where-Object { $_.Title -eq 'Last errors' }).Count | Should Be 0
        $note = @($sections | Where-Object { $_.Title -eq 'Version' })[0].Rows | Where-Object { $_.Label -eq 'Lookup notes' }
        $note.Value | Should BeExactly 'Evergreen: no manifest'
        $note.Level | Should BeExactly 'Warn'
        $app.State.Status = 'NoSourceFound'
        @(Get-AUPAppDetailSections -App $app)[0].Title | Should BeExactly 'Last errors'
    }
    It 'links CVEs to NVD and marks paths and known-exploited ones' {
        $app = New-TestApp
        $app.State.DownloadedFile = 'C:\dl\setup.exe'
        $app.Vulnerability = [pscustomobject]@{ Cpe = 'cpe:2.3:a:v:p'; CpeSource = ''; Status = 'Checked'; DeployedVersion = '1.0'; DeployedCount = 1; MaxCvss = 9.8; MaxEpss = 0.5
            LatestVersion = '2.0'; FixedCount = 1; LatestCount = 0; Kev = $true; KevIds = @('CVE-2025-1'); CheckedAt = 'now'; Source = 'NVD'
            Top = @([pscustomobject]@{ Id = 'CVE-2025-1'; Cvss = 9.8; Severity = 'CRITICAL'; Epss = 0.5; Kev = $true }) }
        $sections = @(Get-AUPAppDetailSections -App $app)
        $cve = @($sections | Where-Object { $_.Title -eq 'CVEs' })[0].Rows | Where-Object { $_.Kind -eq 'Cve' }
        $cve.Url | Should BeExactly 'https://nvd.nist.gov/vuln/detail/CVE-2025-1'
        $cve.Kev | Should Be $true
        (@($sections | Where-Object { $_.Title -eq 'Download' })[0].Rows | Where-Object { $_.Label -eq 'File' }).Kind | Should BeExactly 'Path'
        $text = Get-AUPAppDetailText -App $app
        $text | Should Match '^App'
        $text | Should Match 'CVE-2025-1:\s+CVSS 9\.8 CRITICAL, EPSS 0\.5, KEV'
    }
    It 'enables and highlights the actions the app is waiting for' {
        InModuleScope AUP.Gui {
            $app = New-AUPAppRecord -Id 'app' -AppName 'App' -Publisher 'Pub'
            $fit = Get-AUPGuiAppActions -App $app
            $fit.Approve.Enabled | Should Be $false
            $fit.Approve.Why | Should Match 'Run Analyze first'
            $fit.Override.Enabled | Should Be $false
            $fit.Supersede.Enabled | Should Be $false
            $fit.Promote.Enabled | Should Be $false

            $app.Analysis = [pscustomobject]@{
                File = 'C:\setup.exe'; InstallerType = 'NSIS'; PayloadMode = 'Direct'; ProductCode = ''; ProductName = 'App'; ProductVersion = '2.0'
                Scope = 'Machine'; InstallArgs = '/S'; UninstallArgs = '/S'; UninstallMethod = 'Arp'; SwitchSource = 'Database'; Packageable = $true
                Detection = [pscustomobject]@{ Type = 'ArpEntry'; DisplayName = 'App*'; Version = '2.0' }; Notes = ''; ForVersion = '2.0'
            }
            $app.Security.Verdict = 'Blocked'; $app.Security.Sha256 = 'AB'
            $app.State.PublishedName = 'App 2.0'; $app.State.PublishedVersion = '2.0'; $app.Test.Status = 'Passed'
            $fit = Get-AUPGuiAppActions -App $app
            $fit.Approve.Enabled | Should Be $true
            $fit.Approve.Highlight | Should Be $true
            $fit.Override.Highlight | Should Be $true
            $fit.Supersede.Enabled | Should Be $true
            $fit.Promote.Highlight | Should Be $true

            $app.Security.Verdict = 'Pass'
            (Get-AUPGuiAppActions -App $app).Override.Enabled | Should Be $false
        }
    }
}

Describe 'Settings (UI-4)' {
    $gui = Get-Module AUP.Gui
    $settings = [pscustomobject][ordered]@{
        DefaultArchitecture = 'x64'; Sources = @('WinGet', 'GitHub'); NoIdLookup = $false; ReviewEveryDays = 30
        SupersedenceMode = 'Manual'; LabVms = @([pscustomobject]@{ Name = 'VM1'; Transport = 'WinRM' }); FutureSetting = 'x'; DataPath = 'C:\d'
    }

    It 'gives every known setting a friendly label, a known section and unique labels per section' {
        $fields = & $gui { $script:SettingFields }
        $groups = & $gui { @($script:SettingGroups.Keys) }
        foreach ($field in $fields) {
            $field.Label | Should Not BeNullOrEmpty
            $groups -contains $field.Group | Should Be $true
        }
        foreach ($group in ($fields | Group-Object { $_.Group })) {
            @($group.Group | ForEach-Object { $_.Label } | Select-Object -Unique).Count | Should Be $group.Count
        }
    }
    It 'labels fields, keeps the key for unknown settings and puts sections in navigation order' {
        $fields = @(Get-AUPSettingsFields -Settings $settings)
        ($fields | Where-Object Key -eq 'ReviewEveryDays').Label | Should BeExactly 'Overdue after (days)'
        ($fields | Where-Object Key -eq 'FutureSetting').Label | Should BeExactly 'FutureSetting'
        $names = & $gui { param($f) @(Get-AUPGuiSettingGroups -Fields $f | ForEach-Object { $_.Name }) } $fields
        ($names -join ',') | Should BeExactly 'General,ConfigMgr,Testing,Other'
    }
    It 'names the label and the key in errors' {
        $result = ConvertFrom-AUPSettingsFields -Settings $settings -Values @{ ReviewEveryDays = 'soon' }
        $result.Errors | Should BeExactly 'Overdue after (days) (ReviewEveryDays) must be a whole number of 0 or more.'
    }
    It 'counts only real changes, ignoring spacing the save would drop' {
        $same = @{ DefaultArchitecture = 'x64'; Sources = 'WinGet ,GitHub'; NoIdLookup = $false; ReviewEveryDays = ' 30 '; FutureSetting = 'x '
                   LabVms = (ConvertTo-Json -InputObject @($settings.LabVms) -Compress) }
        $changes = & $gui { param($s, $v) @(Get-AUPSettingsChanges -Settings $s -Values $v) } $settings $same
        $changes.Count | Should Be 0
        $changes = & $gui { param($s, $v) @(Get-AUPSettingsChanges -Settings $s -Values $v) } $settings @{ NoIdLookup = $true; Sources = 'WinGet'; ReviewEveryDays = '14' }
        (($changes | ForEach-Object { $_.Key } | Sort-Object) -join ',') | Should BeExactly 'NoIdLookup,ReviewEveryDays,Sources'
        ($changes | Where-Object Key -eq 'NoIdLookup').Group | Should BeExactly 'General'
    }
    It 'prompts with the changed settings before discarding them' {
        $one = & $gui { Format-AUPGuiUnsavedSettings -Changes @([pscustomobject]@{ Label = 'Retries' }) -Doing 'Reload the settings' }
        $one | Should Match 'changed a setting .* Retries\.'
        $one | Should Match 'Reload the settings and discard the changes\?$'
        $many = & $gui { Format-AUPGuiUnsavedSettings -Changes @('A', 'B', 'C', 'D', 'E', 'F' | ForEach-Object { [pscustomobject]@{ Label = $_ } }) -Doing 'Close' }
        $many | Should Match '6 settings .*A, B, C, D and 2 more\.'
        (& $gui { Format-AUPGuiUnsavedSettings -Changes @() -Doing 'Close' }) | Should BeExactly ''
    }
    It 'offers every key the tool stores, BIOS passwords included' {
        $secretNames = @(Get-AUPSecretNames | ForEach-Object { $_.Name })
        $keyNames = @(& $gui { $script:KeyFields | ForEach-Object { $_.Name } })
        (($secretNames | Sort-Object) -join ',') | Should BeExactly (($keyNames | Sort-Object) -join ',')
        $keyNames -contains 'BIOS_NEW_PASSWORD' | Should Be $true
    }
    It 'asks to remove exactly the keys that are stored' {
        Mock -ModuleName AUP.Gui Get-AUPSecretNames {
            [pscustomobject]@{ Name = 'GITHUB_TOKEN'; Stored = $true }; [pscustomobject]@{ Name = 'NVD_API_KEY'; Stored = $false }
            [pscustomobject]@{ Name = 'SMTP_PASSWORD'; Stored = $true }; [pscustomobject]@{ Name = 'BIOS_PASSWORD'; Stored = $true }
            [pscustomobject]@{ Name = 'BIOS_NEW_PASSWORD'; Stored = $false }
        }
        $keys = @(& $gui { Get-AUPGuiKeyFields })
        ($keys | Where-Object Name -eq 'BIOS_PASSWORD').Stored | Should Be $true
        $message = & $gui { param($k) Format-AUPGuiRemoveKeys -Keys $k } $keys
        $message | Should Match '^Remove your stored keys \(GitHub token, SMTP password and BIOS password\)\?'
        $message | Should Not Match 'NVD'
        (& $gui { param($k) Format-AUPGuiRemoveKeys -Keys $k } @($keys | Where-Object Name -eq 'NVD_API_KEY')) | Should BeExactly ''
        (& $gui { param($k) Format-AUPGuiRemoveKeys -Keys $k } @($keys | Where-Object Name -eq 'GITHUB_TOKEN')) | Should Match '^Remove your stored key \(GitHub token\)\?'
    }
}

Describe 'Help, theme and shortcuts (UI-5)' {
    $gui = Get-Module AUP.Gui

    It 'reads headings with GitHub anchors, paragraphs, line breaks, rules, quotes and code' {
        $md = "# Title`n`nOne line`nsame paragraph.  `nNew line.`n`n## Run on, Force`n## Run on, Force`n---`n> A note`n``````powershell`nGet-Item x`n  indented`n``````"
        $blocks = @(& $gui { param($t) ConvertFrom-AUPMarkdown -Text $t } $md)
        ($blocks | ForEach-Object { $_.Type }) -join ',' | Should BeExactly 'Heading,Paragraph,Heading,Heading,Rule,Quote,Code'
        $blocks[0].Level | Should Be 1
        $blocks[1].Text | Should BeExactly "One line same paragraph.`nNew line."
        $blocks[2].Anchor | Should BeExactly 'run-on-force'
        $blocks[3].Anchor | Should BeExactly 'run-on-force-1'
        $blocks[5].Text | Should BeExactly 'A note'
        $blocks[6].Language | Should BeExactly 'powershell'
        $blocks[6].Text | Should BeExactly "Get-Item x`n  indented"
    }
    It 'reads nested bullet and numbered lists with their text' {
        $md = "1. **Import** first`n2. Then check`n   - nested item`n     continued`n3. Last`n`n- other list"
        $blocks = @(& $gui { param($t) ConvertFrom-AUPMarkdown -Text $t } $md)
        $blocks.Count | Should Be 1   # a blank line followed by another item continues the list
        $items = @($blocks[0].Items)
        $items.Count | Should Be 5
        $items[0].Text | Should BeExactly '**Import** first'
        $items[0].Ordered | Should Be $true
        $items[2].Level | Should Be 1
        $items[2].Text | Should BeExactly 'nested item continued'
        $items[2].Ordered | Should Be $false
        $items[3].Level | Should Be 0
    }
    It 'reads tables, padding short rows and keeping escaped pipes' {
        $md = "| Key | Action |`n|---|:---:|`n| **F5** | Refresh |`n| a \| b |`n`nAfter"
        $blocks = @(& $gui { param($t) ConvertFrom-AUPMarkdown -Text $t } $md)
        $blocks[0].Type | Should BeExactly 'Table'
        ($blocks[0].Header -join '/') | Should BeExactly 'Key/Action'
        $blocks[0].Rows.Count | Should Be 2
        ($blocks[0].Rows[1] -join '/') | Should BeExactly 'a | b/'
        $blocks[1].Text | Should BeExactly 'After'
    }
    It 'splits inline bold, italic, code and links, and leaves underscores inside words alone' {
        $spans = @(& $gui { ConvertFrom-AUPMarkdownInline -Text 'Set **GITHUB_TOKEN** in `secrets.json`, see [Roles](#roles) or *this* snake_case_word \*not\*' })
        ($spans | ForEach-Object { "$($_.Kind):$($_.Text):$([int]$_.Bold)$([int]$_.Italic)" }) -join '|' |
            Should BeExactly 'Text:Set :00|Text:GITHUB_TOKEN:10|Text: in :00|Code:secrets.json:00|Text:, see :00|Link:Roles:00|Text: or :00|Text:this:01|Text: snake_case_word :00|Text:*:00|Text:not:00|Text:*:00'
        ($spans | Where-Object Kind -eq 'Link').Url | Should BeExactly '#roles'
        (& $gui { Get-AUPMarkdownAnchor -Text 'Run on, Force and [filters](x)' }) | Should BeExactly 'run-on-force-and-filters'
    }
    It 'reads every block of INSTRUCTIONS.md, and every link in it has a target' {
        $path = Join-Path $PSScriptRoot '..\INSTRUCTIONS.md'
        $blocks = @(& $gui { param($p) ConvertFrom-AUPMarkdown -Text ([IO.File]::ReadAllText($p)) } $path)
        @($blocks | Where-Object Type -eq 'Heading').Count | Should BeGreaterThan 15
        @($blocks | Where-Object Type -eq 'Table').Count | Should BeGreaterThan 5
        $anchors = @($blocks | Where-Object Type -eq 'Heading' | ForEach-Object { $_.Anchor })
        $texts = @($blocks | ForEach-Object { $_.Text; $_.Header; @($_.Rows | ForEach-Object { $_ }); @($_.Items | ForEach-Object { $_.Text }) } | Where-Object { $_ })
        $links = @($texts | ForEach-Object { & $gui { param($t) ConvertFrom-AUPMarkdownInline -Text $t } $_ } | Where-Object Kind -eq 'Link')
        $links.Count | Should BeGreaterThan 10
        foreach ($link in $links) {
            if ($link.Url.StartsWith('#')) { $anchors -contains $link.Url.Substring(1) | Should Be $true }
            else { Test-Path (Join-Path (Split-Path $path) $link.Url) | Should Be $true }
        }
        # ASCII only, as the other repository files
        [IO.File]::ReadAllText($path) -match '[^\x00-\x7F]' | Should Be $false
    }
    It 'keeps button, header, status and row text readable (contrast 4.5:1) in both themes' {
        $palettes = & $gui { $script:ThemeBrushes }
        foreach ($theme in 'Light', 'Dark') {
            $p = $palettes[$theme]
            foreach ($pair in @('ButtonText/Button', 'ButtonText/ButtonHover', 'ButtonText/ButtonPressed', 'AccentText/Accent', 'AccentText/AccentHover',
                                'AccentText/AccentPressed', 'GridHeaderText/GridHeader', 'SelectionText/Selection', 'Fail/Selection', 'Warn/Selection', 'Done/Selection', 'Fail/Row', 'Fail/RowAlt', 'Warn/Row', 'Warn/RowAlt', 'Done/Row', 'Done/RowAlt')) {
                $fg, $bg = $pair -split '/'
                $ratio = & $gui { param($a, $b) Get-AUPContrastRatio $a $b } $p["AUP.Brushes.$fg"] $p["AUP.Brushes.$bg"]
                if ($ratio -lt 4.5) { throw "$theme $pair contrast $ratio" }
            }
            # Both palettes set the same brushes
            (@($p.Keys) -join ',') | Should BeExactly (@($palettes.Light.Keys) -join ',')
        }
        (& $gui { Get-AUPContrastRatio '#000000' '#FFFFFF' }) | Should Be 21
    }
    It 'shows PSADT (no-config) for the PSADTNoConfig format and maps it back' {
        (& $gui { @($script:FormatLabels.Values) -join '|' }) | Should BeExactly 'Auto|Plain|PSADT|PSADT (no-config)'
        (& $gui { Get-AUPGuiFormatLabel 'PSADTNoConfig' }) | Should BeExactly 'PSADT (no-config)'
        (& $gui { ConvertFrom-AUPGuiFormatLabel 'PSADT (no-config)' }) | Should BeExactly 'PSADTNoConfig'
        (& $gui { ConvertFrom-AUPGuiFormatLabel 'Plain' }) | Should BeExactly 'Plain'
    }
    It 'maps F5, Ctrl+F and Esc and ignores other keys' {
        (& $gui { Get-AUPGuiShortcut -Key F5 }) | Should BeExactly 'Refresh'
        (& $gui { Get-AUPGuiShortcut -Key F -Modifiers Control }) | Should BeExactly 'Find'
        (& $gui { Get-AUPGuiShortcut -Key Escape }) | Should BeExactly 'Cancel'
        (& $gui { Get-AUPGuiShortcut -Key F }) | Should BeExactly ''
        (& $gui { Get-AUPGuiShortcut -Key F -Modifiers 'Control, Shift' }) | Should BeExactly ''
        (& $gui { Get-AUPGuiShortcut -Key F5 -Modifiers Control }) | Should BeExactly ''
    }
    It 'treats [ and ] in the filter box as text and explains the box' {
        $pattern = & $gui { ConvertTo-AUPGuiFilterPattern -Text 'App [x64]' }
        'My App [x64] tool' -like $pattern | Should Be $true
        'My App x tool' -like $pattern | Should Be $false
        $help = & $gui { $script:FilterBoxHelp }
        foreach ($word in 'name', 'publisher', 'status', 'column filters', 'Ctrl+F', 'Clear filters') { $help | Should Match ([regex]::Escape($word)) }
    }
    It 'has example FAQ entries and the About details from one place' {
        @(& $gui { Get-AUPGuiFaq }).Count | Should BeGreaterThan 3
        $info = Get-AUPAppInfo
        "$($info.Name)|$($info.Author)" | Should BeExactly 'AppUpdatePipeline|TSouth'
        $info.Version | Should Match '^\d+\.\d+\.\d+$'
        $info.Date | Should Match '^\d{4}-\d{2}-\d{2}$'
        # Every module manifest carries the release version shown in About
        foreach ($manifest in Get-ChildItem (Join-Path $PSScriptRoot '..\Modules') -Recurse -Filter '*.psd1') {
            (Import-PowerShellDataFile $manifest.FullName).ModuleVersion | Should BeExactly $info.Version
        }
        (& $gui { Format-AUPGuiQuestionsHeader -Questions @() }) | Should BeExactly 'Submitted questions (none yet)'
        (& $gui { Format-AUPGuiQuestionsHeader -Questions @([pscustomobject]@{ Status = 'Open' }, [pscustomobject]@{ Status = 'Answered' }, [pscustomobject]@{ Status = 'Open' }) }) |
            Should BeExactly 'Submitted questions (2 open, 1 answered)'
    }
    It 'in the window: -Dark does not save the theme, a toggle does; Help and the instructions render' {
        $data = Join-Path $TestDrive 'ui5data'
        New-Item -ItemType Directory -Path $data | Out-Null
        $check = Join-Path $TestDrive 'ui5-check.ps1'
        Set-Content -Path $check -Encoding ASCII -Value @"
foreach (`$name in 'AUP.Shared', 'AUP.Catalog', 'AUP.Gui') { Import-Module "$moduleRoot\`$name\`$name.psd1" -Force }
& (Get-Module AUP.Gui) {
    # Record theme saves instead of writing HKCU
    `$script:Saved = New-Object Collections.Generic.List[string]
    function script:Set-AUPUserPreference { param(`$Name, `$Value) `$script:Saved.Add("`$Name=`$Value") }
    Initialize-AUPMainWindow -DataPath '$data' -Dark
    `$c = `$script:State.Controls
    "dark=`$(`$c.ThemeSwitch.IsOn) savedAfterStart=`$(`$script:Saved.Count) button=`$(`$script:State.Window.Resources['AUP.Brushes.Button'].Color)"
    `$c.ThemeSwitch.IsOn = `$false
    "savedAfterToggle=`$(`$script:Saved -join ',') button=`$(`$script:State.Window.Resources['AUP.Brushes.Button'].Color)"
    "nav=`$(@(`$c.SettingsNav.Items | ForEach-Object { `$_.Tag })[-2..-1] -join ',')"
    `$c.SettingsNav.SelectedItem = @(`$c.SettingsNav.Items | Where-Object { `$_.Tag -eq 'Help' })[0]
    "help=`$(`$c.HelpHost.Visibility) settings=`$(`$c.SettingsScroll.Visibility) about=`$(`$c.AboutName.Text)/`$(`$c.AboutVersion.Text) faq=`$(`$c.FaqPanel.Children.Count)"
    Show-AUPGuiHelpDocument
    `$doc = `$c.HelpViewer.Document
    "doc=`$(`$doc.Blocks.Count) anchors=`$(`$script:State.HelpAnchors.ContainsKey('keyboard-shortcuts')) shown=`$(`$c.HelpDocument.Visibility)"
    Invoke-AUPGuiHelpLink -Target '#roles'
    try { Invoke-AUPGuiHelpLink -Target 'file:///c:/windows/notepad.exe' } catch { "refused=`$(`$_.Exception.Message -like 'Only web links*')" }
    `$script:State.Role = [pscustomobject]@{ Role = 'Viewer'; User = 'CORP\v' }
    `$c.QuestionBox.Text = 'Where is the log?'
    Submit-AUPGuiQuestion
    "questions=`$(@(Get-AUPQuestions -DataPath '$data').Count) header=`$(`$c.QuestionsHeader.Text) box='`$(`$c.QuestionBox.Text)'"
}
"@
        $output = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -STA -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $check 2>&1
        $text = $output -join "`n"
        $text | Should Match 'dark=True savedAfterStart=0 button=#FF3A424D'
        $text | Should Match 'savedAfterToggle=Theme=Light\.Blue button=#FFD6DDE6'
        $text | Should Match 'nav=Your keys,Help'
        $text | Should Match 'help=Visible settings=Collapsed about=AppUpdatePipeline/\d+\.\d+\.\d+ faq=12'
        $text | Should Match 'doc=\d{2,} anchors=True shown=Visible'
        $text | Should Match 'refused=True'
        $text | Should Match "questions=1 header=Submitted questions \(1 open, 0 answered\) box=''"
    }
    It 'in the window: a dragged divider never hides the grid or pushes the details pane out, and double-click resets' {
        $data = Join-Path $TestDrive 'splitdata'
        New-Item -ItemType Directory -Path $data | Out-Null
        $check = Join-Path $TestDrive 'split-check.ps1'
        Set-Content -Path $check -Encoding ASCII -Value @"
foreach (`$name in 'AUP.Shared', 'AUP.Catalog', 'AUP.Gui') { Import-Module "$moduleRoot\`$name\`$name.psd1" -Force }
& (Get-Module AUP.Gui) {
    function script:Set-AUPUserPreference { param(`$Name, `$Value) }
    Initialize-AUPMainWindow -DataPath '$data'
    `$w = `$script:State.Window; `$w.Width = 1440; `$w.Height = 900
    Show-AUPGuiOffscreen
    `$split = `$script:State.Controls.AppSplitter
    `$cols = `$split.Parent.ColumnDefinitions
    "splitter=`$(`$split.ActualWidth) cursor=`$(`$split.Cursor)"
    foreach (`$dx in -3000, 3000) {
        `$split.RaiseEvent([Windows.Controls.Primitives.DragStartedEventArgs]::new(0, 0))
        `$split.RaiseEvent([Windows.Controls.Primitives.DragDeltaEventArgs]::new(`$dx, 0))
        `$split.RaiseEvent([Windows.Controls.Primitives.DragCompletedEventArgs]::new(`$dx, 0, `$false))
        `$w.UpdateLayout()
        "drag`$dx grid=`$([int]`$cols[0].ActualWidth) fits=`$(`$cols[0].ActualWidth + `$cols[1].ActualWidth + `$cols[2].ActualWidth -le `$split.Parent.ActualWidth + 1) pane=`$([int]`$cols[2].ActualWidth)"
    }
    `$dbl = [Windows.Input.MouseButtonEventArgs]::new([Windows.Input.Mouse]::PrimaryDevice, 0, [Windows.Input.MouseButton]::Left)
    `$dbl.RoutedEvent = [Windows.Controls.Control]::MouseDoubleClickEvent
    `$split.RaiseEvent(`$dbl)
    `$w.UpdateLayout()
    "reset pane=`$([int]`$cols[2].ActualWidth)"
    `$script:State.Window.Close()
}
"@
        $output = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -STA -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $check 2>&1
        $text = $output -join "`n"
        $text | Should Match 'splitter=7 cursor=SizeWE'
        $text | Should Match 'drag-3000 grid=360 fits=True'
        $text | Should Match 'drag3000 grid=\d+ fits=True pane=280'
        $text | Should Match 'reset pane=460'
    }
}

Describe 'Drivers and BIOS tabs (UI-6)' {
    $gui = Get-Module AUP.Gui
    # A driver model as drivers.json holds it, in a given state
    function New-Model([string]$Status = '', [string]$Latest = '', [string]$Downloaded = '', [string]$Packaged = '', [string]$Err = '', [string]$Model = 'Latitude 5440') {
        [pscustomobject]@{
            Id = 'dell-latitude-5440-windows11'; Make = 'Dell'; Model = $Model; SystemIds = @('0C04'); Os = 'Windows11'; OsRelease = '24H2'; Arch = 'x64'
            Enabled = $true; Devices = 12; Source = 'ConfigMgr'; Status = $Status; Error = $Err
            Latest = $(if ($Latest) { [pscustomobject]@{ ReleaseId = $Latest; Version = 'A14'; Released = '2026-05-25'; Size = 2136MB; OsRelease = '24H2'; Name = 'pack'; Url = 'https://example.invalid/p.exe' } })
            Download = $(if ($Downloaded) { [pscustomobject]@{ ReleaseId = $Downloaded; File = 'C:\d\p.exe'; At = '2026-12-06T10:00:00Z' } })
            Package = $(if ($Packaged) { [pscustomobject]@{ ReleaseId = $Packaged; Mode = 'Package'; PackageId = 'CHQ00026'; Name = 'Drivers - Dell Latitude 5440'; Source = '\\s\d'; InfCount = 101; Distributed = $true; At = '2026-12-06T11:00:00Z' } })
        }
    }
    function New-Profile([int]$Version = 1, [int]$PackagedVersion = 0, [switch]$ChangePassword) {
        [pscustomobject]@{
            Id = 'dell-baseline'; Name = 'Baseline'; Vendor = 'Dell'; Description = ''; Version = $Version; ChangePassword = [bool]$ChangePassword
            Settings = @([pscustomobject]@{ Name = 'SecureBoot'; Value = 'Enabled' }, [pscustomobject]@{ Name = 'WakeOnLan'; Value = 'Disabled' })
            Package = $(if ($PackagedVersion) { [pscustomobject]@{ Version = $PackagedVersion; PackageId = 'CHQ00029'; Name = 'BIOS - Dell - Baseline v1'; Source = '\\s\b'; CctkVersion = '5.2.1.16'; Distributed = $true; At = '2026-12-04T23:10:00Z' } })
            Changed = '2026-12-06T10:00:00Z'
        }
    }

    It 'runs the hub actions with the hub scripts, on -ModelId and -ProfileId' {
        $paths = & $gui { $script:ScriptPaths }
        foreach ($name in 'Drivers', 'Bios') { Test-Path -LiteralPath $paths[$name] | Should Be $true }
        (Get-AUPGuiAction DriverCheck).Script | Should BeExactly 'Drivers'
        (Get-AUPGuiAction BiosSimulate).Script | Should BeExactly 'Bios'
        (Get-AUPGuiAction Check).Script | Should BeExactly 'App'
        $all = ConvertTo-AUPGuiParameters -Action DriverCheck -SelectedIds @('m1')
        $all.ContainsKey('ModelId') | Should Be $false
        (ConvertTo-AUPGuiParameters -Action DriverDownload -SelectedIds @('m1', 'm2') -Scope Selected).ModelId -join ',' | Should BeExactly 'm1,m2'
        (ConvertTo-AUPGuiParameters -Action BiosPackage -SelectedIds @('p1') -Scope Selected).ProfileId | Should BeExactly 'p1'
        { ConvertTo-AUPGuiParameters -Action DriverCheck -Scope Selected } | Should Throw "'Run on: Selected models' is chosen, but no model is selected."
        # Visible (filters) is for apps only
        (ConvertTo-AUPGuiParameters -Action DriverCheck -Scope Visible -Filtered -VisibleIds @('x')).ContainsKey('AppFilter') | Should Be $false
    }
    It 'passes Force to the drivers hub but never to the BIOS hub, and the password switches' {
        (ConvertTo-AUPGuiParameters -Action DriverDownload -Force).Force | Should Be $true
        (ConvertTo-AUPGuiParameters -Action BiosSimulate -Force).ContainsKey('Force') | Should Be $false
        (ConvertTo-AUPGuiParameters -Action DriverImport).FromSccm | Should Be $true
        (ConvertTo-AUPGuiParameters -Action BiosPasswordPreview).WhatIf | Should Be $true
        (ConvertTo-AUPGuiParameters -Action BiosPasswordRemove).RemovePassword | Should Be $true
        $set = ConvertTo-AUPGuiParameters -Action BiosPasswordSet
        $set.ContainsKey('WhatIf') -or $set.ContainsKey('RemovePassword') | Should Be $false
        (Get-AUPGuiAction BiosPasswordSet).Confirm | Should Match '\{BiosPasswordCollection\}'
        (Get-AUPGuiAction DriverPackage).Confirm | Should Match '\{DriverSourceShare\}'
    }
    It 'gates the hub actions by the hub roles' {
        Test-AUPGuiActionAllowed -Name DriverCheck -Role Viewer | Should Be $false
        Test-AUPGuiActionAllowed -Name DriverAdd -Role Operator | Should Be $true
        Test-AUPGuiActionAllowed -Name DriverPackage -Role Operator | Should Be $false
        Test-AUPGuiActionAllowed -Name BiosSimulate -Role Operator | Should Be $true
        Test-AUPGuiActionAllowed -Name BiosPackage -Role Operator | Should Be $false
        foreach ($name in 'BiosPasswordPreview', 'BiosPasswordSet', 'BiosPasswordRemove') {
            Test-AUPGuiActionAllowed -Name $name -Role Operator | Should Be $false
            Test-AUPGuiActionAllowed -Name $name -Role Admin | Should Be $true
        }
    }
    It 'puts the Drivers and BIOS tabs after Applications, with their actions' {
        [xml]$xaml = Get-Content -Raw -Path (Join-Path $moduleRoot 'AUP.Gui\MainWindow.xaml')
        $headers = @($xaml.SelectNodes('//*[local-name()="TabItem"]') | ForEach-Object { $_.Header })
        ($headers -join ',') | Should BeExactly 'Applications,Drivers,BIOS,Settings,Audit log'
        $controls = Get-AUPGuiActionControls
        foreach ($name in 'MnuDriverImport', 'MnuDriverAdd', 'BtnDriverCheck', 'BtnDriverDownload', 'BtnDriverPackage', 'BtnBiosProfile', 'BtnBiosSimulate', 'BtnBiosPackage', 'MnuBiosPasswordSet') {
            $controls.Contains($name) | Should Be $true
        }
    }
    It 'shows each driver model state as a status and a next step' {
        $rows = & $gui {
            param($models) $models | ConvertTo-AUPGuiDriverRow
        } @(
            (New-Model)
            (New-Model -Status UpdateAvailable -Latest '3M32T')
            (New-Model -Status UpdateAvailable -Latest '3M32T' -Downloaded '3M32T')
            (New-Model -Status UpdateAvailable -Latest '3M32T' -Downloaded '3M32T' -Err 'Access denied')
            (New-Model -Status UpdateAvailable -Latest '3M32T' -Err 'Hash mismatch')
            (New-Model -Status UpToDate -Latest '3M32T' -Downloaded '3M32T' -Packaged '3M32T')
            (New-Model -Status NoPack -Err 'No Windows11 x64 pack')
            (New-Model -Status Failed -Err 'Dell catalog not available')
        )
        ($rows | ForEach-Object { "$($_.StatusText)/$($_.Stage)/$($_.StageLevel)" }) -join '|' | Should BeExactly (
            'Not checked/To check/|Update available/To download/|Update available/To package/|Update available/Package failed/Fail|' +
            'Update available/Download failed/Fail|Up to date/Packaged/Done|No pack found/No pack for this model/Warn|Check failed/Check failed/Fail')
        $rows[5].Packaged | Should BeExactly '3M32T (CHQ00026)'
        $rows[1].SizeMB | Should Be 2136
        $rows[1].Os | Should BeExactly 'Windows 11 24H2'
        $rows[1].Latest | Should BeExactly '3M32T A14'
    }
    It 'sums the models up and names a model without the make twice' {
        & $gui { Format-AUPGuiDriverSummary -Rows @() } | Should Match '^No models yet'
        $text = & $gui {
            param($models) Format-AUPGuiDriverSummary -Rows @($models | ConvertTo-AUPGuiDriverRow)
        } @((New-Model -Status UpdateAvailable -Latest 'a'), (New-Model -Status NoPack), (New-Model -Status Failed), (New-Model))
        $text | Should BeExactly "4 model(s) on 48 device(s)  $([char]0x00B7)  1 with an update  $([char]0x00B7)  1 without a pack  $([char]0x00B7)  1 with a failed step  $([char]0x00B7)  1 not checked"
        & $gui { param($m) Format-AUPGuiModelName -Model $m } (New-Model -Model 'Dell Pro 14 PC14255') | Should BeExactly 'Dell Pro 14 PC14255'
        & $gui { param($m) Format-AUPGuiModelName -Model $m } (New-Model) | Should BeExactly 'Dell Latitude 5440'
    }
    It 'puts a failed step first in the model details, and a missing pack as a note' {
        $failed = & $gui { param($m) Get-AUPDriverDetailSections -Model $m } (New-Model -Status UpdateAvailable -Latest 'a' -Err 'Hash mismatch')
        $failed[0].Title | Should BeExactly 'Last error'
        $failed[0].Rows[0].Label | Should BeExactly 'Download'
        $failed[0].Rows[0].Value | Should BeExactly 'Hash mismatch'
        $noPack = & $gui { param($m) Get-AUPDriverDetailSections -Model $m } (New-Model -Status NoPack -Err 'No Windows11 x64 pack.')
        $noPack[0].Title | Should BeExactly 'Model'
        ($noPack[0].Rows | Where-Object Label -eq 'Note').Level | Should BeExactly 'Warn'
        $done = & $gui { param($m) Get-AUPDriverDetailSections -Model $m } (New-Model -Status UpToDate -Latest 'a' -Downloaded 'a' -Packaged 'a')
        ($done | ForEach-Object Title) -join ',' | Should BeExactly 'Model,Latest pack,Download,Package'
        ($done[3].Rows | Where-Object Label -eq 'Source').Kind | Should BeExactly 'Path'
    }
    It 'shows a BIOS profile as not packaged, changed since packaged or packaged' {
        $rows = & $gui { param($p) $p | ConvertTo-AUPGuiBiosRow } @((New-Profile), (New-Profile -Version 2 -PackagedVersion 1), (New-Profile -PackagedVersion 1 -ChangePassword))
        ($rows | ForEach-Object { "$($_.Stage)/$($_.StageLevel)/$($_.Packaged)" }) -join '|' | Should BeExactly 'Not packaged//|Changed since packaged/Warn/v1 (CHQ00029)|Packaged/Done/v1 (CHQ00029)'
        $rows[2].Password | Should BeExactly 'Sets password'
        $rows[0].SettingCount | Should Be 2
        & $gui { param($r) Format-AUPGuiBiosSummary -Rows $r } $rows | Should BeExactly "3 profile(s) (3 Dell)  $([char]0x00B7)  2 to package  $([char]0x00B7)  1 set(s) the BIOS password"
    }
    It 'lists a profile''s settings and whether the BIOS passwords can reach a task sequence' {
        $sections = & $gui { param($p) Get-AUPBiosDetailSections -BiosProfile $p -SecretNames @('BIOS_PASSWORD') -Collection '' } (New-Profile -PackagedVersion 1 -ChangePassword)
        ($sections | ForEach-Object Title) -join ',' | Should BeExactly 'Profile,Package,Settings (2),Password variables'
        ($sections[2].Rows | ForEach-Object { "$($_.Label)=$($_.Value)" }) -join ';' | Should BeExactly 'SecureBoot=Enabled;WakeOnLan=Disabled'
        $variables = $sections[3].Rows
        ($variables | Where-Object Label -eq 'Collection').Level | Should BeExactly 'Warn'
        ($variables | Where-Object Label -eq 'Current password').Value | Should Match '^Stored'
        ($variables | Where-Object Label -eq 'New password').Value | Should Match '^Not stored'
        $plain = & $gui { param($p) Get-AUPBiosDetailSections -BiosProfile $p -SecretNames @('BIOS_PASSWORD') -Collection 'BIOS - Dell' } (New-Profile)
        @($plain[-1].Rows | Where-Object Label -eq 'New password').Count | Should Be 0
    }
    It 'reads the make of a model to add' {
        foreach ($pair in @(('dell', 'Dell'), ('Dell Inc.', 'Dell'), ('Hewlett-Packard', 'HP'), ('hp', 'HP'), ('LENOVO', 'Lenovo'))) {
            & $gui { param($t) ConvertTo-AUPGuiMake -Text $t } $pair[0] | Should BeExactly $pair[1]
        }
        { & $gui { ConvertTo-AUPGuiMake -Text 'Acer' } } | Should Throw 'Dell, HP and Lenovo'
    }
    It 'runs the drivers hub in a background job like the window does' {
        $data = Join-Path $TestDrive 'hubdata'
        New-Item -ItemType Directory -Path $data | Out-Null
        $paths = & $gui { $script:ScriptPaths }
        $job = Start-AUPGuiJob -ScriptPath $paths.Drivers -Parameters (ConvertTo-AUPGuiParameters -Action DriverAdd -Extra @{ Make = 'Dell'; Model = 'Latitude 5440' } -DataPath $data)
        $deadline = (Get-Date).AddSeconds(90)
        $lines = @()
        do { $lines += @(Receive-AUPGuiJob -Job $job); Start-Sleep -Milliseconds 200 } while (-not $job.Completed -and (Get-Date) -lt $deadline)
        $lines += @(Receive-AUPGuiJob -Job $job)
        Close-AUPGuiJob $job
        $job.Failed | Should Be $false
        ($lines -join "`n") | Should Match 'Import done\. 1 added'
        (& $gui { param($d) (Get-AUPDriverStore -DataPath $d).Models.Count } $data) | Should Be 1
    }
}
