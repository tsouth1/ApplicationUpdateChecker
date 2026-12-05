# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1). No network: the vendor
# catalogs are small fixtures in the vendors' formats.
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
foreach ($name in 'AUP.Core', 'AUP.Shared', 'AUP.Catalog', 'AUP.Drivers') {
    Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force
}

$global:DellXml = [xml]@'
<DriverPackManifest xmlns="openmanage/cm/dm" baseLocation="downloads.dell.com" version="2026.11.04">
  <DriverPackage format="exe" hashMD5="AAA111" size="1000" dateTime="2026-01-10T00:00:00" dellVersion="A01" path="F1/1/Lat-5440-OLD_Win11_1.0_A01.exe" releaseID="OLD01">
    <Name><Display lang="en"><![CDATA[Lat-5440-OLD_Win11_1.0_A01.exe]]></Display></Name>
    <SupportedOperatingSystems><OperatingSystem osCode="Windows11" osArch="x64" /></SupportedOperatingSystems>
    <SupportedSystems><Brand key="1"><Model systemID="0C00" name="Latitude 5440" /></Brand></SupportedSystems>
  </DriverPackage>
  <DriverPackage format="exe" hashMD5="BBB222" size="2000" dateTime="2026-05-25T00:00:00" dellVersion="A14" path="F2/1/Latitude-5440-3M32T_Win11_1.0_A14.exe" releaseID="3M32T">
    <Name><Display lang="en"><![CDATA[Latitude-5440-3M32T_Win11_1.0_A14.exe]]></Display></Name>
    <SupportedOperatingSystems><OperatingSystem osCode="Windows11" osArch="x64" /></SupportedOperatingSystems>
    <SupportedSystems><Brand key="1"><Model systemID="0C00" name="Latitude 5440" /><Model systemID="0C01" name="Latitude 5440" /></Brand></SupportedSystems>
  </DriverPackage>
  <DriverPackage format="cab" hashMD5="CCC333" size="3000" dateTime="2026-06-01T00:00:00" dellVersion="A02" path="F3/1/Lat-5440-W10.cab" releaseID="W10PK">
    <Name><Display lang="en"><![CDATA[Lat-5440-W10.cab]]></Display></Name>
    <SupportedOperatingSystems><OperatingSystem osCode="Windows10" osArch="x64" /></SupportedOperatingSystems>
    <SupportedSystems><Brand key="1"><Model systemID="0C00" name="Latitude 5440" /></Brand></SupportedSystems>
  </DriverPackage>
</DriverPackManifest>
'@

$global:HpXml = [xml]@'
<NewDataSet><HPClientDriverPackCatalog>
  <SoftPaqList>
    <SoftPaq><Id>sp150833</Id><Name>G10 Win11 21H2 pack</Name><Version>4.00 A 1</Version><Url>https://ftp.hp.com/pub/softpaq/sp150833.exe</Url><Size>100</Size><SHA256>AA</SHA256><DateReleased>1/12/2024 12:00:00 AM</DateReleased></SoftPaq>
    <SoftPaq><Id>sp160195</Id><Name>G10 Win11 pack</Name><Version>8.00 A 1</Version><Url>https://ftp.hp.com/pub/softpaq/sp160195.exe</Url><Size>200</Size><SHA256>BB</SHA256><DateReleased>11/27/2025 12:00:00 AM</DateReleased></SoftPaq>
  </SoftPaqList>
  <ProductOSDriverPackList>
    <ProductOSDriverPack><SystemId>8B41</SystemId><SystemName>HP EliteBook 840 14 inch G10 Notebook PC</SystemName><OSName>Windows 11 64-bit, 21H2</OSName><SoftPaqId>sp150833</SoftPaqId></ProductOSDriverPack>
    <ProductOSDriverPack><SystemId>8B41</SystemId><SystemName>HP EliteBook 840 14 inch G10 Notebook PC</SystemName><OSName>Windows 11 64-bit, 24H2</OSName><SoftPaqId>sp160195</SoftPaqId></ProductOSDriverPack>
  </ProductOSDriverPackList>
</HPClientDriverPackCatalog></NewDataSet>
'@

$global:LenovoXml = [xml]@'
<ModelList>
  <Model name="ThinkPad T14 Gen 4 Type 21HD 21HE">
    <Types><Type>21HE</Type><Type>21HD</Type></Types>
    <SCCM os="win11" version="23H2" date="2025-09-16" crc="AB12">https://download.lenovo.com/pccbbs/mobiles/tp_t14_w11_23_202508.exe</SCCM>
    <SCCM os="win11" version="24H2" date="2025-09-16" crc="CD34">https://download.lenovo.com/pccbbs/mobiles/tp_t14_w11_24_202508.exe</SCCM>
    <SCCM os="win10" version="22H2" date="2025-09-16" crc="EF56">https://download.lenovo.com/pccbbs/mobiles/tp_t14_w10_22h2_202508.exe</SCCM>
  </Model>
