// Filtering and progress rules, on the real handbook content (npm test builds it).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import * as L from "../public/src/logic.js";

const content = JSON.parse(readFileSync(new URL("../public/content.json", import.meta.url)));
const ids = (tests) => tests.map((t) => t.id);
const profile = (over = {}) => ({ ...L.emptyProfile(), controller: "avid-mach4", ...over, rotary: { type: "none", mount: "along-x", ...(over.rotary || {}) } });
const T = (id) => content.tests.find((t) => t.id === id);

test("no controller, no tests", () => {
  assert.deepEqual(L.applicableTests(content, L.emptyProfile()), []);
});

test("only the matching controller test appears, first", () => {
  for (const c of content.controllers) {
    const got = ids(L.applicableTests(content, profile({ controller: c.id })));
    const ctl = got.filter((id) => id.startsWith("VH-CTL-"));
    assert.deepEqual(ctl, [c.test], c.id);
    assert.equal(got[0], c.test, `${c.id}: controller test comes first`);
  }
});

test("basics always follow the controller test, in order", () => {
  const got = ids(L.applicableTests(content, profile({ families: [] })));
  assert.deepEqual(got, ["VH-CTL-01", "VH-BAS-01", "VH-BAS-02", "VH-BAS-03"]);
});

test("no rotary: no rotary family and no wrapped restart", () => {
  const got = ids(L.applicableTests(content, profile()));
  assert.ok(!got.some((id) => id.startsWith("VH-ROT-")));
  assert.ok(!got.includes("VH-RST-04"));
  assert.ok(got.includes("VH-RST-01"));
});

test("a driven rotary on Avid Mach4 gets every rotary test but turned-by-hand", () => {
  const got = ids(L.applicableTests(content, profile({ rotary: { type: "driven" } })));
  assert.deepEqual(got.filter((id) => id.startsWith("VH-ROT-")), ["VH-ROT-01", "VH-ROT-02", "VH-ROT-03", "VH-ROT-05", "VH-ROT-06", "VH-ROT-07"]);
  assert.ok(got.includes("VH-RST-04"));
});

test("Centroid and Buildbotics index but don't run G93", () => {
  for (const controller of ["centroid", "buildbotics"]) {
    const got = ids(L.applicableTests(content, profile({ controller, rotary: { type: "driven" } })));
    assert.deepEqual(got.filter((id) => id.startsWith("VH-ROT-")), ["VH-ROT-01", "VH-ROT-03"], controller);
    assert.ok(!got.includes("VH-RST-04"));
  }
});

test("Grbl with a rotary only turns it by hand", () => {
  for (const type of ["driven", "hand"]) {
    const got = ids(L.applicableTests(content, profile({ controller: "grbl", rotary: { type } })));
    assert.deepEqual(got.filter((id) => id.startsWith("VH-ROT-")), ["VH-ROT-04"], type);
  }
});

test("ShopBot and RichAuto never see rotary tests", () => {
  for (const controller of ["shopbot", "richauto"]) {
    for (const type of ["driven", "hand"]) {
      const got = ids(L.applicableTests(content, profile({ controller, rotary: { type } })));
      assert.ok(!got.some((id) => id.startsWith("VH-ROT-")), `${controller} ${type}`);
    }
  }
});

test("the edge-profile test needs form bits", () => {
  assert.ok(!ids(L.applicableTests(content, profile())).includes("VH-SHP-02"));
  assert.ok(ids(L.applicableTests(content, profile({ formBits: true }))).includes("VH-SHP-02"));
});

test("unchosen families are left out, with a reason", () => {
  const p = profile({ families: ["twohalfd"] });
  const got = ids(L.applicableTests(content, p));
  assert.ok(got.includes("VH-PRF-01"));
  assert.ok(!got.includes("VH-3D-01"));
  assert.equal(L.whyNotApplicable(T("VH-3D-01"), content, p), "family not chosen");
  assert.equal(L.whyNotApplicable(T("VH-CTL-02"), content, p), "for another controller");
  assert.match(L.whyNotApplicable(T("VH-ROT-01"), content, p), /needs rotary/);
});

test("the rotary family can only be picked with a rotary", () => {
  const fams = (p) => L.availableFamilies(content, p).map((f) => f.family);
  assert.ok(!fams(profile()).includes("rotary"));
  assert.ok(fams(profile({ rotary: { type: "driven" } })).includes("rotary"));
});

