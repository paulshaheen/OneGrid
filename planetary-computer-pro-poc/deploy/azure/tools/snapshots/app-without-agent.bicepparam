// Snapshot scenario: the Fabric plane and web app without the AI agent or GeoCatalog, so the
// provisioner creates its own Microsoft Foundry account and the web app's GeoCatalog role is
// skipped. Sign-in wiring is off and no modules are enabled.
// Snapshot scenarios aren't deployable examples; see ../../parameters for those.
using '../../main.bicep'

param location = 'uksouth'

param deployGeoCatalog = false
param deploySampleStorage = true
param deployAiAgent = false

param deployFabricPlane = true
param fabricCapacityId = '22222222-3333-4444-5555-666666666666'

param deployOneGridApp = true
param oneGridModules = []
param enableEntraSignIn = false

param deploymentToken = 'snapshot'
