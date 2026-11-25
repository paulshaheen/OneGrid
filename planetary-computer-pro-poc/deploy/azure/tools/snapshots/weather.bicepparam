// Snapshot scenario: Aurora weather inference only (workspace, endpoint, GPU deployment and
// the scheduled job), with no Fabric plane, web app, GeoCatalog, or AI agent.
// Snapshot scenarios aren't deployable examples; see ../../parameters for those.
using '../../main.bicep'

param location = 'northcentralus'

param deployGeoCatalog = false
param deploySampleStorage = true
param deployAiAgent = false

param deployAuroraModel = true
param createAuroraModelDeployment = true
param deployAuroraSchedule = true

param deploymentToken = 'snapshot'
