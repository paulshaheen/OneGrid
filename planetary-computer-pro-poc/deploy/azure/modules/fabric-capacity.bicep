// Microsoft Fabric capacity.
// An F-SKU capacity with the Fabric-plane identity as an administrator. Only the Fabric provisioner
// waits for it.
//
// Called by main.bicep. Every parameter has the name of the main.bicep parameter or variable it
// receives (tools/check_modules.py), so names and conditions read the same in both files.

targetScope = 'resourceGroup'

param location string
param baseTags object
param tagsByResource object
param fabricCapacityAdmin string
param fabricCapacityName string
param fabricCapacitySku string
param fabricPlaneIdentityName string

// Deployed elsewhere; main.bicep orders this module after them.
resource fabricPlaneIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: fabricPlaneIdentityName
}

// Optional: provision a Fabric capacity so the deployment doesn't require a pre-existing
// one. The in-template Fabric-plane identity is registered as a capacity admin so the
// headless provisioner can create the workspace and assign it to this capacity. An
// F-SKU is billed hourly until paused/deleted; ARM cannot create a free Trial capacity.
resource fabricCapacity 'Microsoft.Fabric/capacities@2023-11-01' = {
  name: fabricCapacityName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Fabric/capacities'] ?? {})
  sku: {
    name: fabricCapacitySku
    tier: 'Fabric'
  }
  properties: {
    administration: {
      members: concat(
        [ fabricPlaneIdentity.properties.principalId ],
        empty(fabricCapacityAdmin) ? [] : [ fabricCapacityAdmin ]
      )
    }
  }
}
