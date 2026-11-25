// Sample-data storage and the ingestion identity.
// The storage account the GeoCatalog ingests from and the solution writes to, its containers, and the
// user-assigned identity for managed-identity ingestion with read access to it.
//
// Called by main.bicep. Every parameter has the name of the main.bicep parameter or variable it
// receives (tools/check_modules.py), so names and conditions read the same in both files.

targetScope = 'resourceGroup'

param location string
param baseTags object
param tagsByResource object
param auroraChannelContainerName string
param deployAuroraJob bool
param deployOneGridAppEffective bool
param deploySampleStorage bool
param exemptStorageFromPolicy bool
param ingestIdentityName string
param modelOutputsContainerName string
param onegridAppPackageContainerName string
param sampleContainerName string
param sampleStorageName string
param storageBlobDataReaderRoleId string
param storageExemptTags object

resource ingestIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: ingestIdentityName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.ManagedIdentity/userAssignedIdentities'] ?? {})
}

resource sampleStorage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: sampleStorageName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Storage/storageAccounts'] ?? {}, storageExemptTags)
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    allowBlobPublicAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    // The web app mounts its package from this account over the public endpoint; set it
    // explicitly when exempt so a redeploy restores it after a policy had turned it off.
    publicNetworkAccess: exemptStorageFromPolicy ? 'Enabled' : null
  }
}

resource sampleBlobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: sampleStorage
  name: 'default'
}

resource sampleContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: sampleBlobService
  name: sampleContainerName
  properties: {
    publicAccess: 'None'
  }
}

// Private container that holds the prebuilt OneGrid web app package. The provisioner uploads
// the zip here (keyless, via the Fabric-plane identity) and the web app mounts it read-only
// via WEBSITE_RUN_FROM_PACKAGE under its own managed identity - the MSFT-recommended secure
// external-package pattern (private blob + managed identity, no SAS, no public access).
resource onegridAppPackageContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = if (deployOneGridAppEffective) {
  parent: sampleBlobService
  name: onegridAppPackageContainerName
  properties: {
    publicAccess: 'None'
  }
}

// Destination container for the Aurora weather-forecast model outputs produced by the
// storm-impact notebook.
resource modelOutputsContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: sampleBlobService
  name: modelOutputsContainerName
  properties: {
    publicAccess: 'None'
  }
}

// Scratch container the Aurora endpoint streams initial conditions and predictions
// through (the blob "channel"). Only needed when the scheduled forecast job is deployed.
resource auroraChannelContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = if (deployAuroraJob) {
  parent: sampleBlobService
  name: auroraChannelContainerName
  properties: {
    publicAccess: 'None'
  }
}

// Grant the ingestion identity read access to the sample container so a GeoCatalog
// managed-identity ingestion source can read the assets.
resource blobReaderAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(sampleStorage.id, ingestIdentityName, storageBlobDataReaderRoleId)
  scope: sampleStorage
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataReaderRoleId)
    principalId: deploySampleStorage ? ingestIdentity.properties.principalId : ''
    principalType: 'ServicePrincipal'
  }
}
