# Microsoft 365 Admin Toolkit

PowerShell + Python automation for the Microsoft 365 / Entra ID /
Intune tasks a cloud or IT support engineer does every week: finding
stale accounts, reporting licence use and waste, triaging
non-compliant devices, and offboarding leavers safely.

**Safety first:** every PowerShell script is **dry-run by default**.
Without `-Live` it connects to nothing, prints the exact Microsoft
Graph query or change plan it would run, and returns clearly labelled
sample data. The one destructive script additionally requires
`-Execute` and typed confirmation. The Python analyser never connects
to a tenant at all — it only reads CSV exports.

> **Honest status:** this is a lab/portfolio project by
> **Moosa Masoom** (Master of Information Technology, University of
> Waikato), built against documented Microsoft Graph PowerShell SDK
> patterns. It has **not** been run against a real production tenant,
> and the author holds no Microsoft certifications — the point of the
> project is to demonstrate safe admin automation design, which is
> why dry-run/mock mode is the default. Test in a development tenant
> with disposable users before any real use.

## The problem

In a small organisation, Microsoft 365 hygiene slips quietly:

- Leavers keep licences for months because nobody re-checks.
- Enabled accounts sit unused for a year — wasted licence cost and
  an unnecessary sign-in attack surface.
- Intune devices drift out of compliance or stop syncing, and the
  first anyone hears is a Conditional Access block or a lost laptop.
- Offboarding is done from memory, so sessions, licences, groups
  and devices get missed.

Admin-centre clicking does not scale and leaves no audit trail. This
toolkit turns those checks into repeatable, reviewable reports and a
guarded offboarding workflow.

## Features

### PowerShell (`scripts/`)

| Script | What it does | Changes anything? |
|---|---|---|
| `Get-StaleUsers.ps1` | Enabled accounts with no sign-in for 90+ days (configurable), incl. never-signed-in accounts | No — read-only |
| `Get-LicenseReport.ps1` | Licence SKUs purchased / consumed / available, flags fully-consumed and unassigned-heavy SKUs | No — read-only |
| `Get-IntuneDeviceCompliance.ps1` | Devices non-compliant or not synced in 30+ days | No — read-only |
| `Invoke-UserOffboarding.ps1` | Disable account, revoke sessions, remove licences, list groups for manual review | **Yes — only with `-Live -Execute` + typed UPN confirmation** |

All scripts have comment-based help (`Get-Help .\script.ps1 -Full`),
`SupportsShouldProcess` (`-WhatIf` / `-Confirm`), no hardcoded
credentials or tenant IDs, and interactive `Connect-MgGraph` sign-in
with least-privilege scopes.

### Python (`python/m365_analyser.py`, standard library only)

Reads exported user / licence / device CSVs (admin centre, Entra ID,
Intune, or the scripts above) and reports stale accounts, disabled
accounts still holding licences, an NZD licence-waste estimate
(unassigned units + disabled + stale), and non-compliant devices.
Exports Markdown or JSON for tickets and management reporting.

### Runbooks (`docs/runbooks.md`)

Joiner / mover / leaver checklists, MFA reset with identity
verification, and Intune compliance triage — the human process the
scripts support, including what the scripts deliberately do not do
(mailbox conversion, OneDrive transfer, device wipe, deletion).

## Architecture

```text
  Microsoft 365 tenant (Entra ID / Intune)
              |
              |  Microsoft Graph PowerShell SDK
              |  interactive sign-in, least-privilege scopes
              v
  scripts/*.ps1  ---- dry-run by default (-Live to query,
              |        -Execute to change; offboarding only)
              |
              |  CSV exports
              v
  python/m365_analyser.py ----> Markdown / JSON report
              ^
              |
  samples/*.csv  (fictional data, safe to run anywhere)

  docs/runbooks.md  = approvals, checklists, manual steps
```

## Quickstart

### 1. Python analyser on sample data (no tenant, no risk)

```bash
cd m365-admin-toolkit
python3 python/m365_analyser.py \
  --users samples/users.csv \
  --licenses samples/licenses.csv \
  --devices samples/devices.csv \
  --reference-date 2026-12-23
```

`--format json` for machine-readable output, `--output report.md`
to save, `--stale-days 60` to change thresholds. The sample data is
fictional (`example.co.nz`) and pinned to a reference date so the
demo below is reproducible.

### 2. PowerShell dry-runs (still no tenant)

```powershell
.\scripts\Get-StaleUsers.ps1
.\scripts\Get-LicenseReport.ps1
.\scripts\Get-IntuneDeviceCompliance.ps1
.\scripts\Invoke-UserOffboarding.ps1 -UserPrincipalName jane.doe@example.co.nz
```

Each prints its planned Graph query/plan and sample output.

### 3. Live, read-only (development tenant first)

