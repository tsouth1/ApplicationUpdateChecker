# AppUpdatePipeline – integration plan

Working name for an end-to-end tool built on ApplicationUpdateChecker: **check → download → package → test → publish**, with a WPF GUI.
"AppUpdatePipeline" is a placeholder name and can be renamed.

## Decisions made (2026-12-04)

| Topic | Decision |
|---|---|
| Testing | Deploy to a ConfigMgr **test collection** and read the deployment status back. Nothing new is installed. |
| Packaging target | A ConfigMgr Application, with its content on a UNC share and distributed to DPs. No Intune or WSUS. |
| App catalog | Generic and data-driven: your CSV or ConfigMgr list, plus per-app JSON overrides. No per-app packager scripts. |
| GUI and repo | Plain WPF (no MahApps) in a new `AppUpdatePipeline/` folder in this repo. The existing scripts keep working. |

## Dependency budget (hard rule)

Allowed, because the current code already uses them:
- Windows PowerShell 5.1 and the .NET Framework that ships with Windows (WPF, System.Drawing, WindowsInstaller COM, `Get-AuthenticodeSignature`, `Get-FileHash`)
- Evergreen and Nevergreen modules from PSGallery, winget/App Installer, and the ConfigMgr console module (`ConfigurationManager.psd1`)
- Data sources: winget CDN and msstore, the raw files and API of GitHub `microsoft/winget-pkgs`, GitHub releases, Scoop buckets, the Chocolatey OData feed, vendor download URLs, and an optional `GITHUB_TOKEN`

New *access*, which comes with the decisions above. These are permissions on infrastructure you already run, not new tools:
- ConfigMgr RBAC rights to create applications, deployment types and deployments, and to distribute content
- Write access to a UNC content share
- A test device collection that holds at least one ConfigMgr client

Not allowed. Each item below is used by one of the other repos and is dropped:
- MahApps.Metro, ControlzEx and Xaml.Behaviors DLLs (app-packager GUI)
- 7-Zip CLI (app-packager payload extraction and the Adobe packager)
- IntuneWinAppUtil, Microsoft Graph and Intune (app-packager)
- WSUS publishing and signing certificates (app-packager)
- NVD, EPSS, KEV and Shodan CVE lookups (app-packager VersionMonitor). These services provide vulnerability data, not version data.
- VirusTotal (mecm-packaging-manager)
- PHP, Apache, Docker, Composer, ImageMagick, librsvg and SSH/sshpass (mecm-packaging-manager)
- PSADT

Pester 3.4 ships with Windows PowerShell 5.1. The tests use it on developer machines only; the tool itself never needs it.

## What each repo contributes

### ApplicationUpdateChecker (this repo) – the base
- `Get-AppVersions1.ps1`: input from CSV or ConfigMgr, 8 version sources, `FirstMatch` or `Highest` search mode, automatic WinGet, Evergreen and Chocolatey ID lookup, publisher-based skipping, prerequisite bootstrap, CSV and HTML reports
- `Save-AppInstallers.ps1`: installer selection from winget manifests (architecture, scope, locale, type ranking), SHA256 verification, detection of HTML pages served in place of a file, and a fallback chain from manifest to direct URL to `winget download`
- Missing: installer analysis, wrappers, detection rules, ConfigMgr write operations, testing, GUI, persistent state

### app-packager (MIT, code may be ported with attribution)
| Feature | Take? | Notes |
|---|---|---|
| Installer analysis (`InstallerAnalysisCommon.psm1`): engine detection, MSI properties through COM, PE version and architecture, NSIS and Inno Setup header parsing, per-user vs per-machine | **Yes** | Port without the 7-Zip payload extraction. Installers that are 7z SFX archives get flagged as "manual". |
| Silent-switch database (`Get-SilentSwitchDatabase`) and predicted switches that you confirm | **Yes** | Predicted values for EXE installers must be confirmed in the GUI before packaging is enabled. This is the same rule app-packager uses. |
| Wrapper generation (`New-MsiWrapperContent`, `New-ExeWrapperContent`) and the stage manifest (`stage-manifest.json`) | **Yes** | Simplified |
| Detection rules: MSI ProductCode, ARP registry key and version, file version | **Yes** | `Find-UninstallEntry`, `Get-MsiPropertyMap` |
| `Connect-CMSite`, share copy with hash verification, `New-CMApplication` plus deployment type plus detection | **Yes** | |
| Supersedence of the previous version (`Set-CMApplicationSupersedence`) | **Yes** | Simplified. Their implementation is very large. |
| Authenticode verification of downloads (`Assert-InstallerSignature`) | **Yes** | Uses the built-in `Get-AuthenticodeSignature` |
| Download retry and cache | **Yes** | |
| Icon extraction from the MSI or EXE for the ConfigMgr app | Optional | System.Drawing is built in |
| WPF layout ideas (grid, sidebar, background runspaces) | Ideas | Their main script is about 18k lines; we won't copy it |
| 317 per-app packager scripts, Intune, WSUS, CVE, MahApps | **No** | Out of scope, or blocked by the dependency rule |

