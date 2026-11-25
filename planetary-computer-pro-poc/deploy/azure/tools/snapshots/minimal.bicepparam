// Snapshot scenario: every component switched off, which exercises the false branches.
// Snapshot scenarios aren't deployable examples; see ../../parameters for those.
using '../../main.bicep'

param location = 'canadacentral'

param deployGeoCatalog = false
param deploySampleStorage = false
param deployAiAgent = false
param deployAuroraModel = false
param deployFabricPlane = false
param deployOneGridApp = false

param deploymentToken = 'snapshot'
