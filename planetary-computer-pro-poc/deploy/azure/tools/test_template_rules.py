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
import build_subscription_entry as sub_entry  # noqa: E402
import check_modules  # noqa: E402
import prepare_release  # noqa: E402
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

    def test_named_items_are_matched_by_name(self):
        old = dict(self.BASE, properties={"env": [{"name": "A", "value": "1"}, {"name": "B", "value": "2"}]})
        new = dict(self.BASE, properties={"env": [{"name": "A", "value": "1"}, {"name": "B", "value": "2"}, {"name": "C", "value": "3"}]})
        problems, _ = snapshots.compare_snapshots(snap(old), snap(new))
        self.assertEqual(len(problems), 1)
        self.assertIn("item 'C' added", problems[0])

    def test_changed_named_item_and_reorder_are_reported(self):
        old = dict(self.BASE, properties={"env": [{"name": "A", "value": "1"}, {"name": "B", "value": "2"}]})
        new = dict(self.BASE, properties={"env": [{"name": "B", "value": "9"}, {"name": "A", "value": "1"}]})
        problems, _ = snapshots.compare_snapshots(snap(old), snap(new))
        self.assertTrue(any("[B].value: 2 -> 9" in p for p in problems), problems)
        self.assertTrue(any("items reordered" in p for p in problems), problems)

    def test_script_changes_show_the_changed_lines(self):
        old = dict(self.BASE, properties={"script": "a\nb\nc"})
        new = dict(self.BASE, properties={"script": "a\nB\nc"})
        problems, _ = snapshots.compare_snapshots(snap(old), snap(new))
        self.assertEqual(len(problems), 1)
        self.assertIn("-b", problems[0])
        self.assertIn("+B", problems[0])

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

    # The mutations below edit the module-level ordering in main.bicep's compiled form.
    def test_app_provisioner_waiting_for_the_capacity_fails(self):
        template = copy.deepcopy(TEMPLATE)
        template["resources"]["appProvisionScript"]["dependsOn"].append("fabricCapacityModule")
        failures = deps.check(template)
        self.assertTrue(any("app provisioner" in f and "capacities" in f for f in failures), failures)

    def test_job_waiting_for_the_gpu_deployment_fails(self):
        template = copy.deepcopy(TEMPLATE)
        template["resources"]["auroraJobModule"]["dependsOn"].append("auroraModelModule")
        failures = deps.check(template)
        self.assertTrue(any("forecast job" in f for f in failures), failures)

    def test_web_app_waiting_for_the_geocatalog_fails(self):
        template = copy.deepcopy(TEMPLATE)
        template["resources"]["webAppModule"]["dependsOn"].append("geoCatalogModule")
        failures = deps.check(template)
        self.assertTrue(any("web app" in f and "geoCatalogs" in f for f in failures), failures)

    def test_lost_dependency_fails(self):
        template = copy.deepcopy(TEMPLATE)
        template["resources"]["geoCatalogModule"]["dependsOn"] = []
        failures = deps.check(template)
        self.assertTrue(any("ingest identity" in f for f in failures), failures)

    def test_lookup_that_does_not_wait_for_its_module_fails(self):
        template = copy.deepcopy(TEMPLATE)
        template["resources"]["sampleStorage"]["dependsOn"] = []
        failures = deps.check(template)
        self.assertTrue(any("lookup sampleStorage" in f and "doesn't wait" in f for f in failures), failures)

    def test_lookup_without_its_module_condition_fails(self):
        template = copy.deepcopy(TEMPLATE)
        template["resources"]["openAi"].pop("condition")
        failures = deps.check(template)
        self.assertTrue(any("lookup openAi" in f and "condition" in f for f in failures), failures)

    def test_main_template_is_split_into_modules(self):
        modules = [k for k, r in TEMPLATE["resources"].items() if r.get("type") == deps.DEPLOYMENTS]
        self.assertEqual(len(modules), 10, modules)


MAIN_FIXTURE = """param location string
var siteName = 'app-${uniqueString(resourceGroup().id)}'
var deployApp = true

module web 'modules/web.bicep' = if (deployApp) {
  name: 'web'
  params: {
    location: location
    siteName: siteName
  }
}
"""