### mecm-packaging-manager (no license file, so ideas only and the code is rewritten from scratch)
| Idea | Take? | How it maps here |
|---|---|---|
| Per-app "procedure" recipe: install and uninstall steps, `success_paths` and `success_gone_paths`, timeouts | **Yes** | A per-app JSON override file in the catalog |
| Separate "synced version" (latest downloaded) from "packaged version" (latest built) | **Yes** | Catalog state fields |
| Pipeline with operator confirmation gates (sync → check → package → test → publish) | **Yes** | Each GUI stage has an Approve step |
| Pass criteria for install tests: exit 0 or 3010, detection present after install, gone after uninstall | **Yes** | Used to judge the ConfigMgr test-collection results |
| Review frequency and an "overdue" flag per app | **Yes** | Catalog field, shown in the GUI |
| Audit log of every action | **Yes** | JSONL file |
| 512×512 icon normalization | Optional | System.Drawing |
| Handoff with `deploy.json` and `deploy.ps1` | Partial | We publish directly. The generated deploy script remains available as an export. |
| Drivers and BIOS hubs, multi-user ACL, SMTP reminders, VirusTotal, SSH lab VM | **No** | Out of scope, or needs new tools |

## Target architecture

```
AppUpdatePipeline/
  Start-AppUpdatePipeline.ps1        # GUI launcher (STA, WPF)
  Invoke-AppUpdatePipeline.ps1       # headless CLI: -Stage Import|Check|Download|Export|Status (Package|Test|Publish later)
  Modules/
    AUP.Core/        logging, version compare, name matching, HTTP helpers
    AUP.Catalog/     catalog store, settings, audit log, catalog-driven check and download
    AUP.Sources/     8 source providers + ID lookup (from Get-AppVersions1.ps1)
    AUP.Download/    manifest selection, hash, signature, retry, winget fallback (from Save-AppInstallers.ps1)
    AUP.Analysis/    installer type, MSI/PE/NSIS/Inno metadata, silent switches (port from app-packager)
    AUP.Package/     wrappers, detection, stage manifest, icon
    AUP.ConfigMgr/   connect, read inventory, create app/DT, content copy+distribute, supersedence, deployments, status
    AUP.Test/        test-collection install/uninstall runs and result evaluation
  Gui/
    MainWindow.xaml  + view code (runspace-based background jobs)
  Data/              catalog.json (+ .bak), settings.json, audit.jsonl, Downloads/, Reports/  (gitignored)
  Tests/             Pester 3.4-compatible unit tests
```

The existing `Get-AppVersions1.ps1` and `Save-AppInstallers.ps1` become thin wrappers over `AUP.Sources` and `AUP.Download`, so the current command-line workflow keeps working.

### Catalog record (one per app)
```json
{
  "Id": "7zip-x64",
  "AppName": "7-Zip", "Publisher": "Igor Pavlov",
  "Sources": [{"Source": "WinGet", "SourceId": "7zip.7zip"}, {"Source": "Evergreen", "SourceId": "7zip"}],
  "Architecture": "x64", "InstallerTypePreference": ["msi", "exe"],
  "ConfigMgr": {"ApplicationName": "7-Zip", "DeployedVersion": "24.08"},
  "Recipe": {"InstallArgs": null, "UninstallCommand": null, "Detection": null, "SuccessPaths": [], "TimeoutMin": 30},
  "State": {"LatestVersion": "26.02", "DownloadedVersion": "26.02", "PackagedVersion": "24.08",
            "TestResult": null, "LastChecked": "...", "ReviewEveryDays": 30},
  "Approvals": {"SwitchesConfirmed": false}
}
```
A null `Recipe` field means "use the analysis result". A non-null value overrides it.

## Pipeline stages

