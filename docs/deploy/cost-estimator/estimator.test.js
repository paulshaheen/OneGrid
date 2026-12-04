// Tests for the OneGrid cost estimator engine and price book.
// Run: node --test docs/deploy/cost-estimator/
'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const E = require('./estimator.js');
const P = require('./prices.js');

const PRIMARY = Object.keys(P.regions).filter((r) => P.regions[r].primary);
const near = (a, b, tol = 0.02) => assert.ok(Math.abs(a - b) <= tol, `${a} != ${b}`);
const line = (est, re) => est.lines.find((l) => re.test(l.item));

test('every size prices in every template region with no missing meters', () => {
  for (const region of PRIMARY) {
    for (const s of E.SIZES) {
      const est = E.estimate(E.configFor(s.id, { region, secondaryRegion: region }), P);
      assert.ok(Number.isFinite(est.monthly) && est.monthly > 0, `${s.id} ${region}`);
      const missing = est.warnings.filter((w) => /No list price/.test(w));
      assert.deepEqual(missing, [], `${s.id} ${region}`);
    }
  }
});

test('sizes are ordered XS < S < M < L < XL', () => {
  for (const region of PRIMARY) {
    const totals = E.SIZES.map((s) => E.estimate(E.configFor(s.id, { region }), P).monthly);
    for (let i = 1; i < totals.length; i++) assert.ok(totals[i] > totals[i - 1], `${region}: ${totals}`);
  }
});

test('Fabric F2 matches the pricing calculator (East US, 730 h, pay as you go = 262.80)', () => {
  const est = E.estimate(E.configFor('XS', { region: 'eastus' }), P);
  near(line(est, /^Fabric capacity F2$/).monthly, 262.8);
});

test('Aurora A100 is the VM hourly rate x 730 (calculator: 3.673/h in East US)', () => {
  const est = E.estimate(E.configFor('S', { region: 'eastus' }), P);
  const rate = P.regions.eastus.items['vm.NC24ads_A100_v4'].price;
  near(line(est, /^Aurora GPU endpoint$/).monthly, Math.round(rate * 730 * 100) / 100);
});

test('App Service P1v3 Linux matches the calculator rate (0.155/h in East US)', () => {
  assert.equal(P.regions.eastus.items['app.P1v3'].price, 0.155);
  const est = E.estimate(E.configFor('M', { region: 'eastus' }), P);
  near(line(est, /^App Service plan P1v3$/).monthly, 2 * 730 * 0.155);
});

test('reservations lower Fabric, GPU and Premium App Service cost', () => {
  const payg = E.estimate(E.configFor('M', { region: 'westeurope' }), P);
  const r1 = E.estimate(E.configFor('M', { region: 'westeurope', purchase: '1y' }), P);
  for (const re of [/^Fabric capacity F32/, /^Aurora GPU endpoint$/, /^App Service plan P1v3$/]) {
    assert.ok(line(r1, re).monthly < line(payg, re).monthly, String(re));
  }
});

test('currency conversion scales every line by the API factor', () => {
  const usd = E.estimate(E.configFor('M', { region: 'uksouth' }), P);
  const gbp = E.estimate(E.configFor('M', { region: 'uksouth', currency: 'GBP' }), P);
  near(gbp.monthly, usd.monthly * P.fx.GBP, usd.lines.length * 0.01);
});

test('Eventhouse volume follows tags x rate x retention x row size', () => {
  const cfg = E.configFor('S');
  const d = E.derived(cfg);
  near(d.eventhouseGB, 400 * 86400 * 90 * 40 / 1e9, 1e-6);
});

test('active-active duplicates the GPU and the capacity; warm standby does not', () => {
  const active = E.estimate(E.configFor('XL', { region: 'eastus' }), P);
  assert.ok(line(active, /^Aurora GPU endpoint \(recovery region\)$/));
  assert.ok(line(active, /^Fabric capacity F64 \(recovery region\)$/));
  const warm = E.estimate(E.configFor('L', { region: 'eastus' }), P);
  assert.equal(line(warm, /^Aurora GPU endpoint \(recovery region\)$/), undefined);
  assert.equal(line(warm, /^Fabric capacity \(recovery region, paused\)$/).monthly, 0);
});

test('every Azure line links to the calculator and an official pricing page', () => {
  const cfg = E.configFor('XL', { region: 'eastus' });
  Object.assign(cfg.addons, { foundryIQ: true, teamsBot: true, sreAgent: true, dataPlane: true });
  cfg.platform.include = true;
  cfg.licensing.pbiProUsers = 5;
  const est = E.estimate(cfg, P);
  for (const l of est.lines) {
    assert.ok(l.pageUrl && l.pageUrl.startsWith('https://'), l.item);
    if (l.cat !== 'licensing') assert.ok(l.calcUrl && l.calcUrl.startsWith(E.CALC), l.item);
  }
});

test('existing capacity adds no Fabric capacity charge', () => {
  const est = E.estimate(E.configFor('M', { region: 'eastus', 'fabric.mode': 'existing' }), P);
  assert.equal(line(est, /^Fabric capacity \(existing\)$/).monthly, 0);
});

test('price book covers every template region for the meters the estimator needs', () => {
  const need = ['fabric.cu_hour', 'onelake.hot', 'onelake.cache', 'app.B1', 'app.P1v3', 'vm.NC24ads_A100_v4',
    'aca.vcpu_s', 'acr.basic_day', 'blob.hot.LRS', 'blob.hot.GRS', 'la.ingest_gb', 'pcp.storage_gb', 'aoai.gpt-5-mini.gl.in'];
  for (const region of PRIMARY) for (const k of need) assert.ok(P.regions[region].items[k], `${region} ${k}`);
});
