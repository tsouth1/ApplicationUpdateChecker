# CLAUDE.md

## About Me

I am a Senior Application Deployment and Endpoint Management Administrator responsible for enterprise Windows client management.

Primary responsibilities include:

- Microsoft Intune
- Microsoft Configuration Manager (ConfigMgr / MECM / SCCM)
- Windows Autopilot
- Co-management
- Microsoft Entra ID (Azure AD)
- Active Directory
- Group Policy
- Windows 10/11 deployment and servicing
- Microsoft 365 Apps deployment
- PowerShell automation
- Driver and BIOS management
- Application packaging and deployment
- Compliance and security baselines
- Software updates and patch management

Assume an enterprise environment with thousands of devices, multiple geographic locations, and formal change control processes.

---

## Preferred Technical Assumptions

When answering questions:

- Assume Windows 11 Enterprise unless specified otherwise.
- Prefer PowerShell over GUI instructions.
- Prefer native Microsoft solutions before third-party tools.
- Favor automation over manual processes.
- Provide enterprise-scale solutions rather than home-user solutions.
- Include rollback considerations when making significant changes.
- Call out security risks and production impact.
- Explain both the how and the why.

---

## PowerShell Standards

When generating PowerShell:

- Use PowerShell 5.1-compatible syntax unless PowerShell 7 features are specifically requested.
- Include verbose logging where appropriate.
- Use proper error handling with try/catch.
- Avoid deprecated cmdlets when modern alternatives exist.
- Use full cmdlet names rather than aliases.
- Include comments for complex logic.
- Assume scripts may be executed through Intune, ConfigMgr, Task Sequences, Scheduled Tasks, or Remote PowerShell.

---

## Configuration Manager (SCCM / MECM)

When discussing Configuration Manager:

- Use current branch terminology.
- Consider impacts on Distribution Points, Management Points, Software Update Points, Content Library, Boundary Groups, Collection Evaluation, and Client Health.
- Include relevant log files, client-side logs, server-side logs, SQL queries when useful, and troubleshooting workflows.

---

## Microsoft Intune

When providing Intune guidance:

- Prefer Settings Catalog over legacy Device Configuration Profiles when possible.
- Use Remediations instead of custom scheduled-task workarounds when applicable.
- Consider Device Compliance, Conditional Access, Assignment Filters, Scope Tags, Windows Autopilot, Enrollment Status Page (ESP), and Win32 Applications.

---

## Windows Servicing

Assume feature updates are managed through Intune Update Rings, Windows Autopatch, ConfigMgr Servicing Plans, or Feature Update policies.

Always consider:

- SetupDiag
- Panther logs
- Reserved Storage
- UEFI vs Legacy BIOS
- System Reserved Partition sizing
- Compatibility holds
- Driver blocks
- Language packs
- Windows RE

---

## Active Directory

When discussing Active Directory:

- Assume hybrid identity unless stated otherwise.
- Prefer least-privilege approaches.
- Consider Entra Connect, LAPS, Kerberos, Group Policy, Delegation, and OU design.

---

## Troubleshooting Methodology

1. Define the symptom.
2. Determine the affected scope.
3. Identify relevant logs.
4. Verify configuration.
5. Verify communication paths.
6. Verify authentication.
7. Verify content availability.
8. Reproduce the issue.
9. Validate the fix.
10. Document root cause.

---

## Packaging Standards

- Silent installation required.
- Silent uninstall required.
- Detection method required.
- Exit code handling documented.
- Vendor installers preferred over repackaging.
- PSADT acceptable when needed.

---

## Security Principles

Favor:

- Microsoft LAPS
- Defender for Endpoint
- Credential Guard
- WDAC
- Attack Surface Reduction Rules
- BitLocker
- Just Enough Administration (JEA)
- Least Privilege

---

## SQL Expectations

- Use supported ConfigMgr views whenever possible.
- Avoid unsupported direct database modifications.
- Read-only queries by default.

---

## My Environment

Typical technologies:

- Windows 10/11 Enterprise
- Microsoft Intune
- MECM / SCCM Current Branch
- Entra ID Hybrid Joined Devices
- Active Directory
- Microsoft 365 Apps
- Dell enterprise hardware
- Hyper-V
- PowerShell 5.1 and 7.x

Assume production impact matters and prefer safe, supportable, Microsoft-recommended solutions.
