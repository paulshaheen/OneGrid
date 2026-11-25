// Snapshot scenario: caf naming at the longest inputs (a five-character prefix, prod, and a
// four-character region code) with every component on, plus tags and per-type tags. The tests
// check every predicted name against its length limit and that every taggable resource is tagged.
// Snapshot scenarios aren't deployable examples; see ../../parameters for those.
using '../../main.bicep'

param location = 'northcentralus'
param namingConvention = 'caf'
param workloadPrefix = 'abcde'
param environmentType = 'prod'
param tags = {
  costCenter: '1234'
}
param tagsByResource = {
  'Microsoft.Web/sites': {
    tier: 'web'
  }
}
param exemptStorageFromPolicy = true

param deployGeoCatalog = true
param deploySampleStorage = true
param deployAiAgent = true

param deployAuroraModel = true
param createAuroraModelDeployment = true
param deployAuroraSchedule = true

param deployFabricPlane = true
param createFabricCapacity = true
param createFabricConnection = true

param deployOneGridApp = true

param deploymentToken = 'snapshot'
