@{
    RootModule        = 'AUP.ConfigMgr.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '5e81c3f4-2d6a-4b97-8c05-e3a9f17b6d42'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline Configuration Manager access.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Connect-AUPCMSite'
        'Get-SccmDeployedApplications'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
