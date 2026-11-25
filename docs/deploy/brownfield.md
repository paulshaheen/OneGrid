---
title: Change an existing OneGrid deployment
description: Change the settings of a deployed OneGrid stamp and redeploy, update only the web app package with the update-app brownfield template, and re-seed data safely.
ms.date: 11/25/2026
ms.topic: how-to
---

# Change an existing OneGrid deployment

Part of the [OneGrid landing zone design guide](../architecture/design-guide.md).

[Deploy OneGrid](README.md) | [Deploy from the command line](deploy-cli.md) |
[Parameter reference](reference/parameters.md)

After the first deployment, you change a OneGrid stamp in one of two ways:

| Change | How | Time | What runs |
| --- | --- | --- | --- |
| Add or remove a component, or change a SKU, a name input, tags, or the modules | [Change the settings and redeploy](#change-the-settings-and-redeploy) | 30 to 90 minutes | The whole template, and both provisioner scripts |
| Publish a new web app package | [Update the web app](#update-the-web-app) | 10 to 20 minutes | Only the app-plane phases, `foundry` and `chatagent` |

Both are safe to repeat. Neither deletes anything: deployments are incremental, so a
component you turn off keeps its resources until you remove them.

## Change the settings and redeploy

The template is the source of truth for a stamp. To change a stamp, redeploy it with the
parameter values it was deployed with, plus your change.

1. Rebuild the parameter file from the deployment with
   [`Export-OneGridParameters.ps1`](../../planetary-computer-pro-poc/deploy/azure/scripts/Export-OneGridParameters.ps1).
   It reads the values the deployment used, so you don't have to know them. It leaves out
   `deploymentToken` and secure parameters, and it turns the data seed off.

   ```powershell
   ./planetary-computer-pro-poc/deploy/azure/scripts/Export-OneGridParameters.ps1 -ResourceGroupName onegrid-rg -OutputPath ./onegrid.parameters.json
   ```

   For a [subscription-scope deployment](deploy-cli.md#deploy-at-subscription-scope), add
   `-DeploymentName` with the subscription deployment's `stampDeploymentName` output.

2. Edit the file. Typical changes:

   | Goal | Change |
   | --- | --- |
   | Add Aurora weather inference | `deployAuroraModel` = `true`, and `deployAuroraSchedule` = `true` for the forecast job. See the [known issue](known-issues.md#the-azure-machine-learning-workspace-can-fail-on-the-key-vault) first |
   | Scale the web app | `chatAgentAppServiceSku` |
   | Resize a capacity the template created | `fabricCapacitySku` |
   | Change the app modules | `oneGridModules` |
   | Tag the resources | `tags` or `tagsByResource` |
   | Pin the code | `oneGridRef`, `oneGridAppPackageUrl` and `oneGridDataBundleUrl` |

   Don't change `namingConvention`, `workloadPrefix`, `environmentType`, or `location` on a
   deployed stamp: new names deploy a second set of resources beside the first.

3. Add back any secure parameter the script lists, as an Azure Key Vault reference.
4. Preview, then deploy with the same deployment name:

   ```powershell
   az deployment group what-if --resource-group onegrid-rg --template-file ./planetary-computer-pro-poc/deploy/azure/azuredeploy.json --parameters "@./onegrid.parameters.json"
   az deployment group create --resource-group onegrid-rg --name onegrid --template-file ./planetary-computer-pro-poc/deploy/azure/azuredeploy.json --parameters "@./onegrid.parameters.json"
   ```

5. Run [`Test-OneGridDeployment.ps1`](deploy-cli.md#validate-the-deployment).

[Redeploy](deploy-cli.md#redeploy) in the command-line guide explains what a redeployment
resets and reapplies.

### Re-seed the historical data

Set `deployOneGridData` to `true` in the file. The data phase loads the lakehouse tables with
overwrite, and it tags each eventhouse ingestion and skips files that were already ingested,
so repeating the seed doesn't duplicate rows. Re-seeding still takes time.

## Update the web app

[`brownfield/update-app`](../../planetary-computer-pro-poc/deploy/azure/brownfield/update-app/main.bicep)
publishes a web app package to an existing stamp and refreshes the app's settings, without
redeploying the rest. It runs the provisioner's app-plane phases, `foundry` and `chatagent`,
as the stamp's provisioner identity:

- It reads the settings the stamp's deployment computed from that deployment's
  `appProvisionSettings` output, so the stamp must have been deployed from a template that
  has the output.
- It doesn't touch the Fabric workspace, and the `chatagent` phase keeps the Fabric-derived
  settings already on the app.
- Its phases are fixed; no free-text input reaches the provisioner.

Deploy it into the stamp's resource group:

```powershell
az deployment group create --resource-group onegrid-rg --name onegrid-update-app --template-file ./planetary-computer-pro-poc/deploy/azure/brownfield/update-app/azuredeploy.json --parameters oneGridAppPackageUrl=https://github.com/<owner>/OneGrid/releases/download/<version>/onegrid-app.zip
```

| Parameter | Default | Set it when |
| --- | --- | --- |
| `oneGridAppPackageUrl` | Required | Always: the package to publish |
| `stampDeploymentName` | `onegrid` | The stamp's deployment has another name, or came from the subscription entry point |
| `oneGridRef` | The stamp's ref | You want the provisioner from another branch, tag, or commit |
| `namingConvention`, `workloadPrefix`, `environmentType`, `location` | `legacy`, `og`, `dev`, the resource group's region | The stamp uses `caf` naming. They locate the provisioner identity, so they must match the stamp |

The next full redeployment of the stamp sets the package back to the stamp's
`oneGridAppPackageUrl`. To keep the new package, set it in the stamp's parameter file too.

## Next steps

- [Deploy from the command line](deploy-cli.md)
- [Known issues](known-issues.md)
- [Day 2 operations](../operations.md)
