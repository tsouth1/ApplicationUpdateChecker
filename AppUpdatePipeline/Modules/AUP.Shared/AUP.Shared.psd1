@{
    RootModule        = 'AUP.Shared.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = '3c8e5f19-7a24-4bd6-9e01-c5f8a2d4b673'
    Author            = 'ApplicationUpdateChecker'
    Description       = 'AppUpdatePipeline shared mode: catalog lock with heartbeat, AD-group roles, NTFS ACL commands, per-user DPAPI secrets, per-user data folder.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-AUPLockPath'
        'Get-AUPLockInfo'
        'Format-AUPLockInfo'
        'Enter-AUPLock'
        'Exit-AUPLock'
        'Test-AUPLockHeld'
        'Assert-AUPCanWrite'
        'Get-AUPStageRole'
        'Test-AUPGroupMembership'
        'Get-AUPUserRole'
        'Test-AUPRoleAllows'
        'Assert-AUPRole'
        'Get-AUPDataFolderAclCommands'
        'Set-AUPSecret'
        'Get-AUPSecret'
        'Remove-AUPSecret'
        'Get-AUPSecretNames'
        'Import-AUPSecrets'
        'Get-AUPDefaultDataPath'
        'Set-AUPDefaultDataPath'
        'Set-AUPUserPreference'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
