# ApplicationUpdateChecker
Scans currently deployed SCCM apps via direct connection or csv, checks for updates from various sources, creates report

Setting it up on a new PC: follow [INSTALL.md](INSTALL.md) (requirements, prerequisites, first settings and first run).

## Scripts

| Script | Purpose |
|---|---|
| `Get-AppVersions1.ps1` | Reads apps from a CSV or ConfigMgr, looks up the latest version from Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub or Scoop, and writes CSV and HTML reports |
| `Save-AppInstallers.ps1` | Downloads the installers listed in an `UpdatesRequired_*.csv` and verifies their SHA256 |

Run `Get-Help .\Get-AppVersions1.ps1 -Full` for parameters and examples.

## AppUpdatePipeline

Both scripts are thin wrappers over the modules in `AppUpdatePipeline\Modules`. These modules are the base of an end-to-end check, download, package and test tool. See [AppUpdatePipeline/PLAN.md](AppUpdatePipeline/PLAN.md) for the design, and [AppUpdatePipeline/OPERATIONS.md](AppUpdatePipeline/OPERATIONS.md) for running it in production: prerequisites, network access, retries and resuming, logs, recovery and rollback. [SECURITY.md](SECURITY.md) is for security reviews: network activity, accounts, secrets, third-party components and integrity checks.

| Module | Contents |
|---|---|
| `AUP.Core` | Logging, version comparison, name matching, GitHub headers, PSGallery module install |
| `AUP.Sources` | The 8 version sources, automatic WinGet/Evergreen/Chocolatey ID lookup, per-row check and report |
| `AUP.Download` | winget manifest parsing and installer selection, downloads with hash and web-page checks, winget download fallback |
| `AUP.ConfigMgr` | ConfigMgr site connection, deployed-application list, content copy, application publishing, supersedence, site checks |
| `AUP.Security` | Scan stage: Authenticode signature, signer tracking, Pass/Review/Blocked verdicts |
| `AUP.Analysis` | Analyze stage: installer type, PE and MSI metadata, 7-Zip payloads, silent switches, detection |
| `AUP.Package` | Package stage: plain msiexec wrappers, PSAppDeployToolkit 4 packages, detection scripts, icons, stage manifests, dry check |
| `AUP.Test` | Lab-VM install/uninstall tests over WinRM or SSH, and the ConfigMgr client channel for test deployments |
| `AUP.Vulnerability` | CVE lookups: NVD with local version-range evaluation, CVEDB fallback, EPSS, CISA KEV, CPE seed data, cache |
| `AUP.Drivers` | Drivers hub: Dell, HP and Lenovo driver pack catalogs, model tracking, verified downloads, extraction, ConfigMgr driver packages |
| `AUP.Bios` | BIOS hub: Dell, HP and Lenovo BIOS profiles, task sequence packages, masked password variables |
| `AUP.Notify` | Optional reminders: overdue and known-exploited digest mail through an SMTP relay, daily scheduled task |
| `AUP.Shared` | Shared mode: catalog lock with heartbeat, AD-group roles, NTFS ACL commands, per-user DPAPI keys, per-user data folder |
| `AUP.Gui` | The MahApps.Metro window: catalog grid, details and recipes, settings, audit log, background stage runs |
| `AUP.Catalog` | The persistent app catalog, settings, audit log, and the catalog-driven stages |

### Window

```powershell
.\AppUpdatePipeline\Start-AppUpdatePipeline.ps1            # or -DataPath \\server\AUP\Data, -Dark
```

