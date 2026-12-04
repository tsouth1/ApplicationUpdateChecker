<#
    AUP.Drivers - the drivers hub for AppUpdatePipeline: Dell, HP and Lenovo driver packs.

    Tracks the hardware models in use (drivers.json in the data folder) and finds each model's
    current driver pack in the vendor catalogs, without downloading the pack:
      Dell    https://downloads.dell.com/catalog/DriverPackCatalog.cab   (signed, MD5 per pack)
      HP      https://hpia.hpcloud.hp.com/downloads/driverpackcatalog/HPClientDriverPackCatalog.cab
                                                                       (signed, SHA256 per SoftPaq)
      Lenovo  https://download.lenovo.com/cdrt/td/catalogv2.xml          (SHA256 per pack)
    A model has an update when the newest pack is not the one last packaged. Packs are
    downloaded with the vendor hash checked and a valid Authenticode signature from the vendor
    required, extracted with the vendor's own switches, and published to ConfigMgr as a driver
    package (drivers imported into the driver catalog) or as a standard package.
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')
# AUP.Shared before AUP.Catalog, so both use the same lock state
Import-Module (Join-Path $PSScriptRoot '..\AUP.Shared\AUP.Shared.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.Catalog\AUP.Catalog.psd1')
Import-Module (Join-Path $PSScriptRoot '..\AUP.ConfigMgr\AUP.ConfigMgr.psd1')

$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$script:CatalogUrls = @{
    Dell   = 'https://downloads.dell.com/catalog/DriverPackCatalog.cab'
    HP     = 'https://hpia.hpcloud.hp.com/downloads/driverpackcatalog/HPClientDriverPackCatalog.cab'
    Lenovo = 'https://download.lenovo.com/cdrt/td/catalogv2.xml'
}
# The signer a pack (and the Dell/HP catalog) must be signed by
$script:VendorSigners = @{ Dell = 'Dell'; HP = 'HP Inc'; Lenovo = 'Lenovo' }

#region Vendor catalogs

function ConvertTo-AUPMake {
    # Dell, HP or Lenovo from a manufacturer string ('Dell Inc.', 'HP', 'Hewlett-Packard', 'LENOVO'), else ''
    param([string]$Manufacturer)
    switch -Regex ($Manufacturer) {
        '(?i)^dell'                 { return 'Dell' }
        '(?i)^(hp|hewlett)'         { return 'HP' }
        '(?i)^lenovo'               { return 'Lenovo' }
        default                     { return '' }
    }
}

function Get-AUPVendorCatalog {
    # The vendor's driver pack catalog as XML, downloaded at most every -CacheHours into
    # -CacheFolder. Dell and HP catalogs must carry a valid signature from the vendor.
    param([Parameter(Mandatory)][ValidateSet('Dell', 'HP', 'Lenovo')][string]$Make,
          [Parameter(Mandatory)][string]$CacheFolder, [double]$CacheHours = 24)

    $folder = Join-Path $CacheFolder 'drivers'
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $url = $script:CatalogUrls[$Make]
    $download = Join-Path $folder ([IO.Path]::GetFileName($url))
    $xmlPath = Join-Path $folder "$Make-catalog.xml"

    $fresh = (Test-Path -LiteralPath $xmlPath) -and ((Get-Date) - (Get-Item -LiteralPath $xmlPath).LastWriteTime).TotalHours -lt $CacheHours
    if (-not $fresh) {
        Invoke-WebRequest -Uri $url -OutFile $download -UseBasicParsing -TimeoutSec 300
        if ($download -like '*.cab') {
            $signature = Get-AuthenticodeSignature -LiteralPath $download
            if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch $script:VendorSigners[$Make]) {
                throw "The $Make catalog is not validly signed by $($script:VendorSigners[$Make]) ($($signature.Status))."
            }
            $expanded = Join-Path $folder "$Make-expand"
            Remove-Item -LiteralPath $expanded -Recurse -Force -ErrorAction SilentlyContinue
            New-Item -ItemType Directory -Path $expanded | Out-Null
            $output = & "$env:SystemRoot\System32\expand.exe" $download '-F:*' $expanded 2>&1
            $inner = Get-ChildItem -LiteralPath $expanded -File | Select-Object -First 1
            if (-not $inner) { throw "Could not expand the $Make catalog: $($output -join ' ')" }
            Move-Item -LiteralPath $inner.FullName -Destination $xmlPath -Force
            Remove-Item -LiteralPath $expanded -Recurse -Force -ErrorAction SilentlyContinue
        }
        else {
            Move-Item -LiteralPath $download -Destination $xmlPath -Force
        }
    }
    $xml = New-Object Xml.XmlDocument
    $xml.Load($xmlPath)
    return $xml
}

