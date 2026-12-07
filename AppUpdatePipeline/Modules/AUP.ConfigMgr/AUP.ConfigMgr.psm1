<#
    AUP.ConfigMgr - Configuration Manager access for AppUpdatePipeline.

    Read side: the deployed-application list (phase 0).
    Publish side (phase 3): copies a staged package to the content share, creates the
    application with a Windows Installer deployment type (a Plain MSI package, unless
    MsiDeploymentType is Script) or a Script deployment type and its detection, distributes the content to a
    distribution point group, and supersedes an older application when an operator asks for it
    (or automatically, when SupersedenceMode is Automatic).

    Every environment value (site, share, folder pattern, DP group, name template, ...) comes
    from settings, so the code carries no site-specific defaults.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

#region Connection and inventory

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

#endregion

#region Names and paths

function ConvertTo-AUPPathSegment {
    # Makes text safe as one folder name
    param([string]$Text, [string]$Fallback = 'Unknown')

    $value = [string]$Text
    foreach ($char in [IO.Path]::GetInvalidFileNameChars()) { $value = $value.Replace([string]$char, '_') }
    $value = ($value -replace '\s+', ' ').Trim(' .')
    if (-not $value) { return $Fallback }
    return $value
}

function Expand-AUPTemplate {
    # Replaces {Token} placeholders. Unknown tokens are left as they are.
    param([Parameter(Mandatory)][string]$Template, [Parameter(Mandatory)][hashtable]$Values, [switch]$PathSegments)

    $result = $Template
    foreach ($key in $Values.Keys) {
        $value = [string]$Values[$key]
        if ($PathSegments) { $value = ConvertTo-AUPPathSegment $value }
        $result = $result.Replace("{$key}", $value)
    }
    return ($result -replace '\s+', ' ').Trim()
}

function Get-AUPCMAppName {
    # The ConfigMgr application name from the name template, e.g. "{Name} {Arch} {Version}"
    # with Name "7-Zip 24.08 (x64)" gives "7-Zip x64 26.06": versions and architecture are
    # removed from the original name first.
    param([string]$Template = '{Name} {Arch} {Version}', [Parameter(Mandatory)][string]$Name,
          [string]$Publisher, [Parameter(Mandatory)][string]$Version, [string]$Arch)

    if (-not $Template) { $Template = '{Name} {Arch} {Version}' }
    $baseName = Get-SearchName $Name
    if (-not $baseName) { $baseName = $Name }
    return (Expand-AUPTemplate -Template $Template -Values @{ Name = $baseName; Publisher = $Publisher; Version = $Version; Arch = $Arch })
}

