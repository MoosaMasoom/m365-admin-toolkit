<#
.SYNOPSIS
    Reports Intune devices that are non-compliant or have not synced
    recently.

.DESCRIPTION
    Read-only device report built on the Microsoft Graph PowerShell
    SDK (Get-MgDeviceManagementManagedDevice). A device is reported
    when its compliance state is anything other than "compliant", or
    when it has not checked in for -StaleSyncDays days (a device that
    never syncs cannot be trusted to be compliant, patched or wiped).

    DRY-RUN BY DEFAULT: without -Live the script connects to nothing.
    It prints the Graph query it would run and returns clearly
    labelled sample rows. Add -Live only in a tenant you are
    authorised to administer, ideally a development tenant first.
    -WhatIf also forces dry-run.

    This script never wipes, retires, locks or modifies any device.

.PARAMETER StaleSyncDays
    Days since last Intune sync before a device is flagged.
    Default: 30.

.PARAMETER Live
    Connect to Microsoft Graph and query the real tenant. Without this
    switch the script runs in dry-run/mock mode.

.PARAMETER ExportCsv
    Optional path to also write the report to a CSV file.

.EXAMPLE
    .\Get-IntuneDeviceCompliance.ps1
    Dry-run: shows the planned query and sample output. No connection.

.EXAMPLE
    .\Get-IntuneDeviceCompliance.ps1 -Live -StaleSyncDays 14
    Queries the tenant for devices non-compliant or unsynced 14+ days.

.NOTES
    Author: Moosa Masoom. Lab/portfolio project - see README.md.
    Least-privilege delegated Graph scope requested with -Live:
      DeviceManagementManagedDevices.Read.All
    No credentials or tenant IDs are stored in this script; sign-in
    is interactive via Connect-MgGraph.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateRange(1, 3650)]
    [int]$StaleSyncDays = 30,

    [switch]$Live,

    [string]$ExportCsv
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $Live -or $WhatIfPreference) {
    Write-Host 'DRY RUN - no connection will be made and nothing will be changed.'
    Write-Host 'Planned query: Get-MgDeviceManagementManagedDevice -All -Property Id, DeviceName, UserPrincipalName, OperatingSystem, ComplianceState, LastSyncDateTime, OsVersion, ManagedDeviceOwnerType'
    Write-Host "Filter: compliance state is not 'compliant', or last sync is $StaleSyncDays+ days ago."
    Write-Host 'Sample output (fictional data):'
    $sample = @(
        [pscustomobject]@{
            DeviceName        = 'LAP-SAMPLE-01'
            UserPrincipalName = 'sample.user@example.co.nz'
            Platform          = 'Windows'
            ComplianceState   = 'noncompliant'
            LastSync          = (Get-Date).AddDays(-$StaleSyncDays - 5)
            DaysSinceSync     = $StaleSyncDays + 5
            OsVersion         = '10.0.22631'
            Ownership         = 'company'
            Issue             = 'NonCompliant;StaleSync'
            Mode              = 'DryRunSample'
        }
    )
    if ($ExportCsv) {
        Write-Warning "Dry run: CSV export to '$ExportCsv' skipped. Re-run with -Live to export real data."
    }
    return $sample
}

if (-not (Get-Module -ListAvailable -Name 'Microsoft.Graph.DeviceManagement')) {
    throw 'Microsoft.Graph.DeviceManagement module not found. Install it with: Install-Module Microsoft.Graph -Scope CurrentUser'
}
Import-Module Microsoft.Graph.DeviceManagement

Write-Warning 'Connecting to Microsoft Graph (read-only scope: DeviceManagementManagedDevices.Read.All).'
Connect-MgGraph -Scopes 'DeviceManagementManagedDevices.Read.All'

$properties = @(
    'Id', 'DeviceName', 'UserPrincipalName', 'OperatingSystem',
    'ComplianceState', 'LastSyncDateTime', 'OsVersion',
    'ManagedDeviceOwnerType'
)
$devices = Get-MgDeviceManagementManagedDevice -All -Property $properties

$report = foreach ($device in $devices) {
    $issues = @()
    if ($device.ComplianceState -ne 'compliant') { $issues += 'NonCompliant' }

    $daysSinceSync = $null
    if ($null -ne $device.LastSyncDateTime) {
        $daysSinceSync = [int]((Get-Date) - [datetime]$device.LastSyncDateTime).TotalDays
        if ($daysSinceSync -ge $StaleSyncDays) { $issues += 'StaleSync' }
    }
    else {
        $issues += 'NeverSynced'
    }

    if ($issues.Count -gt 0) {
        [pscustomobject]@{
            DeviceName        = $device.DeviceName
            UserPrincipalName = $device.UserPrincipalName
            Platform          = $device.OperatingSystem
            ComplianceState   = $device.ComplianceState
            LastSync          = $device.LastSyncDateTime
            DaysSinceSync     = $daysSinceSync
            OsVersion         = $device.OsVersion
            Ownership         = $device.ManagedDeviceOwnerType
            Issue             = $issues -join ';'
            Mode              = 'Live'
        }
    }
}

$report = @($report | Sort-Object -Property DaysSinceSync -Descending)

if ($ExportCsv) {
    if ($PSCmdlet.ShouldProcess($ExportCsv, 'Export device compliance report to CSV')) {
        $report | Export-Csv -Path $ExportCsv -NoTypeInformation -Encoding UTF8
        Write-Host "Exported $($report.Count) row(s) to $ExportCsv"
    }
}

Write-Warning 'Report only - no devices were changed. Follow the compliance triage runbook before contacting users or wiping anything.'
return $report
