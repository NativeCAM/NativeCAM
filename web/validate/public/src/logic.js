// logic.js: the validate site's rules, with no DOM and no network, so the
// tests (test/logic.test.mjs) and the Pages Functions can use them too.
//
// A profile says what the machine is and what the user wants to validate. The
// content (content.json, from tools/build-content.py) holds the handbook's tests.
// Progress records, per test and level, what the user marked.
//
// SPDX-License-Identifier: GPL-3.0-or-later

// Families every user runs, whatever they pick.
export const REQUIRED_FAMILIES = ["controller", "basics"];

// Levels a user may skip. The handbook makes Level 2 (a shallow cut in foam or
// MDF) the gentle step before a full cut; some pages call it optional.
export const SKIPPABLE_LEVELS = [2];

export const LEVEL_NAMES = { 0: "Read the file", 1: "Air cut", 2: "Shallow cut", 3: "Full cut" };

export const TOOL_CHANGES = [
  { id: "m6-touch-plate", label: "Manual change with an M6 macro and touch plate" },
  { id: "pause", label: "A pause (M0/M00) at each change" },
  { id: "file-per-tool", label: "One file per tool" },
  { id: "atc", label: "Automatic tool changer (ATC)" },
  { id: "other", label: "Other" },
];

export function emptyProfile() {
  return {
    machine: "", controller: "", controllerVersion: "", sender: "", units: "inch",
    toolChange: "m6-touch-plate", spindle: "", travel: { x: "", y: "", z: "", unit: "in" },
    rotary: { type: "none", mount: "along-x" }, formBits: false, families: null, nativecamBuild: "",
  };
}

export function emptyProgress() {
  return { version: 1, safetyAck: null, current: null, tests: {} };
}

export function controllerById(controllers, id) {
  return controllers.find((c) => c.id === id) || null;
}

// What the machine can do, as the feature names test pages `require`.
export function capabilities(profile, controllers) {
  const caps = new Set();
  if (profile.formBits) caps.add("form-bits");
  const ctl = controllerById(controllers, profile.controller);
  const type = profile.rotary?.type || "none";
  if (type === "none" || !ctl) return caps;
  if (ctl.indexed === "no") return caps; // the post can't write a rotary job at all
  caps.add("rotary");
  if (type === "driven" && ctl.indexed === "yes") {
    caps.add("rotary-driven");
    if (ctl.g93) caps.add("g93");
  }
  if (type === "hand" || (type === "driven" && ctl.indexed === "hand")) caps.add("rotary-hand");
  return caps;
}

// Families the user can pick from: those whose own requirements the machine meets.
export function availableFamilies(content, profile) {
  const caps = capabilities(profile, content.controllers);
  return content.families.filter((f) => (f.requires || []).every((r) => caps.has(r)));
}

export function chosenFamilies(content, profile) {
  const avail = availableFamilies(content, profile).map((f) => f.family);
  const picked = profile.families == null ? avail : profile.families;
  return avail.filter((f) => REQUIRED_FAMILIES.includes(f) || picked.includes(f));
}

// Why a test doesn't apply, or null when it does.
export function whyNotApplicable(test, content, profile) {
  if (test.controller && test.controller !== profile.controller) return "for another controller";
  const fam = content.families.find((f) => f.family === test.family);
  const caps = capabilities(profile, content.controllers);
  const missing = [...(fam?.requires || []), ...(test.requires || [])].filter((r) => !caps.has(r));
  if (missing.length) return `needs ${missing.join(", ")}`;
  if (!chosenFamilies(content, profile).includes(test.family)) return "family not chosen";
  return null;
}

// The tests that apply, in the handbook's order: by family page, then by file.
export function applicableTests(content, profile) {
  if (!profile?.controller) return [];
  const famOrder = content.families.map((f) => f.family);
  return content.tests
    .map((t, i) => ({ t, i }))
    .filter(({ t }) => whyNotApplicable(t, content, profile) === null)
    .sort((a, b) => famOrder.indexOf(a.t.family) - famOrder.indexOf(b.t.family) || a.i - b.i)
    .map(({ t }) => t);
}

// Warnings about the profile itself.
export function profileNotes(profile, controllers) {
  const notes = [];
  const ctl = controllerById(controllers, profile.controller);
  if (!ctl) return notes;
  if (!ctl.verified) {
    notes.push(`${ctl.label} output hasn't run on a real machine yet: only Avid Mach4's has. Treat every file as unverified, and your results as the first.`);
  }
  const r = profile.rotary || {};
  if (r.type !== "none" && ctl.indexed === "no") {
    notes.push(`NativeCAM's ${ctl.label} post can't write rotary jobs, so the rotary tests are left out.`);
  } else if (r.type === "driven" && ctl.indexed === "hand") {
    notes.push(`NativeCAM's ${ctl.label} post can't drive the A axis: rotary jobs stop for you to turn the blank by hand. Only the turned-by-hand rotary test applies.`);
  }
  if (r.type !== "none" && r.mount === "along-y" && ctl.alongY !== "yes") {
    notes.push(`An axis along Y is supported for Avid Mach4, LinuxCNC and grblHAL only; with ${ctl.label} it's ${ctl.alongY === "hand" ? "turned by hand" : "not supported"}.`);
  }
  if (profile.toolChange === "atc") {
    notes.push("The handbook has no tool-changer test yet. The tests assume you change bits by hand and re-zero Z: say in each report how your changer behaved.");
  }
  return notes;
}

