// =====================================================================================
// OneGrid brownfield: update the web app
// Re-runs only the provisioner's app-plane phases (foundry, chatagent) against an existing
// OneGrid stamp: it publishes the web app package you choose and refreshes the app's settings,
// in about 10 to 20 minutes instead of a full redeployment. It doesn't touch the Fabric
// workspace, and the chatagent phase keeps the Fabric-derived settings already on the app.
//
// It reads the settings the original deployment computed from that deployment's
// appProvisionSettings output, so the stamp must come from a template that has the output.
// Deploy it into the stamp's resource group:
//   az deployment group create -g <rg> --template-file brownfield/update-app/main.bicep \
//     --parameters oneGridAppPackageUrl=<url>
// =====================================================================================

targetScope = 'resourceGroup'

@description('URL of the OneGrid web app package (onegrid-app.zip) to publish, for example a versioned release asset.')
param oneGridAppPackageUrl string

@description('Name of the resource-group deployment that created the stamp: onegrid for a resource-group deployment, or the stampDeploymentName output of a subscription-scope deployment.')
param stampDeploymentName string = 'onegrid'

@description('Git ref the provisioner is fetched from: a branch, a tag, or a full commit SHA. Leave blank to use the one the stamp was deployed from.')
param oneGridRef string = ''

@description('The stamp\'s naming convention. Used only to find the provisioner identity, so it must match the stamp.')
@allowed([
  'legacy'
  'caf'
])
param namingConvention string = 'legacy'

@description('The stamp\'s workloadPrefix (caf naming only).')
param workloadPrefix string = 'og'

@description('The stamp\'s environmentType (caf naming only).')
@allowed([
  'dev'
  'test'
  'prod'
])
param environmentType string = 'dev'

@description('The stamp\'s location. With caf naming the provisioner identity\'s name includes its region code.')
param location string = resourceGroup().location

@description('Internal: makes every deployment re-run the script. Don\'t set it.')
param updateToken string = utcNow()

// Same rule as main.bicep's fabricPlaneIdentityName (tools/test_template_rules.py checks it).
var regionCodes = loadJsonContent('../../variables/locations.json')
var regionCode = regionCodes[?location] ?? location
var cafBase = '${toLower(workloadPrefix)}-${environmentType}-${regionCode}'
var isCaf = namingConvention == 'caf'
var provisionerIdentityName = isCaf ? 'id-${cafBase}-fabric' : 'pcpro-fabricplane-identity'
var scriptName = isCaf ? 'ds-${cafBase}-update-app' : 'pcpro-onegrid-update-app'

// A lookup of the stamp's deployment record, to read its outputs; not a nested deployment.
#disable-next-line no-deployments-resources
resource stamp 'Microsoft.Resources/deployments@2024-03-01' existing = {
  name: stampDeploymentName
}

resource provisionerIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: provisionerIdentityName
}

var stampSettings = stamp.properties.outputs.appProvisionSettings.value
var replaced = [
  'ONEGRID_APP_PACKAGE_URL'
  'ONEGRID_PHASES'
  'FABRIC_CAPACITY_ID'
  'ONEGRID_REF'
]

resource updateApp 'Microsoft.Resources/deploymentScripts@2023-08-01' = {
  name: scriptName
  location: location
  kind: 'AzurePowerShell'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${provisionerIdentity.id}': {}
    }
  }
  properties: {
    azPowerShellVersion: '11.5'
    retentionInterval: 'P1D'
    timeout: 'PT1H'
    cleanupPreference: 'OnSuccess'
    forceUpdateTag: updateToken
    // The fixed phases foundry and chatagent only: no free text reaches the provisioner.
    environmentVariables: concat(filter(stampSettings.environment, e => !contains(replaced, e.name)), [
      { name: 'ONEGRID_APP_PACKAGE_URL', value: oneGridAppPackageUrl }
      { name: 'ONEGRID_PHASES', value: 'foundry,chatagent' }
      { name: 'FABRIC_CAPACITY_ID', value: '' }
      { name: 'ONEGRID_REF', value: empty(oneGridRef) ? first(filter(stampSettings.environment, e => e.name == 'ONEGRID_REF')).value : oneGridRef }
    ])
    scriptContent: loadTextContent('../../scripts/onegrid-solution-provision.ps1')
  }
}

@description('Result of the app-plane phases (the provisioner\'s outputs).')
output result object = updateApp.properties.outputs
