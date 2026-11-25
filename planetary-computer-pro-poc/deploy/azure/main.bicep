// =====================================================================================
// Microsoft Planetary Computer Pro — Rapid POC
// Provisions a GeoCatalog and (optionally) a web app (Azure App Service, Node), sample-
// data storage, a Microsoft Foundry agent, and the Aurora weather model so you can
// prove the end-to-end ingest → configure → visualize flow.
// =====================================================================================

targetScope = 'resourceGroup'

// Microsoft Graph extension (configured in bicepconfig.json): used only for the optional
// Graph permission grant to the deployment identity (grantProvisionerGraphPermission).
extension microsoftGraphV1

// ------------------------------------------------------------------------------------
// Parameters
// ------------------------------------------------------------------------------------

@description('Azure region for all resources. Planetary Computer Pro GeoCatalog is available only in the regions listed here (Preview).')
@allowed([
  'eastus'
  'northcentralus'
  'westeurope'
  'canadacentral'
  'uksouth'
])
param location string = 'westeurope'

@description('Deploy the Planetary Computer Pro GeoCatalog (geospatial imagery catalog used by the web app\'s map layers and asset uploads). Turn off to deploy OneGrid without it; the web app then reads live Fabric data without catalog imagery.')
param deployGeoCatalog bool = true

@description('Exempt this deployment\'s storage accounts from Azure Policy that disables shared-key or public network access on storage (for example the Microsoft MCAPS governance policies). When true, the storage accounts are tagged with the opt-out tag below, the deployment scripts run on a dedicated tagged storage account, and public network access is set explicitly. Leave false unless your subscription enforces such a policy and your organization allows the exemption.')
param exemptStorageFromPolicy bool = false

@description('Tag name your storage policy honors as an exemption. Used only when exemptStorageFromPolicy is true.')
param storagePolicyExemptionTagName string = 'SecurityControl'

@description('Tag value your storage policy honors as an exemption. Used only when exemptStorageFromPolicy is true.')
param storagePolicyExemptionTagValue string = 'Ignore'

@description('Name of the Planetary Computer Pro GeoCatalog resource. Lowercase letters and numbers, 3-24 characters. Leave blank to auto-generate a unique name.')
@maxLength(24)
param geoCatalogName string = ''

@description('GeoCatalog service tier.')
@allowed([
  'Basic'
])
param geoCatalogTier string = 'Basic'

@description('Deploy a sample-data storage account and a user-assigned managed identity for the managed-identity ingestion path (bring-your-own-data scenario).')
param deploySampleStorage bool = true

@description('Deploy a Microsoft Foundry account + model deployment for agentic / reasoning GeoAI scenarios against the GeoCatalog.')
param deployAiAgent bool = true

@description('Enable automatic Entra ID sign-in wiring for the Explorer web app. When true, the provisioner creates (or reuses) a SPA app registration and sets ENTRA_CLIENT_ID/ENTRA_TENANT_ID. Auto-create requires the deployment identity to hold Microsoft Graph Application.ReadWrite.OwnedBy; otherwise supply entraSignInClientId.')
param enableEntraSignIn bool = true

@description('Optional pre-created Entra ID (SPA) app registration client ID for sign-in. Supply this when the deployment identity cannot create app registrations. Its SPA redirect URI must include https://<app-host>/auth/callback.')
param entraSignInClientId string = ''

@description('Grant the deployment identity (pcpro-fabricplane-identity) the Microsoft Graph application permission Application.ReadWrite.OwnedBy, so the setup scripts can create the Entra sign-in app registration and the service principal that binds and refreshes the Import semantic model. The person deploying must be able to grant Graph application permissions (Privileged Role Administrator or Global Administrator). Without it, sign-in stays unconfigured and the Import model is not refreshed.')
param grantProvisionerGraphPermission bool = false

@description('Optional existing service principal (app registration) the setup scripts use to bind and refresh the Import semantic model, when the deployment identity cannot create one (grantProvisionerGraphPermission off). Client (application) ID.')
param refreshServicePrincipalClientId string = ''

@description('Object ID of the service principal (enterprise application) for refreshServicePrincipalClientId.')
param refreshServicePrincipalObjectId string = ''

@description('Client secret for refreshServicePrincipalClientId.')
@secure()
param refreshServicePrincipalSecret string = ''

@description('Name of the Microsoft Foundry model deployment.')
param openAiDeploymentName string = 'gpt-5-mini'

@description('Model name in Microsoft Foundry.')
param openAiModelName string = 'gpt-5-mini'

@description('Model version in Microsoft Foundry.')
param openAiModelVersion string = '2025-08-07'

@description('Microsoft Foundry model deployment SKU.')
param openAiSkuName string = 'GlobalStandard'

@description('Microsoft Foundry model deployment capacity, in thousands of tokens per minute (TPM).')
param openAiCapacity int = 10

@description('Deploy the Microsoft Aurora weather foundation model on a GPU-backed Foundry managed-compute endpoint. Requires GPU (A100) quota, an Azure Marketplace subscription, and acceptance of the model terms.')
param deployAuroraModel bool = false

@description('GPU VM size for the Aurora managed-compute deployment. Aurora requires an A100-class SKU; you must have quota for it in the selected region.')
param auroraInstanceType string = 'Standard_NC24ads_A100_v4'

@description('Registry model asset ID for the Aurora managed-compute deployment. The official Microsoft storm-impact app uses azureml://registries/azureml/models/Aurora/versions/4. Leave blank to provision the Foundry workspace + endpoint only and deploy the model from the portal (the GPU deployment needs quota + accepted terms).')
param auroraModelAssetId string = ''

@description('Deploy the Aurora model onto the GPU endpoint for me using the official published model asset (azureml://registries/azureml/models/Aurora/versions/4) instead of pasting a model asset ID. Ignored when auroraModelAssetId is supplied. Still requires A100 quota in the region and accepted Azure Marketplace terms for Aurora.')
param createAuroraModelDeployment bool = false

@description('Deploy a scheduled Azure Container Apps Job that runs the Aurora forecast pipeline on the ECMWF cycle cadence (00/06/12/18 UTC), publishing weather-events.json to the model-outputs container so the map stays live without manual runs. The template also provisions a dedicated Azure Container Registry for the pipeline image. Requires the Aurora weather model (for the GPU endpoint) and sample storage.')
param deployAuroraSchedule bool = false

@description('Optional override for the Aurora pipeline container image, e.g. myregistry.azurecr.io/aurora-pipeline:latest. Leave blank to use the Azure Container Registry this template provisions (the template builds the image into it during deployment).')
param auroraJobImage string = ''

@description('Image tag for the Aurora pipeline image in the auto-provisioned registry. Ignored when auroraJobImage is set.')
param auroraJobImageTag string = 'latest'

@description('Cron schedule (UTC) for the Aurora forecast job. The default runs ~1 h after each synoptic cycle (00/06/12/18 UTC) to allow for input-data latency.')
param auroraJobCron string = '0 1,7,13,19 * * *'

// ------------------------------------------------------------------------------------
// OneGrid Fabric plane (additive) — see deploy/onegrid section below.
// Fabric (OneLake/Eventhouse/semantic model) is NOT provisionable by RG-scoped ARM, so
// the actual Fabric provisioning runs post-deploy via OneGrid's deploy.ps1 (Fabric REST).
// This template stays the authoritative PCP backend; these params only add the seam:
// a managed identity + storage read grant, and a ready-to-run OneGrid config as outputs.
// ------------------------------------------------------------------------------------
@description('Enable the OneGrid Fabric plane on top of this PCP backend: it provisions a Fabric workspace, lakehouse, eventhouse/KQL database, the geo_point_in_polygon hazard join + composite-risk tables, and (when a connection id is supplied) a OneLake shortcut to the model-outputs container. Fabric is not an ARM resource type, so this runs as an in-template deploymentScript (Fabric REST) using the Fabric-plane identity. Requires deploySampleStorage and a Microsoft Fabric capacity: an existing one (fabricCapacityId) or a new one (createFabricCapacity).')
param deployFabricPlane bool = false

