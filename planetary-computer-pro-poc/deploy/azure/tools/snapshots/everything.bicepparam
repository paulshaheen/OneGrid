// Snapshot scenario: every component and every optional branch switched on, including the
// Aurora GPU deployment, the scheduled job with the template-built image, a new Fabric
// capacity with an admin, a new storage connection, sign-in, the Graph grant, the data seed,
// and the policy-exempt script storage path.
// Snapshot scenarios aren't deployable examples; see ../../parameters for those.
using '../../main.bicep'

param location = 'westeurope'
param exemptStorageFromPolicy = true

param deployGeoCatalog = true
param deploySampleStorage = true
param deployAiAgent = true

param deployAuroraModel = true
param createAuroraModelDeployment = true
param deployAuroraSchedule = true

param deployFabricPlane = true
param createFabricCapacity = true
param fabricCapacitySku = 'F64'
param fabricCapacityAdmin = 'admin@contoso.com'
param createFabricConnection = true
param deployUnifiedModel = true

param deployOneGridApp = true
param chatAgentAppServiceSku = 'P1v3'
param deployOneGridData = true

param enableEntraSignIn = true
param grantProvisionerGraphPermission = true

param deploymentToken = 'snapshot'
