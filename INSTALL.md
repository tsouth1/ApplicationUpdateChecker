# Installing AppUpdatePipeline on a new PC

This guide sets up AppUpdatePipeline on a fresh packaging machine, from prerequisites to a first check. Once it works, [AppUpdatePipeline/OPERATIONS.md](AppUpdatePipeline/OPERATIONS.md) covers production hardening (service account, shared data folder permissions, scheduling, recovery). [SECURITY.md](SECURITY.md) covers what the tool connects to and which accounts and secrets it uses.

Nothing in this guide changes ConfigMgr or any other machine. Run the commands in an elevated **Windows PowerShell 5.1** console (`powershell.exe`) unless a step says otherwise.

## 1. Requirements

### The machine

| Item | Requirement | Why |
|---|---|---|
| Operating system | Windows 11 Enterprise, or Windows Server with Desktop Experience (used on Server 2022 and 2025) | The window is WPF. Windows Server 2022 has no winget program; the tool reads winget's package index instead (OPERATIONS.md section 2). |
| Windows PowerShell | 5.1 (built in) | The ConfigMgr cmdlets and the window's DLLs need it. PowerShell 7 is not used; the scripts start `powershell.exe` themselves when needed. |
| .NET Framework | 4.7.2 or later (4.8 is built into every supported OS above) | The window's MahApps.Metro DLLs are .NET Framework builds. |
| Memory | 8 GB or more | Extracting a driver pack needs several GB; on a 4 GB machine the drivers hub ran out of memory. |
| Disk | 50 GB free or more for downloads, packages and driver packs | Driver packs are 0.5 to 2.5 GB each, and extracted they are larger. |
| Paths | A short install path and package folder (for example `C:\AUP` and `C:\AUPPkg`) | PSAppDeployToolkit nests files 96 characters deep, and Windows PowerShell 5.1 has a 260-character path limit. |

### Accounts and access

| Item | Requirement |
|---|---|
| Your account | Local administrator on this machine for the installs below. Day-to-day use does not need elevation. |
| ConfigMgr | A ConfigMgr security role for your account (for example *Application Administrator*, scoped to the test and pilot collections and the DP group). Only needed for the ConfigMgr stages. |
| Content share | Read and write on the share ConfigMgr reads content from (for example `\\server\Sources`). |
| Internet | HTTPS (443) to the hosts in OPERATIONS.md section 2, through your proxy. Step 7 checks this. |
| Lab VMs (optional) | WinRM enabled and your account a local administrator on them, or SSH with a key (OPERATIONS.md). |

### Software

| Software | Needed for | Required |
|---|---|---|
| ConfigMgr console (same version as the site) | Import from ConfigMgr, Publish, Test, Promote, drivers and BIOS packages | Yes, for any ConfigMgr stage |
| 7-Zip | Analysing self-extracting installers | Yes |
| PSAppDeployToolkit 4 (PowerShell Gallery) | Packaging EXE installers | Yes |
| Evergreen, Nevergreen (PowerShell Gallery) | Two of the version sources | Recommended |
| OpenSSH Client (Windows feature) | Lab VMs over SSH | Only for SSH |
| winget (App Installer) | The Microsoft Store source and a download fallback | Optional; built into Windows 11 and Server 2025 |
| Git | Getting and updating the tool | Optional (a ZIP works too) |
| Pester 3.4 | Running the tests | Built into Windows PowerShell 5.1 |

## 2. Install the prerequisites

### ConfigMgr console

Install the console from the site server (`<ConfigMgr install folder>\tools\ConsoleSetup\ConsoleSetup.exe`), then **open it once as your account and connect to the site**. That sets `SMS_ADMIN_UI_PATH`, which the tool uses to find the ConfigurationManager module. Open a new PowerShell window afterwards and check:

```powershell
$env:SMS_ADMIN_UI_PATH                       # e.g. C:\Program Files (x86)\Microsoft Configuration Manager\AdminConsole\bin\i386
Import-Module (Join-Path (Split-Path $env:SMS_ADMIN_UI_PATH) 'ConfigurationManager.psd1')
Get-Module ConfigurationManager | Select-Object Name, Version
```

### 7-Zip

Install it from your software catalog, or with winget where it is available:

```powershell
winget install --id 7zip.7zip --scope machine --accept-package-agreements --accept-source-agreements
Test-Path "$env:ProgramFiles\7-Zip\7z.exe"   # the tool finds it here or on PATH
```

