targetScope = 'managementGroup'

@description('Subscription ID where the centralized hub Private DNS zones live.')
param dnsZoneSubscriptionId string

@description('Resource group name in dnsZoneSubscriptionId that contains the centralized CAF Private DNS zones.')
param dnsZoneResourceGroupName string

@description('Primary Azure region used by the ALZ initiative to resolve regional zone templates ({regionName}, {regionCode}). Must match primaryRegion used when creating the DNS zones.')
param dnsZoneRegion string

@description('Optional additional Azure regions for multi-region environments (e.g., [\'swedencentral\']). Location-scoped regional Private DNS policies (Backup, Container Apps, Data Explorer, Managed Prometheus) are generated for dnsZoneRegion plus every region listed here.')
param additionalDnsZoneRegions array = []

@description('Azure region for the Policy Assignment System-Assigned Managed Identity metadata (e.g., westeurope, germanywestcentral, swedencentral).')
param identityLocation string = dnsZoneRegion

@description('Name of the Policy Assignment created on the target Management Group (max 24 characters at MG scope).')
@maxLength(24)
param policyAssignmentName string = 'Deploy-Private-DNS-Zones'

@description('Display name of the Policy Assignment.')
param policyAssignmentDisplayName string = 'Configure Azure PaaS services to use private DNS zones'

@allowed([
  'DeployIfNotExists'
  'Disabled'
])
@description('Policy effect passed to the initiative. DeployIfNotExists automatically registers DNS records for newly created Private Endpoints.')
param policyEffect string = 'DeployIfNotExists'

@allowed([
  'Default'
  'DoNotEnforce'
])
@description('Assignment enforcement mode. Use DoNotEnforce only for dry-run/staging; Default enables automatic DNS record creation for new Private Endpoints.')
param enforcementMode string = 'Default'

@description('Existing subscription IDs under this Management Group that must be explicitly exempted (Waiver) so only newly created subscriptions are governed.')
param exemptSubscriptionIds array = []

@description('Name assigned to each subscription-level Policy Exemption resource (max 64 characters).')
@maxLength(64)
param exemptionName string = 'exempt-existing-private-dns'

@description('Display name applied to each subscription-level Policy Exemption.')
param exemptionDisplayName string = 'Exempt existing subscription from Private DNS auto-registration'

@description('Description recorded on each subscription-level Policy Exemption.')
param exemptionDescription string = 'Pre-existing subscription exempted by design; only newly created subscriptions are governed by Deploy-Private-DNS-Zones.'

@allowed([
  'Waiver'
  'Mitigated'
])
@description('Category applied to subscription-level Policy Exemptions.')
param exemptionCategory string = 'Waiver'

@description('Optional ISO 8601 UTC expiration timestamp for exemptions (e.g., 2027-12-31T23:59:59Z). Leave empty for no expiration.')
param exemptionExpiresOn string = ''

@description('Optional additional ARM resource IDs (e.g., child management groups or resource groups) to exclude via assignment notScopes.')
param notScopes array = []

@description('Optional toggle to skip creating RBAC role assignments if managed externally.')
param createRoleAssignments bool = true

var cognitiveDefJson = loadJsonContent('definitions/Deploy-Private-DNS-CognitiveServices.json')
var genericDefJson = loadJsonContent('definitions/Deploy-Private-DNS-Generic.json')
var genericMultiZoneDefJson = loadJsonContent('definitions/Deploy-Private-DNS-Generic-MultiZone.json')

// Load initiative as raw text, rewrite the upstream placeholder MG ID, then parse with json()
// so ARM never re-evaluates policy expressions ([parameters('effect')], [if(...)]) through a copy loop.
var upstreamPlaceholderPrefix = '/providers/Microsoft.Management/managementGroups/contoso/providers/Microsoft.Authorization/policyDefinitions/'
var targetMgPolicyDefPrefix = '${managementGroup().id}/providers/Microsoft.Authorization/policyDefinitions/'
var initiativeJson = json(
  replace(
    loadTextContent('definitions/Deploy-Private-DNS-Zones.json'),
    upstreamPlaceholderPrefix,
    targetMgPolicyDefPrefix
  )
)

