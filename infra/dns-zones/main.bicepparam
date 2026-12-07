using './main.bicep'

// Target resource group in the connectivity/hub subscription for centralized Private DNS zones
param resourceGroupName = 'rg-connectivity-private-dns'
param resourceGroupLocation = 'westeurope'
param createResourceGroup = true

// Primary Azure region for regional CAF zones (must match dnsZoneRegion in infra/policy/main.bicepparam)
param primaryRegion = 'westeurope'

// Optional: add secondary regions if workloads deploy regional Private Endpoints there
param additionalRegions = []

// Optional: link every Private DNS zone to hub/DNS-resolver VNets
param virtualNetworkIdsToLink = []

// Optional: exclude specific zones or add custom zones
param excludeZones = []
param additionalZones = []

param tags = {
  managedBy: 'bicep'
  workload: 'private-dns-zones'
}
