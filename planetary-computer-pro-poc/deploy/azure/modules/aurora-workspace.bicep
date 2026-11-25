// Aurora workspace and endpoint.
// The Azure Machine Learning workspace (storage, Key Vault, Application Insights) and the Aurora online
// endpoint. The GPU model deployment is a separate module.
//
// Called by main.bicep. Every parameter has the name of the main.bicep parameter or variable it
// receives (tools/check_modules.py), so names and conditions read the same in both files.

targetScope = 'resourceGroup'

param location string
param baseTags object
param tagsByResource object
param amlApplicationInsightsName string
param amlKeyVaultName string
param amlStorageName string
param amlWorkspaceName string
param auroraEndpointName string

resource amlStorage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: amlStorageName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Storage/storageAccounts'] ?? {})
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    allowBlobPublicAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
  }
}

resource amlKeyVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: amlKeyVaultName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.KeyVault/vaults'] ?? {})
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
    accessPolicies: []
  }
}

resource amlApplicationInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: amlApplicationInsightsName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Insights/components'] ?? {})
  kind: 'web'
  properties: {
    Application_Type: 'web'
  }
}

resource amlWorkspace 'Microsoft.MachineLearningServices/workspaces@2023-10-01' = {
  name: amlWorkspaceName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.MachineLearningServices/workspaces'] ?? {})
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    friendlyName: amlWorkspaceName
    applicationInsights: amlApplicationInsights.id
    storageAccount: amlStorage.id
    keyVault: amlKeyVault.id
  }
}

resource auroraEndpoint 'Microsoft.MachineLearningServices/workspaces/onlineEndpoints@2023-10-01' = {
  parent: amlWorkspace
  name: auroraEndpointName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.MachineLearningServices/workspaces/onlineEndpoints'] ?? {})
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    authMode: 'AADToken'
  }
}
