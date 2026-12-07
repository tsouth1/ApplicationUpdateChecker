@{
    RootModule        = 'AUP.Security.psm1'
    ModuleVersion     = '0.1.1'
    GUID              = '5b0e3f71-9c2a-4d86-8e14-a7f3c62d90b5'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline Scan stage: Authenticode signature, signer tracking and scan verdicts.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-AUPCertificateField'
        'Get-AUPSignerName'
        'Get-AUPFileSignature'
        'Get-AUPScanVerdict'
        'Invoke-AUPFileScan'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
