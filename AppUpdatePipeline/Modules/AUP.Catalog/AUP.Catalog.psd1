@{
    RootModule        = 'AUP.Catalog.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = 'e2a6f8c3-71b4-4d09-b5e7-4c8d2f1a9b63'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline application catalog: storage, settings, audit log, and the catalog-driven check, download, scan, analyze and package stages.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        # Paths, settings, audit
        'Get-AUPDataPath'
        'Get-AUPSettings'
        'Save-AUPSettings'
        'Write-AUPAudit'
        'Get-AUPAuditLog'
        # Records and catalog
        'New-AUPAppRecord'
        'ConvertTo-AUPAppRecord'
        'New-AUPAppId'
        'Get-AUPCatalog'
        'Save-AUPCatalog'
        'Get-AUPCatalogApp'
        'Import-AUPCatalogRows'
        'Set-AUPCatalogApp'
        'Set-AUPAppRecipe'
        'Remove-AUPCatalogApp'
        'Export-AUPCatalogCsv'
        # Pipeline stages
        'ConvertTo-AUPCheckRow'
        'Update-AUPAppCheckState'
        'Invoke-AUPCatalogCheck'
        'Get-AUPDownloadCandidates'
        'Update-AUPAppDownloadState'
        'Invoke-AUPCatalogDownload'
        'Get-AUPDownloadedApps'
        'Update-AUPAppScanState'
        'Invoke-AUPCatalogScan'
        'Set-AUPScanOverride'
        'Get-AUPManifestHint'
        'Get-AUPAppArchitecture'
        'Update-AUPAppAnalysis'
        'Invoke-AUPCatalogAnalyze'
        'Approve-AUPAppSwitches'
        'Get-AUPPackageCandidates'
        'Invoke-AUPAppPackage'
        'Invoke-AUPCatalogPackage'
        'Get-AUPCatalogStatus'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