function Get-AUPContentLocation {
    # Where a package's content goes: Unc is what ConfigMgr is given; CopyTo is where the
    # files are written (the local path of the share when the tool runs on the share host and
    # ContentLocalPath is set, else the UNC path).
    param(
        [Parameter(Mandatory)][string]$ContentShare,
        [string]$ContentLocalPath,
        [string]$FolderPattern = 'Applications\{Publisher}\{Name}\{Version}_{Arch}',
        [Parameter(Mandatory)][string]$Name,
        [string]$Publisher,
        [Parameter(Mandatory)][string]$Version,
        [string]$Arch,
        [string]$AppId,
        [string]$ComputerName = $env:COMPUTERNAME
    )

    if ($ContentShare -notmatch '^\\\\[^\\]+\\[^\\]+') { throw "ContentShare must be a UNC path such as \\server\Sources (it is '$ContentShare')." }
    if (-not $FolderPattern) { $FolderPattern = 'Applications\{Publisher}\{Name}\{Version}_{Arch}' }
    $baseName = Get-SearchName $Name
    if (-not $baseName) { $baseName = $Name }

    $relative = Expand-AUPTemplate -Template $FolderPattern -PathSegments -Values @{
        Name = $baseName; Publisher = $Publisher; Version = $Version; Arch = $Arch; AppId = $AppId
    }
    $relative = ($relative -replace '[\\/]+', '\').Trim('\')
    if ($relative -match '(^|\\)\.\.(\\|$)') { throw "ContentFolderPattern must not climb out of the share: $relative" }

    $unc = Join-Path $ContentShare.TrimEnd('\') $relative
    $copyTo = $unc
    $shareHost = ($ContentShare -split '\\')[2].Split('.')[0]
    if ($ContentLocalPath -and $shareHost -eq $ComputerName -and (Test-Path -LiteralPath $ContentLocalPath)) {
        $copyTo = Join-Path $ContentLocalPath.TrimEnd('\') $relative
    }
    [pscustomobject]@{ Unc = $unc; CopyTo = $copyTo; Relative = $relative }
}

#endregion

#region Content

function Get-AUPFolderHashes {
    # SHA256 of every file below a folder, keyed by relative path
    param([Parameter(Mandatory)][string]$Path)

    $hashes = @{}
    $root = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\')
    foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -File -Force) {
        $hashes[$file.FullName.Substring($root.Length + 1)] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    }
    return $hashes
}

function Compare-AUPFolderHashes {
    # Differences between two hash tables from Get-AUPFolderHashes, as strings
    param([hashtable]$Expected, [hashtable]$Actual)

    $problems = @()
    foreach ($key in $Expected.Keys) {
        if (-not $Actual.ContainsKey($key)) { $problems += "missing $key" }
        elseif ($Actual[$key] -ne $Expected[$key]) { $problems += "different $key" }
    }
    foreach ($key in $Actual.Keys) { if (-not $Expected.ContainsKey($key)) { $problems += "extra $key" } }
    return $problems
}

function Copy-AUPPackageContent {
    # Copies a package folder to its content folder and verifies every file by SHA256.
    # Content folders are per version, so an existing folder is only accepted when it holds
    # exactly the same files; -Force replaces a different one.
    # Returns Copied ($false when identical content was already there).
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination, [switch]$Force)

    $expected = Get-AUPFolderHashes -Path $Source
    if (Test-Path -LiteralPath $Destination) {
        $differences = @(Compare-AUPFolderHashes -Expected $expected -Actual (Get-AUPFolderHashes -Path $Destination))
        if (-not $differences) { return [pscustomobject]@{ Copied = $false; Files = $expected.Count } }
        if (-not $Force) {
            throw "The content folder $Destination already exists with other files ($(($differences | Select-Object -First 3) -join ', ')). Use -Force to replace it."
        }
        Remove-Item -LiteralPath $Destination -Recurse -Force
    }

    # Windows PowerShell 5.1 cannot create paths over 260 characters
    $longest = ($expected.Keys | Measure-Object -Property Length -Maximum).Maximum
    if ($Destination.Length + 1 + $longest -gt 259) {
        throw "The content path would be too long for Windows ($($Destination.Length + 1 + $longest) characters). Shorten ContentFolderPattern."
    }

    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    try {
        Copy-Item -Path (Join-Path $Source '*') -Destination $Destination -Recurse -Force -ErrorAction Stop
        $differences = @(Compare-AUPFolderHashes -Expected $expected -Actual (Get-AUPFolderHashes -Path $Destination))
        if ($differences) { throw "Content check failed after the copy: $(($differences | Select-Object -First 3) -join ', ')" }
    }
    catch {
        Remove-Item -LiteralPath $Destination -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    return [pscustomobject]@{ Copied = $true; Files = $expected.Count }
}

#endregion

#region Deployment type

function Get-AUPDeploymentTypeParameters {
    # Parameters for Add-CMScriptDeploymentType, from a stage manifest. Detection is an MSI
    # product code clause when the package has one (built by the caller from DetectionClause),
    # else the package's Detect-Application.ps1 as a PowerShell script.
    # Returns Parameters (a hashtable without the detection clause object) and DetectionClause
    # (ProductCode, or $null for script detection).
    param(
        [Parameter(Mandatory)]$Manifest,
        [Parameter(Mandatory)][string]$ApplicationName,
        [Parameter(Mandatory)][string]$ContentLocation,
        [string]$DetectionScript = '',
        [int]$EstimatedRuntimeMins = 15,
        [int]$MaximumRuntimeMins = 60
    )

    $perUser = $Manifest.Scope -eq 'User'
    $parameters = [ordered]@{
        ApplicationName          = $ApplicationName
        DeploymentTypeName       = "$ApplicationName - Script"
        ContentLocation          = $ContentLocation
        InstallCommand           = $Manifest.InstallCommand
        UninstallCommand         = $Manifest.UninstallCommand
        InstallationBehaviorType = if ($perUser) { 'InstallForUser' } else { 'InstallForSystem' }
        LogonRequirementType     = if ($perUser) { 'OnlyWhenUserLoggedOn' } else { 'WhetherOrNotUserLoggedOn' }
        UserInteractionMode      = 'Hidden'
        RebootBehavior           = 'BasedOnExitCode'
        EstimatedRuntimeMins     = $EstimatedRuntimeMins
        MaximumRuntimeMins       = $MaximumRuntimeMins
        Comment                  = "Created by AppUpdatePipeline: $($Manifest.Format) package of $($Manifest.SourceFile) (SHA256 $($Manifest.Sha256))"
    }
    if ($Manifest.RepairCommand) { $parameters['RepairCommand'] = $Manifest.RepairCommand }

    $clause = $null
    if ($Manifest.Detection -and $Manifest.Detection.Type -eq 'MsiProductCode' -and $Manifest.Detection.ProductCode) {
        $clause = [string]$Manifest.Detection.ProductCode
    }
    else {
        if (-not $DetectionScript) { throw 'The package has no MSI product code, so it needs Detect-Application.ps1 for script detection.' }
        $parameters['ScriptLanguage'] = 'PowerShell'
        $parameters['ScriptText'] = $DetectionScript
    }
    [pscustomobject]@{ Parameters = $parameters; DetectionClause = $clause }
}

function Test-AUPMsiDeploymentType {
    # Whether a package is published as a Windows Installer deployment type: a Plain MSI
    # package with msiexec commands in its manifest, detected by its product code, unless
    # MsiDeploymentType is Script in the settings
    param([Parameter(Mandatory)]$Manifest, $Settings)
    if ($Settings -and [string]$Settings.MsiDeploymentType -eq 'Script') { return $false }
    return [bool]($Manifest.Msi -and $Manifest.Msi.Install -and $Manifest.Msi.ProductCode -and
        $Manifest.Detection -and $Manifest.Detection.Type -eq 'MsiProductCode')
}

function Get-AUPMsiDeploymentTypeParameters {
    # Parameters for Add-CMMsiDeploymentType, from a stage manifest with msiexec commands.
    # The content is the package's Files\ folder (the MSI and its transforms); ConfigMgr reads
    # the MSI for the product code detection and keeps the Windows Installer source list
    # current (SourceUpdateProductCode), so repairs and self-heal find the files on a DP.
    param(
        [Parameter(Mandatory)]$Manifest,
        [Parameter(Mandatory)][string]$ApplicationName,
        [Parameter(Mandatory)][string]$ContentLocation,
        [int]$EstimatedRuntimeMins = 15,
        [int]$MaximumRuntimeMins = 60
    )

    $perUser = $Manifest.Scope -eq 'User'
    [ordered]@{
        ApplicationName          = $ApplicationName
        DeploymentTypeName       = "$ApplicationName - Windows Installer"
        ContentLocation          = $ContentLocation.TrimEnd('\') + '\' + [IO.Path]::GetFileName([string]$Manifest.Msi.File)
        InstallCommand           = $Manifest.Msi.Install
        UninstallCommand         = $Manifest.Msi.Uninstall
        RepairCommand            = $Manifest.Msi.Repair
        SourceUpdateProductCode  = $Manifest.Msi.ProductCode
        InstallationBehaviorType = if ($perUser) { 'InstallForUser' } else { 'InstallForSystem' }
        LogonRequirementType     = if ($perUser) { 'OnlyWhenUserLoggedOn' } else { 'WhetherOrNotUserLoggedOn' }
        UserInteractionMode      = 'Hidden'
        RebootBehavior           = 'BasedOnExitCode'
        EstimatedRuntimeMins     = $EstimatedRuntimeMins
        MaximumRuntimeMins       = $MaximumRuntimeMins
        Comment                  = "Created by AppUpdatePipeline: Windows Installer deployment type of $($Manifest.SourceFile) (SHA256 $($Manifest.Sha256))"
        # Without -Force the cmdlet refuses an MSI on a share outside the Local Intranet zone
        # ("The publisher of ... could not be verified"). The Scan stage has already checked the
        # installer's signature and SHA256, and Copy-AUPPackageContent verified the copy.
        Force                    = $true
    }
}

#endregion

#region Publish

function Get-AUPCMApplication {
    # The application with this exact name, or $null
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$Name)

    Push-Location "$($SiteCode):\"
    try { return (Get-CMApplication -Name $Name -Fast -ErrorAction SilentlyContinue | Where-Object { $_.LocalizedDisplayName -eq $Name } | Select-Object -First 1) }
    finally { Pop-Location }
}

function Publish-AUPCMApplication {
    # Publishes a staged package: copies it to the content share (verified by SHA256), creates
    # the application and its deployment type (Windows Installer for a Plain MSI package, else
    # Script, with detection), moves it to a console
    # folder when one is given, and distributes the content to the DP group.
    # An application with the same name is never changed: with the same content location it
    # is reported as already published, otherwise this throws.
    # Returns Name, ContentUnc, Created, Distributed.
    param(
        [Parameter(Mandatory)][string]$PackagePath,
        [Parameter(Mandatory)]$Settings,
        [Parameter(Mandatory)][string]$Name,
        [string]$Publisher,
        [Parameter(Mandatory)][string]$Version,
        [string]$Arch = 'x64',
        [string]$AppId,
        [string]$Description = '',
        [switch]$Force
    )

    # Any cmdlet error must stop here, so a failure is never reported as done
    $ErrorActionPreference = 'Stop'
    foreach ($required in 'SiteCode', 'SiteServer', 'ContentShare') {
        if (-not $Settings.$required) { throw "Set $required in settings.json before publishing." }
    }
    $manifestPath = Join-Path $PackagePath 'stage-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw "No stage-manifest.json in $PackagePath; build the package first." }
    $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json

    $appName = Get-AUPCMAppName -Template $Settings.AppNameTemplate -Name $Name -Publisher $Publisher -Version $Version -Arch $Arch
    $location = Get-AUPContentLocation -ContentShare $Settings.ContentShare -ContentLocalPath $Settings.ContentLocalPath `
        -FolderPattern $Settings.ContentFolderPattern -Name $Name -Publisher $Publisher -Version $Version -Arch $Arch -AppId $AppId
    $contentUnc = $location.Unc.TrimEnd('\') + '\'
    # A Windows Installer deployment type takes the MSI's folder (Files\) as its content
    $msiType = Test-AUPMsiDeploymentType -Manifest $manifest -Settings $Settings
    $dtContentUnc = if ($msiType) { $contentUnc + 'Files\' } else { $contentUnc }
    $result = [pscustomobject][ordered]@{ Name = $appName; ContentUnc = $contentUnc; Created = $false; Distributed = $false; ContentCopied = $false
        DeploymentType = $(if ($msiType) { 'WindowsInstaller' } else { 'Script' }) }

    Connect-AUPCMSite -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer
    $existing = Get-AUPCMApplication -SiteCode $Settings.SiteCode -Name $appName
    if ($existing) {
        $existingLocation = ''
        try {
            # -Fast leaves SDMPackageXML empty, so read the full object
            Push-Location "$($Settings.SiteCode):\"
            try { $full = Get-CMApplication -Id $existing.CI_ID -ErrorAction Stop } finally { Pop-Location }
            $xml = [xml]$full.SDMPackageXML
            $existingLocation = [string]@($xml.AppMgmtDigest.DeploymentType)[0].Installer.Contents.Content.Location
        } catch { }
        if ($existingLocation.TrimEnd('\') -ieq $contentUnc.TrimEnd('\') -or $existingLocation.TrimEnd('\') -ieq ($contentUnc + 'Files').TrimEnd('\')) {
            Write-AUPLog "  '$appName' already exists with this content; left as it is"
            return $result
        }
        throw "An application named '$appName' already exists in site $($Settings.SiteCode) with other content ($existingLocation). Rename or remove it first."
    }

    # File work happens outside the CMSite drive, where the file system cmdlets work normally
    $copy = Copy-AUPPackageContent -Source $PackagePath -Destination $location.CopyTo -Force:$Force
    $result.ContentCopied = $copy.Copied
    Write-AUPLog ("  Content " + $(if ($copy.Copied) { 'copied to' } else { 'already in' }) + " $contentUnc ($($copy.Files) files, SHA256 verified)")
    if (-not (Test-Path -LiteralPath $location.Unc)) { throw "The content was written to $($location.CopyTo) but $($location.Unc) is not reachable." }

    $detectionScript = ''
    $detectionFile = Join-Path $PackagePath 'Detect-Application.ps1'
    if (Test-Path -LiteralPath $detectionFile) { $detectionScript = [IO.File]::ReadAllText($detectionFile) }
    $dt = Get-AUPDeploymentTypeParameters -Manifest $manifest -ApplicationName $appName -ContentLocation $contentUnc `
        -DetectionScript $detectionScript -EstimatedRuntimeMins $Settings.EstimatedRuntimeMins -MaximumRuntimeMins $Settings.MaximumRuntimeMins
    $iconFile = Join-Path $PackagePath 'icon.png'

    Push-Location "$($Settings.SiteCode):\"
    try {
        $newApp = @{
            Name            = $appName
            Publisher       = $Publisher
            SoftwareVersion = $Version
            Description     = $Description
            ErrorAction     = 'Stop'
        }
        if (Test-Path -LiteralPath "FileSystem::$iconFile") { $newApp['IconLocationFile'] = $iconFile }
        $application = New-CMApplication @newApp
        $result.Created = $true
        Write-AUPLog "  Created application '$appName'"

        try {
            if ($msiType) {
                # ConfigMgr reads the MSI from the share: product code detection, and the
                # Windows Installer source list kept current from the DP content
                $msiParameters = Get-AUPMsiDeploymentTypeParameters -Manifest $manifest -ApplicationName $appName -ContentLocation $dtContentUnc `
                    -EstimatedRuntimeMins $Settings.EstimatedRuntimeMins -MaximumRuntimeMins $Settings.MaximumRuntimeMins
                [void](Add-CMMsiDeploymentType @msiParameters -ErrorAction Stop)
                Write-AUPLog "  Added deployment type '$($msiParameters.DeploymentTypeName)' (Windows Installer, product code $($manifest.Msi.ProductCode))"
            }
            else {
                $dtParameters = @{} + $dt.Parameters
                if ($dt.DetectionClause) {
                    $dtParameters['AddDetectionClause'] = New-CMDetectionClauseWindowsInstaller -ProductCode $dt.DetectionClause -Existence
                }
                [void](Add-CMScriptDeploymentType @dtParameters -ErrorAction Stop)
                Write-AUPLog "  Added deployment type '$($dt.Parameters.DeploymentTypeName)' ($(if ($dt.DetectionClause) { "MSI product code $($dt.DetectionClause)" } else { 'script detection' }))"
            }
        }
        catch {
            # An application without a deployment type is of no use; remove it again
            Remove-CMApplication -InputObject $application -Force -ErrorAction SilentlyContinue
            $result.Created = $false
            throw "Could not add the deployment type: $($_.Exception.Message)"
        }

        # The application exists from here on; later failures are reported, not thrown, so the
        # catalog records the application and the step can be repeated by hand
        if ($Settings.CMApplicationFolder) {
            $folder = "$($Settings.SiteCode):\Application\$($Settings.CMApplicationFolder.Trim('\'))"
            try {
                if (Test-Path $folder) { Move-CMObject -FolderPath $folder -InputObject $application }
                else { Write-AUPLog "  Console folder $folder not found; the application stays in the root" 'WARN' }
            }
            catch { Write-AUPLog "  Could not move the application to $folder`: $($_.Exception.Message)" 'WARN' }
        }

        if ($Settings.DistributionPointGroup) {
            try {
                Start-CMContentDistribution -ApplicationName $appName -DistributionPointGroupName $Settings.DistributionPointGroup
                $result.Distributed = $true
                Write-AUPLog "  Distribution to '$($Settings.DistributionPointGroup)' started"
            }
            catch { Write-AUPLog "  Distribution to '$($Settings.DistributionPointGroup)' failed: $($_.Exception.Message). Distribute the content from the console." 'WARN' }
        }
        else {
            Write-AUPLog '  DistributionPointGroup is not set; content not distributed' 'WARN'
        }
    }
    finally {
        Pop-Location
    }
    return $result
}

function Set-AUPCMSupersedence {
    # Makes every deployment type of -NewName supersede every deployment type of -OldName.
    # -Uninstall removes the old version before the new one installs. -Remove takes the
    # supersedence away again.
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$SiteServer,
          [Parameter(Mandatory)][string]$NewName, [Parameter(Mandatory)][string]$OldName, [switch]$Uninstall, [switch]$Remove)

    # Any cmdlet error must stop here, so a failure is never reported as done
    $ErrorActionPreference = 'Stop'
    if ($NewName -eq $OldName) { throw 'An application cannot supersede itself.' }
    Connect-AUPCMSite -SiteCode $SiteCode -SiteServer $SiteServer
    Push-Location "$($SiteCode):\"
    try {
        $newTypes = @(Get-CMDeploymentType -ApplicationName $NewName -ErrorAction Stop)
        $oldApp = Get-CMApplication -Name $OldName -Fast -ErrorAction Stop | Where-Object { $_.LocalizedDisplayName -eq $OldName } | Select-Object -First 1
        if (-not $newTypes) { throw "Application '$NewName' has no deployment type." }
        if (-not $oldApp) { throw "Application '$OldName' was not found." }
        $oldTypes = @(Get-CMDeploymentType -ApplicationName $OldName -ErrorAction Stop)
        foreach ($newType in $newTypes) {
            foreach ($oldType in $oldTypes) {
                $parameters = @{
                    Name                  = $NewName
                    CurrentDeploymentType = $newType
                    SupersededApplication = $oldApp
                    OldDeploymentType     = $oldType
                    ErrorAction           = 'Stop'
                }
                # IsUninstall is a Boolean parameter, not a switch
                if ($Remove) { $parameters['RemoveSupersedence'] = $true; $parameters['Force'] = $true }
                else { $parameters['IsUninstall'] = [bool]$Uninstall }
                Set-CMApplicationSupersedence @parameters | Out-Null
            }
        }
        return [pscustomobject]@{ NewName = $NewName; OldName = $OldName; Pairs = $newTypes.Count * $oldTypes.Count; Uninstall = [bool]$Uninstall; Removed = [bool]$Remove }
    }
    finally {
        Pop-Location
    }
}

#endregion

#region Deployments and status

$script:AppStatusNames = @{ 1 = 'Success'; 2 = 'InProgress'; 3 = 'RequirementsNotMet'; 4 = 'Unknown'; 5 = 'Error' }

function Get-AUPCMAppDeployment {
    # Deployments of an application to a collection (both install and uninstall)
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$AppName, [Parameter(Mandatory)][string]$Collection)

    Push-Location "$($SiteCode):\"
    try {
        @(Get-CMApplicationDeployment -Name $AppName -CollectionName $Collection -ErrorAction SilentlyContinue)
    }
    finally { Pop-Location }
}

function New-AUPCMDeployment {
    # Deploys an application to a collection: Required deployments start now with notifications
    # hidden and may run outside maintenance windows (for test collections); Available ones only
    # become visible in Software Center. An existing deployment of the app to the collection is
    # reused when its action matches, and otherwise this throws.
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$SiteServer,
          [Parameter(Mandatory)][string]$AppName, [Parameter(Mandatory)][string]$Collection,
          [ValidateSet('Install', 'Uninstall')][string]$Action = 'Install',
          [ValidateSet('Required', 'Available')][string]$Purpose = 'Required',
          [string]$Comment = 'AppUpdatePipeline')

    $ErrorActionPreference = 'Stop'
    Connect-AUPCMSite -SiteCode $SiteCode -SiteServer $SiteServer
    $desired = if ($Action -eq 'Install') { 1 } else { 2 }   # DesiredConfigType: 1 install, 2 uninstall
    $existing = @(Get-AUPCMAppDeployment -SiteCode $SiteCode -AppName $AppName -Collection $Collection)
    if ($existing) {
        $same = $existing | Where-Object { $_.DesiredConfigType -eq $desired } | Select-Object -First 1
        if ($same) { return [pscustomobject]@{ AssignmentID = $same.AssignmentID; Created = $false } }
        throw "'$AppName' already has a deployment with another action to '$Collection'. Remove it first."
    }

    Push-Location "$($SiteCode):\"
    try {
        $now = Get-Date
        $parameters = @{
            Name              = $AppName
            CollectionName    = $Collection
            DeployAction      = $Action
            DeployPurpose     = $Purpose
            AvailableDateTime = $now
            TimeBaseOn        = 'LocalTime'
            UserNotification  = 'HideAll'
            Comment           = $Comment
        }
        if ($Purpose -eq 'Required') {
            $parameters['DeadlineDateTime'] = $now
            $parameters['OverrideServiceWindow'] = $true
            $parameters['RebootOutsideServiceWindow'] = $false
        }
        elseif ($Action -eq 'Install') {
            $parameters['UserNotification'] = 'DisplaySoftwareCenterOnly'
        }
        $deployment = New-CMApplicationDeployment @parameters
        return [pscustomobject]@{ AssignmentID = $deployment.AssignmentID; Created = $true }
    }
    finally { Pop-Location }
}