@description('Existing Microsoft Fabric capacity resource id or capacity GUID (F-SKU or Trial). Provide one to reuse an existing capacity. Ignored when createFabricCapacity is true (the template provisions a new one instead).')
param fabricCapacityId string = ''

@description('Create a new Microsoft Fabric capacity (F-SKU) in this resource group instead of reusing an existing one. When true, fabricCapacityId is ignored and the Fabric plane deploys onto the freshly created capacity. Note: an F-SKU is billed hourly until paused or deleted; ARM cannot create a free Trial capacity.')
param createFabricCapacity bool = false

@description('SKU for the auto-created Fabric capacity (used only when createFabricCapacity is true). F2 is the smallest; scale up for heavier workloads.')
@allowed([ 'F2', 'F4', 'F8', 'F16', 'F32', 'F64', 'F128', 'F256', 'F512', 'F1024', 'F2048' ])
param fabricCapacitySku string = 'F2'

@description('Additional Fabric capacity administrator (used only when createFabricCapacity is true): a user principal name (email) or an Entra object id. The in-template Fabric-plane identity is always added as an admin so provisioning can assign the workspace; add a human admin here so you can manage the capacity in the Fabric portal.')
param fabricCapacityAdmin string = ''

@description('Display name of the Fabric workspace the OneGrid plane provisions.')
param fabricWorkspaceName string = 'OneGrid'

@description('GUID of a Fabric cloud connection to the sample storage account. Needed only for the OneLake shortcut to the model-outputs container; leave blank to provision the Fabric plane (workspace, lakehouse, eventhouse, hazard KQL) and add the shortcut later.')
param fabricConnectionId string = ''

@description('Instead of pasting an existing Fabric connection id, have the in-template provisioner create the storage connection for you using the Fabric workspace identity (secret-free): it provisions a workspace identity, grants it Storage Blob Data Reader on the sample storage account, creates an ADLS Gen2 connection bound to that identity, and builds the OneLake shortcut. Ignored when fabricConnectionId is supplied. Requires the Fabric tenant setting for service principals/workspace identities.')
param createFabricConnection bool = false

@description('Also stand up the OneGrid web application: the Microsoft Foundry account (reused from the AI agent above when present) and the chat/report App Service web app, deployed into THIS resource group. Requires the OneGrid Fabric plane. The in-template provisioner runs OneGrid deploy.ps1 for the foundry/dataagent/chatagent phases; because this creates resources and role assignments, the Fabric-plane identity is granted Owner on this resource group.')
param deployOneGridApp bool = false

@description('App Service plan pricing tier for the OneGrid chat/report web app. B1 (Basic) is the low-cost default; pick a Premium v3 tier (P0v3/P1v3/P2v3/P3v3) for production-grade CPU/memory, autoscale, and better cold-start. Only applies when the OneGrid web app is deployed.')
@allowed([
  'B1'
  'B2'
  'B3'
  'S1'
  'S2'
  'S3'
  'P0v3'
  'P1v3'
  'P2v3'
  'P3v3'
])
param chatAgentAppServiceSku string = 'B1'

@description('OneGrid app modules to enable in the web app (written to the ONEGRID_MODULES app setting). Allowed ids: exec (Executive Brief), weather (Weather Intelligence), twin (Digital Twin and Simulation), infra (IT/OT Infrastructure), sap (SAP S/4HANA), esu (ESU Planner), onerig (Oil and Gas solution), copilot (Copilot chat). Core pages are always on. An empty list enables only the core pages.')
param oneGridModules array = [
  'exec'
  'weather'
  'twin'
  'infra'
  'sap'
  'esu'
  'onerig'
  'copilot'
]

@description('SOURCE URL of the prebuilt, self-contained OneGrid web app package (zip) published by the "Release OneGrid App" GitHub Actions workflow. The provisioner downloads this and re-hosts it in the deployment\'s own (private) storage account; the web app then mounts it read-only via WEBSITE_RUN_FROM_PACKAGE using its managed identity (no public exposure, no SAS). No server-side build runs; the package already contains the built webapp + node_modules.')
param oneGridAppPackageUrl string = 'https://github.com/paulshaheen/OneGrid/releases/download/app-latest/onegrid-app.zip'

@description('Seed the full OneGrid historical demo dataset into the lakehouse/eventhouse (cloud-seeded from the public release bundle, ~hundreds of MB). Off by default to keep the deployment fast; enable for a fully populated demo.')
param deployOneGridData bool = false

@description('Unify Weather + Digital Twin onto one asset spine: the provisioner\'s \'unified\' phase generates the conformed og.* tables (dims + reliability + weather facts) in this deployment\'s lakehouse and deploys the OneGridModelImport Import model over them, then targets the app (PBI_DATASET) at it. Requires the OneGrid Fabric plane + app, and a refresh identity (grantProvisionerGraphPermission or refreshServicePrincipal*) so the model can be refreshed. On by default.')
param deployUnifiedModel bool = true

@description('Git repository the in-template provisioner clones OneGrid deploy.ps1 + accelerator content from. The OneGrid monorepo keeps the orchestrator at planetary-computer-pro-poc/infra/deploy.ps1.')
param oneGridRepoUrl string = 'https://github.com/paulshaheen/OneGrid.git'

@description('Git ref of the OneGrid repository to deploy: a branch, a tag, or a full commit SHA. The deployment scripts fetch the provisioner, the Fabric content and the forecast pipeline source from it. Pin a release tag for production.')
param oneGridRef string = 'main'

@description('URL of the historical data bundle (onegrid-data.zip) that the data seed (deployOneGridData) loads into the lakehouse and eventhouse. Pin a versioned release asset for repeatable deployments.')
param oneGridDataBundleUrl string = 'https://github.com/paulshaheen/OneGrid/releases/latest/download/onegrid-data.zip'

@description('Resource naming. legacy (the default) keeps the names earlier versions of this template used, so redeploying an existing environment updates it in place. caf builds Cloud Adoption Framework names, <type>-<workloadPrefix>-<environmentType>-<region>, with a short token where a name must be globally unique, and adds workload and environment tags. Switching an existing environment to caf deploys a second set of resources.')
@allowed([
  'legacy'
  'caf'
])
param namingConvention string = 'legacy'

@description('Workload prefix in caf names: 2 to 5 lowercase letters or numbers, starting with a letter. Choose one per workload and team, so that two deployments in one subscription use different names.')
@minLength(2)
@maxLength(5)
param workloadPrefix string = 'og'

@description('Environment in caf names and in the environment tag.')
@allowed([
  'dev'
  'test'
  'prod'
])
param environmentType string = 'dev'

@description('Tags for every resource that supports them, for example {"costCenter": "1234", "owner": "grid-ops"}. With caf naming they merge over the workload and environment tags.')
param tags object = {}

@description('Tags per resource type, in the shape the portal tag control returns: {"Microsoft.Web/sites": {"tier": "web"}}. Merged over tags for resources of that type.')
param tagsByResource object = {}

@description('Internal: unique per-deployment seed (do not set manually). Used ONLY to keep the Aurora Key Vault name fresh on every deployment operation, because Key Vault soft-deletes for 90 days and a name derived only from the resource group id collides with a vault left over from an earlier failed/torn-down deployment into the same RG (ConflictError: "A vault with the same name already exists in deleted state").')
param deploymentToken string = utcNow()

// ------------------------------------------------------------------------------------
// Variables
// ------------------------------------------------------------------------------------

