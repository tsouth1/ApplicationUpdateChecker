@{
    RootModule        = 'AUP.Notify.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = '2b9d64e7-5a1c-4f83-b70e-d84c3a9f1e52'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline reminders (optional): overdue and known-exploited digest mails through an SMTP relay, and a daily scheduled task.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-AUPReminderReason'
        'Get-AUPNextStep'
        'New-AUPReminderMessage'
        'Send-AUPMail'
        'Register-AUPReminderTask'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