// ------------------------------------------------------------------ progress

function entry(progress, id) {
  return progress?.tests?.[id] || { levels: {} };
}

function levelDone(test, e, level) {
  const r = e.levels?.[level]?.result;
  return r === "pass" || (r === "skipped" && SKIPPABLE_LEVELS.includes(level));
}

export function canSkipLevel(test, level) {
  return SKIPPABLE_LEVELS.includes(level) && test.levels.includes(level) && test.levels.at(-1) !== level;
}

// The level to work on next (the first not done), or null when all are.
export function currentLevel(test, progress) {
  const e = entry(progress, test.id);
  return test.levels.find((l) => !levelDone(test, e, l)) ?? null;
}

// Levels the user may see: every level done, and the current one.
export function unlockedLevels(test, progress) {
  const cur = currentLevel(test, progress);
  return cur === null ? [...test.levels] : test.levels.filter((l) => l <= cur);
}

export function testStatus(test, progress) {
  const e = entry(progress, test.id);
  if (e.skipped) return "skipped";
  const results = test.levels.map((l) => e.levels?.[l]?.result);
  if (results.includes("fail")) {
    const cur = currentLevel(test, progress);
    if (cur !== null && e.levels?.[cur]?.result === "fail") return "failed";
  }
  if (currentLevel(test, progress) === null) return "passed";
  return results.some(Boolean) ? "in-progress" : "not-started";
}

export function isFinished(test, progress) {
  return ["passed", "failed", "skipped"].includes(testStatus(test, progress));
}

// Records a level's result. Returns a new progress object.
export function markLevel(progress, test, level, result, reportId = null, now = new Date().toISOString()) {
  if (!test.levels.includes(level)) throw new Error(`${test.id} has no Level ${level}`);
  if (!["pass", "fail", "skipped"].includes(result)) throw new Error(`unknown result ${result}`);
  if (result === "skipped" && !canSkipLevel(test, level)) throw new Error(`Level ${level} of ${test.id} can't be skipped`);
  if (!unlockedLevels(test, progress).includes(level)) throw new Error(`Level ${level} of ${test.id} is still locked`);
  const p = structuredClone(progress || emptyProgress());
  const e = p.tests[test.id] || { levels: {} };
  e.levels = { ...e.levels, [level]: { result, at: now, ...(reportId ? { reportId } : {}) } };
  // A changed result at a lower level makes later levels' marks stale.
  for (const l of test.levels) if (l > level && result !== "pass" && result !== "skipped") delete e.levels[l];
  delete e.skipped;
  p.tests[test.id] = e;
  p.current = test.id;
  return p;
}

export function skipTest(progress, test, reason = "", now = new Date().toISOString()) {
  const p = structuredClone(progress || emptyProgress());
  const e = p.tests[test.id] || { levels: {} };
  e.skipped = { at: now, reason: String(reason).slice(0, 200) };
  p.tests[test.id] = e;
  return p;
}

export function resetTest(progress, test) {
  const p = structuredClone(progress || emptyProgress());
  delete p.tests[test.id];
  return p;
}

// Where to resume: the last test worked on if it isn't finished, else the
// first unfinished test in order, else null.
export function resumeTest(tests, progress) {
  const cur = tests.find((t) => t.id === progress?.current);
  if (cur && !isFinished(cur, progress)) return cur;
  return tests.find((t) => !isFinished(t, progress)) || null;
}

export function nextTestAfter(tests, test, progress) {
  const i = tests.findIndex((t) => t.id === test.id);
  return tests.slice(i + 1).find((t) => !isFinished(t, progress)) || tests.find((t) => !isFinished(t, progress)) || null;
}

export function overallProgress(tests, progress) {
  const out = { total: tests.length, passed: 0, failed: 0, skipped: 0, inProgress: 0, notStarted: 0, levelsDone: 0, levelsTotal: 0 };
  for (const t of tests) {
    const s = testStatus(t, progress);
    out[{ passed: "passed", failed: "failed", skipped: "skipped", "in-progress": "inProgress", "not-started": "notStarted" }[s]]++;
    const e = entry(progress, t.id);
    out.levelsTotal += t.levels.length;
    out.levelsDone += e.skipped ? t.levels.length : t.levels.filter((l) => levelDone(t, e, l)).length;
  }
  out.percent = out.levelsTotal ? Math.round((100 * out.levelsDone) / out.levelsTotal) : 0;
  return out;
}

// A level that moves the machine needs the safety rules read first.
export function needsSafety(level, progress) {
  return level >= 1 && !progress?.safetyAck;
}

// Tests to pass before this one: the controller test before anything that cuts,
// and those a page's status names ("Needs VH-ROT-01 and VH-ROT-02 to pass first").
export function prerequisites(test, tests) {
  const ids = new Set();
  const ctl = tests.find((t) => t.family === "controller");
  if (ctl && test.family !== "controller") ids.add(ctl.id);
  const m = /Needs (.*?) to pass first/.exec(test.status || "");
  if (m) for (const id of m[1].match(/VH-[A-Z0-9]+-\d\d/g) || []) ids.add(id);
  ids.delete(test.id);
  return tests.filter((t) => ids.has(t.id));
}

export function unmetPrerequisites(test, tests, progress) {
  return prerequisites(test, tests).filter((t) => testStatus(t, progress) !== "passed");
}
