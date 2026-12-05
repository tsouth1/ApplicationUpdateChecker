# AppUpdatePipeline operations guide

How to run AppUpdatePipeline in production: what it needs, where it logs, how it recovers from
failures and how to roll a change back. The README covers what the tool does; this guide covers
running it.

## 1. Before the first production run

| Item | What to do | Why |
|---|---|---|
| **Run account** | Use one service account for scheduled runs, in the Operator group (or Admin if it publishes). It needs Modify on the data folder, read access to the content shares, and internet access through your proxy. | Scheduled stages run unattended. |
| **ConfigMgr rights** | Give the run account and the admins a ConfigMgr security role such as *Application Administrator*, scoped to the test and pilot collections and the DP group. Package stages for drivers and BIOS need *Operating System Deployment Manager* rights for driver and package objects. | Least privilege. Publishing never needs Full Administrator. |
| **Shared data folder** | Put the data folder on a share. Apply the NTFS permissions from `Get-AUPDataFolderAclCommands`, which prints `icacls` commands for review; nothing is applied for you. Set `AdminGroups` and `OperatorGroups`. | NTFS is the real enforcement. The tool's roles only stop people from making mistakes. |
| **Keys per account** | Every account that runs stages stores its own keys with `Set-AUPSecret`: `GITHUB_TOKEN`, `NVD_API_KEY`, `SMTP_PASSWORD`, `BIOS_PASSWORD` and `BIOS_NEW_PASSWORD`. Log on interactively as the service account once to store them, or use `runas /user:`. | Keys are DPAPI-encrypted for one user on one machine. A key stored by you cannot be read by the service account. |
| **Client PowerShell execution policy** | Check *Client Settings > Computer Agent > PowerShell execution policy*. With *All Signed*, the generated detection scripts are unsigned and fail. Either set *Bypass* for the collections that get these apps, or sign the scripts with your code-signing certificate before publishing. | Script detection runs under the client setting, not the package's own policy. |
| **Proxy and firewall** | Allow the hosts in [section 2](#2-network-access). Downloads use the run account's Internet Options (WinINet) proxy settings, including automatic detection (WPAD), not the WinHTTP proxy. For a service account, set them with a user GPO, or log on once as the account and set the proxy in Settings > Network & internet > Proxy. | Without a proxy, every check and download fails. Retries do not fix that. |
| **Windows PowerShell 5.1** | Run the scripts with `powershell.exe`. The GUI starts it for you. | The ConfigMgr cmdlets and the tests target 5.1. |
| **Pilot first** | Keep `TestCollection` small (5 to 20 devices from each hardware model and site) and `PromoteCollection` as your first production ring. | A failed update reaches only the pilot. |

## 2. Network access

The tool needs HTTPS (443) to these hosts:

| Purpose | Hosts |
|---|---|
| Version checks and manifests | `cdn.winget.microsoft.com` (winget package index), `api.github.com`, `raw.githubusercontent.com`, `github.com` and `objects.githubusercontent.com` (release downloads), `community.chocolatey.org` |
| Microsoft Store source (optional) | `storeedgefd.dsx.mp.microsoft.com`. It pins its certificate, so it fails behind TLS inspection, and it needs the winget program. |
| Installers | The vendor hosts named in each winget manifest (for example `download.mozilla.org`, `dl.google.com`). They vary by app; the Download log shows each URL. |
| CVE data | `services.nvd.nist.gov`, `cvedb.shodan.io`, `api.first.org` (EPSS), `www.cisa.gov` (KEV) |
| Drivers hub | `downloads.dell.com`, `dl.dell.com`, `hpia.hpcloud.hp.com`, `ftp.hp.com`, `download.lenovo.com` |
| BIOS hub | `dl.dell.com` (Dell Command \| Configure) and the winget manifest hosts above |
| Reminders | Your SMTP relay (port 25 or 587) |

Clients need nothing from the internet. They get all content from your distribution points.

**Check access as the account that runs the tool:** run `-Stage Connectivity`, or click **Test internet access** on the Settings tab. It tests every host above, plus the download hosts of the apps in your catalog, and changes nothing. For each host it reports OK or FAILED, with the reason: a DNS failure, a blocked connection, a timeout, a certificate problem, or a proxy asking for authentication. It also shows the certificate issuer, and warns when most hosts present the same issuer, which usually means a proxy inspects TLS. The results are saved to `Reports\Connectivity_<timestamp>.csv`, ready to hand to your web or proxy team. Per-account web filtering matters here, because the tool runs as your account or a service account.

**Windows Server 2022 has no winget program.** Microsoft includes winget only with Windows 11 and Windows Server 2025 (Desktop Experience). Without it, the tool reads winget's own package index (`cdn.winget.microsoft.com/cache/source.msix`) instead:
- The index is downloaded at most every 6 hours, per user, to `%LOCALAPPDATA%\AppUpdatePipeline\WinGetIndex`.
- Before it is used, the tool checks its Microsoft signature, the signed block map, and every block of the database.
- It is read with Windows' built-in SQLite (`winsqlite3.dll`).

The automatic winget ID lookup, the WinGet source and manifest downloads all work this way. Only the Microsoft Store source and the `winget download` fallback need the program itself.

## 3. Failures, retries and resuming

- **Network calls are retried.** A timeout, a dropped connection, HTTP 408, 425 or 429, or a 5xx error is retried `RetryCount` times (default 3).
  - The first wait is `RetryDelaySeconds` (default 5), and each wait after that doubles, up to two minutes. A server's `Retry-After` is honoured.
  - Errors that won't fix themselves fail at once: 401, 403, 404, a host name that doesn't resolve, or a certificate error. Each retry is logged as a `WARN` line.
- **Downloads resume.** A download is written to `<file>.partial`. When a later attempt or run finds that file, it asks the server for the rest.
  - It only does this with `If-Range`, so the server must confirm the file is unchanged (same ETag or Last-Modified). If the file changed, the download starts over.
  - The hash and signature checks still run on the finished file.
  - Tested by stopping a 2 GB HP driver pack download at 1.5 GB: the next run continued from there, and the file passed HP's SHA256 and signature checks.
- **Stages keep finished work.** Every long stage saves the catalog after each app: Check, Download, Scan, Analyze, Package, Publish, CVE, lab test and test.
  - If a run stops (a reboot, a killed process, a lost share), the next run does only the apps that were not finished.
  - The drivers and BIOS hubs save after each model or profile.
- **A run that died leaves its lock.** Another person or run waits up to `-LockWaitSeconds`. The lock is taken over once it has had no heartbeat for `LockStaleMinutes` (default 10). To take it over sooner, use `-BreakLock`, but first check that the run really is gone; the lock file names its user, computer and process ID.
- **Per-app failures don't stop a stage.** A failed download or package is recorded on that app (`DownloadError`, `PackageError`) and the stage moves on. `Status` lists them.

## 4. Logs

**Run output and records**

| What | Where |
|---|---|
| Run output | The console, or the GUI log pane. For scheduled runs, redirect it: `... *>&1 \| Out-File <log>`. |
| Who did what | `audit.jsonl` in the data folder: one JSON line per change, with user and time. Read it with `Get-AUPAuditLog`. |
| Stage reports | `Reports\*.csv` in the data folder: UpdateStatus, DownloadLog, PackageLog, PublishLog, CveReport and others, each with a timestamp in the name. |
| Downloads | `<DownloadRoot>\<App>_<Version>`, and driver packs in `<DownloadRoot>\Drivers` |

**Client logs, on the device**

| What | Where |
|---|---|
| Application installs | `AppEnforce.log`, `AppDiscovery.log`, `AppIntentEval.log` and the PSADT logs in `C:\Windows\Logs\Software` |
| BIOS scripts | `AUP_BIOS_*.log` in the task sequence log folder (`_SMSTSLogPath`, next to `smsts.log`), with passwords redacted |

**Site server logs**

| What | Where |
|---|---|
| Distribution | `distmgr.log`, `PkgXferMgr.log` |
| SMS Provider | `SMSProv.log`, for cmdlet failures |
| Driver import | `DriverCatalog.log` |

## 5. Recovering

| Problem | What to do |
|---|---|
| Catalog damaged or wrongly edited | Each save keeps the previous version as `catalog.json.bak` (the same goes for `settings.json`, `drivers.json` and `bios.json`). Stop all runs, copy the `.bak` over the file, and check with `-Stage Status`. Also back up the data folder with your file server backup. |
| "changed by someone else since it was loaded" | Someone saved while you worked. Run the stage again; it loads the current file. |
| A download keeps failing with a hash mismatch | The vendor replaced the file under the same version. Run Check again to get the current manifest. Use `-SkipHashCheck` only after you have checked the file yourself. |
| Corrupt partial download | Delete `<file>.partial` and `<file>.partial.json`, or run with `-Force`. |
| Lab test or collection test stuck at Running | Run the Test stage again; it carries on with the running test. To give up, use `-Force` on the app. |
| Distribution failed | Check `distmgr.log`, then redistribute from the console, or run Publish again (it reuses the application). |

## 6. Rolling back

| Change | Roll back with |
|---|---|
| A promoted app is bad | Remove the production deployment (`Remove-AUPCMDeployment`). If the new app supersedes the old one, remove the supersedence (`Set-AUPCMSupersedence -Remove`) and redeploy the previous application, which stays in ConfigMgr until you retire it. |
| A test deployment is bad | Remove the test deployment. Pilot devices keep the version they installed; deploy the previous app with *Uninstall* or the old app as *Required*. |
| Driver package | Each pack version is its own package. Point the task sequence back to the previous package. |
| BIOS profile | Each profile version is its own package (`v1`, `v2`, ...). Use the previous package in the task sequence. `Clear-BiosPassword.ps1` removes a password that was set. Remove the masked password variables with `-Stage Password -RemovePassword`. |
| Settings change | Copy `settings.json.bak` back. |

Do every production change through your change process. The tool records who did what in `audit.jsonl`, but it does not replace a change record.

## 7. Scheduling

Register the daily unattended part as a scheduled task running as the service account:

```powershell
Register-AUPReminderTask -DataPath \\server\AUPData -Stage Check, Cve, Remind -At 06:00 -Credential (Get-Credential CORP\svc-aup) -WhatIf
```

Leave Publish and Promote to people. They change production, and they need an Admin's decision after the test results.

## 8. Upgrading the tool

1. Let running stages finish. Check that no `catalog.lock` is left in the data folder.
2. Replace the `AppUpdatePipeline` folder. The data folder is separate and is never overwritten.
3. Run the tests: `powershell.exe -NoProfile -Command "Invoke-Pester -Path .\AppUpdatePipeline\Tests"`.
4. Run `-Stage Status`. New settings get their defaults until an Admin changes them.
