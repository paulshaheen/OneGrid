// Snapshot scenario: brownfield/update-app against a legacy-named stamp. The tests check that it
// runs as the same provisioner identity main.bicep creates.
// Snapshot scenarios aren't deployable examples.
using '../../brownfield/update-app/main.bicep'

param oneGridAppPackageUrl = 'https://example.com/onegrid-app.zip'
param location = 'westeurope'
param updateToken = 'snapshot'
