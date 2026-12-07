targetScope = 'resourceGroup'

@description('Resolved list of Private DNS zone names to create in this resource group.')
param zoneNames array

@description('Optional list of hub/resolver Virtual Network resource IDs to link to every created Private DNS zone.')
param virtualNetworkIdsToLink array = []

@description('Tags applied to all created Private DNS zones and VNet links.')
param tags object = {}

resource privateDnsZones 'Microsoft.Network/privateDnsZones@2024-06-01' = [
  for zoneName in zoneNames: {
    name: zoneName
    location: 'global'
    tags: tags
  }
]

var zoneVnetPairs = flatten(
  map(zoneNames, zoneName =>
    map(virtualNetworkIdsToLink, vnetId => {
      zoneName: zoneName
      vnetId: vnetId
      linkName: take('link-${uniqueString(zoneName, vnetId)}', 80)
    })
  )
)

resource vnetLinks 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [
  for pair in zoneVnetPairs: {
    name: '${pair.zoneName}/${pair.linkName}'
    location: 'global'
    tags: tags
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: pair.vnetId
      }
    }
    dependsOn: [
      privateDnsZones
    ]
  }
]

@description('Total number of Private DNS zones deployed.')
output deployedZoneCount int = length(zoneNames)

@description('Names of all deployed Private DNS zones.')
output deployedZoneNames array = zoneNames