function ConvertTo-AUPOsKeys {
    # The vendor spellings of an OS: Windows11 / 24H2 -> Dell 'Windows11', HP 'Windows 11 64-bit, 24H2', Lenovo 'win11' + '24H2'
    param([string]$Os = 'Windows11', [string]$Release = '')
    $number = if ($Os -match '10') { '10' } else { '11' }
    [pscustomobject]@{ Number = $number; Dell = "Windows$number"; HpPrefix = "Windows $number 64-bit"; Lenovo = "win$number"; Release = $Release.ToUpperInvariant() }
}

function Find-AUPDellPack {
    # The newest Dell pack for a model (by systemID, else by model name) and OS
    param([Parameter(Mandatory)][xml]$Catalog, [Parameter(Mandatory)]$Model)

    $os = ConvertTo-AUPOsKeys $Model.Os $Model.OsRelease
    $ids = @($Model.SystemIds | Where-Object { $_ })
    $packs = foreach ($pack in $Catalog.DriverPackManifest.DriverPackage) {
        $osMatch = @($pack.SupportedOperatingSystems.OperatingSystem | Where-Object { $_.osCode -eq $os.Dell -and $_.osArch -eq $Model.Arch }).Count
        if (-not $osMatch) { continue }
        $models = @($pack.SupportedSystems.Brand.Model)
        $hit = if ($ids) { @($models | Where-Object { $ids -contains $_.systemID }).Count } else { @($models | Where-Object { $_.name -eq $Model.Model }).Count }
        if ($hit) { $pack }
    }
    $pack = $packs | Sort-Object { [datetime]$_.dateTime } -Descending | Select-Object -First 1
    if (-not $pack) { return $null }
    $base = $Catalog.DriverPackManifest.baseLocation
    [pscustomobject][ordered]@{
        ReleaseId = [string]$pack.releaseID
        Version   = [string]$pack.dellVersion
        Released  = ([datetime]$pack.dateTime).ToString('yyyy-MM-dd')
        # <Name> clashes with the XML node's own Name property, so it is read explicitly
        Name      = ([string]$pack.SelectSingleNode('*[local-name()="Name"]/*[local-name()="Display"]').InnerText).Trim()
        Url       = "https://$base/$($pack.path)"
        Size      = [long]$pack.size
        HashType  = 'MD5'
        Hash      = [string]$pack.hashMD5
        SystemIds = @($pack.SupportedSystems.Brand.Model | ForEach-Object { $_.systemID } | Select-Object -Unique)
        OsRelease = ''
    }
}

function Find-AUPHpPack {
    # The HP SoftPaq driver pack for a model (by SystemId, else by name) and OS release. When
    # the exact release has no pack, the newest release of that Windows version is used.
    param([Parameter(Mandatory)][xml]$Catalog, [Parameter(Mandatory)]$Model)

    $os = ConvertTo-AUPOsKeys $Model.Os $Model.OsRelease
    $root = $Catalog.NewDataSet.HPClientDriverPackCatalog
    $ids = @($Model.SystemIds | Where-Object { $_ })
    $rows = @($root.ProductOSDriverPackList.ProductOSDriverPack | Where-Object {
        $_.OSName -like "$($os.HpPrefix)*" -and $(if ($ids) { $ids -contains $_.SystemId } else { $_.SystemName -like "*$($Model.Model)*" })
    })
    if (-not $rows) { return $null }
    $exact = @($rows | Where-Object { $_.OSName -like "*, $($os.Release)" })
    $row = if ($os.Release -and $exact) { $exact[0] } else { $rows | Sort-Object { ($_.OSName -split ',\s*')[-1] } -Descending | Select-Object -First 1 }
    $softpaq = $root.SoftPaqList.SoftPaq | Where-Object { $_.Id -eq $row.SoftPaqId } | Select-Object -First 1
    if (-not $softpaq) { return $null }
    [pscustomobject][ordered]@{
        ReleaseId = [string]$softpaq.Id
        Version   = [string]$softpaq.Version
        Released  = ([datetime]::Parse($softpaq.DateReleased, [Globalization.CultureInfo]::InvariantCulture)).ToString('yyyy-MM-dd')
        Name      = [string]$softpaq.Name
        Url       = [string]$softpaq.Url
        Size      = [long]$softpaq.Size
        HashType  = 'SHA256'
        Hash      = [string]$softpaq.SHA256
        SystemIds = @($rows | ForEach-Object { $_.SystemId } | Select-Object -Unique)
        OsRelease = ($row.OSName -split ',\s*')[-1]
    }
}

