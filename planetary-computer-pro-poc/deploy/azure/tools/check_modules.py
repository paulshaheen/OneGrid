"""Check the conventions that let tools read main.bicep and its modules together.

The naming diagram (docs/diagrams/sheets/naming.py), the prerequisite check
(scripts/Test-OneGridPrerequisites.ps1) and the ordering rules (check_dependencies.py) read
main.bicep and the local modules it calls without a full Bicep compiler. They rely on:

1. Same names: every argument main.bicep passes to a local module is written `name: name`, so
   a module parameter has the same name as the main.bicep variable or parameter it receives.
   A module's resource names then resolve against main.bicep's variables, and a compiled name
   like `parameters('chatAgentAppName')` matches `variables('chatAgentAppName')` in main.
2. Declared parameters: every argument is a parameter of the module, and every module
   parameter without a default receives an argument.
3. Unique symbols: a resource deployed by one file isn't deployed under the same symbolic name
   by another (`existing` lookups may reuse the name).
4. Explicit locations: no module parameter defaults to resourceGroup().location, so a missed
   pass-through can't move an existing resource.

    python check_modules.py [--entry ../main.bicep]
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
DEFAULT_ENTRY = HERE.parent / "main.bicep"

_MODULE = re.compile(r"^module (\w+) '([^']+)' = (?:if \((.*)\) )?\{", re.M)
_PARAM = re.compile(r"^param (\w+) [\w\[\]?]+(?: = (.+))?$", re.M)
_RESOURCE = re.compile(r"^resource (\w+) '[^']+'( existing)? = ", re.M)


def _block(text: str, start: int) -> str:
    """The body of the `{ ... }` block that opens at or after `start`."""
    open_at = text.index("{", start)
    depth = 0
    for i in range(open_at, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return text[open_at + 1 : i]
    raise ValueError("unterminated block")


def _arguments(body: str) -> list[tuple[str, str]]:
    """The `name: value` entries of a module's top-level `params: { ... }` object."""
    match = re.search(r"^  params: \{", body, re.M)
    if not match:
        return []
    params = _block(body, match.start())
    return [(m.group(1), m.group(2).strip()) for m in re.finditer(r"^    (\w+): (.+)$", params, re.M)]


def check(entry: Path) -> list[str]:
    text = entry.read_text(encoding="utf-8")
    problems: list[str] = []
    deployed: dict[str, str] = {}
    for m in _RESOURCE.finditer(text):
        if not m.group(2):
            deployed[m.group(1)] = entry.name
    for module in _MODULE.finditer(text):
        symbol, path = module.group(1), module.group(2)
        if path.startswith(("br:", "br/", "ts:", "ts/")):
            continue
        module_path = (entry.parent / path).resolve()
        label = f"module {symbol} ({path})"
        if not module_path.exists():
            problems.append(f"{label}: file not found")
            continue
        module_text = module_path.read_text(encoding="utf-8")
        declared = {m.group(1): m.group(2) for m in _PARAM.finditer(module_text)}
        args = _arguments(_block(text, module.start()))
        passed = {name for name, _ in args}
        for name, value in args:
            if value != name:
                problems.append(f"{label}: pass `{name}: {name}`, not `{name}: {value}`")
            if name not in declared:
                problems.append(f"{label}: `{name}` isn't a parameter of the module")
        for name, default in declared.items():
            if default is None and name not in passed:
                problems.append(f"{label}: required parameter `{name}` isn't passed")
            if default is not None and "resourceGroup().location" in default:
                problems.append(f"{label}: parameter `{name}` defaults to resourceGroup().location")
        for m in _RESOURCE.finditer(module_text):
            if m.group(2):
                continue
            other = deployed.get(m.group(1))
            if other:
                problems.append(f"{label}: resource symbol `{m.group(1)}` is also deployed by {other}")
            deployed[m.group(1)] = path
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--entry", type=Path, action="append", help="entry-point .bicep file (repeatable)")
    args = parser.parse_args(argv)
    failed = False
    for entry in args.entry or [DEFAULT_ENTRY]:
        problems = check(entry)
        for problem in problems:
            print(f"FAIL  {entry.name}: {problem}")
        if not problems:
            print(f"ok    {entry.name}: module conventions hold")
        failed = failed or bool(problems)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
