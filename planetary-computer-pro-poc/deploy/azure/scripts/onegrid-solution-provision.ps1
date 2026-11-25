<#
================================================================================
 OneGrid full-solution provisioner — runs INSIDE the ARM deployment
 (Microsoft.Resources/deploymentScripts, kind = AzurePowerShell).
================================================================================
 The Fabric operational plane (workspace/lakehouse/eventhouse/KQL/eventstream/
 notebooks/pipeline/semantic model/report) is NOT made of ARM resource types, and the
 Foundry account and web app need settings derived from it. Instead of re-porting that
 logic, this script stands them up by running OneGrid's own battle-tested
 orchestrator (planetary-computer-pro-poc/infra/deploy.ps1) headless, under the
 deployment's user-assigned managed identity, wired to the PCP backend this template built.

 It:
   1. installs the toolchain the orchestrator needs (git + az CLI) if missing;
   2. logs the az CLI in as the deployment identity (az login --identity);
   3. clones the OneGrid repo (shallow, LFS skipped — data is cloud-seeded);
   4. writes config.json from the ARM params + PCP outputs passed as env vars;
   5. runs ./deploy.ps1 -Only <phases mapped from the selected components>;
   6. returns the resulting workspace / app ids as deployment outputs.

 All inputs arrive as environment variables set by the Bicep deploymentScripts
 resource. This script is intentionally idempotent: deploy.ps1 reuses existing
 items by name, so re-running is safe.

 HONESTY: this path cannot be validated end-to-end without a live Azure + Fabric
 tenant. The first real deployment is the validation pass. Documented prereqs
 (Fabric tenant "service principals can create workspaces" setting, capacity
 admin, Managed Identity Operator on the identity) still apply.
================================================================================
#>
$ErrorActionPreference = 'Stop'
function Log($m, $c = 'Cyan') { Write-Host "[$(Get-Date -f HH:mm:ss)] $m" -ForegroundColor $c }

# Force UTF-8 so the Python-based az CLI can print its success glyphs without dying.
$env:PYTHONUTF8 = '1'; $env:PYTHONIOENCODING = 'utf-8'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# --- 1. Toolchain: git + az CLI --------------------------------------------------
# The AzurePowerShell deployment-script image is Ubuntu 22.04 (per MS docs: an Az
# PowerShell module version >= 9 runs on Ubuntu 22.04), executing as root, with
# apt-get + curl available but NO az CLI, git, python or sudo preinstalled. deploy.ps1
# shells out to the az CLI, so `az` is REQUIRED; `git` is optional - the clone step
# below falls back to a source-zip download when git is unavailable.
# -ErrorAction Ignore, not SilentlyContinue: SilentlyContinue still records a CommandNotFound
# error, and the deployment-script service reports the FIRST recorded error as the script's
# failure, hiding the real one.
function Have($cmd) { [bool](Get-Command $cmd -ErrorAction Ignore) }

function Invoke-Bash([string]$cmd) {
  # Run a bash command, streaming its combined output to the deployment-script log.
  & bash -c $cmd 2>&1 | ForEach-Object { Log "  $_" 'DarkGray' }
  return $LASTEXITCODE
}

if (-not (Have 'az')) {
  Log 'az CLI missing - installing via the Microsoft apt installer (aka.ms/InstallAzureCLIDeb)...'
  # Canonical Debian/Ubuntu install path: it adds the Microsoft apt repo and installs
  # azure-cli plus its bundled python runtime. azure-cli is NOT in the default Ubuntu
  # repos, so a plain `apt-get install azure-cli` fails - this installer is required.
  # We run as root, so no sudo is needed (and sudo is absent from the image).
  Invoke-Bash 'export DEBIAN_FRONTEND=noninteractive; curl -sL https://aka.ms/InstallAzureCLIDeb | bash' | Out-Null
  $env:PATH = "$env:PATH:/usr/bin:/usr/local/bin"
}
if (-not (Have 'az')) { throw 'az CLI is required but could not be installed in the deployment container (Ubuntu 22.04 / apt).' }

if (-not (Have 'git')) {
  Log 'git missing - installing via apt-get...'
  Invoke-Bash 'export DEBIAN_FRONTEND=noninteractive; apt-get update -y && apt-get install -y git' | Out-Null
}
# NOTE: git is intentionally NOT hard-required - the clone step falls back to a zip download.

