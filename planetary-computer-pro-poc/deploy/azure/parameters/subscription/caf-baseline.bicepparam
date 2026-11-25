// OneGrid baseline at subscription scope, with Cloud Adoption Framework names and tags.
// Creates the resource group rg-<workloadPrefix>-<environmentType>-<region code> and deploys
// the portal form's default components into it: GeoCatalog, sample storage, the Microsoft
// Foundry model, the Fabric plane on a new F2 capacity, the web app, and the historical data
// seed.
// Change workloadPrefix to your workload's prefix and set your own tags before you deploy.
// Twin of caf-baseline.parameters.json; keep the two in sync.
using '../../main.subscription.bicep'

param location = 'westeurope'
param workloadPrefix = 'og'
param environmentType = 'dev'
param tags = {
  costCenter: '<your-cost-center>'
  owner: '<your-team>'
}

param deployGeoCatalog = true
param deploySampleStorage = true
param deployAiAgent = true
param deployAuroraModel = false
param deployAuroraSchedule = false
param deployFabricPlane = true
param deployOneGridApp = true
param deployOneGridData = true

// A new F-SKU capacity bills hourly until you pause or delete it.
param createFabricCapacity = true
param createFabricConnection = true
