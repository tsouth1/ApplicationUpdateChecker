# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1). No mail is sent.
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
foreach ($name in 'AUP.Core', 'AUP.Shared', 'AUP.Notify', 'AUP.Catalog') {
    Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force
}

function New-StatusRow([hashtable]$Values) {
    $row = [ordered]@{ Id = 'app'; AppName = 'App'; Status = 'UpdateAvailable'; DaysPending = 40; Overdue = $true; Deployed = '1.0'; Latest = '2.0'
                       Downloaded = ''; Scan = ''; Approval = ''; Packaged = ''; Published = ''; Test = ''; Promoted = ''; CVEs = $null; MaxCvss = $null; KEV = $null }
    foreach ($key in $Values.Keys) { $row[$key] = $Values[$key] }
    [pscustomobject]$row
}

Describe 'Reminder rules' {
    $now = New-Object DateTime(2026, 12, 4, 12, 0, 0, [DateTimeKind]::Utc)

    It 'lists an overdue app once per review period and per version' {
        $status = New-StatusRow @{}
        Get-AUPReminderReason -Status $status -LatestVersion '2.0' -Days 30 -Now $now | Should Match 'pending 40 days'
        $recent = [pscustomobject]@{ LastSentAt = '2026-11-20T12:00:00Z'; LastSentVersion = '2.0' }
        Get-AUPReminderReason -Status $status -Reminder $recent -LatestVersion '2.0' -Days 30 -Now $now | Should BeExactly ''
        $old = [pscustomobject]@{ LastSentAt = '2026-10-01T12:00:00Z'; LastSentVersion = '2.0' }
        Get-AUPReminderReason -Status $status -Reminder $old -LatestVersion '2.0' -Days 30 -Now $now | Should Match 'pending'
        # A newer latest version starts a new period at once
        Get-AUPReminderReason -Status $status -Reminder $recent -LatestVersion '2.1' -Days 30 -Now $now | Should Match 'pending'
    }
    It 'lists a known exploited app at once only when asked to' {
        $status = New-StatusRow @{ Overdue = $false; DaysPending = 2 }
        Get-AUPReminderReason -Status $status -LatestVersion '2.0' -Kev $true -Now $now | Should BeExactly ''
        Get-AUPReminderReason -Status $status -LatestVersion '2.0' -Kev $true -IncludeKev -Now $now | Should Match 'Known exploited'
        Get-AUPReminderReason -Status (New-StatusRow @{ Overdue = $false; Status = 'UpToDate' }) -Kev $true -IncludeKev -Now $now | Should BeExactly ''
    }
    It 'names the next pipeline step' {
        Get-AUPNextStep (New-StatusRow @{}) | Should BeExactly 'Download'
        Get-AUPNextStep (New-StatusRow @{ Downloaded = '2.0'; Approval = 'Needed' }) | Should BeExactly 'Approve switches'
        Get-AUPNextStep (New-StatusRow @{ Downloaded = '2.0'; Packaged = '2.0'; Published = '2.0'; Test = 'Passed' }) | Should BeExactly 'Promote'
    }
    It 'builds an HTML digest with escaped text and the KEV count in the subject' {
        $rows = @(
            (New-StatusRow @{ AppName = '<script>App</script>'; KEV = $true } | Add-Member -NotePropertyName Reason -NotePropertyValue 'r' -PassThru)
            (New-StatusRow @{ AppName = 'Other'; KEV = $false } | Add-Member -NotePropertyName Reason -NotePropertyValue 'r' -PassThru))
        $message = New-AUPReminderMessage -Rows $rows
        $message.Subject | Should BeExactly 'AppUpdatePipeline: 2 application update(s) need attention (1 with known exploited CVEs)'
        $message.Body | Should Match '&lt;script&gt;'
        $message.Body | Should Not Match '<script>'
    }
    It 'registers no scheduled task with -WhatIf' {
        Register-AUPReminderTask -TaskName 'AUP-WhatIf-Test' -DataPath 'C:\Data' -CurrentUser -WhatIf
        Get-ScheduledTask -TaskName 'AUP-WhatIf-Test' -ErrorAction SilentlyContinue | Should BeNullOrEmpty
        { Register-AUPReminderTask -DataPath 'C:\Data' -WhatIf } | Should Throw '-Credential'
    }
}