1. **Check** (existing logic): read the catalog, or import from CSV or ConfigMgr, then resolve the latest version and compare it with the deployed version.
2. **Download** (existing logic plus Authenticode): save to `Data/Staging/<App>/<Version>/source`, verify SHA256 and the signature, and record the result.
3. **Analyze** (new, app-packager port): detect the installer type and predict switches, scope, detection and the uninstall command. MSI values count as authoritative. EXE values stay "predicted" until you confirm them in the GUI.
4. **Package** (new): generate `install.ps1` and `uninstall.ps1` wrappers (exit-code passthrough, logging to `%WINDIR%\Logs\AUP`), the detection definition and `stage-manifest.json`, plus an icon.
5. **Publish to ConfigMgr** (new): copy to `\\share\Applications\<Publisher>\<App>\<Version>` and verify hashes, run `New-CMApplication` and `Add-CMScriptDeploymentType` or `Add-CMMsiDeploymentType` with the detection clauses, distribute to a DP group, then optionally supersede the previous version.
6. **Test** (new):
   - Run `New-CMApplicationDeployment` with Install, Required, as soon as possible, to the configured **test collection**.
   - Run `Invoke-CMClientAction` (machine policy) on the collection.
   - Poll `Get-CMDeploymentStatus` and `Get-CMDeploymentStatusDetails` (or the `SMS_AppDeploymentAssetDetails` WMI class) until the timeout. Pass = every test device reports Success and none reports Error.
   - Optionally, deploy Uninstall to the same collection and check that detection reports "not installed".
   - Optional supersedence check: a device that has the old version upgrades.
   - Results are stored in the catalog and the audit log. The GUI shows them per device, with the error codes.
7. **Promote** (gated): after you approve, create the production deployment, available or required, to the configured collection(s).
8. **Report**: keep the CSV and HTML reports, and add package and test columns.

## GUI (WPF, no third-party DLLs)

- **Applications grid**: name, deployed, latest, downloaded, packaged, test status, overdue flag and source. Filter by status, select several rows, and use the action bar (Check / Download / Package / Publish / Test / Promote).
- **App detail pane**: sources and candidates, analysis results, editable recipe overrides, the switch-confirmation checkbox and test history.
- **Settings**: site code and server, content share, DP group, test and production collections, default architecture and scope, search mode, `GITHUB_TOKEN` (stored with DPAPI through `ConvertFrom-SecureString`) and timeouts.
- **Log pane**: a live log stream. Long tasks run in a background runspace, and a dispatcher keeps the UI responsive. Each run can be cancelled.

## Phased delivery

| Phase | Scope | Exit criteria |
|---|---|---|
| 0. Refactor (**done 2026-12-04**) | Split the two scripts into `AUP.Core`, `AUP.Sources`, `AUP.Download` and `AUP.ConfigMgr` (read side only). The old scripts become wrappers. Add Pester tests for version comparison, ID lookup, manifest parsing and installer selection. | The old command lines produce the same CSVs as before. Verified for the CSV, ConfigMgr and download paths. 93 Pester tests pass. |
| 1. Catalog (**done 2026-12-04**) | `catalog.json` store, CSV and ConfigMgr import into it, state fields, audit log | Check and Download run from the catalog through the CLI. Verified: the catalog check gives reports identical to the phase 0 baseline; saved id matches are reused; the download, export/re-import round trip and ConfigMgr import work. 136 Pester tests pass. |
| 2. Analysis and packaging | Port the analysis functions (without 7-Zip), the switch database, wrappers, detection and the stage manifest | Correct staged folders for MSI, NSIS, Inno and plain EXE samples |
| 3. ConfigMgr publish | Connect, share copy, app and deployment type creation, detection, distribution, supersedence | App created in a lab site, content distributed |
| 4. Test-collection testing | Deploy, trigger, poll and evaluate; uninstall test; results | Pass and fail show up correctly for a good app and a deliberately broken one |
| 5. GUI | WPF shell, grid, detail pane, settings, background jobs | The full pipeline can be run from the GUI |
| 6. Hardening | Retries, resume after restart, reports, docs, signing the tool's own scripts (optional, uses an existing cert) | |

## Risks and open items

- **Status latency.** ConfigMgr state messages take minutes or longer to arrive, so test runs are asynchronous and can be resumed. Plan on 15–60 minutes per test cycle.
- **Test devices.** The test collection needs reachable clients. Snapshot or reimage them outside the tool, or rely on the uninstall test to clean up.
- **EXE switch accuracy.** Predicted switches can be wrong. The confirmation gate plus the test-collection run catch this.
- **Installers the tool can't handle.** Without 7-Zip, SFX archives and nested payloads can't be unpacked. They're flagged for a manual recipe.
- **msstore and winget in system context.** Store apps still need the existing interactive `winget download` path and can't be fully automated.
- **Licensing.** Ported app-packager code keeps its MIT notice in a `THIRD-PARTY-NOTICES.md`. Nothing is copied from mecm-packaging-manager.
- **Encoding.** Windows PowerShell 5.1 reads BOM-less .ps1 files as ANSI, so module files are saved as UTF-8 with BOM.

## Things still to confirm before phase 3
- Site code and server, content share path, and DP group name
- Test collection name, and whether it uses device or user targeting
- Naming convention for ConfigMgr applications, e.g. `Publisher App Version`
- Whether to supersede the old app automatically or to ask each time
