@{
    RootModule        = 'AUP.Package.psm1'
    ModuleVersion     = '0.1.1'
    GUID              = '9e27c5b4-60d1-4f3a-b8e9-2d74a1c63f08'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline Package stage: plain MSI wrappers, PSADT 4 packages, detection scripts, icons and stage manifests.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'ConvertTo-AUPStringArray'
        'Resolve-AUPPackageSpec'
        'Test-AUPPackageSpec'
        'ConvertTo-AUPPsString'
        'Split-AUPCommandLine'
        'New-AUPPlainWrapper'
        'Get-AUPPsadtInstallCode'
        'Get-AUPMsiCommands'
        'Get-AUPPsadtUninstallCode'
        'Edit-AUPPsadtScript'
        'New-AUPDetectionScript'
        'Save-AUPIcon'
        'Get-AUPPackageCommands'
        'New-AUPPackage'
        'Test-AUPPsadtCommands'
        'Test-AUPPackage'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
