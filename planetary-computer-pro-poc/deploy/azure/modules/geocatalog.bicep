// Planetary Computer Pro GeoCatalog.
// The GeoCatalog, associated with the ingestion identity when sample storage is deployed.
//
// Called by main.bicep. Every parameter has the name of the main.bicep parameter or variable it
// receives (tools/check_modules.py), so names and conditions read the same in both files.

targetScope = 'resourceGroup'

param location string
param baseTags object
param tagsByResource object
param deploySampleStorage bool
param effectiveGeoCatalogName string
param geoCatalogTier string
param ingestIdentityName string

// Deployed elsewhere; main.bicep orders this module after them.
resource ingestIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: ingestIdentityName
}

resource geoCatalog 'Microsoft.Orbital/geoCatalogs@2026-04-15' = {
  name: effectiveGeoCatalogName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Orbital/geoCatalogs'] ?? {})
  // Associate the ingestion managed identity so the managed-identity ingestion path
  // (bring-your-own-data) works without a manual portal step.
  identity: deploySampleStorage ? {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${ingestIdentity.id}': {}
    }
  } : null
  properties: {
    tier: geoCatalogTier
  }
}