test("profile notes say what's unverified and what doesn't fit", () => {
  assert.equal(L.profileNotes(profile(), content.controllers).length, 0);
  assert.match(L.profileNotes(profile({ controller: "linuxcnc" }), content.controllers)[0], /hasn't run on a real machine/);
  const y = L.profileNotes(profile({ controller: "centroid", rotary: { type: "driven", mount: "along-y" } }), content.controllers);
  assert.ok(y.some((n) => /along Y/.test(n)));
  assert.ok(L.profileNotes(profile({ toolChange: "atc" }), content.controllers).some((n) => /tool-changer/.test(n)));
});

// ------------------------------------------------------------------ progress

test("levels unlock one at a time", () => {
  const t = T("VH-PRF-01"); // 0, 1, 2, 3
  let p = L.emptyProgress();
  assert.deepEqual(L.unlockedLevels(t, p), [0]);
  assert.throws(() => L.markLevel(p, t, 1, "pass"), /locked/);
  p = L.markLevel(p, t, 0, "pass");
  assert.deepEqual(L.unlockedLevels(t, p), [0, 1]);
  assert.equal(L.currentLevel(t, p), 1);
  assert.equal(L.testStatus(t, p), "in-progress");
});

test("a failed level stays current and locks the rest", () => {
  const t = T("VH-PRF-01");
  let p = L.markLevel(L.emptyProgress(), t, 0, "pass");
  p = L.markLevel(p, t, 1, "fail");
  assert.equal(L.currentLevel(t, p), 1);
  assert.deepEqual(L.unlockedLevels(t, p), [0, 1]);
  assert.equal(L.testStatus(t, p), "failed");
  p = L.markLevel(p, t, 1, "pass"); // fixed and re-run
  assert.equal(L.testStatus(t, p), "in-progress");
  assert.equal(L.currentLevel(t, p), 2);
});

test("only Level 2 can be skipped, and not when it's the last level", () => {
  const prf = T("VH-PRF-01");
  assert.ok(L.canSkipLevel(prf, 2));
  assert.ok(!L.canSkipLevel(prf, 1));
  assert.ok(!L.canSkipLevel(prf, 3));
  assert.ok(!L.canSkipLevel(T("VH-RST-02"), 3));
  let p = L.markLevel(L.emptyProgress(), prf, 0, "pass");
  p = L.markLevel(p, prf, 1, "pass");
  assert.throws(() => L.markLevel(p, prf, 1, "skipped"), /can't be skipped/);
  p = L.markLevel(p, prf, 2, "skipped");
  assert.equal(L.currentLevel(prf, p), 3);
  p = L.markLevel(p, prf, 3, "pass");
  assert.equal(L.testStatus(prf, p), "passed");
});

test("re-failing a lower level clears the marks above it", () => {
  const t = T("VH-CTL-01"); // 0, 1, 3
  let p = L.markLevel(L.emptyProgress(), t, 0, "pass");
  p = L.markLevel(p, t, 1, "pass");
  p = L.markLevel(p, t, 3, "pass");
  p = L.markLevel(p, t, 1, "fail");
  assert.equal(p.tests[t.id].levels[3], undefined);
  assert.equal(L.testStatus(t, p), "failed");
});

test("marking doesn't change the progress it was given", () => {
  const t = T("VH-BAS-01");
  const p = L.emptyProgress();
  const q = L.markLevel(p, t, 0, "pass", "r1", "2026-01-01T00:00:00Z");
  assert.deepEqual(p.tests, {});
  assert.deepEqual(q.tests["VH-BAS-01"].levels[0], { result: "pass", at: "2026-01-01T00:00:00Z", reportId: "r1" });
  assert.equal(q.current, "VH-BAS-01");
});

test("resume returns to the last unfinished test, else the first unfinished", () => {
  const tests = L.applicableTests(content, profile());
  let p = L.emptyProgress();
  assert.equal(L.resumeTest(tests, p).id, "VH-CTL-01");
  p = L.markLevel(p, T("VH-PRF-01"), 0, "pass");
  assert.equal(L.resumeTest(tests, p).id, "VH-PRF-01");
  p = L.skipTest(p, T("VH-PRF-01"), "no MDF");
  assert.equal(L.resumeTest(tests, p).id, "VH-CTL-01");
  assert.equal(L.testStatus(T("VH-PRF-01"), p), "skipped");
  const all = tests.reduce((acc, t) => L.skipTest(acc, t), p);
  assert.equal(L.resumeTest(tests, all), null);
});

test("resume survives a JSON round trip (as stored)", () => {
  const tests = L.applicableTests(content, profile());
  const p = JSON.parse(JSON.stringify(L.markLevel(L.emptyProgress(), T("VH-DRL-01"), 0, "pass")));
  assert.equal(L.resumeTest(tests, p).id, "VH-DRL-01");
  assert.equal(L.currentLevel(T("VH-DRL-01"), p), 1);
});

test("overall progress counts levels, with skipped tests as done", () => {
  const tests = [T("VH-CTL-01"), T("VH-BAS-01"), T("VH-PRF-01")]; // 3 + 1 + 4 levels
  let p = L.markLevel(L.emptyProgress(), T("VH-BAS-01"), 0, "pass");
  p = L.markLevel(p, T("VH-CTL-01"), 0, "fail");
  p = L.skipTest(p, T("VH-PRF-01"));
  const o = L.overallProgress(tests, p);
  assert.deepEqual({ ...o }, { total: 3, passed: 1, failed: 1, skipped: 1, inProgress: 0, notStarted: 0, levelsDone: 5, levelsTotal: 8, percent: 63 });
});

test("safety comes before the first level that moves the machine", () => {
  assert.equal(L.needsSafety(0, L.emptyProgress()), false);
  assert.equal(L.needsSafety(1, L.emptyProgress()), true);
  assert.equal(L.needsSafety(3, { ...L.emptyProgress(), safetyAck: "2026-01-01" }), false);
});

test("prerequisites: the controller test, and those a page's status names", () => {
  const tests = L.applicableTests(content, profile({ rotary: { type: "driven" } }));
  assert.deepEqual(ids(L.prerequisites(T("VH-PRF-01"), tests)), ["VH-CTL-01"]);
  assert.deepEqual(ids(L.prerequisites(T("VH-ROT-05"), tests)), ["VH-CTL-01", "VH-ROT-01", "VH-ROT-02"]);
  assert.deepEqual(ids(L.prerequisites(T("VH-CTL-01"), tests)), []);
  let p = L.emptyProgress();
  for (const l of T("VH-CTL-01").levels) p = L.markLevel(p, T("VH-CTL-01"), l, "pass");
  assert.deepEqual(ids(L.unmetPrerequisites(T("VH-ROT-05"), tests, p)), ["VH-ROT-01", "VH-ROT-02"]);
});