// Naming. legacy keeps the names earlier versions used; caf builds
// <type>-<prefix>-<env>-<region> names, with a short token where a name must be globally unique
// (storage, Key Vault, registry, Foundry, web app, GeoCatalog, capacity, endpoint). Every name
// below reads `isCaf ? <caf> : <legacy>`; the legacy branch is unchanged.
var isCaf = namingConvention == 'caf'
var regionCodes = loadJsonContent('variables/locations.json')
var regionCode = regionCodes[?location] ?? location
var cafPrefix = toLower(workloadPrefix)
var cafBase = '${cafPrefix}-${environmentType}-${regionCode}'
var cafCompact = '${cafPrefix}${environmentType}${regionCode}'
var cafToken = take(uniqueString(resourceGroup().id, cafPrefix, environmentType), 4)
var namePrefix = isCaf ? cafBase : 'pcpro'

// Tags. caf adds workload and environment tags; tags and tagsByResource merge over them. The
// provisioner receives the same tags (ONEGRID_TAGS) for the resources it creates itself.
var defaultTags = isCaf ? {
  workload: 'onegrid'
  environment: environmentType
} : {}
var baseTags = union(defaultTags, tags)

// The OneGrid release this template belongs to. tools/prepare_release.py sets it when a
// release is cut; 'dev' marks a template taken from a branch.
var releaseVersion = 'dev'
// When no name is supplied (e.g. left blank in the portal form) generate a unique one
// here in the template — uniqueString() is an ARM function and is not available in
// createUiDefinition.json, so name generation must live in the template.
var effectiveGeoCatalogName = empty(geoCatalogName) ? (isCaf ? 'geo${cafCompact}${cafToken}' : toLower('pcpro${uniqueString(resourceGroup().id)}')) : geoCatalogName
var sampleStorageName = isCaf ? 'st${cafCompact}${cafToken}' : toLower('pcpro${uniqueString(resourceGroup().id)}')
// Opt-out tag for storage policies (see exemptStorageFromPolicy) and the dedicated storage
// account the deployment scripts use when that exemption is on.
var storageExemptTags = exemptStorageFromPolicy ? { '${storagePolicyExemptionTagName}': storagePolicyExemptionTagValue } : {}
var scriptStorageName = isCaf ? 'st${cafCompact}${cafToken}ds' : toLower('pcpro${uniqueString(resourceGroup().id)}scr')
var ingestIdentityName = isCaf ? 'id-${cafBase}-ingest' : '${namePrefix}-ingest-identity'
var sampleContainerName = 'sample-assets'
var onegridAppPackageContainerName = 'onegrid-app-package'
// Runtime location of the web app package inside the private storage account. Built from the
// account name (not a resource reference) so it resolves regardless of resource ordering and
// honors sovereign-cloud storage suffixes. The web app mounts THIS via its managed identity.
var oneGridAppPackageBlobUrl = 'https://${sampleStorageName}.blob.${environment().suffixes.storage}/${onegridAppPackageContainerName}/onegrid-app.zip'
// Container the Aurora storm-impact notebook uploads its weather model outputs to
// (matches UPLOAD_CONTAINER_NAME in the app .env).
var modelOutputsContainerName = 'model-outputs'

// Storage Blob Data Reader — lets the ingestion managed identity read blobs for ingestion.
var storageBlobDataReaderRoleId = '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'

// Storage Blob Data Contributor — lets the Aurora job's managed identity WRITE its scratch
// channel SAS and the published weather-events.json to the sample storage account.
var storageBlobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

// Container Apps Jobs Operator — read/start/stop a Container Apps Job (no write/delete).
// Lets the web app trigger the Aurora forecast job on demand without granting it any
// ability to redefine, delete, or reconfigure the job.
var containerAppsJobsOperatorRoleId = 'b9a307c4-5aa3-4b52-ba60-2b17c136cd7b'

// Microsoft Foundry agent.
var openAiName = isCaf ? 'aif-${cafBase}-${cafToken}' : toLower('pcpro-oai-${uniqueString(resourceGroup().id)}')
// Cognitive Services OpenAI User — key-less inference access.
var cognitiveServicesOpenAiUserRoleId = '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'

// Aurora managed-compute (Azure ML / Foundry) workspace + GPU endpoint.
var amlSuffix = take(uniqueString(resourceGroup().id), 8)
var amlWorkspaceName = isCaf ? 'mlw-${cafBase}' : 'pcpro-aml-${amlSuffix}'
var amlStorageName = isCaf ? 'st${cafCompact}${cafToken}ml' : toLower('pcproaml${take(uniqueString(resourceGroup().id), 12)}')
// NOT amlSuffix: Key Vault names are globally unique and soft-delete for 90 days, so a
// name derived only from the (stable) resource group id collides with a soft-deleted
// vault from a prior deploy/teardown of this same RG. Fold in deploymentToken so every
// deployment operation gets a fresh name; everything else keeps the stable amlSuffix.
// caf: a stable name. Redeploying after deleting the resource group needs the soft-deleted vault purged.
var amlKeyVaultName = isCaf ? 'kv-${cafBase}-${cafToken}' : 'pcpro-kv-${take(uniqueString(resourceGroup().id, deploymentToken), 13)}'
var amlApplicationInsightsName = isCaf ? 'appi-${cafBase}' : 'pcpro-ai-${amlSuffix}'
var auroraEndpointName = isCaf ? 'mle-${cafBase}-${cafToken}' : 'aurora-${amlSuffix}'
var auroraDeploymentName = 'aurora'
var azureMLDataScientistRoleId = 'f6c7c914-8db3-469d-8ca1-694a8f32e121'
// The GPU model deployment only runs when a model asset ID is supplied (it needs GPU
// quota + accepted marketplace terms); otherwise just the workspace + endpoint deploy.
// When the caller ticks "deploy it for me" (createAuroraModelDeployment) and hasn't pasted
// an id, fall back to the official published Aurora model asset.
var auroraDefaultModelAssetId = 'azureml://registries/azureml/models/Aurora/versions/4'
var effectiveAuroraModelAssetId = !empty(auroraModelAssetId) ? auroraModelAssetId : (createAuroraModelDeployment ? auroraDefaultModelAssetId : '')
var deployAuroraDeployment = deployAuroraModel && !empty(effectiveAuroraModelAssetId)

// Scheduled Aurora forecast job (Azure Container Apps Job). It needs the GPU endpoint
// to call and the sample storage account for its scratch channel + published output, so
// it deploys only when those are present. The template also provisions a dedicated
// Azure Container Registry for the pipeline image (each deployment is self-contained —
// no shared/external registry), and grants the job's identity AcrPull on it.
var containerAppsEnvName = isCaf ? 'cae-${cafBase}' : '${namePrefix}-cae-${amlSuffix}'
var logAnalyticsName = isCaf ? 'log-${cafBase}' : '${namePrefix}-logs-${amlSuffix}'
var auroraJobName = isCaf ? 'caj-${cafBase}-aurora' : '${namePrefix}-aurora-job-${amlSuffix}'
var auroraJobIdentityName = isCaf ? 'id-${cafBase}-aurorajob' : '${namePrefix}-aurora-job-identity'
var auroraAcrName = isCaf ? 'cr${cafCompact}${cafToken}' : toLower('pcproacr${amlSuffix}')
var acrPullRoleId = '7f951dda-4ed3-4680-a7ca-43fe172d538d'
// Contributor — the in-template ACR build (az acr build) needs registries/scheduleRun/action
// to queue the ACR Task; AcrPull/AcrPush do not include it. Scoped to the registry only.
var acrContributorRoleId = 'b24988ac-6180-42a0-ab88-20f7382dd24c'
// Build the pipeline image into the auto-provisioned ACR at deploy time so the scheduled
// job can be created against a real manifest. Only when we own the registry — a supplied
// auroraJobImage is the caller's responsibility.
var buildAuroraImage = deployAuroraJob && empty(auroraJobImage)
// Scratch container the Aurora endpoint streams tensors through (the blob "channel").
var auroraChannelContainerName = 'aurora-channel'
var deployAuroraJob = deployAuroraSchedule && deployAuroraModel && deploySampleStorage
// By default the job pulls from the ACR this template provisions; an explicit
// auroraJobImage overrides it (bring-your-own registry / prebuilt image).
var auroraJobImageRef = !empty(auroraJobImage) ? auroraJobImage : '${auroraAcrName}.azurecr.io/aurora-pipeline:${auroraJobImageTag}'
// Configure image pull with the job's managed identity when the image lives in an ACR
// (the auto-provisioned one, or an external *.azurecr.io the caller supplied).
var auroraJobUsesAcr = deployAuroraJob && (empty(auroraJobImage) || contains(auroraJobImage, '.azurecr.io'))
var auroraJobRegistryServer = empty(auroraJobImage) ? '${auroraAcrName}.azurecr.io' : (contains(auroraJobImage, '.azurecr.io') ? split(auroraJobImage, '/')[0] : '')

