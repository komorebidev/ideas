targetScope = 'subscription'

@description('Name of the disposable lab resource group (only used to keep the role ID stable).')
param labResourceGroupName string

@description('Principal ID of the Test Lab web app managed identity.')
param principalId string

// Same ID as before, so redeploying updates the existing custom role in place.
var roleGuid = guid(subscription().id, labResourceGroupName, 'TestLabVmControl')

resource labVmControlRole 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: roleGuid
  properties: {
    roleName: 'Test Lab VM Control ${uniqueString(labResourceGroupName)}'
    description: 'Start, stop, restart, and view virtual machines (and read their IP and RDP rule).'
    type: 'CustomRole'
    assignableScopes: [
      subscription().id
    ]
    permissions: [
      {
        actions: [
          'Microsoft.Compute/virtualMachines/read'
          'Microsoft.Compute/virtualMachines/instanceView/read'
          'Microsoft.Compute/virtualMachines/start/action'
          'Microsoft.Compute/virtualMachines/powerOff/action'
          'Microsoft.Compute/virtualMachines/deallocate/action'
          'Microsoft.Compute/virtualMachines/restart/action'
          'Microsoft.Network/networkInterfaces/read'
          'Microsoft.Network/publicIPAddresses/read'
          'Microsoft.Network/networkSecurityGroups/read'
        ]
        notActions: []
        dataActions: []
        notDataActions: []
      }
    ]
  }
}

resource webAppControlsVms 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(subscription().id, principalId, roleGuid)
  properties: {
    roleDefinitionId: labVmControlRole.id
    principalId: principalId
    principalType: 'ServicePrincipal'
  }
}

output roleDefinitionId string = labVmControlRole.id
