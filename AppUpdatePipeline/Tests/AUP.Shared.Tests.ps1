# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
foreach ($name in 'AUP.Core', 'AUP.Shared', 'AUP.Catalog') {
    Import-Module (Join-Path $moduleRoot "$name\$name.psd1") -Force
}

function New-ForeignLock([string]$DataPath, [string]$Computer = 'OTHERPC', [int]$ProcessId = 4242, [datetime]$Heartbeat = [datetime]::UtcNow) {
    # A lock file as another user's run on another machine would write it
    New-Item -ItemType Directory -Force -Path $DataPath | Out-Null
    $path = Join-Path $DataPath 'catalog.lock'
    @{ Owner = 'CORP\someone'; Computer = $Computer; ProcessId = $ProcessId; Purpose = 'Publish'; Started = '2026-12-04T10:00:00Z'; Token = 'other' } |
        ConvertTo-Json | Set-Content -Path $path -Encoding ASCII
    (Get-Item $path).LastWriteTimeUtc = $Heartbeat
    return $path
}

Describe 'Catalog lock' {
    AfterEach { Exit-AUPLock }

    It 'takes the lock, reports it as ours, and releases it' {
        $data = Join-Path $TestDrive 'l1'
        $lock = Enter-AUPLock -DataPath $data -Purpose 'Check'
        $lock.TookOver | Should BeNullOrEmpty
        $info = Get-AUPLockInfo -DataPath $data
        $info.Mine | Should Be $true
        $info.Purpose | Should BeExactly 'Check'
        $info.Owner | Should BeExactly "$env:USERDOMAIN\$env:USERNAME"
        Test-AUPLockHeld -DataPath $data | Should Be $true
        Exit-AUPLock
        Test-Path (Join-Path $data 'catalog.lock') | Should Be $false
    }
    It 'keeps the same lock when taken again by its holder' {
        $data = Join-Path $TestDrive 'l2'
        $first = Enter-AUPLock -DataPath $data -Purpose 'A'
        (Enter-AUPLock -DataPath $data -Purpose 'B').Token | Should BeExactly $first.Token
    }
    It 'refuses a live lock held by someone else, naming the holder' {
        $data = Join-Path $TestDrive 'l3'
        [void](New-ForeignLock $data)
        { Enter-AUPLock -DataPath $data -Purpose 'Check' } | Should Throw 'CORP\someone on OTHERPC (Publish)'
        (Get-AUPLockInfo -DataPath $data).Mine | Should Be $false
    }
    It 'takes over a lock whose heartbeat stopped' {
        $data = Join-Path $TestDrive 'l4'
        [void](New-ForeignLock $data -Heartbeat ([datetime]::UtcNow.AddMinutes(-30)))
        (Get-AUPLockInfo -DataPath $data -StaleMinutes 10).Stale | Should Be $true
        $lock = Enter-AUPLock -DataPath $data -Purpose 'Check' -StaleMinutes 10
        $lock.TookOver.Owner | Should BeExactly 'CORP\someone'
        (Get-AUPLockInfo -DataPath $data).Mine | Should Be $true
    }
    It 'treats a lock from a process that no longer runs on this machine as stale at once' {
        $data = Join-Path $TestDrive 'l5'
        $process = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList '/c exit' -PassThru -WindowStyle Hidden
        $process.WaitForExit()
        [void](New-ForeignLock $data -Computer $env:COMPUTERNAME -ProcessId $process.Id)
        (Get-AUPLockInfo -DataPath $data).Stale | Should Be $true
    }
    It 'breaks a live lock only when asked' {
        $data = Join-Path $TestDrive 'l6'
        [void](New-ForeignLock $data)
        (Enter-AUPLock -DataPath $data -Purpose 'Fix' -Break).TookOver.Computer | Should BeExactly 'OTHERPC'
    }
    It 'leaves a lock alone that someone else has taken over' {
        $data = Join-Path $TestDrive 'l7'
        [void](Enter-AUPLock -DataPath $data -Purpose 'Check')
        $path = New-ForeignLock $data
        Exit-AUPLock
        Test-Path $path | Should Be $true
    }
    It 'keeps the heartbeat going while the lock is held' {
        $data = Join-Path $TestDrive 'l8'
        [void](Enter-AUPLock -DataPath $data -Purpose 'Long run' -HeartbeatSeconds 1)
        $path = Join-Path $data 'catalog.lock'
        (Get-Item $path).LastWriteTimeUtc = [datetime]::UtcNow.AddMinutes(-30)
        Start-Sleep -Milliseconds 2500
        ([datetime]::UtcNow - (Get-Item $path).LastWriteTimeUtc).TotalSeconds | Should BeLessThan 5
    }
    It 'blocks writes while someone else holds the lock' {
        $data = Join-Path $TestDrive 'l9'
        [void](New-ForeignLock $data)
        { Assert-AUPCanWrite -DataPath $data } | Should Throw 'in use by'
        Remove-Item (Join-Path $data 'catalog.lock')
        { Assert-AUPCanWrite -DataPath $data } | Should Not Throw
    }
}