Describe 'Remind stage' {
    Mock -ModuleName AUP.Catalog Write-AUPLog { }

    function New-RemindCatalog {
        $catalog = Get-AUPCatalog -DataPath (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))
        $app = New-AUPAppRecord -Id 'late' -AppName 'Late App'
        $app.ConfigMgr.DeployedVersion = '1.0'
        $app.State.Status = 'UpdateAvailable'; $app.State.LatestVersion = '2.0'
        $app.State.LatestFirstSeen = [datetime]::UtcNow.AddDays(-40).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $catalog.Apps.Add($app)
        $fresh = New-AUPAppRecord -Id 'fresh' -AppName 'Fresh App'
        $fresh.State.Status = 'UpdateAvailable'; $fresh.State.LatestVersion = '3.0'; $fresh.State.LatestFirstSeen = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        $catalog.Apps.Add($fresh)
        return $catalog
    }
    $relay = [pscustomobject]@{ ReviewEveryDays = 30; ReminderIncludeKev = $true; SmtpServer = 'relay'; SmtpPort = 25; SmtpUseSsl = $false
                                SmtpFrom = 'from@x'; SmtpUser = ''; ReminderTo = @('to@x') }

    It 'skips without a relay and marks nothing' {
        $catalog = New-RemindCatalog
        $none = $relay.PSObject.Copy(); $none.SmtpServer = ''
        $result = Invoke-AUPCatalogRemind -Catalog $catalog -Settings $none
        $result.Sent | Should Be $false
        $result.Skipped | Should Match 'no SMTP relay'
        @($result.Due).Count | Should Be 1
        ($catalog.Apps | Where-Object Id -eq 'late').Reminder.LastSentAt | Should BeExactly ''
    }
    It 'sends one digest of the due apps and marks them' {
        Mock -ModuleName AUP.Catalog Send-AUPMail { $global:SentSubject = $Subject }
        $catalog = New-RemindCatalog
        $result = Invoke-AUPCatalogRemind -Catalog $catalog -Settings $relay
        $result.Sent | Should Be $true
        $global:SentSubject | Should Match '1 application update'
        ($catalog.Apps | Where-Object Id -eq 'late').Reminder.LastSentVersion | Should BeExactly '2.0'
        ($catalog.Apps | Where-Object Id -eq 'fresh').Reminder.LastSentAt | Should BeExactly ''
        (Invoke-AUPCatalogRemind -Catalog $catalog -Settings $relay).Skipped | Should Match 'No app is due'
    }
    It 'does not fail or mark anything when the relay errors' {
        Mock -ModuleName AUP.Catalog Send-AUPMail { throw (New-Object Net.Mail.SmtpException('relay down')) }
        $catalog = New-RemindCatalog
        $result = Invoke-AUPCatalogRemind -Catalog $catalog -Settings $relay
        $result.Sent | Should Be $false
        $result.Skipped | Should Match 'relay down'
        ($catalog.Apps | Where-Object Id -eq 'late').Reminder.LastSentAt | Should BeExactly ''
    }
    It 'writes a preview instead of sending' {
        Mock -ModuleName AUP.Catalog Send-AUPMail { throw 'must not send' }
        $catalog = New-RemindCatalog
        $preview = Join-Path $TestDrive 'preview.html'
        $result = Invoke-AUPCatalogRemind -Catalog $catalog -Settings $relay -PreviewPath $preview
        $result.Sent | Should Be $false
        (Get-Content $preview -Raw) | Should Match 'Late App'
    }
}
