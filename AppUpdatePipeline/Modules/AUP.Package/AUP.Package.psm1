<#
    AUP.Package - the Package stage for AppUpdatePipeline.

    Builds a staged package folder for one installer:
      Plain   install.cmd / uninstall.cmd running msiexec (the default for MSI installers)
      PSADT   a PSAppDeployToolkit 4 folder from New-ADTTemplate, with a generated
              Invoke-AppDeployToolkit.ps1 (the default for EXE installers and for apps with
              processes to close or pre/post steps)
      PSADTNoConfig  shown as "PSADT (no-config)": a PSADT 4 folder whose AppName is left
              blank, so PSADT's Zero-Config MSI mode installs, uninstalls and repairs the one
              MSI in Files\ (MSI only; other apps fall back to PSADT, with the reason)
    MSI transforms (recipe Transforms) are copied into Files\ and applied by every format.
    Every package also gets Files\ (the installer, or the unpacked self-extractor),
    Detect-Application.ps1, stage-manifest.json and, when one can be extracted, icon.png.

    PSADT is LGPL-3.0. Its files are copied unmodified by New-ADTTemplate; only the
    Invoke-AppDeployToolkit.ps1 template (meant to be edited) is changed.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Analysis\AUP.Analysis.psd1')

$script:ManifestSchemaVersion = 1

#region Package specification

