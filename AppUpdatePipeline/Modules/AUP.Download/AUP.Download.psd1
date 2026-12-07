@{
    RootModule        = 'AUP.Download.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = 'b47d9e10-6c3f-4a25-91d8-0f2e6a5c7b39'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline installer downloads: winget manifests, direct URLs, winget download, SHA256 checks.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-FolderName'
        'Get-ManifestFolder'
        'ConvertFrom-YamlValue'
        'Read-InstallerManifest'
        'Select-Installer'
        'Get-InstallerFromManifest'
        'Get-InstallerFileName'
        'Test-FileIsWebPage'
        'Save-FromUrl'
        'Save-WithWinGet'
        'Resolve-DownloadPlan'
        'Save-AppInstaller'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
