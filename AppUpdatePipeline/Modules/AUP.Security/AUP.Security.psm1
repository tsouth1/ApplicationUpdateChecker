<#
    AUP.Security - the Scan stage for AppUpdatePipeline.

    Checks the Authenticode signature of a downloaded installer and compares the signer with the
    one trusted for the app. The verdict is:
      Pass      valid signature from the trusted signer (or the first signer seen), or an
                operator override recorded for this exact file (SHA256)
      Review    the installer is not signed; packaging continues, the app is flagged.
                With -RequireSignature (installers from the Web source, which has no
                published hash) an unsigned installer is Blocked instead.
      Blocked   the signer changed, or the signature is invalid (hash mismatch, untrusted
                chain, unreadable); packaging stops until an operator overrides it
    VirusTotal is not used (plan review item R7).
#>

Import-Module (Join-Path $PSScriptRoot '..\AUP.Core\AUP.Core.psd1')

function Get-AUPCertificateField {
    # One field (CN, O, ...) from an X.500 subject such as 'CN="Igor Pavlov", O=Igor Pavlov, C=RU'
    param([string]$Subject, [string]$Field)

    if (-not $Subject) { return '' }
    $pattern = '(?:^|,\s*)' + [regex]::Escape($Field) + '=("(?:[^"]|"")*"|[^,]*)'
    $match = [regex]::Match($Subject, $pattern)
    if (-not $match.Success) { return '' }
    $value = $match.Groups[1].Value.Trim()
    if ($value.StartsWith('"') -and $value.EndsWith('"')) { $value = $value.Substring(1, $value.Length - 2).Replace('""', '"') }
    return $value
}

function Get-AUPSignerName {
    # The name a signer is tracked by: the certificate's CN, plus O when it differs. Renewed
    # certificates keep these, while the thumbprint changes every renewal.
    param([string]$Subject)

    $cn = Get-AUPCertificateField -Subject $Subject -Field 'CN'
    $o = Get-AUPCertificateField -Subject $Subject -Field 'O'
    if (-not $cn) { return $o }
    if ($o -and $o -ne $cn) { return "$cn ($o)" }
    return $cn
}

function Get-AUPFileSignature {
    # Authenticode details of a file. Status is the Get-AuthenticodeSignature status (Valid,
    # NotSigned, HashMismatch, NotTrusted, UnknownError, ...).
    param([Parameter(Mandatory)][string]$Path)

    $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction SilentlyContinue
    $certificate = if ($signature) { $signature.SignerCertificate } else { $null }

    [pscustomobject][ordered]@{
        Status        = if ($signature) { [string]$signature.Status } else { 'UnknownError' }
        StatusMessage = if ($signature) { [string]$signature.StatusMessage } else { 'Signature could not be read' }
        SignatureType = if ($signature -and $signature.PSObject.Properties['SignatureType']) { [string]$signature.SignatureType } else { '' }
        Signer        = if ($certificate) { Get-AUPSignerName $certificate.Subject } else { '' }
        Subject       = if ($certificate) { $certificate.Subject } else { '' }
        Issuer        = if ($certificate) { $certificate.Issuer } else { '' }
        Thumbprint    = if ($certificate) { $certificate.Thumbprint } else { '' }
        NotAfter      = if ($certificate) { $certificate.NotAfter.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } else { '' }
        TimeStamped   = [bool]($signature -and $signature.TimeStamperCertificate)
    }
}

function Get-AUPScanVerdict {
    # Pure policy: returns Verdict and Reason for a signature, given the signer trusted for the
    # app (blank when none is recorded yet) and an override (applies only to the same SHA256).
    param(
        [Parameter(Mandatory)]$Signature,
        [string]$Sha256,
        [string]$TrustedSigner,
        $Override,
        [switch]$RequireSignature
    )

    if ($Override -and $Override.Sha256 -and $Sha256 -and $Override.Sha256 -eq $Sha256) {
        return [pscustomobject]@{ Verdict = 'Pass'; Reason = "Override by $($Override.By): $($Override.Reason)" }
    }

    switch ($Signature.Status) {
        'Valid' {
            if (-not $TrustedSigner) {
                return [pscustomobject]@{ Verdict = 'Pass'; Reason = "Signed by $($Signature.Signer) (first signer recorded for this app)" }
            }
            if ($Signature.Signer -eq $TrustedSigner) {
                return [pscustomobject]@{ Verdict = 'Pass'; Reason = "Signed by $($Signature.Signer)" }
            }
            return [pscustomobject]@{ Verdict = 'Blocked'; Reason = "Signer changed from '$TrustedSigner' to '$($Signature.Signer)'" }
        }
        'NotSigned' {
            if ($RequireSignature) { return [pscustomobject]@{ Verdict = 'Blocked'; Reason = 'Installer is not signed, and installers from the Web source must be signed' } }
            return [pscustomobject]@{ Verdict = 'Review'; Reason = 'Installer is not signed' }
        }
        default {
            $message = if ($Signature.StatusMessage) { ": $($Signature.StatusMessage)" } else { '' }
            return [pscustomobject]@{ Verdict = 'Blocked'; Reason = "Signature $($Signature.Status)$message" }
        }
    }
}

function Invoke-AUPFileScan {
    # Scans one file: SHA256, signature and verdict
    param([Parameter(Mandatory)][string]$Path, [string]$TrustedSigner, $Override, [switch]$RequireSignature)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "File not found: $Path" }

    $sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    $signature = Get-AUPFileSignature -Path $Path
    $verdict = Get-AUPScanVerdict -Signature $signature -Sha256 $sha256 -TrustedSigner $TrustedSigner -Override $Override -RequireSignature:$RequireSignature

    [pscustomobject][ordered]@{
        File      = $Path
        Sha256    = $sha256
        Signature = $signature
        Verdict   = $verdict.Verdict
        Reason    = $verdict.Reason
    }
}