</ModelList>
'@

Describe 'Vendor catalogs' {
    It 'finds the newest Dell pack for the model and OS, by system id or name' {
        $byName = Find-AUPDellPack -Catalog $global:DellXml -Model (New-AUPDriverModel -Make Dell -Model 'Latitude 5440')
        $byName.ReleaseId | Should BeExactly '3M32T'
        $byName.Version | Should BeExactly 'A14'
        $byName.Url | Should BeExactly 'https://downloads.dell.com/F2/1/Latitude-5440-3M32T_Win11_1.0_A14.exe'
        $byName.HashType | Should BeExactly 'MD5'
        $byName.Name | Should BeExactly 'Latitude-5440-3M32T_Win11_1.0_A14.exe'
        (Find-AUPDellPack -Catalog $global:DellXml -Model (New-AUPDriverModel -Make Dell -Model 'x' -SystemIds '0C01')).ReleaseId | Should BeExactly '3M32T'
        (Find-AUPDellPack -Catalog $global:DellXml -Model (New-AUPDriverModel -Make Dell -Model 'Latitude 5440' -Os Windows10)).ReleaseId | Should BeExactly 'W10PK'
        Find-AUPDellPack -Catalog $global:DellXml -Model (New-AUPDriverModel -Make Dell -Model 'Latitude 9999') | Should BeNullOrEmpty
    }
    It 'finds the HP SoftPaq for the release, or the newest release when it has none' {
        $exact = Find-AUPHpPack -Catalog $global:HpXml -Model (New-AUPDriverModel -Make HP -Model 'EliteBook 840 G10' -SystemIds '8B41' -OsRelease '21H2')
        $exact.ReleaseId | Should BeExactly 'sp150833'
        $newest = Find-AUPHpPack -Catalog $global:HpXml -Model (New-AUPDriverModel -Make HP -Model 'EliteBook 840 14 inch G10' -OsRelease '25H2')
        $newest.ReleaseId | Should BeExactly 'sp160195'
        $newest.OsRelease | Should BeExactly '24H2'
        $newest.Released | Should BeExactly '2025-11-27'
    }
    It 'finds the Lenovo pack by machine type or name, for the release' {
        $pack = Find-AUPLenovoPack -Catalog $global:LenovoXml -Model (New-AUPDriverModel -Make Lenovo -Model 'x' -SystemIds '21HDCTO1WW' -OsRelease '24H2')
        $pack.ReleaseId | Should BeExactly 'tp_t14_w11_24_202508'
        $pack.Hash | Should BeExactly 'CD34'
        (Find-AUPLenovoPack -Catalog $global:LenovoXml -Model (New-AUPDriverModel -Make Lenovo -Model 'ThinkPad T14 Gen 4')).OsRelease | Should BeExactly '24H2'
        (Find-AUPLenovoPack -Catalog $global:LenovoXml -Model (New-AUPDriverModel -Make Lenovo -Model 'ThinkPad T14 Gen 4' -Os Windows10)).ReleaseId | Should Match 'w10'
    }
    It 'maps manufacturer names and OS spellings' {
        ConvertTo-AUPMake 'Dell Inc.' | Should BeExactly 'Dell'
        ConvertTo-AUPMake 'Hewlett-Packard' | Should BeExactly 'HP'
        ConvertTo-AUPMake 'LENOVO' | Should BeExactly 'Lenovo'
        ConvertTo-AUPMake 'Microsoft Corporation' | Should BeExactly ''
        (ConvertTo-AUPOsKeys 'Windows11' '24h2').HpPrefix | Should BeExactly 'Windows 11 64-bit'
        (ConvertTo-AUPOsKeys 'Windows10').Lenovo | Should BeExactly 'win10'
    }
}

