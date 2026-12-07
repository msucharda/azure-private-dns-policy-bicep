<#
.SYNOPSIS
    Audit and list Policy Exemptions vs. governed (new) subscriptions under the target Management Group.

.DESCRIPTION
    Walks all subscriptions currently attached under the target Management Group, queries
    Microsoft.Authorization/policyExemptions on each subscription, and prints a unified status table
    showing which subscriptions are Exempt (pre-existing) and which are Governed (newly created).

.EXAMPLE
    .\scripts\04-Get-PolicyExemptions.ps1 -ManagementGroupId "landingzones"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ManagementGroupId,

    [ValidateLength(1, 24)]
    [string]$PolicyAssignmentName = 'Deploy-Private-DNS-Zones',

    [switch]$AsJson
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

$expectedAssignmentId = "/providers/Microsoft.Management/managementGroups/$ManagementGroupId/providers/Microsoft.Authorization/policyAssignments/$PolicyAssignmentName"

$mgJson = az account management-group show `
    --name $ManagementGroupId `
    --expand `
    --recurse `
    --only-show-errors `
    -o json
if ($LASTEXITCODE -ne 0) {
    throw "Failed to inspect Management Group '$ManagementGroupId'."
}

$subs = @(Collect-Subscriptions -Node ($mgJson | ConvertFrom-Json) -ParentMgName $ManagementGroupId | Sort-Object DisplayName, SubscriptionId -Unique)

$report = @()
foreach ($sub in $subs) {
    $url = "https://management.azure.com/subscriptions/$($sub.SubscriptionId)/providers/Microsoft.Authorization/policyExemptions?api-version=2022-07-01-preview"
    $raw = az rest --method get --url $url --only-show-errors -o json 2>$null
    $matching = @()
    if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($raw)) {
        $items = @(($raw | ConvertFrom-Json).value)
        $matching = @($items | Where-Object {
            $_.properties.policyAssignmentId -ieq $expectedAssignmentId
        })
    }

    if ($matching.Count -gt 0) {
        foreach ($ex in $matching) {
            $expires = if ($ex.properties.PSObject.Properties.Name -contains 'expiresOn' -and $null -ne $ex.properties.expiresOn) {
                $ex.properties.expiresOn
            } else {
                'Never'
            }
            $report += [PSCustomObject]@{
                SubscriptionName      = $sub.DisplayName
                SubscriptionId        = $sub.SubscriptionId
                ParentManagementGroup = $sub.ParentManagementGroup
                Status                = 'Exempt'
                ExemptionName         = $ex.name
                Category              = $ex.properties.exemptionCategory
                ExpiresOn             = $expires
            }
        }
    }
    else {
        $report += [PSCustomObject]@{
            SubscriptionName      = $sub.DisplayName
            SubscriptionId        = $sub.SubscriptionId
            ParentManagementGroup = $sub.ParentManagementGroup
            Status                = 'Governed'
            ExemptionName         = '-'
            Category              = '-'
            ExpiresOn             = '-'
        }
    }
}

if ($AsJson) {
    $report | ConvertTo-Json -Depth 5
    return
}

$exemptCount = @($report | Where-Object { $_.Status -eq 'Exempt' } | Select-Object -ExpandProperty SubscriptionId -Unique).Count
$governedCount = @($report | Where-Object { $_.Status -eq 'Governed' }).Count

Write-Host "`nPolicy Assignment: $expectedAssignmentId" -ForegroundColor Cyan
Write-Host "Subscriptions under '$ManagementGroupId': $($subs.Count) total | $exemptCount Exempt | $governedCount Governed (auto-registering new PEs)`n" -ForegroundColor Green

if ($report.Count -gt 0) {
    $report | Format-Table -AutoSize
}
else {
    Write-Host 'No subscriptions found under this Management Group.'
}
