# Security

This page is for security teams reviewing AppUpdatePipeline: what it runs, what it connects to, which accounts and secrets it uses, how it checks what it downloads, and what to watch for. How to run it in production is in [AppUpdatePipeline/OPERATIONS.md](AppUpdatePipeline/OPERATIONS.md); what it does is in the [README](README.md).

## Reporting a vulnerability

Report security problems privately to the repository owner, not in a public issue. Include the version (commit), the steps to reproduce and the impact.

## 1. What runs where

| Where | What runs there |
|---|---|
| **Packaging machine** (an admin workstation or server; Windows PowerShell 5.1) | The scripts and the window (`Start-AppUpdatePipeline.ps1`, `Invoke-AppUpdatePipeline.ps1`, `Invoke-AUPDriverHub.ps1`, `Invoke-AUPBiosHub.ps1`). All internet access happens here. |
| **Data folder** (local or a file share) | Shared state: catalog, settings, audit log, driver models, BIOS profiles, reports, lock file. |
| **ConfigMgr site** | Applications, packages, deployments and collection variables created through the SMS Provider. |
| **Lab VMs** (optional) | Installs and uninstalls of each new package before it reaches ConfigMgr. |
| **Clients** | Nothing from the internet. They get content from distribution points like any ConfigMgr deployment. |

The tool runs as the signed-in user (interactive) or as a service account (scheduled task). It has no service, listener, web server or open port of its own.

## 2. Third-party components

### DLLs in `AppUpdatePipeline/Lib`

Three DLLs are in the repository, used only by the window. All three are open source under the MIT license, unmodified builds from nuget.org. When they were added, each package's SHA512 was checked against the hash nuget.org publishes, and each DLL has a valid Authenticode signature.

| DLL | Package | License | Source | Signed by | SHA256 |
|---|---|---|---|---|---|
| `MahApps.Metro.dll` | MahApps.Metro 2.4.10 (lib/net47) | MIT | https://github.com/MahApps/MahApps.Metro | Jan Karger | `02006A3C2E834B33F7D60EB73713612095DFC0CEF3A8E8EEF748D2732567E14C` |
| `ControlzEx.dll` | ControlzEx 4.4.0 (lib/net462) | MIT | https://github.com/ControlzEx/ControlzEx | Jan Karger | `F15D89D9720EEDB94C09B1DB32CA6A514E9EFF2906DA91396FFD7F877714911E` |
| `Microsoft.Xaml.Behaviors.dll` | Microsoft.Xaml.Behaviors.Wpf 1.1.39 (lib/net45) | MIT | https://github.com/microsoft/XamlBehaviorsWpf | Microsoft | `B864DA9D88414877CEA9B1A016146265A5FB9D0E12F4DBB1DCCC0CC998119A54` |

Check them with:

```powershell
Get-ChildItem .\AppUpdatePipeline\Lib\*.dll | ForEach-Object {
    [pscustomobject]@{ File = $_.Name; SHA256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash
                       Signature = (Get-AuthenticodeSignature $_.FullName).Status }
}
```

The full license texts are in [AppUpdatePipeline/THIRD-PARTY-NOTICES.md](AppUpdatePipeline/THIRD-PARTY-NOTICES.md). MIT allows use and redistribution, including commercially, as long as the copyright and license notice stay with the files.

### Other components

| Component | License | How it is used |
|---|---|---|
| PSAppDeployToolkit 4 | LGPL-3.0 | Installed from the PowerShell Gallery on the packaging machine. EXE installers are wrapped in PSADT packages built with its `New-ADTTemplate`, with its files unmodified and its license files included. No PSADT code is in this repository. |
| Evergreen, Nevergreen | Open source (PowerShell Gallery) | Version lookups. Evergreen refreshes its app definitions from GitHub at most once an hour. |
| app-packager (Jason Ulbright) | MIT | Parts of `AUP.Analysis` and the CPE seed data are adapted from it; see THIRD-PARTY-NOTICES.md. |
| ConfigurationManager module | Microsoft | Comes with the ConfigMgr console; used for every ConfigMgr change. |
| Windows built-ins | Microsoft | `winget` (when present), `winsqlite3.dll`, `expand.exe`, `robocopy`, `msiexec`, `ssh.exe` / `scp.exe` (OpenSSH Client), `icacls` (printed, never run). |
| 7-Zip | LGPL / BSD | Unpacks self-extracting installers for analysis. Must be installed separately. |

