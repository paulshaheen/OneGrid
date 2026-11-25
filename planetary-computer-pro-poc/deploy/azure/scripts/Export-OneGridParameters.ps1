<#
.SYNOPSIS
  Rebuilds a parameter file from an existing OneGrid deployment, so you can change settings and
  redeploy.

.DESCRIPTION
  Reads the parameter values a OneGrid resource-group deployment used (az deployment group show)
  and writes them as a deployment parameter file for azuredeploy.json. Edit the file (for example
  turn on deployAuroraModel, change chatAgentAppServiceSku or fabricCapacitySku), preview it with
  what-if, and redeploy.

  The file leaves out:
    - deploymentToken, which is internal (every deployment gets a new one);
    - secure parameters such as refreshServicePrincipalSecret, whose values deployment history
      doesn't keep. Add them back from Azure Key Vault; the script lists them.
  It sets deployOneGridData to false unless you pass -KeepDataSeed: the data is already loaded,
  and re-running the seed takes time (it no longer duplicates rows).

  For a subscription-scope deployment, pass the resource group and the stampDeploymentName output
  of the subscription deployment.

  Read-only: it changes nothing in Azure.

.PARAMETER ResourceGroupName
  Resource group of the OneGrid stamp.

.PARAMETER DeploymentName
  Name of the resource-group deployment. Defaults to onegrid.

.PARAMETER OutputPath
  Where to write the parameter file. Defaults to ./onegrid-<resource group>.parameters.json.

.PARAMETER SubscriptionId
  Subscription of the resource group. Defaults to the Azure CLI's current subscription.

.PARAMETER KeepDataSeed
  Keep deployOneGridData as the deployment had it.

.EXAMPLE
  ./Export-OneGridParameters.ps1 -ResourceGroupName onegrid-rg
  az deployment group what-if -g onegrid-rg --template-file ../azuredeploy.json --parameters "@onegrid-onegrid-rg.parameters.json"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ResourceGroupName,
    [string] $DeploymentName = 'onegrid',
    [string] $OutputPath,
    [string] $SubscriptionId,
    [switch] $KeepDataSeed
)

$ErrorActionPreference = 'Stop'
if (-not $OutputPath) { $OutputPath = Join-Path (Get-Location) "onegrid-$ResourceGroupName.parameters.json" }

$arguments = @('deployment', 'group', 'show', '--resource-group', $ResourceGroupName, '--name', $DeploymentName, '--query', 'properties.parameters', '--output', 'json', '--only-show-errors')
if ($SubscriptionId) { $arguments += @('--subscription', $SubscriptionId) }
$raw = & az @arguments 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Error "Cannot read deployment '$DeploymentName' in $($ResourceGroupName): $raw"
    exit 1
}
$deployed = ($raw | Out-String) | ConvertFrom-Json -AsHashtable
if (-not $deployed -or -not $deployed.Count) {
    Write-Error "Deployment '$DeploymentName' in $ResourceGroupName has no parameters."
    exit 1
}

$values = [ordered]@{}
$secure = [System.Collections.Generic.List[string]]::new()
foreach ($name in $deployed.Keys) {
    $entry = $deployed[$name]
    if ($name -eq 'deploymentToken') { continue }
    if ([string]$entry.type -in 'SecureString', 'SecureObject' -or -not $entry.ContainsKey('value')) {
        $secure.Add($name)
        continue
    }
    $values[$name] = [ordered]@{ value = $entry.value }
}
if (-not $KeepDataSeed -and $values.Contains('deployOneGridData')) {
    $values['deployOneGridData'] = [ordered]@{ value = $false }
}

$document = [ordered]@{
    '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion = '1.0.0.0'
    parameters     = $values
}
$document | ConvertTo-Json -Depth 32 | Set-Content -LiteralPath $OutputPath -Encoding utf8

Write-Host "Wrote $OutputPath ($($values.Count) parameters from deployment '$DeploymentName')." -ForegroundColor Green
if ($secure.Count) {
    Write-Host "Left out secure parameters: $($secure -join ', '). Add them as Key Vault references if the deployment needs them." -ForegroundColor Yellow
}
if (-not $KeepDataSeed) { Write-Host 'Set deployOneGridData to false (pass -KeepDataSeed to keep it).' -ForegroundColor DarkGray }
Write-Host 'Edit the file, then preview the change before you redeploy:' -ForegroundColor Cyan
Write-Host "  az deployment group what-if --resource-group $ResourceGroupName --template-file <path>/azuredeploy.json --parameters `"@$OutputPath`""
