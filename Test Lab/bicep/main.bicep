targetScope = 'subscription'

// The PERMANENT half of Test Lab: the web app and its Key Vault, in vmpanel-<suffix>.
// The nightly cleanup (Lab Cleanup) deletes every resource group with "lab" in its name
// (pattern *lab*). "vmpanel" has neither "lab" nor "test" in it, so all of this stays up
// and the page can rebuild the lab. Don't rename it to anything containing "lab".
// The DISPOSABLE half (network + VM in testlab-<suffix>) is lab.bicep.
//
// Deploy only with setup-testlab.ps1: it saves the secrets to Key Vault after this runs.

@description('Azure region.')
param location string = 'japaneast'

@description('Emails allowed to use the Test Lab web app, comma-separated. Empty = nobody.')
param allowedEmails string = ''

@description('Client ID of the sign-in app registration in the External ID tenant. Empty = sign-in off.')
param authClientId string = ''

@description('OpenID issuer of the External ID user flow.')
param authIssuer string = ''

@description('Sign in with a client secret (recommended). false = no secret. FUTURE WORK: see ACCOUNTS-SETUP.md.')
param authUseClientSecret bool = false

@description('Object ID of the person deploying, so they may write Key Vault secrets.')
param adminPrincipalId string = ''

@description('GitHub repo whose workflows build the lab and deploy the app (owner/name).')
param githubRepository string = 'komorebidev/ideas'

var suffix = substring(subscription().id, length(subscription().id) - 4, 4)
var appResourceGroupName = 'vmpanel-${suffix}'
var labResourceGroupName = 'testlab-${suffix}'
var keyVaultName = 'testlabkv-${suffix}'

resource appResourceGroup 'Microsoft.Resources/resourceGroups@2025-04-01' = {
  name: appResourceGroupName
  location: location
}

module servicePlan './serviceplan.bicep' = {
  scope: appResourceGroup
  name: 'serviceplan-deployment'
  params: {
    location: location
    subscriptionSuffix: suffix
  }
}

module flask './flask.bicep' = {
  scope: appResourceGroup
  name: 'flask-deployment'
  params: {
    location: location
    subscriptionSuffix: suffix
    appServicePlanId: servicePlan.outputs.appServicePlanId
    labResourceGroupName: labResourceGroupName
    vmName: 'labvm-${suffix}'
    keyVaultName: keyVaultName
    allowedEmails: allowedEmails
    authClientId: authClientId
    authIssuer: authIssuer
    authUseClientSecret: authUseClientSecret
    githubRepository: githubRepository
  }
}

module keyVault './keyvault.bicep' = {
  scope: appResourceGroup
  name: 'keyvault-deployment'
  params: {
    location: location
    subscriptionSuffix: suffix
    webAppPrincipalId: flask.outputs.principalId
    adminPrincipalId: adminPrincipalId
  }
}

// Start/stop/read rights for the web app. Assigned on the subscription (not on the lab
// resource group) so it survives the nightly delete and is in place the moment a new
// lab is built. The role only allows reading VMs and starting/stopping them.
module rbac './rbac.bicep' = {
  name: 'rbac-deployment'
  params: {
    labResourceGroupName: labResourceGroupName
    principalId: flask.outputs.principalId
  }
}

output appResourceGroupName string = appResourceGroupName
output labResourceGroupName string = labResourceGroupName
output webAppName string = flask.outputs.webAppName
output webAppUrl string = flask.outputs.webAppUrl
output keyVaultName string = keyVault.outputs.vaultName