Describe 'No lost edits' {
    It 'refuses to save over a catalog someone else saved since it was loaded' {
        $data = Join-Path $TestDrive 'edits'
        $first = Get-AUPCatalog -DataPath $data
        $first.Apps.Add((New-AUPAppRecord -Id 'a' -AppName 'A'))
        Save-AUPCatalog $first

        $mine = Get-AUPCatalog -DataPath $data
        $theirs = Get-AUPCatalog -DataPath $data
        $theirs.Apps[0].Publisher = 'Theirs'
        Save-AUPCatalog $theirs

        $mine.Apps[0].Publisher = 'Mine'
        { Save-AUPCatalog $mine } | Should Throw 'changed by someone else'
        (Get-AUPCatalog -DataPath $data).Apps[0].Publisher | Should BeExactly 'Theirs'

        # Reload, repeat the change, save: both edits are kept in turn
        $reloaded = Get-AUPCatalog -DataPath $data
        $reloaded.Apps[0].AppName = 'A renamed'
        Save-AUPCatalog $reloaded
        $final = (Get-AUPCatalog -DataPath $data).Apps[0]
        $final.Publisher | Should BeExactly 'Theirs'
        $final.AppName | Should BeExactly 'A renamed'
    }
    It 'lets the same catalog object save again and again' {
        $data = Join-Path $TestDrive 'resave'
        $catalog = Get-AUPCatalog -DataPath $data
        Save-AUPCatalog $catalog
        $catalog.Apps.Add((New-AUPAppRecord -Id 'b' -AppName 'B'))
        { Save-AUPCatalog $catalog; Save-AUPCatalog $catalog } | Should Not Throw
    }
    It 'keeps a file''s own permissions when saving (Admin-only settings.json on a share)' {
        $data = Join-Path $TestDrive 'acl'
        $settings = Get-AUPSettings -DataPath $data
        Save-AUPSettings $settings
        $path = Join-Path $data 'settings.json'
        # Inheritance off, with explicit rules, as the icacls commands set it
        $acl = Get-Acl $path
        $acl.SetAccessRuleProtection($true, $true)
        Set-Acl -Path $path -AclObject $acl
        $settings.ReviewEveryDays = 45
        Save-AUPSettings $settings
        (Get-Acl $path).AreAccessRulesProtected | Should Be $true
        (Get-AUPSettings -DataPath $data).ReviewEveryDays | Should Be 45
        Test-Path "$path.bak" | Should Be $true
        Test-Path "$path.tmp" | Should Be $false
    }
    It 'refuses to save the catalog or settings while another user holds the lock' {
        $data = Join-Path $TestDrive 'locked'
        $catalog = Get-AUPCatalog -DataPath $data
        $settings = Get-AUPSettings -DataPath $data
        [void](New-ForeignLock $data)
        { Save-AUPCatalog $catalog } | Should Throw 'in use by'
        { Save-AUPSettings $settings } | Should Throw 'in use by'
    }
}