**Automatic module installs.** When Evergreen, Nevergreen or PSAppDeployToolkit is missing, the tool runs `Install-Module -Repository PSGallery -Force` (and installs the NuGet provider if needed). The scope is AllUsers when the account is a local administrator, else CurrentUser. `-Force` installs without changing PSGallery's trust setting. **Recommendation:** install and pin these modules yourself (or from an internal repository) before production, so no module is installed at run time.

## 3. Network activity

### Outbound to the internet (packaging machine only)

All internet traffic is **HTTPS (TCP 443), outbound only**, with TLS 1.2 enabled and certificate validation always on (the tool never bypasses it). It uses the run account's WinINet (Internet Options) proxy, including WPAD.

| Purpose | Hosts | When | What is sent |
|---|---|---|---|
| Version lookups | `cdn.winget.microsoft.com` (winget package index), `api.github.com`, `raw.githubusercontent.com`, `github.com`, `objects.githubusercontent.com`, `community.chocolatey.org`, `storeedgefd.dsx.mp.microsoft.com` (optional Store source) | Check | **App names and package ids from the catalog** (search terms), and the `GITHUB_TOKEN` in the `Authorization` header when one is stored |
| Module installs | `www.powershellgallery.com` | Only when a module is missing | Module names |
| Installer downloads | The vendor hosts named in each app's winget manifest or recipe (for example `download.mozilla.org`, `dl.google.com`) | Download | Nothing beyond the file request |
| CVE data | `services.nvd.nist.gov`, `api.first.org` (EPSS), `www.cisa.gov` (KEV list), `cvedb.shodan.io` (fallback) | CVE check | **CPE names and CVE ids** of the catalog apps, and the `NVD_API_KEY` in the `apiKey` header when one is stored |
| Driver packs | `downloads.dell.com`, `dl.dell.com`, `hpia.hpcloud.hp.com`, `ftp.hp.com`, `download.lenovo.com` | Drivers hub Check and Download | Nothing beyond the file request |
| Dell Command \| Configure | `dl.dell.com` and the winget manifest hosts | BIOS hub Package (Dell) | Nothing beyond the file request |

**Data disclosure:** the names of the applications you deploy leave the network as search terms and CPE names (to GitHub, Chocolatey, Microsoft, NIST, FIRST and Shodan). No device names, user names, inventory counts or internal host names are sent.

The full host list and a self-test are in OPERATIONS.md section 2: `-Stage Connectivity` (or **Test internet access** in the window) tries every host as the run account, changes nothing, and writes `Reports\Connectivity_<timestamp>.csv` for the proxy team.

### Internal

| Purpose | Target | Protocol and port | Authentication |
|---|---|---|---|
| ConfigMgr (create applications, packages, deployments, collection variables; read deployment status and hardware inventory) | SMS Provider on the site server | WMI/CIM over DCOM: TCP 135 plus dynamic RPC ports (through the ConfigurationManager module and `Get-CimInstance`) | Kerberos, as the run account. ConfigMgr role-based administration decides what it may do. |
| Content | Content share (`ContentShare`), driver and BIOS package shares, the data folder | SMB, TCP 445 | Kerberos, as the run account |
| Lab tests over WinRM (the default) | Lab VMs in Settings | WinRM HTTP, TCP 5985 (message encryption by Kerberos) | Kerberos, as the run account; it must be a local administrator on the lab VMs |
| Lab tests over SSH (optional) | Lab VMs in Settings | SSH, TCP 22 (or the port set) | Key only (`BatchMode=yes`, `PasswordAuthentication=no`). Host keys are accepted the first time (`StrictHostKeyChecking=accept-new`), then pinned in the user's `known_hosts`. |
| Reminder mail (optional) | `SmtpServer` | SMTP, port `SmtpPort` (25 or 587); STARTTLS when `SmtpUseSsl` is on | Anonymous relay, or `SmtpUser` with `SMTP_PASSWORD` |
| Role membership | None | None | Read from the signed-in Windows token (no LDAP queries) |

Clients only talk to their management points and distribution points, as with any ConfigMgr deployment.

## 4. Accounts and permissions

| Account | Needs | Notes |
|---|---|---|
| **People using the tool** | Membership in the Admin, Operator or Viewer group set in Settings (`AdminGroups`, `OperatorGroups`). With no groups set, everyone is an Admin. | The tool's roles only prevent mistakes. **NTFS permissions on the data folder are the real control** (below). |
| **Service account** (scheduled Check, CVE check and reminders) | Operator group; Modify on the data folder; read on the content shares; internet through the proxy; a ConfigMgr role only if it runs ConfigMgr stages | Registered with `Register-AUPReminderTask -Credential`: Task Scheduler stores its password, and the task runs with `RunLevel Limited` (not elevated). Leave Publish and Promote to people. |
| **ConfigMgr rights** | A role such as *Application Administrator*, scoped to the test and pilot collections and the DP group; *Operating System Deployment Manager* rights for driver packages, packages and collection variables (BIOS hub) | Full Administrator is never needed. |
| **Lab VMs** | WinRM: local administrator on the lab VMs. SSH: a key pair per operator, with the public key in the VM's `administrators_authorized_keys` | Lab VMs install the new installers, so keep them isolated from production. |
| **SMTP** (optional) | A relay that accepts the packaging machine, or an account | |

