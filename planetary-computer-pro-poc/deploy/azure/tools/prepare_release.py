"""Pin a release commit to its own tag: templates, parameter files, Deploy buttons and docs.

A Deploy to Azure button loads the template and the portal form from raw GitHub URLs, so a
release is only reproducible if the files at its tag already point at that tag: the provisioner
ref, the app package, the data bundle, the buttons and the CLI --template-uri commands. The
release workflow (.github/workflows/release-onegrid.yml) runs this script on a release commit
that isn't merged back to main, so main keeps tracking main.

    python prepare_release.py 1.2.0                       # pin to v1.2.0 in this repository
    python prepare_release.py 1.2.0 --repo owner/OneGrid  # a fork, for testing the process
    python prepare_release.py 1.2.0 --dry-run             # list the edits only
    python prepare_release.py 1.2.0 --notes notes.md      # also write the release notes

Afterwards, regenerate what's derived from main.bicep (the workflow does this):
    python tools/build_subscription_entry.py
    az bicep build for main.bicep, main.subscription.bicep and brownfield/*/main.bicep
    python docs/deploy/build_reference.py
    python tools/snapshots.py --update
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path
from urllib.parse import quote

HERE = Path(__file__).resolve().parent
AZURE = HERE.parent
ROOT = AZURE.parents[2]
MAIN = AZURE / "main.bicep"

SEMVER = re.compile(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$")
REPO = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")

# Files whose links and defaults point at main, app-latest or the latest release.
LINK_FILES = [
    "README.md",
    "DEPLOY-WITH-COPILOT.md",
    "OGE-OneGrid/README.md",
    "docs/deploy/deploy-cli.md",
    "docs/deploy/deploy-portal.md",
    "planetary-computer-pro-poc/README.md",
    "planetary-computer-pro-poc/infra/OneGrid-Wizard.cmd",
    "planetary-computer-pro-poc/infra/deploy-ui/bootstrap-online.ps1",
    "planetary-computer-pro-poc/infra/config.sample.json",
]
DEFAULT_FILES = [
    "planetary-computer-pro-poc/deploy/azure/main.bicep",
    "planetary-computer-pro-poc/deploy/azure/parameters/baseline-full.bicepparam",
    "planetary-computer-pro-poc/deploy/azure/parameters/baseline-full.parameters.json",
]


def source_repo() -> str:
    """owner/name of the repository main.bicep's oneGridRepoUrl default points at."""
    m = re.search(r"^param oneGridRepoUrl string = 'https://github\.com/([^']+?)(?:\.git)?'$",
                  MAIN.read_text(encoding="utf-8").replace("\r\n", "\n"), re.M)
    if not m:
        raise SystemExit("can't find the oneGridRepoUrl default in main.bicep")
    return m.group(1)


def replacements(version: str, src: str, dst: str) -> list[tuple[str, str]]:
    tag = f"v{version}"
    src_enc, dst_enc = quote(src, safe=""), quote(dst, safe="")
    return [
        # Template sources and the app package / data bundle defaults.
        (f"https://github.com/{src}.git", f"https://github.com/{dst}.git"),
        (f"github.com/{src}/releases/download/app-latest/", f"github.com/{dst}/releases/download/{tag}/"),
        (f"github.com/{src}/releases/latest/download/", f"github.com/{dst}/releases/download/{tag}/"),
        # Raw-file links (Deploy buttons, armviz, --template-uri, the wizard bootstrap), plain and encoded.
        (f"raw.githubusercontent.com/{src}/main/", f"raw.githubusercontent.com/{dst}/{tag}/"),
        (f"raw.githubusercontent.com%2F{src_enc}%2Fmain%2F", f"raw.githubusercontent.com%2F{dst_enc}%2F{tag}%2F"),
        # Prose that says the button tracks main.
        ("from the repository's `main` branch", f"from the `{tag}` release"),
    ]


def pin_defaults(text: str, version: str) -> str:
    """main.bicep and the full scenario: release version and the oneGridRef default."""
    text = re.sub(r"^var releaseVersion = '[^']*'$", f"var releaseVersion = '{version}'", text, flags=re.M)
    text = re.sub(r"^param oneGridRef string = '[^']*'$", f"param oneGridRef string = 'v{version}'", text, flags=re.M)
    text = re.sub(r"^param oneGridRef = '[^']*'$", f"param oneGridRef = 'v{version}'", text, flags=re.M)
    text = re.sub(r'("oneGridRef": \{\s*"value": )"[^"]*"', rf'\1"v{version}"', text)
    return text