MODULE_FIXTURE = """param location string
param siteName string

resource site 'Microsoft.Web/sites@2023-12-01' = {
  name: siteName
  location: location
}
"""


class ModuleConventionTests(unittest.TestCase):
    def check(self, main_text, module_text=MODULE_FIXTURE):
        import tempfile

        with tempfile.TemporaryDirectory() as tmp:
            root_dir = Path(tmp)
            (root_dir / "modules").mkdir()
            (root_dir / "main.bicep").write_text(main_text, encoding="utf-8")
            (root_dir / "modules" / "web.bicep").write_text(module_text, encoding="utf-8")
            return check_modules.check(root_dir / "main.bicep")

    def test_conforming_module_passes(self):
        self.assertEqual(self.check(MAIN_FIXTURE), [])

    def test_renamed_argument_fails(self):
        problems = self.check(MAIN_FIXTURE.replace("siteName: siteName", "siteName: 'other'"))
        self.assertTrue(any("pass `siteName: siteName`" in p for p in problems), problems)

    def test_unknown_and_missing_parameters_fail(self):
        problems = self.check(MAIN_FIXTURE.replace("    siteName: siteName\n", "    planName: planName\n"))
        self.assertTrue(any("`planName` isn't a parameter" in p for p in problems), problems)
        self.assertTrue(any("required parameter `siteName`" in p for p in problems), problems)

    def test_location_default_fails(self):
        module = MODULE_FIXTURE.replace("param location string", "param location string = resourceGroup().location")
        problems = self.check(MAIN_FIXTURE, module)
        self.assertTrue(any("resourceGroup().location" in p for p in problems), problems)

    def test_duplicate_deployed_symbol_fails(self):
        main_text = MAIN_FIXTURE + "\nresource site 'Microsoft.Web/sites@2023-12-01' = {\n  name: 'x'\n}\n"
        problems = self.check(main_text)
        self.assertTrue(any("`site` is also deployed" in p for p in problems), problems)

    def test_repository_template_follows_the_conventions(self):
        self.assertEqual(check_modules.check(HERE.parent / "main.bicep"), [])


# Azure name-length limits for the types the template deploys (last name segment).
NAME_LIMITS = {
    "Microsoft.Storage/storageAccounts": 24,
    "Microsoft.KeyVault/vaults": 24,
    "Microsoft.Orbital/geoCatalogs": 24,
    "Microsoft.ContainerRegistry/registries": 50,
    "Microsoft.App/jobs": 32,
    "Microsoft.App/managedEnvironments": 60,
    "Microsoft.MachineLearningServices/workspaces": 33,
    "Microsoft.MachineLearningServices/workspaces/onlineEndpoints": 32,
    "Microsoft.MachineLearningServices/workspaces/onlineEndpoints/deployments": 32,
    "Microsoft.OperationalInsights/workspaces": 63,
    "Microsoft.Insights/components": 260,
    "Microsoft.Web/sites": 60,
    "Microsoft.Web/serverfarms": 60,
    "Microsoft.CognitiveServices/accounts": 64,
    "Microsoft.Fabric/capacities": 63,
    "Microsoft.ManagedIdentity/userAssignedIdentities": 128,
    "Microsoft.Resources/deploymentScripts": 90,
}
# Types that don't take tags (child or extension resources).
UNTAGGED = ("Microsoft.Authorization/roleAssignments", "/blobServices", "/containers",
            "Microsoft.CognitiveServices/accounts/deployments", "Microsoft.Graph/")


class CafNamingTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        path = snapshots.SNAPSHOT_DIR / "caf-tags.snapshot.json"
        cls.resources = json.loads(path.read_text(encoding="utf-8"))["predictedResources"]

    def test_caf_names_fit_their_limits_at_the_longest_inputs(self):
        checked = 0
        for r in self.resources:
            limit = NAME_LIMITS.get(r["type"])
            if limit is None:
                continue
            last = str(r["name"]).split("/")[-1]
            with self.subTest(type=r["type"], name=last):
                self.assertLessEqual(len(last), limit)
                checked += 1
        self.assertGreaterEqual(checked, 23)

    def test_caf_names_are_distinct_and_lowercase_where_required(self):
        names = [r["name"] for r in self.resources if not r["type"].endswith("roleAssignments")]
        self.assertEqual(len(names), len(set(names)))
        for r in self.resources:
            if r["type"] in ("Microsoft.Storage/storageAccounts", "Microsoft.ContainerRegistry/registries",
                             "Microsoft.Orbital/geoCatalogs", "Microsoft.Fabric/capacities"):
                with self.subTest(name=r["name"]):
                    self.assertRegex(r["name"], r"^[a-z][a-z0-9]+$")

    def test_every_taggable_resource_is_tagged(self):
        tagged = 0
        for r in self.resources:
            if any(marker in r["type"] for marker in UNTAGGED):
                continue
            with self.subTest(type=r["type"], name=r["name"]):
                tags = r.get("tags") or {}
                self.assertEqual(tags.get("costCenter"), "1234")
                self.assertEqual(tags.get("workload"), "onegrid")
                self.assertEqual(tags.get("environment"), "prod")
                if r["type"] == "Microsoft.Web/sites":
                    self.assertEqual(tags.get("tier"), "web")
                tagged += 1
        self.assertGreaterEqual(tagged, 23)

    def test_storage_keeps_the_policy_exemption_tag(self):
        for r in self.resources:
            if r["type"] == "Microsoft.Storage/storageAccounts" and not r["name"].endswith("ml"):
                with self.subTest(name=r["name"]):
                    self.assertEqual(r["tags"].get("SecurityControl"), "Ignore")


class SubscriptionEntryTests(unittest.TestCase):
    ENTRY_JSON = HERE.parent / "azuredeploy.subscription.json"

    def test_generated_entry_is_current(self):
        current = sub_entry.ENTRY.read_bytes().decode("utf-8").replace(chr(13) + chr(10), chr(10))
        self.assertEqual(current, sub_entry.render(), "run tools/build_subscription_entry.py")

    def test_entry_takes_main_parameters_plus_resource_group(self):
        main_params = set(TEMPLATE["parameters"])
        entry = json.loads(self.ENTRY_JSON.read_text(encoding="utf-8"))
        entry_params = set(entry["parameters"])
        self.assertEqual(entry_params, (main_params - sub_entry.SKIP) | {"resourceGroupName"})
        self.assertNotIn("defaultValue", entry["parameters"]["workloadPrefix"], "workloadPrefix is required")
        self.assertEqual(entry["parameters"]["refreshServicePrincipalSecret"]["type"], "securestring")

    def test_entry_uses_caf_naming_and_one_resource_group(self):
        entry = json.loads(self.ENTRY_JSON.read_text(encoding="utf-8"))
        resources = entry["resources"].values() if isinstance(entry["resources"], dict) else entry["resources"]
        types = sorted(r["type"] for r in resources)
        self.assertEqual(types, ["Microsoft.Resources/deployments", "Microsoft.Resources/resourceGroups"])
        self.assertEqual(entry["variables"]["namingConvention"], "caf")

    def test_subscription_parameter_files_use_entry_parameters(self):
        entry = json.loads(self.ENTRY_JSON.read_text(encoding="utf-8"))
        folder = HERE.parent / "parameters" / "subscription"
        files = sorted(folder.glob("*.parameters.json"))
        self.assertTrue(files)
        for path in files:
            with self.subTest(file=path.name):
                values = json.loads(path.read_text(encoding="utf-8"))["parameters"]
                self.assertLessEqual(set(values), set(entry["parameters"]))
                self.assertIn("workloadPrefix", values)
                twin = path.with_name(path.name.replace(".parameters.json", ".bicepparam"))
                self.assertIn("using '../../main.subscription.bicep'", twin.read_text(encoding="utf-8"))


