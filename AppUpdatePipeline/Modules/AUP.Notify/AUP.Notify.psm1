<#
    AUP.Notify - reminders for AppUpdatePipeline (optional).

    Mails one digest listing the apps that need attention:
      - updates pending for at least the app's review period (ReviewEveryDays), and
      - with ReminderIncludeKev, apps whose deployed version has a CVE on CISA's Known
        Exploited Vulnerabilities list, at once.
    Each app is listed at most once per review period; a new latest version starts a new period.

    Mail goes through an SMTP relay (System.Net.Mail, built into .NET). Reminders are optional:
    with no SmtpServer set they are skipped with a log line, and a relay that cannot be reached
    is a warning, so no other stage ever fails because of mail. A relay that needs a login uses
    SmtpUser and the SMTP_PASSWORD stored for the running account (Set-AUPSecret).
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

#region Rules

function Get-AUPReminderReason {
    # Why an app is due for a reminder now, or '' when it is not.
    # -Status is the app's Get-AUPCatalogStatus row; -Reminder its stored reminder state
    # (LastSentAt, LastSentVersion); -Days the review period for the app.
    param(
        [Parameter(Mandatory)]$Status,
        $Reminder,
        [string]$LatestVersion,
        [bool]$Kev = $false,
        [int]$Days = 30,
        [switch]$IncludeKev,
        [datetime]$Now = [datetime]::UtcNow
    )

    $overdue = [bool]$Status.Overdue
    $kevDue = $IncludeKev -and $Kev -and $Status.Status -eq 'UpdateAvailable'
    if (-not $overdue -and -not $kevDue) { return '' }

    # Already listed for this version within the review period
    if ($Reminder -and $Reminder.LastSentAt -and $Reminder.LastSentVersion -eq $LatestVersion) {
        $sent = [datetime]::MinValue
        $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
        if ([datetime]::TryParse([string]$Reminder.LastSentAt, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$sent) -and
            ($Now.ToUniversalTime() - $sent).TotalDays -lt $Days) { return '' }
    }
    if ($kevDue -and $overdue) { return "Known exploited CVE, update pending $($Status.DaysPending) days" }
    if ($kevDue) { return 'Known exploited CVE in the deployed version' }
    return "Update pending $($Status.DaysPending) days (review every $Days)"
}

function Get-AUPNextStep {
    # The next pipeline step for an app, from its status row
    param([Parameter(Mandatory)]$Status)
    if (-not $Status.Downloaded) { return 'Download' }
    if ($Status.Scan -eq 'Blocked') { return 'Scan blocked: review and override' }
    if ($Status.Approval -eq 'Needed') { return 'Approve switches' }
    if (-not $Status.Packaged) { return 'Package' }
    if (-not $Status.Published) { return 'Publish' }
    if ($Status.Test -ne 'Passed') { return 'Test' }
    if (-not $Status.Promoted) { return 'Promote' }
    return 'Supersede or retire the old version'
}

#endregion

#region Mail

function ConvertTo-AUPHtml {
    param([string]$Text)
    return [Net.WebUtility]::HtmlEncode([string]$Text)
}

