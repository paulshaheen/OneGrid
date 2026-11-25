// Scheduled Aurora forecast job.
// Log Analytics, the Container Apps environment, the job identity, the pipeline registry and the
// in-template image build, the job's roles, and the scheduled Container Apps job. The job waits
// for the endpoint, not for the GPU model deployment.
//
// Called by main.bicep. Every parameter has the name of the main.bicep parameter or variable it
// receives (tools/check_modules.py), so names and conditions read the same in both files.

targetScope = 'resourceGroup'

param location string
param baseTags object
param tagsByResource object
param acrContributorRoleId string
param acrPullRoleId string
param amlWorkspaceName string
param auroraAcrName string
param auroraChannelContainerName string
param auroraEndpointName string
param auroraJobCron string
param auroraJobIdentityName string
param auroraJobImage string
param auroraJobImageRef string
param auroraJobImageTag string
param auroraJobName string
param auroraJobRegistryServer string
param auroraJobUsesAcr bool
param azureMLDataScientistRoleId string
param buildAuroraImage bool
param containerAppsEnvName string
param deployAuroraJob bool
param deployAuroraModel bool
param deploySampleStorage bool
param deployScriptStorage bool
param logAnalyticsName string
param modelOutputsContainerName string
param auroraImageBuildScriptName string
param oneGridRef string
param oneGridRepoUrl string
param sampleStorageName string
param scriptStorageName string
param storageBlobDataContributorRoleId string

// Deployed elsewhere; main.bicep orders this module after them.
resource sampleStorage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: sampleStorageName
}

resource scriptStorage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: scriptStorageName
}

resource amlWorkspace 'Microsoft.MachineLearningServices/workspaces@2023-10-01' existing = {
  name: amlWorkspaceName
}

resource auroraEndpoint 'Microsoft.MachineLearningServices/workspaces/onlineEndpoints@2023-10-01' existing = {
  parent: amlWorkspace
  name: auroraEndpointName
}

// Storage for the image-build script's file share when the policy exemption is on (see main.bicep).
var scriptStorageSettings = deployScriptStorage ? {
  storageAccountName: scriptStorage.name
  storageAccountKey: scriptStorage.listKeys().keys[0].value
} : null

// ------------------------------------------------------------------------------------
// Optional: scheduled Aurora forecast job on an Azure Container Apps Job. This is the
// production "make it live" trigger — a light CPU job that runs the pipeline
// (build initial conditions → call the Aurora GPU endpoint → track → publish
// weather-events.json) on the ECMWF cycle cadence. The GPU stays in the standing Foundry
// endpoint (as the Aurora Foundry docs assume); this job is just the scheduled client.
// It authenticates to the endpoint and storage with its own managed identity (no keys).
// ------------------------------------------------------------------------------------
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: logAnalyticsName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.OperationalInsights/workspaces'] ?? {})
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

resource containerAppsEnv 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: containerAppsEnvName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.App/managedEnvironments'] ?? {})
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: deployAuroraJob ? logAnalytics.properties.customerId : ''
        sharedKey: deployAuroraJob ? logAnalytics.listKeys().primarySharedKey : ''
      }
    }
  }
}

resource auroraJobIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: auroraJobIdentityName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.ManagedIdentity/userAssignedIdentities'] ?? {})
}

// Dedicated registry for the pipeline image so each deployment is self-contained (no
// shared/external ACR). The auroraImageBuild deployment script builds the image into it.
resource auroraAcr 'Microsoft.ContainerRegistry/registries@2023-11-01-preview' = if (deployAuroraJob && empty(auroraJobImage)) {
  name: auroraAcrName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.ContainerRegistry/registries'] ?? {})
  sku: {
    name: 'Basic'
  }
  properties: {
    adminUserEnabled: false
  }
}

// Let the job pull its image from the auto-provisioned registry with its managed identity.
resource auroraJobAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployAuroraJob && empty(auroraJobImage)) {
  name: guid(auroraAcr.id, auroraJobIdentityName, acrPullRoleId)
  scope: auroraAcr
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPullRoleId)
    principalId: deployAuroraJob ? auroraJobIdentity.properties.principalId : ''
    principalType: 'ServicePrincipal'
  }
}

// Give the same identity Contributor on the registry so the in-template build step can
// queue an ACR Task (az acr build). Scoped to the registry only.
resource auroraJobAcrContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (buildAuroraImage) {
  name: guid(auroraAcr.id, auroraJobIdentityName, acrContributorRoleId)
  scope: auroraAcr
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrContributorRoleId)
    principalId: deployAuroraJob ? auroraJobIdentity.properties.principalId : ''
    principalType: 'ServicePrincipal'
  }
}

