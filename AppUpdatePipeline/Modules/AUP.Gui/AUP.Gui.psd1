@{
    RootModule        = 'AUP.Gui.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = 'a61f2c84-3b7e-4d95-8c10-f4e27b9d5a36'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline WPF window (MahApps.Metro): catalog grid, app details and recipes, settings, audit log, and stage runs in a background runspace.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-AUPGuiAction'
        'ConvertTo-AUPGuiParameters'
        'Format-AUPGuiConfirm'
        'Test-AUPGuiActionAllowed'
        'Get-AUPGuiActionControls'
        'Format-AUPGuiProgress'
        'Start-AUPGuiJob'
        'Receive-AUPGuiJob'
        'Stop-AUPGuiJob'
        'Close-AUPGuiJob'
        'Get-AUPSettingsFields'
        'ConvertFrom-AUPSettingsFields'
        'Get-AUPAppDetailText'
        'Get-AUPAppDetailSections'
        'Import-AUPGuiLibraries'
        'New-AUPMainWindow'
        'Show-AUPMainWindow'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
