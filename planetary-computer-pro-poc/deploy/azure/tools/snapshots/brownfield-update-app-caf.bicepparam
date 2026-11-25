// Snapshot scenario: brownfield/update-app against the caf-tags stamp (same prefix, environment
// and region). The tests check that it runs as the provisioner identity main.bicep creates.
// Snapshot scenarios aren't deployable examples.
using '../../brownfield/update-app/main.bicep'

param oneGridAppPackageUrl = 'https://example.com/onegrid-app.zip'
param namingConvention = 'caf'
param workloadPrefix = 'abcde'
param environmentType = 'prod'
param location = 'northcentralus'
param updateToken = 'snapshot'
