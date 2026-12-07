targetScope = 'resourceGroup'

@description('Principal ID of the Policy Assignment System-Assigned Managed Identity.')
param principalId string

@description('Resource ID of the Policy Assignment (used as seed for deterministic role assignment GUID).')
param policyAssignmentId string

// Built-in role: Private DNS Zone Contributor
var privateDnsZoneContributorRoleId = subscriptionResourceId(
  'Microsoft.Authorization/roleDefinitions',
  'b12aa53e-6015-4669-85d0-8515ebb3ae7f'
)

resource dnsZoneContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, policyAssignmentId, privateDnsZoneContributorRoleId)
  properties: {
    principalId: principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: privateDnsZoneContributorRoleId
    description: 'Allows the Private DNS Policy Assignment managed identity to manage DNS records in centralized Private DNS zones.'
  }
}

@description('Resource ID of the Private DNS Zone Contributor role assignment on the hub DNS resource group.')
output roleAssignmentId string = dnsZoneContributor.id
