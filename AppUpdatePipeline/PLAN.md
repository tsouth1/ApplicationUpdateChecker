# AppUpdatePipeline – integration plan

Working name for an end-to-end tool built on ApplicationUpdateChecker: **check → download → scan → package → test → publish**, with a WPF GUI.
"AppUpdatePipeline" is a placeholder name and can be renamed.

> **Phase 12 built (2026-12-04).** Retries for every network call, resumable downloads, per-app checkpoints, and an operations guide ([OPERATIONS.md](OPERATIONS.md)). See [Phase 12 notes](#phase-12-notes).
>
> **Phase 11 built (2026-12-04).** BIOS hub for Dell, HP and Lenovo: profiles, task sequence packages with Apply, Clear-password and Get-settings scripts, passwords only in masked variables. Not yet run on real hardware. See [Phase 11 notes](#phase-11-notes).
>
> **Phase 10 built (2026-12-04).** Drivers hub for Dell, HP and Lenovo: signed vendor catalogs, current pack per model, verified downloads, extraction, ConfigMgr driver packages. Phase 9 (Intune) stays deferred. See [Phase 10 notes](#phase-10-notes).
>
> **Phase 8 built (2026-12-04).** Optional reminder mails (overdue and known exploited) through an SMTP relay, once per review period, never blocking other stages; daily scheduled task helper. See [Phase 8 notes](#phase-8-notes).
>
> **Phase 7 built (2026-12-04).** CVE lookups (NVD, CVEDB, EPSS, CISA KEV) for the deployed and latest versions, with CPE seed data, a `Cve` stage, and CVE columns in the status and the window. See [Phase 7 notes](#phase-7-notes).
>
> **Phase 6 built (2026-12-04).** Shared mode: catalog lock with heartbeat, no-lost-edit saves, AD-group roles in the CLI and the window, per-user keys and data folder, `icacls` commands for NTFS. See [Phase 6 notes](#phase-6-notes).
>
> **Phase 5 built (2026-12-04).** The MahApps.Metro window over all stages, with background runs, details and recipes, settings and the audit log. See [Phase 5 notes](#phase-5-notes).
>
> **Phase 4 built (2026-12-04).** Lab-VM pre-test over WinRM or SSH, test-collection install and uninstall test, and promote. Verified over WinRM, over SSH and on the Pilot collection, both pass and fail. See [Phase 4 notes](#phase-4-notes).
>
> **Phase 3 built (2026-12-04).** Publish to ConfigMgr: content copy, application and deployment type, distribution, manual supersedence, and a site check. Verified in CHQ with two apps. See [Phase 3 notes](#phase-3-notes).
>
> **Phase 2 built (2026-12-04).** Scan, Analyze, Approve and Package stages, with plain MSI wrappers and PSADT 4 packages. 7-Zip is installed and the self-extractor path is verified. A real PSADT install run waits for your go-ahead. See [Phase 2 notes](#phase-2-notes).
>
> **Revision 4 (2026-12-04, plan only).** The ConfigMgr environment values are recorded: content share, DP group, collections, app naming, folder layout and supersedence. Every one of them is a setting, editable in the GUI, so the tool can run in other environments. See [Environment settings](#environment-settings-rev-4). No code has changed.
>
> **Revision 3 (2026-12-04, plan only).** Review items R1–R6 are approved. R7 is **not** approved: VirusTotal's API docs bar the free key from business workflows, which was your condition. See [Review outcome](#review-outcome-rev-3). No code has changed.
>
> **Revision 2 (2026-12-04, plan only).** The dependency rules are relaxed: 7-Zip, IntuneWinAppUtil, Microsoft Graph, CVE lookups, VirusTotal, PSADT 4.x, MahApps.Metro, ControlzEx and Xaml.Behaviors are now allowed. PowerShell 7 is allowed if it earns its place. Revision 2 records the review of each one, the review of the mecm-packaging-manager hubs, and the items that still need your approval. No code has been changed for this revision. Phases 0 and 1 were built under revision 1 and are unaffected.

## Decisions

| Topic | Decision | Date |
|---|---|---|
| Testing | Deploy to a ConfigMgr **test collection** and read the deployment status back. Optional lab VM pre-test over **WinRM or SSH** (OpenSSH Server approved, R5), chosen per VM; **WinRM is the default**. | rev 1, rev 3 |
| Packaging target | **ConfigMgr** Application, with content on a UNC share and distributed to DPs. Values for this environment are under [Environment settings](#environment-settings-rev-4). | rev 1, rev 4 |
| Supersedence | **Never automatic.** Superseding the previous version is a separate action an operator chooses per app. A setting allows automatic supersedence in other environments; it is off here. | rev 4 |
| Environment values | **Every environment-specific value is a setting** (`settings.json`, edited in the GUI Settings view). Code ships with blank or generic defaults; this site's values live in this machine's `settings.json`. | rev 4 |
| Intune | **In scope, built later and switched off.** Graph sign-in uses a **certificate**. The code can be built early, but it stays disabled until you are ready for Intune. | rev 2 |
| App catalog | Generic and data-driven: CSV or ConfigMgr list, plus per-app overrides. No per-app packager scripts. | rev 1 |
| Package format | **PSADT 4.x by default for EXE installers** and for any app with pre/post steps. **Plain msiexec wrappers for MSI.** Can be changed per app. | rev 2 |
| VirusTotal | **Not used.** You allowed it only if the free key may be used in an enterprise setting, and VirusTotal's docs say it may not. The Scan stage uses Authenticode only. | rev 3 (rev 2: hash only) |
| Reminders | SMTP relay **approved and optional**. With no relay configured, reminders are skipped with a log line, and nothing else is affected. | rev 3 |
| Drivers and BIOS hubs | **In scope** for **Dell, HP and Lenovo** (the whole fleet), with the vendor tools and sites approved (R1–R4). **Lenovo is added to the drivers hub**, which mecm covers only for Dell and HP. | rev 3 |
| Lab VM transport | **WinRM is the default** for a new lab VM. SSH can be chosen per VM. | rev 3 |
| WSUS publishing, script signing | **Out of scope** | rev 3 |
| VirusTotal Premium | **Not expected.** VirusTotal is left out entirely; no placeholder in the Scan stage. | rev 3 |
| Users | **Shared catalog on a file share.** Roles come from AD security groups, and NTFS permissions enforce them. | rev 2 |
| GUI | WPF with **MahApps.Metro** (ControlzEx, Xaml.Behaviors), in `AppUpdatePipeline/` in this repo. | rev 2 (was plain WPF) |
| Runtime | **Windows PowerShell 5.1** stays the runtime. PowerShell 7 is not adopted; see the [assessment](#powershell-7-assessment). | rev 2 |

## Dependency budget

### Allowed: already used by the existing code (rev 1)
- Windows PowerShell 5.1 and the .NET Framework that ships with Windows (WPF, System.Drawing, WindowsInstaller COM, `Get-AuthenticodeSignature`, `Get-FileHash`, runspaces)
- Evergreen and Nevergreen modules (PSGallery), winget/App Installer, the ConfigMgr console module
- Version data sources: winget CDN and msstore, GitHub (`microsoft/winget-pkgs`, releases, API with optional `GITHUB_TOKEN`), Scoop buckets, the Chocolatey OData feed, vendor download URLs
- Access: ConfigMgr RBAC to create apps, deployment types and deployments; write access to the content share; a test collection with at least one client

### Allowed: added in rev 2, and what each one brings with it
Each was checked against how the two repos use it. "Brings" lists everything else the item needs: tools, sites and accounts.

| Item | Used for | Brings | Additional 3rd-party tools |
|---|---|---|---|
| **7-Zip** (`7z.exe`) | Unpacking SFX and nested installer payloads during analysis (app-packager `InstallerAnalysisCommon`), Adobe Reader extraction, and optionally driver packs | 7-Zip installed on the packaging machine (7-zip.org, or packaged by this tool). Path auto-detected the way app-packager does it, from ARP or PATH. | None |
| **PSADT 4.x** | Package format for EXE installers and complex apps | `PSAppDeployToolkit` module from PSGallery (already a source). `New-ADTTemplate` creates the toolkit folder. Clients need PowerShell 5.1 and .NET Framework 4.7.2 or later, as PSADT 4 requires. | None |
| **MahApps.Metro** 2.4.10 | GUI theme and controls (light/dark), as app-packager uses it | References only **ControlzEx** and **Microsoft.Xaml.Behaviors**, plus .NET Framework assemblies built into Windows. Checked against the DLLs app-packager ships. All three are MIT-licensed and come from nuget.org or app-packager's `Lib\`. | **None**. The three DLLs need nothing else. |
| **ControlzEx** 4.4 | Required by MahApps | Microsoft.Xaml.Behaviors and built-in .NET assemblies only | None |
| **Microsoft.Xaml.Behaviors** 1.1 | Required by MahApps and ControlzEx | Built-in .NET assemblies only | None |
| **IntuneWinAppUtil** | Building `.intunewin` files (deferred with Intune) | Downloaded from `github.com/microsoft/Microsoft-Win32-Content-Prep-Tool` and kept only if its Microsoft Authenticode signature is valid. This is app-packager's approach. | None |
| **Microsoft Graph** | Intune Win32 app publishing (deferred) | An Entra **app registration** with application permission `DeviceManagementApps.ReadWrite.All` and admin consent, plus a **certificate** credential. Hosts: `login.microsoftonline.com`, `graph.microsoft.com`, and **Azure Blob Storage (`*.blob.core.windows.net`)**, which Intune uses for the content upload. Sign-in uses a certificate-signed JWT built with .NET's RSA classes, so the Microsoft.Graph PowerShell SDK is **not** needed. | None |
| **CVE lookups** | Vulnerability status per app: CVEs fixed by the update, CVSS, EPSS, known-exploited flag | Hosts: `services.nvd.nist.gov` (NVD API 2.0; optional free API key, 5 requests per 30 s without a key and 50 with one), `api.first.org` (EPSS), `www.cisa.gov` (KEV JSON feed), `cvedb.shodan.io` (fallback when NVD fails). Each app needs a **CPE** name; app-packager's 317 packager headers carry CPEs we can import as seed data (MIT). | None |
| ~~**VirusTotal**~~ (withdrawn in rev 3) | Reputation check of each downloaded installer, by SHA-256 hash only | Host `www.virustotal.com/api/v3` and an API key. The free API is not permitted for business workflows, so it was not approved (R7). It would need a Premium license. | None |

### Review outcome (rev 3)

| # | Item | Outcome | Condition, and how the plan meets it |
|---|---|---|---|
| R1 | Dell Command \| Configure | **Approved** | |
| R2 | HPCMSL | **Approved** | |
| R3 | Lenovo Think BIOS Config Tool v2 | **Approved** | |
| R4 | Vendor driver and BIOS sites, including the catalog files | **Approved** | The vendor catalog files (`DriverPackCatalog.cab`, `HPClientDriverPackCatalog.cab`, `catalogv2.xml`) are the primary source. Page scraping (Dell KB, HP matrix) is a fallback only. |
| R5 | OpenSSH Server on lab VMs | **Approved** | Each lab VM picks WinRM or SSH. SSH uses the Windows built-in `ssh.exe`/`scp.exe` with **key-based** login, so `sshpass` is never needed. |
| R6 | SMTP relay | **Approved, optional** | Reminders are a separate module that runs only when a relay is configured. A missing or unreachable relay logs a warning and never fails a check, download, package, test or publish. Graph `Mail.Send` stays an alternative once Intune and Graph are switched on. |
| R7 | VirusTotal free key | **Not approved** | Your condition was "only if the free key can be used in an enterprise setting". VirusTotal's docs (docs.virustotal.com/reference/public-vs-premium-api, updated 2025-12-23) say: *"The Public API must not be used in commercial products or services."* and *"The Public API must not be used in business workflows that do not contribute new files."* A hash lookup before deployment is such a workflow. The Terms of Service, which bind, were not reviewed; your legal team can confirm. Nothing is built for VirusTotal. |

### Pending your review (rev 2, all now decided above)
Each item below was needed by a feature you asked to have reviewed but wasn't on the allowed list. Details are in [Review notes](#review-notes-mecm-packaging-manager-features).

| # | Item | Type | Needed by |
|---|---|---|---|
| R1 | **Dell Command \| Configure** (`cctk.exe` and its DLLs) | Vendor tool (Dell) | BIOS hub, Dell |
| R2 | **HP Client Management Script Library** (HPCMSL: `HP.ClientManagement` and related modules, PSGallery or hp.com) | Vendor tool (HP) | BIOS hub, HP |
| R3 | **Lenovo Think BIOS Config Tool v2** (`Lenovo.BIOS.Config` module) | Vendor tool (Lenovo) | BIOS hub, Lenovo |
| R4 | **Vendor driver and BIOS sites:** `ftp.hp.com` (SoftPaq driver-pack matrix and downloads), `www.dell.com/support` (driver-pack KB pages), `downloads.dell.com` and `dl.dell.com` (packs), and for the BIOS tools `dell.com`, `hp.com` and `download.lenovo.com`. Alternatives that hold up better than page scraping: Dell `DriverPackCatalog.cab` (downloads.dell.com/catalog), HP `HPClientDriverPackCatalog.cab` (hpia.hpcloud.hp.com) and Lenovo `catalogv2.xml` (download.lenovo.com). | Website access | Drivers hub, BIOS hub |
| R5 | **OpenSSH Server on lab VMs** (a Windows optional feature from Microsoft). `sshpass` is *not* needed: it exists only because mecm runs on Linux with password logins. | OS component / service | SSH lab VM |
| R6 | **SMTP relay** (your mail server), or Graph `Mail.Send` application permission as an alternative | Service / permission | SMTP reminders |
| R7 | **VirusTotal license**: confirm a free key is acceptable for this use, or obtain Premium | Licensing | VirusTotal |

### Still not allowed or not requested
- **WSUS publishing** and **code-signing of generated scripts** (app-packager): **out of scope** (confirmed in rev 3).
- **PHP, Apache, Docker, Composer, ImageMagick, librsvg** (mecm-packaging-manager runtime and icon tools): not needed. Icons use the built-in System.Drawing.
- **PowerShell 7** as the runtime: see the assessment below.

### PowerShell 7 assessment
You allowed it on two conditions: it brings considerable benefit, and the repos need it.
- **Do the repos need it?** No.
  - app-packager is written for Windows PowerShell 5.1 throughout ("built entirely in PowerShell 5.1"). It mentions `pwsh` only as an app it packages and as a launcher name it recognizes.
  - mecm-packaging-manager's PowerShell (`deploy.ps1`, BIOS scripts, `Validate-Package.ps1`) runs on 5.1 clients.
- **Benefits.** `ForEach-Object -Parallel` and faster web cmdlets would speed up checks across hundreds of apps. 5.1 can get the same parallelism from runspace pools, which are built in.
- **Costs.**
  - The MahApps, ControlzEx and Behaviors DLLs that app-packager ships are .NET Framework builds and would need to be replaced with .NET builds.
  - The ConfigMgr console module is built for Windows PowerShell; check PowerShell 7 support against your site version.
  - PSADT and generated wrappers run under 5.1 on clients regardless.
- **Conclusion.** Neither condition is met, so PowerShell 7 is not adopted. The code stays 5.1-compatible, so a move to 7 stays possible later.

## Review notes: mecm-packaging-manager features

| Feature | What mecm uses | Allowed items it uses | Items for review | Notes for our design |
|---|---|---|---|---|
| **Drivers hub** (Dell, HP; beta) | Scrapes the Dell KB page and the HP SoftPaq matrix HTML for the current pack version without downloading it. `deploy-drivers.ps1` downloads the pack on the admin machine, expands Dell CAB/ZIP (`expand.exe`, `Expand-Archive`), runs HP SoftPaq self-extraction (`/s /e /f`), then `Import-CMDriver`, `New-CMDriverPackage`, `Add-CMDriverToDriverPackage` and `Start-CMContentDistribution`. | 7-Zip (optional extraction), ConfigMgr cmdlets (existing) | **R4** (vendor sites). Lenovo is not covered by mecm. | No vendor tools needed: `expand.exe` is built in and SoftPaqs extract themselves. Recommend the vendor **catalog files** (R4) over page scraping. Lenovo could be added the same way. |
| **BIOS hubs** (HP, Dell, Lenovo; beta) | Generates versioned config files (HP BCU `.cfg`, Dell `.ini` for `cctk -i`, Lenovo `.ini`), plus Apply, Clear-password and Get-all scripts, packaged with the vendor tool in a ZIP for a task sequence or package. | ConfigMgr (packages or task sequences) | **R1** Dell Command \| Configure, **R2** HPCMSL, **R3** Lenovo TBCT v2, **R4** vendor sites | **Security:** mecm generates BIOS passwords and writes them into scripts and logs. Our version would need a secret store and log redaction. Recommend a separate, later phase. |
| **Multi-user ACL** | Its own user database (bcrypt passwords), roles admin/operator/viewer, and per-module none/read/write rights, all enforced by the web server | n/a | **None** | Decided: shared catalog on a UNC share. Roles map to **AD security groups**, read with built-in `System.DirectoryServices.AccountManagement`. **NTFS permissions on the share are the real enforcement**; checks in the app are for convenience, since a desktop app cannot stop a user editing JSON they can write. Needs a lock file with owner and expiry for saves, plus per-user secret storage (DPAPI secrets do not work across users). |
| **SMTP reminders** | A built-in minimal SMTP client (STARTTLS/SSL, AUTH LOGIN) and a cron job that emails the last packager when an app's review period passes | n/a | **R6** SMTP relay, or Graph `Mail.Send` | Windows Task Scheduler (built in) runs a nightly check. Mail goes through `System.Net.Mail.SmtpClient` (built in) to your relay, or Graph `sendMail` once Graph is configured. Exchange Online is retiring SMTP basic auth, so an internal relay or Graph is preferable. |
| **VirusTotal** | VT API v3: URL check and SHA-256 lookup in the software and driver pipelines; the operator must confirm to continue on a malicious verdict | VirusTotal | **R7: not approved** | Not built. The Scan stage uses Authenticode (valid, signer, chain) with an operator override for unsigned installers. |
| **SSH lab VM** | Per-user lab VM: SCP the ZIP over, run install, check detection, wait for the operator, run uninstall, check detection is gone, clean up. Uses `sshpass` + OpenSSH from a Linux container. | n/a | **R5** OpenSSH Server on the VMs | **Alternative with nothing to review: PowerShell remoting (WinRM)**, built into Windows, using the same flow and pass criteria (exit 0/3010, detection after install, gone after uninstall). Recommend WinRM, alongside the ConfigMgr test collection as a faster pre-check before ConfigMgr. |

## What each repo contributes (updated)

### ApplicationUpdateChecker (this repo): the base
Version lookup (8 sources, ID matching) and downloads (winget manifests, hash and web-page checks, winget fallback). Since phases 0 and 1 these are modules, with a persistent catalog and CLI.

### app-packager (MIT; code may be ported with attribution)
| Feature | Take? | Notes |
|---|---|---|
| Installer analysis: engine detection, MSI properties, PE info, NSIS/Inno headers, per-user vs per-machine | **Yes** | **Now including 7-Zip payload extraction** for SFX and nested installers |
| Silent-switch database and predicted switches you confirm | **Yes** | EXE predictions must be confirmed before packaging |
| Wrappers, detection rules, stage manifest | **Yes** | Plain wrappers for MSI. EXE goes to PSADT 4 (new, see below). |
| `Test-PsadtLayout` (detects PSADT v3/v4 folders) | **Yes** | For vendor apps that already ship as PSADT |
| ConfigMgr publish: connect, share copy with hash check, app/DT/detection, supersedence | **Yes** | |
| Authenticode verification, download retry and cache | **Yes** | |
| CVE module (NVD, EPSS, KEV, Shodan CVEDB) and CPE data from the packager headers | **Yes** | New phase |
| `Install-IntuneWinAppUtil`, `New-IntuneWinPackage`, Graph Win32 upload | **Yes, deferred** | Sign-in rewritten to use a certificate; app-packager uses a client secret |
| `Convert-CMApplicationToIntune.ps1` | **Later** | Useful once Intune is switched on |
| MahApps GUI patterns (theme, dialogs, grid, background jobs) | **Yes** | Patterns and DLLs. Their 18k-line main script is not copied. |
| Icon extraction | **Yes** | System.Drawing |
| 317 per-app packager scripts | **No** | Generic data-driven approach (rev 1); only their CPE and ARP headers are reused as data |
| WSUS publishing, signing | **No** | Not requested |

### mecm-packaging-manager (no license file: ideas only, all code new)
| Idea | Take? | How it maps here |
|---|---|---|
| Per-app recipe (install/uninstall steps, success paths, timeouts) | **Yes** | Recipe overrides in the catalog record |
| Synced vs packaged version | **Yes** | Done in phase 1 (`DownloadedVersion`, `PackagedVersion`) |
| Operator confirmation gates | **Yes** | Approve steps in the GUI and CLI |
| Install-test pass criteria | **Yes** | Test collection and WinRM lab VM |
| Review frequency and overdue flag | **Yes** | Done in phase 1 |
| Audit log | **Yes** | Done in phase 1 (`audit.jsonl`) |
| Scan step with an operator override | **Yes** | Authenticode only; VirusTotal not approved (R7) |
| Roles and per-module rights | **Yes** | AD groups + NTFS on the shared catalog |
| Renewal reminders | **Yes, optional** (R6) | Scheduled task + SMTP relay; skipped when no relay is set |
| Lab VM test | **Yes** | WinRM or SSH (key-based, built-in `ssh.exe`), per VM |
| `deploy.json` / `deploy.ps1` handoff | Partial | We publish directly; the script stays available as an export |
| Drivers hub | **Yes** (R4) | Vendor catalogs first, page scraping as fallback |
| BIOS hubs | **Yes** (R1–R4) | With a secret store and log redaction for BIOS passwords |

## Target architecture

```
AppUpdatePipeline/
  Start-AppUpdatePipeline.ps1        # GUI launcher (STA, WPF + MahApps)
  Invoke-AppUpdatePipeline.ps1       # CLI: -Stage Import|Check|Download|Scan|Override|Analyze|Approve|Package|Export|Status (+ Publish|Test|Promote|Cve later)
  Lib/                               # MahApps.Metro, ControlzEx, Microsoft.Xaml.Behaviors DLLs (MIT, with notices)
  Modules/
    AUP.Core/        logging, version compare, name matching, HTTP helpers                      (done)
    AUP.Catalog/     catalog store, settings, audit log, catalog-driven check and download     (done; + shared-mode locking, roles)
    AUP.Sources/     8 version sources + ID lookup                                             (done)
    AUP.Download/    manifests, hash, web-page check, winget fallback                          (done; + Authenticode, retry, cache)
    AUP.Security/    Authenticode policy (signer, chain), scan verdicts and overrides            (done)
    AUP.Analysis/    installer type, MSI/PE metadata, 7-Zip extraction, silent switches, detection (done)
    AUP.Package/     plain MSI wrappers, PSADT 4 package generation, detection, stage manifest, icon (done)
    AUP.ConfigMgr/   connect, inventory, app/DT creation, content, supersedence, deployments, status
    AUP.Test/        test-collection runs, WinRM lab-VM runs, result evaluation
    AUP.Vulnerability/ NVD, EPSS, KEV, Shodan CVEDB, CPE mapping, cache, rate limits
    AUP.Intune/      certificate Graph sign-in, IntuneWinAppUtil, Win32 app publish            (deferred, disabled)
    AUP.Notify/      reminder rules, SMTP relay (optional; never blocks other stages)
    AUP.Drivers/     Dell/HP/Lenovo driver-pack catalogs, ConfigMgr driver packages
    AUP.Bios/        HP (HPCMSL), Dell (cctk), Lenovo (TBCT v2) config and Apply packages, secret store
  Gui/
    MainWindow.xaml + views (runspace-based background jobs)
  Data/              catalog.json (+ .bak), settings.json, audit.jsonl, Downloads/, Reports/   (local, or a UNC share in shared mode)
  Tests/             Pester 3.4-compatible tests
```

### Catalog record (as built in phases 1 and 2, with planned additions marked)
```json
{
  "Id": "7-zip", "AppName": "7-Zip", "Publisher": "Igor Pavlov", "Enabled": true, "ReviewEveryDays": null,
  "Lookup":    { "Source": "", "SourceId": "7zip.7zip", "Architecture": "", "Type": "", "Channel": "",
                 "WinGetId": "", "IdMatch": "", "EvergreenName": "", "EvergreenMatch": "", "ChocolateyId": "", "ChocolateyMatch": "" },
  "ConfigMgr": { "ApplicationName": "7-Zip", "DeployedVersion": "24.08" },
  "State":     { "Status": "UpdateAvailable", "LatestVersion": "26.06", "LatestFirstSeen": "...", "DownloadedVersion": "26.06",
                 "DownloadedFile": "...", "DownloadHashChecked": true, "PackagedVersion": "26.06", "PackagePath": "...",
                 "PackageFormat": "Plain", "LastPackaged": "...", "PackageError": "", "...": "..." },
  "Recipe":    { "Format": "Auto|Plain|PSADT", "InstallArgs": "", "UninstallArgs": "", "UninstallCommand": "",
                 "CloseProcesses": [], "SuccessExitCodes": [], "PreInstall": "", "PostInstall": "",
                 "PreUninstall": "", "PostUninstall": "", "Detection": null },
  "Security":  { "File": "...", "Sha256": "...", "Signature": "Valid", "Signer": "...", "TrustedSigner": "...",
                 "Verdict": "Pass|Review|Blocked", "Reason": "...", "Override": null },
  "Analysis":  { "InstallerType": "MSI", "ProductCode": "{...}", "PayloadMode": "Direct|Extract", "InstallArgs": "",
                 "UninstallMethod": "MsiProductCode|Arp|Payload|None", "SwitchSource": "WinGetManifest|Database|None",
                 "Detection": { "Type": "MsiProductCode|ArpEntry|File", "...": "..." }, "...": "..." },
  "Approvals": { "SwitchesConfirmed": true, "SwitchKey": "...", "ConfirmedBy": "CORP\\op", "ConfirmedAt": "..." },
  "Cpe": "cpe:2.3:a:7-zip:7-zip:*:*:*:*:*:*:*:*"                                      // planned: CVE phase
}
```
`Recipe.Format = Auto` means PSADT 4 for EXE installers and for apps with pre/post steps, and plain wrappers for MSI.

## Pipeline stages

1. **Check** (done): resolve the latest version and compare it with the deployed one. *Plus, in the CVE phase:* CVEs in the deployed version and how many the update fixes.
2. **Download** (done): verify SHA256 and catch web pages served in place of files.
3. **Scan** (new): Authenticode signature (valid, signer, chain), compared with the signer last seen for the app. A changed signer or an invalid signature blocks the app until an operator overrides it. An unsigned installer is flagged for review. Everything is recorded in the catalog and the audit log. No VirusTotal (R7).
4. **Analyze** (new): installer type, MSI properties, NSIS/Inno data, **7-Zip extraction** of SFX and nested payloads, predicted switches, detection and the uninstall command.
5. **Package** (new):
   - **MSI:** plain msiexec install/uninstall wrappers.
   - **EXE, or any app with pre/post steps:** a **PSADT 4** package, built from `New-ADTTemplate` with a generated `Invoke-AppDeployToolkit.ps1` that uses `Start-ADTProcess`/`Start-ADTMsiProcess`, `Show-ADTInstallationWelcome -CloseProcesses` and `Uninstall-ADTApplication`.
   - **Every app:** a detection definition, `stage-manifest.json` and an icon.
6. **Publish to ConfigMgr** (new): share copy with hash check into the folder from `ContentFolderPattern`, application named from `AppNameTemplate`, deployment type (Script DT pointing at `Invoke-AppDeployToolkit.exe` for PSADT), detection, distribution to `DistributionPointGroup`. Supersedence follows `SupersedenceMode`: Manual here, so the operator chooses it per app.
7. **Test** (new): deploy Required to the test collection, trigger policy, poll status, then run the uninstall test. Optionally run a **WinRM lab-VM pre-test** first, with the same pass criteria.
8. **Promote** (gated): after approval, deploy to `PromoteCollection` ("ZZTest - Apps Prod" here). The test stage uses `TestCollection` ("ZZTest - Apps Pilot").
9. **Publish to Intune** (deferred and disabled): `.intunewin` plus a Graph Win32 app, signed in with a certificate.
10. **Report and notify**: CSV/HTML reports with package, test, scan and CVE columns. Reminders for overdue apps are mailed when an SMTP relay is configured; otherwise they are skipped with a log line.

## GUI (WPF + MahApps.Metro)

- **Applications grid:** deployed, latest, downloaded, packaged, scan, test, CVE (count, max CVSS, KEV) and overdue columns. Multi-select actions.
- **App detail pane:** sources and candidates, analysis results, recipe overrides (format Auto/Plain/PSADT, switches, close-processes), switch confirmation, scan results with the override button, test and audit history.
- **Settings:**
  - ConfigMgr: every setting in [Environment settings](#environment-settings-rev-4) (site, content share and local path, folder pattern, DP group, test and promote collections, name template, supersedence mode), with a **Test connection** button that checks the site, share access for the site server account, the DP group and the collections. Plus lab VMs.
  - Keys (stored per user): `GITHUB_TOKEN`, NVD API key; SMTP relay settings (optional); lab VMs with WinRM or SSH transport
  - Intune (hidden until enabled): tenant, client ID, certificate thumbprint
  - Shared-mode data path
- **Theme:** MahApps light/dark. **Log pane** with runspace background jobs and cancel.
- **Role-aware:** viewers read only; operators check, download, package and test; admins publish, promote, override scans and change settings.

## Phased delivery

| Phase | Scope | Exit criteria | Status |
|---|---|---|---|
| 0. Refactor | Scripts split into modules, Pester tests | Old command lines produce the same output | **Done** (93 tests) |
| 1. Catalog | `catalog.json`, import, state, settings, audit log, CLI | Check and Download from the catalog match the old output | **Done** (136 tests) |
| 2. Scan, analysis and packaging | Authenticode scan with signer tracking; analysis port **with 7-Zip**; switch database; plain MSI wrappers; **PSADT 4 generation**; detection; stage manifest; icon | Correct staged folders for MSI, NSIS, Inno, plain EXE and SFX samples; PSADT packages pass a local `-DeployMode Silent` dry check | **Built** (250 tests); one check open, see [Phase 2 notes](#phase-2-notes) |
| 3. ConfigMgr publish | App/DT/detection, content, distribution, manual supersedence; environment settings added to `settings.json` | App created in site CHQ under the name template, content in `\\gw1\Sources\Applications\...`, distributed to Corp DPs | **Built and verified in CHQ** (273 tests), see [Phase 3 notes](#phase-3-notes) |
| 4. Testing | Test collection plus optional lab-VM pre-test over WinRM or SSH (key-based) | Pass and fail detected correctly for a good and a broken app, over both transports | **Done**: verified over WinRM and SSH (CLIENT1, CLIENT2) and on the test collection, see [Phase 4 notes](#phase-4-notes) |
| 5. GUI | MahApps shell, grid, detail pane, settings, background jobs, roles | Full pipeline usable from the GUI | **Built**, see [Phase 5 notes](#phase-5-notes); roles come with phase 6 |
| 6. Shared mode and roles | UNC data path, lock file, AD-group roles, per-user secrets | Two users working at once without losing an edit; viewers can't change anything | **Built and verified** in the tool (UNC folder, two processes, real-token roles); NTFS on a real share awaits AD groups, see [Phase 6 notes](#phase-6-notes) |
| 7. CVE lookups | NVD/EPSS/KEV/Shodan, CPE mapping (seeded from app-packager), cache and rate limits | CVE columns for every app that has a CPE | **Built and verified** live on five apps, see [Phase 7 notes](#phase-7-notes) |
| 8. Reminders | Scheduled task, SMTP relay (Graph mail once Graph is on) | Overdue apps produce one mail per review period; with no relay configured every other stage still runs | **Built and verified** with a local capture relay, see [Phase 8 notes](#phase-8-notes) |
| 9. Intune | Certificate Graph sign-in, IntuneWinAppUtil, Win32 publish | Built and tested against a test tenant, disabled by default | Deferred |
| 10. Drivers hub | Driver-pack version tracking from the Dell (`DriverPackCatalog.cab`), HP (`HPClientDriverPackCatalog.cab`) and **Lenovo** (`catalogv2.xml`) catalog files, scraping as fallback; ConfigMgr driver packages | Current pack per model detected without downloading it; driver package created in a lab site | **Built and verified** (standard package `CHQ00026`); driver-catalog import mode not run in the lab, see [Phase 10 notes](#phase-10-notes) |
| 11. BIOS hubs | Config editors, Apply/Clear/Get scripts with Dell cctk, HPCMSL and Lenovo TBCT v2; secret store; redacted logs | Apply package runs on one model per vendor; no password appears in scripts or logs | **Built**; packages `CHQ00027`–`CHQ00029` in CHQ, no password in scripts, packages or logs (verified). Apply on real hardware **not run**: the lab has no Dell, HP or Lenovo devices. See [Phase 11 notes](#phase-11-notes) |
| 12. Hardening | Retries, resume, docs | Transient failures retried; an interrupted download and an interrupted stage continue where they stopped; operations guide | **Built and verified**, see [Phase 12 notes](#phase-12-notes) |

### Phase 2 notes

**Built:**
- `AUP.Security` (Scan), `AUP.Analysis` (Analyze), `AUP.Package` (Package), plus catalog stages and CLI stages `Scan`, `Override`, `Analyze`, `Approve` and `Package`.
- Recipes are editable with `Set-AUPAppRecipe` and the Export/Import CSV columns `Format`, `InstallArgs`, `UninstallArgs`, `UninstallCommand` and `CloseProcesses`.
- New settings: `PackageRoot` and `SevenZipPath`.

**Gates:**
- A Blocked scan stops packaging until `Override` (tied to the file's SHA256).
- EXE installers need `Approve`. The approval covers the switches, uninstall method and detection, and lapses when any of them change. MSI installers need no approval.

**Verified on real installers:** these were downloaded through the pipeline, scanned, analysed, packaged and dry-checked:
- 7-Zip MSI (unsigned, so Review)
- Notepad++ MSI
- PuTTY MSI
- WinMerge (Inno Setup, PSADT)
- VC++ 2015-2022 x64 (WiX Burn, PSADT)

Two more were analysed: Notepad++ (NSIS) and 7-Zip's setup EXE.

**Detection scripts:** the generated scripts were run against this machine's registry, with no installs. They behaved correctly for MSI product code, Add/Remove Programs entry and file detection, including the version threshold.

**Dry check:** the check is static plus a toolkit check. A separate Windows PowerShell process loads the PSADT toolkit bundled in the package and confirms every PSADT command and parameter the script uses exists there. It caught a wrong parameter and an unknown command in tests.

**7-Zip (installed by you, 26.06):**
- **Self-extractor:** a real 7-Zip self-extractor wrapping the PuTTY MSI was unpacked and analysed (inner MSI and product code found), then packaged. The whole payload went into `Files\`, the wrapper runs the inner MSI, and the dry check passed. Tests now build a real self-extractor whenever 7-Zip is present.
- **7-Zip's own setup:** it has no installer inside, so it is correctly handled as a custom EXE that needs switches.
- **MSI icons:** taken from the Icon table, or else from the largest EXE inside the MSI. Notepad++'s MSI names its files by internal ID, so it gets no icon.

**Open, needs your go-ahead (it installs software on this machine):**
1. **A real install/uninstall run** of one PSADT package (e.g. WinMerge) with `-DeployMode Silent`. The exit criterion said "local dry check"; the toolkit check covers that without installing. A real run belongs with phase 4 (lab VM or test collection) unless you want one here.

**Design choices made in phase 2:**
- **Add/Remove Programs patterns** keep the architecture and replace versions with `*`: `7-Zip 24.08 (x64)` becomes `7-Zip*(x64)*`. This stops an x64 package's uninstall from also matching the x86 entry, which happened with the VC++ redistributable. A pattern that would match everything (`*`) is refused.
- **Per-user MSI.** An MSI without `ALLUSERS` gets `ALLUSERS=1` added, because ConfigMgr installs as SYSTEM.
- **Review verdict.** An unsigned installer (Review) is still packaged, with a warning. Only Blocked stops it.
- **Path length.** Package folder names are capped at 40 characters of the app name. Windows PowerShell 5.1 cannot create paths over 260 characters, and PSADT nests files 96 characters deep, so a package root that is too long is refused with a clear message.
- **Not packaged in this version:** MSIX, MSP, ZIP and portable apps are analysed but marked not packageable.

### Phase 3 notes

**Built:**
- `AUP.ConfigMgr` publish functions: content copy with SHA256 verification, Script deployment type with MSI product code or script detection, distribution, supersedence (set and remove), and the environment check.
- Catalog stages `Publish` and `Supersede`, CLI stages `TestSite`, `Publish` and `Supersede`, and the rev 4 environment settings in `settings.json`, plus `CMApplicationFolder`, `EstimatedRuntimeMins` and `MaximumRuntimeMins`.
- This machine's values are in `AppUpdatePipeline\Data\settings.json`, which is git-ignored.

**Verified in CHQ on 2026-12-04:**
- **TestSite:** every check passed. That covers the site, the share and write access to it, `CORP\CM1$` read access, `C:\Sources`, Corp DPs (1 member), Pilot (1 device) and Prod (0 devices).
- **Published:** `PuTTY x64 0.85.0.0` (plain MSI, product code detection) and `WinMerge x64 2.16.60.2` (PSADT, script detection).
  - Content went to `\\gw1\Sources\Applications\Simon Tatham\PuTTY\0.85.0.0_x64` and `...\Thingamahoochie Software\WinMerge\2.16.60.2_x64`. It was written through `C:\Sources`, and ConfigMgr was given the UNC path.
  - Deployment types: System context, hidden, 60-minute maximum, icons set. WinMerge also has a repair command.
  - Distribution to Corp DPs succeeded for both.
- **Rerun:** publishing again leaves both applications unchanged ("already exists with this content").
- **Supersedence:** set from PuTTY to `ZZTest Unused App`, read back, then removed. The ZZTest app was left as it was.
- **Not deployed:** nothing was deployed to any collection. Deployments start in phase 4.

**Design choices:**
- **Existing applications** are never modified. If the name already exists with the same content it is reported as already published; with other content, the publish fails.
- **Content folders** are per version. A folder that already holds the same files is reused; a folder with different files is replaced only with `-Force`.
- **Folder move and distribution** problems after the application exists are logged as warnings, not thrown, so the catalog still records the application.
- **App names** come from the ConfigMgr application name the app was imported with, with version and architecture removed, then the template is applied.

### Phase 4 notes

**Built:**
- `AUP.Test`: lab-VM test over WinRM or SSH, and the client channel. Over WinRM the client channel reads `CCM_Application` and triggers machine policy and application evaluation.
- `AUP.ConfigMgr`: test and promote deployments, the collection's devices, policy requests, and per-device results from `SMS_AppDeploymentAssetDetails`, filtered by the deployment's AssignmentID.
- Catalog stages `LabTest`, `Test` (resumable across runs) and `Promote` (gated on a passed test), and the matching CLI stages.
- New settings: `LabVms`, `TestWaitMinutes`, `TestPollSeconds`, `TestPhaseTimeoutMinutes`, `UseClientChannel` and `PromotePurpose`.

**Verified on 2026-12-04, with CLIENT1 as both lab VM and Pilot device:**

| Check | PuTTY (plain MSI) | WinMerge (PSADT) | AUP Broken Test (install exits 1603) |
|---|---|---|---|
| Lab VM over WinRM | Passed | Passed | Failed: exit 1603, not detected |
| Pilot collection | Passed (install, then uninstall) | Passed (install, then uninstall) | Failed: install error, read from the client |

- **Timing:** the whole collection run took under 5 minutes, because the client channel nudges and reads CLIENT1 directly.
- **Cleanup:** afterwards Pilot holds only its original ZZTest deployments, and CLIENT1 has no PuTTY, WinMerge or test folders. The broken app, its content and its catalog entry were removed, as agreed.
- **Promote** is unit-tested but has not been run in the lab. Prod has no devices yet.

**Bugs found and fixed in the lab:**
- A missing detection script counted as "detected". Detection now needs exit code 0 plus output, as in ConfigMgr.
- On machines with `NoDefaultCurrentDirectoryInExePath` set (GW1 has it), `cmd.exe` could not find `install.cmd`. Package commands now run as `.\install.cmd`.

**SSH, verified on 2026-12-04 on CLIENT1 and CLIENT2:**

| Check | PuTTY | WinMerge | AUP Broken Test |
|---|---|---|---|
| CLIENT1 over SSH | Passed | Passed | Failed (exit 1603) |
| CLIENT2 over SSH | Passed | Passed | Failed (exit 1603) |
| CLIENT2 over WinRM | Passed | Passed | Failed (exit 1603) |

The broken test package was built locally for this run only, not in ConfigMgr, and removed afterwards.

**How OpenSSH Server got onto the lab clients:**
- **Optional feature failed.** The feature could not be added: the clients get updates from WSUS (`CM1:8530`), and they fail the TLS certificate check against Microsoft's Windows Update download host (`dl.delivery.mp.microsoft.com`), so error `0x800f0954` comes back even with the "download from Windows Update" policy. The policy was set only during the attempts and restored.
- **Installed instead from Microsoft's Win32-OpenSSH MSI,** by your choice: `OpenSSH-Win64-v10.4.0.0.msi` from github.com/PowerShell/Win32-OpenSSH, Authenticode-signed by Microsoft Corporation, SHA256 `788D8643...446AC9`.
- **Firewall:** the MSI's rule allows only the Private profile, while the clients are on the Domain network, so the rule was switched to Domain.
- **Login is key-only.** The key is in `C:\ProgramData\ssh\administrators_authorized_keys` (Administrators and SYSTEM only). `sshd_config` sets `PasswordAuthentication no`, `KbdInteractiveAuthentication no` and `ChallengeResponseAuthentication no`. A login without the key gets `Permission denied (publickey)`.
- **The key pair** is `%USERPROFILE%\.ssh\aup_lab_ed25519` on GW1, without a passphrase. It is a lab key; protect it or replace it with a passphrase key and an ssh-agent outside the lab.

**Production note:** none of this is needed on production clients. WinRM and SSH are used only on lab VMs (`LabVms`) and, for WinRM, optionally on test-collection devices (`UseClientChannel`).

### Phase 5 notes

**Built:**
- **Launcher:** `Start-AppUpdatePipeline.ps1` always runs in Windows PowerShell 5.1 on STA, and restarts itself there when started from PowerShell 7.
- **`AUP.Gui`** (`Modules\AUP.Gui`: module plus `MainWindow.xaml`):
  - **Applications tab:** catalog grid with coloured status columns and an Approval column (Approved, Needed, Not needed); filter; detail pane; recipe editor.
  - **Settings tab:** every setting with help text and validation, plus Test ConfigMgr connection.
  - **Audit log tab.**
  - **Log pane:** live output, with Cancel.
  - **Theme:** light or dark, remembered per user in HKCU.
- **How it runs:**
  - Every button runs `Invoke-AppUpdatePipeline.ps1` in a background runspace with the same stages and parameters as the CLI, so the GUI cannot drift from the tested stages. Output streams to the log pane.
  - One run at a time, so the catalog has a single writer. Recipe and settings edits are disabled during a run.
  - Lab test, Publish, Test and Promote ask for confirmation, naming the site, share, DP group, collection or VMs. Approve shows what is being approved. Override asks for a reason, and Supersede asks for the target and whether to uninstall the old version.
- **Libraries:** `Lib\` holds MahApps.Metro 2.4.10 (net47), ControlzEx 4.4.0 (net462) and Microsoft.Xaml.Behaviors 1.1.39 (net45). Each nuget.org package hash was verified, each DLL is Authenticode-signed (Jan Karger / Microsoft), and there are no other dependencies. Notices and SHA256 values are in THIRD-PARTY-NOTICES.md.
- The CLI warns when it is not run in Windows PowerShell 5.1.

**Verified:**
- 325 Pester tests pass in Windows PowerShell 5.1. They cover the action and parameter rules, confirmation texts, the settings form round trip and validation, detail text, and the job runner (output, warnings, errors, throws and cancel). The real XAML is loaded in an STA process and every named control is checked.
- The window was rendered from the real test catalog: Applications tab in light and dark, and the Settings tab.
- A real Scan run was driven through the window's own action path, limited to two selected apps. Buttons were disabled during the run, the log streamed, the grid reloaded and the selection was kept.

**Not in phase 5:**
- **Roles:** viewer, operator and admin rights come with shared mode (phase 6). Until then everyone who can open the window can run every stage, as with the CLI.
- **Untested manual paths:** the dialogs (file pickers, confirmations) are standard MahApps and WPF dialogs. They were not driven by the automated checks, so they need a manual pass.

**Environment change noticed:** after the Claude Code update, the assistant's shell is PowerShell 7.7. The project still targets Windows PowerShell 5.1. Tests and the window are run with `powershell.exe`, and Pester 3.4 misreports `Should Throw` under PowerShell 7.

### Phase 6 notes

**Built:**
- **`AUP.Shared`:**
  - **Lock:** `catalog.lock` is created atomically (`FileMode.CreateNew`, which also holds on SMB). It records owner, machine, PID, run and a token. A thread-pool heartbeat (compiled C#) refreshes it every minute, even while PowerShell is busy in a long command.
  - **Stale locks:** a lock is stale after `LockStaleMinutes`, or at once when its process is gone on the same machine. Stale locks are taken over with a warning and an audit entry, and Admins can use `-BreakLock`.
  - **Roles** come from the Windows token (`WindowsPrincipal.IsInRole`, nested groups included). There is a role per stage, `Get-AUPDataFolderAclCommands` produces reviewable `icacls` with backup and rollback, and per-user DPAPI keys and the per-user data folder (HKCU) live here too.
- **Catalog:**
  - Saves refuse to overwrite a `catalog.json` that changed since it was loaded (SHA256 of the file).
  - Saves of the catalog and `settings.json` refuse while another user's live lock is held.
  - The data folder resolves in this order: `-DataPath`, `AUP_DATA`, the per-user folder, the default.
- **CLI:**
  - The role is checked before any stage runs.
  - Stages that change the catalog hold the lock for the whole run, released in `finally`, so a failure, Ctrl+C or Cancel in the window all release it.
  - New parameters `-LockWaitSeconds` and `-BreakLock`; stored keys are loaded for the run.
- **GUI:**
  - Buttons are enabled by role. Recipe and settings edits take the lock briefly and reload inside it.
  - The status bar shows "In use: …" for another user's lock and the user's role.
  - The window reloads automatically when someone else changes the catalog, about every 10 s.
  - The Settings tab has a "Your keys" box, a "Change data folder…" button, and a Shared mode group (`AdminGroups`, `OperatorGroups`, `LockStaleMinutes`).

**Verified on 2026-12-04:**
- 356 Pester tests pass in Windows PowerShell 5.1, 23 of them new for locks, lost edits, roles, ACL commands, keys and data folder order.
- **Two users on one UNC data folder** (`\\GW1\C$\...\shared`), run as separate processes:
  - A held the lock for Check and Download.
  - B's Scan was refused, naming the holder and run, and C's quick edit was refused too.
  - When A ended, the lock was released.
  - C's save of a catalog loaded before A's run was refused, and A's five downloads were kept.
  - B then ran normally.
- **Roles against the real token:**
  - With `OperatorGroups = CORP\Domain Users`, LabAdmin is an Operator: Scan runs, and Publish is refused with "Publish needs Admin".
  - In no group, LabAdmin is a Viewer: Scan and Publish are refused, Status runs.
- **Window as a Viewer** with another user's live lock: every action button except Export and Refresh is disabled, and the status bar shows "In use: CORP\jsmith on ADMINPC7 (Publish, Test)…" and the role.

**NTFS enforcement verified on 2026-12-04, at your request:**
- **Setup:**
  - In `OU=AUP-Test,DC=corp,DC=contoso,DC=com`: groups `AUP-Admins`, `AUP-Operators` and `AUP-Viewers`, and accounts `aup.admin`, `aup.operator` and `aup.viewer`. The passwords are random and used only during the test.
  - Data folder `C:\AUPData`, shared as `\\GW1\AUPData`. Share permissions: Administrators Full, Admins and Operators Change, Viewers Read.
  - NTFS set by running `Get-AUPDataFolderAclCommands` output as is, including the ACL backup.
- **The test:** each account ran the tool and raw file checks in its own logon session, over the UNC path:

| Account | Status | Cve (Operator) | Approve (Admin) | write catalog | write settings | create file | delete settings |
|---|---|---|---|---|---|---|---|
| aup.admin | ran | ran | ran | allowed | allowed | allowed | allowed |
| aup.operator | ran | ran | refused by role | allowed | **denied by NTFS** | allowed | **denied** |
| aup.viewer | ran | refused by role | refused by role | **denied** | **denied** | **denied** | **denied** |

- **Bug found and fixed:** saves moved a temporary file over the target, so `settings.json` took the folder's inherited permissions after an Admin's first save, and Operators could then change it.
  - `File.Replace` keeps permissions but needs the right to change permissions, which the role groups do not have, so it failed with "Access denied".
  - The fix: a file with its own permissions is now rewritten in place, after the full content has been written to a temporary file and the previous version kept as `.bak`. All other files keep the atomic move.
  - Verified: after two Admin saves, `settings.json` is still Admin-only, and catalog saves by Admins and Operators work. A unit test covers it.
- **Note:** `settings.json.bak` takes the folder's permissions, which give Operators Modify. It is never read by the tool, so this is harmless, but it can be removed if that matters.
- **The lock is advisory between instances of this tool.** It keeps runs of the tool from overlapping; NTFS is what stops people outside the tool.

### Phase 7 notes

**Built:**
- **`AUP.Vulnerability`:**
  - **NVD:** NVD CVE API 2.0 (`virtualMatchString` at product level, paged), with the affected-version ranges (`versionStart/End Including/Excluding`, exact versions; pre-releases ignored) evaluated locally for the deployed and the latest version. CVSS prefers v4.0, then v3.1, v3.0, v2.
  - **Fallbacks and extras:** Shodan CVEDB per version when NVD fails, EPSS from api.first.org, and CISA KEV.
  - **Cache and rate limit:** answers are cached in `Data\Cache` for `CveCacheHours`. NVD requests are spaced 6.5 s apart, or 0.7 s with the per-user `NVD_API_KEY`, with one retry when throttled.
- **CPE names:** URI escapes (`%2b`) are converted to NVD's formatted-string quoting (`\+`). Without that, NVD answers 404.
- **Seed data:** `cpe-seed.json` has 295 CPE names from app-packager's packager headers (MIT, commit c9819d02). Matching is by name, ignoring versions and architecture, then by the seed's Add/Remove Programs patterns, also without their " - <version>" ending.
- **Catalog:**
  - A `Vulnerability` section holds the CPE and where it came from (Seed, Csv or Manual), plus status, counts (deployed, latest, fixed), max CVSS and EPSS, KEV with its ids, and the top 25 CVEs.
  - `Set-AUPCatalogApp -Cpe` and the `Cpe` CSV column set it.
  - The `Cve` stage writes `CveReport_<timestamp>.csv`, and the status gains CVEs, MaxCvss, KEV and Fixed.
- **CLI:** a `Cve` stage, run after Check (role Operator, holds the lock).
- **GUI:** a CVE check button, CVE columns (KEV in red), a CVE section in the details, a CPE box in the recipe editor, and the `CveCacheHours` setting.

**Verified on 2026-12-04:** 387 Pester tests pass in Windows PowerShell 5.1, with no network needed. Live on the five test apps, each got its CPE from the seed:

| App (deployed, latest) | CVEs in deployed version | Max CVSS | Known exploited (KEV) | Fixed by the update |
|---|---|---|---|---|
| 7-Zip (24.08, 26.06) | 14 | 8.8 | CVE-2025-0411 | all 14 |
| Notepad++ (8.6, 8.9.9.1) | 6 | 7.8 | CVE-2025-15556 | all 6 |
| PuTTY (0.70, 0.85) | 13 | 9.8 (EPSS 0.94) | none | all 13 |
| VC++ 2015-2022 x64 (14.30, 14.52) | 1 | 7.8 | none | 1 |
| WinMerge (2.16.0, 2.16.60.2) | 0 | – | none | – |

A cached rerun takes about 0.3 s per app.

**Limits:**
- CVE matching depends on NVD's version data and the app's CPE. Apps without a seed match need a CPE set by hand.
- Apps whose version numbering differs from NVD's (build numbers, for example) can be miscounted.

### Phase 8 notes

**Built:**
- **`AUP.Notify`:**
  - **Reminder rule:** an app is listed when overdue (`DaysPending >= ReviewEveryDays`). With `ReminderIncludeKev`, it is also listed at once when its deployed version has a KEV CVE.
  - **Frequency:** an app is listed at most once per review period and version.
  - **Mail:** an HTML digest with deployed and latest version, days pending, CVEs, max CVSS, KEV, the next pipeline step and the reason. It is sent through `System.Net.Mail` to an SMTP relay, with an optional login (`SmtpUser` plus the per-user `SMTP_PASSWORD` key, which is never put in the environment).
  - **Scheduled task:** `Register-AUPReminderTask` registers a daily task for Check, Cve and Remind, running as a service account. It supports `-WhatIf`.
- **Catalog:** a `Reminder` section on each app (LastSentAt, LastSentVersion, LastReason), and `Invoke-AUPCatalogRemind`.
- **Settings:** `SmtpServer`, `SmtpPort`, `SmtpUseSsl`, `SmtpFrom`, `SmtpUser`, `ReminderTo` and `ReminderIncludeKev`.
- **CLI:** a `Remind` stage (role Operator) with `-ReminderPreview`.
- **GUI:** a Send reminders button with confirmation, a Reminders settings group, an `SMTP_PASSWORD` row in Your keys, and "Last reminder" in the details.

**Verified on 2026-12-04:** the lab has no SMTP relay (no host answers on 25 or 587), so a loopback SMTP capture listener built from .NET's `TcpListener` stood in for one; nothing was installed. On a copy of the test catalog, with PuTTY overdue (40 days) and 7-Zip and Notepad++ KEV-flagged:
1. **No relay set:** "Reminders skipped: no SMTP relay configured", and Status ran in the same command.
2. **Preview:** an HTML file with 3 rows; nothing sent, nothing marked.
3. **Unreachable relay** (127.0.0.1:2599): a warning naming the real error ("actively refused"); nothing marked, exit normal.
4. **Capture relay:** one mail from `appupdates@corp.contoso.com` to `apps-team@corp.contoso.com`, subject "3 application update(s) need attention (2 with known exploited CVEs)", and all 3 apps marked. A second run sent nothing ("No app is due").

404 Pester tests pass in Windows PowerShell 5.1.

**Not done:**
- No mail through a real relay; this needs your relay's name, sender and recipients.
- The scheduled task was only checked with `-WhatIf`. Registering it needs the service account you choose.
- Graph `Mail.Send` stays an alternative once Intune and Graph are switched on (phase 9).

### Phase 10 notes

**Built:**
- **`AUP.Drivers`:**
  - **Vendor catalogs:** Dell `DriverPackCatalog.cab` and HP `HPClientDriverPackCatalog.cab` (Authenticode-checked for the vendor, expanded with the built-in `expand.exe`), and Lenovo `catalogv2.xml`. They are cached in `Data\Cache\drivers`.
  - **Pack lookup:** by Dell system ID, HP board ID or Lenovo machine type when known, else by name. For HP and Lenovo, when the requested OS release has no pack, the newest release for that Windows version is used.
  - **Model store:** `drivers.json`, with the same lock, change check and `.bak` as the catalog.
  - **Inventory import:** Dell, HP and Lenovo models from ConfigMgr hardware inventory, with device counts. Lenovo's machine type and name and HP's board ID are taken from the right classes.
  - **Download:** checks the vendor hash and requires the vendor's Authenticode signature.
  - **Extraction:** with the vendor's extract-only switch into a temp folder, then robocopy to `DriverSourceShare`. Dell's extractor drops to a non-elevated token that cannot write to a share or most folders.
  - **Publish:** `DriverPackageMode` `DriverPackage` (drivers imported with a "<Make> <Model> <Os>" category) or `Package` (a standard package for DISM in a task sequence), then distribution.
- **`Invoke-AUPDriverHub.ps1`:** stages Import (`-FromSccm`, or `-Make`/`-Model`/`-SystemId`), Check, Download, Package and Status. Roles: Status for Viewers; Import, Check and Download for Operators; Package for Admins.
- **Settings:** `DriverOs`, `DriverOsRelease`, `DriverSourceShare`, `DriverPackageShare`, `DriverPackageMode` and `DriverPackageNameTemplate`.

**Verified on 2026-12-04:**
- **Current pack per model, without downloading the pack:**

| Model | Current pack |
|---|---|
| Dell Latitude 5440 | 3M32T A14 |
| Dell Pro 14 PC14255 | M84GJ A08 |
| HP EliteBook 840 G10 (board 8B41) | sp160195 |
| Lenovo ThinkPad T14 Gen 4 (type 21HD) | 24H2 pack of 2025-09 |

  Unknown models come back as NoPack.
- **Dell Pro 14 in CHQ:**
  - The pack was downloaded (607 MB, MD5 and Dell signature checked) and extracted to 101 INFs (2.5 GB).
  - It was published as standard package `CHQ00026` "Drivers - Dell Dell Pro 14 PC14255 - Windows 11 24H2" (version M84GJ), with distribution to Corp DPs started. The model then shows UpToDate.
- 422 Pester tests pass in Windows PowerShell 5.1, 9 of them for the hub with fixture catalogs.

**Not verified:**
- **`DriverPackage` mode** (importing drivers into the driver catalog): the first attempt was stopped by Claude Code because GW1 (4 GB RAM) ran low on memory during extraction. Nothing was created in CHQ, and the partial files were removed. At your choice the lab test used `Package` mode. `DriverPackage` mode needs a run on a machine with more memory.
- **Inventory import:** the lab inventory has only Hyper-V VMs, so it found no models. It was tested with unit tests only.
- **Page scraping fallback:** not built. The signed vendor catalogs covered every model tried.

### Phase 12 notes

**Built:**
- **Retries (`AUP.Core`):** `Invoke-AUPWithRetry`, `Invoke-AUPWebRequest` and `Save-AUPWebFile` now carry all 13 network calls (GitHub, winget, Chocolatey, NVD, EPSS, KEV, CVEDB, vendor catalogs, installers, driver packs, Dell Command | Configure).
  - **Retried:** timeouts, dropped connections, HTTP 408, 425, 429 and 5xx.
  - **Waits:** start at `RetryDelaySeconds`, double each time up to two minutes, and honour `Retry-After`.
  - **Not retried:** 401, 403, 404, unknown host names and certificate errors.
  - **Settings:** `RetryCount` (3) and `RetryDelaySeconds` (5), shown in the GUI under General.
- **Resumable downloads:**
  - `Save-AUPWebFile` writes `<file>.partial` and records the URL and the server's ETag or Last-Modified.
  - A later attempt or run asks for the rest with `Range` and `If-Range`; if the file changed, the server sends it whole.
  - Cookies are kept across redirects, as with `Invoke-WebRequest`.
  - Vendor catalogs always download whole.
- **Checkpoints:** Check, Download, Scan, Analyze, Package, Publish and CVE now save the catalog after each app. Lab test, test and the hubs already did. A stopped run keeps finished apps, and the next run does the rest.
- **[OPERATIONS.md](OPERATIONS.md):** production prerequisites (run account, ConfigMgr rights, NTFS, per-account DPAPI keys, the client execution-policy issue, proxy), a network allowlist, failure handling, logs, recovery, rollback, scheduling and upgrades.

**Verified on 2026-12-04:**
- **Local test server:** 503s with `Retry-After` retried and then successful; giving up after the retry count; no retry on 404; a dropped download resumed with `If-Range`; a file that changed mid-download fetched whole; a partial file from an earlier run continued; `-NoResume` ignored.
- **Real vendor server:** a 2 GB HP driver pack (sp160195) was stopped at 1,486 MB by killing the process. The next run logged "resuming sp160195.exe at 1,486 MB" and finished in 40 s, and the file passed HP's SHA256 and signature checks. The killed run's lock did not block the next run.
- **Checkpoint test:** a Download run stopped at the second of three apps kept the first; the next run downloaded only the other two.
- 463 Pester tests pass in Windows PowerShell 5.1.
### Phase 11 notes

**Built:**
- **`AUP.Bios`:**
  - **Profiles** in `bios.json` (same lock, change check and `.bak` as the catalog): a name, a vendor, a list of settings and whether the profile sets the BIOS password. A changed profile gets the next version, which becomes a new package. Profiles can be imported from a JSON file or from a `Get-BiosSettings.ps1` export of a reference device (`-Include` picks settings). Checks refuse passwords as settings, duplicates, blank values, Dell option names with spaces and Lenovo values with `,` or `;`.
  - **Client scripts** (`Modules\AUP.Bios\Scripts`, Windows PowerShell 5.1, for a task sequence "Run PowerShell Script" step): `Apply-BiosSettings.ps1` (exit 0, 3010 or 1), `Clear-BiosPassword.ps1` and `Get-BiosSettings.ps1`. On a device of another vendor they do nothing and exit 0. `-Simulate` logs every action without touching the BIOS.
  - **Vendor interfaces:** Dell uses `cctk.exe` from Dell Command | Configure (R1). HP and Lenovo use the BIOS WMI built into their firmware (`HP_BIOSSettingInterface`; `Lenovo_SetBiosSetting`, `Lenovo_SaveBiosSettings`, `Lenovo_SetBiosPassword`), so HPCMSL (R2) and Lenovo TBCT (R3) are not needed on clients. That is one dependency less per vendor; both stay approved if a later need comes up.
  - **cctk.exe** comes from the winget manifest of `Dell.CommandConfigure` (5.2.1.16 now): SHA256 checked, Dell signature required on the installer and on `cctk.exe`, unpacked with the installer's extract switch and an MSI administrative image (nothing installed on the server), cached in `Data\Cache\bios`. Only the 64-bit folder (19 MB) goes into packages.
  - **Passwords:** never in a profile, package or log. Each admin stores them per user with DPAPI (`BIOS_PASSWORD`, `BIOS_NEW_PASSWORD`; never loaded into the environment). The Password stage writes them to a device collection as **masked** collection variables `AUPBiosPassword` and `AUPBiosNewPassword`, which the scripts read from the task sequence environment. Every package is scanned (UTF-8 and UTF-16) for the stored passwords before it is published, and the client log replaces any password with `********`.
- **`Invoke-AUPBiosHub.ps1`:** stages Profile, Simulate, Package, Password (supports `-WhatIf`, `-RemovePassword`) and Status. Roles: Status for Viewers; Profile and Simulate for Operators; Package and Password for Admins.
- **Settings:** `BiosPackageShare`, `BiosPackageNameTemplate`, `BiosPasswordCollection`. The GUI settings page now has Drivers hub and BIOS hub groups.
- Example profiles in `Modules\AUP.Bios\Examples` (Secure Boot, TPM, Wake on LAN off, set password).

**Verified on 2026-12-04:**
- Packages in CHQ, distributed to Corp DPs: `CHQ00027` "BIOS - HP - Baseline v1", `CHQ00028` "BIOS - Lenovo - Baseline v1", `CHQ00029` "BIOS - Dell - Baseline v1" (with the signed `cctk.exe` 5.2.1.16).
- Simulation as each vendor: every setting and the password change are listed, passwords show as `********` in output and log, and a test checks neither test password appears anywhere. Without a new password a password-setting profile exits 1.
- The real Apply script (no `-Simulate`) on GW1 and in tests exits 0 with "not a Dell; nothing to do".
- Password stage: refuses without stored passwords; `-WhatIf` makes no change; a mocked run creates the variable with `IsMask`.
- 451 Pester tests pass in Windows PowerShell 5.1, 12 of them for the BIOS hub.

**Not verified:**
- **Apply on a real Dell, HP or Lenovo device:** the lab has only Hyper-V VMs. The exit criterion needs one pilot device per vendor; run `Get-BiosSettings.ps1` there first to confirm the setting names, then Apply in a test task sequence.
- **Masked variables in CHQ:** not created, to avoid storing a password on a lab collection without your say. Run `-Stage Password -WhatIf`, then without `-WhatIf`.
- **Setting names in the examples** follow vendor documentation; models differ, so take names and values from a `Get-BiosSettings.ps1` export.
- **Security notes:** cctk receives the password on its command line, which local administrators and SYSTEM on the device can see while it runs; HP and Lenovo get it through WMI. Task sequence logs never contain it because the variables are masked and the scripts redact.

## UI refinement (branch `ui-refinement`, planned 2026-12-05)

Goal: make the GUI easier to read and use at catalog scale without changing behaviour. View-only: the catalog, settings files and CLI parameters do not change, so rollback is reverting the branch. Constraints: Windows PowerShell 5.1, WPF and the bundled MahApps 2.4.10 only (no new dependencies); role gating, the shared lock and Run on All/Selected/Visible keep working. Each phase ends with Pester tests and rendered screenshots (light and dark) and waits for review.

Findings from the screenshots of the phase 5 GUI: about 25 equal-weight buttons on three rows with app-level and catalog-level actions mixed; 22 grid columns with raw values (`UpdateAvailable`, `True`/`False`) and internal ids; the detail pane is a monospaced text dump; the log pane is always 200 px; Settings shows raw key names with no section navigation; the tab headers are very large.

| Phase | Scope | Status |
|---|---|---|
| UI-1. Toolbar and layout | Command bar grouped by workflow (Catalog, Prepare with Check to Package as the main action, Deliver, Tools); Run on, Force and the filter box in their own row; smaller tab headers; collapsible log pane that opens when a stage starts and shows per-app progress | **Committed** (2e44bfc); see [UI-1 notes](#ui-1-notes) |
| UI-2. Grid readability | Display name; friendly status badges; KEV badge only when true; one compact pipeline step column replacing Downloaded to Promoted; column presets (Overview, Security, Pipeline, All) and a column chooser; summary strip ("7 updates · 4 KEV · 2 overdue") whose counts apply the matching column filter | **Committed** (7f2ad43); see [UI-2 notes](#ui-2-notes) |
| UI-3. Detail pane | Sectioned key/value cards (Version, CVEs, Download, Scan, Package, Deployment); CVE list with severity and KEV markers and NVD links; copy buttons for paths; **the selected-app actions (Approve switches, Override scan, Supersede, Promote) move here** | **Committed**; see [UI-3 notes](#ui-3-notes) |
| UI-4. Settings | Section navigation; friendly labels with the raw key as tooltip; unsaved-changes marker and prompt; calmer keys box with the BIOS keys added | **Committed**; see [UI-4 notes](#ui-4-notes) |
| UI-5. Polish and accessibility | Shortcuts (F5, Ctrl+F, Esc cancels a run), AutomationProperties names, state never shown by colour alone, theme toggle fix, 125%/150% DPI check, refreshed `docs/screenshots` and README; **added 2026-12-06:** darker static button colours per theme, banded grid rows, filter box tooltip, Settings **Help** section (Instructions with `INSTRUCTIONS.md` rendered inline, FAQ with question submission, About) | **Merged** to main (PR #8: d12005a, docs 39441ca); see UI-5 notes |
| UI-6. Drivers and BIOS tabs (optional) | GUI tabs for the hubs (see TODO.md) | **Merged** to main (PR #9: b1a1a3b); see [UI-6 notes](#ui-6-notes) |

**User decisions (2026-12-05):** start with UI-1 and UI-2; the grid opens on the Overview preset and **remembers the last preset per user** (filters are still not remembered); the selected-app actions move into the detail pane (not kept in the toolbar too).

### UI-1 notes

**Built 2026-12-05:**
- Command bar: **Catalog** menu (Import CSV, Import from ConfigMgr, Export CSV, Send reminders), **Prepare** (Check, CVE check, Check to Package as the accent button, **Single steps** menu with Download, Scan, Analyze, Package), **Deliver** (Lab test, Publish, Test); Refresh on the right. There is no separate Tools menu: Send reminders was its only item, so it is in the Catalog menu. Deliver stays as three buttons, as menus would hide the stages that change ConfigMgr.
- Second row: Run on, Force | filter box, Clear filters | Show excluded, Exclude selected.
- Approve switches, Override scan, Supersede and Promote are at the top of the detail pane, shown only with an app selected. The one-app actions are disabled when several apps are selected.
- Role and run gating covers the menu items (`Mnu*`, through `$script:ActionControls`); a menu is disabled when none of its items is allowed.
- Status bar: run text, a progress bar with "Stage: 3 of 7: App", lock, role, Show/Hide log, Clear log (while the log is open), Cancel run. The log is hidden at start, opens when a run starts, and keeps the height it was dragged to.
- Per-app progress: new `Write-AUPProgress` in AUP.Core (Write-Progress with the fixed Id 7801, so a console shows a bar too) in the Check, Download, Scan, Analyze, Package, Publish, CVE and Lab test loops, ending with `-Completed`. The GUI reads only that Id from the run's progress stream, not e.g. web-request progress.
- Smaller tab headers (17 pt).

**Verified:** 520 Pester tests pass in Windows PowerShell 5.1 (7 new). Rendered light and dark, idle and during a run; enablement checked for Admin, Viewer (only Export CSV), during a run, and with two apps selected. A real Scan run through the GUI job showed "Scan: 1 of 7: 7-Zip" to "7 of 7: Git" and cleared at the end.

**Not verified:** clicking through the menus on a desktop session (renders were offscreen); the `docs/screenshots` images still show the old layout (refreshed in UI-5).

Committed as 2e44bfc.

### UI-2 notes

**Built 2026-12-05 (GUI only; `Get-AUPCatalogStatus` and the CLI Status stage are unchanged):**
- `ConvertTo-AUPGuiRow` adds display fields to each status row: `StatusText` (Update available, Up to date, Unknown version, No source found, Source broken, Not checked), `Exploited` and `OverdueText` (Yes/No), `Steps`, `Stage`, `StageLevel` and `Attention`. Column filters and the filter box use these fields, so their value lists read the same as the cells.
- **Pipeline column:** seven dots (Download, Scan, Approve, Package, Publish, Test, Promote): filled green when done, hollow when to do, orange or red for a problem, accent while testing; each has a tooltip. The text is the first step not done: a problem (Scan blocked, Scan: review, Needs approval, Test failed, Lab test failed, Test inconclusive, Testing) or the next step (To download ... To promote), else Promoted. A step only counts for the **latest** version (scan and approval of the downloaded latest installer, a test of the published latest version), so old results never look done. Blank for apps without an update.
- Columns: **App** (display name) first; Id only in All. KEV and Overdue are badges shown only when true. Publisher is capped at 170 px.
- **View** presets: Overview (Deployed, Latest, Status, Pipeline, Max CVSS, KEV, Days, Overdue), Security (adds CVEs and Fixed, drops Pipeline), Pipeline (Latest, Status, Pipeline and the stage columns), All; Exclude and App always show. Publisher is left out of Overview and Security so they fit a 1440 px window next to the detail pane. The preset is remembered per user in `HKCU:\Software\AppUpdatePipeline\GridPreset` (like the theme); the **Columns** menu ticks single columns, which makes the view Custom for the session without changing the remembered preset. Filters are still not remembered.
- **Summary chips:** app count, Updates available, Known exploited, Overdue, Needs action (a failed or to-review step), Source problems; counted over apps that are not excluded, hidden at 0 unless on. A chip toggles its filter (replacing another filter on the same column) and lights up while it is on; "Showing 4 of 7" appears whenever filters limit the grid. Filters on columns the view hides still apply; the chips, "Showing x of y" and Clear filters show and remove them.

**Verified:** 526 Pester tests pass in Windows PowerShell 5.1 (6 new). Rendered Overview, Pipeline with the KEV chip on, and Security in dark; chip on/off, preset save and restore across a reopen, and the Columns menu (Custom, saved preset kept) checked live; the test `GridPreset` value was removed afterwards.

**Not verified:** a catalog with blocked scans, failed tests or source problems (the demo data has one Review scan only); clicking on a desktop session.

**Found for UI-3:** with no app selected the recipe box keeps the previous app's values (disabled). Pre-existing; to fix with the detail pane rework.

Committed as 7f2ad43.

### UI-3 notes

**Built 2026-12-05:**
- `Get-AUPAppDetailSections` builds the pane as sections of rows (Label, Value, Kind Text/Code/Path/Cve, Level Fail/Warn/Done); `Get-AUPAppDetailText` (Copy details) is built from the same sections, so the two never differ.
- Layout: title with **Copy details**; a subtitle (publisher · deployed -> latest · status · pipeline stage); the action buttons; then sections with a heading and rule and label / value rows. Values are borderless read-only text boxes (selectable), monospaced for ids, hashes, switches, detection and CPE, coloured by level. Paths have **Copy** and **Open** (File Explorer, with the file selected). CVEs: id linked to its NVD page, CVSS / severity / EPSS coloured by severity, **KEV** in bold red.
- Section order: **Last errors** (red, first), Version, CVEs, Download, Scan, Analysis, Package and publish, Testing, App (id, publisher, ConfigMgr name, lookup ids). A check error while another source still found the version is shown as an orange **Lookup notes** row under Version, not as a last error.
- Actions (`Get-AUPGuiAppActions`): Approve only when the analysis needs approval (not for MSI), highlighted while unapproved; Override only for a Blocked or Review scan, highlighted; Supersede and Promote only once published, Promote highlighted after a passed test that is not promoted yet. Disabled buttons show why on hover (also "Needs the Admin role." and "select only one").
- The recipe box is hidden with no app selected (it kept the previous app's values) and its header is no longer upper-case.
- **Bug fixed:** a single last error was shown as two letters ("C / h"), because a one-element list of pairs was unrolled; the errors are objects now. It was in the old text pane too.
- The "·" separator is built with `[char]0x00B7`: the module has no BOM, so Windows PowerShell 5.1 would misread a literal non-ASCII character.

**Verified:** 530 Pester tests pass in Windows PowerShell 5.1 (4 new). Rendered the demo catalog and a copy with injected problems (blocked scan, unapproved switches, failed test, broken Web source, download error), light and dark. Action enablement and highlight checked for each; Copy details and a path Copy checked through the clipboard; Operator sees Override disabled with "Needs the Admin role.".

**Not verified:** the Open button and NVD links (they start Explorer and the browser); clicking on a desktop session.

### UI-4 notes

**Built 2026-12-06:**
- **Sections:** a list on the left (`SettingsNav`) shows one section at a time: the setting groups in `$script:SettingGroups` order, each with a one-line description, then **Your keys** set apart at the end. Reload keeps the section you were on. `LockStaleMinutes` moved into Shared mode (it made Shared mode appear twice).
- **Labels:** every field has a `Label` ("Overdue after (days)"); the setting key is the tooltip of the label and the input, and validation errors name both ("Overdue after (days) (ReviewEveryDays) must be ..."). Help text sits under the input; inputs are sized by kind (numbers narrow, text 480 px). Inputs carry AutomationProperties Name and HelpText.
- **Unsaved changes:** `Get-AUPSettingsChanges` compares the form with the settings it was built from, ignoring spacing the save drops (list commas, JSON whitespace), so undoing an edit clears its mark. Changed labels turn accent and bold with a dot; their section shows a count; the tab header shows a dot; an orange badge next to Save settings shows the count, with the changed names as tooltip. **Reload**, **Change data folder** and closing the window ask before discarding.
- **Save writes only changed settings** onto the settings as they are on disk now, so someone else's change to another setting in shared mode is no longer overwritten with the old form value. The audit entry and log name the changed keys; with nothing changed nothing is written.
- **Your keys:** rows built from `$script:KeyFields` (GitHub token, NVD API key, SMTP password, BIOS password, New BIOS password) with help, a "Stored" / "Not stored" state and a per-key **Remove**. **Remove all my keys** asks about exactly the keys stored (it used to name two and remove three).
- **Bug fixed (per-user preferences):** `New-Item -Force` on an existing registry key recreates it empty, so switching the theme forgot the remembered data folder and grid view, picking a grid view (UI-2) forgot the theme and data folder, and changing the data folder forgot both. All three now use `Set-AUPUserPreference` (AUP.Shared), which creates the key only when missing.

**Verified:** 538 Pester tests (8 new); one run had the connectivity test's DNS lookup time out on this machine, and it passed on a re-run. Rendered light and dark on a copy of the demo data: section switching, marks after three edits and after undoing one, the discard prompt text, Save writing only the two changed settings while keeping an SMTP port saved on disk meanwhile, and the keys section with stored keys (stub).

**Not verified:** the discard prompts as dialogs and Save keys / Remove on a desktop session (modal dialogs and your real key store).

### UI-5 scope

Original items: shortcuts (F5 refresh, Ctrl+F filter box, Esc cancels a run after a confirm); AutomationProperties names on the command bar, menus, grids, filter box, chips, detail pane buttons and status bar; state never shown by colour alone (pipeline dots get a distinct glyph per state; badges, active chips and unsaved marks checked); theme toggle fix (the `Toggled` handler is wired before the starting `IsOn` is set, so a one-off `-Dark` saves Dark as the user's theme; set the state first, then wire the handler, with a test); 125% and 150% DPI renders; refreshed `docs/screenshots` and README.

**Added by the user (2026-12-06):**
- **Button colours:** buttons get a static, contrasting darker fill for the current theme (light and dark), not only a hover colour. The accent button (Check to Package) and highlighted detail pane actions stay distinguishable; disabled buttons stay visibly disabled; text contrast at least 4.5:1.
- **Banded rows:** the Applications grid **and** the Audit log grid get alternating row colours, like an Excel table style, from theme brushes so they follow light/dark. Selection, hover and the status cell colours must still read clearly on both bands.
- **Filter box tooltip:** a short hover text saying what the box does (narrows the grid to apps whose visible values contain the text, combined with the column filters, not case-sensitive) and how to use it (type part of a name, publisher, version or status; Clear filters or Esc empties it).
- **Help section** in Settings, below Your keys in the section list, with three parts in the right pane:
  - **Instructions:** a button that shows `AppUpdatePipeline\INSTRUCTIONS.md` (new, committed) inline. Rendered by a built-in Markdown-to-FlowDocument converter in AUP.Gui (headings, paragraphs, bold/italic, inline code, code blocks, bullet and numbered lists, tables, links, horizontal rules) using theme brushes; no new DLLs (user decision). Pester tests for the converter. INSTRUCTIONS.md gives short, clear explanations of every tab, section, button, menu, column, chip and setting group.
  - **FAQ:** a few example questions and answers, and a box to submit a question. Questions are appended to `questions.jsonl` in the data folder (user, time, text, status), with an audit entry; any role can submit; Admins see open questions in the Help pane and can mark them answered (user decision). Uses the shared lock like other data-folder writes.
  - **About:** app name, author, version and version date, read from one place in the code: **AppUpdatePipeline**, author **TSouth**, version **1.0**, date **2026-12-06** (user decision).

### UI-5 notes

**In progress (2026-12-06), not committed:** built and tested (553 Pester tests pass): flat filled buttons with theme brushes (AUP.Brushes.* in MainWindow.xaml, swapped by Set-AUPGuiThemeBrushes), banded rows and tinted headers in both grids, status colours as theme brushes (contrast >= 4.5:1, tested), pipeline step shapes, chip tick, AutomationProperties names, filter box tooltip (`$script:FilterBoxHelp`; [ and ] literal), F5 / Ctrl+F / Esc, theme toggle fix (start theme applied with -NoSave before the switch is wired), window fits the work area, Save-AUPGuiScreenshot -Dpi, Settings > Help (INSTRUCTIONS.md rendered by ConvertFrom-AUPMarkdown + ConvertTo-AUPGuiFlowDocument, FAQ, questions.jsonl via Add-AUPQuestion / Get-AUPQuestions / Set-AUPQuestionAnswered in AUP.Catalog, append-only with AppendData rights, no lock; roles Question=Viewer, AnswerQuestion=Admin; ACL commands give Viewers (RX,AD) on questions.jsonl), About from Get-AUPAppInfo (AUP.Core). Renders checked light/dark, problem catalog, 125%/150%.

Code committed as d12005a (2026-12-06) and pushed to origin/ui-refinement.

**Docs (2026-12-06, after d12005a):** `docs/screenshots` re-rendered offscreen from a copy of the demo catalog at 1440x900 (12 refreshed, new `help.png` and `instructions.png`; the approve-switches and override-scan dialogs are unchanged). The scratchpad path is shown as `C:\AUPDemo`. `running-stage` / `stage-finished` come from a real Scan run through the window; `catalog-in-use` from a second process holding the lock as "Check,Download (scheduled task)"; `viewer-role` from settings with AdminGroups/OperatorGroups set to the AUP-Test groups this account is not in. README GUI section: Settings > Help, theme, keyboard and accessibility bullets, and captions rewritten for the current layout.

**Not verified:** desktop check of Esc in the filter box (offscreen windows get no keyboard focus).

**Status:** Merged to main with PR #8 (2026-12-07).

### UI-6 notes

**Built 2026-12-06 on branch `ui-6-hub-tabs` (off `ui-refinement`, so PR #8 stays as it is). GUI only: the hubs, their scripts, stores and roles are unchanged.** Committed as b1a1a3b and merged to main with PR #9 (2026-12-07).
- **Tabs:** Applications, **Drivers**, **BIOS**, Settings, Audit log. Each hub tab has a command bar in the same groups as Applications, its own **Run on** (All / Selected; no filters), a summary line, a banded grid and a sectioned detail pane (`Update-AUPGuiDetailPanel -Panel`).
- **Actions** are entries of `$script:Actions` with `Script` (App, Drivers, Bios), `IdParameter` (`ModelId`, `ProfileId`), `Noun` and `NoForce`; `Invoke-AUPGuiAction` starts `Invoke-AUPDriverHub.ps1` or `Invoke-AUPBiosHub.ps1` in the same background job, with the same lock check, role gating (DriverImport/Check/Download for Operators, DriverPackage for Admins; BiosProfile/Simulate for Operators, BiosPackage/Password for Admins), confirmations and log.
  - Drivers: **Models** menu (Import from ConfigMgr, Add model... asking make, model and an optional system ID apart, because some model names start with the make: *Dell Pro 14 PC14255*), Check, Download (Force), Package... (confirm).
  - BIOS: Add profile... (profile JSON, or a `Get-BiosSettings.ps1` export: then name, settings to keep and ChangePassword are asked), Simulate, Package... (confirm), **Passwords** menu: Preview (`-WhatIf`), Set on collection... and Remove from collection... (confirm; needs `BiosPasswordCollection`).
- **Rows:** drivers show status (Update available, Up to date, No pack found, Check failed, Not checked) and a **Next step** (To check, To download, To package, Packaged, Download failed, Package failed, No pack for this model); BIOS profiles show Not packaged / Changed since packaged / Packaged. A failed step heads the detail pane; "no pack" is a note suggesting the system ID. The BIOS detail pane lists the settings and whether this user's BIOS keys are stored and the collection is set.
- The window reloads `drivers.json` and `bios.json` with the catalog (F5, after a run, and when another user changes any of the three files).
- INSTRUCTIONS.md (Drivers tab, BIOS tab, roles, F5, storage), README (two bullets, two screenshots `drivers-hub.png`, `bios-hub.png`), TODO.md item ticked.

**Verified:** 564 Pester tests pass in Windows PowerShell 5.1 (11 new: actions, parameters, Force and password switches, roles, tab order, driver and BIOS rows, summaries, detail sections, make parsing, a real drivers-hub run through `Start-AUPGuiJob`). Through the offscreen window on a copy of the demo data: a real **Check** of five models (Dell Latitude 5440, Dell Pro 14 PC14255, HP EliteBook 840 G10 / 8B41, Lenovo ThinkPad T14 Gen 4 / 21HD, and a made-up HP model) against the vendor catalogs, and a **Simulate** of the Dell baseline; the Dell Pro 14 found M84GJ A08, the pack of lab package `CHQ00026`. Confirmation texts for Package (drivers, BIOS) and Set/Remove passwords checked, and answering No starts nothing. Enablement checked for Viewer (only Refresh), Operator (Import, Check, Simulate; not Package or Passwords) and during a run (none). Rendered light and dark.

**Not run:** Download, Package and the password stages from the window (they download gigabytes or change ConfigMgr; they are the same hub stages already verified from the command line in phases 10 and 11). The file and input dialogs of Add model and Add profile need a desktop session.

## Risks and open items

- **Status latency.** ConfigMgr state messages are slow; test runs are asynchronous and can be resumed (15–60 minutes per cycle).
- **Test devices** need reachable clients. The lab VM pre-test needs WinRM enabled and an account with local admin.
- **EXE switch accuracy.** The confirmation gate plus testing catch wrong predictions.
- **No reputation scan.** Without VirusTotal (R7), malware detection rests on Authenticode, signer tracking, hash checks against winget manifests, and your endpoint protection on the packaging machine and the test devices.
- **SSH key management.** SSH lab VMs need a key pair per operator, with the public key in the VM's `administrators_authorized_keys`. The private key stays in the operator's profile, never on the shared catalog.
- **NVD rate limits.** 6 seconds between requests without a key; get a free NVD key.
- **Shared mode.** Two people saving at once is prevented with a lock file. DPAPI secrets are per user, so keys live in each user's profile, not on the share.
- **BIOS passwords** (later phase) need a secret store and redacted logs.
- **Intune upload** needs outbound access to `*.blob.core.windows.net` as well as Graph.
- **MahApps DLLs** are .NET Framework builds, which ties the GUI to Windows PowerShell 5.1 (consistent with the runtime decision).
- **Licensing.** Ported app-packager code and the MahApps, ControlzEx and Behaviors DLLs keep their MIT notices in `THIRD-PARTY-NOTICES.md`. PSADT is LGPL-3.0: its files are used unmodified and referenced, not merged into our code. Nothing is copied from mecm-packaging-manager.
- **Encoding.** Files stay ASCII, or UTF-8 with BOM, for Windows PowerShell 5.1.

## Open questions

All rev 2 and rev 3 questions are answered: R1–R6 approved, R7 not approved, fleet is Dell, HP and Lenovo (Lenovo added to the drivers hub), WinRM is the lab VM default, WSUS and script signing stay out, and there is no VirusTotal Premium.

The phase 3 confirmations are answered in rev 4 (below).

## Environment settings (rev 4)

Every value here is a setting in `settings.json` and in the GUI Settings view, so the tool can be pointed at another site, share or naming scheme without code changes. The code ships with the generic defaults; the values for this environment go into this machine's `settings.json`. All of them were checked read-only on 2026-12-04.

| Setting | Generic default | This environment | Checked |
|---|---|---|---|
| `SiteCode` / `SiteServer` | blank | `CHQ` / `cm1.corp.contoso.com` | Already saved by the phase 1 ConfigMgr import |
| `ContentShare` (UNC that ConfigMgr reads) | blank | `\\gw1\Sources` | Share exists; maps to `C:\Sources` on GW1 (this machine) |
| `ContentLocalPath` (optional: local path of the same share, used for faster copies when the tool runs on the share host) | blank | `C:\Sources` | Exists. The tool uses it only when it runs on GW1, and ConfigMgr is always given the UNC path. |
| `ContentFolderPattern` | `Applications\{Publisher}\{Name}\{Version}_{Arch}` | same | Example: `\\gw1\Sources\Applications\Igor Pavlov\7-Zip\26.06_x64`. One folder per version, so older content stays for rollback. |
| `DistributionPointGroup` | blank | `Corp DPs` | Exists, 1 member |
| `TestCollection` | blank | `ZZTest - Apps Pilot` (CHQ0005C) | Exists, 1 device |
| `PromoteCollection` | blank | `ZZTest - Apps Prod` (CHQ0005D) | Exists, **0 devices** for now. "ZZTest - OSD" is not used. |
| `AppNameTemplate` | `{Name} {Arch} {Version}` | same | Example: `7-Zip x64 26.06`. `{Name}` is the original name with any version in it removed, so `WinSCP 6.3.4` at 6.7.1 becomes `WinSCP x64 6.7.1`. |
| `SupersedenceMode` | `Manual` (choices: `Manual`, `Automatic`) | `Manual` | Never automatic here; the operator supersedes per app |

Share permissions on `Sources` checked: the site server account `CORP\CM1$` has Full on the share and FullControl on `C:\Sources`, so ConfigMgr can read content for distribution. Existing ZZTest apps keep their content on `\\CM1.corp.contoso.com\Sources`, and new apps from this tool use `\\gw1\Sources`. The GUI's **Test connection** repeats these checks for whatever values are set.
