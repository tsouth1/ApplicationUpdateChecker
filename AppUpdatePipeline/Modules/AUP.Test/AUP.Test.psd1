@{
    RootModule        = 'AUP.Test.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = '7d3a9b52-e1c4-4f86-9a20-6b5f8c1e3d74'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline testing: lab-VM install/uninstall tests over WinRM or SSH, and the ConfigMgr client channel for test deployments.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'ConvertTo-AUPLabVm'
        'Select-AUPLabVm'
        'ConvertTo-AUPEncodedCommand'
        'Get-AUPSshArguments'
        'Open-AUPLabConnection'
        'Close-AUPLabConnection'
        'Invoke-AUPLabScript'
        'Copy-AUPLabContent'
        'Get-AUPLabRunScript'
        'Get-AUPLabDetectScript'
        'Get-AUPLabLogTailScript'
        'Test-AUPExitCode'
        'Invoke-AUPLabTest'
        'Get-AUPClientAppState'
        'Request-AUPClientEvaluation'
        'Resolve-AUPDeviceStatus'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
