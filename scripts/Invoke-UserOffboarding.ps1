<#
.SYNOPSIS
    Offboards one Microsoft 365 user: disable, revoke sessions,
    remove licences. Dry-run unless explicitly told otherwise.

.DESCRIPTION
    Leaver automation built on the Microsoft Graph PowerShell SDK.
    This is the only script in the toolkit that can change a tenant,
    so it has three safety gates, all of which must be passed before
    anything is modified:

      1. -Live     connect to Microsoft Graph at all.
      2. -Execute  actually perform the changes (without it, even a
                   -Live run only reads the account and prints a plan).
      3. Typed confirmation: the operator must re-type the user's
         UPN exactly (skip only with -Force, e.g. in a reviewed
         automation run). Standard PowerShell -WhatIf / -Confirm
         (SupportsShouldProcess) also apply to every change.

    Planned steps:
      1. Disable the account (Update-MgUser -AccountEnabled:$false).
      2. Revoke sign-in sessions (Revoke-MgUserSignInSession), unless
         -SkipSessionRevoke is given.
      3. Remove assigned licences (Set-MgUserLicense), unless
         -KeepLicenses is given. Licences are removed only AFTER the
         mailbox/OneDrive handover in the runbook is agreed, because
         removing a licence starts data-retention timers.
      4. List group memberships for manual review. Groups are NOT
         removed automatically: some memberships drive access,
         distribution lists and retention, and each needs a human
         decision.

    This script deliberately does NOT delete the user, convert or
    forward the mailbox, transfer OneDrive ownership, or wipe
    devices. Those steps are in docs/runbooks.md and need approvals
    a script cannot verify.

    NEVER use this on break-glass / emergency-access accounts or
    shared service accounts.

.PARAMETER UserPrincipalName
    UPN of the leaver, e.g. jane.doe@example.co.nz. Required.

.PARAMETER Live
    Connect to Microsoft Graph. Without it: pure dry-run, prints the
    plan with fictional data and connects to nothing.

.PARAMETER Execute
    Perform the changes. Requires -Live. Without it, a -Live run is
    read-only: it fetches the account and prints the exact plan.

.PARAMETER KeepLicenses
    Do not remove licences (e.g. mailbox still being handed over).

.PARAMETER SkipSessionRevoke
    Do not revoke sign-in sessions. Not recommended for a leaver.

.PARAMETER Force
    Skip the typed-UPN confirmation. -WhatIf/-Confirm still apply.

.PARAMETER LogPath
    Optional path to append a JSON record of what was planned/done,
    for attaching to the offboarding ticket.

.EXAMPLE
    .\Invoke-UserOffboarding.ps1 -UserPrincipalName jane.doe@example.co.nz
    Dry-run: prints the plan. Connects to nothing, changes nothing.

.EXAMPLE
    .\Invoke-UserOffboarding.ps1 -UserPrincipalName jane.doe@example.co.nz -Live
    Read-only against the tenant: shows the account's current state
    and the exact plan. Still changes nothing.

.EXAMPLE
    .\Invoke-UserOffboarding.ps1 -UserPrincipalName jane.doe@example.co.nz -Live -Execute
    Performs the offboarding after typed-UPN confirmation.

.NOTES
    Author: Moosa Masoom. Lab/portfolio project - see README.md.
    Delegated Graph scopes: read-only plan uses User.Read.All;
    -Execute requests User.ReadWrite.All and User.RevokeSessions.All.
    No credentials or tenant IDs are stored in this script; sign-in
    is interactive via Connect-MgGraph. Test in a development tenant
    with a disposable test user before any production use.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[^@\s]+@[^@\s]+\.[^@\s]+$')]
    [string]$UserPrincipalName,

    [switch]$Live,

    [switch]$Execute,

    [switch]$KeepLicenses,

    [switch]$SkipSessionRevoke,

    [switch]$Force,

    [string]$LogPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Build the human-readable plan first; every mode prints it.
$plan = [System.Collections.Generic.List[string]]::new()
$plan.Add("1. Disable account $UserPrincipalName (Update-MgUser -AccountEnabled:`$false)")
if ($SkipSessionRevoke) {
    $plan.Add('2. SKIP session revocation (-SkipSessionRevoke given) - not recommended')
}
else {
    $plan.Add('2. Revoke all sign-in sessions (Revoke-MgUserSignInSession)')
}
if ($KeepLicenses) {
    $plan.Add('3. KEEP licences (-KeepLicenses given) - remove later once handover is complete')
}
else {
    $plan.Add('3. Remove all assigned licences (Set-MgUserLicense) - only after mailbox/OneDrive handover is agreed')
}
$plan.Add('4. List group memberships for manual review (no automatic group removal)')
$plan.Add('Manual runbook steps NOT done by this script: mailbox conversion/forwarding, OneDrive transfer, device return/wipe, account deletion after retention period.')

function Write-OffboardingLog {
    param(
        [string]$Mode,
        [string[]]$Actions
    )
    if (-not $LogPath) { return }
    $record = [pscustomobject]@{
        TimestampUtc      = (Get-Date).ToUniversalTime().ToString('o')
        UserPrincipalName = $UserPrincipalName
        Mode              = $Mode
        Actions           = $Actions
    }
    $record | ConvertTo-Json -Depth 4 | Add-Content -Path $LogPath -Encoding UTF8
    Write-Host "Log record appended to $LogPath"
}