# --- 2. Log the az CLI in as the deployment identity ------------------------------
# The script service already ran Connect-AzAccount -Identity for Az PowerShell, but
# deploy.ps1 shells out to the az CLI, which needs its own login.
Log 'az login --identity...'
if ($env:IDENTITY_CLIENT_ID) {
  # az CLI 2.71+ removed `--username` for managed-identity login; the current flag is
  # `--client-id`. Try it first, then fall back to `--username` for older CLI images.
  & az login --identity --client-id $env:IDENTITY_CLIENT_ID --allow-no-subscriptions --only-show-errors 2>$null | Out-Null
  if ($LASTEXITCODE -ne 0) {
    Log 'az login --client-id failed; retrying with legacy --username flag...' 'Yellow'
    & az login --identity --username $env:IDENTITY_CLIENT_ID --allow-no-subscriptions --only-show-errors | Out-Null
  }
} else {
  & az login --identity --allow-no-subscriptions --only-show-errors | Out-Null
}
if ($env:SUBSCRIPTION_ID) { & az account set --subscription $env:SUBSCRIPTION_ID --only-show-errors 2>$null | Out-Null }

# Register the Fabric resource provider. A subscription with a zero Fabric regional
# quota (BadRequest: RegionalQuota 0) is usually one where Microsoft.Fabric was never
# registered — registering it grants the default capacity-unit quota. Idempotent + fast
# when already registered. Best-effort: never fail the run just for this.
try {
  $fabricState = (& az provider show --namespace Microsoft.Fabric --query registrationState -o tsv 2>$null)
  if ($fabricState -ne 'Registered') {
    Log "registering Microsoft.Fabric resource provider (current: $fabricState)..."
    & az provider register --namespace Microsoft.Fabric --only-show-errors 2>$null | Out-Null
  } else { Log 'Microsoft.Fabric resource provider already registered' }
} catch { Log "Microsoft.Fabric provider registration skipped: $($_.Exception.Message)" 'Yellow' }


# --- 3. Clone the OneGrid orchestrator + accelerator content ----------------------
$repo = if ($env:ONEGRID_REPO) { $env:ONEGRID_REPO } else { 'https://github.com/paulshaheen/OneGrid.git' }
$ref  = if ($env:ONEGRID_REF)  { $env:ONEGRID_REF }  else { 'main' }
$work = Join-Path ([IO.Path]::GetTempPath()) 'onegrid'
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
$env:GIT_LFS_SKIP_SMUDGE = '1'   # data is cloud-seeded from the release bundle, not LFS
$cloned = $false
if (Have 'git') {
  # init + fetch rather than `clone --branch`, so $ref can be a branch, a tag, or a full
  # commit SHA (a pinned deployment).
  Log "fetching $repo ($ref) via git..."
  try {
    & git init --quiet $work 2>&1 | Out-Null
    & git -C $work remote add origin $repo 2>&1 | Out-Null
    & git -C $work fetch --quiet --depth 1 origin $ref 2>&1 | Out-Null
    & git -C $work checkout --quiet FETCH_HEAD 2>&1 | Out-Null
  } catch { Log "git fetch failed: $($_.Exception.Message)" 'Yellow' }
  $cloned = (Test-Path $work) -and (@(Get-ChildItem $work -Force -Exclude '.git' -ErrorAction SilentlyContinue).Count -gt 0)
}
if (-not $cloned) {
  # git-less fallback: download the source zip from GitHub codeload (no git, no LFS). The
  # zip/<ref> form accepts a branch, a tag, or a commit SHA.
  # Invoke-WebRequest + Expand-Archive are native to pwsh, so this needs no extra tooling.
  $slug = ($repo -replace '^https?://github\.com/', '' -replace '\.git$', '')
  $zipUrl = "https://codeload.github.com/$slug/zip/$ref"
  Log "git unavailable/failed - downloading source zip: $zipUrl"
  if (Test-Path $work) { Remove-Item $work -Recurse -Force }
  $zip = Join-Path ([IO.Path]::GetTempPath()) 'onegrid-src.zip'
  Invoke-WebRequest -Uri $zipUrl -OutFile $zip -UseBasicParsing
  $extract = Join-Path ([IO.Path]::GetTempPath()) 'onegrid-extract'
  if (Test-Path $extract) { Remove-Item $extract -Recurse -Force }
  Expand-Archive -Path $zip -DestinationPath $extract -Force
  $inner = Get-ChildItem $extract -Directory | Select-Object -First 1  # GitHub nests under <repo>-<ref>/
  if (-not $inner) { throw "source zip $zipUrl did not expand to a directory" }
  Move-Item $inner.FullName $work
}

