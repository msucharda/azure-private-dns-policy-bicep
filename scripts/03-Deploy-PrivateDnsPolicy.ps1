<#
.SYNOPSIS
    Step 2b: Deploy the Management Group Private DNS Policy Initiative, simplified RBAC, and exemptions for existing subscriptions.

.DESCRIPTION
    1. Preflight checks that the centralized hub Private DNS resource group and all required ALZ Private DNS zones exist.
    2. Safety check verifies existing subscriptions under the target Management Group are explicitly exempted (unless -AllowNoExemptions is passed).
    3. Deploys infra/policy/main.bicep at Management Group scope:
       - 3 custom ALZ v2.6.1 policy definitions (CognitiveServices/Foundry 3-zone, Generic, Generic-MultiZone)
       - ALZ v2.6.1 Deploy-Private-DNS-Zones initiative extended with location-scoped regional policies
         (Backup, Container Apps, Data Explorer, Managed Prometheus) for DnsZoneRegion plus AdditionalDnsZoneRegions
       - MG-scoped Policy Assignment with System-Assigned Managed Identity
       - Simplified RBAC: Network Contributor on target MG + Private DNS Zone Contributor on hub DNS RG
       - Explicit Waiver Policy Exemptions on every existing subscription listed in -ExemptSubscriptionIds / -ExemptionsFile
    4. Intentionally creates NO remediation tasks so existing workloads remain untouched.