class BrownfieldTests(unittest.TestCase):
    @staticmethod
    def _snapshot(name):
        path = snapshots.SNAPSHOT_DIR / f"{name}.snapshot.json"
        return json.loads(path.read_text(encoding="utf-8"))["predictedResources"]

    def _provisioner_identity(self, stamp):
        ids = [r["id"] for r in self._snapshot(stamp)
               if r["type"] == "Microsoft.ManagedIdentity/userAssignedIdentities" and r["name"].endswith(("fabricplane-identity", "-fabric"))]
        self.assertEqual(len(ids), 1, ids)
        return ids[0]

    def test_update_app_runs_as_the_stamps_provisioner_identity(self):
        for brownfield, stamp in (("brownfield-update-app-legacy", "everything"), ("brownfield-update-app-caf", "caf-tags")):
            with self.subTest(brownfield=brownfield):
                script = self._snapshot(brownfield)[0]
                self.assertEqual(list(script["identity"]["userAssignedIdentities"]), [self._provisioner_identity(stamp)])

    def test_update_app_runs_only_the_app_phases(self):
        bf = json.loads((HERE.parent / "brownfield" / "update-app" / "azuredeploy.json").read_text(encoding="utf-8"))
        text = json.dumps(bf)
        self.assertIn("foundry,chatagent", text)
        self.assertNotIn("parameters('phases')", text)

    def test_stamp_output_leaves_out_the_refresh_secret(self):
        value = TEMPLATE["outputs"]["appProvisionSettings"]["value"]
        self.assertIn("REFRESH_SP_SECRET", json.dumps(value))
        self.assertIn("filter(", json.dumps(value))


class ReleaseTests(unittest.TestCase):
    SAMPLE = "\n".join([
        "param oneGridRepoUrl string = 'https://github.com/a/b.git'",
        "param oneGridRef string = 'main'",
        "var releaseVersion = 'dev'",
        "url 'https://github.com/a/b/releases/download/app-latest/onegrid-app.zip'",
        "data 'https://github.com/a/b/releases/latest/download/onegrid-data.zip'",
        "button https%3A%2F%2Fraw.githubusercontent.com%2Fa%2Fb%2Fmain%2Fx.json",
        "cli https://raw.githubusercontent.com/a/b/main/x.json",
    ])

    def test_links_and_defaults_are_pinned_to_the_tag(self):
        text = self.SAMPLE
        for old, new in prepare_release.replacements("1.2.0", "a/b", "c/d"):
            text = text.replace(old, new)
        text = prepare_release.pin_defaults(text, "1.2.0")
        self.assertNotIn("a/b", text)
        self.assertNotIn("/main/", text)
        self.assertNotIn("%2Fmain%2F", text)
        self.assertIn("param oneGridRef string = 'v1.2.0'", text)
        self.assertIn("var releaseVersion = '1.2.0'", text)
        self.assertIn("c/d/releases/download/v1.2.0/onegrid-app.zip", text)
        self.assertIn("c/d/releases/download/v1.2.0/onegrid-data.zip", text)
        self.assertIn("raw.githubusercontent.com%2Fc%2Fd%2Fv1.2.0%2Fx.json", text)

    def test_json_parameter_file_ref_is_pinned(self):
        text = '{ "oneGridRef": { "value": "main" } }'
        self.assertIn('"value": "v2.0.0"', prepare_release.pin_defaults(text, "2.0.0"))

    def test_release_notes_carry_a_pinned_button(self):
        notes = prepare_release.release_notes("1.2.0", "c/d")
        self.assertIn("raw.githubusercontent.com%2Fc%2Fd%2Fv1.2.0%2Fplanetary-computer-pro-poc", notes)
        self.assertIn("createUIDefinitionUri", notes)

    def test_repository_main_tracks_main(self):
        self.assertEqual(TEMPLATE["variables"]["releaseVersion"], "dev")
        self.assertEqual(TEMPLATE["parameters"]["oneGridRef"]["defaultValue"], "main")


class SnapshotScenarioTests(unittest.TestCase):
    def test_every_scenario_has_a_committed_snapshot(self):
        for param_file in sorted(snapshots.SNAPSHOT_DIR.glob("*.bicepparam")):
            with self.subTest(scenario=param_file.stem):
                self.assertTrue(snapshots.snapshot_path(param_file).exists())
                self.assertRegex(param_file.read_text(encoding="utf-8"),
                                 r"using '\.\./\.\./(main\.bicep|brownfield/[\w-]+/main\.bicep)'")

    def test_snapshots_contain_no_secret_values(self):
        for path in sorted(snapshots.SNAPSHOT_DIR.glob("*.snapshot.json")):
            with self.subTest(snapshot=path.name):
                self.assertNotIn("snapshot-only-not-a-secret", path.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