var normalizedDnsZoneRegions = union(
  [toLower(dnsZoneRegion)],
  map(additionalDnsZoneRegions, r => toLower(r))
)

// Exclude the built-in preview Backup policy (af783da1-4ad1-42be-800d-d19c70038820) because it has no
// location filter and binds every Backup Private Endpoint across all regions to a single regional zone.
var globalPolicyDefinitions = filter(
  initiativeJson.properties.policyDefinitions,
  p => p.policyDefinitionReferenceId != 'DINE-Private-DNS-Azure-Site-Recovery-Backup'
)

var genericMultiZonePolicyDefId = '${targetMgPolicyDefPrefix}${genericMultiZoneDefJson.name}'

// Generate mutually exclusive, location-scoped regional Private DNS policies for every configured region.
// Uses map() + flatten() rather than a for-loop variable to avoid ARM variables.copy double-evaluation.
var regionalPolicyDefinitions = flatten(
  map(normalizedDnsZoneRegions, region => [
    {
      definitionVersion: '1.*.*'
      groupNames: []
      policyDefinitionId: genericMultiZonePolicyDefId
      policyDefinitionReferenceId: 'DINE-Private-DNS-Azure-Backup-${region}'
      parameters: {
        effect: {
          value: '[parameters(\'effect\')]'
        }
        resourceType: {
          value: 'Microsoft.RecoveryServices/vaults'
        }
        groupId: {
          value: 'AzureBackup'
        }
        location: {
          value: region
        }
        privateDnsZoneId: {
          value: '[if(equals(parameters(\'dnsZoneSubscriptionId\'), \'\'), parameters(\'azureSiteRecoveryBackupPrivateDnsZoneId\'), format(\'/subscriptions/{0}/resourceGroups/{1}/providers/{2}/{3}\', parameters(\'dnsZoneSubscriptionId\'), toLower(parameters(\'dnsZoneResourceGroupName\')), parameters(\'dnsZoneResourceType\'), replace(replace(parameters(\'dnsZoneNames\').azureSiteRecoveryBackupPrivateDnsZoneId, \'{regionName}\', \'${region}\'), \'{regionCode}\', parameters(\'dnzZoneRegionShortNames\')[\'${region}\'])))]'
        }
        privateDnsZoneId2: {
          value: '[if(equals(parameters(\'dnsZoneSubscriptionId\'), \'\'), parameters(\'azureSiteRecoveryBlobPrivateDnsZoneId\'), format(\'/subscriptions/{0}/resourceGroups/{1}/providers/{2}/{3}\', parameters(\'dnsZoneSubscriptionId\'), toLower(parameters(\'dnsZoneResourceGroupName\')), parameters(\'dnsZoneResourceType\'), parameters(\'dnsZoneNames\').azureSiteRecoveryBlobPrivateDnsZoneId))]'
        }
        privateDnsZoneId3: {
          value: '[if(equals(parameters(\'dnsZoneSubscriptionId\'), \'\'), parameters(\'azureSiteRecoveryQueuePrivateDnsZoneId\'), format(\'/subscriptions/{0}/resourceGroups/{1}/providers/{2}/{3}\', parameters(\'dnsZoneSubscriptionId\'), toLower(parameters(\'dnsZoneResourceGroupName\')), parameters(\'dnsZoneResourceType\'), parameters(\'dnsZoneNames\').azureSiteRecoveryQueuePrivateDnsZoneId))]'
        }
        privateDnsZoneId4: {
          value: '[\'\']'
        }
      }
    }
    {
      definitionVersion: '1.*.*'
      groupNames: []
      policyDefinitionId: genericMultiZonePolicyDefId
      policyDefinitionReferenceId: 'DINE-Private-DNS-Azure-ContainerApps-${region}'
      parameters: {
        effect: {
          value: '[parameters(\'effect\')]'
        }
        resourceType: {
          value: 'Microsoft.App/managedEnvironments'
        }
        groupId: {
          value: 'managedEnvironments'
        }
        location: {
          value: region
        }
        privateDnsZoneId: {
          value: '[if(equals(parameters(\'dnsZoneSubscriptionId\'), \'\'), \'\', format(\'/subscriptions/{0}/resourceGroups/{1}/providers/{2}/privatelink.${region}.azurecontainerapps.io\', parameters(\'dnsZoneSubscriptionId\'), toLower(parameters(\'dnsZoneResourceGroupName\')), parameters(\'dnsZoneResourceType\')))]'
        }
        privateDnsZoneId2: {
          value: '[\'\']'
        }
        privateDnsZoneId3: {
          value: '[\'\']'
        }
        privateDnsZoneId4: {
          value: '[\'\']'
        }
      }
    }
    {
      definitionVersion: '1.*.*'
      groupNames: []
      policyDefinitionId: genericMultiZonePolicyDefId
      policyDefinitionReferenceId: 'DINE-Private-DNS-Azure-DataExplorer-${region}'
      parameters: {
        effect: {
          value: '[parameters(\'effect\')]'
        }
        resourceType: {
          value: 'Microsoft.Kusto/clusters'
        }
        groupId: {
          value: 'cluster'
        }
        location: {
          value: region
        }
        privateDnsZoneId: {
          value: '[if(equals(parameters(\'dnsZoneSubscriptionId\'), \'\'), \'\', format(\'/subscriptions/{0}/resourceGroups/{1}/providers/{2}/{3}\', parameters(\'dnsZoneSubscriptionId\'), toLower(parameters(\'dnsZoneResourceGroupName\')), parameters(\'dnsZoneResourceType\'), replace(replace(parameters(\'dnsZoneNames\').azureDataExplorerPrivateDnsZoneId, \'{regionName}\', \'${region}\'), \'{regionCode}\', parameters(\'dnzZoneRegionShortNames\')[\'${region}\'])))]'
        }
        privateDnsZoneId2: {
          value: '[if(equals(parameters(\'dnsZoneSubscriptionId\'), \'\'), parameters(\'azureStorageBlobPrivateDnsZoneId\'), format(\'/subscriptions/{0}/resourceGroups/{1}/providers/{2}/{3}\', parameters(\'dnsZoneSubscriptionId\'), toLower(parameters(\'dnsZoneResourceGroupName\')), parameters(\'dnsZoneResourceType\'), parameters(\'dnsZoneNames\').azureStorageBlobPrivateDnsZoneId))]'
        }
        privateDnsZoneId3: {
          value: '[if(equals(parameters(\'dnsZoneSubscriptionId\'), \'\'), parameters(\'azureStorageQueuePrivateDnsZoneId\'), format(\'/subscriptions/{0}/resourceGroups/{1}/providers/{2}/{3}\', parameters(\'dnsZoneSubscriptionId\'), toLower(parameters(\'dnsZoneResourceGroupName\')), parameters(\'dnsZoneResourceType\'), parameters(\'dnsZoneNames\').azureStorageQueuePrivateDnsZoneId))]'
        }
        privateDnsZoneId4: {
          value: '[if(equals(parameters(\'dnsZoneSubscriptionId\'), \'\'), parameters(\'azureStorageTablePrivateDnsZoneId\'), format(\'/subscriptions/{0}/resourceGroups/{1}/providers/{2}/{3}\', parameters(\'dnsZoneSubscriptionId\'), toLower(parameters(\'dnsZoneResourceGroupName\')), parameters(\'dnsZoneResourceType\'), parameters(\'dnsZoneNames\').azureStorageTablePrivateDnsZoneId))]'
        }
      }
    }
    {
      definitionVersion: '1.*.*'
      groupNames: []
      policyDefinitionId: genericMultiZonePolicyDefId
      policyDefinitionReferenceId: 'DINE-Private-DNS-Azure-Prometheus-${region}'
      parameters: {
        effect: {
          value: '[parameters(\'effect\')]'
        }
        resourceType: {
          value: 'Microsoft.Monitor/accounts'
        }
        groupId: {
          value: 'prometheusMetrics'
        }
        location: {
          value: region
        }
        privateDnsZoneId: {
          value: '[if(equals(parameters(\'dnsZoneSubscriptionId\'), \'\'), \'\', format(\'/subscriptions/{0}/resourceGroups/{1}/providers/{2}/privatelink.${region}.prometheus.monitor.azure.com\', parameters(\'dnsZoneSubscriptionId\'), toLower(parameters(\'dnsZoneResourceGroupName\')), parameters(\'dnsZoneResourceType\')))]'
        }
        privateDnsZoneId2: {
          value: '[\'\']'
        }
        privateDnsZoneId3: {
          value: '[\'\']'
        }
        privateDnsZoneId4: {
          value: '[\'\']'
        }
      }
    }
  ])
)

