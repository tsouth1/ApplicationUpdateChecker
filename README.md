# ApplicationUpdateChecker
Scans currently deployed SCCM apps via direct connection or csv, checks for updates from various sources, creates report

## Scripts

| Script | Purpose |
|---|---|
| `Get-AppVersions1.ps1` | Reads apps from a CSV or ConfigMgr, looks up the latest version from Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub or Scoop, and writes CSV and HTML reports |
| `Save-AppInstallers.ps1` | Downloads the installers listed in an `UpdatesRequired_*.csv` and verifies their SHA256 |

Run `Get-Help .\Get-AppVersions1.ps1 -Full` for parameters and examples.

## AppUpdatePipeline

Both scripts are thin wrappers over the modules in `AppUpdatePipeline\Modules`. These modules are the base of an end-to-end check, download, package and test tool. See [AppUpdatePipeline/PLAN.md](AppUpdatePipeline/PLAN.md).

| Module | Contents |
|---|---|
| `AUP.Core` | Logging, version comparison, name matching, GitHub headers, PSGallery module install |
| `AUP.Sources` | The 8 version sources, automatic WinGet/Evergreen/Chocolatey ID lookup, per-row check and report |
| `AUP.Download` | winget manifest parsing and installer selection, downloads with hash and web-page checks, winget download fallback |
| `AUP.ConfigMgr` | ConfigMgr site connection and the deployed-application list |

### Tests

The tests use Pester 3.4, which ships with Windows PowerShell 5.1:

```powershell
Invoke-Pester -Path .\AppUpdatePipeline\Tests
```