.EXAMPLE
    .\scripts\03-Deploy-PrivateDnsPolicy.ps1 `
      -ManagementGroupId "landingzones" `
      -DnsZoneSubscriptionId "00000000-0000-0000-0000-000000000000" `
      -DnsZoneResourceGroupName "rg-connectivity-private-dns" `
      -DnsZoneRegion "westeurope" `
      -AdditionalDnsZoneRegions @("swedencentral") `
      -ExemptionsFile ".\existing-subscriptions.json" `
      -WhatIf
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ManagementGroupId,

    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
    [string]$DnsZoneSubscriptionId,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$DnsZoneResourceGroupName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$DnsZoneRegion,

    [Alias('AdditionalRegions')]
    [string[]]$AdditionalDnsZoneRegions = @(),

    [string]$IdentityLocation = $DnsZoneRegion,

    [ValidateLength(1, 24)]
    [string]$PolicyAssignmentName = 'Deploy-Private-DNS-Zones',

    [ValidateSet('DeployIfNotExists', 'Disabled')]
    [string]$PolicyEffect = 'DeployIfNotExists',

    [ValidateSet('Default', 'DoNotEnforce')]
    [string]$EnforcementMode = 'Default',

    [string[]]$ExemptSubscriptionIds = @(),

    [string]$ExemptionsFile = '',

    [ValidateLength(1, 64)]
    [string]$ExemptionName = 'exempt-existing-private-dns',

    [ValidateSet('Waiver', 'Mitigated')]
    [string]$ExemptionCategory = 'Waiver',

    [string]$ExemptionExpiresOn = '',

    [string[]]$NotScopes = @(),

    [bool]$CreateRoleAssignments = $true,

    [switch]$SkipZonePreflight,

    [switch]$AllowNoExemptions,

    [string]$DeploymentName = "deploy-private-dns-policy-$(Get-Date -Format 'yyyyMMdd-HHmmss')",

    [switch]$WhatIf
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$templateFile = Join-Path $repoRoot 'infra\policy\main.bicep'
$initiativeFile = Join-Path $repoRoot 'infra\policy\definitions\Deploy-Private-DNS-Zones.json'

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI (az) is required but was not found on PATH.'
}

$regionLower = $DnsZoneRegion.ToLowerInvariant()
$initiative = Get-Content -Path $initiativeFile -Raw | ConvertFrom-Json
$regionCodes = $initiative.properties.parameters.dnzZoneRegionShortNames.defaultValue

$additionalRegionsList = [System.Collections.Generic.List[string]]::new()
$seenRegions = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$allRegionsList = [System.Collections.Generic.List[string]]::new()

foreach ($region in (@($DnsZoneRegion) + @($AdditionalDnsZoneRegions))) {
    if ([string]::IsNullOrWhiteSpace($region)) { continue }
    $norm = $region.Trim().ToLowerInvariant()
    if (-not ($regionCodes.PSObject.Properties.Name -contains $norm) -or $norm -eq 'changeme') {
        throw "Region '$region' is not supported by Deploy-Private-DNS-Zones.json."
    }
    if ($seenRegions.Add($norm)) {
        [void]$allRegionsList.Add($norm)
        if ($norm -ne $regionLower) {
            [void]$additionalRegionsList.Add($norm)
        }
    }
}
$normalizedRegions = @($allRegionsList)
$additionalRegionsNormalized = @($additionalRegionsList)

# Merge exempt subscription IDs from CLI parameter and optional snapshot file
$resolvedExemptIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($id in $ExemptSubscriptionIds) {
    if (-not [string]::IsNullOrWhiteSpace($id)) { [void]$resolvedExemptIds.Add($id.Trim()) }
}
if (-not [string]::IsNullOrWhiteSpace($ExemptionsFile)) {
    if (-not (Test-Path $ExemptionsFile)) {
        throw "ExemptionsFile '$ExemptionsFile' does not exist."
    }
    $snapshot = Get-Content -Path $ExemptionsFile -Raw | ConvertFrom-Json
    foreach ($id in @($snapshot.exemptSubscriptionIds)) {
        if (-not [string]::IsNullOrWhiteSpace($id)) { [void]$resolvedExemptIds.Add($id.Trim()) }
    }
}
$exemptArray = @($resolvedExemptIds | Sort-Object)

# Preflight 1: verify all required ALZ + multi-region Private DNS zones already exist in the hub RG
if (-not $SkipZonePreflight) {
    Write-Host "Preflight: verifying centralized Private DNS zones in '$DnsZoneSubscriptionId/$DnsZoneResourceGroupName'..." -ForegroundColor Cyan
    $zonesJson = az network private-dns zone list `
        --subscription $DnsZoneSubscriptionId `
        --resource-group $DnsZoneResourceGroupName `
        --query '[].name' `
        --only-show-errors `
        -o json
    if ($LASTEXITCODE -ne 0) {
        throw "Could not list Private DNS zones in '$DnsZoneSubscriptionId/$DnsZoneResourceGroupName'. Run 01-Deploy-PrivateDnsZones.ps1 first."
    }
    $existingZones = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($z in @($zonesJson | ConvertFrom-Json)) { [void]$existingZones.Add($z) }

    $zoneTemplates = [System.Collections.Generic.List[string]]::new()
    foreach ($prop in $initiative.properties.parameters.dnsZoneNames.defaultValue.PSObject.Properties) {
        $tpl = [string]$prop.Value
        if (-not [string]::IsNullOrWhiteSpace($tpl)) { [void]$zoneTemplates.Add($tpl) }
    }
    [void]$zoneTemplates.Add('privatelink.{regionName}.azurecontainerapps.io')
    [void]$zoneTemplates.Add('privatelink.{regionName}.prometheus.monitor.azure.com')

    $requiredZones = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($region in $normalizedRegions) {
        $code = $regionCodes.$region
        foreach ($tpl in $zoneTemplates) {
            $resolved = $tpl.Replace('{regionName}', $region).Replace('{regionCode}', $code)
            [void]$requiredZones.Add($resolved)
        }
    }

    $missingZones = @($requiredZones | Where-Object { -not $existingZones.Contains($_) } | Sort-Object)
    if ($missingZones.Count -gt 0) {
        Write-Host "Missing $($missingZones.Count) required Private DNS zone(s) in '$DnsZoneResourceGroupName' for regions [$($normalizedRegions -join ', ')]:" -ForegroundColor Red
        $missingZones | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
        throw 'Run .\scripts\01-Deploy-PrivateDnsZones.ps1 (with matching -PrimaryRegion and -AdditionalRegions) before deploying the policy initiative, or pass -SkipZonePreflight to override.'
    }
    Write-Host "  Preflight OK: all $($requiredZones.Count) required Private DNS zones exist for [$($normalizedRegions -join ', ')] (found $($existingZones.Count) total zones in RG)." -ForegroundColor Green
}

# Preflight 2: safety check so existing subscriptions are not forgotten
if ($exemptArray.Count -eq 0 -and -not $AllowNoExemptions) {
    Write-Host "Checking whether '$ManagementGroupId' already contains existing subscriptions..." -ForegroundColor Cyan
    $mgCheckJson = az account management-group show --name $ManagementGroupId --expand --recurse --only-show-errors -o json
    if ($LASTEXITCODE -eq 0) {
        $mgText = $mgCheckJson
        if ($mgText -match '"/subscriptions"') {
            throw "Management Group '$ManagementGroupId' already contains existing subscriptions, but no exemptions were supplied. Run .\scripts\02-Get-ExistingSubscriptions.ps1 first and pass -ExemptionsFile, or pass -AllowNoExemptions if you intentionally want all subscriptions governed."
        }
    }
}