Requires PowerShell 7+ and the Microsoft Graph SDK:

```powershell
Install-Module Microsoft.Graph -Scope CurrentUser
.\scripts\Get-StaleUsers.ps1 -Live -ExportCsv .\stale-users.csv
.\scripts\Invoke-UserOffboarding.ps1 -UserPrincipalName jane.doe@example.co.nz -Live
# ^ read-only plan against the real account; still changes nothing
```

### 4. Execute an offboarding (only with approvals recorded)

```powershell
.\scripts\Invoke-UserOffboarding.ps1 -UserPrincipalName jane.doe@example.co.nz -Live -Execute -LogPath .\offboarding-log.json
```

You will be warned, shown the plan, and asked to type the UPN
exactly. Follow the leaver runbook for mailbox, OneDrive, group and
device steps the script intentionally leaves to a human.

## Demo output (sample data, reference date 2026-12-23)

```text
# Microsoft 365 Admin Report

## Summary

- Users: 10 (8 enabled, 2 disabled)
- Stale enabled accounts: 3
- Disabled accounts still licensed: 2
- Devices: 7 (3 non-compliant, 2 not synced recently)
- Estimated licence waste: NZ$538.00/month (NZ$6,456.00/year)

## Stale accounts

| User | Department | Last sign-in | Days idle | Licences |
|---|---|---|---|---|
| jack.thompson@example.co.nz | Sales | 2026-06-15 | 191 | Microsoft 365 Business Standard; Power BI Pro |
| noah.williams@example.co.nz | Sales | never | 144 | Microsoft 365 Business Standard |
| priya.patel@example.co.nz | Finance | 2026-09-01 | 113 | Microsoft 365 Business Premium |
```

Full report includes disabled-but-licensed accounts, the waste
breakdown by bucket/SKU, and non-compliant devices.

## Tests

```bash
python3 -m unittest discover -s tests -v
```

17 unit tests cover CSV/date/boolean parsing, stale-account rules
(including the new-joiner and boundary cases), licence-waste maths,
device flags, and an end-to-end run over the sample data asserting
the exact figures quoted above.

The PowerShell scripts were written to documented Graph SDK cmdlet
patterns and reviewed for syntax, but `pwsh` was not available in
the build environment, so they have not been parse-checked or run
live — another reason dry-run is the default and a dev tenant is
step one.

## Least-privilege Graph permissions

| Script | Delegated scopes requested |
|---|---|
| `Get-StaleUsers.ps1` | `User.Read.All`, `AuditLog.Read.All` (sign-in activity; also needs Entra ID P1/P2) |
| `Get-LicenseReport.ps1` | `Organization.Read.All` |
| `Get-IntuneDeviceCompliance.ps1` | `DeviceManagementManagedDevices.Read.All` |
| `Invoke-UserOffboarding.ps1` (plan) | `User.Read.All` |
| `Invoke-UserOffboarding.ps1` (`-Execute`) | `User.ReadWrite.All`, `User.RevokeSessions.All` |

No app registrations, client secrets or stored credentials anywhere
in the project.

## Skills demonstrated

- **Microsoft 365 / Entra ID / Intune administration concepts:**
  user lifecycle (joiner/mover/leaver), licence management,
  sign-in activity review, MFA reset process, device compliance.
- **PowerShell automation:** comment-based help, parameter
  validation, `SupportsShouldProcess` / `-WhatIf`, dry-run design,
  Microsoft Graph SDK patterns, CSV export, structured logging.
- **Python:** standard-library-only CLI, CSV parsing with tolerant
  headers, dataclasses, Markdown/JSON reporting, `unittest` suite.
- **Support practice:** approval gates, identity verification,
  least privilege, ticket documentation, honest runbooks.
- Background: Python, JavaScript, SQL, AWS (Cloud Practitioner in
  progress), Firebase, macOS and end-user troubleshooting/support.

## Limitations

- Lab project: not tested against a real tenant; Graph SDK cmdlet
  parameters should be verified in a development tenant, as SDK
  versions evolve.
- Licence-waste figures are estimates from prices you supply in the
  CSV; unassigned units may be deliberately held for joiners, and
  stale accounts may belong to people on leave. Always confirm with
  the owner/manager before disabling or unlicensing anyone.
- Sign-in activity reporting requires Entra ID P1/P2; without it,
  `Get-StaleUsers.ps1 -Live` will return accounts with no last
  sign-in data, which the script treats cautiously (account age).
- Offboarding intentionally excludes mailbox conversion/forwarding,
  OneDrive transfer, group removal, device wipe and account
  deletion — see the runbook.
- CSV column names follow the samples; real admin-centre exports
  may need header mapping before analysis.

## Licence

MIT — see [LICENSE](LICENSE). Sample data is fictional; any
resemblance to real people or organisations is coincidental.
