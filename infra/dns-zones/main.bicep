targetScope = 'subscription'

@description('Name of the resource group in the connectivity/hub subscription that holds the centralized Private DNS zones.')
param resourceGroupName string

@description('Azure region for the resource group metadata (e.g., westeurope, germanywestcentral, swedencentral).')
param resourceGroupLocation string

@description('Set to false if the resource group already exists and must not be created or updated by this deployment.')
param createResourceGroup bool = true

@description('Primary Azure region used to expand regional CAF Private DNS zones ({regionName} and {regionCode}). Must match dnsZoneRegion in the policy deployment.')
param primaryRegion string

@description('Optional additional Azure regions for multi-region environments. Regional CAF zones will be created for primaryRegion plus every region listed here.')
param additionalRegions array = []

@description('Optional list of Private DNS zone names to exclude from creation.')
param excludeZones array = []

@description('Optional extra Private DNS zone names to create in addition to the CAF catalog.')
param additionalZones array = []

@description('Optional list of hub/resolver Virtual Network resource IDs to link to every created Private DNS zone (registrationEnabled=false).')
param virtualNetworkIdsToLink array = []

@description('Optional tags applied to the resource group (when created) and all Private DNS zones.')
param tags object = {}

var cafCatalog = loadJsonContent('caf-zones.json')
var regionShortNames = cafCatalog.regionShortNames

var normalizedRegions = union(
  [toLower(primaryRegion)],
  map(additionalRegions, r => toLower(r))
)

var expandedRegionalZones = flatten(
  map(normalizedRegions, region =>
    map(cafCatalog.regionalZones, template =>
      replace(replace(template, '{regionName}', region), '{regionCode}', regionShortNames[region])
    )
  )
)

var candidateZones = union(cafCatalog.globalZones, expandedRegionalZones, additionalZones)
var normalizedExcludeZones = map(excludeZones, z => toLower(z))
var finalZones = filter(candidateZones, zone => !contains(normalizedExcludeZones, toLower(zone)))

resource dnsResourceGroup 'Microsoft.Resources/resourceGroups@2024-07-01' = if (createResourceGroup) {
  name: resourceGroupName
  location: resourceGroupLocation
  tags: tags
}

module zones 'modules/private-dns-zones.bicep' = {
  name: 'caf-private-dns-zones'
  scope: resourceGroup(resourceGroupName)
  dependsOn: [
    dnsResourceGroup
  ]
  params: {
    zoneNames: finalZones
    virtualNetworkIdsToLink: virtualNetworkIdsToLink
    tags: tags
  }
}

@description('Resource ID of the Private DNS resource group.')
output resourceGroupId string = subscriptionResourceId('Microsoft.Resources/resourceGroups', resourceGroupName)

@description('Total number of Private DNS zones deployed.')
output deployedZoneCount int = zones.outputs.deployedZoneCount

@description('List of deployed Private DNS zone names.')
output deployedZoneNames array = zones.outputs.deployedZoneNames