function ConvertTo-AUPStringArray {
    # Accepts an array, or a comma or semicolon separated string, and returns trimmed values
    param($Value)
    @($Value | ForEach-Object { [string]$_ -split '[,;]' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Resolve-AUPPackageSpec {
    # Combines the analysis with the app's recipe into what gets packaged. Recipe values win
    # when set. Returns Format, Type (the installer type that runs), InstallerFile (path below
    # Files\), InstallArgs, UninstallArgs, UninstallMethod, UninstallCommand, ProductCode,
    # Detection, CloseProcesses, SuccessExitCodes, the pre/post steps, and SwitchKey (what an
    # operator confirms for EXE installers).
    param([Parameter(Mandatory)]$Analysis, $Recipe)

    $get = { param($name) if ($Recipe -and $Recipe.PSObject.Properties[$name] -and $null -ne $Recipe.$name -and [string]$Recipe.$name -ne '') { $Recipe.$name } else { $null } }

    $type = Get-AUPEffectiveInstallerType $Analysis
    $installerFile = if ($Analysis.PayloadMode -eq 'Extract') { $Analysis.InnerInstaller } else { [IO.Path]::GetFileName($Analysis.File) }

    $installArgs = & $get 'InstallArgs'
    if ($null -eq $installArgs) { $installArgs = [string]$Analysis.InstallArgs }
    $uninstallArgs = & $get 'UninstallArgs'
    if ($null -eq $uninstallArgs) { $uninstallArgs = [string]$Analysis.UninstallArgs }
    $uninstallCommand = [string](& $get 'UninstallCommand')
    $uninstallMethod = if ($uninstallCommand) { 'Command' } else { [string]$Analysis.UninstallMethod }
    if ($uninstallMethod -eq 'MsiProductCode' -and -not $Analysis.ProductCode) { $uninstallMethod = 'Arp' }

    $detection = & $get 'Detection'
    if (-not $detection) { $detection = $Analysis.Detection }

    $closeProcesses = @(ConvertTo-AUPStringArray (& $get 'CloseProcesses') | ForEach-Object { $_ -replace '\.exe$', '' })
    $successCodes = @(ConvertTo-AUPStringArray (& $get 'SuccessExitCodes') | ForEach-Object { [int]$_ })
    $steps = [ordered]@{}
    foreach ($name in 'PreInstall', 'PostInstall', 'PreUninstall', 'PostUninstall') { $steps[$name] = [string](& $get $name) }
    $hasSteps = [bool]($steps.Values | Where-Object { $_ })

    # MSI transforms (.mst): file paths, copied into Files\ by New-AUPPackage
    $transforms = @(ConvertTo-AUPStringArray (& $get 'Transforms'))

    $format = [string](& $get 'Format')
    if (-not $format -or $format -eq 'Auto') {
        $format = if ($type -eq 'MSI' -and -not $closeProcesses -and -not $hasSteps) { 'Plain' } else { 'PSADT' }
    }
    # PSADT (no-config) leaves AppName blank so PSADT installs the one MSI in Files\ by itself.
    # That has no place for extra MSI arguments, a custom uninstall or more than one
    # transform; those apps get the generated PSADT script instead, with the reason.
    $formatNote = ''
    if ($format -eq 'PSADTNoConfig') {
        $reasons = @()
        if ($type -ne 'MSI') { $reasons += "the installer is $type, not an MSI" }
        if ($Analysis.PayloadMode -eq 'Extract') { $reasons += 'the MSI comes out of a self-extractor' }
        if ($installArgs) { $reasons += 'the recipe has install arguments' }
        if ($uninstallArgs) { $reasons += 'the recipe has uninstall arguments' }
        if ($uninstallCommand) { $reasons += 'the recipe has an uninstall command' }
        if ($transforms.Count -gt 1) { $reasons += 'more than one transform (no-config applies one)' }
        if ($reasons) {
            $format = 'PSADT'
            $formatNote = "PSADT (no-config) not used: $($reasons -join '; ')"
        }
    }
    # The transform names in Files\. No-config only finds a transform named like the MSI.
    $transformNames = @(if ($format -eq 'PSADTNoConfig' -and $transforms) {
        [IO.Path]::GetFileNameWithoutExtension($installerFile) + '.mst'
    } else { $transforms | ForEach-Object { [IO.Path]::GetFileName($_) } })

    $spec = [ordered]@{
        Format           = $format
        FormatNote       = $formatNote
        Type             = $type
        InstallerFile    = $installerFile
        InstallArgs      = [string]$installArgs
        UninstallArgs    = [string]$uninstallArgs
        UninstallMethod  = $uninstallMethod
        UninstallCommand = $uninstallCommand
        ProductCode      = [string]$Analysis.ProductCode
        Detection        = $detection
        CloseProcesses   = $closeProcesses
        SuccessExitCodes = $successCodes
        Scope            = [string]$Analysis.Scope
        PreInstall       = $steps.PreInstall
        PostInstall      = $steps.PostInstall
        PreUninstall     = $steps.PreUninstall
        PostUninstall    = $steps.PostUninstall
        Transforms       = $transforms
        TransformNames   = $transformNames
        NeedsConfirmation = $type -ne 'MSI'
        SwitchKey        = ''
    }
    $spec.SwitchKey = "$type|$($spec.InstallArgs)|$($spec.UninstallMethod)|$($spec.UninstallArgs)|$uninstallCommand|" + ($detection | ConvertTo-Json -Compress -Depth 4) +
        $(if ($transformNames) { '|' + ($transformNames -join ';') } else { '' })
    return [pscustomobject]$spec
}

function Test-AUPPackageSpec {
    # Problems that stop packaging, as strings; none means the spec can be packaged
    param([Parameter(Mandatory)]$Spec, [Parameter(Mandatory)]$Analysis)

    $problems = @()
    if (-not $Analysis.Packageable -and $Spec.Format -notlike 'PSADT*') { $problems += "$($Analysis.InstallerType) installers are not packaged automatically. $($Analysis.Notes)" }
    elseif (-not $Analysis.Packageable) { $problems += "$($Analysis.InstallerType) installers are not packaged automatically." }
    if (-not $Spec.InstallerFile) { $problems += 'No installer file to run.' }
    if ($Spec.Type -ne 'MSI' -and -not $Spec.InstallArgs) { $problems += 'No silent install switches: set InstallArgs in the recipe.' }
    if ($Spec.Format -eq 'Plain' -and $Spec.Type -ne 'MSI' -and -not $Spec.UninstallCommand) {
        $problems += 'A plain wrapper for an EXE needs UninstallCommand in the recipe; use Format PSADT to uninstall from Add/Remove Programs.'
    }
    if (-not $Spec.Detection -or -not $Spec.Detection.Type) { $problems += 'No detection rule.' }
    if ($Spec.Format -eq 'PSADT' -and $Spec.UninstallMethod -eq 'Arp' -and -not (Get-AUPArpUninstallName $Spec)) {
        $problems += 'Uninstall from Add/Remove Programs needs an ArpEntry detection whose DisplayName names the app, or an UninstallCommand in the recipe.'
    }
    if (@($Spec.Transforms).Count) {
        if ($Spec.Type -ne 'MSI') { $problems += "Transforms apply only to MSI installers; this installer is $($Spec.Type)." }
        foreach ($transform in @($Spec.Transforms)) {
            if ([IO.Path]::GetExtension($transform) -ne '.mst') { $problems += "Transform '$transform' is not an .mst file." }
        }
        $names = @($Spec.TransformNames)
        if (@($names | Select-Object -Unique).Count -ne $names.Count) { $problems += 'Two transforms have the same file name.' }
    }
    return $problems
}

#endregion

#region Generated scripts

function ConvertTo-AUPPsString {
    # A PowerShell single-quoted string literal
    param([string]$Text)
    return "'" + ([string]$Text).Replace("'", "''") + "'"
}

function ConvertTo-AUPCmdText {
    # Escapes % for a .cmd file
    param([string]$Text)
    return ([string]$Text).Replace('%', '%%')
}

function Split-AUPCommandLine {
    # Splits '"C:\Path\app.exe" /args' or 'C:\Path\app.exe /args' into FilePath and Arguments
    param([string]$CommandLine)

    $text = $CommandLine.Trim()
    if ($text -match '^"([^"]+)"\s*(.*)$') { return [pscustomobject]@{ FilePath = $Matches[1]; Arguments = $Matches[2].Trim() } }
    if ($text -match '^(.+?\.exe)\s*(.*)$') { return [pscustomobject]@{ FilePath = $Matches[1]; Arguments = $Matches[2].Trim() } }
    if ($text -match '^(\S+)\s*(.*)$') { return [pscustomobject]@{ FilePath = $Matches[1]; Arguments = $Matches[2].Trim() } }
    return [pscustomobject]@{ FilePath = $text; Arguments = '' }
}

function Get-AUPLogName {
    param([string]$AppName, [string]$Version, [string]$Action)
    $name = ($AppName -replace '[^A-Za-z0-9]+', '_').Trim('_')
    return "AUP_${name}_${Version}_$Action.log"
}

function New-AUPPlainWrapper {
    # Returns Install and Uninstall .cmd text for a plain package
    param([Parameter(Mandatory)]$Spec, [string]$AppName, [string]$Version)

    $header = "@echo off`r`nrem $AppName $Version - generated by AppUpdatePipeline`r`n"
    $installLog = '%WINDIR%\Temp\' + (Get-AUPLogName $AppName $Version 'Install')
    $uninstallLog = '%WINDIR%\Temp\' + (Get-AUPLogName $AppName $Version 'Uninstall')
    $file = (ConvertTo-AUPCmdText $Spec.InstallerFile).Replace('/', '\')

    if ($Spec.Type -eq 'MSI') {
        $extra = if ($Spec.InstallArgs) { ' ' + (ConvertTo-AUPCmdText $Spec.InstallArgs) } else { '' }
        # Transforms by full path, so they apply whatever the working directory is
        if (@($Spec.TransformNames).Count) {
            $extra = ' TRANSFORMS="' + ((@($Spec.TransformNames) | ForEach-Object { '%~dp0Files\' + (ConvertTo-AUPCmdText $_) }) -join ';') + '"' + $extra
        }
        $install = "msiexec.exe /i `"%~dp0Files\$file`" /qn /norestart$extra /l*v `"$installLog`""
        $uninstallExtra = if ($Spec.UninstallArgs) { ' ' + (ConvertTo-AUPCmdText $Spec.UninstallArgs) } else { '' }
        $uninstall = if ($Spec.UninstallCommand) { ConvertTo-AUPCmdText $Spec.UninstallCommand }
                     else { "msiexec.exe /x $($Spec.ProductCode) /qn /norestart$uninstallExtra /l*v `"$uninstallLog`"" }
    }
    else {
        $install = "`"%~dp0Files\$file`" " + (ConvertTo-AUPCmdText $Spec.InstallArgs)
        $uninstall = ConvertTo-AUPCmdText $Spec.UninstallCommand
    }

    [pscustomobject]@{
        Install   = $header + $install.TrimEnd() + "`r`nexit /b %ERRORLEVEL%`r`n"
        Uninstall = $header + $uninstall.TrimEnd() + "`r`nexit /b %ERRORLEVEL%`r`n"
    }
}

function Get-AUPMsiCommands {
    # The msiexec command lines for a ConfigMgr Windows Installer deployment type, run from the
    # folder that holds the MSI (the package's Files\, which becomes the content). Only for a
    # Plain package of an MSI that is not unpacked from a self-extractor and has a product code;
    # returns $null otherwise. ConfigMgr expands %WINDIR% in the command lines.
    param([Parameter(Mandatory)]$Spec, [string]$AppName, [string]$Version)

    if ($Spec.Format -ne 'Plain' -or $Spec.Type -ne 'MSI' -or -not $Spec.ProductCode -or ([string]$Spec.InstallerFile).Contains('\') -or ([string]$Spec.InstallerFile).Contains('/')) { return $null }
    $log = { param($action) '"%WINDIR%\Temp\' + (Get-AUPLogName $AppName $Version $action) + '"' }
    $install = "msiexec.exe /i `"$($Spec.InstallerFile)`" /qn /norestart"
    if (@($Spec.TransformNames).Count) { $install += ' TRANSFORMS="' + (@($Spec.TransformNames) -join ';') + '"' }
    if ($Spec.InstallArgs) { $install += " $($Spec.InstallArgs)" }
    $install += ' /l*v ' + (& $log 'Install')
    $uninstall = if ($Spec.UninstallCommand) { [string]$Spec.UninstallCommand }
                 else { "msiexec.exe /x $($Spec.ProductCode) /qn /norestart$(if ($Spec.UninstallArgs) { " $($Spec.UninstallArgs)" }) /l*v $(& $log 'Uninstall')" }
    # Repair by product code: Windows Installer finds the source through the source list that
    # ConfigMgr keeps current (Windows Installer source management)
    $repair = "msiexec.exe /fomus $($Spec.ProductCode) /qn /norestart /l*v $(& $log 'Repair')"
    [pscustomobject][ordered]@{ File = "Files\$($Spec.InstallerFile)"; ProductCode = $Spec.ProductCode; Install = $install; Uninstall = $uninstall; Repair = $repair }
}

function Get-AUPPsadtInstallCode {
    # The PSADT 4 lines that install (or repair) the app
    param([Parameter(Mandatory)]$Spec, [ValidateSet('Install', 'Repair')][string]$Action = 'Install')

    $file = "(Join-Path -Path `$adtSession.DirFiles -ChildPath $(ConvertTo-AUPPsString $Spec.InstallerFile))"
    $codes = if ($Spec.SuccessExitCodes) { ' -SuccessExitCodes ' + ($Spec.SuccessExitCodes -join ', ') } else { '' }
    if ($Spec.Type -eq 'MSI') {
        $extra = if ($Spec.InstallArgs) { " -AdditionalArgumentList $(ConvertTo-AUPPsString $Spec.InstallArgs)" } else { '' }
        # PSADT looks for the transforms next to the MSI, in Files\
        if (@($Spec.TransformNames).Count) { $extra = " -Transforms $((@($Spec.TransformNames) | ForEach-Object { ConvertTo-AUPPsString $_ }) -join ', ')" + $extra }
        return "    Start-ADTMsiProcess -Action $Action -FilePath $file$extra$codes"
    }
    return "    Start-ADTProcess -FilePath $file -ArgumentList $(ConvertTo-AUPPsString $Spec.InstallArgs)$codes"
}

function Get-AUPArpUninstallName {
    # The Add/Remove Programs name pattern the PSADT uninstall matches, or '' when there is no
    # safe one. A pattern must name the app: '*' or a bare wildcard would match every entry.
    param([Parameter(Mandatory)]$Spec)

    if (-not $Spec.Detection -or $Spec.Detection.Type -ne 'ArpEntry') { return '' }
    $name = [string]$Spec.Detection.DisplayName
    if (($name -replace '[\*\?\s]', '').Length -lt 3) { return '' }
    return $name
}

function Get-AUPPsadtUninstallCode {
    # The PSADT 4 lines that uninstall the app
    param([Parameter(Mandatory)]$Spec)

    $codes = if ($Spec.SuccessExitCodes) { ' -SuccessExitCodes ' + ($Spec.SuccessExitCodes -join ', ') } else { '' }
    switch ($Spec.UninstallMethod) {
        'Command' {
            $parts = Split-AUPCommandLine $Spec.UninstallCommand
            $line = "    Start-ADTProcess -FilePath ([Environment]::ExpandEnvironmentVariables($(ConvertTo-AUPPsString $parts.FilePath)))"
            if ($parts.Arguments) { $line += " -ArgumentList $(ConvertTo-AUPPsString $parts.Arguments)" }
            return "$line$codes"
        }
        'MsiProductCode' {
            $extra = if ($Spec.UninstallArgs) { " -AdditionalArgumentList $(ConvertTo-AUPPsString $Spec.UninstallArgs)" } else { '' }
            return "    Start-ADTMsiProcess -Action Uninstall -ProductCode $(ConvertTo-AUPPsString $Spec.ProductCode)$extra$codes"
        }
        default {
            # The Add/Remove Programs entry. NSIS and Inno entries are EXE uninstallers; other
            # frameworks often register the MSI, which PSADT uninstalls with msiexec.
            $name = Get-AUPArpUninstallName $Spec
            if (-not $name) { throw 'Uninstall from Add/Remove Programs needs an ArpEntry detection with a DisplayName, or an UninstallCommand.' }
            $appType = if ($Spec.Type -in 'NSIS', 'InnoSetup', 'BitRock', 'Squirrel') { 'EXE' } else { 'All' }
            $line = "    Uninstall-ADTApplication -Name $(ConvertTo-AUPPsString $name) -NameMatch Wildcard -ApplicationType $appType"
            if ($Spec.UninstallArgs) { $line += " -ArgumentList $(ConvertTo-AUPPsString $Spec.UninstallArgs)" }
            return "$line$codes"
        }
    }
}

function Set-AUPTemplateValue {
    # Replaces the first '<Name> = ...' line in the template, keeping its indent
    param([string]$Text, [string]$Name, [string]$Value)

    # No '$' anchor: in multiline mode it matches only before \n, and the template uses CRLF
    $regex = New-Object regex ("(?m)^([ \t]*)$([regex]::Escape($Name)) = [^\r\n]*")
    if (-not $regex.IsMatch($Text)) { throw "The PSADT template has no '$Name' setting; check the PSAppDeployToolkit version." }
    # '$$' keeps a literal '$' in the value from being read as a substitution
    return $regex.Replace($Text, '${1}' + "$Name = $($Value.Replace('$', '$$'))", 1)
}

function Add-AUPTemplateCode {
    # Inserts code on the lines after a '## <Perform ... here>' marker, indented to the body
    param([string]$Text, [string]$Marker, [string]$Code)

    $index = $Text.IndexOf($Marker, [StringComparison]::Ordinal)
    if ($index -lt 0) { throw "The PSADT template has no '$Marker' section; check the PSAppDeployToolkit version." }
    $lineEnd = $Text.IndexOf("`n", $index)
    if ($lineEnd -lt 0) { $Text += "`r`n"; $lineEnd = $Text.Length - 1 }
    $block = (@($Code -split "`r?`n") | ForEach-Object { if ($_ -match '^\s') { $_ } elseif ($_) { "    $_" } else { '' } }) -join "`r`n"
    return $Text.Insert($lineEnd + 1, $block + "`r`n")
}

function Edit-AUPPsadtScript {
    # Fills in the Invoke-AppDeployToolkit.ps1 template from New-ADTTemplate. Throws when a
    # section the generator relies on is missing (a template change in a later PSADT version).
    param(
        [Parameter(Mandatory)][string]$Template,
        [Parameter(Mandatory)]$Spec,
        [string]$AppName, [string]$Publisher, [string]$Version, [string]$Architecture,
        [string]$Author = 'AppUpdatePipeline'
    )

    $text = $Template
    # No-config: AppName (and the other App values) stay blank, so PSADT takes them from the MSI
    # in Files\ and runs its own install, uninstall and repair of it, with a transform named like
    # the MSI. It also closes the MSI's programs if they run, as well as any listed here.
    $noConfig = $Spec.Format -eq 'PSADTNoConfig'
    if (-not $noConfig) {
        $text = Set-AUPTemplateValue $text 'AppVendor' (ConvertTo-AUPPsString $Publisher)
        $text = Set-AUPTemplateValue $text 'AppName' (ConvertTo-AUPPsString $AppName)
        $text = Set-AUPTemplateValue $text 'AppVersion' (ConvertTo-AUPPsString $Version)
        $text = Set-AUPTemplateValue $text 'AppArch' (ConvertTo-AUPPsString $Architecture)
    }
    elseif ($text -notmatch "(?m)^\s*AppName = ''" -or $text -notmatch 'UseDefaultMsi') {
        throw 'The PSADT template has no Zero-Config MSI section; check the PSAppDeployToolkit version.'
    }
    $text = Set-AUPTemplateValue $text 'AppScriptAuthor' (ConvertTo-AUPPsString $Author)
    $processes = if ($Spec.CloseProcesses) { '@(' + ((@($Spec.CloseProcesses) | ForEach-Object { ConvertTo-AUPPsString $_ }) -join ', ') + ')' } else { '@()' }
    $text = Set-AUPTemplateValue $text 'AppProcessesToClose' $processes
    if ($Spec.SuccessExitCodes) { $text = Set-AUPTemplateValue $text 'AppSuccessExitCodes' ('@(' + (@($Spec.SuccessExitCodes) -join ', ') + ')') }

    if ($Spec.PreInstall)    { $text = Add-AUPTemplateCode $text '## <Perform Pre-Installation tasks here>' $Spec.PreInstall }
    if (-not $noConfig) { $text = Add-AUPTemplateCode $text '## <Perform Installation tasks here>' (Get-AUPPsadtInstallCode -Spec $Spec -Action Install) }
    if ($Spec.PostInstall)   { $text = Add-AUPTemplateCode $text '## <Perform Post-Installation tasks here>' $Spec.PostInstall }
    if ($Spec.PreUninstall)  { $text = Add-AUPTemplateCode $text '## <Perform Pre-Uninstallation tasks here>' $Spec.PreUninstall }
    if (-not $noConfig) { $text = Add-AUPTemplateCode $text '## <Perform Uninstallation tasks here>' (Get-AUPPsadtUninstallCode -Spec $Spec) }
    if ($Spec.PostUninstall) { $text = Add-AUPTemplateCode $text '## <Perform Post-Uninstallation tasks here>' $Spec.PostUninstall }
    if (-not $noConfig) { $text = Add-AUPTemplateCode $text '## <Perform Repair tasks here>' (Get-AUPPsadtInstallCode -Spec $Spec -Action Repair) }

    # The template ends an install with a sample prompt; unattended installs should not show it
    $text = [regex]::Replace($text, '(?ms)^[ \t]*## Display a message at the end of the install\.\r?\n.*?Show-ADTInstallationPrompt[^\n]*\n[ \t]*\}\r?\n', '')
    return $text
}

function New-AUPDetectionScript {
    # A detection script for ConfigMgr (any output means installed) and for test runs.
    # MsiProductCode: the product's uninstall key exists with at least the version.
    # ArpEntry: an Add/Remove Programs entry whose DisplayName matches, with at least the version.
    # File: the file exists with at least the file version.
    param([Parameter(Mandatory)]$Detection, [string]$AppName, [string]$Version)

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("# Detection for $AppName $Version - generated by AppUpdatePipeline")
    $lines.Add('# Writes "Installed" when the application is present; ConfigMgr treats any output as installed.')
    $lines.Add("`$ErrorActionPreference = 'SilentlyContinue'")
    $lines.Add('function ConvertTo-DetectVersion([string]$Text) {')
    $lines.Add('    $match = [regex]::Match([string]$Text, ''\d+(\.\d+){0,3}'')')
    $lines.Add('    if (-not $match.Success) { return $null }')
    $lines.Add('    $parts = @($match.Value -split ''\.'')')
    $lines.Add('    while ($parts.Count -lt 4) { $parts += ''0'' }')
    $lines.Add('    $parsed = $null')
    $lines.Add('    if ([version]::TryParse(($parts -join ''.''), [ref]$parsed)) { return $parsed }')
    $lines.Add('    return $null')
    $lines.Add('}')
    $lines.Add("`$minimum = ConvertTo-DetectVersion $(ConvertTo-AUPPsString $Detection.Version)")
    $lines.Add('$roots = @(''HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'', ''HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'')')

    switch ($Detection.Type) {
        'MsiProductCode' {
            $lines.Add("`$productCode = $(ConvertTo-AUPPsString $Detection.ProductCode)")
            $lines.Add('foreach ($root in $roots) {')
            $lines.Add('    $entry = Get-ItemProperty -LiteralPath (Join-Path $root $productCode)')
            $lines.Add('    if (-not $entry) { continue }')
            $lines.Add('    $found = ConvertTo-DetectVersion $entry.DisplayVersion')
            $lines.Add('    if (-not $minimum -or ($found -and $found -ge $minimum)) { Write-Output ''Installed''; exit 0 }')
            $lines.Add('}')
        }
        'ArpEntry' {
            if ($Detection.Scope -eq 'User') { $lines.Add('$roots += ''HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall''') }
            $lines.Add("`$namePattern = $(ConvertTo-AUPPsString $Detection.DisplayName)")
            $lines.Add('foreach ($root in $roots) {')
            $lines.Add('    foreach ($entry in @(Get-ChildItem -LiteralPath $root | Get-ItemProperty)) {')
            $lines.Add('        if (-not ($entry.DisplayName -like $namePattern)) { continue }')
            $lines.Add('        $found = ConvertTo-DetectVersion $entry.DisplayVersion')
            $lines.Add('        if (-not $minimum -or ($found -and $found -ge $minimum)) { Write-Output ''Installed''; exit 0 }')
            $lines.Add('    }')
            $lines.Add('}')
        }
        'File' {
            $lines.Add("`$path = [Environment]::ExpandEnvironmentVariables($(ConvertTo-AUPPsString $Detection.Path))")
            $lines.Add('if (Test-Path -LiteralPath $path -PathType Leaf) {')
            $lines.Add('    $found = ConvertTo-DetectVersion ([Diagnostics.FileVersionInfo]::GetVersionInfo($path).FileVersion)')
            $lines.Add('    if (-not $minimum -or ($found -and $found -ge $minimum)) { Write-Output ''Installed''; exit 0 }')
            $lines.Add('}')
        }
        default { throw "Unknown detection type '$($Detection.Type)'. Use MsiProductCode, ArpEntry or File." }
    }
    $lines.Add('exit 0')
    return ($lines -join "`r`n") + "`r`n"
}

#endregion

#region Icon

function Save-AUPIcon {
    # Saves the installer's icon as a PNG. For an MSI the Icon table is read with 7-Zip when it
    # is installed. Returns $true when an icon was saved.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Destination, [string]$SevenZipPath)

    Add-Type -AssemblyName System.Drawing
    $source = $Path
    $temp = $null
    try {
        if ($Path -match '\.msi$') {
            $sevenZip = Find-AUP7Zip -PreferredPath $SevenZipPath
            if (-not $sevenZip) { return $false }
            $entries = @(Get-AUPArchiveListing -Path $Path -SevenZipPath $sevenZip)
            $entry = $entries | Where-Object { $_.Name -like 'Icon.*' -and $_.Size -gt 0 } | Sort-Object Size -Descending | Select-Object -First 1
            if (-not $entry) {
                # No Icon table: 7-Zip also lists the files the MSI installs; use the largest EXE
                $entry = $entries | Where-Object { $_.Name -match '\.exe$' -and $_.Size -gt 0 } | Sort-Object Size -Descending | Select-Object -First 1
            }
            if (-not $entry) { return $false }
            $temp = Join-Path ([IO.Path]::GetTempPath()) ('AUP_icon_' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $temp | Out-Null
            & $sevenZip e -y "-o$temp" -- $Path $entry.Name 2>&1 | Out-Null
            $extracted = Get-ChildItem -LiteralPath $temp -File | Select-Object -First 1
            if (-not $extracted) { return $false }
            $bytes = [IO.File]::ReadAllBytes($extracted.FullName)
            $isIco = $bytes.Length -gt 4 -and $bytes[0] -eq 0 -and $bytes[1] -eq 0 -and $bytes[2] -eq 1 -and $bytes[3] -eq 0
            $source = Join-Path $temp ('icon' + $(if ($isIco) { '.ico' } else { '.exe' }))
            Move-Item -LiteralPath $extracted.FullName -Destination $source
        }

        $icon = if ($source -match '\.ico$') { New-Object System.Drawing.Icon($source, 256, 256) }
                else { [System.Drawing.Icon]::ExtractAssociatedIcon($source) }
        if (-not $icon) { return $false }
        $bitmap = $icon.ToBitmap()
        try { $bitmap.Save($Destination, [System.Drawing.Imaging.ImageFormat]::Png) }
        finally { $bitmap.Dispose(); $icon.Dispose() }
        return $true
    }
    catch {
        return $false
    }
    finally {
        if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

#endregion

#region Build and check

function Get-AUPPackageCommands {
    # The install and uninstall command lines ConfigMgr runs for a package format
    param([Parameter(Mandatory)][string]$Format)

    if ($Format -like 'PSADT*') {
        return [pscustomobject]@{
            Install   = 'Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent'
            Uninstall = 'Invoke-AppDeployToolkit.exe -DeploymentType Uninstall -DeployMode Silent'
            Repair    = 'Invoke-AppDeployToolkit.exe -DeploymentType Repair -DeployMode Silent'
        }
    }
    return [pscustomobject]@{ Install = 'install.cmd'; Uninstall = 'uninstall.cmd'; Repair = '' }
}

function New-AUPPackage {
    # Builds the staged package folder -Destination (replaced when -Force is given) and returns
    # Path, Format, ManifestPath, Icon and Commands. -Spec comes from Resolve-AUPPackageSpec.
    # -ManifestData is copied into stage-manifest.json (app id, scan verdict, and so on).
    # (Not named Metadata: that name breaks Pester 3.4 mocks of this function.)
    param(
        [Parameter(Mandatory)][string]$InstallerPath,
        [Parameter(Mandatory)]$Analysis,
        [Parameter(Mandatory)]$Spec,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string]$AppName,
        [string]$Publisher,
        [Parameter(Mandatory)][string]$Version,
        [string]$Architecture,
        [string]$SevenZipPath,
        [hashtable]$ManifestData = @{},
        [switch]$Force
    )

    $problems = @(Test-AUPPackageSpec -Spec $Spec -Analysis $Analysis)
    if ($problems) { throw ($problems -join ' ') }
    if (-not (Test-Path -LiteralPath $InstallerPath -PathType Leaf)) { throw "Installer not found: $InstallerPath" }
    if (-not $Architecture) { $Architecture = if ($Analysis.Architecture) { $Analysis.Architecture } else { 'x64' } }

    # Windows PowerShell 5.1 cannot create paths over 260 characters, and the PSADT toolkit
    # nests files up to 96 characters below the package folder
    $deepest = if ($Spec.Format -like 'PSADT*') { 100 } else { 10 + ([string]$Spec.InstallerFile).Length }
    $fullDestination = [IO.Path]::GetFullPath($Destination)
    if ($fullDestination.Length + $deepest -gt 259) {
        throw "The package folder path is too long for Windows ($($fullDestination.Length) characters, plus up to $deepest inside it; the limit is 259). Set a shorter PackageRoot in settings.json."
    }

    if (Test-Path -LiteralPath $Destination) {
        if (-not $Force) { throw "Package folder already exists: $Destination (use -Force to rebuild it)" }
        Remove-Item -LiteralPath $Destination -Recurse -Force
    }
    $parent = Split-Path -Parent $Destination
    New-Item -ItemType Directory -Force -Path $parent | Out-Null

    try {
        if ($Spec.Format -like 'PSADT*') {
            if (-not (Install-RequiredModule -Name 'PSAppDeployToolkit')) { throw 'The PSAppDeployToolkit module is needed for PSADT packages and could not be loaded.' }
            New-ADTTemplate -Destination $parent -Name (Split-Path -Leaf $Destination) -Version 4 | Out-Null
            $scriptPath = Join-Path $Destination 'Invoke-AppDeployToolkit.ps1'
            if (-not (Test-Path -LiteralPath $scriptPath)) { throw "New-ADTTemplate did not create $scriptPath" }
            $template = [IO.File]::ReadAllText($scriptPath)
            $generated = Edit-AUPPsadtScript -Template $template -Spec $Spec -AppName $AppName -Publisher $Publisher -Version $Version -Architecture $Architecture
            # The template is UTF-8 with BOM; keep it that way for Windows PowerShell 5.1
            [IO.File]::WriteAllText($scriptPath, $generated, (New-Object Text.UTF8Encoding($true)))
        }
        else {
            New-Item -ItemType Directory -Force -Path $Destination | Out-Null
            $wrapper = New-AUPPlainWrapper -Spec $Spec -AppName $AppName -Version $Version
            [IO.File]::WriteAllText((Join-Path $Destination 'install.cmd'), $wrapper.Install, [Text.Encoding]::ASCII)
            [IO.File]::WriteAllText((Join-Path $Destination 'uninstall.cmd'), $wrapper.Uninstall, [Text.Encoding]::ASCII)
        }

        # Files\: the installer, or everything a self-extractor unpacks
        $files = Join-Path $Destination 'Files'
        New-Item -ItemType Directory -Force -Path $files | Out-Null
        if ($Analysis.PayloadMode -eq 'Extract') {
            $sevenZip = Find-AUP7Zip -PreferredPath $SevenZipPath
            if (-not $sevenZip) { throw '7-Zip is needed to unpack this self-extractor and was not found.' }
            Expand-AUPArchive -Path $InstallerPath -Destination $files -SevenZipPath $sevenZip
        }
        else {
            Copy-Item -LiteralPath $InstallerPath -Destination (Join-Path $files $Spec.InstallerFile)
        }
        if (-not (Test-Path -LiteralPath (Join-Path $files $Spec.InstallerFile) -PathType Leaf)) {
            throw "The installer $($Spec.InstallerFile) is not in $files"
        }
        # Transforms go next to the MSI, under the names the install commands use
        $transforms = @($Spec.Transforms)
        for ($i = 0; $i -lt $transforms.Count; $i++) {
            if (-not (Test-Path -LiteralPath $transforms[$i] -PathType Leaf)) { throw "Transform not found: $($transforms[$i])" }
            Copy-Item -LiteralPath $transforms[$i] -Destination (Join-Path $files @($Spec.TransformNames)[$i])
        }

        $detectionScript = New-AUPDetectionScript -Detection $Spec.Detection -AppName $AppName -Version $Version
        [IO.File]::WriteAllText((Join-Path $Destination 'Detect-Application.ps1'), $detectionScript, [Text.Encoding]::ASCII)

        $iconPath = Join-Path $Destination 'icon.png'
        $iconSource = if ($Analysis.PayloadMode -eq 'Extract') { Join-Path $files $Spec.InstallerFile } else { $InstallerPath }
        $hasIcon = Save-AUPIcon -Path $iconSource -Destination $iconPath -SevenZipPath $SevenZipPath
        if (-not $hasIcon -and $iconSource -ne $InstallerPath) { $hasIcon = Save-AUPIcon -Path $InstallerPath -Destination $iconPath -SevenZipPath $SevenZipPath }

        $commands = Get-AUPPackageCommands -Format $Spec.Format
        $manifest = [ordered]@{
            SchemaVersion    = $script:ManifestSchemaVersion
            Tool             = 'AppUpdatePipeline'
            Created          = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
            CreatedBy        = "$env:USERDOMAIN\$env:USERNAME"
            AppName          = $AppName
            Publisher        = $Publisher
            Version          = $Version
            Architecture     = $Architecture
            Format           = $Spec.Format
            InstallerType    = $Analysis.InstallerType
            InstalledType    = $Spec.Type
            PayloadMode      = [string]$Analysis.PayloadMode
            InstallerFile    = "Files\$($Spec.InstallerFile)"
            SourceFile       = [IO.Path]::GetFileName($InstallerPath)
            Sha256           = (Get-FileHash -LiteralPath $InstallerPath -Algorithm SHA256).Hash
            ProductCode      = $Spec.ProductCode
            Scope            = $Spec.Scope
            InstallCommand   = $commands.Install
            UninstallCommand = $commands.Uninstall
            RepairCommand    = $commands.Repair
            InstallArgs      = $Spec.InstallArgs
            UninstallMethod  = $Spec.UninstallMethod
            UninstallArgs    = $Spec.UninstallArgs
            CloseProcesses   = @($Spec.CloseProcesses)
            Transforms       = @($Spec.TransformNames | ForEach-Object { "Files\$_" })
            FormatNote       = [string]$Spec.FormatNote
            # A Plain MSI is published as a Windows Installer deployment type with these commands
            Msi              = Get-AUPMsiCommands -Spec $Spec -AppName $AppName -Version $Version
            Detection        = $Spec.Detection
            DetectionScript  = 'Detect-Application.ps1'
            Icon             = if ($hasIcon) { 'icon.png' } else { '' }
        }
        foreach ($key in $ManifestData.Keys) { $manifest[$key] = $ManifestData[$key] }
        $manifestPath = Join-Path $Destination 'stage-manifest.json'
        [IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
    }
    catch {
        # Never leave a half-built package that could be published
        if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Recurse -Force -ErrorAction SilentlyContinue }
        throw
    }

    [pscustomobject]@{
        Path         = $Destination
        Format       = $Spec.Format
        ManifestPath = $manifestPath
        Icon         = if ($hasIcon) { $iconPath } else { '' }
        Commands     = $commands
    }
}

function Test-AUPPsadtCommands {
    # Loads the toolkit bundled in a PSADT package in a separate Windows PowerShell process and
    # checks that every PSADT command the script calls exists there with the parameters used.
    # Nothing is installed and no deployment session is opened. Returns problems as strings.
    param([Parameter(Mandatory)][string]$Path)

    $checker = @'
param([string]$Package)
$ErrorActionPreference = 'Stop'
try { Import-Module (Join-Path $Package 'PSAppDeployToolkit\PSAppDeployToolkit.psd1') -Force -DisableNameChecking }
catch { "The bundled toolkit does not load: $($_.Exception.Message)"; exit 0 }
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $Package 'Invoke-AppDeployToolkit.ps1'), [ref]$tokens, [ref]$errors)
$defined = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
foreach ($command in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
    $name = $command.GetCommandName()
    if (-not $name -or $name -notmatch '-ADT' -or $defined -contains $name) { continue }
    $info = Get-Command -Name $name -ErrorAction SilentlyContinue
    if (-not $info) { "Invoke-AppDeployToolkit.ps1 calls $name, which the bundled toolkit does not have"; continue }
    foreach ($element in $command.CommandElements) {
        if ($element -isnot [Management.Automation.Language.CommandParameterAst]) { continue }
        $parameter = $element.ParameterName
        $known = $info.Parameters.ContainsKey($parameter) -or @($info.Parameters.Values | Where-Object { $_.Aliases -contains $parameter }).Count
        if (-not $known) { "$name has no parameter -$parameter in the bundled toolkit" }
    }
}
'@
    $scriptFile = Join-Path ([IO.Path]::GetTempPath()) ("AUP_psadtcheck_" + [guid]::NewGuid().ToString('N') + '.ps1')
    try {
        [IO.File]::WriteAllText($scriptFile, $checker, [Text.Encoding]::ASCII)
        $output = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $scriptFile -Package $Path 2>&1
        if ($LASTEXITCODE -ne 0) { return @("The toolkit check could not run (exit code $LASTEXITCODE): $($output | Select-Object -Last 1)") }
        return @($output | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() })
    }
    finally {
        Remove-Item -LiteralPath $scriptFile -Force -ErrorAction SilentlyContinue
    }
}

function Test-AUPPackage {
    # Dry check of a staged package. Returns the problems found as strings; an empty result
    # means the package passed. Nothing is installed. For PSADT packages the generated script
    # is also checked against the bundled toolkit (see Test-AUPPsadtCommands), unless
    # -SkipToolkitCheck is given.
    param([Parameter(Mandatory)][string]$Path, [switch]$SkipToolkitCheck)

    $problems = New-Object System.Collections.Generic.List[string]
    $manifestPath = Join-Path $Path 'stage-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { return @('stage-manifest.json is missing') }
    try { $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json }
    catch { return @("stage-manifest.json is not valid JSON: $($_.Exception.Message)") }

    $installer = Join-Path $Path $manifest.InstallerFile
    if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) { $problems.Add("Installer missing: $($manifest.InstallerFile)") }
    elseif ($manifest.PayloadMode -ne 'Extract' -and $manifest.Sha256 -and (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ne $manifest.Sha256) {
        $problems.Add('Installer SHA256 differs from the manifest')
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Path 'Detect-Application.ps1'))) { $problems.Add('Detect-Application.ps1 is missing') }
    foreach ($transform in @($manifest.Transforms | Where-Object { $_ })) {
        if (-not (Test-Path -LiteralPath (Join-Path $Path $transform) -PathType Leaf)) { $problems.Add("Transform missing: $transform") }
    }

    if ($manifest.Format -like 'PSADT*') {
        foreach ($required in 'Invoke-AppDeployToolkit.ps1', 'Invoke-AppDeployToolkit.exe', 'PSAppDeployToolkit\PSAppDeployToolkit.psd1') {
            if (-not (Test-Path -LiteralPath (Join-Path $Path $required))) { $problems.Add("$required is missing") }
        }
        $script = Join-Path $Path 'Invoke-AppDeployToolkit.ps1'
        if (Test-Path -LiteralPath $script) {
            $text = [IO.File]::ReadAllText($script)
            if ($manifest.Format -eq 'PSADTNoConfig') {
                # PSADT installs the MSI itself: AppName stays blank and Files\ holds exactly one MSI
                if ($text -notmatch "(?m)^\s*AppName = ''") { $problems.Add('AppName is set in Invoke-AppDeployToolkit.ps1, which turns PSADT no-config off') }
                $msis = @(Get-ChildItem -LiteralPath (Join-Path $Path 'Files') -Filter '*.msi' -File -ErrorAction SilentlyContinue)
                if ($msis.Count -ne 1) { $problems.Add("PSADT no-config needs exactly one MSI in Files\ (found $($msis.Count))") }
            }
            else {
                if ($text -match "(?m)^\s*AppName = ''") { $problems.Add('AppName is not set in Invoke-AppDeployToolkit.ps1') }
                if ($text -notmatch 'Start-ADT(Msi)?Process') { $problems.Add('Invoke-AppDeployToolkit.ps1 has no install command') }
                if ($text -notmatch '(Uninstall-ADTApplication|Start-ADTMsiProcess -Action Uninstall|Start-ADTProcess)') { $problems.Add('Invoke-AppDeployToolkit.ps1 has no uninstall command') }
            }
            if (-not $SkipToolkitCheck -and (Test-Path -LiteralPath (Join-Path $Path 'PSAppDeployToolkit\PSAppDeployToolkit.psd1'))) {
                foreach ($problem in Test-AUPPsadtCommands -Path $Path) { $problems.Add($problem) }
            }
        }
    }
    else {
        foreach ($required in 'install.cmd', 'uninstall.cmd') {
            if (-not (Test-Path -LiteralPath (Join-Path $Path $required))) { $problems.Add("$required is missing") }
        }
    }

    # Every generated script must parse
    foreach ($file in Get-ChildItem -LiteralPath $Path -Filter *.ps1 -File) {
        $tokens = $null; $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        if ($errors) { $problems.Add("$($file.Name) does not parse: $($errors[0].Message)") }
    }
    return @($problems)
}

#endregion