- **Applications tab:** the catalog grid shows each app by name with a plain-language status ("Update available", "Source broken"), KEV and Overdue badges, and a **Pipeline** column: seven dots (Download, Scan, Approve, Package, Publish, Test, Promote) and what comes next or what is stuck ("To package", "Scan blocked", "Needs approval"). **View** switches between column sets (Overview, Security, Pipeline, All; remembered for you), and **Columns** shows or hides single columns. The chips above the grid count updates, known-exploited and overdue apps, apps that need action and source problems; click one to filter to it. The detail pane shows everything known about the selected app in sections (errors first, then Version, CVEs, Download, Scan, Analysis, Package and publish, Testing, App): CVE ids link to NVD, paths have **Copy** and **Open** buttons, values can be selected, and **Copy details** copies it all as text, e.g. for a change request. Its action buttons (Approve switches, Override scan, Supersede, Promote) are enabled only when they apply, say why on hover, and the one the app is waiting for is highlighted. The app's recipe (format, switches, uninstall, processes to close) can be edited below.
- **Command bar:** grouped by workflow. **Catalog** (menu): import, export and reminders. **Prepare**: Check, CVE check, **Check to Package**, and a **Single steps** menu (Download, Scan, Analyze, Package). **Deliver**: Lab test, Publish, Test. The actions for the selected app (Approve switches, Override scan, Supersede, Promote) are at the top of the detail pane. Every action runs the same stages as the CLI in the background and can be cancelled. **Run on** limits a run to all apps, the selected apps or the apps the filters show.
- **Status bar and log:** the status bar shows the running stage and its per-app progress ("Download: 3 of 7: PuTTY"). The log opens by itself when a run starts; **Show log** / **Hide log** toggles it.
- **Confirmation:** Lab test, Publish, Test and Promote ask before changing ConfigMgr or lab machines. Approve shows the switches, uninstall and detection being approved.
- **Settings tab:** one section at a time (General, Folders, ConfigMgr, Testing, Shared mode, Reminders, CVE, Drivers hub, BIOS hub, Your keys, Help), picked from a list on the left. Settings have plain names, with the setting key as a tooltip, help text and validation. Changed settings are marked, with a count next to **Save settings**, and you are asked before unsaved changes are discarded. Save writes only the settings you changed, so a change someone else saved to another setting is kept. **Your keys** holds the GitHub token, NVD API key, SMTP password and the two BIOS passwords, each with its own **Remove**. There are also **Test ConfigMgr connection** and **Test internet access** buttons.
- **Help:** under Settings > Help. **Open instructions** shows `AppUpdatePipeline\INSTRUCTIONS.md` (a guide to every part of the window) inside the window, with working links between sections. The **FAQ** answers common questions. **Ask a question** saves a question with your name and the time to `questions.jsonl` in the data folder, where everyone using that folder can read it and an Admin can mark it answered. **About** shows the version.
- **Drivers tab:** the drivers hub's models (`drivers.json`) with their status, the latest pack and the next step (To download, To package, Packaged). **Models** imports them from ConfigMgr hardware inventory or adds one by make, model and system ID; **Check**, **Download** and **Package...** run `Invoke-AUPDriverHub.ps1` in the background like the app stages, on all models or the selected ones. The detail pane shows the model, the latest pack, the download and the package.
- **BIOS tab:** the BIOS hub's profiles (`bios.json`) with vendor, version, settings and package status. **Add profile...** takes a profile JSON or a `Get-BiosSettings.ps1` export; **Simulate** shows what each profile would set without touching a BIOS and proves no password reaches the output; **Package...** builds and publishes the packages; **Passwords** previews, sets or removes the masked collection variables with your stored BIOS passwords. The detail pane lists the settings and says whether your BIOS passwords are stored and the collection is set. Both tabs follow the same roles as the command line.
- **Audit log tab:** the latest 1,000 audit entries.
- **Theme:** light or dark, remembered per user. Buttons, banded grid rows and status colours follow the theme, with readable contrast in both.
- **Keyboard and accessibility:** **F5** refreshes (catalog, models and profiles), **Ctrl+F** goes to the filter box, **Esc** empties the filter box or, outside it, cancels the running stage (after asking). Every control has a name for screen readers, and nothing is shown by colour alone: statuses are words, pipeline steps have different shapes, an active chip has a tick and changed settings have a dot.

The window runs in Windows PowerShell 5.1. Started from PowerShell 7, it restarts itself in `powershell.exe -STA`. It uses the MahApps.Metro, ControlzEx and Xaml.Behaviors DLLs in `AppUpdatePipeline\Lib`.

