targetScope = 'resourceGroup'

@description('Azure region for the Flask web app.')
param location string

@description('Suffix derived from the subscription ID.')
param subscriptionSuffix string

@description('Resource ID of the App Service Plan.')
param appServicePlanId string

@description('Name of the disposable lab resource group.')
param labResourceGroupName string

@description('Name of the lab VM (fixed, so a rebuilt lab needs no settings change).')
param vmName string

@description('Key vault that holds the secrets (see keyvault.bicep).')
param keyVaultName string

@description('Emails allowed to use Test Lab, comma-separated. Empty = nobody.')
param allowedEmails string = ''

@description('Client ID of the sign-in app registration in the External ID tenant. Empty = sign-in off.')
param authClientId string = ''

@description('OpenID issuer of the External ID user flow, e.g. https://<domain>.ciamlogin.com/<tenant-id>/v2.0')
param authIssuer string = ''

// FUTURE WORK (same as Tango): sign-in runs WITHOUT a client secret (ID-token flow).
// true = recommended code flow, with the secret in Key Vault as auth-client-secret.
@description('Use a client secret for sign-in (recommended code flow). false = ID-token flow.')
param authUseClientSecret bool = false

@description('GitHub repo whose workflows build the lab and deploy the app (owner/name).')
param githubRepository string

var signInConfigured = !empty(authClientId) && !empty(authIssuer)
// Secrets come from Key Vault; the vault keeps them when this Bicep is deployed again.
var kv = '@Microsoft.KeyVault(VaultName=${keyVaultName};SecretName='

resource webApp 'Microsoft.Web/sites@2024-04-01' = {
  name: 'labapp-${subscriptionSuffix}'
  location: location
  // Lets .github/workflows/testlab-app.yml find this app, whatever its name or resource group.
  tags: {
    'github-repo': githubRepository
    'github-app-dir': 'Test Lab/app'
  }
  kind: 'app,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: appServicePlanId
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'PYTHON|3.12'
      alwaysOn: false // not available on the Free plan
      // Workers and threads are in app/gunicorn.conf.py (1 worker, 4 threads), which gunicorn reads by itself.
      appCommandLine: 'gunicorn --bind=0.0.0.0:8000 --timeout 120 app:app'
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      appSettings: concat([
        {
          name: 'SCM_DO_BUILD_DURING_DEPLOYMENT'
          value: 'true'
        }
        {
          name: 'PYTHONUNBUFFERED'
          value: '1'
        }
        {
          name: 'LAB_RESOURCE_GROUP'
          value: labResourceGroupName
        }
        {
          name: 'AZURE_SUBSCRIPTION_ID'
          value: subscription().subscriptionId
        }
        {
          name: 'VM_NAME'
          value: vmName
        }
        {
          // network.bicep's NSG; the page shows which IP may use Remote Desktop.
          name: 'LAB_NSG_NAME'
          value: 'vnet-testlab-${subscriptionSuffix}-nsg'
        }
        {
          name: 'VM_ADMIN_USERNAME'
          value: '${kv}vm-admin-username)'
        }
        {
          name: 'VM_ADMIN_PASSWORD'
          value: '${kv}vm-admin-password)'
        }
        {
          name: 'ALLOWED_EMAILS'
          value: allowedEmails
        }
        {
          // The "Build lab" button runs this workflow in this repo.
          name: 'GITHUB_REPOSITORY'
          value: githubRepository
        }
        {
          name: 'GITHUB_LAB_WORKFLOW'
          value: 'testlab-build.yml'
        }
        {
          // Fine-grained token: Actions read and write on this repo only.
          name: 'GITHUB_TOKEN'
          value: '${kv}github-token)'
        }
      ], authUseClientSecret ? [
        {
          name: 'MICROSOFT_PROVIDER_AUTHENTICATION_SECRET'
          value: '${kv}auth-client-secret)'
        }
      ] : [])
    }
  }
}

resource webAppAuth 'Microsoft.Web/sites/config@2024-04-01' = {
  parent: webApp
  name: 'authsettingsV2'
  properties: {
    platform: {
      enabled: signInConfigured
      runtimeVersion: '~1'
    }
    // Azure doesn't force sign-in at the door: the app sends people to its own /login
    // page and checks the allow list on every request (app/auth.py).
    globalValidation: {
      requireAuthentication: false
      unauthenticatedClientAction: 'AllowAnonymous'
    }
    identityProviders: signInConfigured ? {
      azureActiveDirectory: {
        enabled: true
        registration: authUseClientSecret ? {
          openIdIssuer: authIssuer
          clientId: authClientId
          clientSecretSettingName: 'MICROSOFT_PROVIDER_AUTHENTICATION_SECRET'
        } : {
          openIdIssuer: authIssuer
          clientId: authClientId
        }
        validation: {
          allowedAudiences: [
            'api://${authClientId}'
            authClientId
          ]
        }
        login: {
          // 'email' + the email optional claim on the app registration = the allow-list check.
          loginParameters: [
            'scope=openid profile email'
          ]
        }
      }
    } : {}
    login: {
      tokenStore: {
        enabled: signInConfigured
      }
      // Stay signed in on each device for 7 days (the login page says so).
      cookieExpiration: {
        convention: 'FixedTime'
        timeToExpiration: '7.00:00:00'
      }
      preserveUrlFragmentsForLogins: true
    }
  }
}

output webAppName string = webApp.name
output webAppUrl string = 'https://${webApp.properties.defaultHostName}'
output principalId string = webApp.identity.principalId