var combinedPolicyDefinitions = concat(globalPolicyDefinitions, regionalPolicyDefinitions)

// Built-in role: Network Contributor (used at target Management Group scope for simplified RBAC model)
var networkContributorRoleId = tenantResourceId(
  'Microsoft.Authorization/roleDefinitions',
  '4d97b98b-1d4f-4787-a291-c67834d212e7'
)

resource policyDefCognitiveServices 'Microsoft.Authorization/policyDefinitions@2023-04-01' = {
  name: cognitiveDefJson.name
  properties: {
    displayName: cognitiveDefJson.properties.displayName
    description: cognitiveDefJson.properties.description
    policyType: 'Custom'
    mode: cognitiveDefJson.properties.mode
    metadata: cognitiveDefJson.properties.metadata
    parameters: cognitiveDefJson.properties.parameters
    policyRule: cognitiveDefJson.properties.policyRule
  }
}

resource policyDefGeneric 'Microsoft.Authorization/policyDefinitions@2023-04-01' = {
  name: genericDefJson.name
  properties: {
    displayName: genericDefJson.properties.displayName
    description: genericDefJson.properties.description
    policyType: 'Custom'
    mode: genericDefJson.properties.mode
    metadata: genericDefJson.properties.metadata
    parameters: genericDefJson.properties.parameters
    policyRule: genericDefJson.properties.policyRule
  }
}