function Find-AUPLenovoPack {
    # The Lenovo SCCM driver pack for a model (by machine type, else by name) and OS release.
    # When the exact release has no pack, the newest release of that Windows version is used.
    param([Parameter(Mandatory)][xml]$Catalog, [Parameter(Mandatory)]$Model)

    $os = ConvertTo-AUPOsKeys $Model.Os $Model.OsRelease
    $types = @($Model.SystemIds | Where-Object { $_ } | ForEach-Object { $_.Substring(0, [Math]::Min(4, $_.Length)).ToUpperInvariant() })
    $entry = $Catalog.ModelList.Model | Where-Object {
        if ($types) { @($_.Types.Type | Where-Object { $types -contains $_ }).Count } else { $_.name -like "$($Model.Model)*" }
    } | Select-Object -First 1
    if (-not $entry) { return $null }
    $packs = @($entry.SCCM | Where-Object { $_.os -eq $os.Lenovo })
    if (-not $packs) { return $null }
    $exact = @($packs | Where-Object { $_.version -eq $os.Release })
    $pack = if ($os.Release -and $exact) { $exact[0] } else { $packs | Sort-Object version -Descending | Select-Object -First 1 }
    $url = [string]$pack.'#text'
    [pscustomobject][ordered]@{
        ReleaseId = [IO.Path]::GetFileNameWithoutExtension($url)
        Version   = [string]$pack.date
        Released  = [string]$pack.date
        Name      = "$($entry.name) $($pack.os) $($pack.version) driver pack"
        Url       = $url
        Size      = $null
        HashType  = 'SHA256'
        Hash      = [string]$pack.crc
        SystemIds = @($entry.Types.Type)
        OsRelease = [string]$pack.version
    }
}

function Find-AUPDriverPack {
    # The current driver pack for one model, from its vendor's catalog
    param([Parameter(Mandatory)]$Model, [Parameter(Mandatory)][xml]$Catalog)
    switch ($Model.Make) {
        'Dell'   { return Find-AUPDellPack -Catalog $Catalog -Model $Model }
        'HP'     { return Find-AUPHpPack -Catalog $Catalog -Model $Model }
        'Lenovo' { return Find-AUPLenovoPack -Catalog $Catalog -Model $Model }
        default  { throw "Unsupported make '$($Model.Make)'; use Dell, HP or Lenovo." }
    }
}

#endregion

#region Download and extract

function Test-AUPFileHash {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$HashType, [string]$Expected)
    if (-not $Expected) { return $false }
    return ((Get-FileHash -LiteralPath $Path -Algorithm $HashType).Hash -eq $Expected.ToUpperInvariant())
}

function Save-AUPDriverPack {
    # Downloads a pack into -Folder, checks the vendor hash and requires a valid Authenticode
    # signature from the vendor. Returns the file path. A matching file already there is reused.
    param([Parameter(Mandatory)]$Pack, [Parameter(Mandatory)][ValidateSet('Dell', 'HP', 'Lenovo')][string]$Make, [Parameter(Mandatory)][string]$Folder)

    New-Item -ItemType Directory -Force -Path $Folder | Out-Null
    $file = Join-Path $Folder ([IO.Path]::GetFileName(([uri]$Pack.Url).AbsolutePath))
    if (-not ((Test-Path -LiteralPath $file) -and (Test-AUPFileHash -Path $file -HashType $Pack.HashType -Expected $Pack.Hash))) {
        $partial = "$file.partial"
        Invoke-WebRequest -Uri $Pack.Url -OutFile $partial -UseBasicParsing -TimeoutSec 7200
        if (-not (Test-AUPFileHash -Path $partial -HashType $Pack.HashType -Expected $Pack.Hash)) {
            Remove-Item -LiteralPath $partial -Force
            throw "$($Pack.HashType) of $($Pack.Url) does not match the $Make catalog."
        }
        Move-Item -LiteralPath $partial -Destination $file -Force
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $file
    if ($file -match '\.exe$' -and ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch $script:VendorSigners[$Make])) {
        throw "$([IO.Path]::GetFileName($file)) is not validly signed by $($script:VendorSigners[$Make]) ($($signature.Status), $($signature.SignerCertificate.Subject))."
    }
    return $file
}

