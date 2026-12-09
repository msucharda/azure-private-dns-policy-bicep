using './main.bicep'

// Connectivity/hub subscription and resource group containing the centralized CAF Private DNS zones
param dnsZoneSubscriptionId = '00000000-0000-0000-0000-000000000000'
param dnsZoneResourceGroupName = 'rg-connectivity-private-dns'

// Primary region and additional regions for regional CAF Private DNS policies
// (must match primaryRegion and additionalRegions used when creating the DNS zones)
param dnsZoneRegion = 'westeurope'
param additionalDnsZoneRegions = [
  'swedencentral'
]
param identityLocation = 'westeurope'

// Policy assignment configuration
param policyAssignmentName = 'Deploy-Private-DNS-Zones'
param policyEffect = 'DeployIfNotExists'
param enforcementMode = 'Default'

// Populate with all pre-existing subscription IDs under the target Management Group
// (generated automatically by scripts/02-Get-ExistingSubscriptions.ps1)
// New subscriptions added to this Management Group later will NOT be in this list and will be governed automatically.
param exemptSubscriptionIds = [
  // '11111111-1111-1111-1111-111111111111'
]

param exemptionName = 'exempt-existing-private-dns'
param exemptionCategory = 'Waiver'
param exemptionExpiresOn = ''

// Optional: exclude child management groups or specific scopes via assignment notScopes
param notScopes = []