Describe 'Roles' {
    $settings = [pscustomobject]@{ AdminGroups = @('CORP\AUP-Admins'); OperatorGroups = @('CORP\AUP-Operators') }

    It 'makes everyone Admin when no role groups are set' {
        $role = Get-AUPUserRole -Settings ([pscustomobject]@{ AdminGroups = @(); OperatorGroups = @() })
        $role.Role | Should BeExactly 'Admin'
        $role.Configured | Should Be $false
    }
    It 'resolves Admin, Operator and Viewer from group membership' {
        (Get-AUPUserRole -Settings $settings -GroupTest { param($g) $g -eq 'CORP\AUP-Admins' }).Role | Should BeExactly 'Admin'
        $operator = Get-AUPUserRole -Settings $settings -GroupTest { param($g) $g -eq 'CORP\AUP-Operators' }
        $operator.Role | Should BeExactly 'Operator'
        $operator.Group | Should BeExactly 'CORP\AUP-Operators'
        (Get-AUPUserRole -Settings $settings -GroupTest { param($g) $false }).Role | Should BeExactly 'Viewer'
    }
    It 'checks membership against the real Windows token' {
        Test-AUPGroupMembership -Group 'Everyone' | Should Be $true
        Test-AUPGroupMembership -Group 'CORP\No-Such-Group-AUP' | Should Be $false
    }
    It 'allows each role its stages only' {
        Test-AUPRoleAllows -Role Viewer -Stage Status | Should Be $true
        Test-AUPRoleAllows -Role Viewer -Stage Check | Should Be $false
        Test-AUPRoleAllows -Role Operator -Stage Package | Should Be $true
        Test-AUPRoleAllows -Role Operator -Stage Publish | Should Be $false
        Test-AUPRoleAllows -Role Operator -Stage Settings | Should Be $false
        Test-AUPRoleAllows -Role Admin -Stage Promote | Should Be $true
        Get-AUPStageRole -Stage 'SomethingNew' | Should BeExactly 'Admin'
    }
    It 'names the stages a role may not run' {
        $viewer = [pscustomobject]@{ Role = 'Viewer'; User = 'CORP\v' }
        { Assert-AUPRole -UserRole $viewer -Stage 'Status', 'Publish' } | Should Throw 'Publish needs Admin'
        { Assert-AUPRole -UserRole $viewer -Stage 'Status', 'Export' } | Should Not Throw
    }
    It 'writes reviewable icacls commands that keep settings.json for Admins' {
        $commands = Get-AUPDataFolderAclCommands -DataPath '\\fs\AUP\Data' -AdminGroups 'CORP\AUP-Admins' -OperatorGroups 'CORP\AUP-Operators' -ViewerGroups 'CORP\AUP-Viewers'
        $text = $commands -join "`n"
        $text | Should Match ([regex]::Escape('/save'))
        $text | Should Match ([regex]::Escape('"CORP\AUP-Operators:(OI)(CI)M"'))
        $text | Should Match ([regex]::Escape('"CORP\AUP-Viewers:(OI)(CI)RX"'))
        $settingsLine = $commands | Where-Object { $_ -like 'icacls*settings.json*' }
        $settingsLine | Should Match ([regex]::Escape('"CORP\AUP-Admins:M"'))
        $settingsLine | Should Match ([regex]::Escape('"CORP\AUP-Operators:RX"'))
    }
}

Describe 'Per-user secrets' {
    $savedAppData = $env:APPDATA
    $savedToken = $env:GITHUB_TOKEN
    BeforeEach { $env:APPDATA = Join-Path $TestDrive "appdata$(Get-Random)"; $env:GITHUB_TOKEN = $null }
    AfterEach { $env:APPDATA = $savedAppData; $env:GITHUB_TOKEN = $savedToken }

    It 'stores a key encrypted and reads it back' {
        Set-AUPSecret -Name GITHUB_TOKEN -Value (ConvertTo-SecureString 'ghp_test123' -AsPlainText -Force)
        Get-AUPSecret -Name GITHUB_TOKEN | Should BeExactly 'ghp_test123'
        (Get-Content (Join-Path $env:APPDATA 'AppUpdatePipeline\secrets.json') -Raw) | Should Not Match 'ghp_test123'
        (Get-AUPSecretNames | Where-Object Name -eq 'GITHUB_TOKEN').Stored | Should Be $true
    }
    It 'loads stored keys into the environment only when not set already' {
        Set-AUPSecret -Name GITHUB_TOKEN -Value (ConvertTo-SecureString 'from-store' -AsPlainText -Force)
        @(Import-AUPSecrets) | Should Be 'GITHUB_TOKEN'
        $env:GITHUB_TOKEN | Should BeExactly 'from-store'
        $env:GITHUB_TOKEN = 'already-set'
        @(Import-AUPSecrets).Count | Should Be 0
        $env:GITHUB_TOKEN | Should BeExactly 'already-set'
    }
    It 'removes a key and rejects unknown names' {
        Set-AUPSecret -Name NVD_API_KEY -Value (ConvertTo-SecureString 'x' -AsPlainText -Force)
        Remove-AUPSecret -Name NVD_API_KEY
        Get-AUPSecret -Name NVD_API_KEY | Should BeExactly ''
        { Set-AUPSecret -Name 'OTHER' -Value (ConvertTo-SecureString 'x' -AsPlainText -Force) } | Should Throw
    }
    It 'returns nothing for a store it cannot decrypt' {
        New-Item -ItemType Directory -Force -Path (Join-Path $env:APPDATA 'AppUpdatePipeline') | Out-Null
        '{ "GITHUB_TOKEN": "not-a-dpapi-blob" }' | Set-Content (Join-Path $env:APPDATA 'AppUpdatePipeline\secrets.json')
        Get-AUPSecret -Name GITHUB_TOKEN | Should BeExactly ''
    }
}

