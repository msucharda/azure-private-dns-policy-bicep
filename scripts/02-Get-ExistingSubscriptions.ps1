<#
.SYNOPSIS
    Step 2a: Discover all pre-existing subscriptions under a Management Group and export them for exemption.

.DESCRIPTION
    Recursively walks the target Management Group hierarchy and lists every currently attached subscription.
    Use the output as input to 03-Deploy-PrivateDnsPolicy.ps1 (or infra/policy/main.bicepparam) so that
    all existing subscriptions receive explicit Waiver Policy Exemptions and only newly created subscriptions
    are governed by Deploy-Private-DNS-Zones.

.EXAMPLE
    .\scripts\02-Get-ExistingSubscriptions.ps1 `
      -ManagementGroupId "landingzones" `
      -OutputJsonPath ".\existing-subscriptions.json"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ManagementGroupId,

    [string]$OutputJsonPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI (az) is required but was not found on PATH.'
}

function Collect-Subscriptions {
    param(
        [Parameter(Mandatory)]
        $Node,
        [string]$ParentMgName
    )

    $results = @()
    if ($Node.type -eq '/subscriptions') {
        $results += [PSCustomObject]@{
            SubscriptionId        = $Node.name
            DisplayName           = $Node.displayName
            ParentManagementGroup = $ParentMgName
        }
    }

    if ($Node.PSObject.Properties.Name -contains 'children' -and $null -ne $Node.children) {
        foreach ($child in $Node.children) {
            $nextParent = if ($Node.type -eq 'Microsoft.Management/managementGroups') { $Node.name } else { $ParentMgName }
            $results += Collect-Subscriptions -Node $child -ParentMgName $nextParent
        }
    }
    return $results
}

Write-Host "Discovering existing subscriptions under Management Group '$ManagementGroupId'..." -ForegroundColor Cyan
$mgJson = az account management-group show `
    --name $ManagementGroupId `
    --expand `
    --recurse `
    --only-show-errors `
    -o json

if ($LASTEXITCODE -ne 0) {
    throw "Failed to inspect Management Group '$ManagementGroupId'. Verify 'az login' and Management Group Reader permissions."
}

$mg = $mgJson | ConvertFrom-Json
$subs = @(Collect-Subscriptions -Node $mg -ParentMgName $ManagementGroupId | Sort-Object DisplayName, SubscriptionId -Unique)

Write-Host "`nFound $($subs.Count) existing subscription(s) under '$ManagementGroupId':" -ForegroundColor Green
if ($subs.Count -gt 0) {
    $subs | Format-Table -AutoSize
}

Write-Host 'Bicep parameter snippet (infra/policy/main.bicepparam):' -ForegroundColor Yellow
Write-Host 'param exemptSubscriptionIds = ['
foreach ($s in $subs) {
    Write-Host "  '$($s.SubscriptionId)' // $($s.DisplayName) (parent MG: $($s.ParentManagementGroup))"
}
Write-Host ']'

if (-not [string]::IsNullOrWhiteSpace($OutputJsonPath)) {
    $payload = [ordered]@{
        managementGroupId     = $ManagementGroupId
        capturedAtUtc         = (Get-Date).ToUniversalTime().ToString('o')
        exemptSubscriptionIds = @($subs | ForEach-Object { $_.SubscriptionId })
        subscriptions         = $subs
    }
    $payload | ConvertTo-Json -Depth 5 | Set-Content -Path $OutputJsonPath -Encoding utf8
    Write-Host "`nSaved exemption snapshot to '$OutputJsonPath'." -ForegroundColor Green
    Write-Host "Pass -ExemptionsFile '$OutputJsonPath' to .\scripts\03-Deploy-PrivateDnsPolicy.ps1." -ForegroundColor Cyan
}
