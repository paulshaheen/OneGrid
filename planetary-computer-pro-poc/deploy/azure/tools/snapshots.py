"""Generate and check the template snapshots in tools/snapshots/.

A snapshot is Bicep's offline prediction of every resource a deployment would create, with
names, role-assignment IDs and properties evaluated wherever they're known before deployment
(`bicep snapshot`). The committed snapshots are the reference for refactoring main.bicep: a
change that only reorganizes the template (for example moving resources into modules) must
predict the same resources with the same names and properties.

    python snapshots.py                 # check every scenario against its committed snapshot
    python snapshots.py --update        # accept the current template as the new reference
    python snapshots.py --only weather  # one scenario

The check regenerates each snapshot, compares it with the committed one, and restores the
committed file, so it never changes the working tree unless --update is passed.

Values Bicep can't evaluate offline (a principal ID, an endpoint, listKeys) stay as ARM
expressions such as "[reference(...)]". Moving a resource into a module can change how such an
expression is written without changing what it resolves to. The comparison therefore accepts
a difference only when both sides are unevaluated expressions that still refer to the same
resources and properties, and lists those differences as notes for review.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SNAPSHOT_DIR = HERE / "snapshots"

# A fixed, fictional deployment context so the evaluated names are stable everywhere.
CONTEXT = {
    "--subscription-id": "00000000-0000-0000-0000-000000000001",
    "--tenant-id": "00000000-0000-0000-0000-000000000002",
    "--resource-group": "rg-onegrid-snapshot",
    "--location": "westeurope",
    "--deployment-name": "onegrid-snapshot",
}

_API_VERSION = re.compile(r",\s*'\d{4}-\d{2}-\d{2}(?:-preview)?'")
_FULL = re.compile(r",\s*'full'", re.IGNORECASE)
_SPACE = re.compile(r"\s+")


def find_bicep(explicit: str | None) -> str:
    """Return a Bicep CLI path: --bicep, BICEP_PATH, `bicep` on PATH, or the az-installed copy."""
    for candidate in (explicit, os.environ.get("BICEP_PATH"), shutil.which("bicep")):
        if candidate:
            return candidate
    home = Path.home() / ".azure" / "bin"
    for name in ("bicep.exe", "bicep"):
        if (home / name).exists():
            return str(home / name)
    raise SystemExit("Bicep CLI not found: pass --bicep or set BICEP_PATH.")


def generate(bicep: str, param_file: Path) -> dict:
    """Run `bicep snapshot --mode overwrite` and return the snapshot it wrote."""
    args = [bicep, "snapshot", str(param_file), "--mode", "overwrite"]
    for flag, value in CONTEXT.items():
        args += [flag, value]
    result = subprocess.run(args, capture_output=True, text=True)
    errors = [line for line in (result.stdout + result.stderr).splitlines() if ": Error " in line]
    if result.returncode != 0 or errors:
        raise RuntimeError(f"bicep snapshot failed for {param_file.name}:\n" + "\n".join(errors or [result.stderr]))
    return json.loads(snapshot_path(param_file).read_text(encoding="utf-8"))


def snapshot_path(param_file: Path) -> Path:
    return param_file.with_name(param_file.stem + ".snapshot.json")


def is_expression(value: object) -> bool:
    return isinstance(value, str) and value.startswith("[") and value.endswith("]") and not value.startswith("[[")


def normalize_expression(value: str) -> str:
    """Drop details that change with how an expression is written, not with what it resolves to."""
    value = _API_VERSION.sub("", value)
    value = _FULL.sub("", value)
    return _SPACE.sub("", value)


def resource_key(resource: dict, seen: dict[str, int]) -> str:
    base = resource.get("id") or f"{resource.get('type')}|{resource.get('name')}"
    count = seen.get(base, 0)
    seen[base] = count + 1
    return base if count == 0 else f"{base}#{count}"


def index_resources(snapshot: dict) -> dict[str, dict]:
    seen: dict[str, int] = {}
    return {resource_key(r, seen): r for r in snapshot.get("predictedResources", [])}


def compare_values(old: object, new: object, path: str, problems: list[str], notes: list[str]) -> None:
    if isinstance(old, dict) and isinstance(new, dict):
        for key in sorted(set(old) | set(new)):
            child = f"{path}.{key}" if path else key
            if key == "tags" and old.get(key, {}) == {} and new.get(key, {}) == {}:
                # An empty tag set and no tags property mean the same thing to ARM.
                continue
            if key not in new:
                problems.append(f"{child}: removed (was {short(old[key])})")
            elif key not in old:
                problems.append(f"{child}: added ({short(new[key])})")
            else:
                compare_values(old[key], new[key], child, problems, notes)
        return
    if isinstance(old, list) and isinstance(new, list):
        if _named_items(old) and _named_items(new):
            # Lists such as environmentVariables: match items by name, not position.
            old_by, new_by = {i["name"]: i for i in old}, {i["name"]: i for i in new}
            for name in [n for n in old_by if n not in new_by]:
                problems.append(f"{path}: item '{name}' removed")
            for name in [n for n in new_by if n not in old_by]:
                problems.append(f"{path}: item '{name}' added ({short(new_by[name])})")
            for name in [n for n in old_by if n in new_by]:
                compare_values(old_by[name], new_by[name], f"{path}[{name}]", problems, notes)
            if [n for n in old_by if n in new_by] != [n for n in new_by if n in old_by]:
                problems.append(f"{path}: items reordered")
            return
        if len(old) != len(new):
            problems.append(f"{path}: {len(old)} items became {len(new)}")
            return
        for i, (a, b) in enumerate(zip(old, new)):
            compare_values(a, b, f"{path}[{i}]", problems, notes)
        return
    if old == new:
        return
    if is_expression(old) and is_expression(new):
        if normalize_expression(old) != normalize_expression(new):
            notes.append(f"{path}: unevaluated expression changed\n      was {short(old, 200)}\n      now {short(new, 200)}")
        return
    if isinstance(old, str) and isinstance(new, str) and ("\n" in old or "\n" in new):
        problems.append(f"{path}: text changed\n" + _text_diff(old, new))
        return
    problems.append(f"{path}: {short(old)} -> {short(new)}")


def _named_items(items: list) -> bool:
    names = [i.get("name") for i in items if isinstance(i, dict)]
    return len(names) == len(items) and all(isinstance(n, str) for n in names) and len(set(names)) == len(names)


def _text_diff(old: str, new: str, limit: int = 30) -> str:
    """The changed lines of a multi-line value (a deployment script), as a short unified diff."""
    import difflib

    lines = [line.rstrip("\r") for line in difflib.unified_diff(
        old.splitlines(), new.splitlines(), lineterm="", n=0)][2:]
    lines = [line for line in lines if not line.startswith("@@")]
    shown = lines[:limit] + ([f"... {len(lines) - limit} more changed lines"] if len(lines) > limit else [])
    return "\n".join("      " + short(line, 160) for line in shown)


def short(value: object, limit: int = 90) -> str:
    text = json.dumps(value) if not isinstance(value, str) else value
    return text if len(text) <= limit else text[: limit - 3] + "..."


def compare_snapshots(old: dict, new: dict) -> tuple[list[str], list[str]]:
    """Return (problems, notes) between two snapshots."""
    problems: list[str] = []
    notes: list[str] = []
    old_index, new_index = index_resources(old), index_resources(new)
    for key in sorted(set(old_index) - set(new_index)):
        problems.append(f"resource no longer predicted: {key}")
    for key in sorted(set(new_index) - set(old_index)):
        problems.append(f"new resource predicted: {key}")
    for key in sorted(set(old_index) & set(new_index)):
        res_problems: list[str] = []
        res_notes: list[str] = []
        compare_values(old_index[key], new_index[key], "", res_problems, res_notes)
        problems += [f"{key}\n    {p}" for p in res_problems]
        notes += [f"{key}\n    {n}" for n in res_notes]
    return problems, notes


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--update", action="store_true", help="accept the generated snapshots as the new reference")
    parser.add_argument("--only", action="append", help="scenario name (file stem); repeatable")
    parser.add_argument("--bicep", help="path to the Bicep CLI")
    parser.add_argument("--quiet-notes", action="store_true", help="count notes instead of listing them")
    args = parser.parse_args(argv)

    bicep = find_bicep(args.bicep)
    scenarios = sorted(SNAPSHOT_DIR.glob("*.bicepparam"))
    if args.only:
        scenarios = [p for p in scenarios if p.stem in set(args.only)]
    if not scenarios:
        raise SystemExit("no snapshot scenarios found")

    failed = False
    for param_file in scenarios:
        target = snapshot_path(param_file)
        committed = target.read_text(encoding="utf-8") if target.exists() else None
        try:
            fresh = generate(bicep, param_file)
        except RuntimeError as err:
            if committed is not None:
                target.write_text(committed, encoding="utf-8")
            print(f"FAIL  {param_file.stem}: {err}")
            failed = True
            continue
        if args.update:
            count = len(fresh.get("predictedResources", []))
            print(f"wrote {target.relative_to(HERE)} ({count} resources)")
            continue
        target.write_text(committed, encoding="utf-8") if committed is not None else target.unlink()
        if committed is None:
            print(f"FAIL  {param_file.stem}: no committed snapshot; run with --update")
            failed = True
            continue
        problems, notes = compare_snapshots(json.loads(committed), fresh)
        status = "FAIL " if problems else "ok   "
        print(f"{status} {param_file.stem}: {len(problems)} difference(s), {len(notes)} note(s)")
        for item in problems:
            print("  " + item)
        if notes and not args.quiet_notes:
            for item in notes:
                print("  note: " + item)
        failed = failed or bool(problems)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