def edit(path: Path, version: str, src: str, dst: str, defaults: bool) -> list[str]:
    raw = path.read_bytes().decode("utf-8")
    crlf = "\r\n" in raw
    text = raw.replace("\r\n", "\n")
    changes = []
    for old, new in replacements(version, src, dst):
        n = text.count(old)
        if n:
            text = text.replace(old, new)
            changes.append(f"{n} x {old[:60]}")
    if defaults:
        pinned = pin_defaults(text, version)
        if pinned != text:
            changes.append("release version and oneGridRef default")
            text = pinned
    if changes:
        path.write_bytes((text.replace("\n", "\r\n") if crlf else text).encode("utf-8"))
    return changes


def portal_url(dst: str, tag: str, template: str, form: str) -> str:
    base = f"https://raw.githubusercontent.com/{dst}/{tag}/planetary-computer-pro-poc/deploy/azure/"
    return ("https://portal.azure.com/#create/Microsoft.Template/uri/" + quote(base + template, safe="")
            + "/createUIDefinitionUri/" + quote(base + form, safe=""))


def release_notes(version: str, dst: str) -> str:
    tag = f"v{version}"
    raw = f"https://raw.githubusercontent.com/{dst}/{tag}/planetary-computer-pro-poc/deploy/azure"
    return f"""# OneGrid {tag}

Every file at this tag points at this release: the template, the portal form, the provisioner it
fetches (`oneGridRef` = `{tag}`), the web app package and the data bundle.

## Deploy from the Azure portal

[![Deploy to Azure](https://aka.ms/deploytoazurebutton)]({portal_url(dst, tag, "azuredeploy.json", "createUiDefinition.json")})

## Deploy from the command line

```bash
az deployment group create -g <rg> -n onegrid --template-uri {raw}/azuredeploy.json --parameters @<your-parameters>.json
az deployment sub create -l <region> -n onegrid --template-uri {raw}/azuredeploy.subscription.json --parameters @<your-subscription-parameters>.json
```

## Assets

| Asset | Use |
| --- | --- |
| `onegrid-app.zip` | The web app package the template mounts (`oneGridAppPackageUrl`) |
| `onegrid-data.zip` | The historical data bundle the data seed loads (`oneGridDataBundleUrl`) |
| `azuredeploy.json`, `azuredeploy.subscription.json`, `createUiDefinition.json` | The compiled templates and the portal form, for offline review |
| `OneGrid-Wizard.zip`, `OneGrid-Wizard.cmd` | The deploy wizard |

Upgrade an existing stamp by redeploying it with its parameter file and this release's template;
see [Change an existing deployment](https://github.com/{dst}/blob/{tag}/docs/deploy/brownfield.md).
"""


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("version", help="semantic version without the v, for example 1.2.0")
    parser.add_argument("--repo", help="owner/name the release lives in (default: the repository in main.bicep)")
    parser.add_argument("--dry-run", action="store_true", help="report the edits without writing them")
    parser.add_argument("--notes", type=Path, help="write the release notes to this file")
    args = parser.parse_args(argv)

    if not SEMVER.match(args.version):
        raise SystemExit(f"'{args.version}' isn't a semantic version (for example 1.2.0)")
    src = source_repo()
    dst = args.repo or src
    if not REPO.match(dst):
        raise SystemExit(f"'{dst}' isn't owner/name")

    total = 0
    for rel, defaults in [(f, False) for f in LINK_FILES] + [(f, True) for f in DEFAULT_FILES]:
        path = ROOT / rel
        if not path.exists():
            print(f"skip  {rel} (not found)")
            continue
        if args.dry_run:
            text = path.read_text(encoding="utf-8")
            hits = [old for old, _ in replacements(args.version, src, dst) if old in text]
            print(f"{'edit' if hits or defaults else 'none'}  {rel}")
            continue
        changes = edit(path, args.version, src, dst, defaults)
        total += len(changes)
        print(f"{'edit' if changes else 'none'}  {rel}" + (f": {'; '.join(changes)}" if changes else ""))
    if args.notes and not args.dry_run:
        args.notes.write_text(release_notes(args.version, dst), encoding="utf-8")
        print(f"wrote {args.notes}")
    print(f"pinned to v{args.version} in {dst} ({total} edit groups)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