Write-Host "Target Management Group : $ManagementGroupId" -ForegroundColor Cyan
Write-Host "Hub DNS Resource Group  : $DnsZoneSubscriptionId / $DnsZoneResourceGroupName (regions=$($normalizedRegions -join ', '))" -ForegroundColor Cyan
Write-Host "Policy Assignment       : $PolicyAssignmentName (effect=$PolicyEffect, enforcementMode=$EnforcementMode)" -ForegroundColor Cyan
Write-Host "Exempted Subscriptions  : $($exemptArray.Count)" -ForegroundColor Cyan
Write-Host "Remediation Tasks       : None (new subscriptions / new Private Endpoints only)" -ForegroundColor Cyan

$paramObject = @{
    '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion = '1.0.0.0'
    parameters     = @{
        dnsZoneSubscriptionId    = @{ value = $DnsZoneSubscriptionId }
        dnsZoneResourceGroupName = @{ value = $DnsZoneResourceGroupName }
        dnsZoneRegion            = @{ value = $regionLower }
        additionalDnsZoneRegions = @{ value = @($additionalRegionsNormalized) }
        identityLocation         = @{ value = $IdentityLocation.ToLowerInvariant() }
        policyAssignmentName     = @{ value = $PolicyAssignmentName }
        policyEffect             = @{ value = $PolicyEffect }
        enforcementMode          = @{ value = $EnforcementMode }
        exemptSubscriptionIds    = @{ value = $exemptArray }
        exemptionName            = @{ value = $ExemptionName }
        exemptionCategory        = @{ value = $ExemptionCategory }
        exemptionExpiresOn       = @{ value = $ExemptionExpiresOn }
        notScopes                = @{ value = @($NotScopes) }
        createRoleAssignments    = @{ value = $CreateRoleAssignments }
    }
}

$tempDir = if ($env:LOCALAPPDATA -and (Test-Path (Join-Path $env:LOCALAPPDATA 'Temp'))) {
    Join-Path $env:LOCALAPPDATA 'Temp'
} else {
    [System.IO.Path]::GetTempPath()
}
$tempParamFile = Join-Path $tempDir "caf-dns-policy-params-$([guid]::NewGuid().ToString('N')).json"
try {
    $paramObject | ConvertTo-Json -Depth 10 | Set-Content -Path $tempParamFile -Encoding utf8

    if ($WhatIf) {
        Write-Host "`nRunning Management Group What-If preview..." -ForegroundColor Yellow
        az deployment mg what-if `
            --management-group-id $ManagementGroupId `
            --name $DeploymentName `
            --location $IdentityLocation `
            --template-file $templateFile `
            --parameters "@$tempParamFile" `
            --only-show-errors
        if ($LASTEXITCODE -ne 0) {
            throw 'Management Group What-If preview failed.'
        }
    }
    else {
        Write-Host "`nDeploying Management Group Private DNS policy initiative, RBAC, and exemptions..." -ForegroundColor Cyan
        $resultJson = az deployment mg create `
            --management-group-id $ManagementGroupId `
            --name $DeploymentName `
            --location $IdentityLocation `
            --template-file $templateFile `
            --parameters "@$tempParamFile" `
            --only-show-errors `
            -o json
        if ($LASTEXITCODE -ne 0) {
            throw 'Management Group policy deployment failed.'
        }

        $outputs = ($resultJson | ConvertFrom-Json).properties.outputs
        Write-Host "`nDeployment succeeded." -ForegroundColor Green
        Write-Host "  Initiative ID        : $($outputs.initiativeId.value)"
        Write-Host "  Policy Assignment ID : $($outputs.policyAssignmentId.value)"
        Write-Host "  Managed Identity ID  : $($outputs.policyAssignmentPrincipalId.value)"
        Write-Host "  MG RBAC Assignment   : $($outputs.mgNetworkContributorRoleAssignmentId.value)"
        Write-Host "  DNS RG RBAC          : $($outputs.hubDnsRgRoleAssignmentId.value)"
        Write-Host "  Configured Regions   : $(@($outputs.configuredDnsZoneRegions.value) -join ', ')"

        $deployedExemptions = @($outputs.deployedExemptions.value)
        Write-Host "`nDeployed Policy Exemptions ($($deployedExemptions.Count)):" -ForegroundColor Green
        if ($deployedExemptions.Count -gt 0) {
            $deployedExemptions | Select-Object subscriptionId, name, exemptionCategory, expiresOn | Format-Table -AutoSize
        }
        else {
            Write-Host '  (none)'
        }
        Write-Host "Audit command: .\scripts\04-Get-PolicyExemptions.ps1 -ManagementGroupId '$ManagementGroupId' -PolicyAssignmentName '$PolicyAssignmentName'" -ForegroundColor Cyan
    }
}
finally {
    if (Test-Path $tempParamFile) {
        try { [System.IO.File]::Delete($tempParamFile) } catch { }
    }
}