#### Screenshots

These come from a demo catalog of seven real apps, run through Check, CVE check, Download, Scan, Analyze and Package with live data, on 2026-12-04; the window was captured again on 2026-12-06 for the current layout. Nothing was published to ConfigMgr, so the Published, Lab, Test and Promoted columns are empty and every app is at "To publish". The Drivers and BIOS tabs come from five real models checked against the vendor catalogs and the three example BIOS profiles, on 2026-12-06; their packages are the lab packages made in phases 10 and 11.

**The catalog.** The Overview shows each app's deployed and latest version, status, the highest CVSS score, a KEV badge when a CVE is known to be exploited, and the Pipeline dots with the next step. The chips count updates, known-exploited apps and apps that need action. The unsigned 7-Zip MSI is held at *Scan: review* (a triangle, not a dot), and the detail pane highlights **Override scan...**, the action it is waiting for.

![Applications tab, Overview: seven apps with status, pipeline dots, CVSS and KEV badges, 7-Zip selected and waiting for a scan override](docs/screenshots/applications.png)

**CVEs for an app.** The Security view adds the CVE and Fixed counts. The detail pane shows the CVEs in the deployed version, how many the update fixes, the one on CISA's Known Exploited Vulnerabilities list, and the CPE; each CVE id links to NVD.

![Security view and the details of 7-Zip: 15 CVEs in 23.01, all fixed by 26.06, one known exploited](docs/screenshots/app-details.png)

**Scan, analysis and package.** Further down, the detail pane shows the scan verdict and signer, the installer type, the silent switches and their source, detection, who approved them, and the package built, with **Copy** and **Open** for its folder. The recipe box at the end of the pane overrides anything the analysis got wrong.

![Details of Firefox: signed installer, NSIS inside a self-extractor, approved switches, PSADT package with Copy and Open](docs/screenshots/app-package.png)

**Further along the pipeline.** The Pipeline view lists a column per stage: download, scan, installer, approval, package and format, then publishing, lab test, collection test and promotion.

![Pipeline view scrolled right to the Scan, Installer, Approval, Packaged, Format, Published, Lab, Test and Promoted columns](docs/screenshots/pipeline-columns.png)

**Approving switches.** EXE installers wait until someone confirms the install and uninstall switches and the detection. The approval is recorded with the user's name.

![Approve switches dialog for Git 2.56.1 showing InnoSetup arguments, uninstall and detection](docs/screenshots/approve-switches.png)

**Overriding a scan.** A Review or Blocked installer goes on only after someone records why it is acceptable. The override applies to that file's SHA256 only.

![Override scan dialog for 7-Zip, whose installer is not signed, asking for a reason](docs/screenshots/override-scan.png)

**Running a stage.** Stages run in the background with live output, and can be cancelled. The status bar shows per-app progress, the log opens by itself, and the buttons wait until the run ends.

![Scan running: buttons disabled, progress bar at Scan 4 of 7: Mozilla Firefox, log streaming per-app results](docs/screenshots/running-stage.png)

![Scan done: one Review and six Pass, with the time taken](docs/screenshots/stage-finished.png)

**Shared mode: the catalog is in use.** When another run holds the catalog (here a scheduled task), the status bar names the user, the computer and the stages, and the window refuses to start a second write.

![Status bar showing the catalog in use by a scheduled Check and Download, and the refused Download in the log](docs/screenshots/catalog-in-use.png)

**Shared mode: Viewer role.** Someone in neither the Admin nor the Operator group sees everything but can only export.

![The window for a Viewer: every stage and app action disabled; the Catalog menu holds only Export CSV](docs/screenshots/viewer-role.png)

**Settings.** One section at a time, picked on the left, each setting with a plain name and help text. Each user's own keys (under **Your keys**) are encrypted with DPAPI and never stored on the share.

![Settings tab showing the General section](docs/screenshots/settings.png)

![Settings tab showing the Drivers hub section](docs/screenshots/settings-hubs.png)

