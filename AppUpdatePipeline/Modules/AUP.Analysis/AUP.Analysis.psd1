@{
    RootModule        = 'AUP.Analysis.psm1'
    ModuleVersion     = '0.1.1'
    GUID              = 'c4d81a26-3f5e-4b97-a0c2-8e6d15f7b349'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline Analyze stage: installer type, PE and MSI metadata, 7-Zip payloads, silent switches and detection.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-AUPPeArchitecture'
        'Get-AUPMsiInfo'
        'Get-AUPInstallerType'
        'ConvertFrom-AUPWinGetType'
        'Get-AUPSwitchDatabase'
        'Find-AUP7Zip'
        'ConvertFrom-AUP7ZipListing'
        'Get-AUPArchiveListing'
        'Select-AUPInnerInstaller'
        'Expand-AUPArchive'
        'Get-AUPArpNamePattern'
        'Get-AUPInstallerAnalysis'
        'Get-AUPEffectiveInstallerType'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