// OneGrid Fabric plane (additive). The plane needs sample storage (for the model-outputs
// container the OneLake shortcut targets), so it only engages when that is present.
var deployFabricPlaneEffective = deployFabricPlane && deploySampleStorage
var fabricPlaneIdentityName = isCaf ? 'id-${cafBase}-fabric' : '${namePrefix}-fabricplane-identity'
// The OneGrid web app (Foundry + App Service) rides on top of the Fabric plane.
var deployOneGridAppEffective = deployFabricPlaneEffective && deployOneGridApp
// The chat/report web app (Azure App Service, Linux/Node) is a first-class ARM resource so
// ARM owns its lifecycle and its managed identity exists before the provisioner runs its
// Fabric/Kusto/PBI grants. The web app name must be GLOBALLY unique (Azure App
// Service names are unique across all of Azure), so it carries a uniqueString suffix
// derived from the resource group — stable per RG (redeploys reuse the same site) but
// distinct across RGs/subscriptions. The computed name is passed to the provisioner
// via CHAT_AGENT_APP_NAME so both sides agree (see onegrid-solution-provision.ps1).
var chatAgentAppName = isCaf ? 'app-${cafBase}-${cafToken}' : '${namePrefix}-onegrid-app-${uniqueString(resourceGroup().id)}'
var chatAgentPlanName = isCaf ? 'asp-${cafBase}' : '${chatAgentAppName}-plan'
// GeoCatalog Administrator (data-plane) — lets the web app identity browse tenant STAC
// collections/imagery under managed identity.
var geoCatalogAdminRoleId = 'c9c97b9c-105d-4bb5-a2a7-7d15666c2484'
// Optionally provision a Fabric capacity in-template instead of requiring an existing one.
var createFabricCapacityEffective = deployFabricPlaneEffective && createFabricCapacity
var fabricCapacityName = isCaf ? 'fc${cafCompact}${cafToken}' : toLower('${namePrefix}${uniqueString(resourceGroup().id)}fab')
// Optionally have the provisioner create the storage connection via workspace identity
// (only when the caller didn't supply an existing connection id).
var createFabricConnectionEffective = deployFabricPlaneEffective && createFabricConnection && empty(fabricConnectionId)
// User Access Administrator — lets the Fabric-plane identity grant the workspace identity
// Storage Blob Data Reader on the sample storage account at deploy time.
var userAccessAdministratorRoleId = '18d7d88d-d35e-4fb5-a5c3-7773c20a72d9'
// Owner — the OneGrid provisioner creates resources AND Azure role assignments
// (grants the chat-app identity Storage Blob Data Reader / Cognitive Services User),
// which Contributor cannot do. Scoped to THIS resource group only.
var ownerRoleId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'
// Phases handed to OneGrid deploy.ps1 -Only, mapped from the selected components.
// The provisioning is SPLIT into two independent deploymentScripts so a failure in one
// plane does not block the other (a dead/failed Fabric capacity used to skip the whole
// provisioner - including GeoCatalog/Foundry/storage/Aurora wiring that has nothing to do
// with Fabric). See the two deploymentScripts below.
//
//  * APP plane (runs ALWAYS when the web app is selected; NO dependency on the Fabric
//    capacity): stands up Foundry + the chat/report web app and wires the app-native
//    services (GeoCatalog, Foundry, storage, Aurora endpoint, report API). The
//    chatagent phase omits KUSTO_*/PBI_*/DATA_AGENT_* when no Fabric state is present, so
//    it never blanks the Fabric settings the fabric plane writes later.
//  * FABRIC plane (depends on the Fabric capacity; skipped cleanly if the capacity failed):
//    builds the Fabric workspace/lakehouse/eventhouse/KQL/semantic model/data agent, then
//    re-runs chatagent to layer the live KUSTO_*/PBI_*/DATA_AGENT_* onto the already-wired
//    app, plus the eventhouse/PBI permission grants.
var ogAppPhases = deployOneGridApp ? [ 'foundry', 'chatagent' ] : []
var ogFabricPhases = concat([ 'workspace', 'core', 'fabricplane', 'artifacts', 'semantic', 'oge', 'governance' ], deployOneGridData ? [ 'data' ] : [], deployOneGridApp ? [ 'dataagent', 'chatagent' ] : [], [ 'permissions' ])
var ogAppPhasesCsv = join(ogAppPhases, ',')
var ogFabricPhasesCsv = join(ogFabricPhases, ',')
// Combined list retained for the informational output (which phases this deployment runs).
var ogPhasesCsv = join(concat(ogFabricPhases, ogAppPhases), ',')
// The app-plane provisioner only makes sense when the web app is selected.
var deployAppProvision = deployFabricPlaneEffective && deployOneGridApp
var appProvisionScriptName = isCaf ? 'ds-${cafBase}-app' : '${namePrefix}-onegrid-provision-app'
var fabricProvisionScriptName = isCaf ? 'ds-${cafBase}-fabric' : '${namePrefix}-onegrid-provision-fabric'
var auroraImageBuildScriptName = isCaf ? 'ds-${cafBase}-image' : '${namePrefix}-aurora-image-build'
// With caf naming, the default workspace name gets the prefix and environment, so two
// deployments in one tenant don't share (and take over) one workspace.
var effectiveFabricWorkspaceName = isCaf && fabricWorkspaceName == 'OneGrid' ? 'OneGrid-${cafPrefix}-${environmentType}' : fabricWorkspaceName

// ------------------------------------------------------------------------------------
// Core resource (optional): the Planetary Computer Pro GeoCatalog
// ------------------------------------------------------------------------------------

module geoCatalogModule 'modules/geocatalog.bicep' = if (deployGeoCatalog) {
  name: take('${deployment().name}-geocatalog', 64)
  params: {
    baseTags: baseTags
    tagsByResource: tagsByResource
    location: location
    deploySampleStorage: deploySampleStorage
    effectiveGeoCatalogName: effectiveGeoCatalogName
    geoCatalogTier: geoCatalogTier
    ingestIdentityName: ingestIdentityName
  }
  dependsOn: [
    sampleStorageModule
  ]
}

// ------------------------------------------------------------------------------------
// Optional: sample-data storage + user-assigned managed identity (BYO-data ingestion)
// ------------------------------------------------------------------------------------