**Help.** Settings > Help has the FAQ, the questions people have asked with their answers, and About. **Open instructions** shows the full guide inside the window.

![Help section: FAQ, Ask a question, submitted questions and About](docs/screenshots/help.png)

![The instructions guide shown in the window, with its contents linked to each section](docs/screenshots/instructions.png)

**Audit log.** Every change is listed with time, user, action, app and detail. The entries include approvals and the Git scan override, with its reason.

![Audit log with check, package, switch confirmation and scan override entries](docs/screenshots/audit-log.png)

**Drivers tab.** Five models checked against the Dell, HP and Lenovo catalogs through the window. The Dell Pro 14 is up to date with the package made in the lab; the made-up HP model has no pack, which the detail pane explains.

![Drivers tab: five models with status, next step, latest pack and release date, the Dell Pro 14 packaged, and the Check log](docs/screenshots/drivers-hub.png)

**BIOS tab.** The three example profiles, each packaged in the lab. The detail pane lists the Dell profile's settings, its package with the signed cctk.exe version, and the password variables.

![BIOS tab: Dell, HP and Lenovo baseline profiles, all packaged, with the Dell profile's details](docs/screenshots/bios-hub.png)

**Dark theme.** Remembered per user.

![Applications tab in the dark theme](docs/screenshots/applications-dark.png)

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

The data folder is `AppUpdatePipeline\Data` (git-ignored), or `-DataPath`, or `$env:AUP_DATA`. It holds `catalog.json` (plus `catalog.json.bak`), `settings.json` (defaults for every parameter, and the ConfigMgr site after the first `-FromSccm`), `audit.jsonl`, `Downloads\`, `Packages\` and `Reports\`.

### Scan, analyze and package

```powershell
# Check signatures, work out switches and detection, and build packages for downloaded updates
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Scan, Analyze, Package, Status
# EXE installers wait until an operator confirms the analysed switches, uninstall and detection
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Approve, Package -AppName winmerge
# Accept an installer the scan blocked (changed signer, bad signature) after checking it
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Override, Package -AppName 7-zip -Reason 'Unsigned upstream; hash matches the winget manifest'
```

- **Scan:** a valid signature from the app's trusted signer passes; the first valid signer seen becomes the trusted one. A changed signer or an invalid signature is **Blocked** until overridden. An unsigned installer is marked **Review** and still packaged.
- **Analyze:** MSI, NSIS, Inno Setup, InstallShield, WiX Burn, Advanced Installer, BitRock, Squirrel, and 7-Zip/WinRAR self-extractors (unpacked with 7-Zip). Switches come from the winget manifest when the download came from it, otherwise from the switch database.
- **Package:** each package lands in `Packages\<App>_<Version>_<Arch>` with `Files\`, `Detect-Application.ps1`, `stage-manifest.json` and `icon.png`. MSI installers get plain `install.cmd`/`uninstall.cmd` wrappers. EXE installers, and apps with processes to close or extra steps, get a PSAppDeployToolkit 4 package (`Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent`). Every package is dry-checked, and PSADT scripts are checked against the toolkit bundled in the package. Nothing is installed.
- **Recipes:** per-app overrides (`Format` Auto/Plain/PSADT/PSADTNoConfig, `InstallArgs`, `UninstallArgs`, `UninstallCommand`, `CloseProcesses`, `Transforms`, plus pre/post steps and detection) are set with `Set-AUPAppRecipe`, or through the Export/Import CSV columns. `PSADTNoConfig` (shown as PSADT (no-config)) uses PSAppDeployToolkit's Zero-Config MSI mode; `Transforms` lists MSI transforms (.mst) that every format applies.

### Publish to ConfigMgr

```powershell
# Check the ConfigMgr settings (site, share, DP group, collections), then publish new packages
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage TestSite, Publish, Status
# Supersede the previous version of one app (never automatic unless SupersedenceMode is Automatic)
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Supersede -AppName 7-zip -UninstallPrevious
```

Publishing copies the package to `ContentShare` in the folder from `ContentFolderPattern` and checks every file's SHA256. It then creates the application, named by `AppNameTemplate`. A Plain MSI package gets a **Windows Installer** deployment type, like importing the MSI in the console: the content is the package's `Files\` folder (the MSI and any transforms), with `msiexec /i ... /qn /norestart` (plus transforms and a verbose log in `%WINDIR%\Temp`), uninstall and repair (`/fomus`) by product code, product code detection, and Windows Installer source management. Every other package (PSADT, or Plain for an EXE) gets a Script deployment type: System context, hidden, with detection by MSI product code or by the package's `Detect-Application.ps1`. Set `MsiDeploymentType` to `Script` to publish Plain MSI packages as a Script deployment type running `install.cmd`, as before; packages already in ConfigMgr are not changed either way. Finally the content is distributed to `DistributionPointGroup`. An existing application with the same name is never changed. Set the site values in `settings.json` in the data folder:

| Setting | Example |
|---|---|
| `SiteCode`, `SiteServer` | `PS1`, `cm01.contoso.local` |
| `ContentShare` (UNC given to ConfigMgr) | `\\server\Sources` |
| `ContentLocalPath` (optional, faster copies on the share host) | `C:\Sources` |
| `ContentFolderPattern` | `Applications\{Publisher}\{Name}\{Version}_{Arch}` |
| `DistributionPointGroup` | `All DPs` |
| `TestCollection`, `PromoteCollection` | used by the test and promote stages |
| `AppNameTemplate` | `{Name} {Arch} {Version}` (e.g. `7-Zip x64 26.06`) |
| `SupersedenceMode` | `Manual` (default) or `Automatic` |
| `MsiDeploymentType` | `WindowsInstaller` (default): Plain MSI packages become a Windows Installer deployment type. `Script`: they run `install.cmd` in a Script deployment type |
| `CMApplicationFolder` (optional console folder under Application) | `AppUpdatePipeline` |
| `EstimatedRuntimeMins`, `MaximumRuntimeMins` | `15`, `60` |

### Test and promote

```powershell
# Pre-test on lab VMs (install, detect, uninstall, detect), then test on the test collection
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage LabTest, Publish, Test, Status
# A test still running after TestWaitMinutes is picked up by the next run
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Test
# Deploy a tested app to the promote collection
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Promote -AppName putty
```

- **LabTest** copies the package to each lab VM in `LabVms` and runs it the way ConfigMgr would: it checks the app isn't already there, installs (exit codes 0, 3010 and 1641 pass), detects, uninstalls and detects again. The VM is left as it was.
  - Transports: WinRM (the default), or SSH with the built-in `ssh.exe`/`scp.exe` and key-based login only. An entry looks like `{ "Name": "CLIENT1", "Transport": "WinRM" }`, or `{ "Name": "VM2", "Transport": "SSH", "User": "CORP\\op", "KeyFile": "~\\.ssh\\aup_lab_ed25519" }`.
- **Test** deploys the published application Required to `TestCollection` and waits until every device has installed it. It then deploys an uninstall and waits until the app is gone, then removes the test deployments.
  - Device results come from the client itself over WinRM when it answers (`UseClientChannel`), otherwise from the site's deployment status.
  - Any device error fails the test, and so does a phase that runs longer than `TestPhaseTimeoutMinutes`.
- **Promote** deploys only apps whose test passed at the published version, to `PromoteCollection`, as `PromotePurpose` (`Available` by default).

### CVE lookups

```powershell
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Check, Cve, Status
```

- **What it reports:** for each app, the CVEs that affect the **deployed** version and the **latest** version, so you can see how many the update fixes. It also shows the highest CVSS, the highest EPSS (exploit probability) and whether any CVE is on CISA's **Known Exploited Vulnerabilities** list.
- **Sources:** NVD's CVE API 2.0, with the affected-version ranges evaluated locally. Shodan's CVEDB is the fallback, plus api.first.org for EPSS and cisa.gov for KEV. Answers are cached in `<data folder>\Cache` for `CveCacheHours`.
- **CPE names:** each app needs a CPE name such as `cpe:2.3:a:7-zip:7-zip:*:*:*:*:*:*:*:*`.
  - It is filled in automatically from bundled seed data (295 names from app-packager) when the app name matches.
  - It can also be set with `Set-AUPCatalogApp -Cpe`, the `Cpe` CSV column, or the CPE box in the window.
- **Speed:** without a key NVD allows about one request every 6 seconds. A free NVD API key, stored with `Set-AUPSecret NVD_API_KEY` or under **Your keys**, makes it about ten times faster.
- **Output:** the stage writes `CveReport_<timestamp>.csv`. The Status table and the window show CVEs, Max CVSS, KEV and Fixed.

### Reminders (optional)

```powershell
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Remind -ReminderPreview .\reminder.html   # look before sending
.\AppUpdatePipeline\Invoke-AppUpdatePipeline.ps1 -Stage Check, Cve, Remind
Register-AUPReminderTask -DataPath \\server\AUP\Data -Credential (Get-Credential CORP\svc-aup) -At 06:00 -WhatIf
```

- **What it sends:** one digest mail to `ReminderTo` through `SmtpServer`, listing apps whose update has been pending for their review period (`ReviewEveryDays`). With `ReminderIncludeKev`, apps whose deployed version has a known exploited CVE are listed at once.
- **How often:** each app is listed at most once per review period, and a new latest version starts a new period.
- **Never blocks other stages:**
  - With no `SmtpServer` the stage is skipped with a log line.
  - An unreachable relay is a warning, and the apps are not marked, so the next run tries again.
- **Relay login:** for a relay that needs one, set `SmtpUser`. The password is the running account's `SMTP_PASSWORD` key, stored with `Set-AUPSecret` or under **Your keys**.
- **Scheduled run:** `Register-AUPReminderTask` registers a daily Windows scheduled task (Check, Cve, Remind) running as a service account. It supports `-WhatIf`.

### Drivers hub (Dell, HP, Lenovo)

```powershell
# Track the models in ConfigMgr inventory (or add one: -Make Dell -Model 'Latitude 5440')
.\AppUpdatePipeline\Invoke-AUPDriverHub.ps1 -Stage Import, Check, Status -FromSccm
# Download and publish the packs of models with a new pack
.\AppUpdatePipeline\Invoke-AUPDriverHub.ps1 -Stage Download, Package, Status
```

- **Models:** tracked in `drivers.json` in the data folder, with the same lock, roles and no-lost-edit saves as the catalog.
- **Check:** finds each model's current driver pack in the vendor catalogs without downloading the pack, for `DriverOs`/`DriverOsRelease`. The catalogs are Dell `DriverPackCatalog.cab` and HP `HPClientDriverPackCatalog.cab` (both must be validly signed by the vendor) and Lenovo `catalogv2.xml`.
  - Models are matched by Dell system ID, HP board ID or Lenovo machine type when known, else by name.
  - A model shows **UpdateAvailable** when the newest pack is not the one packaged.
- **Download:** checks the vendor hash (MD5 for Dell, SHA256 for HP and Lenovo) and requires a valid Authenticode signature from the vendor.
- **Package:** extracts the pack with the vendor's extract-only switch into a temp folder, then copies it to `DriverSourceShare`. Then, depending on `DriverPackageMode`:
  - `DriverPackage` imports the drivers, under a "<Make> <Model> <Os>" category, into a new driver package in `DriverPackageShare`.
  - `Package` creates a standard package for DISM in a task sequence.
  - Either way it is distributed to `DistributionPointGroup`. Each pack version becomes its own package, so the previous one stays until you retire it.
- **Roles:** Status is for Viewers; Import, Check and Download for Operators; Package for Admins.

### BIOS hub (Dell, HP, Lenovo)

```powershell
# Store your BIOS passwords once (per user, DPAPI)
Set-AUPSecret -Name BIOS_PASSWORD -Value (Read-Host -AsSecureString 'Current BIOS password')
Set-AUPSecret -Name BIOS_NEW_PASSWORD -Value (Read-Host -AsSecureString 'New BIOS password')
# Add a profile, see what it would do, package it and give a collection the passwords
.\AppUpdatePipeline\Invoke-AUPBiosHub.ps1 -Stage Profile, Simulate -ProfilePath .\AppUpdatePipeline\Modules\AUP.Bios\Examples\dell-baseline.json
.\AppUpdatePipeline\Invoke-AUPBiosHub.ps1 -Stage Package, Status
.\AppUpdatePipeline\Invoke-AUPBiosHub.ps1 -Stage Password -Collection 'BIOS - Dell pilot' -WhatIf
```

- **Profiles:** kept in `bios.json`. Each has a vendor, a list of settings and whether it sets the BIOS password. Build one from a reference device with `Get-BiosSettings.ps1` and `-Include`.
- **Packages:** one ConfigMgr package per profile version, holding `Apply-BiosSettings.ps1`, `Clear-BiosPassword.ps1`, `Get-BiosSettings.ps1` and `profile.json`. Use them in a task sequence "Run PowerShell Script" step, followed by a restart.
  - **Dell:** the package also holds `cctk.exe` from Dell Command | Configure, downloaded from Dell with its hash and signature checked.
  - **HP and Lenovo:** the scripts use the BIOS WMI built into the firmware, so nothing extra is needed on clients.
  - On another vendor's device the scripts do nothing.
- **Passwords:** never in packages, profiles or logs. They reach devices only as masked collection variables `AUPBiosPassword` / `AUPBiosNewPassword`. Packages are scanned for your stored passwords before publishing, and client logs are redacted.
- **Roles:** Status for Viewers; Profile and Simulate for Operators; Package and Password for Admins.

### Shared mode (several people, one catalog)

Put the data folder on a file share and point everyone at it with `-DataPath \\server\AUP\Data`, `$env:AUP_DATA`, `Set-AUPDefaultDataPath`, or **Change data folder** in the window.

- **Lock:** a run that changes the catalog holds `catalog.lock`, which records the owner, machine, run and a heartbeat. Anyone else is told who holds it, and quick edits in the window (recipe, settings) take it briefly. A lock whose run died stops beating and is taken over after `LockStaleMinutes`. Admins can use `-BreakLock`.
- **No lost edits:** a save never overwrites a `catalog.json` that changed on disk since it was loaded; it asks to reload instead. The window reloads by itself when someone else's run changes the catalog.
- **Roles:** set `AdminGroups` and `OperatorGroups` to AD groups.
  - Viewers can view and export.
  - Operators can also import, check, download, scan, analyze, package, lab-test, test and edit recipes.
  - Admins can also approve, override, publish, supersede, promote and change settings.
  - With no groups set, everyone is Admin.
  - Group membership comes from the user's Windows token, so nested groups count.
- **NTFS is the real enforcement:** a desktop tool cannot stop someone editing a file they can write. `Get-AUPDataFolderAclCommands` prints reviewable `icacls` commands, including a backup and a rollback, that give Admins and Operators Modify, Viewers Read, and make `settings.json` Admin-only.
- **Keys:** `GITHUB_TOKEN`, `NVD_API_KEY`, `SMTP_PASSWORD`, `BIOS_PASSWORD` and `BIOS_NEW_PASSWORD` are stored per user with `Set-AUPSecret`, or under **Your keys** in the window. They are encrypted with DPAPI in the user's profile and are never on the share.

PSADT packages need the PSAppDeployToolkit 4 module, which is installed from PSGallery when missing. Self-extracting installers need 7-Zip. Third-party notices are in [AppUpdatePipeline/THIRD-PARTY-NOTICES.md](AppUpdatePipeline/THIRD-PARTY-NOTICES.md).

### Tests

The tests use Pester 3.4, which ships with Windows PowerShell 5.1. Run them in `powershell.exe`, not PowerShell 7:

```powershell
powershell.exe -NoProfile -Command "Invoke-Pester -Path .\AppUpdatePipeline\Tests"
```
