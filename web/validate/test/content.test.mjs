// What tools/build-content.py makes of the handbook's sources.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";

const content = JSON.parse(readFileSync(new URL("../public/content.json", import.meta.url)));
const T = (id) => content.tests.find((t) => t.id === id);
const handbookTests = readdirSync(new URL("../../../docs/validation/handbook/tests/", import.meta.url)).filter((f) => f.endsWith(".md"));

test("every handbook test page is on the site", () => {
  assert.equal(content.tests.length, handbookTests.length);
  assert.equal(new Set(content.tests.map((t) => t.id)).size, content.tests.length);
});

test("every controller has exactly one test, and only Avid Mach4 is marked verified", () => {
  for (const c of content.controllers) assert.equal(T(c.test).controller, c.id);
  assert.deepEqual(content.controllers.filter((c) => c.verified).map((c) => c.id), ["avid-mach4"]);
});

test("every test has content for each of its levels, criteria and a failure section", () => {
  for (const t of content.tests) {
    assert.deepEqual(Object.keys(t.perLevel).map(Number), t.levels, t.id);
    assert.ok(t.criteria.length > 0, `${t.id} has pass criteria`);
    assert.ok(t.failureHtml.length > 0, `${t.id} has a failure section`);
  }
});

test("steps go with the levels they name", () => {
  const prf = T("VH-PRF-01");
  assert.match(prf.perLevel["2"].map((p) => p.html).join(), /foam/);
  assert.match(prf.perLevel["3"].map((p) => p.html).join(), /cut it/i);
  assert.ok(!prf.perLevel["2"].map((p) => p.html).join().includes("Measure before and after"));
  // Setup goes with the first level that moves the machine, not with reading the file.
  assert.equal(prf.perLevel["1"][0].kind, "setup");
  assert.ok(!prf.perLevel["0"].some((p) => p.kind === "setup"));
  // Numbering is kept when a list is split.
  assert.match(prf.perLevel["3"].find((p) => p.kind === "step").html, /<ol start="3">/);
});

test("controller tests carry the common procedure, split by level, and its measurements", () => {
  const ctl = T("VH-CTL-02");
  assert.match(ctl.perLevel["3"].filter((p) => p.kind === "common").map((p) => p.html).join(), /40 mm square/);
  assert.ok(!ctl.perLevel["0"].filter((p) => p.kind === "common").map((p) => p.html).join().includes("40 mm square"));
  assert.ok(ctl.criteria.some((c) => c.source === "common" && /Groove depth/.test(c.check)));
});

test("the safety page has its checklist, and the rotary family its warning", () => {
  assert.ok(content.safety.checklist.length >= 8);
  assert.ok(content.safety.checklist.some((c) => /Air cut first/.test(c)));
  const rot = content.families.find((f) => f.family === "rotary");
  assert.deepEqual(rot.requires, ["rotary"]);
  assert.match(rot.warnings.join(), /VH-ROT-01/);
});

test("the four levels and the tolerances come from the handbook", () => {
  assert.deepEqual(Object.keys(content.levels), ["0", "1", "2", "3"]);
  assert.match(content.tolerances, /±0.005 in/);
});