module sampleStorageModule 'modules/sample-storage.bicep' = if (deploySampleStorage) {
  name: take('${deployment().name}-sample-storage', 64)
  params: {
    baseTags: baseTags
    tagsByResource: tagsByResource
    location: location
    auroraChannelContainerName: auroraChannelContainerName
    deployAuroraJob: deployAuroraJob
    deployOneGridAppEffective: deployOneGridAppEffective
    deploySampleStorage: deploySampleStorage
    exemptStorageFromPolicy: exemptStorageFromPolicy
    ingestIdentityName: ingestIdentityName
    modelOutputsContainerName: modelOutputsContainerName
    onegridAppPackageContainerName: onegridAppPackageContainerName
    sampleContainerName: sampleContainerName
    sampleStorageName: sampleStorageName
    storageBlobDataReaderRoleId: storageBlobDataReaderRoleId
    storageExemptTags: storageExemptTags
  }
}

// Storage for the deployment scripts' container file share. Deployment scripts require
// shared-key access; Azure normally creates this account itself, but a policy that disables
// shared key breaks that, so when exempt we supply our own tagged account instead.
var deployScriptStorage = exemptStorageFromPolicy && (deployFabricPlaneEffective || buildAuroraImage)
resource scriptStorage 'Microsoft.Storage/storageAccounts@2023-05-01' = if (deployScriptStorage) {
  name: scriptStorageName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Storage/storageAccounts'] ?? {}, storageExemptTags)
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    allowBlobPublicAccess: false
    allowSharedKeyAccess: true
    publicNetworkAccess: 'Enabled'
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
  }
}
var scriptStorageSettings = deployScriptStorage ? {
  storageAccountName: scriptStorage.name
  storageAccountKey: scriptStorage.listKeys().keys[0].value
} : null

module fabricIdentityModule 'modules/fabric-identity.bicep' = if (deployFabricPlaneEffective) {
  name: take('${deployment().name}-fabric-identity', 64)
  params: {
    baseTags: baseTags
    tagsByResource: tagsByResource
    location: location
    createFabricConnectionEffective: createFabricConnectionEffective
    deployFabricPlaneEffective: deployFabricPlaneEffective
    deployOneGridAppEffective: deployOneGridAppEffective
    fabricPlaneIdentityName: fabricPlaneIdentityName
    ownerRoleId: ownerRoleId
    sampleStorageName: sampleStorageName
    storageBlobDataContributorRoleId: storageBlobDataContributorRoleId
    storageBlobDataReaderRoleId: storageBlobDataReaderRoleId
    userAccessAdministratorRoleId: userAccessAdministratorRoleId
  }
  dependsOn: [
    sampleStorageModule
  ]
}

// Optional: Microsoft Graph Application.ReadWrite.OwnedBy for the deployment identity, so the
// setup scripts can create the sign-in app registration and the Import-model refresh SP.
var grantGraphToProvisioner = grantProvisionerGraphPermission && deployFabricPlaneEffective
resource graphServicePrincipal 'Microsoft.Graph/servicePrincipals@v1.0' existing = if (grantGraphToProvisioner) {
  appId: '00000003-0000-0000-c000-000000000000'
}
resource provisionerGraphRole 'Microsoft.Graph/appRoleAssignedTo@v1.0' = if (grantGraphToProvisioner) {
  appRoleId: '18a4783c-866b-4cc7-a460-3d5e5662c884' // Application.ReadWrite.OwnedBy
  principalId: fabricPlaneIdentity.properties.principalId
  resourceId: graphServicePrincipal.id
  dependsOn: [
    fabricIdentityModule
  ]
}

module fabricCapacityModule 'modules/fabric-capacity.bicep' = if (createFabricCapacityEffective) {
  name: take('${deployment().name}-fabric-capacity', 64)
  params: {
    baseTags: baseTags
    tagsByResource: tagsByResource
    location: location
    fabricCapacityAdmin: fabricCapacityAdmin
    fabricCapacityName: fabricCapacityName
    fabricCapacitySku: fabricCapacitySku
    fabricPlaneIdentityName: fabricPlaneIdentityName
  }
  dependsOn: [
    fabricIdentityModule
  ]
}

module webAppModule 'modules/web-app.bicep' = if (deployOneGridAppEffective) {
  name: take('${deployment().name}-web-app', 64)
  params: {
    baseTags: baseTags
    tagsByResource: tagsByResource
    location: location
    chatAgentAppName: chatAgentAppName
    chatAgentAppServiceSku: chatAgentAppServiceSku
    chatAgentPlanName: chatAgentPlanName
    deployOneGridAppEffective: deployOneGridAppEffective
    oneGridAppPackageUrl: oneGridAppPackageUrl
    oneGridModules: oneGridModules
    sampleStorageName: sampleStorageName
    storageBlobDataContributorRoleId: storageBlobDataContributorRoleId
  }
  dependsOn: [
    sampleStorageModule
  ]
}

// ------------------------------------------------------------------------------------
// Resources the modules deploy, looked up by name for the outputs, the provisioner settings
// and the cross-module role assignments below. ARM reads a lookup as soon as its own
// dependencies allow, so each one carries its module's condition and waits for the module;
// otherwise a first deployment reads it before it exists (tools/check_dependencies.py).
// ------------------------------------------------------------------------------------
resource geoCatalog 'Microsoft.Orbital/geoCatalogs@2026-04-15' existing = if (deployGeoCatalog) {
  name: effectiveGeoCatalogName
  dependsOn: [
    geoCatalogModule
  ]
}

resource ingestIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = if (deploySampleStorage) {
  name: ingestIdentityName
  dependsOn: [
    sampleStorageModule
  ]
}

resource sampleStorage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = if (deploySampleStorage) {
  name: sampleStorageName
  dependsOn: [
    sampleStorageModule
  ]
}

resource fabricPlaneIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = if (deployFabricPlaneEffective) {
  name: fabricPlaneIdentityName
  dependsOn: [
    fabricIdentityModule
  ]
}

resource fabricCapacity 'Microsoft.Fabric/capacities@2023-11-01' existing = if (createFabricCapacityEffective) {
  name: fabricCapacityName
  dependsOn: [
    fabricCapacityModule
  ]
}

resource chatAgentSite 'Microsoft.Web/sites@2023-12-01' existing = if (deployOneGridAppEffective) {
  name: chatAgentAppName
  dependsOn: [
    webAppModule
  ]
}

resource openAi 'Microsoft.CognitiveServices/accounts@2024-10-01' existing = if (deployAiAgent) {
  name: openAiName
  dependsOn: [
    foundryAccountModule
  ]
}

resource auroraJobIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = if (deployAuroraJob) {
  name: auroraJobIdentityName
  dependsOn: [
    auroraJobModule
  ]
}

resource auroraJob 'Microsoft.App/jobs@2024-03-01' existing = if (deployAuroraJob) {
  name: auroraJobName
  dependsOn: [
    auroraJobModule
  ]
}

resource chatAgentGeoCatalogAdmin 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployOneGridAppEffective && deployGeoCatalog) {
  name: guid(deployGeoCatalog ? geoCatalog.id : resourceGroup().id, chatAgentAppName, geoCatalogAdminRoleId)
  scope: geoCatalog
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', geoCatalogAdminRoleId)
    principalId: deployOneGridAppEffective ? chatAgentSite.identity.principalId : ''
    principalType: 'ServicePrincipal'
  }
  dependsOn: [
    geoCatalogModule
    webAppModule
  ]
}

// Lets the app's "Run Aurora forecast now" button start the scheduled Container Apps Job
// on demand (the same job the cron trigger runs), scoped ONLY to that one job resource -
// not the environment or registry. Container Apps Jobs Operator = read/start/stop only
// (no write/delete), so the app identity cannot redefine or remove the job.
resource chatAgentAuroraJobOperator 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (deployAuroraJob && deployOneGridAppEffective) {
  name: guid(auroraJob.id, chatAgentAppName, containerAppsJobsOperatorRoleId)
  scope: auroraJob
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', containerAppsJobsOperatorRoleId)
    principalId: deployOneGridAppEffective ? chatAgentSite.identity.principalId : ''
    principalType: 'ServicePrincipal'
  }
  dependsOn: [
    auroraJobModule
    webAppModule
  ]
}

