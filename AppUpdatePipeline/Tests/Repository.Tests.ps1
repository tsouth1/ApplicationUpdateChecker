# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
# Checks that apply to every script in the repository.
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$scripts = @(Get-ChildItem -Path $repoRoot -Recurse -Include *.ps1, *.psm1, *.psd1 -File |
    Where-Object { $_.FullName -notmatch '\\(\.git|Downloads|UpdateReports)\\' })

Describe 'Script files' {
    foreach ($file in $scripts) {
        $relative = $file.FullName.Substring($repoRoot.Length + 1)

        It "$relative parses without errors" {
            $tokens = $null; $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            @($errors).Count | Should Be 0
        }

        It "$relative is ASCII or UTF-8 with BOM" {
            # Windows PowerShell 5.1 reads BOM-less files as ANSI, so non-ASCII text needs a BOM
            $bytes = [IO.File]::ReadAllBytes($file.FullName)
            $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
            $nonAscii = @($bytes | Where-Object { $_ -gt 127 }).Count
            ($hasBom -or $nonAscii -eq 0) | Should Be $true
        }
    }
}

Describe 'Module manifests' {
    foreach ($manifestFile in Get-ChildItem -Path (Join-Path $repoRoot 'AppUpdatePipeline\Modules') -Recurse -Filter *.psd1) {
        $name = $manifestFile.BaseName

        It "$name exports every function it lists, and only those" {
            $data = Import-PowerShellDataFile -Path $manifestFile.FullName
            $module = Import-Module $manifestFile.FullName -Force -PassThru
            $exported = @($module.ExportedFunctions.Keys | Sort-Object)
            $listed = @($data.FunctionsToExport | Sort-Object)
            ($exported -join ',') | Should BeExactly ($listed -join ',')
        }
    }
}
