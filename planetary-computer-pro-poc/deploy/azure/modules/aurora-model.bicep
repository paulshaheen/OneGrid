// Aurora GPU model deployment.
// The GPU deployment on the Aurora endpoint. It needs dedicated A100 quota; nothing else waits for it.
//
// Called by main.bicep. Every parameter has the name of the main.bicep parameter or variable it
// receives (tools/check_modules.py), so names and conditions read the same in both files.

targetScope = 'resourceGroup'

param location string
param baseTags object
param tagsByResource object
param amlWorkspaceName string
param auroraDeploymentName string
param auroraEndpointName string
param auroraInstanceType string
param effectiveAuroraModelAssetId string

// Deployed elsewhere; main.bicep orders this module after them.
resource amlWorkspace 'Microsoft.MachineLearningServices/workspaces@2023-10-01' existing = {
  name: amlWorkspaceName
}

resource auroraEndpoint 'Microsoft.MachineLearningServices/workspaces/onlineEndpoints@2023-10-01' existing = {
  parent: amlWorkspace
  name: auroraEndpointName
}

resource auroraDeployment 'Microsoft.MachineLearningServices/workspaces/onlineEndpoints/deployments@2023-10-01' = {
  parent: auroraEndpoint
  name: auroraDeploymentName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.MachineLearningServices/workspaces/onlineEndpoints/deployments'] ?? {})
  sku: {
    name: 'Default'
    capacity: 1
  }
  properties: {
    endpointComputeType: 'Managed'
    model: effectiveAuroraModelAssetId
    instanceType: auroraInstanceType
  }
}