// In-template provisioning of the whole OneGrid solution. Fabric workspaces/lakehouses/
// eventhouses/KQL are not ARM resource types, and the Foundry account and web app need
// settings derived from them, so we run OneGrid's own orchestrator (deploy.ps1) headless as a
// deploymentScript (Azure PowerShell image → pwsh; git + az CLI installed at runtime),
// under the Fabric-plane identity.
//
// The provisioning is intentionally SPLIT across two deploymentScripts so a failure in one
// plane no longer takes the other down. The scripts share the same environment except for
// ONEGRID_PHASES (which phases each runs) and FABRIC_CAPACITY_ID (only the fabric plane
// references the capacity resource, so only IT is skipped when the capacity fails):
var provisionCommonEnv = [
  { name: 'SUBSCRIPTION_ID', value: subscription().subscriptionId }
  { name: 'LOCATION', value: location }
  { name: 'DEPLOY_UNIFIED_MODEL', value: string(deployUnifiedModel) }
  { name: 'TARGET_RESOURCE_GROUP', value: resourceGroup().name }
  { name: 'NAME_PREFIX', value: namePrefix }
  { name: 'CHAT_AGENT_APP_NAME', value: chatAgentAppName }
  { name: 'ONEGRID_APP_PACKAGE_URL', value: oneGridAppPackageUrl }
  { name: 'ONEGRID_APP_PACKAGE_BLOB_URL', value: oneGridAppPackageBlobUrl }
  { name: 'ONEGRID_APP_STORAGE_ACCOUNT', value: sampleStorageName }
  { name: 'ONEGRID_APP_PACKAGE_CONTAINER', value: onegridAppPackageContainerName }
  { name: 'IDENTITY_CLIENT_ID', value: deployFabricPlaneEffective ? fabricPlaneIdentity.properties.clientId : '' }
  { name: 'ONEGRID_REPO', value: oneGridRepoUrl }
  { name: 'ONEGRID_REF', value: oneGridRef }
  { name: 'FABRIC_WORKSPACE', value: effectiveFabricWorkspaceName }
  { name: 'FABRIC_CONNECTION_ID', value: fabricConnectionId }
  { name: 'PCP_CREATE_CONNECTION', value: string(createFabricConnectionEffective) }
  { name: 'PCP_STORAGE_ACCOUNT_NAME', value: sampleStorageName }
  { name: 'PCP_STORAGE_ACCOUNT_ID', value: deployFabricPlaneEffective ? sampleStorage.id : '' }
  { name: 'PCP_BLOB_ENDPOINT', value: deployFabricPlaneEffective ? sampleStorage.properties.primaryEndpoints.blob : '' }
  { name: 'PCP_DFS_ENDPOINT', value: deployFabricPlaneEffective ? sampleStorage.properties.primaryEndpoints.dfs : '' }
  { name: 'PCP_MODEL_CONTAINER', value: modelOutputsContainerName }
  { name: 'PCP_OPENAI_ENDPOINT', value: deployAiAgent ? openAi.properties.endpoint : '' }
  { name: 'PCP_OPENAI_ACCOUNT_ID', value: deployAiAgent ? openAi.id : '' }
  { name: 'PCP_OPENAI_DEPLOYMENT', value: deployAiAgent ? openAiDeploymentName : '' }
  { name: 'PCP_GEOCATALOG_URI', value: deployGeoCatalog ? geoCatalog.properties.catalogUri : '' }
  { name: 'PCP_GEOCATALOG_ID', value: deployGeoCatalog ? geoCatalog.id : '' }
  { name: 'PCP_SAMPLE_CONTAINER', value: sampleContainerName }
  // Deterministic AML managed-online-endpoint scoring URL (https://<endpoint>.<region>.inference.ml.azure.com/score) -
  // NOT a symbolic reference to the auroraEndpoint/amlWorkspace/amlKeyVault resource chain. That chain can fail
  // independently (GPU quota, Key Vault soft-delete, etc.); a symbolic reference here previously made BOTH
  // provisioner deploymentScripts implicitly depend on it via this shared env block, so a Key Vault conflict
  // silently skipped app-plane wiring too (GeoCatalog/Foundry/storage never got set). A plain string has no such
  // dependency - the app just probes it and shows "Unreachable" if the endpoint never came up.
  { name: 'PCP_AURORA_ENDPOINT', value: deployAuroraModel ? 'https://${auroraEndpointName}.${location}.inference.ml.azure.com/score' : '' }
  { name: 'PCP_AURORA_DEPLOYED', value: string(deployAuroraDeployment) }
  // Deterministic job name (no resource reference) so the app can be told which Container
  // Apps Job to start on demand - see chatAgentAuroraJobOperator above for the RBAC grant.
  { name: 'PCP_AURORA_JOB_NAME', value: deployAuroraJob ? auroraJobName : '' }
  { name: 'ENTRA_SIGNIN_ENABLED', value: enableEntraSignIn ? 'true' : 'false' }
  { name: 'ENTRA_SIGNIN_CLIENT_ID', value: entraSignInClientId }
  // The person deploying becomes an Admin of the Fabric workspace, so they can open it.
  { name: 'FABRIC_WORKSPACE_ADMIN_OBJECT_ID', value: deployer().objectId }
  // Optional pre-created Import-model refresh service principal (see refreshServicePrincipal*).
  { name: 'REFRESH_SP_TENANT_ID', value: tenant().tenantId }
  { name: 'REFRESH_SP_CLIENT_ID', value: refreshServicePrincipalClientId }
  { name: 'REFRESH_SP_OBJECT_ID', value: refreshServicePrincipalObjectId }
  { name: 'REFRESH_SP_SECRET', secureValue: refreshServicePrincipalSecret }
  // Historical data bundle for the data phase (deployOneGridData).
  { name: 'ONEGRID_DATA_BUNDLE_URL', value: oneGridDataBundleUrl }
  // Tags for the resources the provisioner creates itself, as JSON.
  { name: 'ONEGRID_TAGS', value: string(baseTags) }
]

// --- APP plane -----------------------------------------------------------------------
// Stands up Foundry + wires the chat/report web app's app-native services (GeoCatalog,
// Foundry, storage, Aurora endpoint, report API). It has NO reference to the Fabric
// capacity, so it runs even when the capacity failed or was never requested - which is why
// GeoCatalog/Foundry/storage/Aurora now light up independently of Fabric. FABRIC_CAPACITY_ID
// is passed empty here on purpose (no symbolic capacity reference = no implicit dependency).
resource appProvisionScript 'Microsoft.Resources/deploymentScripts@2023-08-01' = if (deployAppProvision) {
  name: appProvisionScriptName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Resources/deploymentScripts'] ?? {})
  kind: 'AzurePowerShell'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${fabricPlaneIdentity.id}': {}
    }
  }
  properties: {
    azPowerShellVersion: '11.5'
    retentionInterval: 'P1D'
    timeout: 'PT2H'
    cleanupPreference: 'OnSuccess'
    storageAccountSettings: scriptStorageSettings
    // Without this, an otherwise-unchanged redeploy is a no-op for this script (Azure skips
    // re-running it), while chatAgentSite's inline appSettings still gets fully replaced by
    // ARM's PUT down to the 4 baseline values - silently wiping GEOCATALOG_URI/FOUNDRY_ENDPOINT/
    // SAMPLE_CONTAINER_URL/etc. Forcing a re-run every deployment re-applies them every time.
    forceUpdateTag: deploymentToken
    environmentVariables: concat(provisionCommonEnv, [
      { name: 'ONEGRID_PHASES', value: ogAppPhasesCsv }
      { name: 'FABRIC_CAPACITY_ID', value: '' }
    ])
    scriptContent: loadTextContent('scripts/onegrid-solution-provision.ps1')
  }
  // The identity and its grants, storage and its containers, the web app, and the services
  // the scripts' settings read. Not the Fabric capacity, the Aurora chain or the model
  // deployment (tools/check_dependencies.py).
  dependsOn: [
    fabricIdentityModule
    sampleStorageModule
    webAppModule
    geoCatalogModule
    foundryAccountModule
    provisionerGraphRole
  ]
}

