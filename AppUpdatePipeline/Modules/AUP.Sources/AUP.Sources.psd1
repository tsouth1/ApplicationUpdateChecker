@{
    RootModule        = 'AUP.Sources.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '9c2e4a71-5b0d-4f38-a6e2-7d1c3b8f5e24'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline version sources: Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub, Scoop.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        # Sources
        'Get-LatestFromEvergreen'
        'Get-LatestFromNevergreen'
        'Get-LatestFromWeb'
        'Get-AUPWinGetIndex'
        'Test-AUPEndpoint'
        'Test-AUPConnectivity'
        'Search-AUPWinGetIndex'
        'Get-AUPWinGetIndexVersion'
        'Test-AUPMsixPackage'
        'Get-AUPWebMode'
        'Test-AUPWebSettings'
        'Find-AUPWebVersion'
        'Find-AUPWebLink'
        'Expand-AUPUrlTemplate'
        'Resolve-AUPPermalink'
        'Read-AUPInstallerVersion'
        'Get-AUPWebFileVersion'
        'Get-AutomaticSourceOrder'
        'Get-LatestFromWinGet'
        'Get-LatestFromWinGetRepo'
        'Get-LatestFromChocolatey'
        'Get-LatestFromGitHub'
        'Get-LatestFromScoop'
        'Select-LatestCandidate'
        'Select-WinGetRepoVersion'
        'Remove-PackageFixDate'
        # Prerequisites
        'Initialize-Prerequisites'
        # ID lookup
        'Get-SkipReason'
        'ConvertFrom-WinGetSearchOutput'
        'Find-WinGetId'
        'Find-EvergreenName'
        'Find-ChocolateyId'
        'Initialize-LookupColumns'
        'Invoke-IdLookup'
        # Resolution and reporting
        'Get-IdBasedSources'
        'Get-UsedSources'
        'Get-SourceOrder'
        'Invoke-SourceLookup'
        'Resolve-LatestVersion'
        'Invoke-AppVersionCheck'
        'Export-UpdateReport'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