function Remove-AUPCMDeployment {
    # Removes every deployment of an application to a collection. Returns how many were removed.
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$SiteServer,
          [Parameter(Mandatory)][string]$AppName, [Parameter(Mandatory)][string]$Collection)

    $ErrorActionPreference = 'Stop'
    Connect-AUPCMSite -SiteCode $SiteCode -SiteServer $SiteServer
    $existing = @(Get-AUPCMAppDeployment -SiteCode $SiteCode -AppName $AppName -Collection $Collection)
    if (-not $existing) { return 0 }
    Push-Location "$($SiteCode):\"
    try { foreach ($deployment in $existing) { Remove-CMApplicationDeployment -InputObject $deployment -Force } }
    finally { Pop-Location }
    return $existing.Count
}

function Get-AUPCMCollectionDevices {
    # Names of the devices in a collection
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$Collection)

    Push-Location "$($SiteCode):\"
    try { @(Get-CMCollectionMember -CollectionName $Collection -ErrorAction Stop | ForEach-Object { $_.Name } | Sort-Object -Unique) }
    finally { Pop-Location }
}

function Request-AUPCMPolicy {
    # Asks the collection's clients to download policy now, through the client notification channel
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$Collection)

    Push-Location "$($SiteCode):\"
    try { Invoke-CMClientAction -CollectionName $Collection -ActionType ClientNotificationRequestMachinePolicyNow -ErrorAction Stop }
    finally { Pop-Location }
}

