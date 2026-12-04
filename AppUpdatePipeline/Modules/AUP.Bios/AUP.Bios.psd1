@{
    RootModule        = 'AUP.Bios.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '4e1b7c92-6a3d-4f08-b5e1-2c9d8f60a413'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline BIOS hub: Dell, HP and Lenovo BIOS settings and passwords through ConfigMgr task sequence packages, with passwords only in masked variables.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'New-AUPBiosProfile'
        'Test-AUPBiosProfile'
        'Get-AUPBiosStore'
        'Save-AUPBiosStore'
        'Set-AUPBiosProfile'
        'Import-AUPBiosProfileFile'
        'Get-AUPDellCctk'
        'Get-AUPBiosPasswordSecrets'
        'Test-AUPBiosPackageSecrets'
        'New-AUPBiosPackageContent'
        'Get-AUPBiosPackageName'
        'Invoke-AUPBiosSimulation'
        'Publish-AUPBiosPackage'
        'Set-AUPBiosPasswordVariable'
        'Get-AUPBiosStatus'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