Describe 'Models and inventory' {
    It 'turns inventory rows into models, and skips other makes' {
        $hp = ConvertFrom-AUPInventoryRow -Row ([pscustomobject]@{ Manufacturer = 'HP'; Model = 'HP EliteBook 840 14 inch G10 Notebook PC'; BaseBoard = '8B41'; Version = '' }) -Devices 12
        $hp.Model | Should BeExactly 'EliteBook 840 14 inch G10 Notebook PC'
        $hp.SystemIds | Should Be '8B41'
        $hp.Devices | Should Be 12
        $lenovo = ConvertFrom-AUPInventoryRow -Row ([pscustomobject]@{ Manufacturer = 'LENOVO'; Model = '21HDCTO1WW'; BaseBoard = ''; Version = 'ThinkPad T14 Gen 4' })
        $lenovo.Model | Should BeExactly 'ThinkPad T14 Gen 4'
        $lenovo.SystemIds | Should Be '21HD'
        ConvertFrom-AUPInventoryRow -Row ([pscustomobject]@{ Manufacturer = 'Microsoft Corporation'; Model = 'Virtual Machine' }) | Should BeNullOrEmpty
    }
    It 'builds the vendor extract commands' {
        (Get-AUPExtractCommand -Path 'C:\p\pack.exe' -Make Dell -Destination 'C:\out').Arguments | Should BeExactly '/s /e="C:\out"'
        (Get-AUPExtractCommand -Path 'C:\p\sp1.exe' -Make HP -Destination 'C:\out').Arguments | Should BeExactly '/s /e /f "C:\out"'
        (Get-AUPExtractCommand -Path 'C:\p\tp.exe' -Make Lenovo -Destination 'C:\out').Arguments | Should Match '/EXTRACT="YES" /DIR="C:\\out"'
        (Get-AUPExtractCommand -Path 'C:\p\pack.cab' -Make Dell -Destination 'C:\out').FilePath | Should Match 'expand\.exe$'
    }
    It 'names driver packages from the template' {
        $model = New-AUPDriverModel -Make Dell -Model 'Latitude 5440' -OsRelease '24H2'
        $model.Latest = [pscustomobject]@{ ReleaseId = '3M32T'; OsRelease = '' }
        Get-AUPDriverPackageName -Model $model | Should BeExactly 'Drivers - Dell Latitude 5440 - Windows 11 24H2'
        Get-AUPDriverPackageName -Model $model -Template '{Make} {Model} {ReleaseId}' | Should BeExactly 'Dell Latitude 5440 3M32T'
    }
}

Describe 'Store and check' {
    Mock -ModuleName AUP.Drivers Write-AUPLog { }
    Mock -ModuleName AUP.Drivers Get-AUPVendorCatalog {
        switch ($Make) { 'Dell' { $global:DellXml } 'HP' { $global:HpXml } 'Lenovo' { $global:LenovoXml } }
    }

    It 'keeps models once and saves without losing edits' {
        $data = Join-Path $TestDrive 'store'
        $store = Get-AUPDriverStore -DataPath $data
        (Add-AUPDriverModel -Store $store -Model (New-AUPDriverModel -Make Dell -Model 'Latitude 5440')).Added | Should Be $true
        (Add-AUPDriverModel -Store $store -Model (New-AUPDriverModel -Make Dell -Model 'Latitude 5440' -SystemIds '0C00' -Devices 5)).Added | Should Be $false
        $store.Models[0].Devices | Should Be 5
        $store.Models[0].SystemIds | Should Be '0C00'
        Save-AUPDriverStore $store

        $other = Get-AUPDriverStore -DataPath $data
        $other.Models[0].OsRelease = '25H2'
        Save-AUPDriverStore $other
        $store.Models[0].Enabled = $false
        { Save-AUPDriverStore $store } | Should Throw 'changed by someone else'
    }
    It 'marks models with a new pack, and up to date once that pack is packaged' {
        $store = Get-AUPDriverStore -DataPath (Join-Path $TestDrive 'check')
        [void](Add-AUPDriverModel -Store $store -Model (New-AUPDriverModel -Make Dell -Model 'Latitude 5440'))
        [void](Add-AUPDriverModel -Store $store -Model (New-AUPDriverModel -Make HP -Model 'Unknown G99'))
        $rows = @(Invoke-AUPDriverCheck -Store $store)
        ($rows | Where-Object Make -eq 'Dell').Status | Should BeExactly 'UpdateAvailable'
        ($rows | Where-Object Make -eq 'HP').Status | Should BeExactly 'NoPack'
        $dell = $store.Models | Where-Object Make -eq 'Dell'
        $dell.Package = [pscustomobject]@{ ReleaseId = '3M32T'; PackageId = 'CHQ00001' }
        [void](Invoke-AUPDriverCheck -Store $store)
        $dell.Status | Should BeExactly 'UpToDate'
        @(Get-AUPDriverStatus -Store $store | Where-Object Status -eq 'UpToDate').Count | Should Be 1
    }
}
