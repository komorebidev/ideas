targetScope = 'resourceGroup'

@description('Azure region for the key vault.')
param location string

@description('Suffix derived from the subscription ID.')
param subscriptionSuffix string

@description('Principal ID of the Test Lab web app managed identity.')
param webAppPrincipalId string

@description('Object ID of the person running the deployment, so they can write the secrets. Leave empty to skip.')
param adminPrincipalId string = ''

// Secrets live here, not in the app settings, so redeploying the Bicep never blanks them.
// The app settings point at them with @Microsoft.KeyVault(...) references.
// It sits in testlabapp-<suffix>, which the nightly cleanup (testlab-*) does not delete,
// so the VM password survives and every new lab VM gets the same one.
var vaultName = 'testlabkv-${subscriptionSuffix}'
var secretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'    // Key Vault Secrets User
var secretsOfficerRoleId = 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7' // Key Vault Secrets Officer

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: vaultName
  location: location
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    // lab.bicep reads the VM username and password with getSecret() while it deploys.
    enabledForTemplateDeployment: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 30
    publicNetworkAccess: 'Enabled'
  }
}

resource appReadsSecrets 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(vault.id, webAppPrincipalId, secretsUserRoleId)
  scope: vault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', secretsUserRoleId)
    principalId: webAppPrincipalId
    principalType: 'ServicePrincipal'
  }
}

resource adminWritesSecrets 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(adminPrincipalId)) {
  name: guid(vault.id, adminPrincipalId, secretsOfficerRoleId)
  scope: vault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', secretsOfficerRoleId)
    principalId: adminPrincipalId
    principalType: 'User'
  }
}

output vaultName string = vault.name
