<#
.SYNOPSIS
    Reports Microsoft 365 licence SKUs: purchased, consumed, available.

.DESCRIPTION
    Read-only licence inventory built on the Microsoft Graph
    PowerShell SDK (Get-MgSubscribedSku). Flags SKUs with unassigned
    units (possible waste) and SKUs that are fully consumed (the next
    joiner will fail licence assignment).

    DRY-RUN BY DEFAULT: without -Live the script connects to nothing.
    It prints the Graph query it would run and returns clearly
    labelled sample rows. Add -Live only in a tenant you are
    authorised to administer, ideally a development tenant first.
    -WhatIf also forces dry-run.

    This script never assigns, removes or purchases licences.

.PARAMETER Live
    Connect to Microsoft Graph and query the real tenant. Without this
    switch the script runs in dry-run/mock mode.

.PARAMETER ExportCsv
    Optional path to also write the report to a CSV file. The CSV
    shape matches samples/licenses.csv except for pricing: add a
    unit_price_nzd_monthly column before feeding it to the Python
    analyser for a waste estimate.

.EXAMPLE
    .\Get-LicenseReport.ps1
    Dry-run: shows the planned query and sample output. No connection.

.EXAMPLE
    .\Get-LicenseReport.ps1 -Live -ExportCsv .\licenses.csv
    Queries the tenant and exports the licence inventory to CSV.

.NOTES
    Author: Moosa Masoom. Lab/portfolio project - see README.md.
    Least-privilege delegated Graph scope requested with -Live:
      Organization.Read.All
    No credentials or tenant IDs are stored in this script; sign-in
    is interactive via Connect-MgGraph.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$Live,

    [string]$ExportCsv
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-LicenceStatus {
    param(
        [int]$AvailableUnits,
        [int]$TotalUnits
    )
    if ($TotalUnits -eq 0) { return 'NoUnitsPurchased' }
    if ($AvailableUnits -le 0) { return 'FullyConsumed' }
    if ($AvailableUnits -ge 5) { return 'ReviewUnassignedUnits' }
    return 'OK'
}

if (-not $Live -or $WhatIfPreference) {
    Write-Host 'DRY RUN - no connection will be made and nothing will be changed.'
    Write-Host 'Planned query: Get-MgSubscribedSku -All'
    Write-Host 'Sample output (fictional data):'
    $sample = @(
        [pscustomobject]@{
            SkuPartNumber  = 'SPB'
            SkuId          = 'sample-sku-id-1'
            TotalUnits     = 10
            ConsumedUnits  = 4
            AvailableUnits = 6
            Status         = Get-LicenceStatus -AvailableUnits 6 -TotalUnits 10
            Mode           = 'DryRunSample'
        },
        [pscustomobject]@{
            SkuPartNumber  = 'O365_BUSINESS_PREMIUM'
            SkuId          = 'sample-sku-id-2'
            TotalUnits     = 10
            ConsumedUnits  = 10
            AvailableUnits = 0
            Status         = Get-LicenceStatus -AvailableUnits 0 -TotalUnits 10
            Mode           = 'DryRunSample'
        }
    )
    if ($ExportCsv) {
        Write-Warning "Dry run: CSV export to '$ExportCsv' skipped. Re-run with -Live to export real data."
    }
    return $sample
}

if (-not (Get-Module -ListAvailable -Name 'Microsoft.Graph.Identity.DirectoryManagement')) {
    throw 'Microsoft.Graph.Identity.DirectoryManagement module not found. Install it with: Install-Module Microsoft.Graph -Scope CurrentUser'
}
Import-Module Microsoft.Graph.Identity.DirectoryManagement

Write-Warning 'Connecting to Microsoft Graph (read-only scope: Organization.Read.All).'
Connect-MgGraph -Scopes 'Organization.Read.All'

$skus = Get-MgSubscribedSku -All

$report = foreach ($sku in $skus) {
    $total = 0
    if ($null -ne $sku.PrepaidUnits) { $total = [int]$sku.PrepaidUnits.Enabled }
    $consumed = [int]$sku.ConsumedUnits
    $available = $total - $consumed
    [pscustomobject]@{
        SkuPartNumber  = $sku.SkuPartNumber
        SkuId          = $sku.SkuId
        TotalUnits     = $total
        ConsumedUnits  = $consumed
        AvailableUnits = $available
        Status         = Get-LicenceStatus -AvailableUnits $available -TotalUnits $total
        Mode           = 'Live'
    }
}

$report = @($report | Sort-Object -Property SkuPartNumber)

if ($ExportCsv) {
    if ($PSCmdlet.ShouldProcess($ExportCsv, 'Export licence report to CSV')) {
        $report | Export-Csv -Path $ExportCsv -NoTypeInformation -Encoding UTF8
        Write-Host "Exported $($report.Count) row(s) to $ExportCsv"
    }
}

Write-Warning 'Report only - no licences were changed. Unassigned units are a prompt to review, not proof of waste (they may be held for planned joiners).'
return $report