Describe 'Data folder order' {
    $savedData = $env:AUP_DATA
    AfterEach { $env:AUP_DATA = $savedData }

    It 'uses -DataPath, then AUP_DATA, then the per-user folder, then the default' {
        Mock -ModuleName AUP.Catalog Get-AUPDefaultDataPath { 'C:\PerUser' }
        $env:AUP_DATA = 'C:\FromEnv'
        Get-AUPDataPath 'C:\Given' | Should BeExactly 'C:\Given'
        Get-AUPDataPath | Should BeExactly 'C:\FromEnv'
        $env:AUP_DATA = $null
        Get-AUPDataPath | Should BeExactly 'C:\PerUser'
        Mock -ModuleName AUP.Catalog Get-AUPDefaultDataPath { '' }
        Get-AUPDataPath | Should Match 'AppUpdatePipeline\\Data$'
    }
}

Describe 'Per-user preferences' {
    $shared = Get-Module AUP.Shared
    $original = & $shared { $script:RegistryKey }
    $testKey = 'HKCU:\Software\AUPPesterPreferences'
    & $shared { param($k) $script:RegistryKey = $k } $testKey
    try {
        It 'keeps the other values when one is written (theme, grid view and data folder share a key)' {
            Remove-Item -Path $testKey -Recurse -ErrorAction SilentlyContinue
            Set-AUPUserPreference -Name 'Theme' -Value 'Dark.Blue'
            Set-AUPUserPreference -Name 'GridPreset' -Value 'Security'
            Set-AUPDefaultDataPath -DataPath $TestDrive
            Set-AUPUserPreference -Name 'Theme' -Value 'Light.Blue'
            $values = Get-ItemProperty -Path $testKey
            $values.Theme | Should BeExactly 'Light.Blue'
            $values.GridPreset | Should BeExactly 'Security'
            Get-AUPDefaultDataPath | Should BeExactly "$TestDrive"
        }
    }
    finally {
        & $shared { param($k) $script:RegistryKey = $k } $original
        Remove-Item -Path $testKey -Recurse -ErrorAction SilentlyContinue
    }
}

Describe 'Help questions permissions' {
    It 'lets Viewers append to questions.jsonl only when Viewer groups are given' {
        $commands = Get-AUPDataFolderAclCommands -DataPath '\fs\AUP\Data' -AdminGroups 'CORP\AUP-Admins' -ViewerGroups 'CORP\AUP-Viewers'
        $line = $commands | Where-Object { $_ -like 'icacls*questions.jsonl*' }
        $line | Should Match ([regex]::Escape('/grant "CORP\AUP-Viewers:(RX,AD)"'))
        $line | Should Not Match 'inheritance'
        $commands | Where-Object { $_ -like 'if (-not (Test-Path*questions.jsonl*New-Item -ItemType File*' } | Should Not BeNullOrEmpty
        @(Get-AUPDataFolderAclCommands -DataPath '\fs\AUP\Data' -AdminGroups 'CORP\AUP-Admins' | Where-Object { $_ -like '*questions.jsonl*' }).Count | Should Be 0
    }
    It 'lets every role ask and only Admins answer' {
        Test-AUPRoleAllows -Role Viewer -Stage Question | Should Be $true
        Test-AUPRoleAllows -Role Operator -Stage AnswerQuestion | Should Be $false
        Test-AUPRoleAllows -Role Admin -Stage AnswerQuestion | Should Be $true
    }
}
