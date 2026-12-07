@{
    RootModule        = 'AUP.ConfigMgr.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = '5e81c3f4-2d6a-4b97-8c05-e3a9f17b6d42'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline Configuration Manager access: inventory, content, application publishing and supersedence.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Connect-AUPCMSite'
        'Get-SccmDeployedApplications'
        'ConvertTo-AUPPathSegment'
        'Expand-AUPTemplate'
        'Get-AUPCMAppName'
        'Get-AUPContentLocation'
        'Get-AUPFolderHashes'
        'Compare-AUPFolderHashes'
        'Copy-AUPPackageContent'
        'Get-AUPDeploymentTypeParameters'
        'Test-AUPMsiDeploymentType'
        'Get-AUPMsiDeploymentTypeParameters'
        'Get-AUPCMApplication'
        'Publish-AUPCMApplication'
        'Set-AUPCMSupersedence'
        'Get-AUPCMAppDeployment'
        'New-AUPCMDeployment'
        'Remove-AUPCMDeployment'
        'Get-AUPCMCollectionDevices'
        'Request-AUPCMPolicy'
        'Get-AUPCMDeploymentResults'
        'Test-AUPCMEnvironment'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