// Build the pipeline image INTO the auto-provisioned registry before the job is created.
// Container Apps validates the image manifest at create time, so an empty registry makes
// the job fail with MANIFEST_UNKNOWN. This server-side ACR Task build (az acr build) makes
// the one-click deploy self-contained — no manual post-deploy `az acr build`.
resource auroraImageBuild 'Microsoft.Resources/deploymentScripts@2023-08-01' = if (buildAuroraImage) {
  name: auroraImageBuildScriptName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Resources/deploymentScripts'] ?? {})
  kind: 'AzureCLI'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${auroraJobIdentity.id}': {}
    }
  }
  properties: {
    azCliVersion: '2.62.0'
    retentionInterval: 'P1D'
    timeout: 'PT45M'
    cleanupPreference: 'OnSuccess'
    storageAccountSettings: scriptStorageSettings
    environmentVariables: [
      { name: 'ONEGRID_REPO', value: oneGridRepoUrl }
      { name: 'ONEGRID_REF', value: oneGridRef }
      { name: 'ACR_NAME', value: auroraAcrName }
      { name: 'IMAGE_TAG', value: auroraJobImageTag }
      { name: 'IDENTITY_CLIENT_ID', value: buildAuroraImage ? auroraJobIdentity.properties.clientId : '' }
      { name: 'SUBSCRIPTION_ID', value: subscription().subscriptionId }
    ]
    // Fetches oneGridRef with init + fetch rather than `clone --branch`, so a branch, a tag
    // or a full commit SHA all work.
    // Single-quoted string with explicit \n escapes so the compiled scriptContent is pure
    // LF. A multi-line ''' literal on a CRLF-saved file bakes in \r, which breaks bash in
    // the Linux container (e.g. "set: pipefail\r: invalid option name").
    scriptContent: 'set -euo pipefail\necho "az login --identity ($IDENTITY_CLIENT_ID)"\naz login --identity --username "$IDENTITY_CLIENT_ID" --allow-no-subscriptions -o none\naz account set --subscription "$SUBSCRIPTION_ID" -o none 2>/dev/null || true\nif ! command -v git >/dev/null 2>&1; then (apk add --no-cache git 2>/dev/null) || (apt-get update -y && apt-get install -y git); fi\nrm -rf /tmp/src\necho "fetching $ONEGRID_REPO ($ONEGRID_REF)"\ngit init -q /tmp/src\ngit -C /tmp/src remote add origin "$ONEGRID_REPO"\ngit -C /tmp/src fetch -q --depth 1 origin "$ONEGRID_REF"\ngit -C /tmp/src checkout -q FETCH_HEAD\ncd /tmp/src/planetary-computer-pro-poc\necho "building aurora-pipeline:$IMAGE_TAG into $ACR_NAME (ACR Task)"\naz acr build -r "$ACR_NAME" -t "aurora-pipeline:$IMAGE_TAG" aurora\necho "done"\n'
  }
  dependsOn: [
    auroraJobAcrContributor
  ]
}

// The job writes its scratch channel SAS and the published weather-events.json to the
// sample storage account, so it needs Storage Blob Data Contributor there.
resource auroraJobBlobRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(sampleStorage.id, auroraJobIdentityName, storageBlobDataContributorRoleId)
  scope: sampleStorage
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributorRoleId)
    principalId: deployAuroraJob ? auroraJobIdentity.properties.principalId : ''
    principalType: 'ServicePrincipal'
  }
}

// The job invokes the Aurora online endpoint and mints its AAD token via managed
// identity, so it needs AzureML Data Scientist on the workspace (same as the web app).
resource auroraJobMlRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(amlWorkspace.id, auroraJobIdentityName, azureMLDataScientistRoleId)
  scope: amlWorkspace
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', azureMLDataScientistRoleId)
    principalId: deployAuroraJob ? auroraJobIdentity.properties.principalId : ''
    principalType: 'ServicePrincipal'
  }
}

resource auroraJob 'Microsoft.App/jobs@2024-03-01' = {
  name: auroraJobName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.App/jobs'] ?? {})
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${auroraJobIdentity.id}': {}
    }
  }
  properties: {
    environmentId: containerAppsEnv.id
    configuration: {
      triggerType: 'Schedule'
      replicaTimeout: 3600
      replicaRetryLimit: 1
      scheduleTriggerConfig: {
        cronExpression: auroraJobCron
        parallelism: 1
        replicaCompletionCount: 1
      }
      registries: auroraJobUsesAcr ? [
        {
          server: auroraJobRegistryServer
          identity: auroraJobIdentity.id
        }
      ] : []
    }
    template: {
      containers: [
        {
          name: 'aurora-pipeline'
          image: auroraJobImageRef
          resources: {
            // Consumption Container Apps cap at cpu 2.0 / memory 4.0Gi; the heavy compute
            // runs on the GPU Foundry endpoint, the job just orchestrates the pipeline.
            cpu: json('2.0')
            memory: '4Gi'
          }
          env: [
            // Selects the job's user-assigned identity for DefaultAzureCredential.
            {
              name: 'AZURE_CLIENT_ID'
              value: deployAuroraJob ? auroraJobIdentity.properties.clientId : ''
            }
            {
              name: 'AURORA_ENDPOINT'
              value: deployAuroraModel ? auroraEndpoint.properties.scoringUri : ''
            }
            // Public, real-time NOAA GFS initial conditions (no credentials). With no
            // ANALYSIS_TIME set, the pipeline targets the latest available synoptic cycle.
            {
              name: 'INITIAL_CONDITION_SOURCE'
              value: 'gfs'
            }
            {
              name: 'AURORA_NUM_STEPS'
              value: '20'
            }
            {
              name: 'DETECTION_BBOX'
              value: '-160,7,-55,62'
            }
            {
              name: 'AURORA_BLOB_ACCOUNT_URL'
              value: deploySampleStorage ? sampleStorage.properties.primaryEndpoints.blob : ''
            }
            {
              name: 'AURORA_BLOB_CONTAINER'
              value: auroraChannelContainerName
            }
            {
              name: 'OUTPUT_CONTAINER_URL'
              value: deploySampleStorage ? '${sampleStorage.properties.primaryEndpoints.blob}${modelOutputsContainerName}' : ''
            }
            {
              name: 'OUTPUT_BLOB_NAME'
              value: 'weather-events.json'
            }
          ]
        }
      ]
    }
  }
  dependsOn: [
    // Ensure the image manifest exists in the registry before Container Apps validates it.
    auroraImageBuild
  ]
}