// --- FABRIC plane --------------------------------------------------------------------
// Builds the Fabric workspace/lakehouse/eventhouse/KQL/semantic model/data agent, then
// re-runs chatagent to layer the live KUSTO_*/PBI_*/DATA_AGENT_* onto the already-wired app
// (the chatagent phase MERGES app settings and omits Fabric keys when absent, so the two
// scripts never clobber each other), plus the eventhouse/PBI permission grants. It
// references the Fabric capacity via FABRIC_CAPACITY_ID, so a failed capacity skips ONLY
// this script - the app plane above still completes. It depends on the app plane (when the
// app is deployed) so it is the last writer of the app settings and the app already exists.
resource fabricPlaneScript 'Microsoft.Resources/deploymentScripts@2023-08-01' = if (deployFabricPlaneEffective) {
  name: fabricProvisionScriptName
  location: location
  tags: union(baseTags, tagsByResource[?'Microsoft.Resources/deploymentScripts'] ?? {})
  kind: 'AzurePowerShell'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${fabricPlaneIdentity.id}': {}
    }
  }
  properties: {
    azPowerShellVersion: '11.5'
    retentionInterval: 'P1D'
    timeout: 'PT3H'
    cleanupPreference: 'OnSuccess'
    storageAccountSettings: scriptStorageSettings
    // Same reasoning as appProvisionScript above: force a re-run every deployment so the
    // Fabric-derived app settings (KUSTO_*/PBI_*/DATA_AGENT_*) get re-applied after ARM resets
    // chatAgentSite's appSettings to baseline on every redeploy.
    forceUpdateTag: deploymentToken
    environmentVariables: concat(provisionCommonEnv, [
      { name: 'ONEGRID_PHASES', value: ogFabricPhasesCsv }
      { name: 'FABRIC_CAPACITY_ID', value: createFabricCapacityEffective ? fabricCapacity.id : fabricCapacityId }
    ])
    scriptContent: loadTextContent('scripts/onegrid-solution-provision.ps1')
  }
  dependsOn: [
    fabricIdentityModule
    sampleStorageModule
    webAppModule
    geoCatalogModule
    foundryAccountModule
    fabricCapacityModule
    provisionerGraphRole
    ...(deployAppProvision ? [ appProvisionScript ] : [])
  ]
}

// ------------------------------------------------------------------------------------
// Optional: Microsoft Foundry — agentic / reasoning GeoAI scenarios
// ------------------------------------------------------------------------------------

module foundryAccountModule 'modules/foundry-account.bicep' = if (deployAiAgent) {
  name: take('${deployment().name}-foundry-account', 64)
  params: {
    baseTags: baseTags
    tagsByResource: tagsByResource
    location: location
    openAiName: openAiName
  }
}
module foundryModelModule 'modules/foundry-model.bicep' = if (deployAiAgent) {
  name: take('${deployment().name}-foundry-model', 64)
  params: {
    cognitiveServicesOpenAiUserRoleId: cognitiveServicesOpenAiUserRoleId
    openAiCapacity: openAiCapacity
    openAiDeploymentName: openAiDeploymentName
    openAiModelName: openAiModelName
    openAiModelVersion: openAiModelVersion
    openAiName: openAiName
    openAiSkuName: openAiSkuName
  }
  dependsOn: [
    foundryAccountModule
  ]
}

// ------------------------------------------------------------------------------------
// Optional: Microsoft Aurora weather model on a Foundry (Azure ML) managed-compute GPU
// endpoint. The workspace + endpoint always deploy with this component; the GPU model
// deployment only runs when an Aurora model asset ID is supplied (it needs GPU quota +
// accepted marketplace terms).
// ------------------------------------------------------------------------------------

module auroraWorkspaceModule 'modules/aurora-workspace.bicep' = if (deployAuroraModel) {
  name: take('${deployment().name}-aurora-workspace', 64)
  params: {
    baseTags: baseTags
    tagsByResource: tagsByResource
    location: location
    amlApplicationInsightsName: amlApplicationInsightsName
    amlKeyVaultName: amlKeyVaultName
    amlStorageName: amlStorageName
    amlWorkspaceName: amlWorkspaceName
    auroraEndpointName: auroraEndpointName
  }
}
module auroraModelModule 'modules/aurora-model.bicep' = if (deployAuroraDeployment) {
  name: take('${deployment().name}-aurora-model', 64)
  params: {
    baseTags: baseTags
    tagsByResource: tagsByResource
    location: location
    amlWorkspaceName: amlWorkspaceName
    auroraDeploymentName: auroraDeploymentName
    auroraEndpointName: auroraEndpointName
    auroraInstanceType: auroraInstanceType
    effectiveAuroraModelAssetId: effectiveAuroraModelAssetId
  }
  dependsOn: [
    auroraWorkspaceModule
  ]
}
module auroraJobModule 'modules/aurora-job.bicep' = if (deployAuroraJob) {
  name: take('${deployment().name}-aurora-job', 64)
  params: {
    baseTags: baseTags
    tagsByResource: tagsByResource
    location: location
    acrContributorRoleId: acrContributorRoleId
    acrPullRoleId: acrPullRoleId
    amlWorkspaceName: amlWorkspaceName
    auroraAcrName: auroraAcrName
    auroraChannelContainerName: auroraChannelContainerName
    auroraEndpointName: auroraEndpointName
    auroraJobCron: auroraJobCron
    auroraJobIdentityName: auroraJobIdentityName
    auroraJobImage: auroraJobImage
    auroraJobImageRef: auroraJobImageRef
    auroraJobImageTag: auroraJobImageTag
    auroraJobName: auroraJobName
    auroraJobRegistryServer: auroraJobRegistryServer
    auroraJobUsesAcr: auroraJobUsesAcr
    azureMLDataScientistRoleId: azureMLDataScientistRoleId
    buildAuroraImage: buildAuroraImage
    containerAppsEnvName: containerAppsEnvName
    deployAuroraJob: deployAuroraJob
    deployAuroraModel: deployAuroraModel
    deploySampleStorage: deploySampleStorage
    deployScriptStorage: deployScriptStorage
    logAnalyticsName: logAnalyticsName
    modelOutputsContainerName: modelOutputsContainerName
    auroraImageBuildScriptName: auroraImageBuildScriptName
    oneGridRef: oneGridRef
    oneGridRepoUrl: oneGridRepoUrl
    sampleStorageName: sampleStorageName
    scriptStorageName: scriptStorageName
    storageBlobDataContributorRoleId: storageBlobDataContributorRoleId
  }
  dependsOn: [
    auroraWorkspaceModule
    sampleStorageModule
    scriptStorage
  ]
}

