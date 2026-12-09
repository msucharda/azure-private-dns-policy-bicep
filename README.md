# Azure Private DNS Policy Initiative (Bicep, Management Group Scope)

Generic Bicep deployment package for centralized Azure Private Link DNS auto-registration at **Management Group** scope following the **Cloud Adoption Framework (CAF) / Azure Landing Zones (ALZ)** reference architecture.

## Design choices

- **All CAF Private DNS zones created first (Step 1)**: `infra/dns-zones/main.bicep` deploys all **84 CAF Private DNS zones** (78 global + 6 regional, covering the union of AVM `avm/ptn/network/private-link-private-dns-zones` and ALZ Library v2.6.1) into the centralized connectivity/hub subscription before the policy initiative is assigned.
- **Management Group policy initiative (Step 2)**: `infra/policy/main.bicep` deploys the vendored official **ALZ Library v2.6.1** (`Deploy-Private-DNS-Zones`, commit `8f5b9db5c624b2e16666ca57af87fbf3cc3b4a67`) extended for multi-region support:
  - **70 global policy references** from ALZ v2.6.1 (58 built-in + 12 references to 3 custom MG-scoped definitions: `Deploy-Private-DNS-CognitiveServices` with 3-zone Foundry/OpenAI/Cognitive Services support, `Deploy-Private-DNS-Generic`, and `Deploy-Private-DNS-Generic-MultiZone`).
  - **4 location-scoped regional policy references per configured region** (`dnsZoneRegion` + `additionalDnsZoneRegions`), generated via `Deploy-Private-DNS-Generic-MultiZone` (replacing the un-scoped preview built-in Backup policy): **Azure Backup** (`privatelink.{regionCode}.backup.windowsazure.com` + blob/queue), **Azure Container Apps** (`privatelink.{regionName}.azurecontainerapps.io`), **Azure Data Explorer** (`privatelink.{regionName}.kusto.windows.net` + blob/queue/table), and **Azure Managed Prometheus** (`privatelink.{regionName}.prometheus.monitor.azure.com`).
- **Simplified RBAC model**: Policy Assignment uses a **System-Assigned Managed Identity** with two built-in role assignments:
  1. `Network Contributor` (`4d97b98b-1d4f-4787-a291-c67834d212e7`) on the target Management Group.
  2. `Private DNS Zone Contributor` (`b12aa53e-6015-4669-85d0-8515ebb3ae7f`) on the centralized hub Private DNS Resource Group.
- **New subscriptions only (explicit exemptions, no remediation)**:
  - Pre-existing subscriptions under the target Management Group are discovered before deployment and receive explicit subscription-level **Policy Exemptions** (`Waiver`).
  - **No remediation tasks** are created or executed.
  - Every newly created (or newly moved) subscription under the Management Group automatically inherits `Deploy-Private-DNS-Zones` (`DeployIfNotExists`) for new Private Endpoints.

## Repository layout

```text
infra/
├── dns-zones/
│   ├── caf-zones.json                 # 84 CAF Private DNS zones + 78 ALZ region short codes
│   ├── main.bicep                     # Subscription-scoped: RG + CAF zones + optional VNet links
│   ├── main.bicepparam                # Example parameters
│   └── modules/private-dns-zones.bicep
└── policy/
    ├── main.bicep                     # MG-scoped: 3 custom defs + 71-policy initiative + assignment + RBAC + exemptions
    ├── main.bicepparam                # Example parameters
    ├── definitions/                   # Vendored ALZ Library v2.6.1 JSON definitions + MIT license
    └── modules/
        ├── dns-rg-rbac.bicep          # Hub DNS RG Private DNS Zone Contributor grant
        └── subscription-exemption.bicep
scripts/
├── 01-Deploy-PrivateDnsZones.ps1      # Step 1: Create all CAF Private DNS zones (supports -WhatIf)
├── 02-Get-ExistingSubscriptions.ps1   # Step 2a: Discover existing subscriptions under target MG
├── 03-Deploy-PrivateDnsPolicy.ps1     # Step 2b: Preflight zones + deploy MG policy, RBAC & exemptions (supports -WhatIf)
└── 04-Get-PolicyExemptions.ps1        # Audit: List Exempt vs. Governed subscriptions under target MG
tests/
└── validate_repo.py                   # Offline Bicep build, ARM escaping & CAF coverage verification
```

## Prerequisites

- **PowerShell 7+** (`pwsh`) and **Azure CLI** (`az`) with Bicep (`az bicep version`).
- Signed in to the customer tenant: `az login --tenant <tenant-id>`.
- Operator permissions:
  - **Connectivity/Hub subscription**: `Contributor` (or `Private DNS Zone Contributor` + RG create) and `User Access Administrator` (or `Role Based Access Control Administrator`) on the hub DNS Resource Group.
  - **Target Management Group**: `Resource Policy Contributor` and `User Access Administrator` (to assign `Network Contributor` to the policy Managed Identity and create subscription-level Policy Exemptions).

## Customer deployment runbook

### Step 1 — Create all CAF Private DNS zones in the hub/connectivity subscription

Preview first with `-WhatIf`, then deploy:

```powershell
# Preview
.\scripts\01-Deploy-PrivateDnsZones.ps1 `
  -SubscriptionId "<hub-connectivity-subscription-id>" `
  -ResourceGroupName "rg-connectivity-private-dns" `
  -Location "westeurope" `
  -PrimaryRegion "westeurope" `
  -WhatIf

# Deploy
.\scripts\01-Deploy-PrivateDnsZones.ps1 `
  -SubscriptionId "<hub-connectivity-subscription-id>" `
  -ResourceGroupName "rg-connectivity-private-dns" `
  -Location "westeurope" `
  -PrimaryRegion "westeurope"
```

Optional parameters:
- `-AdditionalRegions @("northeurope")` — creates regional CAF zones for extra regions.
- `-VirtualNetworkIdsToLink @("/subscriptions/.../virtualNetworks/vnet-hub")` — links all created Private DNS zones to hub/DNS-resolver VNets (`registrationEnabled = false`).
- `-CreateResourceGroup $false` — uses an existing Resource Group without modifying it.

### Step 2 — Snapshot existing subscriptions under the target Management Group

List all pre-existing subscriptions under the target Management Group (recursively) and export them to a snapshot file so they are explicitly exempted:

```powershell
.\scripts\02-Get-ExistingSubscriptions.ps1 `
  -ManagementGroupId "<target-mg-id>" `
  -OutputJsonPath ".\existing-subscriptions.json"
```

Review the printed table and `existing-subscriptions.json`. Remove any subscription from the JSON only if you want it governed immediately.

### Step 3 — Deploy the Management Group initiative, simplified RBAC, and exemptions

`03-Deploy-PrivateDnsPolicy.ps1` runs a preflight check confirming all required ALZ Private DNS zones already exist in the hub Resource Group, verifies exemptions are supplied when the Management Group already contains subscriptions, and deploys `infra/policy/main.bicep` without triggering remediation:

```powershell
# Preview
.\scripts\03-Deploy-PrivateDnsPolicy.ps1 `
  -ManagementGroupId "<target-mg-id>" `
  -DnsZoneSubscriptionId "<hub-connectivity-subscription-id>" `
  -DnsZoneResourceGroupName "rg-connectivity-private-dns" `
  -DnsZoneRegion "westeurope" `
  -AdditionalDnsZoneRegions @("swedencentral") `
  -ExemptionsFile ".\existing-subscriptions.json" `
  -WhatIf

# Deploy
.\scripts\03-Deploy-PrivateDnsPolicy.ps1 `
  -ManagementGroupId "<target-mg-id>" `
  -DnsZoneSubscriptionId "<hub-connectivity-subscription-id>" `
  -DnsZoneResourceGroupName "rg-connectivity-private-dns" `
  -DnsZoneRegion "westeurope" `
  -AdditionalDnsZoneRegions @("swedencentral") `
  -ExemptionsFile ".\existing-subscriptions.json"
```

> **Note on multi-region DNS (`dnsZoneRegion` + `additionalDnsZoneRegions`)**:
> - Pass `-AdditionalDnsZoneRegions` matching `-AdditionalRegions` from Step 1 (e.g., `@("swedencentral")`).
> - For each configured region, `infra/policy/main.bicep` generates mutually exclusive, location-scoped (`location == <region>`) policy references for **Azure Backup**, **Azure Container Apps**, **Azure Data Explorer**, and **Azure Managed Prometheus**.
> - Azure Policy matches on the Private Endpoint's `location`; create regional Private Endpoints in the same region as their target PaaS resource.
> - **ACR** records (including regional data endpoints) are automatically registered in the global `privatelink.azurecr.io` zone; **AKS** private cluster DNS (`privatelink.{regionName}.azmk8s.io`) is configured directly on the cluster (`privateDNSZone`) rather than via Private Endpoint policy.

### Step 4 — Verify and audit exemptions

List every subscription under the target Management Group and confirm which ones are **Exempt** (existing) versus **Governed** (new):

```powershell
.\scripts\04-Get-PolicyExemptions.ps1 -ManagementGroupId "<target-mg-id>"
```

## Direct Bicep deployment (without wrapper scripts)

You can also copy and customize `infra/dns-zones/main.bicepparam` and `infra/policy/main.bicepparam` and run Azure CLI directly:

```powershell
# Step 1: Zones
az deployment sub create `
  --subscription "<hub-connectivity-subscription-id>" `
  --location "westeurope" `
  --template-file infra/dns-zones/main.bicep `
  --parameters infra/dns-zones/main.bicepparam

# Step 2: MG Policy Initiative + RBAC + Exemptions
az deployment mg create `
  --management-group-id "<target-mg-id>" `
  --location "westeurope" `
  --template-file infra/policy/main.bicep `
  --parameters infra/policy/main.bicepparam
```

## Local validation

```powershell
python tests/validate_repo.py
```

## Upstream provenance

Policy definitions and initiative in `infra/policy/definitions/` are vendored from [`Azure/Azure-Landing-Zones-Library`](https://github.com/Azure/Azure-Landing-Zones-Library/tree/8f5b9db5c624b2e16666ca57af87fbf3cc3b4a67) (commit `8f5b9db5c624b2e16666ca57af87fbf3cc3b4a67`, initiative version `2.6.1`, MIT License). CAF zone catalog combines `avm/ptn/network/private-link-private-dns-zones` and ALZ Library v2.6.1.
