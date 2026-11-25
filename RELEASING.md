# Releasing OneGrid

A OneGrid release is a tag whose files all point at that tag: the templates, the portal form,
the provisioner the deployment scripts fetch, the web app package, and the data bundle. A
deployment from a release is therefore repeatable, and an environment can name the release it
runs. Deployments from `main` keep tracking `main` and the rolling `app-latest` package, which
suits development but not production.

## What a release contains

| Item | Pinned to |
| --- | --- |
| `main.bicep` defaults | `oneGridRef` = `v<version>`; `oneGridAppPackageUrl` and `oneGridDataBundleUrl` = this release's assets; `releaseVersion` = `<version>` (an output of every deployment) |
| Compiled templates | `azuredeploy.json`, `azuredeploy.subscription.json`, and each brownfield template, rebuilt from the pinned sources |
| Parameter files | The full scenario's source parameters |
| Deploy to Azure buttons, armviz link, CLI `--template-uri` commands | Raw files at `v<version>` |
| Deploy wizard | The bootstrap script and the wizard zip at `v<version>` |
| Release assets | `onegrid-app.zip` (built from the release commit, version stamped), `onegrid-data.zip`, `OneGrid-Wizard.zip`, `OneGrid-Wizard.cmd`, and the compiled templates and portal form |

The release notes carry the pinned Deploy to Azure button and the CLI commands.

## Cut a release

1. Make sure `main` is green in **Validate infrastructure**, and that `app-latest` has current
   `onegrid-data.zip` and `OneGrid-Wizard.zip` assets. CI doesn't build those two; build them
   with `infra/tools/package-data.ps1` and `infra/tools/package-wizard.ps1` when the data or the
   wizard changes, and upload them to `app-latest`.
2. Run the **Release OneGrid** workflow (`.github/workflows/release-onegrid.yml`) with a new
   semantic version, for example `1.2.0`. The workflow:
   1. checks out `main` and confirms the tag `v1.2.0` doesn't exist;
   2. runs `tools/prepare_release.py 1.2.0`, which rewrites the pinned items above;
   3. regenerates the subscription entry point, the compiled templates, the parameter
      reference, and the template snapshots;
   4. runs the template and docs checks on the result;
   5. commits it as a release commit that isn't merged back into `main`, and tags it;
   6. builds the app package from that commit;
   7. pushes the tag, creates a draft release with every asset, and publishes it as the
      latest release.
3. Check the release page: the assets, and the Deploy to Azure button in the notes.

Run `prepare_release.py <version> --dry-run` locally to see which files a release changes.

## Repository settings the maintainer should apply

- **A tag ruleset for `v*`** that only the release workflow (or maintainers) can create, and
  that blocks updates and deletions, so a published version can't move.
- **Immutable releases**, if available for the repository, so assets can't be replaced after
  publishing.
- **Actions permissions** that let the workflow's `GITHUB_TOKEN` write contents for this
  workflow.

## Latest and app-latest

`releases/latest/download/...` URLs resolve to the latest published release. Until the first
versioned release exists, the `app-latest` workflow marks `app-latest` as latest, so those URLs
keep working; afterwards it doesn't, and they resolve to the newest version, which carries the
same asset names.

## Rehearse in a fork

Fork the repository, upload `onegrid-data.zip` and `OneGrid-Wizard.zip` to an `app-latest`
release in the fork, and run the workflow there with a pre-release version such as
`0.0.1-rc.1`. `prepare_release.py` pins to the repository the workflow runs in, so the
fork's Deploy to Azure button deploys the fork's tag.

## Roll back

Deploy the previous release's template with the stamp's parameter file. To roll back only the
web app, run [`brownfield/update-app`](docs/deploy/brownfield.md#update-the-web-app) with the
previous release's `onegrid-app.zip`.
