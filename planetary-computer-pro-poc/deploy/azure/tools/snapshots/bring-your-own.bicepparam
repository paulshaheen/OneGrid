// Snapshot scenario: the "existing resources" branches. An existing Fabric capacity and
// storage connection, a custom GeoCatalog name, a custom Aurora model asset, a pipeline image
// from another registry, a pre-created sign-in registration and refresh service principal,
// and a reduced module list.
// Snapshot scenarios aren't deployable examples; see ../../parameters for those.
using '../../main.bicep'

param location = 'eastus'
param exemptStorageFromPolicy = false

param deployGeoCatalog = true
param geoCatalogName = 'contosogeo01'
param deploySampleStorage = true
param deployAiAgent = true
param openAiDeploymentName = 'chat'
param openAiCapacity = 50

param deployAuroraModel = true
param auroraModelAssetId = 'azureml://registries/azureml/models/Aurora/versions/3'
param deployAuroraSchedule = true
param auroraJobImage = 'contosoacr.azurecr.io/aurora-pipeline:1.0'
param auroraJobCron = '0 6 * * *'

param deployFabricPlane = true
param fabricCapacityId = '/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/rg-fabric/providers/Microsoft.Fabric/capacities/contosofabric'
param fabricWorkspaceName = 'OneGrid-Contoso'
param fabricConnectionId = '11111111-1111-1111-1111-111111111111'

param deployOneGridApp = true
param oneGridModules = [
  'exec'
  'weather'
]
param entraSignInClientId = '22222222-2222-2222-2222-222222222222'
param refreshServicePrincipalClientId = '33333333-3333-3333-3333-333333333333'
param refreshServicePrincipalObjectId = '44444444-4444-4444-4444-444444444444'
param refreshServicePrincipalSecret = 'snapshot-only-not-a-secret'

param deploymentToken = 'snapshot'