if ($Execute -and -not $Live) {
    throw '-Execute requires -Live. Refusing to pretend to execute against no tenant.'
}

# --- Gate 1: no -Live means pure dry-run -------------------------------
if (-not $Live -or $WhatIfPreference) {
    Write-Host 'DRY RUN - no connection will be made and nothing will be changed.'
    Write-Warning 'Offboarding is destructive to access. Review this plan against the leaver checklist in docs/runbooks.md.'
    $plan | ForEach-Object { Write-Host $_ }
    Write-Host 'Re-run with -Live for a read-only plan against the real tenant.'
    Write-OffboardingLog -Mode 'DryRun' -Actions $plan.ToArray()
    return
}

if (-not (Get-Module -ListAvailable -Name 'Microsoft.Graph.Users')) {
    throw 'Microsoft.Graph.Users module not found. Install it with: Install-Module Microsoft.Graph -Scope CurrentUser'
}
Import-Module Microsoft.Graph.Users

# --- Gate 2: -Live without -Execute is read-only -----------------------
if (-not $Execute) {
    Write-Warning 'Connecting to Microsoft Graph (read-only scope: User.Read.All). No changes will be made.'
    Connect-MgGraph -Scopes 'User.Read.All'

    $user = Get-MgUser -UserId $UserPrincipalName -Property Id, DisplayName, UserPrincipalName, AccountEnabled, Department, JobTitle, AssignedLicenses
    Write-Host "Account found: $($user.DisplayName) <$($user.UserPrincipalName)>"
    Write-Host "  Enabled: $($user.AccountEnabled)  Department: $($user.Department)  Job title: $($user.JobTitle)"
    Write-Host "  Assigned licence SKUs: $(@($user.AssignedLicenses).Count)"
    Write-Host 'Plan (NOT executed - add -Execute to perform, after approvals):'
    $plan | ForEach-Object { Write-Host $_ }
    Write-OffboardingLog -Mode 'LiveReadOnlyPlan' -Actions $plan.ToArray()
    return
}

# --- Gate 3: -Live -Execute, with typed confirmation -------------------
Write-Warning 'DESTRUCTIVE ACTION: this will disable the account, revoke sessions and (unless -KeepLicenses) remove licences.'
Write-Warning 'Confirm first: manager/HR approval recorded, mailbox and OneDrive handover agreed, this is not a break-glass or shared account.'
$plan | ForEach-Object { Write-Host $_ }

if (-not $Force) {
    $typed = Read-Host "Type the UPN exactly to confirm ($UserPrincipalName)"
    if ($typed -ne $UserPrincipalName) {
        throw 'Typed UPN did not match. Aborting - nothing was changed.'
    }
}

Connect-MgGraph -Scopes 'User.ReadWrite.All', 'User.RevokeSessions.All'
$user = Get-MgUser -UserId $UserPrincipalName -Property Id, DisplayName, UserPrincipalName, AccountEnabled
$actions = [System.Collections.Generic.List[string]]::new()

if ($PSCmdlet.ShouldProcess($UserPrincipalName, 'Disable account')) {
    Update-MgUser -UserId $user.Id -AccountEnabled:$false
    $actions.Add('AccountDisabled')
    Write-Host 'Account disabled.'
}

if (-not $SkipSessionRevoke) {
    if ($PSCmdlet.ShouldProcess($UserPrincipalName, 'Revoke sign-in sessions')) {
        Revoke-MgUserSignInSession -UserId $user.Id | Out-Null
        $actions.Add('SessionsRevoked')
        Write-Host 'Sign-in sessions revoked.'
    }
}

if (-not $KeepLicenses) {
    $licenceDetails = @(Get-MgUserLicenseDetail -UserId $user.Id)
    $skuIds = @($licenceDetails | ForEach-Object { $_.SkuId })
    if ($skuIds.Count -gt 0) {
        if ($PSCmdlet.ShouldProcess($UserPrincipalName, "Remove $($skuIds.Count) licence SKU(s)")) {
            Set-MgUserLicense -UserId $user.Id -AddLicenses @() -RemoveLicenses $skuIds | Out-Null
            $actions.Add("LicencesRemoved:$($skuIds.Count)")
            Write-Host "Removed $($skuIds.Count) licence SKU(s)."
        }
    }
    else {
        Write-Host 'No licences assigned; nothing to remove.'
    }
}

# Group memberships: report for manual review, never auto-remove.
try {
    $memberships = @(Get-MgUserMemberOf -UserId $user.Id -All)
    Write-Host "Group/directory memberships to review manually: $($memberships.Count)"
    foreach ($membership in $memberships) {
        Write-Host "  - $($membership.Id)"
    }
    $actions.Add("GroupMembershipsReported:$($memberships.Count)")
}
catch {
    Write-Warning "Could not list group memberships: $($_.Exception.Message). Check them manually in Entra ID."
}

Write-OffboardingLog -Mode 'Executed' -Actions $actions.ToArray()
Write-Warning 'Script steps complete. Finish the manual runbook steps (mailbox, OneDrive, devices, ticket notes) before closing the offboarding ticket.'