function Get-AUPCMDeploymentResults {
    # Per-device result of an application's deployment to a collection, as the site sees it
    # (SMS_AppDeploymentAssetDetails, filled from client state messages): Device, Status
    # (Success, InProgress, RequirementsNotMet, Unknown, Error), EnforcementState.
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$SiteServer,
          [Parameter(Mandatory)][string]$AppName, [Parameter(Mandatory)][string]$Collection, [string]$AssignmentID)

    $filter = "AppName='$($AppName.Replace("'", "\'"))' AND CollectionName='$($Collection.Replace("'", "\'"))'"
    if ($AssignmentID) { $filter += " AND AssignmentID=$([int]$AssignmentID)" }
    $rows = @(Get-CimInstance -ComputerName $SiteServer -Namespace "root\SMS\site_$SiteCode" -ClassName SMS_AppDeploymentAssetDetails -Filter $filter -ErrorAction Stop)
    foreach ($row in $rows) {
        $status = $script:AppStatusNames[[int]$row.AppStatusType]
        [pscustomobject][ordered]@{
            Device           = [string]$row.MachineName
            Status           = if ($status) { $status } else { 'Unknown' }
            EnforcementState = $row.EnforcementState
            Source           = 'Site'
        }
    }
}

#endregion

#region Environment check