function New-AUPReminderMessage {
    # Subject and HTML body of the digest for the due rows (Status rows with Reason added)
    param([Parameter(Mandatory)][object[]]$Rows, [string]$DataPath)

    $kev = @($Rows | Where-Object { $_.KEV -eq $true }).Count
    $subject = "AppUpdatePipeline: $($Rows.Count) application update(s) need attention" + $(if ($kev) { " ($kev with known exploited CVEs)" })
    $cell = 'style="padding:4px 8px;border-bottom:1px solid #ddd;text-align:left"'
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('<html><body style="font-family:Segoe UI,Arial,sans-serif;font-size:13px">')
    $lines.Add("<p>These application updates are due for review$(if ($DataPath) { " in <code>$(ConvertTo-AUPHtml $DataPath)</code>" }).</p>")
    $lines.Add('<table style="border-collapse:collapse">')
    $lines.Add('<tr>' + ((@('App', 'Deployed', 'Latest', 'Days pending', 'CVEs', 'Max CVSS', 'Known exploited', 'Next step', 'Why') | ForEach-Object { "<th $cell>$_</th>" }) -join '') + '</tr>')
    foreach ($row in $Rows) {
        $style = if ($row.KEV -eq $true) { ' style="color:#B00020;font-weight:600"' } else { '' }
        $values = @($row.AppName, $row.Deployed, $row.Latest, $row.DaysPending, $row.CVEs, $row.MaxCvss, $(if ($row.KEV -eq $true) { 'YES' } elseif ($row.KEV -eq $false) { 'no' } else { '' }), (Get-AUPNextStep $row), $row.Reason)
        $lines.Add("<tr$style>" + (($values | ForEach-Object { "<td $cell>$(ConvertTo-AUPHtml $_)</td>" }) -join '') + '</tr>')
    }
    $lines.Add('</table>')
    $lines.Add('<p style="color:#666">Sent by AppUpdatePipeline. Each app is listed at most once per review period.</p>')
    $lines.Add('</body></html>')
    [pscustomobject]@{ Subject = $subject; Body = ($lines -join "`r`n") }
}

function Send-AUPMail {
    # Sends an HTML mail through the SMTP relay in the settings. Throws on failure.
    param([Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string[]]$To, [Parameter(Mandatory)][string]$Subject,
          [Parameter(Mandatory)][string]$Body, [string]$Password)

    $message = New-Object Net.Mail.MailMessage
    $client = New-Object Net.Mail.SmtpClient($Settings.SmtpServer, [int]$Settings.SmtpPort)
    try {
        $message.From = New-Object Net.Mail.MailAddress($Settings.SmtpFrom)
        foreach ($address in $To) { $message.To.Add($address) }
        $message.Subject = $Subject
        $message.Body = $Body
        $message.IsBodyHtml = $true
        $client.EnableSsl = [bool]$Settings.SmtpUseSsl
        $client.Timeout = 30000
        if ($Settings.SmtpUser) {
            $client.Credentials = New-Object Net.NetworkCredential($Settings.SmtpUser, $Password)
        }
        $client.Send($message)
    }
    finally {
        $message.Dispose()
        $client.Dispose()
    }
}

#endregion

#region Scheduled task

function Register-AUPReminderTask {
    # Registers a daily Windows scheduled task that runs the given stages (default Check, Cve,
    # Remind) against a data folder. Runs as -Credential (use a service account that can reach
    # the data folder and, for Check, the internet), or as the current user with -CurrentUser.
    # Supports -WhatIf.
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$TaskName = 'AppUpdatePipeline daily check',
        [Parameter(Mandatory)][string]$DataPath,
        [string[]]$Stage = @('Check', 'Cve', 'Remind'),
        [datetime]$At = '06:00',
        [pscredential]$Credential,
        [switch]$CurrentUser
    )

    if (-not $Credential -and -not $CurrentUser) { throw 'Give -Credential for the account the task runs as (a service account), or -CurrentUser.' }
    $cli = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\Invoke-AppUpdatePipeline.ps1'))
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $command = "& '$cli' -Stage $($Stage -join ',') -DataPath '$DataPath'"
    $action = New-ScheduledTaskAction -Execute $powershell -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command `"$command`""
    $trigger = New-ScheduledTaskTrigger -Daily -At $At
    $taskSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 4) -MultipleInstances IgnoreNew

    if ($PSCmdlet.ShouldProcess($TaskName, "Register daily task at $($At.ToString('HH:mm')): $command")) {
        $parameters = @{ TaskName = $TaskName; Action = $action; Trigger = $trigger; Settings = $taskSettings; Force = $true
                         Description = 'AppUpdatePipeline: daily version check, CVE lookup and reminders' }
        if ($Credential) {
            $parameters['User'] = $Credential.UserName
            $parameters['Password'] = $Credential.GetNetworkCredential().Password
            $parameters['RunLevel'] = 'Limited'
        }
        else {
            $parameters['User'] = "$env:USERDOMAIN\$env:USERNAME"
        }
        Register-ScheduledTask @parameters | Out-Null
        return (Get-ScheduledTask -TaskName $TaskName)
    }
}

#endregion
