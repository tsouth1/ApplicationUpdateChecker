@{
    RootModule        = 'AUP.Drivers.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = '8a5c1f36-d2e7-4b49-9f03-71e6b4c2d895'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline drivers hub: Dell, HP and Lenovo driver pack catalogs, model tracking, verified downloads, extraction and ConfigMgr driver packages.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'ConvertTo-AUPMake'
        'Get-AUPVendorCatalog'
        'ConvertTo-AUPOsKeys'
        'Find-AUPDellPack'
        'Find-AUPHpPack'
        'Find-AUPLenovoPack'
        'Find-AUPDriverPack'
        'Test-AUPFileHash'
        'Save-AUPDriverPack'
        'Get-AUPExtractCommand'
        'Expand-AUPDriverPack'
        'New-AUPDriverModel'
        'Get-AUPDriverStore'
        'Save-AUPDriverStore'
        'Add-AUPDriverModel'
        'ConvertFrom-AUPInventoryRow'
        'Get-AUPCMFleetModels'
        'Invoke-AUPDriverCheck'
        'Invoke-AUPDriverDownload'
        'Get-AUPDriverPackageName'
        'Publish-AUPDriverPackage'
        'Invoke-AUPDriverPackage'
        'Get-AUPDriverStatus'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