// ------------------------------------------------------------------------------------
// Outputs
// ------------------------------------------------------------------------------------
output geoCatalogResourceId string = deployGeoCatalog ? geoCatalog.id : 'not-deployed'
@description('The GeoCatalog URI (catalogUri), including the platform-assigned domain hash. Use as GEOCATALOG_URL for the ingest script and Explorer.')
output geoCatalogUri string = deployGeoCatalog ? geoCatalog.properties.catalogUri : 'not-deployed'
@description('Open the GeoCatalog in the portal and copy the GeoCatalog URI from the Overview blade; use it as GEOCATALOG_URL for the ingest script and Explorer.')
output geoCatalogPortalHint string = deployGeoCatalog ? 'Portal → ${effectiveGeoCatalogName} → Overview → GeoCatalog URI' : 'not-deployed'
output sampleStorageAccount string = deploySampleStorage ? sampleStorageName : 'not-deployed'
output sampleContainer string = deploySampleStorage ? sampleContainerName : 'not-deployed'
output sampleContainerUrl string = deploySampleStorage ? '${sampleStorage.properties.primaryEndpoints.blob}${sampleContainerName}' : 'not-deployed'
output aiAgentEndpoint string = deployAiAgent ? openAi.properties.endpoint : 'not-deployed'
output aiAgentDeployment string = deployAiAgent ? openAiDeploymentName : 'not-deployed'
output auroraWorkspace string = deployAuroraModel ? amlWorkspaceName : 'not-deployed'
output auroraEndpoint string = deployAuroraModel ? auroraEndpointName : 'not-deployed'
output auroraModelDeployed bool = deployAuroraDeployment
@description('Whether the scheduled Aurora forecast job (Container Apps Job) was deployed. Requires the Aurora model + sample storage components.')
output auroraScheduleDeployed bool = deployAuroraJob
output auroraJobName string = deployAuroraJob ? auroraJobName : 'not-deployed'
@description('Cron schedule (UTC) the Aurora forecast job runs on.')
output auroraJobSchedule string = deployAuroraJob ? auroraJobCron : 'not-deployed'
@description('Principal (object) ID of the Aurora job managed identity. AcrPull on the auto-provisioned registry is granted for you; grant it on any external registry you point auroraJobImage at.')
output auroraJobIdentityPrincipalId string = deployAuroraJob ? auroraJobIdentity.properties.principalId : 'not-deployed'
@description('Name of the auto-provisioned Azure Container Registry for the pipeline image (empty when a custom auroraJobImage is supplied).')
output auroraAcrName string = (deployAuroraJob && empty(auroraJobImage)) ? auroraAcrName : 'not-deployed'
@description('The pipeline image is built into the auto-provisioned registry automatically at deploy time. Use this command only to rebuild it manually (e.g. after changing the pipeline code).')
output auroraImageBuildCommand string = (deployAuroraJob && empty(auroraJobImage)) ? 'az acr build -r ${auroraAcrName} -t aurora-pipeline:${auroraJobImageTag} aurora' : 'not-applicable'
output ingestIdentityClientId string = deploySampleStorage ? ingestIdentity.properties.clientId : 'not-deployed'
output ingestIdentityObjectId string = deploySampleStorage ? ingestIdentity.properties.principalId : 'not-deployed'

// ------------------------------------------------------------------------------------
// OneGrid Fabric-plane outputs (additive). Fabric can't be provisioned by ARM, so these
// hand the Fabric plane everything it needs: the exact OneGrid `pcp` config (derived from
// this deployment's real resources) plus the command to run it. Feed fabricPlaneConfig
// into OneGrid's config.json (the wrapper deploy-onegrid-on-pcp.ps1 does this for you).
// ------------------------------------------------------------------------------------
@description('Whether the OneGrid Fabric plane was provisioned (workspace, lakehouse, eventhouse, hazard KQL, and identity + storage read grant) in this deployment.')
output fabricPlaneEnabled bool = deployFabricPlaneEffective
@description('Principal (object) ID of the OneGrid Fabric-plane managed identity (has Storage Blob Data Reader on the sample storage account).')
output fabricPlaneIdentityPrincipalId string = deployFabricPlaneEffective ? fabricPlaneIdentity.properties.principalId : 'not-deployed'
@description('Microsoft Fabric capacity id/GUID the OneGrid plane deploys onto (the auto-created capacity resource id when createFabricCapacity is true, otherwise the supplied value).')
output fabricPlaneCapacityId string = deployFabricPlaneEffective ? (createFabricCapacityEffective ? fabricCapacity.id : fabricCapacityId) : 'not-deployed'
@description('Result of the in-template Fabric provisioning: workspace/lakehouse/eventhouse ids, KQL apply status, and OneLake shortcut status.')
output fabricPlaneProvisionResult object = deployFabricPlaneEffective ? fabricPlaneScript.properties.outputs : {}
@description('Result of the in-template app-plane provisioning (Foundry + chat/report web app wiring for GeoCatalog/Foundry/storage/Aurora). Runs independently of the Fabric capacity.')
output appPlaneProvisionResult object = deployAppProvision ? appProvisionScript.properties.outputs : {}
@description('Ready-to-run OneGrid config fragment (reuseExistingFoundry + fabric + pcp). Merge into OneGrid config.json; still set pcp.connectionId to a Fabric cloud connection for the OneLake shortcut.')
output fabricPlaneConfig object = deployFabricPlaneEffective ? {
  reuseExistingFoundry: deployAiAgent
  fabric: {
    capacityId: createFabricCapacityEffective ? fabricCapacity.id : fabricCapacityId
    workspaceName: effectiveFabricWorkspaceName
  }
  pcp: {
    storageAccountName: sampleStorageName
    storageAccountId: sampleStorage.id
    blobEndpoint: sampleStorage.properties.primaryEndpoints.blob
    modelOutputsContainer: modelOutputsContainerName
    shortcutName: 'pcp_model_outputs'
    connectionId: ''
    openAiEndpoint: deployAiAgent ? openAi.properties.endpoint : ''
    openAiAccountId: deployAiAgent ? openAi.id : ''
    geoCatalogUri: deployGeoCatalog ? geoCatalog.properties.catalogUri : ''
  }
} : {}
@description('The Fabric plane is provisioned in-template. If no fabricConnectionId was supplied, create a Fabric cloud connection to the sample storage account and re-deploy with fabricConnectionId set to add the OneLake shortcut to model-outputs.')
output fabricPlaneCommand string = deployFabricPlaneEffective ? (empty(fabricConnectionId) ? 'provisioned (set fabricConnectionId to add the OneLake shortcut)' : 'provisioned (shortcut included)') : 'not-applicable'

// ------------------------------------------------------------------------------------
// OneGrid solution outputs (the full-in-button path). These reflect exactly which OneGrid
// deploy.ps1 phases ran and, when the web app was included, where to reach it.
// ------------------------------------------------------------------------------------
@description('Whether the OneGrid web app (Microsoft Foundry + chat/report App Service web app) was provisioned in this resource group.')
output oneGridAppEnabled bool = deployOneGridAppEffective
@description('OneGrid deploy.ps1 phases the in-template provisioner ran (mapped from the selected components).')
output oneGridPhases string = deployFabricPlaneEffective ? ogPhasesCsv : 'not-deployed'
@description('Public URL of the OneGrid chat/report web app (the ARM-declared App Service). It runs the prebuilt release package from the start; chat and reports work once the provisioner adds the Fabric-derived app settings.')
output oneGridAppUrl string = deployOneGridAppEffective ? 'https://${chatAgentSite.properties.defaultHostName}' : 'not-deployed'

@description('OneGrid release this template belongs to; "dev" for a template taken from a branch rather than a release.')
output releaseVersion string = releaseVersion

@description('Names of the deployment scripts this deployment runs (they depend on namingConvention).')
output deploymentScriptNames object = {
  appProvision: appProvisionScriptName
  fabricProvision: fabricProvisionScriptName
  auroraImageBuild: auroraImageBuildScriptName
}

@description('Names of the user-assigned managed identities (they depend on namingConvention).')
output managedIdentityNames array = [
  ingestIdentityName
  fabricPlaneIdentityName
  auroraJobIdentityName
]

@description('What brownfield/update-app needs to re-run the app-plane provisioner against this stamp: the provisioner settings this deployment computed (without the refresh secret) and the stamp location.')
output appProvisionSettings object = {
  location: location
  environment: filter(provisionCommonEnv, e => e.name != 'REFRESH_SP_SECRET')
}
