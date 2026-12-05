# Helpers shared by the Pester tests. Dot-source this file.

function New-TestMsi {
    # Creates a minimal MSI database with a Property table and a summary Template. It is not
    # installable, but it is enough for type detection, property reading and packaging tests.
    param(
        [Parameter(Mandatory)][string]$Path,
        [hashtable]$Properties = @{},
        [string]$Template = 'x64;1033'
    )

    $values = @{
        ProductCode    = '{11111111-2222-3333-4444-555555555555}'
        ProductVersion = '1.2.3'
        ProductName    = 'Test App'
        Manufacturer   = 'Test Publisher'
        UpgradeCode    = '{66666666-7777-8888-9999-000000000000}'
        ALLUSERS       = '1'
    }
    foreach ($key in $Properties.Keys) { $values[$key] = $Properties[$key] }

    $invoke = { param($object, $name, $kind, $arguments) $object.GetType().InvokeMember($name, $kind, $null, $object, $arguments) }
    $installer = New-Object -ComObject WindowsInstaller.Installer
    try {
        # Mode 3: create a new database
        $database = & $invoke $installer 'OpenDatabase' 'InvokeMethod' @($Path, 3)
        $create = 'CREATE TABLE `Property` (`Property` CHAR(72) NOT NULL, `Value` LONGCHAR NOT NULL LOCALIZABLE PRIMARY KEY `Property`)'
        $view = & $invoke $database 'OpenView' 'InvokeMethod' @($create)
        [void](& $invoke $view 'Execute' 'InvokeMethod' $null)
        [void](& $invoke $view 'Close' 'InvokeMethod' $null)
        foreach ($key in $values.Keys) {
            if ($null -eq $values[$key] -or $values[$key] -eq '') { continue }
            $insert = "INSERT INTO ``Property`` (``Property``, ``Value``) VALUES ('$key', '$($values[$key])')"
            $view = & $invoke $database 'OpenView' 'InvokeMethod' @($insert)
            [void](& $invoke $view 'Execute' 'InvokeMethod' $null)
            [void](& $invoke $view 'Close' 'InvokeMethod' $null)
        }
        $summary = & $invoke $database 'SummaryInformation' 'GetProperty' @(4)
        [void]$summary.GetType().InvokeMember('Property', 'SetProperty', $null, $summary, @(7, $Template))
        [void](& $invoke $summary 'Persist' 'InvokeMethod' $null)
        [void](& $invoke $database 'Commit' 'InvokeMethod' $null)
    }
    finally {
        foreach ($object in @($summary, $view, $database, $installer)) {
            if ($null -ne $object -and [Runtime.InteropServices.Marshal]::IsComObject($object)) {
                [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($object)
            }
        }
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    }
    return $Path
}

function New-TestInstallerFile {
    # A fake EXE whose first bytes carry an installer marker, e.g. 'NullsoftInst' or 'Inno Setup'
    param([Parameter(Mandatory)][string]$Path, [string]$Marker = '', [byte[]]$Bytes)

    $content = New-Object System.Collections.Generic.List[byte]
    $content.AddRange([byte[]](0x4D, 0x5A))   # MZ
    $content.AddRange((New-Object byte[] 254))
    if ($Marker) { $content.AddRange([Text.Encoding]::ASCII.GetBytes($Marker)) }
    if ($Bytes) { $content.AddRange($Bytes) }
    $content.AddRange((New-Object byte[] 256))
    [IO.File]::WriteAllBytes($Path, $content.ToArray())
    return $Path
}