resource policyDefGenericMultiZone 'Microsoft.Authorization/policyDefinitions@2023-04-01' = {
  name: genericMultiZoneDefJson.name
  properties: {
    displayName: genericMultiZoneDefJson.properties.displayName
    description: genericMultiZoneDefJson.properties.description
    policyType: 'Custom'
    mode: genericMultiZoneDefJson.properties.mode
    metadata: genericMultiZoneDefJson.properties.metadata
    parameters: genericMultiZoneDefJson.properties.parameters
    policyRule: genericMultiZoneDefJson.properties.policyRule
  }
}

resource policyInitiative 'Microsoft.Authorization/policySetDefinitions@2023-04-01' = {
  name: initiativeJson.name
  properties: {
    displayName: initiativeJson.properties.displayName
    description: initiativeJson.properties.description
    policyType: 'Custom'
    metadata: initiativeJson.properties.metadata
    parameters: initiativeJson.properties.parameters
    policyDefinitions: combinedPolicyDefinitions
  }
  dependsOn: [
    policyDefCognitiveServices
    policyDefGeneric
    policyDefGenericMultiZone
  ]
}

resource policyAssignment 'Microsoft.Authorization/policyAssignments@2024-04-01' = {
  name: policyAssignmentName
  location: identityLocation
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: policyAssignmentDisplayName
    description: 'Automatically associates Private Endpoints with centralized CAF Private DNS zones. Existing subscriptions are excluded via Policy Exemptions; no remediation is run on pre-existing workloads.'
    policyDefinitionId: policyInitiative.id
    enforcementMode: enforcementMode
    notScopes: notScopes
    parameters: {
      dnsZoneSubscriptionId: {
        value: dnsZoneSubscriptionId
      }
      dnsZoneResourceGroupName: {
        value: dnsZoneResourceGroupName
      }
      dnsZoneRegion: {
        value: toLower(dnsZoneRegion)
      }
      effect: {
        value: policyEffect
      }
      effect1: {
        value: policyEffect == 'DeployIfNotExists' ? 'deployIfNotExists' : 'Disabled'
      }
    }
    metadata: {
      managedBy: 'azure-private-dns-policy-bicep'
      alzLibraryCommit: '8f5b9db5c624b2e16666ca57af87fbf3cc3b4a67'
    }
  }
}

