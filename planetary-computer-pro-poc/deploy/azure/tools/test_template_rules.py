"""Unit tests for the refactoring safety net: snapshot comparison and ordering rules.

Run: python -m unittest discover -s planetary-computer-pro-poc/deploy/azure/tools -p "test_*.py"

These tests don't call the Bicep CLI. CI regenerates the snapshots with `snapshots.py`.
"""
from __future__ import annotations

import copy
import json
from pathlib import Path
import sys
import unittest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import check_dependencies as deps  # noqa: E402
import snapshots  # noqa: E402

TEMPLATE = json.loads((HERE.parent / "azuredeploy.json").read_text(encoding="utf-8"))


def snap(*resources):
    return {"predictedResources": list(resources), "diagnostics": []}


class SnapshotComparisonTests(unittest.TestCase):
    BASE = {"id": "/x/a", "type": "T", "name": "a", "properties": {"sku": "B1", "principal": "[reference('/x/i', '2023-01-31').principalId]"}}

    def test_identical_snapshots_match(self):
        self.assertEqual(snapshots.compare_snapshots(snap(self.BASE), snap(copy.deepcopy(self.BASE))), ([], []))

    def test_evaluated_value_change_is_a_problem(self):
        changed = copy.deepcopy(self.BASE)
        changed["properties"]["sku"] = "P1v3"
        problems, _ = snapshots.compare_snapshots(snap(self.BASE), snap(changed))
        self.assertEqual(len(problems), 1)
        self.assertIn("B1 -> P1v3", problems[0])

    def test_expression_rewritten_with_same_meaning_is_accepted(self):
        changed = copy.deepcopy(self.BASE)
        changed["properties"]["principal"] = "[reference('/x/i', '2024-11-30', 'full').principalId]"
        self.assertEqual(snapshots.compare_snapshots(snap(self.BASE), snap(changed)), ([], []))

    def test_expression_with_new_target_is_a_note_not_a_problem(self):
        changed = copy.deepcopy(self.BASE)
        changed["properties"]["principal"] = "[reference('/x/other').principalId]"
        problems, notes = snapshots.compare_snapshots(snap(self.BASE), snap(changed))
        self.assertEqual(problems, [])
        self.assertEqual(len(notes), 1)

    def test_expression_replacing_a_value_is_a_problem(self):
        changed = copy.deepcopy(self.BASE)
        changed["properties"]["sku"] = "[parameters('sku')]"
        problems, _ = snapshots.compare_snapshots(snap(self.BASE), snap(changed))
        self.assertEqual(len(problems), 1)

    def test_added_and_removed_resources(self):
        other = {"id": "/x/b", "type": "T", "name": "b"}
        problems, _ = snapshots.compare_snapshots(snap(self.BASE), snap(other))
        self.assertEqual(sorted(p.split(":")[0] for p in problems), ["new resource predicted", "resource no longer predicted"])


class NameNormalizationTests(unittest.TestCase):
    def test_variables_and_parameters_normalize_alike(self):
        self.assertEqual(deps.normalize_name("[variables('siteName')]"), "{siteName}")
        self.assertEqual(deps.normalize_name("[parameters('siteName')]"), "{siteName}")

    def test_format_and_children(self):
        self.assertEqual(deps.normalize_name("[format('{0}/{1}', variables('st'), 'default')]"), "{st}/default")
        self.assertEqual(deps.normalize_name("[format('{0}-job', parameters('prefix'))]"), "{prefix}-job")

    def test_literal_names_are_unchanged(self):
        self.assertEqual(deps.normalize_name("aurora"), "aurora")


def module_template():
    """A languageVersion 1.0 module (resources as a list, resourceId dependsOn), like Bicep emits."""
    return {
        "resources": [
            {"type": "Microsoft.Web/serverfarms", "name": "[parameters('planName')]"},
            {
                "type": "Microsoft.Web/sites",
                "name": "[parameters('siteName')]",
                "dependsOn": ["[resourceId('Microsoft.Web/serverfarms', parameters('planName'))]"],
            },
        ]
    }


def root(**extra_resources):
    resources = {
        "capacity": {"type": "Microsoft.Fabric/capacities", "name": "[variables('capName')]"},
        "web": {
            "type": "Microsoft.Resources/deployments",
            "name": "web",
            "properties": {"template": module_template()},
        },
        "script": {"type": "Microsoft.Resources/deploymentScripts", "name": "app", "dependsOn": ["web"]},
    }
    resources.update(extra_resources)
    return {"languageVersion": "2.0", "resources": resources}


class GraphTests(unittest.TestCase):
    def test_depending_on_a_module_waits_for_its_resources(self):
        graph = deps.build_graph(root())
        reach = graph.closure("Microsoft.Resources/deploymentScripts:app")
        self.assertIn("Microsoft.Web/sites:{siteName}", reach)
        self.assertIn("Microsoft.Web/serverfarms:{planName}", reach)
        self.assertNotIn("Microsoft.Fabric/capacities:{capName}", reach)

    def test_module_resources_inherit_the_module_dependencies(self):
        template = root()
        template["resources"]["web"]["dependsOn"] = ["capacity"]
        graph = deps.build_graph(template)
        self.assertIn("Microsoft.Fabric/capacities:{capName}", graph.closure("Microsoft.Web/sites:{siteName}"))

    def test_unresolved_dependency_is_an_error(self):
        template = root()
        template["resources"]["script"]["dependsOn"] = ["nothing"]
        with self.assertRaises(ValueError):
            deps.build_graph(template)


class OrderingRuleTests(unittest.TestCase):
    def test_committed_template_satisfies_every_rule(self):
        self.assertEqual(deps.check(TEMPLATE), [])

    def test_app_provisioner_waiting_for_the_capacity_fails(self):
        template = copy.deepcopy(TEMPLATE)
        template["resources"]["appProvisionScript"]["dependsOn"].append("fabricCapacity")
        failures = deps.check(template)
        self.assertTrue(any("app provisioner" in f and "capacities" in f for f in failures), failures)

    def test_job_waiting_for_the_gpu_deployment_fails(self):
        template = copy.deepcopy(TEMPLATE)
        template["resources"]["auroraJob"]["dependsOn"].append("auroraDeployment")
        failures = deps.check(template)
        self.assertTrue(any("forecast job" in f for f in failures), failures)

    def test_lost_dependency_fails(self):
        template = copy.deepcopy(TEMPLATE)
        template["resources"]["geoCatalog"]["dependsOn"] = []
        failures = deps.check(template)
        self.assertTrue(any("ingest identity" in f for f in failures), failures)


class SnapshotScenarioTests(unittest.TestCase):
    def test_every_scenario_has_a_committed_snapshot(self):
        for param_file in sorted(snapshots.SNAPSHOT_DIR.glob("*.bicepparam")):
            with self.subTest(scenario=param_file.stem):
                self.assertTrue(snapshots.snapshot_path(param_file).exists())
                self.assertIn("using '../../main.bicep'", param_file.read_text(encoding="utf-8"))

    def test_snapshots_contain_no_secret_values(self):
        for path in sorted(snapshots.SNAPSHOT_DIR.glob("*.snapshot.json")):
            with self.subTest(snapshot=path.name):
                self.assertNotIn("snapshot-only-not-a-secret", path.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
