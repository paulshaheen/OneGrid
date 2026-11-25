"""Check the deployment-ordering rules that main.bicep relies on.

Snapshots (snapshots.py) prove that a refactor predicts the same resources, but they don't
record ordering. This check reads the compiled template (azuredeploy.json) and asserts the
ordering rules the solution depends on, for example that the app provisioner never waits for
the Fabric capacity or the Aurora chain, so a capacity or GPU failure can't block the web app.

Resources are identified by type and name rather than by Bicep symbolic name, because modules
compiled without languageVersion 2.0 features lose their symbolic names. Names are normalized
so `variables('x')` in main.bicep and `parameters('x')` in a module both read `{x}`; that's why
module parameters must carry the same name as the main.bicep variable they receive.

Ordering is transitive and module-aware: a resource that depends on a module waits for every
resource in it, and every resource in a module waits for the module's own dependencies.

    python check_dependencies.py [--template ../azuredeploy.json]
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
DEFAULT_TEMPLATE = HERE.parent / "azuredeploy.json"
DEPLOYMENTS = "Microsoft.Resources/deployments"

_REF = re.compile(r"(?:variables|parameters)\('([^']+)'\)")
_LITERAL = re.compile(r"^'((?:[^']|'')*)'$")


def _split_args(text: str) -> list[str]:
    """Split a comma-separated ARM argument list at depth 0, respecting quotes and brackets."""
    args, depth, quoted, start = [], 0, False, 0
    i = 0
    while i < len(text):
        ch = text[i]
        if quoted:
            if ch == "'":
                if i + 1 < len(text) and text[i + 1] == "'":
                    i += 1
                else:
                    quoted = False
        elif ch == "'":
            quoted = True
        elif ch in "([":
            depth += 1
        elif ch in ")]":
            depth -= 1
        elif ch == "," and depth == 0:
            args.append(text[start:i].strip())
            start = i + 1
        i += 1
    args.append(text[start:].strip())
    return [a for a in args if a]


def _term(expr: str) -> str:
    """Normalize one ARM expression term: a variable or parameter becomes {name}."""
    expr = expr.strip()
    literal = _LITERAL.match(expr)
    if literal:
        return literal.group(1).replace("''", "'")
    whole = re.fullmatch(r"(?:variables|parameters)\('([^']+)'\)", expr)
    if whole:
        return "{" + whole.group(1) + "}"
    fmt = re.fullmatch(r"format\((.*)\)", expr, re.S)
    if fmt:
        parts = _split_args(fmt.group(1))
        template = _term(parts[0])
        values = [_term(p) for p in parts[1:]]
        return re.sub(r"\{(\d+)\}", lambda m: values[int(m.group(1))], template)
    return _REF.sub(lambda m: "{" + m.group(1) + "}", re.sub(r"\s+", "", expr))


def normalize_name(name: object) -> str:
    """Turn a resource name (literal or ARM expression) into a comparable string."""
    if not isinstance(name, str):
        return str(name)
    if name.startswith("[") and name.endswith("]"):
        return _term(name[1:-1])
    return name


def _resource_id_key(expr: str) -> tuple[str, str] | None:
    """Parse a dependsOn ID expression into (type, normalized name).

    Handles "[resourceId('Type', a, b)]" and, for extension resources such as role
    assignments, "[extensionResourceId(scope, 'Type', name)]" (the scope is dropped)."""
    match = re.fullmatch(r"\[(resourceId|extensionResourceId)\((.*)\)\]", expr.strip(), re.S)
    if not match:
        return None
    parts = _split_args(match.group(2))
    if match.group(1) == "extensionResourceId":
        parts = parts[1:]
    if not parts:
        return None
    return _term(parts[0]), "/".join(_term(p) for p in parts[1:])


@dataclass
class Node:
    key: str
    type: str
    name: str
    module: str | None
    edges: set[str] = field(default_factory=set)


class Graph:
    def __init__(self) -> None:
        self.nodes: dict[str, Node] = {}

    def add(self, type_: str, name: str, module: str | None) -> Node:
        key = f"{type_}:{name}"
        if key in self.nodes:
            raise ValueError(f"two resources normalize to the same key: {key}")
        node = Node(key, type_, name, module)
        self.nodes[key] = node
        return node

    def closure(self, key: str) -> set[str]:
        seen: set[str] = set()
        stack = list(self.nodes[key].edges)
        while stack:
            current = stack.pop()
            if current in seen:
                continue
            seen.add(current)
            stack.extend(self.nodes[current].edges)
        return seen

    def find(self, type_: str, name: str | None = None) -> list[Node]:
        return [n for n in self.nodes.values() if n.type.lower() == type_.lower() and (name is None or n.name == name)]


def _resources(template: dict) -> list[tuple[str | None, dict]]:
    resources = template.get("resources", [])
    if isinstance(resources, dict):
        return list(resources.items())
    return [(None, r) for r in resources]


def build_graph(template: dict) -> Graph:
    graph = Graph()
    unresolved: list[str] = []
    _add_template(graph, template, module=None, inherited=set(), unresolved=unresolved)
    if unresolved:
        raise ValueError("dependsOn entries that match no resource:\n  " + "\n  ".join(unresolved))
    return graph


def _add_template(graph: Graph, template: dict, module: str | None, inherited: set[str], unresolved: list[str]) -> None:
    all_entries = _resources(template)
    # `existing` resources are looked up, not deployed, so depending on one orders nothing.
    existing = {sym for sym, res in all_entries if sym and res.get("existing")}
    entries = [(sym, res) for sym, res in all_entries if not res.get("existing")]
    by_symbol: dict[str, str] = {}
    by_id: dict[tuple[str, str], str] = {}
    created: list[tuple[dict, Node]] = []
    for symbol, resource in entries:
        node = graph.add(resource["type"], normalize_name(resource.get("name")), module)
        if symbol:
            by_symbol[symbol] = node.key
        by_id[(resource["type"].lower(), node.name)] = node.key
        created.append((resource, node))

    for resource, node in created:
        node.edges |= inherited
        for dep in resource.get("dependsOn", []):
            if dep in existing:
                continue
            target = by_symbol.get(dep)
            if target is None:
                parsed = _resource_id_key(dep)
                target = by_id.get((parsed[0].lower(), parsed[1])) if parsed else None
            if target is None:
                unresolved.append(f"{node.key} -> {dep}")
            else:
                node.edges.add(target)

    for resource, node in created:
        if resource["type"] != DEPLOYMENTS:
            continue
        nested = resource.get("properties", {}).get("template")
        if not isinstance(nested, dict):
            continue
        before = set(graph.nodes)
        _add_template(graph, nested, module=node.key, inherited=set(node.edges), unresolved=unresolved)
        node.edges |= set(graph.nodes) - before


# ----------------------------------------------------------------------------- rules

SCRIPTS = "Microsoft.Resources/deploymentScripts"
APP_SCRIPT = "{appProvisionScriptName}"
FABRIC_SCRIPT = "{fabricProvisionScriptName}"
IMAGE_BUILD = "{auroraImageBuildScriptName}"

# The Aurora chain and the other slow or quota-bound resources the provisioners must not wait for.
AURORA_AND_MODEL = (
    "Microsoft.MachineLearningServices/workspaces",
    "Microsoft.MachineLearningServices/workspaces/onlineEndpoints",
    "Microsoft.MachineLearningServices/workspaces/onlineEndpoints/deployments",
    "Microsoft.App/jobs",
    "Microsoft.App/managedEnvironments",
    "Microsoft.ContainerRegistry/registries",
    "Microsoft.CognitiveServices/accounts/deployments",
)


@dataclass
class Rule:
    description: str
    subject: tuple[str, str | None]
    must_reach: tuple[tuple[str, str | None], ...] = ()
    must_not_reach: tuple[tuple[str, str | None], ...] = ()


RULES = (
    Rule(
        "The app provisioner doesn't wait for the Fabric capacity, the Aurora chain, the job, or the model deployment",
        (SCRIPTS, APP_SCRIPT),
        must_reach=(("Microsoft.Web/sites", None), ("Microsoft.Storage/storageAccounts", "{scriptStorageName}")),
        must_not_reach=(("Microsoft.Fabric/capacities", None), (SCRIPTS, IMAGE_BUILD), *[(t, None) for t in AURORA_AND_MODEL]),
    ),
    Rule(
        "The Fabric provisioner runs after the app provisioner and the capacity, but not after the Aurora chain or the model deployment",
        (SCRIPTS, FABRIC_SCRIPT),
        must_reach=((SCRIPTS, APP_SCRIPT), ("Microsoft.Fabric/capacities", None), ("Microsoft.Storage/storageAccounts", "{scriptStorageName}")),
        must_not_reach=((SCRIPTS, IMAGE_BUILD), *[(t, None) for t in AURORA_AND_MODEL]),
    ),
    Rule(
        "The image build waits for script storage",
        (SCRIPTS, IMAGE_BUILD),
        must_reach=(("Microsoft.Storage/storageAccounts", "{scriptStorageName}"),),
    ),
    Rule(
        "The forecast job waits for the endpoint and its image, but not for the GPU model deployment",
        ("Microsoft.App/jobs", None),
        must_reach=(("Microsoft.MachineLearningServices/workspaces/onlineEndpoints", None), (SCRIPTS, IMAGE_BUILD)),
        must_not_reach=(("Microsoft.MachineLearningServices/workspaces/onlineEndpoints/deployments", None),),
    ),
    Rule(
        "The GeoCatalog waits for the ingest identity it's assigned",
        ("Microsoft.Orbital/geoCatalogs", None),
        must_reach=(("Microsoft.ManagedIdentity/userAssignedIdentities", "{ingestIdentityName}"),),
    ),
    Rule(
        "The web app doesn't wait for the GeoCatalog, the Fabric capacity, the Aurora chain, or the model deployment",
        ("Microsoft.Web/sites", None),
        must_not_reach=(("Microsoft.Orbital/geoCatalogs", None), ("Microsoft.Fabric/capacities", None), *[(t, None) for t in AURORA_AND_MODEL]),
    ),
)


def _label(target: tuple[str, str | None]) -> str:
    return target[0] + (f" '{target[1]}'" if target[1] else "")


def check(template: dict) -> list[str]:
    """Return a list of rule violations (empty when every rule holds)."""
    graph = build_graph(template)
    failures: list[str] = []
    for rule in RULES:
        subjects = graph.find(*rule.subject)
        if len(subjects) != 1:
            failures.append(f"{rule.description}: expected one {_label(rule.subject)}, found {len(subjects)}")
            continue
        reach = graph.closure(subjects[0].key)
        for target in rule.must_reach:
            matches = graph.find(*target)
            if not matches:
                failures.append(f"{rule.description}: no {_label(target)} in the template")
            elif not any(m.key in reach for m in matches):
                failures.append(f"{rule.description}: {_label(rule.subject)} doesn't wait for {_label(target)}")
        for target in rule.must_not_reach:
            hits = [m.key for m in graph.find(*target) if m.key in reach]
            if hits:
                failures.append(f"{rule.description}: {_label(rule.subject)} waits for {', '.join(sorted(hits))}")
    return failures + check_lookups(template)


def check_lookups(template: dict) -> list[str]:
    """Root `existing` lookups of resources a module deploys must wait for that module and
    carry its condition. With symbolic names (languageVersion 2.0), ARM reads a lookup as soon
    as its own dependencies allow: without the dependency, a first deployment reads the
    resource before the module creates it (ResourceNotFound); without the condition, the read
    fails whenever the module is skipped."""
    failures: list[str] = []
    deployed_by: dict[tuple[str, str], tuple[str, str]] = {}
    for symbol, resource in _resources(template):
        if resource.get("type") != DEPLOYMENTS or resource.get("existing"):
            continue
        nested = resource.get("properties", {}).get("template")
        if not isinstance(nested, dict):
            continue
        for _, inner in _resources(nested):
            if not inner.get("existing"):
                key = (inner["type"].lower(), normalize_name(inner.get("name")))
                deployed_by[key] = (symbol, resource.get("condition", ""))
    for symbol, resource in _resources(template):
        if not resource.get("existing"):
            continue
        key = (resource["type"].lower(), normalize_name(resource.get("name")))
        if key not in deployed_by:
            continue
        module, condition = deployed_by[key]
        label = f"lookup {symbol} ({resource['type']} {key[1]})"
        if module not in resource.get("dependsOn", []):
            failures.append(f"{label} doesn't wait for {module}, which deploys it")
        if resource.get("condition", "") != condition:
            failures.append(f"{label} has condition {resource.get('condition', '(none)')!r}, not {module}'s {condition!r}")
    return failures


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--template", type=Path, default=DEFAULT_TEMPLATE)
    args = parser.parse_args(argv)
    template = json.loads(args.template.read_text(encoding="utf-8"))
    failures = check(template)
    for failure in failures:
        print("FAIL  " + failure)
    if not failures:
        print(f"{len(RULES)} ordering rules hold in {args.template.name}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
