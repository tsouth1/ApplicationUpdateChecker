# AppUpdatePipeline to-do

Items to revisit later. Design decisions and finished work are recorded in [PLAN.md](PLAN.md), and running the tool in production is covered in [OPERATIONS.md](OPERATIONS.md).

**Contents**
1. [Before production](#before-production)
2. [Not yet verified (needs hardware or infrastructure the lab lacks)](#not-yet-verified)
3. [Features](#features)
4. [Lab clean-up](#lab-clean-up)

## Before production

- [ ] **Peer review and merge PR #1**, and open a change record for the first production use. The code is AI-written and so far tested against one lab site (CHQ) with two clients.
- [ ] **Client PowerShell execution policy.** In CHQ, *Default Client Agent Settings* has PowerShell execution policy value 0, which is probably *All Signed*. If production matches, the generated (unsigned) detection scripts fail, and installs report as failed. Either sign the detection scripts with your code-signing certificate before publishing (possibly as a Publish option, see [Features](#features)), or set *Bypass* in a client setting for the collections that get these apps.
- [ ] **Pre-stage the PowerShell modules.** At run time the tool installs Evergreen, Nevergreen, PSAppDeployToolkit and the NuGet provider from PSGallery as AllUsers, and Evergreen downloads its app definitions from GitHub. Get security sign-off, or install pinned versions from an internal repository and add a setting that turns automatic installs off.
- [ ] **Malware scan of downloads.** VirusTotal (R7) was not approved. Confirm that Defender for Endpoint scans the download folder on the packaging server, or add an on-demand `MpCmdRun.exe -Scan -ScanType 3 -File <installer>` to the Scan stage.
- [ ] **Run account and rights.** Create the service account and give it a scoped ConfigMgr security role. Store its keys while logged on as that account, because DPAPI keys are per user and machine. Set its proxy (WinINet). See OPERATIONS.md §1.
- [ ] **Production settings.** Set the site, shares, DP group, a small IT test collection and a pilot promote collection. Do not copy the lab `AppUpdatePipeline\Data` folder.
- [ ] **Read-only pilot.** Run Import to Package for one to two weeks without publishing. Check each app's first match (the Lookup line in the details pane).

## Not yet verified

- [ ] **BIOS Apply on real hardware:** one pilot device each from Dell, HP and Lenovo. Run `Get-BiosSettings.ps1` first to confirm the setting names, then Simulate, then Apply in a test task sequence. Have a recovery plan for a wrong BIOS password.
- [ ] **Drivers hub `DriverPackage` mode** (importing drivers into the driver catalog). It was stopped on GW1, which has 4 GB of RAM. Run it on a site server with 8 GB or more.
- [ ] **Drivers hub import from inventory** with real Dell, HP and Lenovo models. The lab inventory has only Hyper-V VMs, so this is unit-tested only.
- [ ] **Reminder mails through a real SMTP relay**, including TLS on port 587. Only a local capture listener has been tested.
- [ ] **Downloads through a proxy**, including WPAD. The lab has a direct internet connection.
- [ ] **Shared mode with several real operators** at once on a production share, over days rather than a test session.
- [ ] **Scheduled runs** (`Register-AUPReminderTask`) as the service account, over several days.
- [ ] **Promote with `PromotePurpose = Required`.** Only *Available* has been used.

## Features

- [ ] **"Web" version source** (permalink, page scrape or manual URL) for apps no source database knows. Details are [below](#web-version-source-for-apps-no-source-database-knows).
- [ ] **Phase 9: Intune** (deferred by the user). Certificate-based Graph sign-in, IntuneWinAppUtil packaging and Win32 app publishing, disabled by default. It needs outbound access to Graph and `*.blob.core.windows.net`. Exit criterion: built and tested against a test tenant.
- [ ] **Drivers hub page-scraping fallback** for models missing from the signed vendor catalogs. It was not needed for any model tried.
- [ ] **GUI tabs for the drivers and BIOS hubs.** They are command-line only now; only their settings are in the window.
- [ ] **BIOS keys in the GUI keys box.** `BIOS_PASSWORD` and `BIOS_NEW_PASSWORD` can only be stored with `Set-AUPSecret` today.
- [ ] **Optional signing of generated scripts** (detection and PSADT) with a code-signing certificate from the user's store, for environments that use *All Signed* (see [Before production](#before-production)).

### "Web" version source for apps no source database knows

*Added 2026-12-04.*

**Problem:** the version check only uses the eight sources: Evergreen, Nevergreen, WinGet, MSStore, WinGetRepo, Chocolatey, GitHub and Scoop. The download URL always comes from the source that answered. An app found by none of them shows *NoSourceFound*, and there is no way to give the tool a URL, a permalink or a page to read.

**What already gets close:**
- `Source = GitHub` with `SourceId = owner/repo`, for apps released on GitHub.
- Nevergreen, which scrapes vendor sites, but only for the apps it supports.
- Chocolatey and Scoop, whose package authors often maintain scrapers for niche apps.

**Proposal:** a new `Web` source, set per app as recipe fields (in the details pane) or as CSV columns, with three modes:

| Mode | Input | How the version is found |
|---|---|---|
| **Permalink** | A stable "latest" URL, e.g. `https://vendor.com/download/latest/app-x64.msi` | Follow the redirects and read the version from the final file name. If the name has none, download the file and read the MSI ProductVersion or EXE FileVersion. |
| **Page scrape** | A page URL, a version pattern (e.g. `Version (\d+(\.\d+)+)`), and either a link pattern (e.g. `href="([^"]+x64\.msi)"`) or a URL template (e.g. `https://vendor.com/dl/app-{version}-x64.msi`) | Fetch the page, apply the patterns, and build the download link. |
| **Manual** | A version and a URL typed in by an operator | Use them as given, and update them by hand when a new version is out. |

**Fits in like the other sources:**
- `Source = Web` pins it; otherwise it runs last, after the eight sources.
- Its results feed the existing Download, Scan, Analyze and Package stages.
- Retries and resumable downloads apply as for every other source.

**Safety rules (these downloads have no published hash to check):**
- HTTPS only.
- The installer must be validly signed. The first signer seen is pinned, so a later change of signer blocks the download, as for other sources.
- The details pane marks each version as found by your own pattern, for reviewers.
- A page that no longer matches (for example, after a vendor redesign) shows **SourceBroken** with the reason, instead of failing silently or reporting a wrong version.

**Work:**
- A `Get-LatestFromWeb` function in `AUP.Sources`, plus the source order and validation.
- Recipe fields in `AUP.Catalog`, CSV import and export, and the fields in the GUI recipe box.
- Pester tests against a local test page, using the HttpListener helper from `AUP.Resilience.Tests.ps1`.
- A live check on two or three real vendor pages. Use apps that no current source finds; ask the user which ones.
- Updates to the README and OPERATIONS.md (allowlisted hosts depend on the pages used).

## Lab clean-up

These are test objects left on purpose in the lab (site CHQ, server GW1). Remove them when they are no longer needed.

- [ ] **Masked BIOS password variables** `AUPBiosPassword` and `AUPBiosNewPassword`, with dummy values, on `ZZTest - Apps Pilot` (CHQ0005C). Remove with `Invoke-AUPBiosHub.ps1 -Stage Password -RemovePassword -Collection 'ZZTest - Apps Pilot'`, or delete them in the console.
- [ ] **ConfigMgr test packages:** `CHQ00026` (drivers, Dell Pro 14), and `CHQ00027` to `CHQ00029` (BIOS baselines for HP, Lenovo and Dell). Their content is in `\\gw1\Sources\DriverSources` and `\\gw1\Sources\BiosPackages`.
- [ ] **Test applications** `PuTTY x64 0.85.0.0` and `WinMerge x64 2.16.60.2` in CHQ, kept at the user's request.
- [ ] **NTFS test objects:** the `OU=AUP-Test` OU with its groups and the disabled accounts `aup.admin`, `aup.operator` and `aup.viewer`; the `\\GW1\AUPData` share (`C:\AUPData`); and `C:\Users\Public\AUPTest`.
- [ ] **Local files on GW1:**
  - `C:\AUPDemo` (the demo catalog for the screenshots)
  - `C:\AUPDownloads` (the Dell and HP driver packs, about 2.7 GB)
  - the empty `C:\AUPExtract`
- [ ] **OpenSSH Server on CLIENT1 and CLIENT2**, and the lab key pair `%USERPROFILE%\.ssh\aup_lab_ed25519` on GW1, if SSH lab testing is no longer wanted.