function Test-AUPCMEnvironment {
    # Checks the ConfigMgr settings before anything is published: console and site, the content
    # share (reachable, writable, readable by the site server's computer account), the DP group
    # and the collections. Read only, apart from a temporary file written and removed on the
    # share. Returns one row per check: Check, Ok, Detail.
    param([Parameter(Mandatory)]$Settings)

    $rows = New-Object System.Collections.Generic.List[object]
    $add = { param($check, $ok, $detail) $rows.Add([pscustomobject][ordered]@{ Check = $check; Ok = [bool]$ok; Detail = [string]$detail }) }

    if (-not $Settings.SiteCode -or -not $Settings.SiteServer) {
        & $add 'Site' $false 'SiteCode and SiteServer are not set'
        return $rows.ToArray()
    }
    try {
        Connect-AUPCMSite -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer
        & $add 'Site' $true "$($Settings.SiteCode) on $($Settings.SiteServer)"
    }
    catch {
        & $add 'Site' $false $_.Exception.Message
        return $rows.ToArray()
    }

    # Content share
    if (-not $Settings.ContentShare) { & $add 'Content share' $false 'ContentShare is not set' }
    elseif (-not (Test-Path -LiteralPath $Settings.ContentShare)) { & $add 'Content share' $false "$($Settings.ContentShare) is not reachable" }
    else {
        & $add 'Content share' $true $Settings.ContentShare
        $probe = Join-Path $Settings.ContentShare ("AUP_write_test_" + [guid]::NewGuid().ToString('N') + '.tmp')
        try {
            Set-Content -LiteralPath $probe -Value 'test' -ErrorAction Stop
            Remove-Item -LiteralPath $probe -Force -ErrorAction Stop
            & $add 'Share write access' $true "$env:USERDOMAIN\$env:USERNAME can write"
        }
        catch { & $add 'Share write access' $false $_.Exception.Message }

        # The site server reads the content with its computer account
        $account = "$($Settings.SiteServer.Split('.')[0])$"
        try {
            $rules = @((Get-Acl -LiteralPath $Settings.ContentShare).Access | Where-Object {
                $_.AccessControlType -eq 'Allow' -and $_.IdentityReference.Value -match ('\\' + [regex]::Escape($account) + '$') -and
                ($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::ReadAndExecute) -eq [Security.AccessControl.FileSystemRights]::ReadAndExecute })
            if ($rules) { & $add 'Site server read access' $true "$($rules[0].IdentityReference) has $($rules[0].FileSystemRights) (NTFS)" }
            else { & $add 'Site server read access' $false "No NTFS read rule for $account on $($Settings.ContentShare); a group membership may still grant it" }
        }
        catch { & $add 'Site server read access' $false "Could not read the ACL: $($_.Exception.Message)" }
    }
    if ($Settings.ContentLocalPath) {
        $exists = Test-Path -LiteralPath $Settings.ContentLocalPath
        & $add 'Content local path' $exists $(if ($exists) { "$($Settings.ContentLocalPath) (used when running on the share host)" } else { "$($Settings.ContentLocalPath) not found" })
    }

    Push-Location "$($Settings.SiteCode):\"
    try {
        if ($Settings.DistributionPointGroup) {
            $group = Get-CMDistributionPointGroup -Name $Settings.DistributionPointGroup -ErrorAction SilentlyContinue
            & $add 'DP group' ([bool]$group) $(if ($group) { "$($group.Name) ($($group.MemberCount) member(s))" } else { "'$($Settings.DistributionPointGroup)' not found" })
        }
        else { & $add 'DP group' $false 'DistributionPointGroup is not set' }

        foreach ($setting in 'TestCollection', 'PromoteCollection') {
            $name = $Settings.$setting
            if (-not $name) { & $add $setting $false "$setting is not set"; continue }
            $collection = Get-CMCollection -Name $name -ErrorAction SilentlyContinue | Select-Object -First 1
            & $add $setting ([bool]$collection) $(if ($collection) { "$name ($($collection.CollectionID), $($collection.MemberCount) member(s))" } else { "'$name' not found" })
        }

        if ($Settings.CMApplicationFolder) {
            $folder = "$($Settings.SiteCode):\Application\$($Settings.CMApplicationFolder.Trim('\'))"
            & $add 'Console folder' (Test-Path $folder) $folder
        }
    }
    finally {
        Pop-Location
    }

    $template = if ($Settings.AppNameTemplate) { $Settings.AppNameTemplate } else { '{Name} {Arch} {Version}' }
    & $add 'Name template' $true ("$template, e.g. " + (Get-AUPCMAppName -Template $template -Name '7-Zip 24.08 (x64)' -Version '26.06' -Arch 'x64'))
    & $add 'Supersedence' ($Settings.SupersedenceMode -in 'Manual', 'Automatic') "SupersedenceMode $($Settings.SupersedenceMode)"
    $msiType = if ($Settings.MsiDeploymentType) { [string]$Settings.MsiDeploymentType } else { 'WindowsInstaller' }
    & $add 'MSI deployment type' ($msiType -in 'WindowsInstaller', 'Script') "MsiDeploymentType $msiType"
    return $rows.ToArray()
}

#endregion
