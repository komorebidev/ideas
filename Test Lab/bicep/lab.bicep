targetScope = 'subscription'

// The DISPOSABLE half of Test Lab: network + VM in testlab-<suffix>.
// The nightly cleanup (19:00 JST, pattern *lab*) deletes this resource group; build it again with the
// "Build lab" button on the web page, the "Test Lab · build lab" GitHub workflow, or:
//   az deployment sub create --location japaneast --template-file lab.bicep --parameters clientIp=<your IP>
//
// No secrets to type: the VM username and password are read from Key Vault
// (testlabkv-<suffix>, made by main.bicep + setup-testlab.ps1), the same values the
// web page shows. Re-running it on a lab that exists only updates the RDP rule.

@description('Azure region.')
param location string = 'japaneast'

@description('Public IPv4 address allowed to connect with Remote Desktop.')
param clientIp string

var suffix = substring(subscription().id, length(subscription().id) - 4, 4)
var labResourceGroupName = 'testlab-${suffix}'

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: 'testlabkv-${suffix}'
  scope: resourceGroup('vmpanel-${suffix}')
}

resource labResourceGroup 'Microsoft.Resources/resourceGroups@2025-04-01' = {
  name: labResourceGroupName
  location: location
}

module network './network.bicep' = {
  name: 'networkDeployment'
  scope: labResourceGroup
  params: {
    location: location
    subscriptionSuffix: suffix
    clientIp: clientIp
  }
}

module testlab './testlab.bicep' = {
  name: 'testlabDeployment'
  scope: labResourceGroup
  params: {
    location: location
    subscriptionSuffix: suffix
    adminUsername: vault.getSecret('vm-admin-username')
    adminPassword: vault.getSecret('vm-admin-password')
    subnetId: network.outputs.subnetId
  }
}

output labResourceGroupName string = labResourceGroupName
output vmName string = testlab.outputs.vmName
output vmPublicIpAddress string = testlab.outputs.vmPublicIpAddress