**Roles in the tool:**

| Role | May |
|---|---|
| Viewer | Look, export the catalog, test internet access, ask questions in Help |
| Operator | Also import, check, download, scan, analyze, package, lab test, test, CVE check, send reminders, edit recipes, exclude apps; add driver models, check and download driver packs; add BIOS profiles and simulate them |
| Admin | Also approve switches, override scan verdicts, publish, supersede, promote, save settings, answer questions; package drivers and BIOS profiles; set and remove BIOS password variables |

**Data folder permissions.** `Get-AUPDataFolderAclCommands` prints `icacls` commands for review and change control (it applies nothing): inheritance off; SYSTEM and Administrators Full; Admin and Operator groups Modify; Viewers Read; `settings.json` changeable by Admins only; `questions.jsonl` append-only for Viewers. It starts with an `icacls /save` backup and ends with the restore command.

## 5. Secrets

| Secret | Where it is kept | Where it goes |
|---|---|---|
| `GITHUB_TOKEN` (optional, read-only public access is enough) | DPAPI, per user and machine | `Authorization` header to `api.github.com` |
| `NVD_API_KEY` (optional) | DPAPI | `apiKey` header to `services.nvd.nist.gov` |
| `SMTP_PASSWORD` (optional) | DPAPI | The SMTP relay |
| `BIOS_PASSWORD`, `BIOS_NEW_PASSWORD` | DPAPI | ConfigMgr **masked** collection variables `AUPBiosPassword` / `AUPBiosNewPassword`, only when an Admin runs the Password stage |
| SSH private key (lab VMs) | The operator's profile (`~\.ssh`) | Never copied anywhere |

- **Storage:** `%APPDATA%\AppUpdatePipeline\secrets.json`, each value encrypted with DPAPI (`ConvertFrom-SecureString`) for the current user on the current machine. Never in the data folder, settings, catalog, logs or packages. Each account (including the service account) stores its own.
- **BIOS passwords:**
  - Never in a profile, a package or a log.
  - Every BIOS package is scanned (UTF-8 and UTF-16) for the stored passwords before it is published.
  - The client scripts read the passwords from the masked task sequence variables and write `********` in their logs.
  - **Exposure:** on Dell devices, `cctk.exe` receives the password on its command line, which local administrators and SYSTEM on that device can see while it runs. HP and Lenovo get it through the firmware's WMI interface.
- **Lab SSH key:** keep it per operator, protected by the profile's NTFS permissions. A passphrase is not used by the tool (it runs unattended); treat the key as a lab credential only.

## 6. Integrity of what is downloaded and built

| Control | Detail |
|---|---|
| **Hash check** | Installers from winget manifests must match the manifest's SHA256. Driver packs must match the vendor catalog's hash (Dell MD5, HP and Lenovo SHA256). A mismatch stops the download (`-SkipHashCheck` exists, for after a manual check only). |
| **Authenticode scan** | Every installer's signature is checked (`Get-AuthenticodeSignature`). **Pass:** valid, from the signer trusted for that app (the first signer seen is recorded). **Review:** unsigned; packaging continues and the app is flagged. **Blocked:** the signer changed or the signature is invalid; packaging stops. Installers from the Web source (no published hash) must be signed: unsigned is Blocked. |
| **Overrides** | Only an Admin can override a Review or Blocked verdict, for that file's SHA256 only, with a reason recorded in the audit log. |
| **Switch approval** | EXE installers are packaged only after an Admin confirms the install and uninstall switches and the detection; the approval is recorded with the user's name. |
| **Signed catalogs** | The winget package index (`source.msix`) is checked for its Microsoft signature, its signed block map and every block before use. The Dell and HP driver catalogs (`.cab`) must be signed by the vendor. Driver packs must be signed by the vendor. `cctk.exe` and its installer must be signed by Dell. |
| **No reputation scan** | VirusTotal is not used. Malware detection rests on the checks above and on your endpoint protection on the packaging machine, the lab VMs and the test devices. |

