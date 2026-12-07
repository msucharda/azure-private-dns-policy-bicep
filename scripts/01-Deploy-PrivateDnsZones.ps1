<#
.SYNOPSIS
    Step 1: Deploy all CAF Private Link Private DNS zones into the centralized hub/connectivity subscription.

.DESCRIPTION
    Idempotently creates the target Resource Group (optional), all 84 CAF Private DNS zones
    (expanded for PrimaryRegion plus any AdditionalRegions), and optional VNet links.
    Run this script BEFORE deploying the Management Group policy initiative (03-Deploy-PrivateDnsPolicy.ps1).

.EXAMPLE
    .\scripts\01-Deploy-PrivateDnsZones.ps1 `
      -SubscriptionId "00000000-0000-0000-0000-000000000000" `
      -ResourceGroupName "rg-connectivity-private-dns" `
      -Location "westeurope" `
      -WhatIf
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')]
    [string]$SubscriptionId,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ResourceGroupName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$Location,

    [string]$PrimaryRegion = $Location,

    [string[]]$AdditionalRegions = @(),

    [string[]]$VirtualNetworkIdsToLink = @(),

    [string[]]$ExcludeZones = @(),

    [string[]]$AdditionalZones = @(),

    [bool]$CreateResourceGroup = $true,

    [string]$DeploymentName = "caf-private-dns-zones-$(Get-Date -Format 'yyyyMMdd-HHmmss')",

    [switch]$WhatIf
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$templateFile = Join-Path $repoRoot 'infra\dns-zones\main.bicep'
$catalogFile = Join-Path $repoRoot 'infra\dns-zones\caf-zones.json'

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI (az) is required but was not found on PATH.'
}

$catalog = Get-Content -Path $catalogFile -Raw | ConvertFrom-Json
$validRegions = @($catalog.regionShortNames.PSObject.Properties.Name)
foreach ($region in (@($PrimaryRegion) + $AdditionalRegions)) {
    $norm = $region.ToLowerInvariant()
    if ($norm -notin $validRegions) {
        throw "Region '$region' is not in the CAF/ALZ region short-name table (infra/dns-zones/caf-zones.json)."
    }
}

Write-Host "Verifying Azure CLI access to connectivity subscription '$SubscriptionId'..." -ForegroundColor Cyan
$subJson = az account show --subscription $SubscriptionId --only-show-errors -o json
if ($LASTEXITCODE -ne 0) {
    throw "Cannot access subscription '$SubscriptionId'. Run 'az login' and verify permissions."
}
$sub = $subJson | ConvertFrom-Json
Write-Host "  Subscription: $($sub.name) ($($sub.id)) | Tenant: $($sub.tenantId)"

$paramObject = @{
    '$schema'        = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion   = '1.0.0.0'
    parameters       = @{
        resourceGroupName       = @{ value = $ResourceGroupName }
        resourceGroupLocation   = @{ value = $Location.ToLowerInvariant() }
        createResourceGroup     = @{ value = $CreateResourceGroup }
        primaryRegion           = @{ value = $PrimaryRegion.ToLowerInvariant() }
        additionalRegions       = @{ value = @($AdditionalRegions | ForEach-Object { $_.ToLowerInvariant() }) }
        virtualNetworkIdsToLink = @{ value = @($VirtualNetworkIdsToLink) }
        excludeZones            = @{ value = @($ExcludeZones) }
        additionalZones         = @{ value = @($AdditionalZones) }
    }
}

$tempDir = if ($env:LOCALAPPDATA -and (Test-Path (Join-Path $env:LOCALAPPDATA 'Temp'))) {
    Join-Path $env:LOCALAPPDATA 'Temp'
} else {
    [System.IO.Path]::GetTempPath()
}
$tempParamFile = Join-Path $tempDir "caf-dns-zones-params-$([guid]::NewGuid().ToString('N')).json"
try {
    $paramObject | ConvertTo-Json -Depth 10 | Set-Content -Path $tempParamFile -Encoding utf8

    if ($WhatIf) {
        Write-Host "Running What-If preview for CAF Private DNS zones in '$ResourceGroupName'..." -ForegroundColor Yellow
        az deployment sub what-if `
            --subscription $SubscriptionId `
            --name $DeploymentName `
            --location $Location `
            --template-file $templateFile `
            --parameters "@$tempParamFile" `
            --only-show-errors
        if ($LASTEXITCODE -ne 0) {
            throw 'What-If preview failed.'
        }
    }
    else {
        Write-Host "Deploying CAF Private DNS zones into '$ResourceGroupName' (primaryRegion=$($PrimaryRegion.ToLowerInvariant()))..." -ForegroundColor Cyan
        $resultJson = az deployment sub create `
            --subscription $SubscriptionId `
            --name $DeploymentName `
            --location $Location `
            --template-file $templateFile `
            --parameters "@$tempParamFile" `
            --only-show-errors `
            -o json
        if ($LASTEXITCODE -ne 0) {
            throw 'Private DNS zones deployment failed.'
        }

        $result = $resultJson | ConvertFrom-Json
        $deployedCount = $result.properties.outputs.deployedZoneCount.value
        Write-Host "Successfully deployed $deployedCount CAF Private DNS zones in '$ResourceGroupName'." -ForegroundColor Green
        Write-Host "Next step: run .\scripts\02-Get-ExistingSubscriptions.ps1 -ManagementGroupId <target-mg-id>" -ForegroundColor Cyan
    }
}
finally {
    if (Test-Path $tempParamFile) {
        try { [System.IO.File]::Delete($tempParamFile) } catch { }
    }
}