# Locate the orchestrator. The OneGrid monorepo keeps it at
# planetary-computer-pro-poc/infra/deploy.ps1; a flat/standalone repo keeps it at root.
$deployScript = @(
  (Join-Path $work 'planetary-computer-pro-poc/infra/deploy.ps1'),
  (Join-Path $work 'deploy.ps1')
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $deployScript) { throw "clone did not produce deploy.ps1 (looked for planetary-computer-pro-poc/infra/deploy.ps1 and ./deploy.ps1) under $work" }
$deployDir = Split-Path -Parent $deployScript
Log "orchestrator: $deployScript"

# --- 4. Compose config.json from ARM params + PCP outputs -------------------------
$rg = $env:TARGET_RESOURCE_GROUP
$reuseFoundry = [bool]$env:PCP_OPENAI_ENDPOINT   # if the template already deployed a Foundry account, reuse it
[object[]]$foundryModels = if ($reuseFoundry -and $env:PCP_OPENAI_DEPLOYMENT) {
  @([ordered]@{ deployment = $env:PCP_OPENAI_DEPLOYMENT; model = $env:PCP_OPENAI_DEPLOYMENT; format = 'OpenAI' })
} else {
  @([ordered]@{ deployment = 'gpt-4o'; model = 'gpt-4o'; version = '2024-11-20'; format = 'OpenAI'; capacity = 100 })
}
$cfg = [ordered]@{
  subscriptionId = $env:SUBSCRIPTION_ID
  location       = $env:LOCATION
  deployUnifiedModel = ($env:DEPLOY_UNIFIED_MODEL -eq 'true')   # unify Weather + Digital Twin onto OneGridModel
  fabric = [ordered]@{
    capacityId      = $env:FABRIC_CAPACITY_ID
    workspaceName   = $(if ($env:FABRIC_WORKSPACE) { $env:FABRIC_WORKSPACE } else { 'OneGrid' })
    lakehouseName   = 'lh_poc'
    eventhouseName  = 'pi-realtime-eventhouse'
    kqlDatabaseName = 'pi-realtime-db'
    factWindowDays  = 30
    siteCount       = 8
    workspaceAdmins = @($env:FABRIC_WORKSPACE_ADMIN_OBJECT_ID | Where-Object { $_ })
  }
  data       = [ordered]@{ bundleUrl = $(if ($env:ONEGRID_DATA_BUNDLE_URL) { $env:ONEGRID_DATA_BUNDLE_URL } else { 'https://github.com/paulshaheen/OneGrid/releases/latest/download/onegrid-data.zip' }) }
  telemetry  = [ordered]@{ enabled = $false }
  reuseExistingFoundry = $reuseFoundry
  pcp = [ordered]@{
    storageAccountName    = $env:PCP_STORAGE_ACCOUNT_NAME
    storageAccountId      = $env:PCP_STORAGE_ACCOUNT_ID
    blobEndpoint          = $env:PCP_BLOB_ENDPOINT
    dfsEndpoint           = $env:PCP_DFS_ENDPOINT
    modelOutputsContainer = $(if ($env:PCP_MODEL_CONTAINER) { $env:PCP_MODEL_CONTAINER } else { 'model-outputs' })
    sampleContainer       = $env:PCP_SAMPLE_CONTAINER
    auroraEndpoint        = $env:PCP_AURORA_ENDPOINT
    auroraDeployed        = $env:PCP_AURORA_DEPLOYED
    auroraJobName         = $env:PCP_AURORA_JOB_NAME
    shortcutName          = 'pcp_model_outputs'
    connectionId          = $env:FABRIC_CONNECTION_ID
    createConnection      = ($env:PCP_CREATE_CONNECTION -eq 'true')
    openAiEndpoint        = $env:PCP_OPENAI_ENDPOINT
    openAiAccountId       = $env:PCP_OPENAI_ACCOUNT_ID
    geoCatalogUri         = $env:PCP_GEOCATALOG_URI
    geoCatalogId          = $env:PCP_GEOCATALOG_ID
  }
  foundry = [ordered]@{
    resourceGroup = $rg
    # When reusing the template's Microsoft Foundry account, wire the app to that account and its
    # actual model deployment (otherwise the app asks for a gpt-4o deployment that doesn't exist).
    accountName   = $(if ($reuseFoundry -and $env:PCP_OPENAI_ACCOUNT_ID) { ($env:PCP_OPENAI_ACCOUNT_ID -split '/')[-1] } else { "$($env:NAME_PREFIX)-foundry" })
    defaultModel  = $(if ($reuseFoundry -and $env:PCP_OPENAI_DEPLOYMENT) { $env:PCP_OPENAI_DEPLOYMENT } else { 'gpt-4o' })
    models        = $foundryModels
  }
  chatAgent = [ordered]@{
    resourceGroup   = $rg
    appName         = if ($env:CHAT_AGENT_APP_NAME) { $env:CHAT_AGENT_APP_NAME } else { "$($env:NAME_PREFIX)-onegrid-app" }
    environmentName = "$($env:NAME_PREFIX)-onegrid-app-env"
    packageUrl      = if ($env:ONEGRID_APP_PACKAGE_URL) { $env:ONEGRID_APP_PACKAGE_URL } else { 'https://github.com/paulshaheen/OneGrid/releases/download/app-latest/onegrid-app.zip' }
    packageBlobUrl  = $env:ONEGRID_APP_PACKAGE_BLOB_URL
    packageStorageAccount = $env:ONEGRID_APP_STORAGE_ACCOUNT
    packageContainer = if ($env:ONEGRID_APP_PACKAGE_CONTAINER) { $env:ONEGRID_APP_PACKAGE_CONTAINER } else { 'onegrid-app-package' }
  }
  signin = [ordered]@{
    # Entra ID sign-in wiring for the Explorer. enabled=false skips it entirely; clientId lets
    # an org supply a pre-created (governed) SPA app registration instead of auto-creating one.
    enabled  = ($env:ENTRA_SIGNIN_ENABLED -ne 'false')
    clientId = $env:ENTRA_SIGNIN_CLIENT_ID
  }
  governance = [ordered]@{ enabled = $false }
  # Tags from the template (tags, tagsByResource and the caf defaults) for the resources the
  # provisioner creates itself; deploy.ps1 merges them, never replacing existing tags.
  tags = $(if ($env:ONEGRID_TAGS) { $env:ONEGRID_TAGS | ConvertFrom-Json -AsHashtable } else { @{} })
}
$cfgPath = Join-Path $deployDir 'config.json'
# Optional pre-created Import-model refresh SP (template refreshServicePrincipal* params).
if ($env:REFRESH_SP_CLIENT_ID -and $env:REFRESH_SP_SECRET) {
  $cfg.fixedIdentity = [ordered]@{
    tenantId     = $env:REFRESH_SP_TENANT_ID
    clientId     = $env:REFRESH_SP_CLIENT_ID
    clientSecret = $env:REFRESH_SP_SECRET
    objectId     = $env:REFRESH_SP_OBJECT_ID
  }
}
[IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false)))
Log "config.json written (reuseExistingFoundry=$reuseFoundry, workspace=$($cfg.fabric.workspaceName), refreshSP=$([bool]$cfg.fixedIdentity))"

