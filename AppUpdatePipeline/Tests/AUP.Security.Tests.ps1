# Pester 3.4 tests (the version that ships with Windows PowerShell 5.1)
$moduleRoot = Join-Path $PSScriptRoot '..\Modules'
Import-Module (Join-Path $moduleRoot 'AUP.Security\AUP.Security.psd1') -Force

function New-Signature([string]$Status, [string]$Signer = '', [string]$Message = '') {
    [pscustomobject]@{ Status = $Status; StatusMessage = $Message; Signer = $Signer }
}

Describe 'Signer names' {
    It 'reads fields from a certificate subject, including quoted values' {
        $subject = 'CN="Contoso, Ltd.", O="Contoso, Ltd.", L=Redmond, C=US'
        Get-AUPCertificateField -Subject $subject -Field 'CN' | Should BeExactly 'Contoso, Ltd.'
        Get-AUPCertificateField -Subject $subject -Field 'C' | Should BeExactly 'US'
        Get-AUPCertificateField -Subject $subject -Field 'OU' | Should BeExactly ''
    }
    It 'uses the CN, adding O only when it differs' {
        Get-AUPSignerName 'CN=Simon Tatham, O=Simon Tatham, C=GB' | Should BeExactly 'Simon Tatham'
        Get-AUPSignerName 'CN=Build Signing, O=Contoso Corp, C=US' | Should BeExactly 'Build Signing (Contoso Corp)'
        Get-AUPSignerName 'O=Contoso Corp, C=US' | Should BeExactly 'Contoso Corp'
    }
}

Describe 'Get-AUPScanVerdict' {
    It 'passes a valid signature when no signer is recorded yet' {
        $verdict = Get-AUPScanVerdict -Signature (New-Signature 'Valid' 'Contoso') -Sha256 'AA'
        $verdict.Verdict | Should BeExactly 'Pass'
        $verdict.Reason | Should Match 'first signer'
    }
    It 'passes the trusted signer' {
        (Get-AUPScanVerdict -Signature (New-Signature 'Valid' 'Contoso') -Sha256 'AA' -TrustedSigner 'Contoso').Verdict | Should BeExactly 'Pass'
    }
    It 'blocks a changed signer' {
        $verdict = Get-AUPScanVerdict -Signature (New-Signature 'Valid' 'Fabrikam') -Sha256 'AA' -TrustedSigner 'Contoso'
        $verdict.Verdict | Should BeExactly 'Blocked'
        $verdict.Reason | Should Match "from 'Contoso' to 'Fabrikam'"
    }
    It 'flags an unsigned file for review' {
        (Get-AUPScanVerdict -Signature (New-Signature 'NotSigned') -Sha256 'AA').Verdict | Should BeExactly 'Review'
    }
    It 'blocks invalid signatures' {
        foreach ($status in 'HashMismatch', 'NotTrusted', 'UnknownError') {
            $verdict = Get-AUPScanVerdict -Signature (New-Signature $status 'Contoso' 'bad') -Sha256 'AA' -TrustedSigner 'Contoso'
            $verdict.Verdict | Should BeExactly 'Blocked'
            $verdict.Reason | Should Match $status
        }
    }
    It 'applies an override only to the same SHA256' {
        $override = [pscustomobject]@{ Sha256 = 'AA'; By = 'CORP\op'; Reason = 'checked' }
        $signature = New-Signature 'Valid' 'Fabrikam'
        (Get-AUPScanVerdict -Signature $signature -Sha256 'AA' -TrustedSigner 'Contoso' -Override $override).Verdict | Should BeExactly 'Pass'
        (Get-AUPScanVerdict -Signature $signature -Sha256 'BB' -TrustedSigner 'Contoso' -Override $override).Verdict | Should BeExactly 'Blocked'
    }
}

Describe 'Invoke-AUPFileScan' {
    It 'reports an unsigned file with its SHA256' {
        # A script has a signature handler; a .txt file would report UnknownError
        $file = Join-Path $TestDrive 'plain.ps1'
        Set-Content -Path $file -Value '# not signed' -Encoding ASCII
        $scan = Invoke-AUPFileScan -Path $file
        $scan.Signature.Status | Should BeExactly 'NotSigned'
        $scan.Verdict | Should BeExactly 'Review'
        $scan.Sha256 | Should BeExactly (Get-FileHash -Path $file -Algorithm SHA256).Hash
    }
    It 'reads the signer of a signed Windows file' {
        $scan = Invoke-AUPFileScan -Path "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $scan.Signature.Status | Should BeExactly 'Valid'
        $scan.Signature.Signer | Should Match 'Microsoft'
    }
    It 'blocks a file whose signature cannot be read' {
        $file = Join-Path $TestDrive 'unknown.txt'
        Set-Content -Path $file -Value 'no signature handler' -Encoding ASCII
        (Invoke-AUPFileScan -Path $file).Verdict | Should BeExactly 'Blocked'
    }
    It 'throws for a missing file' {
        { Invoke-AUPFileScan -Path (Join-Path $TestDrive 'missing.exe') } | Should Throw
    }
}
