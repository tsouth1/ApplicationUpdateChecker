# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1') -Force

Describe 'ConvertTo-ComparableVersion' {
    It 'pads a short version to four parts' {
        (ConvertTo-ComparableVersion '24.08') | Should Be ([version]'24.8.0.0')
    }
    It 'takes the first numeric version out of surrounding text' {
        (ConvertTo-ComparableVersion 'v126.0.6478.127') | Should Be ([version]'126.0.6478.127')
        (ConvertTo-ComparableVersion '24.4.0.0 (3)') | Should Be ([version]'24.4.0.0')
    }
    It 'returns null for blank or non-numeric text' {
        (ConvertTo-ComparableVersion '') | Should BeNullOrEmpty
        (ConvertTo-ComparableVersion 'latest') | Should BeNullOrEmpty
    }
    It 'compares numerically, not as text' {
        ((ConvertTo-ComparableVersion '1.10') -gt (ConvertTo-ComparableVersion '1.9')) | Should Be $true
    }
}

Describe 'Compare-AppVersion' {
    It 'reports UpdateAvailable when latest is higher' {
        Compare-AppVersion -Installed '8.6.0' -Latest '8.9.9.1' | Should Be 'UpdateAvailable'
    }
    It 'reports UpToDate when equal or newer installed' {
        Compare-AppVersion -Installed '26.06' -Latest '26.06' | Should Be 'UpToDate'
        Compare-AppVersion -Installed '27.0' -Latest '26.06' | Should Be 'UpToDate'
    }
    It 'reports Unknown when either version is missing' {
        Compare-AppVersion -Installed '' -Latest '1.0' | Should Be 'Unknown'
        Compare-AppVersion -Installed '1.0' -Latest '' | Should Be 'Unknown'
    }
}

Describe 'Name matching helpers' {
    It 'ConvertTo-MatchKey keeps lowercase letters and digits only' {
        ConvertTo-MatchKey 'Notepad++ (64-bit)' | Should BeExactly 'notepad64bit'
        ConvertTo-MatchKey $null | Should BeExactly ''
    }
    It 'Get-SearchName strips versions, architecture and installer wording' {
        Get-SearchName 'TortoiseSVN 1.14.9.29743 (64 bit)' | Should BeExactly 'TortoiseSVN'
        Get-SearchName 'Install PuTTY release 0.80 (64-bit)' | Should BeExactly 'PuTTY release'
        Get-SearchName 'WinSCP 6.3.4' | Should BeExactly 'WinSCP'
        Get-SearchName 'Contoso App - Enterprise Edition' | Should BeExactly 'Contoso App'
        # The whole bracket goes when it names an architecture (ConfigMgr's name for 7-Zip)
        Get-SearchName '7-Zip 25.00 (x64 edition)' | Should BeExactly '7-Zip'
        Get-SearchName 'Notepad++ (32-bit x86)' | Should BeExactly 'Notepad++'
    }
    It 'Get-PublisherKey returns the first significant word' {
        Get-PublisherKey 'Microsoft Corporation' | Should BeExactly 'microsoft'
        Get-PublisherKey 'The Git Development Community' | Should BeExactly 'git'
        Get-PublisherKey '' | Should BeExactly ''
    }
}

Describe 'Get-GitHubHeaders' {
    It 'adds a bearer token only when GITHUB_TOKEN is set' {
        $saved = $env:GITHUB_TOKEN
        try {
            $env:GITHUB_TOKEN = $null
            (Get-GitHubHeaders).ContainsKey('Authorization') | Should Be $false
            $env:GITHUB_TOKEN = 'abc'
            (Get-GitHubHeaders)['Authorization'] | Should BeExactly 'Bearer abc'
        }
        finally {
            $env:GITHUB_TOKEN = $saved
        }
    }
}

Describe 'Set-AUPLogHandler' {
    It 'passes each log line to the registered handler' {
        $script:received = @()
        Set-AUPLogHandler { param($Time, $Level, $Message) $script:received += "$Level|$Message" }
        try {
            Write-AUPLog 'hello' 'WARN' 6>$null
        }
        finally {
            Set-AUPLogHandler $null
        }
        $script:received | Should BeExactly 'WARN|hello'
    }
}

Describe 'Write-AUPProgress' {
    It 'writes per-app progress records with the fixed Id, and a completion record' {
        $shell = [powershell]::Create()
        try {
            [void]$shell.AddScript("Import-Module '$((Join-Path $moduleRoot 'AUP.Core\AUP.Core.psd1'))'; Write-AUPProgress -Activity Scan -Index 3 -Count 4 -Item 'PuTTY'; Write-AUPProgress -Activity Scan -Completed")
            [void]$shell.Invoke()
            $records = @($shell.Streams.Progress | Where-Object { $_.ActivityId -eq (Get-AUPProgressId) })
            $records.Count | Should Be 2
            $records[0].Activity | Should BeExactly 'Scan'
            $records[0].StatusDescription | Should BeExactly '3 of 4: PuTTY'
            $records[0].PercentComplete | Should Be 50
            [string]$records[1].RecordType | Should BeExactly 'Completed'
        }
        finally { $shell.Dispose() }
    }
}