# --- 5. Run the orchestrator for the selected phases ------------------------------
$phases = ($env:ONEGRID_PHASES -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
# When the unified model is requested and an explicit phase subset is given, make sure the
# 'unified' phase is included (with no -Only, deploy.ps1 runs all phases and it self-gates).
if (($env:DEPLOY_UNIFIED_MODEL -eq 'true') -and $phases.Count -gt 0 -and ($phases -notcontains 'unified')) { $phases += 'unified' }
Log "running deploy.ps1 -Only $($phases -join ',')"
Push-Location $deployDir
try {
  if ($phases.Count -gt 0) {
    # `pwsh -File` cannot pass a multi-element array (it keeps only the first token, so
    # -Only foundry,chatagent silently became just 'foundry'). Use -Command so PowerShell
    # PARSES the phase list as real syntax and binds it as a proper [string[]].
    $only = ($phases -join ',')
    & pwsh -NoProfile -Command "& '$deployScript' -ConfigPath '$cfgPath' -Only $only"
  } else {
    & pwsh -NoProfile -File $deployScript -ConfigPath $cfgPath
  }
  $deployExit = $LASTEXITCODE
} finally { Pop-Location }
Log "deploy.ps1 exit=$deployExit"

# --- 6. Surface the resulting ids as deployment outputs ---------------------------
$state = @{}
$statePath = Join-Path $deployDir 'last-deploy-state.json'
if (Test-Path $statePath) {
  try { $state = Get-Content $statePath -Raw | ConvertFrom-Json } catch {}
}
$DeploymentScriptOutputs = @{
  phases      = ($phases -join ',')
  deployExit  = $deployExit
  workspaceId = $state.WorkspaceId
  lakehouseId = $state.LakehouseId
  kqlDatabase = $state.KqlDbId
  kustoUri    = $state.KustoUri
  appUrl      = $state.AppUrl
  foundryEndpoint = $state.FoundryEndpoint
}

# deploy.ps1 records non-fatal phase issues but exits non-zero if any occurred.
# Surface that as a script failure so the deployment reflects it, but only after
# outputs are set so the partial state is still visible.
if ($deployExit -and $deployExit -ne 0) {
  throw "deploy.ps1 finished with issues (exit $deployExit). See container logs for the per-phase summary."
}