// Simplified RBAC (1/2): Network Contributor at the target Management Group
resource mgNetworkContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (createRoleAssignments) {
  name: guid(managementGroup().id, policyAssignment.id, networkContributorRoleId)
  properties: {
    principalId: policyAssignment.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: networkContributorRoleId
    description: 'Allows the Deploy-Private-DNS-Zones policy managed identity to create privateDnsZoneGroups on Private Endpoints under this Management Group.'
  }
}

// Simplified RBAC (2/2): Private DNS Zone Contributor on the centralized hub Private DNS resource group
module hubDnsRgRbac 'modules/dns-rg-rbac.bicep' = if (createRoleAssignments) {
  name: take('dns-rg-rbac-${uniqueString(managementGroup().id, policyAssignmentName)}', 64)
  scope: resourceGroup(dnsZoneSubscriptionId, dnsZoneResourceGroupName)
  params: {
    principalId: policyAssignment.identity.principalId
    policyAssignmentId: policyAssignment.id
  }
}

// Explicit Policy Exemptions for all pre-existing subscriptions so only new subscriptions are governed
module subscriptionExemptions 'modules/subscription-exemption.bicep' = [
  for (subId, idx) in exemptSubscriptionIds: {
    name: take('exempt-sub-${idx}-${uniqueString(subId, policyAssignmentName)}', 64)
    scope: subscription(subId)
    params: {
      policyAssignmentId: policyAssignment.id
      exemptionName: exemptionName
      displayName: exemptionDisplayName
      exemptionDescription: exemptionDescription
      exemptionCategory: exemptionCategory
      expiresOn: exemptionExpiresOn
    }
  }
]

@description('Resource ID of the deployed Policy Initiative.')
output initiativeId string = policyInitiative.id

@description('Resource ID of the deployed Policy Assignment.')
output policyAssignmentId string = policyAssignment.id

@description('Principal ID of the Policy Assignment System-Assigned Managed Identity.')
output policyAssignmentPrincipalId string = policyAssignment.identity.principalId

@description('Resource ID of the MG-scoped Network Contributor role assignment.')
output mgNetworkContributorRoleAssignmentId string = createRoleAssignments ? mgNetworkContributor.id : ''

@description('Resource ID of the hub DNS RG Private DNS Zone Contributor role assignment.')
output hubDnsRgRoleAssignmentId string = createRoleAssignments ? hubDnsRgRbac!.outputs.roleAssignmentId : ''

@description('List of deployed subscription-level Policy Exemptions.')
output deployedExemptions array = [for (subId, idx) in exemptSubscriptionIds: subscriptionExemptions[idx].outputs.exemption]

@description('Azure regions configured for location-scoped regional Private DNS policies.')
output configuredDnsZoneRegions array = normalizedDnsZoneRegions