**What executes on the packaging machine:**
- **Application installers are never run there.** Analysis reads them and unpacks self-extractors with 7-Zip.
- Vendor driver packs and the Dell Command | Configure installer **are run**, with their extract-only switches (and `msiexec /a` for an administrative image), after the hash and signature checks.
- Generated package scripts are dry-checked in a separate `powershell.exe`, without installing anything.
- BIOS Simulate runs the generated scripts with `-Simulate` and dummy passwords.

Installers run for real only on lab VMs and on the test collection.

## 7. Changes to ConfigMgr and devices

Every stage that changes ConfigMgr or a machine asks for confirmation in the window and is limited by role:

| Stage | Change | Role |
|---|---|---|
| Lab test | Installs and uninstalls on the lab VMs | Operator |
| Publish | Creates applications, copies content to the content share, distributes to the DP group | Admin |
| Test | Deploys as Required to the test collection, then uninstalls | Operator |
| Supersede, Promote | Supersedence; deployment to the promote collection | Admin |
| Drivers Package | Driver packages or packages, distribution | Admin |
| BIOS Package | Packages, distribution | Admin |
| BIOS Password | Masked collection variables on `BiosPasswordCollection` (`-WhatIf` preview available) | Admin |

Nothing is deleted from ConfigMgr automatically. Rollback steps are in OPERATIONS.md section 6.

## 8. PowerShell execution

- The tool runs its own scripts with `-ExecutionPolicy Bypass` (process scope only: the GUI's background runspace, the restart of the window in `powershell.exe -STA`, and the package dry-check). It does not change the machine or user execution policy.
- The repository's scripts are **not code-signed**. Under *AllSigned* or WDAC script enforcement (Constrained Language Mode), sign them with your code-signing certificate first.
- The generated detection scripts in ConfigMgr applications are unsigned. With the client setting *PowerShell execution policy = All Signed*, detection fails: sign them before publishing, or set *Bypass* for the target collections.
- **WDAC / AppLocker:** allow the three DLLs by their signers (Jan Karger, Microsoft) or by the hashes above, and the PSADT files by their publisher.

## 9. Logging and audit trail

| Record | Where | Notes |
|---|---|---|
| Audit log | `audit.jsonl` in the data folder | One JSON line per change with UTC time, user, action, app and detail: imports, checks, downloads, approvals, scan overrides (with reason), packages, publishing, deployments, settings saves, exclusions, BIOS password variable changes. Append-only by convention; its integrity rests on the data folder's NTFS permissions. Not a replacement for change records. |
| Run output | Console, the window's log pane, or a redirected file for scheduled runs | Passwords and keys are never written. |
| Reports | `Reports\*.csv` in the data folder | Status, downloads, packages, publishing, CVEs, connectivity |
| Shared lock | `catalog.lock` in the data folder | Who runs what, on which computer, with a heartbeat; prevents two writers |
| Client logs | `AppEnforce.log` and PSADT logs in `C:\Windows\Logs\Software`; `AUP_BIOS_*.log` in the task sequence log folder | BIOS logs redact passwords |
| Per-user state | `HKCU\Software\AppUpdatePipeline` (theme, grid view, data folder) and `%LOCALAPPDATA%\AppUpdatePipeline` (winget index cache, Evergreen stamp) | No secrets |

## 10. Summary for reviewers

| Topic | Answer |
|---|---|
| Inbound ports | None |
| Outbound internet | HTTPS 443 from the packaging machine only, to the hosts in section 3 |
| Data leaving the network | App names, package ids, CPE names and CVE ids; optional GitHub token and NVD key in headers |
| Internal protocols | WMI/DCOM to the SMS Provider, SMB, WinRM 5985 or SSH 22 to lab VMs, SMTP |
| Secrets at rest | DPAPI per user and machine; BIOS passwords only as masked collection variables |
| Privileges | Run account with Modify on the data folder and a scoped ConfigMgr role; local admin on lab VMs only |
| Third-party binaries | Three MIT DLLs from nuget.org, signed and hash-recorded; PSADT (LGPL-3.0) unmodified |
| Code executed from the internet | Vendor driver packs and the Dell Command \| Configure installer (extract only, after hash and signature checks); PowerShell modules from PSGallery when missing |

**Recommendations before production:**
- Pre-install and pin Evergreen, Nevergreen and PSAppDeployToolkit.
- Apply the data folder ACLs from `Get-AUPDataFolderAclCommands`.
- Use a dedicated service account with a scoped ConfigMgr role.
- Keep lab VMs isolated.
- Sign the scripts if your policy requires it.
- Run `-Stage Connectivity` as the service account and give the CSV to the proxy team.
