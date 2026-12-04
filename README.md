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
| `AUP.Catalog` | The persistent app catalog, settings, audit log, and catalog-driven check and download |

### Catalog CLI

`AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1` keeps every app in `catalog.json`: its lookup ids, the deployed version, and the latest, downloaded and packaged versions. Automatic WinGet, Evergreen and Chocolatey matches are stored, so there is no MappedImport CSV to re-import.

```powershell
# Import once, from ConfigMgr or a CSV (the input CSV, a MappedImport or an UpdateStatus report)
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Import -FromSccm -SiteCode PS1 -SiteServer cm01.contoso.local
# Then check, download and review as often as needed
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Check, Download, Status
# Edit sources in Excel: export, change, import again
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Export -ExportPath .\catalog.csv
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Import -CsvPath .\catalog.csv
```

The data folder is `AppUpdatePipeline\Data` (git-ignored), or `-DataPath`, or `$env:AUP_DATA`. It holds `catalog.json` (plus `catalog.json.bak`), `settings.json` (defaults for every parameter, and the ConfigMgr site after the first `-FromSccm`), `audit.jsonl`, `Downloads\` and `Reports\`.

### Tests

The tests use Pester 3.4, which ships with Windows PowerShell 5.1:

```powershell
Invoke-Pester -Path .\AppUpdatePipeline\Tests
```
