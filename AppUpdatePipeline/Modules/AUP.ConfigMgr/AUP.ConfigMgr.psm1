<#
    AUP.ConfigMgr - Configuration Manager access for AppUpdatePipeline.
    Phase 0 holds the read side only (deployed applications). Publishing is added in phase 3.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

function Connect-AUPCMSite {
    # Loads the ConfigurationManager module from the local console and creates the site drive.
    # Both are global so later calls and other modules can use them.
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$SiteServer)

    if (-not $env:SMS_ADMIN_UI_PATH) {
        throw 'ConfigMgr console not detected (SMS_ADMIN_UI_PATH is not set). Run this on a machine with the console installed.'
    }

    # SMS_ADMIN_UI_PATH points to ...\bin\i386. The module sits one level up in ...\bin
    $modulePath = Join-Path (Split-Path -Parent $env:SMS_ADMIN_UI_PATH) 'ConfigurationManager.psd1'
    if (-not (Get-Module -Name ConfigurationManager)) {
        Import-Module $modulePath -Global -ErrorAction Stop
    }

    if (-not (Get-PSDrive -Name $SiteCode -PSProvider CMSite -ErrorAction SilentlyContinue)) {
        New-PSDrive -Name $SiteCode -PSProvider CMSite -Root $SiteServer -Scope Global -ErrorAction Stop | Out-Null
    }
}

function Get-SccmDeployedApplications {
    # Returns one input row per application that has a deployment, in the CSV column layout
    # Get-AppVersions1.ps1 reads.
    param([string]$SiteCode, [string]$SiteServer)

    Connect-AUPCMSite -SiteCode $SiteCode -SiteServer $SiteServer

    Push-Location "$($SiteCode):\"
    try {
        $names = Get-CMDeployment |
            Where-Object { $_.SoftwareName } |
            Select-Object -ExpandProperty SoftwareName -Unique

        foreach ($name in $names) {
            Write-AUPLog "Reading ConfigMgr application '$name'"
            $app = Get-CMApplication -Name $name -Fast -ErrorAction SilentlyContinue

            [pscustomobject]@{
                AppName          = if ($app) { $app.LocalizedDisplayName } else { $name }
                Publisher        = if ($app) { $app.Manufacturer } else { '' }
                InstalledVersion = if ($app) { $app.SoftwareVersion } else { '' }
                Source           = ''
                SourceId         = ''
                Architecture     = ''
                Type             = ''
                Channel          = ''
            }
        }
    }
    finally {
        Pop-Location
    }
}
