// Fabric-plane identity and its grants.
// The identity the provisioners run as, with its sample-storage roles and, when the web app is
// included, Owner on this resource group.
//
// Called by main.bicep. Every parameter has the name of the main.bicep parameter or variable it
// receives (tools/check_modules.py), so names and conditions read the same in both files.

targetScope = 'resourceGroup'

param location string
param baseTags object
param tagsByResource object
param createFabricConnectionEffective bool
param deployFabricPlaneEffective bool
param deployOneGridAppEffective bool
param fabricPlaneIdentityName string
param ownerRoleId string
param sampleStorageName string
param storageBlobDataContributorRoleId string
param storageBlobDataReaderRoleId string
param userAccessAdministratorRoleId string

// Deployed elsewhere; main.bicep orders this module after them.
resource sampleStorage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: sampleStorageName
}

// ------------------------------------------------------------------------------------
// Optional: OneGrid Fabric-plane identity + read grant (additive seam)
// A user-assigned managed identity for the OneGrid Fabric plane, granted Storage Blob
// Data Reader on the sample storage account so the OneLake shortcut to the model-outputs
// container (and anything reading Aurora's hazard geometry) resolves under a real
// identity. PCP's own resources are unchanged; this only ADDS an identity + a read role.
// ------------------------------------------------------------------------------------
resource fabricPlaneIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: fabricPlaneIdentityName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.ManagedIdentity/userAssignedIdentities'] ?? {})
}

resource fabricPlaneBlobReaderRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(sampleStorage.id, fabricPlaneIdentityName, storageBlobDataReaderRoleId)
  scope: sampleStorage
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataReaderRoleId)
    principalId: deployFabricPlaneEffective ? fabricPlaneIdentity.properties.principalId : ''
    principalType: 'ServicePrincipal'
  }
}

// When the provisioner creates the storage connection via workspace identity, it must
// grant that workspace-identity service principal Storage Blob Data Reader at deploy time.
// Assigning a data-plane role requires roleAssignments/write, so give the Fabric-plane
// identity User Access Administrator scoped to the sample storage account only.
resource fabricPlaneStorageUaaRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (createFabricConnectionEffective) {
  name: guid(sampleStorage.id, fabricPlaneIdentityName, userAccessAdministratorRoleId)
  scope: sampleStorage
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', userAccessAdministratorRoleId)
    principalId: createFabricConnectionEffective ? fabricPlaneIdentity.properties.principalId : ''
    principalType: 'ServicePrincipal'
  }
}

// The provisioner uploads the prebuilt web app package into the private storage account
// keylessly (az storage blob upload --auth-mode login), which is a DATA-plane write. Owner
// on the RG does not grant blob data actions, so give the Fabric-plane identity Storage Blob
// Data Contributor scoped to the sample storage account only.
resource fabricPlaneBlobContributorRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployOneGridAppEffective) {
  name: guid(sampleStorage.id, fabricPlaneIdentityName, storageBlobDataContributorRoleId)
  scope: sampleStorage
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributorRoleId)
    principalId: deployOneGridAppEffective ? fabricPlaneIdentity.properties.principalId : ''
    principalType: 'ServicePrincipal'
  }
}

// When the OneGrid web app is included, the provisioner also creates the Foundry account
// IN THIS RESOURCE GROUP, publishes the chat/report web app and assigns data-plane roles to
// the app's identity. That requires resource-creation AND role-assignment rights, so the
// Fabric-plane identity is granted Owner scoped to this resource group only.
resource fabricPlaneRgOwner 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployOneGridAppEffective) {
  name: guid(resourceGroup().id, fabricPlaneIdentityName, ownerRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', ownerRoleId)
    principalId: deployOneGridAppEffective ? fabricPlaneIdentity.properties.principalId : ''
    principalType: 'ServicePrincipal'
  }
}
