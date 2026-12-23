<#
.SYNOPSIS
    Reports enabled Entra ID accounts with no recent sign-in.

.DESCRIPTION
    Read-only report of stale Microsoft 365 / Entra ID user accounts,
    built on the Microsoft Graph PowerShell SDK (Get-MgUser).

    DRY-RUN BY DEFAULT: without -Live the script connects to nothing.
    It prints the Graph query it would run and returns two clearly
    labelled sample rows, so the output shape can be reviewed safely.
    Add -Live only in a tenant you are authorised to administer,
    ideally a development tenant first. -WhatIf also forces dry-run.

    This script never disables, deletes or modifies any account.
    Confirm with the account owner or their manager before acting on
    anything it reports (see docs/runbooks.md).

.PARAMETER StaleDays
    Days without a sign-in before an enabled account is reported as
    stale. Default: 90.

.PARAMETER Live
    Connect to Microsoft Graph and query the real tenant. Without this
    switch the script runs in dry-run/mock mode.

.PARAMETER IncludeDisabled
    Also report disabled accounts. By default only enabled accounts
    are reported, because disabled accounts are not a sign-in risk.

.PARAMETER ExportCsv
    Optional path to also write the report to a CSV file.

.EXAMPLE
    .\Get-StaleUsers.ps1
    Dry-run: shows the planned query and sample output. No connection.

.EXAMPLE
    .\Get-StaleUsers.ps1 -Live -StaleDays 60 -ExportCsv .\stale-users.csv
    Queries the tenant for accounts idle 60+ days and exports a CSV.

.NOTES
    Author: Moosa Masoom. Lab/portfolio project - see README.md.
    Least-privilege delegated Graph scopes requested with -Live:
      User.Read.All, AuditLog.Read.All
    Sign-in activity (signInActivity) also requires an Entra ID P1/P2
    licence in the tenant. No credentials or tenant IDs are stored in
    this script; sign-in is interactive via Connect-MgGraph.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateRange(1, 3650)]
    [int]$StaleDays = 90,

    [switch]$Live,

    [switch]$IncludeDisabled,

    [string]$ExportCsv
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$cutoff = (Get-Date).AddDays(-$StaleDays)

if (-not $Live -or $WhatIfPreference) {
    Write-Host 'DRY RUN - no connection will be made and nothing will be changed.'
    Write-Host "Planned query: Get-MgUser -All -Property Id, DisplayName, UserPrincipalName, AccountEnabled, Department, CreatedDateTime, SignInActivity, AssignedLicenses"
    Write-Host "Filter: enabled accounts with last sign-in before $($cutoff.ToString('yyyy-MM-dd')) ($StaleDays days), or never signed in and created before that date."
    Write-Host 'Sample output (fictional data):'
    $sample = @(
        [pscustomobject]@{
            DisplayName       = 'Sample Stale User'
            UserPrincipalName = 'sample.stale@example.co.nz'
            Department        = 'Sales'
            AccountEnabled    = $true
            LastSignIn        = $cutoff.AddDays(-30)
            DaysIdle          = $StaleDays + 30
            LicenceCount      = 1
            Mode              = 'DryRunSample'
        }
    )
    if ($ExportCsv) {
        Write-Warning "Dry run: CSV export to '$ExportCsv' skipped. Re-run with -Live to export real data."
    }
    return $sample
}

if (-not (Get-Module -ListAvailable -Name 'Microsoft.Graph.Users')) {
    throw 'Microsoft.Graph.Users module not found. Install it with: Install-Module Microsoft.Graph -Scope CurrentUser'
}
Import-Module Microsoft.Graph.Users

Write-Warning 'Connecting to Microsoft Graph (read-only scopes: User.Read.All, AuditLog.Read.All).'
Connect-MgGraph -Scopes 'User.Read.All', 'AuditLog.Read.All'

$properties = @(
    'Id', 'DisplayName', 'UserPrincipalName', 'AccountEnabled',
    'Department', 'CreatedDateTime', 'SignInActivity', 'AssignedLicenses'
)
$users = Get-MgUser -All -Property $properties

$report = foreach ($user in $users) {
    if (-not $IncludeDisabled -and -not $user.AccountEnabled) { continue }

    $lastSignIn = $null
    if ($null -ne $user.SignInActivity) {
        $lastSignIn = $user.SignInActivity.LastSignInDateTime
    }

    $isStale = $false
    $daysIdle = $null
    if ($null -ne $lastSignIn) {
        $daysIdle = [int]((Get-Date) - [datetime]$lastSignIn).TotalDays
        $isStale = $daysIdle -ge $StaleDays
    }
    elseif ($null -ne $user.CreatedDateTime) {
        # Never signed in: only flag once the account itself is old
        # enough, so a brand-new joiner is not reported.
        $daysIdle = [int]((Get-Date) - [datetime]$user.CreatedDateTime).TotalDays
        $isStale = $daysIdle -ge $StaleDays
    }

    if ($isStale) {
        [pscustomobject]@{
            DisplayName       = $user.DisplayName
            UserPrincipalName = $user.UserPrincipalName
            Department        = $user.Department
            AccountEnabled    = $user.AccountEnabled
            LastSignIn        = $lastSignIn
            DaysIdle          = $daysIdle
            LicenceCount      = @($user.AssignedLicenses).Count
            Mode              = 'Live'
        }
    }
}

$report = @($report | Sort-Object -Property DaysIdle -Descending)

if ($ExportCsv) {
    if ($PSCmdlet.ShouldProcess($ExportCsv, 'Export stale-user report to CSV')) {
        $report | Export-Csv -Path $ExportCsv -NoTypeInformation -Encoding UTF8
        Write-Host "Exported $($report.Count) row(s) to $ExportCsv"
    }
}

Write-Warning 'Report only - no accounts were changed. Confirm with each owner/manager before disabling anything.'
return $report
