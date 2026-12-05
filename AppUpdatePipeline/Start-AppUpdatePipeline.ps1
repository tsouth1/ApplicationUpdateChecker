<#
.SYNOPSIS
    Opens the AppUpdatePipeline window.

.DESCRIPTION
    The window shows the application catalog with every app's state (latest, downloaded, scan,
    installer type, approval, packaged, published, lab and collection tests), the details and
    recipe of the selected app, the settings, and the audit log. Its buttons run the same
    stages as Invoke-AppUpdatePipeline.ps1, in the background, with the output in the log pane.

    The window runs in Windows PowerShell 5.1 on a single-threaded apartment (WPF, and the
    .NET Framework builds of MahApps.Metro). Started from PowerShell 7 or without -STA, the
    script starts itself again in powershell.exe -STA.

.PARAMETER DataPath
    The data folder (catalog.json, settings.json, audit.jsonl). Default: $env:AUP_DATA, else
    AppUpdatePipeline\Data.

.PARAMETER Dark
    Opens in the dark theme (the theme switch in the title bar is remembered per user).

.EXAMPLE
    .\Start-AppUpdatePipeline.ps1

.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\Start-AppUpdatePipeline.ps1 -DataPath \\server\AUP\Data

.NOTES
    Windows PowerShell 5.1. Needs the MahApps.Metro, ControlzEx and Microsoft.Xaml.Behaviors
    DLLs in AppUpdatePipeline\Lib (see THIRD-PARTY-NOTICES.md).
#>
[CmdletBinding()]
param(
    [string]$DataPath,
    [switch]$Dark
)

if ($PSVersionTable.PSEdition -ne 'Desktop' -or [Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    # The MahApps DLLs are .NET Framework builds, so the window runs in Windows PowerShell 5.1,
    # on an STA thread. Start again there with the same parameters (also when started from pwsh).
    $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($DataPath) { $arguments += @('-DataPath', "`"$DataPath`"") }
    if ($Dark) { $arguments += '-Dark' }
    Start-Process -FilePath $windowsPowerShell -ArgumentList $arguments -WindowStyle Hidden
    return
}

Import-Module (Join-Path $PSScriptRoot 'Modules\AUP.Gui\AUP.Gui.psd1') -Force
try {
    Show-AUPMainWindow -DataPath $DataPath -Dark:$Dark
}
catch {
    Add-Type -AssemblyName PresentationFramework
    [void][Windows.MessageBox]::Show("AppUpdatePipeline could not start:`n`n$($_.Exception.Message)", 'AppUpdatePipeline', 'OK', 'Error')
    throw
}