function Get-AUPExtractCommand {
    # The vendor's documented extract-only command for a pack: Dell '/s /e=<dir>', HP
    # '/s /e /f <dir>', Lenovo '/VERYSILENT /EXTRACT=YES /DIR=<dir>'; CAB files use expand.exe
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Make, [Parameter(Mandatory)][string]$Destination)

    if ($Path -match '\.cab$') { return [pscustomobject]@{ FilePath = "$env:SystemRoot\System32\expand.exe"; Arguments = "`"$Path`" -F:* `"$Destination`"" } }
    $arguments = switch ($Make) {
        'Dell'   { "/s /e=`"$Destination`"" }
        'HP'     { "/s /e /f `"$Destination`"" }
        'Lenovo' { "/VERYSILENT /SUPPRESSMSGBOXES /EXTRACT=`"YES`" /DIR=`"$Destination`"" }
    }
    return [pscustomobject]@{ FilePath = $Path; Arguments = $arguments }
}

function Expand-AUPDriverPack {
    # Extracts a pack (nothing is installed) and returns the folder and its INF count
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Make, [Parameter(Mandatory)][string]$Destination,
          [int]$TimeoutMinutes = 60)

    # Vendor extractors can drop to a non-elevated token while writing (Dell does, against
    # junction attacks), which cannot write to a share or most folders. So they extract into a
    # folder in the user's own temp folder, and the result is copied to -Destination.
    $work = Join-Path ([IO.Path]::GetTempPath()) ('AUP_drv_' + [guid]::NewGuid().ToString('N').Substring(0, 10))
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    try {
        $command = Get-AUPExtractCommand -Path $Path -Make $Make -Destination $work
        $process = Start-Process -FilePath $command.FilePath -ArgumentList $command.Arguments -PassThru -WindowStyle Hidden
        $null = $process.Handle
        if (-not $process.WaitForExit($TimeoutMinutes * 60000)) { try { $process.Kill() } catch { }; throw "Extracting $Path took longer than $TimeoutMinutes minutes." }
        $infs = @(Get-ChildItem -LiteralPath $work -Recurse -Filter *.inf -File -ErrorAction SilentlyContinue)
        if (-not $infs) { throw "Extracting $Path (exit $($process.ExitCode)) produced no INF files." }

        if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $Destination | Out-Null
        # robocopy copies large trees reliably; exit codes below 8 mean success
        $output = & "$env:SystemRoot\System32\robocopy.exe" $work $Destination /E /R:2 /W:5 /NP /NFL /NDL /NJH /NJS 2>&1
        if ($LASTEXITCODE -ge 8) { throw "Copying the drivers to $Destination failed (robocopy $LASTEXITCODE): $($output | Select-Object -Last 3)" }
        [pscustomobject]@{ Folder = $Destination; InfCount = $infs.Count; ExitCode = $process.ExitCode }
    }
    finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

#endregion

#region Model store (drivers.json)

function New-AUPDriverModel {
    # A tracked model: Make, Model, SystemIds (Dell systemID, HP board id, Lenovo machine
    # type), Os, OsRelease, Arch, plus Latest (the pack found), Download and Package state
    param([Parameter(Mandatory)][ValidateSet('Dell', 'HP', 'Lenovo')][string]$Make, [Parameter(Mandatory)][string]$Model,
          [string[]]$SystemIds = @(), [string]$Os = 'Windows11', [string]$OsRelease = '', [string]$Arch = 'x64',
          [int]$Devices = 0, [string]$Source = 'Manual')

    $slug = (("$Make $Model $Os") -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLowerInvariant()
    [pscustomobject][ordered]@{
        Id        = $slug
        Make      = $Make
        Model     = $Model
        SystemIds = @($SystemIds | Where-Object { $_ })
        Os        = $Os
        OsRelease = $OsRelease
        Arch      = $Arch
        Enabled   = $true
        Devices   = $Devices
        Source    = $Source
        Status    = ''
        Error     = ''
        Latest    = $null
        Download  = $null
        Package   = $null
    }
}

function Get-AUPDriverStore {
    # Loads drivers.json from the data folder (an empty store when it does not exist)
    param([string]$DataPath)
    $dataPath = Get-AUPDataPath $DataPath
    $path = Join-Path $dataPath 'drivers.json'
    $models = New-Object System.Collections.Generic.List[object]
    $text = ''
    if (Test-Path -LiteralPath $path) {
        $text = [IO.File]::ReadAllText($path)
        foreach ($item in @(($text | ConvertFrom-Json).Models)) {
            if (-not $item) { continue }
            $model = New-AUPDriverModel -Make $item.Make -Model $item.Model -SystemIds @($item.SystemIds) -Os $item.Os -OsRelease $item.OsRelease -Arch $item.Arch -Devices ([int]$item.Devices) -Source $item.Source
            foreach ($name in 'Id', 'Enabled', 'Status', 'Error', 'Latest', 'Download', 'Package') { if ($item.PSObject.Properties[$name]) { $model.$name = $item.$name } }
            $models.Add($model)
        }
    }
    [pscustomobject]@{ DataPath = $dataPath; Path = $path; Models = $models; LoadedHash = (Get-AUPTextHash $text) }
}

function Save-AUPDriverStore {
    # Saves drivers.json; refuses under another user's lock or when it changed since loading
    param([Parameter(Mandatory)]$Store)
    Assert-AUPCanWrite -DataPath $Store.DataPath
    $onDisk = if (Test-Path -LiteralPath $Store.Path) { Get-AUPTextHash ([IO.File]::ReadAllText($Store.Path)) } else { '' }
    if ($onDisk -ne $Store.LoadedHash) { throw "drivers.json was changed by someone else since it was loaded; nothing was saved. Reload and repeat the change." }
    $json = [ordered]@{ SchemaVersion = 1; Saved = (Format-AUPTime ([datetime]::UtcNow)); Models = [object[]]$Store.Models.ToArray() } | ConvertTo-Json -Depth 8
    Write-AUPJsonFile -Path $Store.Path -Json $json -Backup
    $Store.LoadedHash = Get-AUPTextHash $json
}

function Add-AUPDriverModel {
    # Adds a model unless the same make, model and OS is tracked already. Returns it and whether it was added.
    param([Parameter(Mandatory)]$Store, [Parameter(Mandatory)]$Model)
    $existing = $Store.Models | Where-Object { $_.Id -eq $Model.Id } | Select-Object -First 1
    if ($existing) {
        if ($Model.Devices -gt 0) { $existing.Devices = $Model.Devices }
        foreach ($id in @($Model.SystemIds)) { if ($id -and @($existing.SystemIds) -notcontains $id) { $existing.SystemIds = @($existing.SystemIds) + $id } }
        return [pscustomobject]@{ Model = $existing; Added = $false }
    }
    $Store.Models.Add($Model)
    Write-AUPAudit -DataPath $Store.DataPath -Action 'DriverModelAdded' -AppId $Model.Id -Detail "$($Model.Make) $($Model.Model) $($Model.Os) $($Model.OsRelease) [$(@($Model.SystemIds) -join ',')] from $($Model.Source)"
    return [pscustomobject]@{ Model = $Model; Added = $true }
}

function ConvertFrom-AUPInventoryRow {
    # A tracked model from one ConfigMgr hardware inventory row (Manufacturer, Model, Version,
    # BaseBoard). Lenovo reports the machine type in Model and the name in Version; HP's board
    # id is the BaseBoard product. Returns $null for makes the hub does not cover.
    param([Parameter(Mandatory)]$Row, [string]$Os = 'Windows11', [string]$OsRelease = '', [int]$Devices = 0)
    $make = ConvertTo-AUPMake $Row.Manufacturer
    switch ($make) {
        'Dell'   { return New-AUPDriverModel -Make Dell -Model ([string]$Row.Model).Trim() -Os $Os -OsRelease $OsRelease -Devices $Devices -Source 'ConfigMgr' }
        'HP'     {
            $name = ([string]$Row.Model -replace '^(?i)HP\s+', '').Trim()
            return New-AUPDriverModel -Make HP -Model $name -SystemIds @([string]$Row.BaseBoard) -Os $Os -OsRelease $OsRelease -Devices $Devices -Source 'ConfigMgr'
        }
        'Lenovo' {
            $type = ([string]$Row.Model).Trim()
            $name = if ($Row.Version) { ([string]$Row.Version).Trim() } else { $type }
            return New-AUPDriverModel -Make Lenovo -Model $name -SystemIds @($type.Substring(0, [Math]::Min(4, $type.Length))) -Os $Os -OsRelease $OsRelease -Devices $Devices -Source 'ConfigMgr'
        }
        default  { return $null }
    }
}

function Get-AUPCMFleetModels {
    # Dell, HP and Lenovo models in ConfigMgr hardware inventory, with their device counts
    param([Parameter(Mandatory)][string]$SiteCode, [Parameter(Mandatory)][string]$SiteServer, [string]$Os = 'Windows11', [string]$OsRelease = '')

    $namespace = "root\SMS\site_$SiteCode"
    $systems = @(Get-CimInstance -ComputerName $SiteServer -Namespace $namespace -Query 'SELECT ResourceID, Manufacturer, Model FROM SMS_G_System_COMPUTER_SYSTEM')
    $boards = @{}; foreach ($row in @(Get-CimInstance -ComputerName $SiteServer -Namespace $namespace -Query 'SELECT ResourceID, Product FROM SMS_G_System_BASEBOARD' -ErrorAction SilentlyContinue)) { $boards[[int]$row.ResourceID] = $row.Product }
    $versions = @{}; foreach ($row in @(Get-CimInstance -ComputerName $SiteServer -Namespace $namespace -Query 'SELECT ResourceID, Version FROM SMS_G_System_COMPUTER_SYSTEM_PRODUCT' -ErrorAction SilentlyContinue)) { $versions[[int]$row.ResourceID] = $row.Version }

    $rows = foreach ($system in $systems) {
        [pscustomobject]@{ Manufacturer = $system.Manufacturer; Model = $system.Model; BaseBoard = $boards[[int]$system.ResourceID]; Version = $versions[[int]$system.ResourceID] }
    }
    foreach ($group in @($rows | Group-Object Manufacturer, Model, BaseBoard, Version)) {
        $model = ConvertFrom-AUPInventoryRow -Row $group.Group[0] -Os $Os -OsRelease $OsRelease -Devices $group.Count
        if ($model) { $model }
    }
}

#endregion

#region Stages

function Invoke-AUPDriverCheck {
    # Finds each enabled model's current pack (or those in -ModelId) and records it. Status:
    # NoPack, UpdateAvailable (newest pack not packaged yet) or UpToDate.
    param([Parameter(Mandatory)]$Store, [string[]]$ModelId, [double]$CacheHours = 24)

    $models = @($Store.Models | Where-Object { $_.Enabled -and (-not $ModelId -or $ModelId -contains $_.Id) })
    if (-not $models) { Write-AUPLog 'No driver models to check. Add models first (Import stage).'; return }
    $cache = Join-Path $Store.DataPath 'Cache'
    $catalogs = @{}
    foreach ($make in @($models | ForEach-Object { $_.Make } | Select-Object -Unique)) {
        try { $catalogs[$make] = Get-AUPVendorCatalog -Make $make -CacheFolder $cache -CacheHours $CacheHours }
        catch { Write-AUPLog "$make catalog not available: $($_.Exception.Message)" 'WARN' }
    }
    $rows = foreach ($model in $models) {
        if (-not $catalogs.ContainsKey($model.Make)) { $model.Status = 'Failed'; $model.Error = "$($model.Make) catalog not available" }
        else {
            try {
                $pack = Find-AUPDriverPack -Model $model -Catalog $catalogs[$model.Make]
                if (-not $pack) {
                    $model.Status = 'NoPack'; $model.Error = "No $($model.Os) $($model.Arch) pack in the $($model.Make) catalog for this model."
                }
                else {
                    $previous = if ($model.Latest) { $model.Latest.ReleaseId } else { '' }
                    $pack | Add-Member -NotePropertyName CheckedAt -NotePropertyValue (Format-AUPTime ([datetime]::UtcNow)) -Force
                    $model.Latest = $pack
                    $model.Error = ''
                    $packaged = if ($model.Package) { $model.Package.ReleaseId } else { '' }
                    $model.Status = if ($packaged -eq $pack.ReleaseId) { 'UpToDate' } else { 'UpdateAvailable' }
                    if ($previous -ne $pack.ReleaseId) {
                        Write-AUPAudit -DataPath $Store.DataPath -Action 'DriverNewPack' -AppId $model.Id -Detail "$($pack.ReleaseId) $($pack.Version) ($($pack.Released))$(if ($previous) { ", was $previous" })"
                    }
                }
            }
            catch { $model.Status = 'Failed'; $model.Error = $_.Exception.Message }
        }
        $level = if ($model.Status -in 'Failed', 'NoPack') { 'WARN' } else { 'INFO' }
        Write-AUPLog ("  {0} {1}: {2}{3}" -f $model.Make, $model.Model, $model.Status, $(if ($model.Latest -and $model.Status -ne 'NoPack') { " - $($model.Latest.ReleaseId) $($model.Latest.Version) ($($model.Latest.Released))" } elseif ($model.Error) { " - $($model.Error)" })) $level
        $model
    }
    Save-AUPDriverStore $Store
    return @($rows)
}

function Invoke-AUPDriverDownload {
    # Downloads the current pack of models with an update (or those in -ModelId), verified by
    # vendor hash and signature, into <DownloadRoot>\Drivers\<Make>\<Model>\<ReleaseId>
    param([Parameter(Mandatory)]$Store, [string[]]$ModelId, [Parameter(Mandatory)][string]$DownloadRoot, [switch]$Force)

    $models = @($Store.Models | Where-Object {
        $_.Enabled -and $_.Latest -and $(if ($ModelId) { $ModelId -contains $_.Id } else { $_.Status -eq 'UpdateAvailable' }) -and
        ($Force -or -not $_.Download -or $_.Download.ReleaseId -ne $_.Latest.ReleaseId -or -not (Test-Path -LiteralPath $_.Download.File))
    })
    if (-not $models) { Write-AUPLog 'No driver packs to download.'; return }
    foreach ($model in $models) {
        $folder = Join-Path $DownloadRoot (Join-Path 'Drivers' (Join-Path $model.Make (Join-Path ($model.Model -replace '[\\/:*?"<>|]', '_') $model.Latest.ReleaseId)))
        Write-AUPLog "  $($model.Make) $($model.Model): downloading $($model.Latest.ReleaseId) ($([Math]::Round([double]$model.Latest.Size / 1MB)) MB)"
        try {
            $file = Save-AUPDriverPack -Pack $model.Latest -Make $model.Make -Folder $folder
            $model.Download = [pscustomobject][ordered]@{ ReleaseId = $model.Latest.ReleaseId; File = $file; At = (Format-AUPTime ([datetime]::UtcNow)) }
            $model.Error = ''
            Write-AUPLog "    saved $file ($($model.Latest.HashType) and signature checked)"
            Write-AUPAudit -DataPath $Store.DataPath -Action 'DriverDownload' -AppId $model.Id -Detail "$($model.Latest.ReleaseId) to $file"
        }
        catch {
            $model.Error = $_.Exception.Message
            Write-AUPLog "    failed: $($_.Exception.Message)" 'WARN'
        }
        Save-AUPDriverStore $Store
    }
}

function Get-AUPDriverPackageName {
    param([Parameter(Mandatory)]$Model, [string]$Template = 'Drivers - {Make} {Model} - {Os} {OsRelease}')
    $release = if ($Model.Latest -and $Model.Latest.OsRelease) { $Model.Latest.OsRelease } else { $Model.OsRelease }
    $name = $Template.Replace('{Make}', $Model.Make).Replace('{Model}', $Model.Model).Replace('{Os}', ($Model.Os -replace '(\D)(\d)', '$1 $2')).Replace('{OsRelease}', $release).Replace('{ReleaseId}', $Model.Latest.ReleaseId)
    return (($name -replace '\s+', ' ') -replace '\s+-\s*$', '').Trim()
}

function Publish-AUPDriverPackage {
    # Extracts a downloaded pack to DriverSourceShare and publishes it to ConfigMgr:
    #   DriverPackage  imports its drivers (category "<Make> <Model> <Os>") into a new driver package
    #   Package        a standard package of the extracted folder (applied with DISM in a task sequence)
    # The package is named with ReleaseId in its version, so each pack version is a new package
    # and the previous one stays until it is retired. Distributes to DistributionPointGroup.
    param([Parameter(Mandatory)]$Model, [Parameter(Mandatory)]$Settings)

    $ErrorActionPreference = 'Stop'
    foreach ($required in 'SiteCode', 'SiteServer', 'DriverSourceShare') { if (-not $Settings.$required) { throw "Set $required in settings.json first." } }
    if ($Settings.DriverPackageMode -eq 'DriverPackage' -and -not $Settings.DriverPackageShare) { throw 'Set DriverPackageShare in settings.json first.' }
    if (-not $Model.Download -or $Model.Download.ReleaseId -ne $Model.Latest.ReleaseId) { throw "Download $($Model.Latest.ReleaseId) first." }

    $safeModel = $Model.Model -replace '[\\/:*?"<>|]', '_'
    $source = Join-Path $Settings.DriverSourceShare (Join-Path $Model.Make (Join-Path $safeModel (Join-Path $Model.Os $Model.Latest.ReleaseId)))
    Write-AUPLog "  Extracting $([IO.Path]::GetFileName($Model.Download.File)) to $source"
    $extracted = Expand-AUPDriverPack -Path $Model.Download.File -Make $Model.Make -Destination $source
    Write-AUPLog "    $($extracted.InfCount) INF files"

    $name = Get-AUPDriverPackageName -Model $Model -Template $Settings.DriverPackageNameTemplate
    Connect-AUPCMSite -SiteCode $Settings.SiteCode -SiteServer $Settings.SiteServer
    $packageId = ''
    if ($Settings.DriverPackageMode -eq 'Package') {
        Push-Location "$($Settings.SiteCode):\"
        try {
            $package = New-CMPackage -Name $name -Manufacturer $Model.Make -Version $Model.Latest.ReleaseId -Path $source `
                -Description "AppUpdatePipeline: $($Model.Latest.Name) ($($Model.Latest.Version), $($Model.Latest.Released))"
            $packageId = $package.PackageID
        }
        finally { Pop-Location }
    }
    else {
        $packageSource = Join-Path $Settings.DriverPackageShare (Join-Path $Model.Make (Join-Path $safeModel (Join-Path $Model.Os $Model.Latest.ReleaseId)))
        New-Item -ItemType Directory -Force -Path $packageSource | Out-Null
        Push-Location "$($Settings.SiteCode):\"
        try {
            $categoryName = "$($Model.Make) $($Model.Model) $($Model.Os)"
            $category = Get-CMCategory -Name $categoryName -CategoryType DriverCategories -ErrorAction SilentlyContinue
            if (-not $category) { $category = New-CMCategory -Name $categoryName -CategoryType DriverCategories }
            $package = New-CMDriverPackage -Name "$name ($($Model.Latest.ReleaseId))" -Path $packageSource -DriverManufacturer $Model.Make -DriverModel $Model.Model `
                -Description "AppUpdatePipeline: $($Model.Latest.Name) ($($Model.Latest.Version), $($Model.Latest.Released))"
            $packageId = $package.PackageID
            Write-AUPLog "    Importing drivers into $($package.Name) ($packageId); this can take a while"
            $drivers = @(Import-CMDriver -Path $source -ImportFolder -ImportDuplicateDriverOption AppendCategory -EnableAndAllowInstall $true `
                -AdministrativeCategory $category -DriverPackage $package -UpdateDriverPackageDistributionPoint $false)
            Write-AUPLog "    $($drivers.Count) driver(s) imported"
        }
        finally { Pop-Location }
    }

    $distributed = $false
    if ($Settings.DistributionPointGroup) {
        Push-Location "$($Settings.SiteCode):\"
        try {
            if ($Settings.DriverPackageMode -eq 'Package') { Start-CMContentDistribution -PackageId $packageId -DistributionPointGroupName $Settings.DistributionPointGroup }
            else { Start-CMContentDistribution -DriverPackageId $packageId -DistributionPointGroupName $Settings.DistributionPointGroup }
            $distributed = $true
        }
        catch { Write-AUPLog "    Distribution failed: $($_.Exception.Message)" 'WARN' }
        finally { Pop-Location }
    }
    [pscustomobject][ordered]@{
        ReleaseId   = $Model.Latest.ReleaseId
        Mode        = $Settings.DriverPackageMode
        PackageId   = $packageId
        Name        = $(if ($Settings.DriverPackageMode -eq 'Package') { $name } else { "$name ($($Model.Latest.ReleaseId))" })
        Source      = $source
        InfCount    = $extracted.InfCount
        Distributed = $distributed
        At          = Format-AUPTime ([datetime]::UtcNow)
    }
}

function Invoke-AUPDriverPackage {
    # Publishes the downloaded packs of models with an update (or those in -ModelId)
    param([Parameter(Mandatory)]$Store, [string[]]$ModelId, [Parameter(Mandatory)]$Settings)

    $models = @($Store.Models | Where-Object {
        $_.Enabled -and $_.Download -and $_.Latest -and $_.Download.ReleaseId -eq $_.Latest.ReleaseId -and
        $(if ($ModelId) { $ModelId -contains $_.Id } else { $_.Status -eq 'UpdateAvailable' })
    })
    if (-not $models) { Write-AUPLog 'No downloaded driver packs to package.'; return }
    foreach ($model in $models) {
        Write-AUPLog "$($model.Make) $($model.Model): packaging $($model.Latest.ReleaseId) as $($Settings.DriverPackageMode)"
        try {
            $model.Package = Publish-AUPDriverPackage -Model $model -Settings $Settings
            $model.Status = 'UpToDate'; $model.Error = ''
            Write-AUPLog "  $($model.Package.Name) ($($model.Package.PackageId))$(if ($model.Package.Distributed) { ", distributed to $($Settings.DistributionPointGroup)" })"
            Write-AUPAudit -DataPath $Store.DataPath -Action 'DriverPackage' -AppId $model.Id -Detail "$($model.Package.Mode) $($model.Package.PackageId) '$($model.Package.Name)' from $($model.Package.Source)"
        }
        catch {
            $model.Error = $_.Exception.Message
            Write-AUPLog "  failed: $($_.Exception.Message)" 'WARN'
        }
        Save-AUPDriverStore $Store
    }
}

function Get-AUPDriverStatus {
    # One row per tracked model
    param([Parameter(Mandatory)]$Store)
    foreach ($model in $Store.Models) {
        [pscustomobject][ordered]@{
            Id        = $model.Id
            Make      = $model.Make
            Model     = $model.Model
            Os        = "$($model.Os) $(if ($model.Latest -and $model.Latest.OsRelease) { $model.Latest.OsRelease } else { $model.OsRelease })".Trim()
            Devices   = $model.Devices
            Status    = $model.Status
            Latest    = if ($model.Latest) { "$($model.Latest.ReleaseId) $($model.Latest.Version)" } else { '' }
            Released  = if ($model.Latest) { $model.Latest.Released } else { '' }
            SizeMB    = if ($model.Latest -and $model.Latest.Size) { [Math]::Round([double]$model.Latest.Size / 1MB) } else { $null }
            Downloaded = if ($model.Download) { $model.Download.ReleaseId } else { '' }
            Packaged  = if ($model.Package) { "$($model.Package.ReleaseId) ($($model.Package.PackageId))" } else { '' }
            Error     = $model.Error
        }
    }
}

#endregion
