targetScope = 'subscription'

@description('Resource ID of the Management Group Policy Assignment to exempt this subscription from.')
param policyAssignmentId string

@description('Name of the Policy Exemption resource (max 64 characters).')
@maxLength(64)
param exemptionName string = 'exempt-existing-private-dns'

@description('Display name shown in Azure Policy Exemptions.')
param displayName string = 'Exempt existing subscription from Private DNS auto-registration'

@description('Reason for exempting this subscription.')
param exemptionDescription string = 'Pre-existing subscription exempted by design; only newly created subscriptions are governed by Deploy-Private-DNS-Zones.'

@allowed([
  'Waiver'
  'Mitigated'
])
@description('Azure Policy exemption category.')
param exemptionCategory string = 'Waiver'

@description('Optional ISO 8601 UTC expiration timestamp (e.g., 2027-12-31T23:59:59Z). Leave empty for no expiration.')
param expiresOn string = ''

resource policyExemption 'Microsoft.Authorization/policyExemptions@2022-07-01-preview' = {
  name: exemptionName
  properties: {
    policyAssignmentId: policyAssignmentId
    exemptionCategory: exemptionCategory
    displayName: displayName
    description: exemptionDescription
    expiresOn: empty(expiresOn) ? null : expiresOn
    metadata: {
      managedBy: 'azure-private-dns-policy-bicep'
      reason: 'existing-subscription-exclusion'
    }
  }
}

@description('Summary of the created Policy Exemption.')
output exemption object = {
  id: policyExemption.id
  name: policyExemption.name
  subscriptionId: subscription().subscriptionId
  exemptionCategory: exemptionCategory
  expiresOn: empty(expiresOn) ? null : expiresOn
}
