# AppUpdatePipeline instructions

AppUpdatePipeline keeps a catalog of the applications you deploy with Configuration Manager. It finds newer versions, checks them for CVEs, downloads, scans and packages the installers, publishes them to ConfigMgr, tests them on a test collection and promotes them to production. This guide explains each part of the window. Open it any time from **Settings > Help > Open instructions**.

The window never does the work itself: every button runs `Invoke-AppUpdatePipeline.ps1` in the background with the same stages as the command line, so the GUI and scripts give the same results.

## Contents

- [The usual workflow](#the-usual-workflow)
- [Applications tab](#applications-tab)
  - [Command bar](#command-bar)
  - [Run on, Force and filters](#run-on-force-and-filters)
  - [Summary chips](#summary-chips)
  - [The grid](#the-grid)
  - [Detail pane](#detail-pane)
  - [Recipe box](#recipe-box)
- [Drivers tab](#drivers-tab)
- [BIOS tab](#bios-tab)
- [Status bar and log](#status-bar-and-log)
- [Settings tab](#settings-tab)
- [Help](#help)
- [Audit log tab](#audit-log-tab)
- [Roles](#roles)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Accessibility](#accessibility)
- [Where things are stored](#where-things-are-stored)

## The usual workflow

1. **Import** the apps once: **Catalog > Import from ConfigMgr**, or **Catalog > Import CSV**. Imports add apps; they never remove any.
2. **Check to Package**: finds the latest versions, downloads, scans, analyses and packages the apps with an update.
3. **Review** what needs attention: the **Needs action** chip lists apps whose scan must be reviewed or whose switches must be approved. Select an app and use the buttons in the detail pane.
4. **Lab test** (optional): installs and uninstalls each package on the lab VMs.
5. **Publish**: creates the applications in ConfigMgr and distributes the content.
6. **Test**: deploys them as Required to the test collection, waits for the results and uninstalls them again.
7. **Promote**: deploys the tested apps to the promote collection.
8. **CVE check** and **Send reminders** keep track of what is exploited or overdue.

Lab test, Publish, Test and Promote always ask for confirmation before changing ConfigMgr or a machine.

## Applications tab

### Command bar

| Control | What it does |
|---|---|
| **Catalog** (menu) | **Import CSV...** merges apps from a CSV (the input CSV, MappedImport, an UpdateStatus report or an Export CSV). **Import from ConfigMgr** merges the deployed applications of the site in Settings. **Export CSV...** writes the catalog as an editable CSV. **Send reminders...** mails the digest of overdue and known-exploited apps. |
| **Check** | Looks up the latest version of each app in the version sources (Evergreen, Nevergreen, WinGet, Chocolatey, GitHub, Scoop and your Web sources). |
| **CVE check** | Looks up the CVEs of the deployed and latest versions (NVD), their EPSS score and whether they are known exploited (CISA KEV). |
| **Check to Package** | Check, Download, Scan, Analyze and Package in one run. The usual button. |
| **Single steps** (menu) | Runs one step on its own: **Download** the installers, **Scan** them (Authenticode signature and signer), **Analyze** them (installer type, silent switches, uninstall and detection), **Package** them. |
| **Lab test...** | Installs and uninstalls the packages on the lab VMs from Settings > Testing. |
| **Publish...** | Creates the applications in ConfigMgr, copies the content to the content share and distributes it to the DP group. |
| **Test...** | Deploys the published applications as Required to the test collection, then uninstalls them again. A test still running continues at the next Test run. |
| **Refresh** | Reloads the catalog from the data folder (F5). The window also reloads by itself when someone else changes the catalog. |

### Run on, Force and filters

- **Run on** chooses which apps a stage button works on: **All apps**, the **Selected apps**, or the **Visible apps** that the filters leave. Up-to-date apps are skipped either way.
- **Force** downloads, packages or publishes again even when that was already done.
- **Filter apps** (the box) shows only the apps whose name, id, publisher, status or pipeline step contains the text you type. It is not case-sensitive, and `*` and `?` work as wildcards. Examples: `fire` finds Firefox, `to publish` finds the apps waiting for Publish. **Esc** or the **x** empties the box; **Ctrl+F** jumps to it.
- **Column filters**: click the funnel in a column header to pick the values to show, like an Excel filter. Number columns also have *at least* and *at most* boxes. A filtered column shows its funnel solid.
- **Clear filters** removes the filter text and every column filter.
- **Show excluded** also lists the excluded apps. **Exclude selected...** excludes the selected apps, or includes them again when all of them are excluded. An excluded app stays in the catalog, but every stage skips it and imports do not add it again.
- **View** picks a set of columns: **Overview**, **Security** (CVEs), **Pipeline** (every step) or **All**. The view is remembered for you. **Columns** shows or hides single columns.

### Summary chips

The row under the filters counts what needs attention, over the apps that are not excluded. Click a chip to show only those apps; click it again to show all. An active chip is filled and starts with a tick. "Showing 4 of 7" appears whenever filters limit the grid.

| Chip | Apps it shows |
|---|---|
| **Updates available** | A newer version than the deployed one was found. |
| **Known exploited** | The deployed version has a CVE in the CISA KEV catalog. Update these first. |
| **Overdue** | The update has waited longer than *Overdue after (days)* in Settings > General. |
| **Needs action** | A step is stuck: the scan is blocked or must be reviewed, the switches must be approved, or a test failed. |
| **Source problems** | The latest version could not be found: no source, a broken Web source, or an unknown version. |

### The grid

Rows alternate in colour so long lists are easier to follow. Select a row to see the app in the detail pane; Ctrl+click or Shift+click selects several.

| Column | Meaning |
|---|---|
| **Exclude** | Tick to exclude the app (see above). |
| **App**, **Id**, **Publisher** | The app's name, its catalog id and its publisher. |
| **Deployed**, **Latest** | The version in ConfigMgr and the newest version found. |
| **Status** | Update available, Up to date, Unknown version, No source found, Source broken or Not checked. |
| **Pipeline** | Seven symbols for Download, Scan, Approve, Package, Publish, Test and Promote, then the next step in words. Hover a symbol for its step. |
| **CVEs**, **Max CVSS**, **Fixed** | CVEs of the deployed version, the highest CVSS score, and how many the latest version fixes. |
| **KEV** | Shown when the deployed version has a known exploited CVE. |
| **Days**, **Overdue** | Days the update has been pending; **Overdue** when that is longer than the setting. |
| **Downloaded** ... **Promoted** | The version each step was last done for (Pipeline and All views). Scan, Approval, Lab and Test show their result. |

The pipeline symbols:

| Symbol | Meaning |
|---|---|
| Hollow circle | Still to do |
| Filled circle (green) | Done for the latest version |
| Triangle (orange) | Needs a look: scan to review, switches to approve, test inconclusive |
| Cross (red) | Failed: scan blocked, test or lab test failed |
| Diamond (blue) | Test running |

A step only counts as done for the **latest** version, so results for an older version never look finished.

### Detail pane

The pane on the right shows the selected app. Drag the divider (the grey bar with three dots between the grid and the pane) to make it wider or narrower. The grid always keeps at least 360 pixels and the pane stays inside the window. **Double-click the divider** to put the grid, the panes on every tab and the log back to their starting sizes. The Drivers and BIOS tabs have the same divider.

- **Copy details** copies everything in the pane as text, for example for a change request.
- **Action buttons** for the selected app. A button is enabled only when it applies, and the one the app is waiting for is highlighted. Hover a disabled button to see why.
  - **Approve switches...** confirms the analysed silent switches, uninstall and detection of an EXE installer (one app, Admin).
  - **Override scan...** accepts a blocked or unsigned installer after you checked it; the reason goes to the audit log (one app, Admin).
  - **Supersede...** makes the published version supersede the previous ConfigMgr application, optionally uninstalling it first (one app, Admin).
  - **Promote...** deploys the selected tested apps to the promote collection (Admin).
- **Sections**: **Last errors** (first, in red, when there are any), **Version**, **CVEs** (each CVE links to its NVD page; **KEV** marks a known exploited one), **Download**, **Scan**, **Analysis**, **Package and publish**, **Testing** and **App** (ids and lookup ids). Paths have **Copy** and **Open** (File Explorer).

### Recipe box

Below the details. Changes how one app is packaged or found; blank fields use the analysis.

| Field | Use |
|---|---|
| **Format** | **Auto** (an MSI with nothing to close and no extra steps gets Plain, anything else PSADT), **Plain** (`install.cmd` / `uninstall.cmd` running msiexec or the installer), **PSADT** (a PSAppDeployToolkit package with a generated script) or **PSADT (no-config)** (see below). |
| **Install / Uninstall arguments**, **Uninstall command** | Override the analysed switches. Changed switches need a new approval. |
| **Close processes** | Processes the package closes before installing, comma separated. |
| **Transforms (.mst)** | MSI only. One or more transforms, separated by `;`, applied in order. Give a full path (`\server\share\app.mst`) or a path in the data folder (`Transforms\app.mst`). The Package stage copies them into `Files\`; every format applies them (Plain: `TRANSFORMS=` on the msiexec line, PSADT: `-Transforms`). A transform is often built for one version of the MSI: check it still applies after an update. |
| **CPE (for CVEs)** | The NVD product name, when the CVE check cannot find the app by name. |
| **Web source** | For apps no other source finds: a **Web URL** (a download link, a permalink or a page with the version), with an optional **Manual version**, **Version pattern**, **Link pattern** or **URL template**. https only; the installer must be signed. |

**Save recipe** writes the changes (Operator). Run Check, Analyze or Package afterwards as the log suggests.

**PSADT (no-config)** uses PSAppDeployToolkit's Zero-Config MSI mode: `AppName` is left blank in `Invoke-AppDeployToolkit.ps1`, and PSADT installs, uninstalls and repairs the one MSI in `Files\` by itself, taking the name, version and vendor from the MSI. Worth knowing:

- It applies **one** transform, which the Package stage copies in under the MSI's name (`app.msi` gets `app.mst`), the only name PSADT looks for.
- PSADT also **closes the MSI's own programs** if they are running (for 7-Zip: 7zFM, 7zG, 7z), as well as any in **Close processes**. ConfigMgr runs the package with `-DeployMode Silent`, so they are closed without a prompt.
- It has no place for install or uninstall arguments, an uninstall command or a second transform. An app with any of those, or that is not an MSI, gets the generated **PSADT** script instead, and the details pane says why (**Format note**).
- Pre/post steps still run.

## Drivers tab

The drivers hub tracks the Dell, HP and Lenovo hardware models in use and their driver packs (`drivers.json` in the data folder). Its buttons run `Invoke-AUPDriverHub.ps1` in the background, like the app stages.

- **Models > Import from ConfigMgr** adds the Dell, HP and Lenovo models in the site's hardware inventory, with their device counts. **Models > Add model...** adds one by hand: the make, the model exactly as hardware inventory has it (some names start with the make, such as *Dell Pro 14 PC14255*), and optionally its system ID (Dell system ID, HP board ID or Lenovo machine type), which finds the pack more reliably than the name.
- **Check** finds each model's current driver pack in the vendor's signed catalog. Nothing is downloaded.
- **Download** downloads the packs of models with an update. The vendor's hash and signature are checked. **Force** downloads a pack again.
- **Package...** extracts the downloaded packs to the driver source share and creates the driver packages in ConfigMgr (driver package or standard package, as Settings > Drivers hub says), then distributes them. It asks first.
- **Run on**: *All models* runs on the models the step applies to (for example Download takes only models with an update); *Selected models* runs on the selected ones only, even when they are up to date.
- The grid shows each model's status (*Update available*, *Up to date*, *No pack found*, *Check failed*, *Not checked*) and its **Next step** (*To download*, *To package*, *Packaged*, or what failed). The detail pane shows the model, the latest pack, the download and the package, with **Copy** and **Open** for paths; a failed step comes first.
- *No pack found* usually means the model name differs from the vendor's: add the model's system ID.

## BIOS tab

The BIOS hub keeps BIOS settings profiles for Dell, HP and Lenovo (`bios.json` in the data folder) and delivers them as ConfigMgr packages for a task sequence step. Its buttons run `Invoke-AUPBiosHub.ps1`.

- **Add profile...** adds or updates a profile from a JSON file: a profile (Name, Vendor, Settings, ChangePassword) or a `Get-BiosSettings.ps1` export of a reference device. For an export you are asked for a name, which settings to keep (wildcards) and whether the profile sets the BIOS password. A changed profile gets the next version. Examples are in `Modules\AUP.Bios\Examples`.
- **Simulate** builds each profile's package in a temporary folder and runs it with `-Simulate` as that vendor and as another vendor, with dummy passwords. The log shows every setting it would change, and proves no password reaches the output or the log. Nothing touches a BIOS.
- **Package...** builds the packages (Dell: the signed `cctk.exe` from Dell Command | Configure), checks them for your stored BIOS passwords, creates them in ConfigMgr and distributes them. It asks first. With *All profiles* only new or changed profiles are packaged; with *Selected profiles* the selected ones are built again.
- **Passwords**: task sequences get the BIOS passwords from masked collection variables (`AUPBiosPassword`, `AUPBiosNewPassword`) on the collection in Settings > BIOS hub. **Preview** shows what would change; **Set on collection...** writes your stored passwords (Settings > Your keys); **Remove from collection...** deletes them. Set and Remove ask first.
- The grid shows each profile's vendor, version, number of settings, whether it sets the password, and its status (*Not packaged*, *Changed since packaged*, *Packaged*). The detail pane lists the settings, the package, and whether your BIOS passwords are stored and the collection is set.
- Passwords are never stored in a profile, a package or a log.

## Status bar and log

- The status bar shows what is running, its progress ("Download: 3 of 7: PuTTY"), who else holds the catalog (**In use: ...**) and your account and role.
- **Show log** / **Hide log** toggles the run log. The log opens by itself when a run starts. **Clear log** empties it. Drag the bar above the log to change its height; double-click it to reset the layout.
- **Cancel run** (or **Esc**) stops the running stage after asking. Apps already done keep their results.
- Closing the window during a run asks first, and cancels the run.

## Settings tab

Pick a section in the list on the left. Settings are shared by everyone using the data folder, and only Admins can save them.

- Each setting has a plain name; hover it to see the setting key used in `settings.json` and on the command line. Help text sits under each input.
- A changed setting is marked with a dot, its section shows the number of changes, and a badge next to **Save settings** counts them. **Save settings** writes only the settings you changed, so a change someone else saved to another setting is kept.
- **Reload** reads the settings again. Reload, **Change data folder...** and closing the window ask before throwing away unsaved changes.
- **Test ConfigMgr connection** checks the site, content share access, DP group and collections. **Test internet access** tests, as your account, every website the tool uses. Neither changes anything.
- **Change data folder...** switches to another data folder, for example a shared one on a file share, and remembers it for you.

| Section | What it sets |
|---|---|
| **General** | Architecture, version sources and search mode, id lookup, retries, and when an update becomes overdue. |
| **Folders** | Where installers, packages and reports go, and where 7-Zip is. Keep the package folder short. |
| **ConfigMgr** | Site code, SMS Provider, content share and folder pattern, DP group, application name, supersedence and run times. |
| **Testing** | Test and promote collections, promote purpose, test timing, WinRM to clients, and the lab VMs (JSON). |
| **Shared mode** | The AD groups for the Admin and Operator roles, and when a lock is stale. |
| **Reminders (optional)** | SMTP relay, sender and recipients for the reminder mail. |
| **CVE** | How long CVE answers are reused. |
| **Drivers hub**, **BIOS hub** | Settings for the driver pack and BIOS scripts (`Invoke-AUPDriverHub.ps1`, `Invoke-AUPBiosHub.ps1`). |
| **Your keys** | Your personal keys (below). |
| **Help** | These instructions, the FAQ, questions to the Admins, and About. |

**Your keys** holds the GitHub token, NVD API key, SMTP password, BIOS password and new BIOS password. They are encrypted with Windows DPAPI in your own profile and never written to the shared data folder. Type a key and **Save keys**; empty boxes leave stored keys alone. Each stored key has **Remove**; **Remove all my keys** asks first.

## Help

- **Instructions**: **Open instructions** shows this guide; **Back to Help** returns. Links within the guide jump to the section.
- **FAQ**: answers to common questions.
- **Ask a question**: type a question and **Submit question**. It is saved in the data folder (`questions.jsonl`) with your name and the time, for an Admin to review. Everyone using the data folder can read the questions and answers. Admins see **Mark answered...** on open questions and can add an answer. **Show answered** also lists answered questions.
- **About**: the application name, author, version and version date.

## Audit log tab

The latest 1,000 entries of `audit.jsonl`, newest first: who ran which stage, approved switches, overrode a scan, changed settings or exclusions, and when.

## Roles

With no role groups set in Settings > Shared mode, everyone is an Admin. Otherwise:

| Role | Can |
|---|---|
| **Viewer** | Look, export the catalog, test internet access, read the help and ask questions. |
| **Operator** | Also import, check, download, scan, analyze, package, lab test, test, CVE check, send reminders, edit recipes and exclude apps. On the Drivers tab: add models, check and download. On the BIOS tab: add profiles and simulate. |
| **Admin** | Also approve switches, override scans, publish, supersede, promote, save settings and answer questions. Package drivers and BIOS profiles, and set or remove the BIOS password variables. |

Group membership comes from your Windows sign-in, so nested groups count. On a file share, NTFS permissions do the real enforcement (see `OPERATIONS.md`).

## Keyboard shortcuts

| Key | Action |
|---|---|
| **F5** | Refresh the catalog, the driver models and the BIOS profiles. |
| **Ctrl+F** | Go to the filter box on the Applications tab. |
| **Esc** | Empty the filter box when you are in it; otherwise cancel the running stage (asks first). |
| **Tab**, **Shift+Tab** | Move between controls; **Space** or **Enter** presses a button. |
| **Left**, **Right** (on a divider) | Move the divider between the grid and the details pane; **Up**, **Down** move the bar above the log. |

## Accessibility

- Every control has a name for screen readers such as Narrator.
- Nothing is shown by colour alone: statuses are words, pipeline steps have different shapes, an active chip has a tick, and changed settings have a dot.
- Both themes keep text on buttons and grids readable. Switch theme with the **Light / Dark** switch at the top right; it is remembered for you.

## Where things are stored

| What | Where |
|---|---|
| Catalog, settings, audit log, questions, ignore list | The data folder (shown on the Settings tab): `catalog.json`, `settings.json`, `audit.jsonl`, `questions.jsonl`, `ignore.json`. |
| Driver models, BIOS profiles | The data folder: `drivers.json`, `bios.json`. |
| Installers, packages, reports | The folders in Settings > Folders. |
| Your keys | Your profile, encrypted (`%APPDATA%\AppUpdatePipeline\secrets.json`). |
| Theme, grid view, data folder you chose | `HKCU\Software\AppUpdatePipeline`. |

Running the tool from scripts and scheduled tasks, shared mode on a file share and recovery are described in [OPERATIONS.md](OPERATIONS.md) and the repository README.