### PowerShell modules

The tool installs a missing module from the PowerShell Gallery by itself, but install and pin them now, so nothing is installed while a stage runs (and so you choose the versions):

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope AllUsers -Force
Install-Module -Name PSAppDeployToolkit -RequiredVersion 4.1.8 -Scope AllUsers -Repository PSGallery
Install-Module -Name Evergreen  -Scope AllUsers -Repository PSGallery
Install-Module -Name Nevergreen -Scope AllUsers -Repository PSGallery
Get-Module -ListAvailable PSAppDeployToolkit, Evergreen, Nevergreen | Select-Object Name, Version
```

PSAppDeployToolkit 4.1.8 is the version the tool was tested with. If your organisation has an internal repository, install from there instead of `PSGallery`.

### OpenSSH Client (only for lab VMs over SSH)

It is installed by default on current Windows versions. Check, and add it if missing:

```powershell
Get-WindowsCapability -Online -Name OpenSSH.Client* | Select-Object Name, State
Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0     # only if State is NotPresent
```

## 3. Get the tool

With Git:

```powershell
git clone https://github.com/tsouth1/ApplicationUpdateChecker.git C:\AUP
```

Or download the repository as a ZIP, then **unblock it before extracting**, so Windows does not mark every script as downloaded from the internet:

```powershell
Unblock-File -Path "$env:USERPROFILE\Downloads\ApplicationUpdateChecker-main.zip"
Expand-Archive -Path "$env:USERPROFILE\Downloads\ApplicationUpdateChecker-main.zip" -DestinationPath C:\
Rename-Item -Path C:\ApplicationUpdateChecker-main -NewName AUP
```

Check the window's DLLs against the hashes in SECURITY.md:

```powershell
Get-ChildItem C:\AUP\AppUpdatePipeline\Lib\*.dll | ForEach-Object {
    [pscustomobject]@{ File = $_.Name; SHA256 = (Get-FileHash $_.FullName).Hash; Signature = (Get-AuthenticodeSignature $_.FullName).Status }
}
```

**Execution policy:** the window starts itself with `-ExecutionPolicy Bypass` for its own process. For the command-line scripts, use `powershell.exe -ExecutionPolicy Bypass -File ...`, or keep *RemoteSigned* with the files unblocked. Under *AllSigned* or WDAC script enforcement, sign the scripts with your code-signing certificate first (SECURITY.md section 8).

## 4. Run the tests

The tests take a few minutes and change nothing outside their temporary folders. They use Pester 3.4, which comes with Windows PowerShell 5.1:

```powershell
Set-Location C:\AUP
powershell.exe -NoProfile -Command "Import-Module Pester -RequiredVersion 3.4.0; Invoke-Pester -Path .\AppUpdatePipeline\Tests"
```

All tests should pass. If a newer Pester (5.x) is installed, `-RequiredVersion 3.4.0` keeps the right one; the tests are written for 3.4. The connectivity test can time out once on a machine with a slow DNS server; run it again.

## 5. Choose the data folder

The data folder holds the catalog, settings, audit log, driver models, BIOS profiles and reports. Downloads, packages and reports go into subfolders of it unless you set other folders.

| Option | How | When |
|---|---|---|
| Default | Nothing to do: `C:\AUP\AppUpdatePipeline\Data` (git-ignored) | One person, trying the tool |
| A folder you choose | **Change data folder...** on the Settings tab, or `Set-AUPDefaultDataPath` (remembered per user) | Your own data elsewhere |
| A shared folder | Same, with a UNC path such as `\\server\AUPData`; apply the NTFS permissions from `Get-AUPDataFolderAclCommands` (OPERATIONS.md section 1) | A team using one catalog |
| Per run | `-DataPath` on any script, or `$env:AUP_DATA` | Scheduled tasks and service accounts |

```powershell
Import-Module C:\AUP\AppUpdatePipeline\Modules\AUP.Shared\AUP.Shared.psd1
Set-AUPDefaultDataPath -DataPath '\\server\AUPData'      # optional; this user only
```

## 6. Open the window and fill in the settings

```powershell
C:\AUP\AppUpdatePipeline\Start-AppUpdatePipeline.ps1
```

On the **Settings** tab, fill in the sections that apply, then **Save settings**. Every field has help text; the setting key is in its tooltip.

| Section | Settings to set first |
|---|---|
| Folders | Downloads, Packages (keep it short, e.g. `C:\AUPPkg`), Reports. Blank uses subfolders of the data folder. 7-Zip is found automatically. |
| ConfigMgr | Site code, SMS Provider, Content share (UNC), DP group, and optionally the Console folder for new applications |
| Testing | Test collection, Promote collection, Lab VMs (optional) |
| Shared mode | Admin and Operator groups (leave blank while only you use it: everyone is then an Admin) |
| Reminders | Only if you want mail: SMTP server, port, from, recipients |
| Drivers hub, BIOS hub | Only if you use them: shares, OS release, password collection |

Then, under **Your keys**, store the keys you have. Each is encrypted for your account on this machine (DPAPI) and never written to the data folder:

| Key | Why |
|---|---|
| GitHub token | Avoids GitHub's 60-requests-per-hour limit. A token with no scopes (public read) is enough. |
| NVD API key | Faster CVE lookups (free from nvd.nist.gov). |
| SMTP password | Only for a relay that needs a login. |
| BIOS passwords | Only for the BIOS hub. |

The same from PowerShell:

```powershell
Import-Module C:\AUP\AppUpdatePipeline\Modules\AUP.Shared\AUP.Shared.psd1
Set-AUPSecret -Name GITHUB_TOKEN -Value (Read-Host -AsSecureString 'GitHub token')
Set-AUPSecret -Name NVD_API_KEY -Value (Read-Host -AsSecureString 'NVD API key')
```

Every account that runs the tool (a service account too) stores its own keys.

## 7. Check the connections

On the Settings tab, click **Test internet access** and **Test ConfigMgr connection**, or from PowerShell:

```powershell
Set-Location C:\AUP\AppUpdatePipeline
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Invoke-AppUpdatePipeline.ps1 -Stage Connectivity
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Invoke-AppUpdatePipeline.ps1 -Stage TestSite
```

- **Connectivity** tries every internet host the tool uses, as your account, and changes nothing. Hosts that fail are listed with the reason (DNS, blocked, timeout, certificate, proxy authentication). The results are saved to `Reports\Connectivity_<timestamp>.csv` for your proxy team.
- **TestSite** checks the site connection, the content share (reachable and writable), the DP group and the collections. It creates nothing.

Fix what fails before going on. Behind a proxy, the tool uses your account's Internet Options (WinINet) settings.

## 8. First run

1. **Import the apps:** **Catalog > Import from ConfigMgr** in the window, or:

   ```powershell
   .\Invoke-AppUpdatePipeline.ps1 -Stage Import -FromSccm -SiteCode PS1 -SiteServer cm01.contoso.local
   ```

   Or import a CSV (**Catalog > Import CSV...**). Imports add apps and never remove any.
2. **Check:** click **Check**. The grid shows each app's latest version and status.
3. **CVE check** (optional): shows CVEs in the deployed versions.
4. Continue with **Check to Package** when you are ready. Nothing reaches ConfigMgr until someone clicks **Publish...**, which asks first.

The window's **Settings > Help > Open instructions** explains every part of the window and the usual workflow.

## 9. Updating the tool later

1. Let running stages finish; make sure no `catalog.lock` is left in the data folder.
2. `git pull` in `C:\AUP` (or replace the folder with a new ZIP, unblocked). The data folder is separate and never overwritten.
3. Run the tests again (step 4).
4. Open the window or run `-Stage Status`. New settings get their defaults until an Admin changes them.

## 10. Uninstalling

The tool installs no service, scheduled task or registry entries beyond its own per-user settings, unless you created a scheduled task yourself.

```powershell
Unregister-ScheduledTask -TaskName 'AppUpdatePipeline daily check' -Confirm:$false -ErrorAction SilentlyContinue  # only if you registered one (Register-AUPReminderTask's default name)
Remove-Item -Path 'HKCU:\Software\AppUpdatePipeline' -Recurse -ErrorAction SilentlyContinue                 # theme, grid view, data folder choice
Remove-Item -Path "$env:APPDATA\AppUpdatePipeline", "$env:LOCALAPPDATA\AppUpdatePipeline" -Recurse -ErrorAction SilentlyContinue  # your keys and caches
Remove-Item -Path C:\AUP -Recurse     # the tool; back up a local data folder first
```

Applications, packages and deployments the tool created in ConfigMgr stay there; remove them in the console as usual. Uninstall the PowerShell modules with `Uninstall-Module` if nothing else uses them.
