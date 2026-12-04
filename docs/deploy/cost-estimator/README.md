---
title: OneGrid Azure cost estimator
description: Price a OneGrid deployment by T-shirt size, data volume, HA/DR and backup option, and service choice, from Microsoft's Azure retail price list, with a link to the Azure pricing calculator for every line.
ms.date: 12/04/2026
ms.topic: how-to
---

# OneGrid Azure cost estimator

Part of the [OneGrid landing zone design guide](../../architecture/design-guide.md).

[Estimate the cost of a OneGrid deployment](../cost-estimate.md) |
[Parameter reference](../reference/parameters.md)

The estimator prices every Azure resource OneGrid deploys or consumes, line by line, at Microsoft's
list prices. Pick a T-shirt size, then adjust the data volume, the HA/DR and backup option, and any
service choice. Every line links to the Azure pricing calculator and to the service's official
pricing page, so you can rebuild or share the estimate there.

**Open it:** open [index.html](index.html) in a browser. It's a static page with no build step and
no network calls, so it also works when you open the file from disk. To serve it locally:

```powershell
python -m http.server 8765 --directory docs/deploy/cost-estimator
```

Then browse to `http://localhost:8765`. **Copy share link** puts the whole configuration in the URL.

## Where the prices come from

- **Price list.** [refresh_prices.py](refresh_prices.py) pulls every meter the estimator uses from the
  [Azure Retail Prices API](https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices).
  That's Microsoft's public retail price list, the same one the
  [pricing calculator](https://azure.microsoft.com/pricing/calculator/) and the service pricing pages
  use. It covers:
  - the five regions the template allows (East US, North Central US, West Europe, Canada Central,
    UK South), plus each region's Azure pair for the recovery options;
  - pay-as-you-go and 1- and 3-year reservation prices.

  The result is [prices.js](prices.js). Each line in the estimator records the meter it used.
- **Checked against the calculator** on 12/04/2026, East US. The estimator's tests assert all three:

  | Item | Calculator |
  |---|---|
  | Fabric F2 | $262.80/month |
  | App Service P1v3 Linux | $0.155/hour |
  | NC24ads A100 v4 Linux | $3.673/hour |

- **Not in the API.** Two figures come from the services' official pricing pages instead:
  - the SRE Agent always-on rate: 4 AAU per hour at $0.10/AAU;
  - the Power BI Pro list price ($14 per user per month), which isn't an Azure meter.
- **What these prices are.** They're list prices in USD. EUR, GBP and CAD use the API's own
  conversion. Agreement discounts (EA, MCA, CSP), credits and savings plans aren't applied. Confirm
  actual spend in Cost Management.

Refresh the prices, then the tables on this page:

```powershell
python docs/deploy/cost-estimator/refresh_prices.py
```

```powershell
node docs/deploy/cost-estimator/report.js --write
```

```powershell
node --test docs/deploy/cost-estimator/
```

## How sizing works

The architecture articles give no figures for users, tokens, data volume or capacity units. So each
preset starts from what the repository does state, and shows every other assumption as an editable
field. What the repository states:

- template defaults and the shipped parameter files;
- the deploy wizard's F8 minimum and the F8 the live demo runs on;
- the PI data model: 400 tags at 1 second, and 3.1 B rows taking 60–125 GB;
- the forecast cadence and run length;
- the tiers in the architecture articles.

You set four things independently.

### 1. T-shirt size: users, compute and network

| Size | Maps to | Chat users | Fabric | App Service | Aurora GPU | Network |
|---|---|---:|---|---|---|---|
| **XS** Demo / PoC | `baseline-required` | 10 | F2 (template default) | B1 x1 | none | public |
| **S** Pilot | `baseline-full` | 25 | F8 (wizard minimum) | B1 x1 | 1x A100, always on | public |
| **M** Production | [Enterprise landing zone](../../architecture/enterprise-landing-zone.md), one region | 150 | F32 | P1v3 x2 | 1x A100, always on | private endpoints, App Gateway WAF, Premium registry |
| **L** Enterprise | Enterprise landing zone + [warm standby](../../architecture/multiregion.md) | 400 | F64 | P1v3 x2 + 1 standby | 1x A100 + drill hours | + Front Door Premium |
| **XL** Regulated | [Regulated workload](../../architecture/regulated-workload.md) + active-active | 1,000 | F64 per region | P2v3 x2 per region | 1x A100 per region | both regions |

Every size assumes the following, and you can change all of it:

- **Chat load:** about 8,000 input and 1,000 output tokens per chat (system prompt plus data-agent
  and tool results), with 30% of input served from the prompt cache.
- **Usage:** 10 chats per user per workday (5 for XS) and 22 workdays a month.

### 2. Data volume

Eventhouse storage is calculated as tags × (86,400 ÷ interval) × retention days × 40 bytes per row.
The hot cache is billed again as OneLake cache.

| Volume | Tags × interval | Hot / retained | Rows | Eventhouse | Starting Fabric SKU |
|---|---|---|---:|---:|---|
| Demo seed | 400 × 1 min | 30 / 90 days | ~52 M | ~2 GB | F2 |
| Pilot | 400 × 1 s | 7 / 90 days | 3.1 B | ~124 GB | F8 |
| Regional utility | 5,000 × 1 s | 30 / 365 days | 158 B | ~6.3 TB | F32 |
| Enterprise utility | 50,000 × 5 s | 30 / 730 days | 631 B | ~25 TB | F64 |

Each volume also sets Lakehouse, Blob, GeoCatalog imagery, ingest compute and log volumes. The
estimator warns when the Fabric SKU is below the volume's starting point.

### 3. HA/DR and backup

The options follow the recovery models in [multiregion.md](../../architecture/multiregion.md):

| Option | What's added |
|---|---|
| Single region | LRS storage, single instances. Recover by redeploying from the template. |
| Zone-redundant | ZRS storage, 2+ App Service instances, Blob versioning and soft delete. |
| Cold standby | GRS storage, OneLake BCDR, GeoCatalog BCDR, vaulted Blob backup with cross-region restore, recovery hub. Nothing runs in the recovery region. |
| Warm standby | Cold, plus a running standby app, a paused (or small) recovery capacity, a registry geo-replica, GPU drill hours, private endpoints and a WAF in the recovery region, and Front Door Premium. |
| Active-active | Two running stamps: a second capacity, GPU, forecast job and Eventhouse (dual ingestion), RA-GZRS storage. |

You can also toggle each piece on its own:

- Blob redundancy, versioning overhead, and Azure Backup
- OneLake BCDR and GeoCatalog BCDR
- registry geo-replica
- the recovery capacity, as paused, small or same size

### 4. Service options

| Area | Choices |
|---|---|
| Model | `gpt-5-mini`, `gpt-5.4-nano`, `gpt-5.4-mini`, `gpt-5.4`, `gpt-4o`; Global or Data Zone Standard. The estimator also checks peak tokens per minute against `openAiCapacity`. |
| Fabric | Any F-SKU; hours per month for pause schedules; an existing capacity |
| App Service | Every Linux tier (B1–P3v3; Premium v4 is flagged as needing a template change) and instance count |
| Aurora | A100 x1, x2 or x4; always on or deployed only for forecast windows; job runs per day and minutes per run |
| Container Registry | None (bring your own image), Basic, Standard or Premium |
| Networking | Public or private endpoints plus App Gateway WAF (capacity units, traffic); Front Door Standard or Premium; the AML managed-network firewall |
| Security and monitoring | Defender plans, malware scanning, Application Insights, log retention, Sentinel |
| Add-ons | Foundry IQ manuals (AI Search tier and replicas), Teams bot, SRE Agent, PI and database forwarders |
| Platform share | The hub firewall, VPN gateway, DNS Private Resolver and private DNS zones, at an allocation percentage |
| Purchase model | Pay as you go, or 1- or 3-year reservations (Fabric, GPU, Premium App Service) |
| Currency | USD, EUR, GBP, CAD |

## Priced results

These tables come from the current price list with each size's defaults. Use the estimator to
price your own choices.

<!-- report:start (generated by report.js --write; do not edit) -->

Prices: Azure Retail Prices API, 2026-12-04, USD list, 730-hour month.

### Monthly total by size and region (pay as you go)

| Size | Canada Central | East US | North Central US | UK South | West Europe |
|---|---:|---:|---:|---:|---:|
| **XS** Demo / PoC | $312 | $282 | $283 | $326 | $341 |
| **S** Pilot | $4,481 | $3,820 | $4,362 | $4,674 | $4,868 |
| **M** Production | $9,362 | $8,239 | $8,931 | $9,757 | $10,157 |
| **L** Enterprise | $15,457 | $13,918 | $14,574 | $16,146 | $16,731 |
| **XL** Regulated | $32,636 | $31,172 | $30,882 | $34,025 | $33,506 |

### Breakdown by size, East US

| Category | XS | S | M | L | XL |
|---|---:|---:|---:|---:|---:|
| Fabric | $263 | $1,058 | $4,485 | $8,701 | $18,669 |
| Aurora weather | $0 | $2,690 | $2,736 | $2,774 | $6,231 |
| AI | $4 | $19 | $114 | $304 | $761 |
| App | $12 | $12 | $226 | $354 | $964 |
| GeoCatalog | $1 | $10 | $48 | $78 | $236 |
| Storage | $1 | $6 | $23 | $43 | $169 |
| Network | $0 | $0 | $382 | $1,259 | $1,389 |
| Security and monitoring | $0 | $25 | $224 | $267 | $1,479 |
| Backup and DR | $0 | $0 | $0 | $138 | $1,275 |
| **Monthly, pay as you go** | **$282** | **$3,820** | **$8,239** | **$13,918** | **$31,172** |
| Monthly, 1-year reservations | $175 | $2,465 | $5,528 | $9,459 | $21,507 |
| Annual, pay as you go | $3,382 | $45,837 | $98,869 | $167,015 | $374,066 |

### Breakdown by size, West Europe

| Category | XS | S | M | L | XL |
|---|---:|---:|---:|---:|---:|
| Fabric | $322 | $1,292 | $5,437 | $10,588 | $20,078 |
| Aurora weather | $0 | $3,496 | $3,542 | $3,577 | $6,772 |
| AI | $4 | $19 | $114 | $304 | $761 |
| App | $13 | $13 | $260 | $383 | $1,010 |
| GeoCatalog | $1 | $10 | $48 | $78 | $236 |
| Storage | $1 | $6 | $23 | $40 | $168 |
| Network | $0 | $0 | $461 | $1,311 | $1,442 |
| Security and monitoring | $0 | $32 | $272 | $318 | $1,890 |
| Backup and DR | $0 | $0 | $0 | $131 | $1,149 |
| **Monthly, pay as you go** | **$341** | **$4,868** | **$10,157** | **$16,731** | **$33,506** |
| Monthly, 1-year reservations | $211 | $3,140 | $6,776 | $11,223 | $23,067 |
| Annual, pay as you go | $4,092 | $58,412 | $121,880 | $200,766 | $402,074 |

### What moves the number (M, East US, pay as you go)

| Change from the M defaults | Monthly | Difference |
|---|---:|---:|
| M defaults | $8,239 | - |
| Aurora GPU only for forecast windows (120 h/month) | $5,999 | -$2,241 |
| No Aurora (GPU, job and registry off) | $5,455 | -$2,784 |
| Fabric F64 instead of F32 | $12,444 | +$4,205 |
| Fabric paused outside 12 h x 22 workdays | $5,555 | -$2,684 |
| 1-year reservations | $5,528 | -$2,711 |
| Existing Fabric capacity (brownfield) | $4,034 | -$4,205 |
| Data volume: Enterprise utility | $9,298 | +$1,059 |
| Warm standby in the paired region | $9,413 | +$1,174 |
| Active-active | $18,114 | +$9,875 |
| Model gpt-5.4 instead of gpt-5-mini | $9,102 | +$863 |
| + Foundry IQ, Teams bot, SRE Agent | $8,825 | +$586 |
| + platform hub share (20%) | $8,531 | +$292 |

### Bill of materials, S (Pilot), East US, pay as you go

| Item | Configuration | Quantity | Monthly |
|---|---|---|---:|
| Fabric capacity F8 | F8 (8 CU), pay as you go | 730 h x 8 CU | $1,051 |
| OneLake storage, Lakehouse | Lakehouse Delta tables, seed and curated data | 50 GB | $1 |
| OneLake storage, Eventhouse (PI events) | 400 tags every 1 s, 90 days retained, 40 B/row | 124.4 GB (3.11 B rows) | $3 |
| OneLake cache, Eventhouse hot cache | 7 days hot | 9.7 GB | $2 |
| gpt-5-mini input tokens | Global Standard, 25 users x 10 chats/day x 22 days | 30.8 M tokens | $8 |
| gpt-5-mini output tokens | 1,000 tokens per chat | 5.5 M tokens | $11 |
| Aurora GPU endpoint | 1x A100 80 GB (template default), managed online endpoint, pay as you go | 730 h x 1 instance(s) | $2,681 |
| Forecast job (Container Apps job) | 4 runs/day x 20 min, 2 vCPU / 4 GiB | 292,000 vCPU-s, 584,000 GiB-s | $3 |
| Container Registry Basic (pipeline image) | Basic, 10 GB included | 30.4 days | $5 |
| App Service plan B1 | Linux, Always On, pay as you go | 1 x 730 h | $12 |
| GeoCatalog storage | Imagery and STAC assets | 200 GB | $6 |
| GeoCatalog data operations | ~2,000 tile and API calls per user per workday | 110 x 10k ops | $1 |
| GeoCatalog ingest and transform | New imagery ingested each month | 40 vCPU-h | $2 |
| GeoCatalog bandwidth | Tiles served to browsers (30% of app egress) | 15 GB | $1 |
| Sample storage account (Blob, hot LRS) | Model outputs, Aurora channel, app package, uploads | 100 GB | $2 |
| Blob transactions | Writes from the forecast job and uploads, reads from the app and OneLake shortcut | 71 x 10k writes, 145 x 10k reads | $4 |
| Log Analytics ingestion (Analytics logs) | Job logs, App Insights, diagnostics; first 5 GB/month free per billing account | 15.7 GB/month | $25 |
| **Total** | | | **$3,820** |

### Bill of materials, M (Production), East US, pay as you go

| Item | Configuration | Quantity | Monthly |
|---|---|---|---:|
| Fabric capacity F32 | F32 (32 CU), pay as you go | 730 h x 32 CU | $4,205 |
| OneLake storage, Lakehouse | Lakehouse Delta tables, seed and curated data | 500 GB | $13 |
| OneLake storage, Eventhouse (PI events) | 5,000 tags every 1 s, 365 days retained, 40 B/row | 6,307.2 GB (157.68 B rows) | $164 |
| OneLake cache, Eventhouse hot cache | 30 days hot | 518.4 GB | $104 |
| gpt-5-mini input tokens | Global Standard, 150 users x 10 chats/day x 22 days | 184.8 M tokens | $46 |
| gpt-5-mini cached input tokens | 30% of input served from the prompt cache | 79.2 M tokens | $2 |
| gpt-5-mini output tokens | 1,000 tokens per chat | 33 M tokens | $66 |
| Aurora GPU endpoint | 1x A100 80 GB (template default), managed online endpoint, pay as you go | 730 h x 1 instance(s) | $2,681 |
| Forecast job (Container Apps job) | 4 runs/day x 20 min, 2 vCPU / 4 GiB | 292,000 vCPU-s, 584,000 GiB-s | $3 |
| Container Registry Premium (pipeline image) | Premium: private endpoint and geo-replication, 500 GB included | 30.4 days | $51 |
| App Service plan P1v3 | Linux, Always On, pay as you go | 2 x 730 h | $226 |
| GeoCatalog storage | Imagery and STAC assets | 1,000 GB | $30 |
| GeoCatalog data operations | ~2,000 tile and API calls per user per workday | 660 x 10k ops | $5 |
| GeoCatalog ingest and transform | New imagery ingested each month | 200 vCPU-h | $10 |
| GeoCatalog bandwidth | Tiles served to browsers (30% of app egress) | 60 GB | $3 |
| Sample storage account (Blob, hot ZRS) | Model outputs, Aurora channel, app package, uploads; +20% for versions and soft delete | 600 GB | $16 |
| Blob transactions | Writes from the forecast job and uploads, reads from the app and OneLake shortcut | 71 x 10k writes, 770 x 10k reads | $8 |
| Log Analytics ingestion (Analytics logs) | Job logs, App Insights, diagnostics; first 5 GB/month free per billing account | 68.8 GB/month | $147 |
| Log Analytics retention beyond 31 days | 90 days (evidence and audit) | 133.5 GB retained | $13 |
| Defender for App Service | Per App Service instance | 2 x 730 h | $29 |
| Defender for Storage | Per storage account (includes 73M transactions) | 2 accounts | $20 |
| Defender for Resource Manager | Per subscription | 1 subscription | $5 |
| Defender CSPM | Per billable resource (storage accounts) | 2 resources | $10 |
| Internet egress from the region | App and API responses; first 100 GB/month free | 200 GB | $8 |
| Private endpoints | App Service, Blob, Foundry, Fabric tenant, AML workspace, Container Registry, Key Vault + 4 AML managed endpoints | 11 x 730 h + 300 GB | $86 |
| Application Gateway WAF v2 | Private ingress with WAF, 2 capacity units average | 730 h | $284 |
| VNet peering to the hub | Egress and hybrid traffic through the connectivity hub | 200 GB each way | $4 |
| **Total** | | | **$8,239** |


<!-- report:end -->

## What the repository review changed in the estimate

- **F2 is too small for the full solution.** The template defaults to F2, but the deploy wizard
  requires at least F8 and the live demo runs on F8. The XS size keeps F2 only for a minimal demo.
- **The Aurora GPU dominates S and M.** It's a single A100 running around the clock: about $2,700 a
  month in East US and $3,500 in West Europe. A managed online endpoint can't scale to zero. Forecast
  runs take 10–20 minutes, and the GPU is only called when there's an active storm. If you deploy
  the GPU only for forecast windows (or delete it outside storm season), the bill drops by about
  $2,200 a month.
- **Model quota, not price, is the limit.** From M upward, peak demand exceeds the template's
  `openAiCapacity` of 10 (10,000 tokens per minute). Raising the quota doesn't change the
  per-token price.
- **Eventhouse hot cache policy.** The repo's `schema.kql` sets the database hot cache to 365,000
  days. Above the demo volume, all of that data would be billed as OneLake cache; the estimate uses
  the PiEvents table policy (30 days hot) instead.
- **A second Foundry account appears only in one case:** when you deploy the app without the AI
  agent component. It's billed per token, so it adds no fixed cost. Select the AI agent component
  so the app reuses one account.
- **Teams bot.** The bolt-on runs a container with at least one replica (always on), plus its own
  Basic registry.
- **Not included:**
  - Entra ID P1/P2 licences
  - ExpressRoute circuits
  - support plans
  - Azure Maps (optional; not provisioned)
  - Defender for AI services (billed per token)
  - on-premises PI forwarder hosts
  - commercial Open-Meteo use (the free tier is non-commercial)

## Files

| File | Purpose |
|---|---|
| [index.html](index.html) | The estimator |
| [estimator.js](estimator.js) | Pricing engine, presets and assumptions, shared by the page, the tests and the report |
| [prices.js](prices.js) | Generated price list (do not edit) |
| [refresh_prices.py](refresh_prices.py) | Regenerates `prices.js` from the Azure Retail Prices API |
| [report.js](report.js) | Regenerates the tables on this page |
| [estimator.test.js](estimator.test.js) | Engine and price-list tests, including the calculator checks |
