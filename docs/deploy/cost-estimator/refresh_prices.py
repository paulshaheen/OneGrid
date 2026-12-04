"""Refresh the OneGrid cost estimator's price book from the Azure Retail Prices API.

The Azure Retail Prices API (https://prices.azure.com/api/retail/prices) is Microsoft's public,
unauthenticated source of retail (pay-as-you-go and reservation) list prices. It is the same price
list the Azure pricing calculator and the service pricing pages show. This script pulls every meter
the estimator prices, for each region the OneGrid template supports and each region's Azure pair
(the usual recovery region), and writes prices.js next to this file.

Run:   python docs/deploy/cost-estimator/refresh_prices.py
Check: python docs/deploy/cost-estimator/refresh_prices.py --check   (lists missing meters, writes nothing)

Standard library only. Prices are list prices in USD; other currencies are derived from the
API's own conversion of a reference meter (see FX_CURRENCIES).
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import statistics
import sys
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE / "prices.js"
API = "https://prices.azure.com/api/retail/prices"
API_VERSION = "2023-01-01-preview"

# Primary regions are the ones main.bicep allows (GeoCatalog availability); each one's pair is the
# default recovery region for the multiregion options.
REGIONS = {
    "eastus": {"label": "East US", "pair": "westus", "primary": True},
    "northcentralus": {"label": "North Central US", "pair": "southcentralus", "primary": True},
    "westeurope": {"label": "West Europe", "pair": "northeurope", "primary": True},
    "canadacentral": {"label": "Canada Central", "pair": "canadaeast", "primary": True},
    "uksouth": {"label": "UK South", "pair": "ukwest", "primary": True},
    "westus": {"label": "West US", "pair": "eastus", "primary": False},
    "southcentralus": {"label": "South Central US", "pair": "northcentralus", "primary": False},
    "northeurope": {"label": "North Europe", "pair": "westeurope", "primary": False},
    "canadaeast": {"label": "Canada East", "pair": "canadacentral", "primary": False},
    "ukwest": {"label": "UK West", "pair": "uksouth", "primary": False},
}

FX_CURRENCIES = ["EUR", "GBP", "CAD"]

# Each query fetches one slice of the price list per region; each key picks one meter out of it.
# Matching fields: product, sku, meter (exact), type (Consumption|Reservation), term, tier (minimum units).
APP_SKUS = {
    "B1": ("Azure App Service Basic Plan - Linux", "B1", "B1"),
    "B2": ("Azure App Service Basic Plan - Linux", "B2", "B2"),
    "B3": ("Azure App Service Basic Plan - Linux", "B3", "B3"),
    "S1": ("Azure App Service Standard Plan - Linux", "S1", "S1 App"),
    "S2": ("Azure App Service Standard Plan - Linux", "S2", "S2 App"),
    "S3": ("Azure App Service Standard Plan - Linux", "S3", "S3 App"),
    "P0v3": ("Azure App Service Premium v3 Plan - Linux", "P0v3", "P0v3 App"),
    "P1v3": ("Azure App Service Premium v3 Plan - Linux", "P1 v3", "P1 v3 App"),
    "P2v3": ("Azure App Service Premium v3 Plan - Linux", "P2 v3", "P2 v3 App"),
    "P3v3": ("Azure App Service Premium v3 Plan - Linux", "P3 v3", "P3 v3 App"),
    "P1mv3": ("Azure App Service Premium v3 Plan - Linux", "P1mv3", "P1mv3 App"),
    "P2mv3": ("Azure App Service Premium v3 Plan - Linux", "P2mv3", "P2mv3 App"),
    "P0v4": ("Azure App Service Premium v4 Plan - Linux", "P0v4", "P0v4"),
    "P1v4": ("Azure App Service Premium v4 Plan - Linux", "P1v4", "P1v4"),
    "P2v4": ("Azure App Service Premium v4 Plan - Linux", "P2v4", "P2v4"),
    "P3v4": ("Azure App Service Premium v4 Plan - Linux", "P3v4", "P3v4"),
}

GPU_SKUS = ["Standard_NC24ads_A100_v4", "Standard_NC48ads_A100_v4", "Standard_NC96ads_A100_v4"]


def k(**m):
    return m


def build_queries():
    q = []
    # Microsoft Fabric: capacity units (PAYG per CU-hour, reservation per CU per term) and OneLake.
    q.append({"filter": "serviceName eq 'Microsoft Fabric'", "keys": {
        "fabric.cu_hour": k(product="Fabric Capacity", meter="Power BI Capacity Usage CU", type="Consumption"),
        "fabric.cu_1y": k(product="Fabric Capacity Reservation", meter="Fabric Capacity CU", term="1 Year"),
        "fabric.cu_3y": k(product="Fabric Capacity Reservation", meter="Fabric Capacity CU", term="3 Years"),
        "onelake.hot": k(product="OneLake", meter="OneLake Storage Hot Data Stored"),
        "onelake.cool": k(product="OneLake", meter="OneLake Storage Cool Data Stored"),
        "onelake.cold": k(product="OneLake", meter="OneLake Storage Cold Data Stored"),
        "onelake.cache": k(product="OneLake", meter="OneLake Cache Data Stored"),
        "onelake.bcdr_hot": k(product="OneLake", meter="OneLake BCDR Storage Hot Data Stored"),
    }})
    keys = {}
    for sku, (product, sku_name, meter) in APP_SKUS.items():
        keys[f"app.{sku}"] = k(product=product, sku=sku_name, meter=meter, type="Consumption")
        if sku.startswith("P"):  # reservations exist for Premium v3/v4 only
            keys[f"app.{sku}.1y"] = k(product=product, sku=sku_name, meter=meter, term="1 Year")
            keys[f"app.{sku}.3y"] = k(product=product, sku=sku_name, meter=meter, term="3 Years")
    q.append({"filter": "serviceName eq 'Azure App Service' and contains(productName,'Linux')", "keys": keys})
    # Microsoft Foundry models (Azure OpenAI). Global = GlobalStandard; DZ = DataZoneStandard.
    q.append({"filter": "productName eq 'Azure OpenAI GPT5'", "keys": {
        "aoai.gpt-5-mini.gl.in": k(meter="GPT 5 Mini Inpt Glbl 1M Tokens"),
        "aoai.gpt-5-mini.gl.cached": k(meter="GPT 5 Mini cchd Inpt Glbl 1M Tokens"),
        "aoai.gpt-5-mini.gl.out": k(meter="GPT 5 Mini outpt Glbl 1M Tokens"),
        "aoai.gpt-5-mini.dz.in": k(meter="GPT 5 Mini Inpt DZone 1M Tokens"),
        "aoai.gpt-5-mini.dz.cached": k(meter="GPT 5 Mini cchd Inpt DZone 1M Tokens"),
        "aoai.gpt-5-mini.dz.out": k(meter="GPT 5 Mini outpt DZone 1M Tokens"),
        "aoai.gpt-5.4-nano.gl.in": k(meter="5.4 nano Inp Gl 1M Tokens"),
        "aoai.gpt-5.4-nano.gl.cached": k(meter="5.4 nano cd Inp Gl 1M Tokens"),
        "aoai.gpt-5.4-nano.gl.out": k(meter="5.4 nano Opt Gl 1M Tokens"),
        "aoai.gpt-5.4-mini.gl.in": k(meter="5.4 mini Inp Gl 1M Tokens"),
        "aoai.gpt-5.4-mini.gl.cached": k(meter="5.4 mini cd Inp Gl 1M Tokens"),
        "aoai.gpt-5.4-mini.gl.out": k(meter="5.4 mini Opt Gl 1M Tokens"),
        "aoai.gpt-5.4.gl.in": k(meter="5.4 inp Gl 1M Tokens"),
        "aoai.gpt-5.4.gl.cached": k(meter="5.4 cd inp Gl 1M Tokens"),
        "aoai.gpt-5.4.gl.out": k(meter="5.4 opt Gl 1M Tokens"),
    }, "per_1k": False})
    q.append({"filter": "productName eq 'Azure OpenAI'", "keys": {
        "aoai.gpt-4o.gl.in": k(meter="gpt 4o 1120 Inp glbl Tokens"),
        "aoai.gpt-4o.gl.cached": k(meter="gpt 4o 1120 cached Inp glbl Tokens"),
        "aoai.gpt-4o.gl.out": k(meter="gpt 4o 1120 Outp glbl Tokens"),
        "aoai.embed-3-small.gl": k(meter="text-embedding-3-small-glbl Tokens"),
        "aoai.embed-3-large.gl": k(meter="text-embedding-3-large-glbl Tokens"),
        "aoai.embed-3-large.regional": k(meter="text-embedding-3-large-regional Tokens"),
    }})
    # Aurora runs on an Azure Machine Learning managed online endpoint, billed as the VM size.
    for sku in GPU_SKUS:
        short = sku.replace("Standard_", "")
        q.append({"filter": f"serviceName eq 'Virtual Machines' and armSkuName eq '{sku}'", "keys": {
            f"vm.{short}": k(sku=sku, product_contains="Linux", type="Consumption"),
            f"vm.{short}.1y": k(sku=sku, product_contains="Linux", term="1 Year"),
            f"vm.{short}.3y": k(sku=sku, product_contains="Linux", term="3 Years"),
        }})
    q.append({"filter": "serviceName eq 'Azure Container Apps'", "keys": {
        "aca.vcpu_s": k(meter="Standard vCPU Active Usage"),
        "aca.mem_gib_s": k(meter="Standard Memory Active Usage"),
        "aca.idle_vcpu_s": k(meter="Standard vCPU Idle Usage"),
        "aca.requests_1m": k(meter="Standard Requests"),
        "aca.dedicated_mgmt_hr": k(meter="Dedicated Plan Management"),
        "aca.dedicated_vcpu_hr": k(meter="Dedicated vCPU Usage"),
        "aca.dedicated_mem_hr": k(meter="Dedicated Memory Usage"),
    }})
    q.append({"filter": "serviceName eq 'Container Registry'", "keys": {
        "acr.basic_day": k(meter="Basic Registry Unit"),
        "acr.standard_day": k(meter="Standard Registry Unit"),
        "acr.premium_day": k(meter="Premium Registry Unit"),
        "acr.replica_day": k(meter="Premium Registry Replication Unit"),
        "acr.storage_gb": k(sku="Standard", meter="Data Stored"),
        "acr.task_vcpu_s": k(sku="Basic", meter="Task vCPU Duration", tier=6000.0),
    }})
    blob = {}
    for red in ["LRS", "ZRS", "GRS", "RA-GRS", "GZRS", "RA-GZRS"]:
        blob[f"blob.hot.{red}"] = k(product="General Block Blob v2", sku=f"Hot {red}", meter=f"Hot {red} Data Stored", tier=0.0)
        blob[f"blob.cool.{red}"] = k(product="General Block Blob v2", sku=f"Cool {red}", meter=f"Cool {red} Data Stored", tier=0.0)
    blob["blob.write.LRS"] = k(product="General Block Blob v2", sku="Hot LRS", meter="Hot LRS Write Operations")
    blob["blob.write.ZRS"] = k(product="General Block Blob v2", sku="Hot ZRS", meter="Hot ZRS Write Operations")
    blob["blob.write.GRS"] = k(product="General Block Blob v2", sku="Hot GRS", meter="Hot GRS Write Operations")
    blob["blob.write.GZRS"] = k(product="General Block Blob v2", sku="Hot GZRS", meter="Hot GZRS Write Operations")
    blob["blob.read.LRS"] = k(product="General Block Blob v2", sku="Hot LRS", meter="Hot Read Operations")
    q.append({"filter": "serviceName eq 'Storage' and productName eq 'General Block Blob v2'", "keys": blob})
    q.append({"filter": "serviceName eq 'Backup'", "keys": {
        "backup.blob_instance": k(meter="Azure Blob Protected Instance"),
        "backup.blob_xregion_instance": k(meter="Cross region for ADLS and Blobs Protected Instance"),
    }})
    q.append({"filter": "serviceName eq 'Log Analytics'", "keys": {
        "la.ingest_gb": k(meter="Analytics Logs Data Ingestion", tier=5.0),
        "la.retention_gb": k(meter="Analytics Logs Data Retention"),
    }})
    q.append({"filter": "serviceName eq 'Sentinel'", "keys": {
        "sentinel.payg_gb": k(meter="Pay-as-you-go Analysis"),
    }})
    q.append({"filter": "serviceName eq 'Key Vault'", "keys": {
        "kv.ops_10k": k(product="Key Vault", sku="Standard", meter="Operations"),
        "kv.hsm_key": k(product="Key Vault", sku="Premium", meter="Premium HSM-protected RSA 2048-bit key"),
    }})
    q.append({"filter": "productName eq 'MS Planetary Computer Pro'", "keys": {
        "pcp.storage_gb": k(meter="Geospatial Storage Data Stored"),
        "pcp.ops_10k": k(meter="Geospatial Data Operations"),
        "pcp.ingest_vcpu_hr": k(meter="Ingest and Transform vCPU"),
        "pcp.bandwidth_gb": k(meter="Bandwidth Data Transfer"),
        "pcp.bcdr_storage_gb": k(meter="BCDR Geospatial Storage Data Stored"),
        "pcp.bcdr_ops_10k": k(meter="BCDR Geospatial Data Read Operations"),
    }})
    q.append({"filter": "serviceName eq 'Container Instances'", "keys": {
        "aci.vcpu_hr": k(sku="Standard", meter="Standard vCPU Duration"),
        "aci.mem_gb_hr": k(sku="Standard", meter="Standard Memory Duration"),
    }})
    q.append({"filter": "serviceName eq 'Application Gateway'", "keys": {
        "appgw.waf_fixed_hr": k(product="Application Gateway WAF v2", meter="Standard Fixed Cost"),
        "appgw.waf_cu_hr": k(product="Application Gateway WAF v2", meter="Standard Capacity Units"),
    }})
    q.append({"filter": "serviceName eq 'Azure Firewall'", "keys": {
        "fw.basic_hr": k(sku="Basic", meter="Basic Deployment"),
        "fw.std_hr": k(sku="Standard", meter="Standard Deployment"),
        "fw.std_gb": k(sku="Standard", meter="Standard Data Processed"),
        "fw.prem_hr": k(sku="Premium", meter="Premium Deployment"),
        "fw.prem_gb": k(sku="Premium", meter="Premium Data Processed"),
    }})
    q.append({"filter": "serviceName eq 'VPN Gateway'", "keys": {
        "vpn.vpngw1az_hr": k(sku="VpnGw1AZ", meter="VpnGw1AZ"),
        "vpn.vpngw2az_hr": k(sku="VpnGw2AZ", meter="VpnGw2AZ"),
    }})
    q.append({"filter": "serviceName eq 'Bandwidth'", "keys": {
        "bw.internet_gb": k(product="Bandwidth - Routing Preference: Internet", meter="Standard Data Transfer Out", tier=100.0),
        "bw.interregion_gb": k(product="Rtn Preference: MGN", meter="Standard Inter-Region Data Transfer"),
    }})
    q.append({"filter": "serviceName eq 'Virtual Network'", "keys": {
        "vnet.global_peering_gb": k(product="Global Virtual Network Peering", meter="Inter-Region Egress"),
    }})
    q.append({"filter": "serviceName eq 'Microsoft Defender for Cloud'", "keys": {
        "def.appsvc_node_hr": k(product="Microsoft Defender for App Service", meter="Standard Node"),
        "def.storage_node_hr": k(product="Microsoft Defender for Storage", meter="Standard Node"),
        "def.storage_malware_gb": k(product="Microsoft Defender for Storage", meter="Malware Scanning Data Ingested"),
        "def.kv_node_hr": k(product="Microsoft Defender for Key Vault", meter="Per node Std Node"),
        "def.arm_node_hr": k(product="Microsoft Defender for Resource Manager", meter="Per node Std Node"),
        "def.containers_vcore_hr": k(product="Microsoft Defender for Containers", meter="Standard vCore vCore Pack"),
    }})
    q.append({"filter": "serviceName eq 'Azure Cognitive Search'", "keys": {
        "search.basic_hr": k(meter="Basic Unit"),
        "search.s1_hr": k(meter="Standard S1 Unit"),
        "search.s2_hr": k(meter="Standard S2 Unit"),
    }})
    q.append({"filter": "productName eq 'Azure Agent Unit'", "keys": {
        "sre.aau": k(sku="SRE", meter="SRE Agent Unit"),
    }})
    return q


# Meters that the API prices globally (no region, 'Global', or the Front Door 'Zone 1' price zone).
GLOBAL_QUERIES = [
    {"filter": "serviceName eq 'Azure Front Door Service' and armRegionName eq 'Zone 1'", "keys": {
        "afd.std_base_month": k(sku="Standard", meter="Standard Base Fees"),
        "afd.prem_base_month": k(sku="Premium", meter="Premium Base Fees"),
        "afd.std_req_10k": k(sku="Standard", meter="Standard Requests"),
        "afd.prem_req_10k": k(sku="Premium", meter="Premium Requests"),
        "afd.std_egress_gb": k(sku="Standard", meter="Standard Data Transfer Out", tier=0.0),
        "afd.prem_egress_gb": k(sku="Premium", meter="Premium Data Transfer Out", tier=0.0),
    }},
    {"filter": "productName eq 'Virtual Network Peering' and armRegionName eq 'Global'", "keys": {
        "vnet.peering_gb": k(meter="Intra-Region Egress"),
    }},
    {"filter": "productName eq 'Virtual Network Private Link' and armRegionName eq 'Global'", "keys": {
        "pe.hour": k(sku="Standard", meter="Standard Private Endpoint"),
        "pe.data_gb": k(sku="Standard", meter="Standard Data Processed - Ingress", tier=0.0),
    }},
    {"filter": "serviceName eq 'Azure DNS' and armRegionName eq 'Zone 1'", "keys": {
        "dns.private_zone_month": k(sku="Private", meter="Private Zone", tier=0.0),
        "dns.resolver_endpoint_month": k(sku="Private Resolver", meter="Private Resolver Inbound Endpoint"),
        "dns.resolver_ruleset_month": k(sku="Private Resolver", meter="Private Resolver DNS Forwarding Ruleset"),
    }},
    {"filter": "productName eq 'Microsoft Defender CSPM' and armRegionName eq 'Global'", "keys": {
        "def.cspm_node_hr": k(sku="Standard", meter="Standard Node"),
    }},
]


def fetch(flt: str, currency: str = "USD") -> list[dict]:
    url = f"{API}?api-version={API_VERSION}&currencyCode='{currency}'&$filter=" + urllib.parse.quote(flt)
    items: list[dict] = []
    while url:
        for attempt in range(4):
            try:
                with urllib.request.urlopen(url, timeout=90) as resp:
                    data = json.load(resp)
                break
            except Exception as exc:  # network hiccups and 429s: back off and retry
                if attempt == 3:
                    raise RuntimeError(f"price API request failed for {flt!r}: {exc}") from exc
                time.sleep(2 * (attempt + 1))
        items.extend(data.get("Items", []))
        url = data.get("NextPageLink")
    return items


def matches(item: dict, m: dict) -> bool:
    if "product" in m and item["productName"] != m["product"]:
        return False
    if "product_contains" in m and m["product_contains"] not in item["productName"]:
        return False
    if "sku" in m and item["skuName"] != m["sku"]:
        return False
    if "meter" in m and item["meterName"] != m["meter"]:
        return False
    if "meter_contains" in m and m["meter_contains"] not in item["meterName"]:
        return False
    if "term" in m:
        if item.get("type") != "Reservation" or item.get("reservationTerm") != m["term"]:
            return False
    elif item.get("type") != m.get("type", "Consumption"):
        return False
    if "tier" in m and float(item.get("tierMinimumUnits") or 0) != m["tier"]:
        return False
    if "Spot" in item["skuName"] or "Low Priority" in item["skuName"]:
        return False
    return True


def pick(items: list[dict], keys: dict) -> dict:
    out = {}
    for key, m in keys.items():
        hits = [i for i in items if matches(i, m)]
        if not hits:
            continue
        # When the API lists several tiers and no tier was asked for, take the entry tier.
        hits.sort(key=lambda i: float(i.get("tierMinimumUnits") or 0))
        i = hits[0]
        out[key] = {
            "price": i["retailPrice"],
            "unit": i["unitOfMeasure"],
            "meter": i["meterName"],
            "product": i["productName"],
            "sku": i["skuName"],
            "meterId": i.get("meterId"),
            "effective": (i.get("effectiveStartDate") or "")[:10],
        }
        if i.get("reservationTerm"):
            out[key]["term"] = i["reservationTerm"]
    return out


def region_filter(base: str, region: str) -> str:
    return f"{base} and armRegionName eq '{region}'"


def fx_rates() -> dict:
    """Derive currency factors from the API's own conversion of reference meters."""
    refs = [
        "serviceName eq 'Microsoft Fabric' and armRegionName eq 'eastus' and meterName eq 'Power BI Capacity Usage CU'",
        "serviceName eq 'Azure App Service' and armRegionName eq 'eastus' and skuName eq 'P1 v3' and productName eq 'Azure App Service Premium v3 Plan - Linux'",
        "serviceName eq 'Log Analytics' and armRegionName eq 'eastus' and meterName eq 'Analytics Logs Data Ingestion'",
    ]

    def keyed(items):
        return {(i["meterId"], i.get("type"), i.get("reservationTerm"), i.get("tierMinimumUnits")): i["retailPrice"] for i in items}

    usd = {}
    for r in refs:
        usd.update(keyed(fetch(r)))
    rates = {"USD": 1.0}
    for cur in FX_CURRENCIES:
        ratios = []
        for r in refs:
            for key, price in keyed(fetch(r, cur)).items():
                if usd.get(key):
                    ratios.append(price / usd[key])
        if ratios:
            rates[cur] = round(statistics.median(ratios), 6)
    return rates


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true", help="fetch and report missing meters without writing")
    ap.add_argument("--workers", type=int, default=12, help="parallel API requests (default 12)")
    args = ap.parse_args()

    queries = build_queries()
    book = {"regions": {}, "global": {}}
    missing: dict[str, list[str]] = {}
    jobs = [(region, q) for region in REGIONS for q in queries]
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        regional = list(pool.map(lambda job: (job[0], pick(fetch(region_filter(job[1]["filter"], job[0])), job[1]["keys"])), jobs))
        global_parts = list(pool.map(lambda q: pick(fetch(q["filter"]), q["keys"]), GLOBAL_QUERIES))
    wanted = [key for q in queries for key in q["keys"]]
    for region, meta in REGIONS.items():
        items: dict = {}
        for r, part in regional:
            if r == region:
                items.update(part)
        book["regions"][region] = {"label": meta["label"], "pair": meta["pair"], "primary": meta["primary"], "items": items}
        missing[region] = [key for key in wanted if key not in items]
        print(f"{region:15s} {len(items):4d} meters, {len(missing[region]):3d} not sold or not found", file=sys.stderr, flush=True)
    for part in global_parts:
        book["global"].update(part)
    gmissing = [key for q in GLOBAL_QUERIES for key in q["keys"] if key not in book["global"]]
    print(f"{'global':15s} {len(book['global']):4d} meters, missing: {gmissing}", file=sys.stderr)

    if args.check:
        for region, keys in missing.items():
            print(f"{region}: {', '.join(keys) or '-'}")
        return 0

    book["fx"] = fx_rates()
    book["generated"] = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    book["source"] = API
    book["currency"] = "USD"
    book["missing"] = missing
    payload = json.dumps(book, indent=1, sort_keys=True)
    OUT.write_text(
        "// Generated by refresh_prices.py from the Azure Retail Prices API. Do not edit by hand.\n"
        f"// Generated {book['generated']}.\n"
        f"(function (root) {{\n  var PRICES = {payload};\n"
        "  if (typeof module === 'object' && module.exports) { module.exports = PRICES; } else { root.ONEGRID_PRICES = PRICES; }\n"
        "})(typeof self !== 'undefined' ? self : this);\n",
        encoding="utf-8",
    )
    print(f"wrote {OUT.relative_to(HERE.parent.parent.parent)}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
