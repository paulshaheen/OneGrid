// Microsoft Foundry account.
// The account alone, so the provisioners can wait for it without waiting for the model deployment.
//
// Called by main.bicep. Every parameter has the name of the main.bicep parameter or variable it
// receives (tools/check_modules.py), so names and conditions read the same in both files.

targetScope = 'resourceGroup'

param location string
param baseTags object
param tagsByResource object
param openAiName string

resource openAi 'Microsoft.CognitiveServices/accounts@2024-10-01' = {
  name: openAiName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.CognitiveServices/accounts'] ?? {})
  kind: 'OpenAI'
  sku: {
    name: 'S0'
  }
  properties: {
    customSubDomainName: openAiName
    publicNetworkAccess: 'Enabled'
  }
}
