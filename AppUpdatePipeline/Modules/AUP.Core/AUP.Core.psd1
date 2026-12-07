@{
    RootModule        = 'AUP.Core.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = '3f6b0d2e-8a41-4c7e-9b1f-2d5a7c9e0a11'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline shared helpers: logging, version comparison, name matching, module installation.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Write-AUPLog'
        'Set-AUPLogHandler'
        'Write-AUPProgress'
        'Get-AUPProgressId'
        'Get-AUPAppInfo'
        'ConvertTo-ComparableVersion'
        'Compare-AppVersion'
        'Get-GitHubHeaders'
        'Get-JsonFromUrl'
        'Get-AUPWinGetPath'
        'Set-AUPRetryPolicy'
        'Get-AUPRetryPolicy'
        'Get-AUPWebErrorInfo'
        'Test-AUPTransientError'
        'Invoke-AUPWithRetry'
        'Invoke-AUPWebRequest'
        'Save-AUPWebFile'
        'ConvertTo-MatchKey'
        'Get-SearchName'
        'Get-PublisherKey'
        'Install-RequiredModule'
        'Get-AUPTimestamp'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
