// OneGrid web app.
// The App Service plan and web app, and the web app's role on sample storage. Its GeoCatalog and
// forecast-job roles stay in main.bicep, so a GeoCatalog or Aurora failure doesn't block it.
//
// Called by main.bicep. Every parameter has the name of the main.bicep parameter or variable it
// receives (tools/check_modules.py), so names and conditions read the same in both files.

targetScope = 'resourceGroup'

param location string
param baseTags object
param tagsByResource object
param chatAgentAppName string
param chatAgentAppServiceSku string
param chatAgentPlanName string
param deployOneGridAppEffective bool
param oneGridAppPackageUrl string
param oneGridModules array
param sampleStorageName string
param storageBlobDataContributorRoleId string

// Deployed elsewhere; main.bicep orders this module after them.
resource sampleStorage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: sampleStorageName
}

// The OneGrid chat/report web app is declared here as first-class ARM resources (App Service
// on Linux/Node) rather than being created imperatively inside the provisioner. Declaring the
// plan + site + its managed identity means ARM owns their lifecycle (a failure surfaces on the
// deployment instead of being silently swallowed by a script phase), and the app's identity
// exists minutes before the provisioner issues Fabric/Kusto/PBI grants \u2014 which avoids the
// "All provided principals must be existing" propagation errors. The provisioner's chatagent
// phase then only publishes the prebuilt package and patches the Fabric-derived app settings it
// computes at run time.
resource chatAgentPlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: chatAgentPlanName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Web/serverfarms'] ?? {})
  kind: 'linux'
  sku: {
    name: chatAgentAppServiceSku
  }
  properties: {
    reserved: true
  }
}

resource chatAgentSite 'Microsoft.Web/sites@2023-12-01' = {
  name: chatAgentAppName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Web/sites'] ?? {})
  kind: 'app,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: chatAgentPlan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'NODE|22-lts'
      appCommandLine: 'node report-app/server/index.js'
      webSocketsEnabled: true
      alwaysOn: true
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      // Static settings only; the Fabric-derived env (endpoints, dataset/agent ids) is merged
      // in later by the provisioner via `az webapp config appsettings set` (which preserves
      // these). WEBSITE_RUN_FROM_PACKAGE mounts a prebuilt, self-contained zip read-only as
      // wwwroot - NO server-side build (no Oryx), so the empty-wwwroot/build-failure class of
      // bugs cannot occur. The site is BORN pointing at the public release asset (which always
      // exists), so it can never be bricked by a not-yet-populated private blob. The provisioner
      // then re-hosts the zip into this deployment's PRIVATE storage account and UPGRADES this
      // setting to the blob URL (fetched via the app's managed identity, Storage Blob Data Reader
      // granted below - no SAS) only AFTER a verified, non-empty upload. If the re-host never runs
      // or fails, the app keeps serving from the public URL instead of 404ing on an empty blob.
      appSettings: [
        { name: 'WEBSITE_RUN_FROM_PACKAGE', value: oneGridAppPackageUrl }
        { name: 'WEBSITE_NODE_DEFAULT_VERSION', value: '~22' }
        { name: 'REPORT_PORT', value: '8080' }
        { name: 'WEBSITES_PORT', value: '8080' }
        { name: 'ONEGRID_MODULES', value: empty(oneGridModules) ? 'none' : join(oneGridModules, ',') }
      ]
    }
  }
}

// Fabric-independent data-plane grants for the web app identity, declared here so they are in
// place (and propagated) before the provisioner runs. Foundry/Cognitive grants stay in the
// provisioner because the Foundry account may be created there (created-vs-reused).
// Contributor (not just Reader): the Asset Management page's upload feature
// (server.ts uploadAsset) writes new blobs to sample-assets using this same
// identity - Reader-only made every upload 403.
resource chatAgentStorageContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(deployOneGridAppEffective ? sampleStorage.id : resourceGroup().id, chatAgentAppName, storageBlobDataContributorRoleId)
  scope: sampleStorage
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributorRoleId)
    principalId: deployOneGridAppEffective ? chatAgentSite.identity.principalId : ''
    principalType: 'ServicePrincipal'
  }
}
