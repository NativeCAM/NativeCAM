// app.js: the validate site's page. Routes (#/…), state, and views.
// The rules live in logic.js and report.js; this file only draws and saves.
//
// Handbook HTML in content.json is built from the repository's own pages and
// is inserted as HTML. Anything a user typed is inserted as text.
//
// SPDX-License-Identifier: GPL-3.0-or-later

import * as L from "./logic.js";
import { LIMITS, photoProblem, validateReport } from "./report.js";

const app = document.getElementById("app");
const dialog = document.getElementById("dialog");
const S = { content: null, profile: null, progress: L.emptyProgress(), token: null, sync: "local", savedAt: null };

// ------------------------------------------------------------------ helpers

function h(tag, attrs = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === "class") el.className = v;
    else if (k === "html") el.innerHTML = v;
    else if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
    else el.setAttribute(k, v === true ? "" : v);
  }
  for (const kid of kids.flat()) if (kid != null && kid !== false) el.append(kid instanceof Node ? kid : String(kid));
  return el;
}
const show = (...kids) => app.replaceChildren(...kids.flat().filter((k) => k != null && k !== false));
const raw = (html, cls = "md") => h("div", { class: cls, html });
const store = {
  get(k) { try { return JSON.parse(localStorage.getItem("nvc." + k)); } catch { return null; } },
  set(k, v) { try { v == null ? localStorage.removeItem("nvc." + k) : localStorage.setItem("nvc." + k, JSON.stringify(v)); } catch { /* private mode */ } },
};
const testById = (id) => S.content.tests.find((t) => t.id === id);
const familyOf = (t) => S.content.families.find((f) => f.family === t.family);
const myTests = () => L.applicableTests(S.content, S.profile || L.emptyProfile());
const ctlLabel = (id) => L.controllerById(S.content.controllers, id)?.label || id || "";
const fmtDate = (iso) => (iso ? new Date(iso).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" }) : "");

async function api(method, path, body, { form = false } = {}) {
  const headers = {};
  if (S.token) headers.authorization = `Bearer ${S.token}`;
  if (body && !form) headers["content-type"] = "application/json";
  const res = await fetch(path, { method, headers, body: form ? body : body ? JSON.stringify(body) : undefined });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw Object.assign(new Error(data.error || `HTTP ${res.status}`), { status: res.status, data });
  return data;
}

// ------------------------------------------------------------------ state

function saveLocal() {
  S.savedAt = new Date().toISOString();
  store.set("state", { profile: S.profile, progress: S.progress, savedAt: S.savedAt });
}

let pushTimer = null;
function save() {
  saveLocal();
  drawOverall();
  clearTimeout(pushTimer);
  pushTimer = setTimeout(push, 400);
}

async function ensureSession() {
  if (S.token) return true;
  try {
    const { token } = await api("POST", "/api/sessions");
    S.token = token;
    store.set("token", token);
    return true;
  } catch {
    S.sync = "local";
    return false;
  }
}

async function push() {
  if (!S.profile) return;
  S.sync = "saving";
  drawOverall();
  try {
    if (!(await ensureSession())) throw new Error("no session");
    await api("PUT", "/api/state", { profile: S.profile, progress: S.progress });
    S.sync = "saved";
  } catch {
    S.sync = "local";
  }
  drawOverall();
}

async function pull() {
  if (!S.token) return;
  try {
    const remote = await api("GET", "/api/state");
    if (remote.updatedAt && (!S.savedAt || remote.updatedAt > S.savedAt) && (remote.profile || remote.progress)) {
      S.profile = remote.profile ? { ...L.emptyProfile(), ...remote.profile } : S.profile;
      S.progress = remote.progress || S.progress;
      saveLocal();
    } else if (S.profile) {
      await push();
    }
    S.sync = "saved";
  } catch (e) {
    if (e.status === 401) { S.token = null; store.set("token", null); }
    S.sync = "local";
  }
}

// ------------------------------------------------------------------ chrome

function drawOverall() {
  const el = document.getElementById("overall");
  el.replaceChildren();
  if (!S.content || !S.profile?.controller) return;
  const o = L.overallProgress(myTests(), S.progress);
  const sync = { saved: "Saved", saving: "Saving…", local: "Saved on this device only" }[S.sync];
  el.append(
    h("div", { class: "bar", role: "progressbar", "aria-valuenow": o.percent, "aria-valuemin": 0, "aria-valuemax": 100, "aria-label": "Overall progress" },
      h("span", { style: `width:${o.percent}%` })),
    h("span", { class: "small" }, `${o.passed} passed · ${o.failed} failed · ${o.total - o.passed - o.failed - o.skipped} to do · ${o.percent}%`),
    h("span", { class: `sync ${S.sync}` }, sync),
  );
}

function setTitle(t) { document.title = t ? `${t} · NativeCAM Validate` : "NativeCAM Validate"; }

function chip(status) {
  const text = { passed: "Passed", failed: "Failed", skipped: "Skipped", "in-progress": "In progress", "not-started": "Not started" }[status];
  return h("span", { class: `chip ${status}` }, text);
}

function levelDots(t) {
  const e = S.progress.tests[t.id]?.levels || {};
  return h("span", { class: "dots", "aria-label": "Levels" }, t.levels.map((l) =>
    h("span", { class: `dot ${e[l]?.result || ""}`, title: `Level ${l} ${L.LEVEL_NAMES[l]}: ${e[l]?.result || "not done"}` }, String(l))));
}

// ------------------------------------------------------------------ views

function viewHome() {
  setTitle("");
  const c = S.content;
  const about = c.front.find((f) => f.id.endsWith("about"));
  const kids = [h("section", { class: "hero" },
    h("h1", {}, "Check NativeCAM on your own machine"),
    h("p", { class: "lede" }, `The Validation Handbook's ${c.tests.length} real-machine tests, one at a time: tell us your machine, see only the tests that apply, and work up each test's levels from reading the file to a full cut. Report what worked and what didn't.`),
    h("div", { class: "callout warn" }, h("p", {}, h("strong", {}, "Only Avid Mach4 output has run on a real machine. "), "Every other controller, and nearly every feature, is unverified. Your results are what change that.")),
  )];
  if (!S.profile?.controller) {
    kids.push(h("p", {}, h("a", { class: "btn primary", href: "#/profile" }, "Start: describe your machine")));
  } else {
    const tests = myTests();
    const next = L.resumeTest(tests, S.progress);
    const o = L.overallProgress(tests, S.progress);
    kids.push(h("section", { class: "card" },
      h("h2", {}, `Your machine: ${S.profile.machine || "unnamed"} on ${ctlLabel(S.profile.controller)}`),
      h("p", {}, `${o.total} tests apply. ${o.passed} passed, ${o.failed} failed, ${o.skipped} skipped. ${o.percent}% of their levels done.`),
      next ? h("p", {}, h("a", { class: "btn primary", href: `#/test/${next.id}` }, `${S.progress.tests[next.id] ? "Resume" : "Start"}: ${next.id} ${next.title}`), " ", h("a", { class: "btn", href: "#/tests" }, "All my tests"))
        : h("p", {}, "Every test that applies is finished. ", h("a", { href: "#/log" }, "See your results log"), "."),
    ));
  }
  kids.push(h("details", { class: "card" }, h("summary", {}, "About the handbook"), raw(about.html)));
  show(...kids);
}

function viewProfile() {
  setTitle("My machine");
  const p = structuredClone(S.profile || L.emptyProfile());
  const c = S.content;
  const groups = [...new Set(c.controllers.map((x) => x.group))];
  const field = (label, input, hint) => h("label", { class: "field" }, h("span", {}, label), input, hint ? h("small", {}, hint) : null);
  const text = (key, attrs = {}) => h("input", { type: "text", value: p[key] || "", maxlength: 200, oninput: (e) => { p[key] = e.target.value; }, ...attrs });
  const radios = (name, options, get, set) => h("div", { class: "radios", role: "radiogroup" }, options.map(([v, label]) =>
    h("label", {}, h("input", { type: "radio", name, value: v, checked: get() === v, onchange: () => { set(v); refresh(); } }), " ", label)));

  const famBox = h("div", { class: "families" });
  const notes = h("div", {});
  const count = h("p", { class: "small" });
  function refresh() {
    famBox.replaceChildren();
    const avail = L.availableFamilies(c, p);
    const chosen = L.chosenFamilies(c, p);
    for (const f of c.families) {
      const ok = avail.includes(f);
      const req = L.REQUIRED_FAMILIES.includes(f.family);
      famBox.append(h("label", { class: ok ? "" : "off" },
        h("input", { type: "checkbox", checked: ok && chosen.includes(f.family), disabled: !ok || req, onchange: (e) => {
          const cur = L.chosenFamilies(c, p);
          p.families = e.target.checked ? [...cur, f.family] : cur.filter((x) => x !== f.family);
          refresh();
        } }), " ", f.title, req ? h("small", {}, " (everyone runs these)") : !ok ? h("small", {}, f.family === "rotary" ? " (needs a rotary axis or indexer)" : " (not for this machine)") : null));
    }
    notes.replaceChildren(...L.profileNotes(p, c.controllers).map((n) => h("div", { class: "callout note" }, h("p", {}, n))));
    const n = L.applicableTests(c, p).length;
    count.textContent = p.controller ? `${n} of the handbook's ${c.tests.length} tests apply to this machine.` : "Choose a controller to see which tests apply.";
    rotaryMount.hidden = p.rotary.type === "none";
  }
  const rotaryMount = h("div", {}, field("How it's mounted", radios("mount", [["along-x", "Along X (chuck at X−)"], ["along-y", "Along Y (chuck at Y−)"]], () => p.rotary.mount, (v) => { p.rotary.mount = v; })));

  const form = h("form", { class: "card profile", onsubmit: (e) => {
    e.preventDefault();
    if (!p.controller) { alert("Choose your controller first."); return; }
    p.families = L.chosenFamilies(c, p);
    S.profile = p;
    save();
    location.hash = "#/tests";
  } },
  h("h1", {}, "My machine"),
  h("p", {}, "This decides which tests you see. It's saved with your progress and copied into each report, so the developers know what you ran. Nothing here identifies you."),
  h("fieldset", {}, h("legend", {}, "Machine and controller"),
    field("Machine (maker, model, size)", text("machine", { placeholder: "e.g. Avid PRO6060 5×5" })),
    field("Controller and post", h("select", { required: true, onchange: (e) => { p.controller = e.target.value; refresh(); } },
      h("option", { value: "" }, "Choose…"),
      groups.map((g) => h("optgroup", { label: g }, c.controllers.filter((x) => x.group === g).map((x) =>
        h("option", { value: x.id, selected: p.controller === x.id }, `${x.label} (${x.files})${x.verified ? " · run on a real machine" : ""}`))))),
    "Each controller has its own test (the Controller and post family): only yours is shown."),
    field("Controller version", text("controllerVersion", { placeholder: "e.g. Mach4 build 5036, Grbl 1.1h" })),
    field("Program that sends files (if any)", text("sender", { placeholder: "e.g. gSender, UGS, CNCjs" })),
    field("Spindle or router", text("spindle", { placeholder: "e.g. 2.2 kW VFD spindle, 8–24k RPM" })),
    field("G-code units the controller runs in", radios("units", [["inch", "Inches (G20)"], ["mm", "Millimetres (G21)"]], () => p.units, (v) => { p.units = v; }), "Where a test has an -mm file, use it if you run in millimetres."),
    field("How tools change", h("select", { onchange: (e) => { p.toolChange = e.target.value; refresh(); } },
      L.TOOL_CHANGES.map((t) => h("option", { value: t.id, selected: p.toolChange === t.id }, t.label)))),
    h("div", { class: "field" }, h("span", {}, "Travel (measured, from your machine's settings)"),
      h("div", { class: "row" }, ["x", "y", "z"].map((k) => h("label", { class: "inline" }, k.toUpperCase(), " ",
        h("input", { type: "number", min: 0, step: "any", value: p.travel[k], oninput: (e) => { p.travel[k] = e.target.value; } }))),
      h("select", { onchange: (e) => { p.travel.unit = e.target.value; } }, ["in", "mm"].map((u) => h("option", { value: u, selected: p.travel.unit === u }, u)))),
      h("small", {}, "Optional. Only numbers you measured or read from the controller.")),
    field("NativeCAM build", text("nativecamBuild", { placeholder: "NativeCAM ▸ About NativeCAM, or the commit" })),
  ),
  h("fieldset", {}, h("legend", {}, "Features"),
    field("Rotary axis", radios("rotary", [["none", "None"], ["driven", "A rotary axis the controller turns"], ["hand", "An indexer I turn by hand"]], () => p.rotary.type, (v) => { p.rotary.type = v; })),
    rotaryMount,
    h("label", { class: "field check" }, h("input", { type: "checkbox", checked: p.formBits, onchange: (e) => { p.formBits = e.target.checked; refresh(); } }), " I have form bits (roundover, cove) for the edge-profile test"),
  ),
  h("fieldset", {}, h("legend", {}, "What I want to validate"), famBox, count),
  notes,
  h("p", {}, h("button", { class: "btn primary", type: "submit" }, "Save and show my tests")),
  );
  refresh();
  show(form);
}

function viewTests() {
  setTitle("Tests");
  if (!S.profile?.controller) { location.hash = "#/profile"; return; }
  const tests = myTests();
  const next = L.resumeTest(tests, S.progress);
  const left = S.content.tests.filter((t) => !tests.includes(t));
  const kids = [h("h1", {}, "My tests"),
    h("p", {}, `${tests.length} tests apply to ${S.profile.machine || "your machine"} on ${ctlLabel(S.profile.controller)}, in the handbook's order. Run your controller's test first, then the basics. Within a test, each level unlocks when the one before is done.`),
    next ? h("p", {}, h("a", { class: "btn primary", href: `#/test/${next.id}` }, `${S.progress.tests[next.id] ? "Resume" : "Next"}: ${next.id}`), " ", h("a", { class: "btn", href: "#/log" }, "Results log")) : null];
  for (const f of S.content.families) {
    const mine = tests.filter((t) => t.family === f.family);
    if (!mine.length) continue;
    kids.push(h("section", { class: "family" }, h("h2", {}, f.title),
      h("ol", { class: "tests" }, mine.map((t) => h("li", {},
        h("a", { href: `#/test/${t.id}` }, h("span", { class: "tid" }, t.id), " ", t.title),
        " ", levelDots(t), " ", chip(L.testStatus(t, S.progress)), t.optional ? h("span", { class: "chip optional" }, "Optional") : null)))));
  }
  if (left.length) {
    kids.push(h("details", { class: "card" }, h("summary", {}, `${left.length} tests left out for this machine`),
      h("ul", {}, left.map((t) => h("li", {}, `${t.id} ${t.title}: ${L.whyNotApplicable(t, S.content, S.profile)}`))),
      h("p", {}, h("a", { href: "#/profile" }, "Change my machine or features"))));
  }
  show(...kids);
}

function commandsBlock(t) {
  const cmds = [...t.commands, ...t.refused, ...t.manual];
  if (!cmds.length) return null;
  return h("div", { class: "cmds" }, h("div", { class: "label" }, "Make the program (from the NativeCAM repository folder)"),
    h("pre", {}, cmds.join("\n")),
    S.profile.controller !== "avid-mach4" && t.family !== "controller" ? h("p", { class: "small" }, `These commands use the project's own machine, the Avid PRO6060 on Mach4. For ${ctlLabel(S.profile.controller)}, open the project in NativeCAM, choose your machine under Material & Machine, save a copy and post that.`) : null,
    S.profile.units === "mm" && t.projects.some((p) => p.includes("-mm")) ? h("p", { class: "small" }, "You run in millimetres: use the -mm project and file.") : null);
}

function facts(t) {
  const row = (k, v, html = true) => (v ? h("tr", {}, h("th", {}, k), html ? h("td", { html: v }) : h("td", {}, v)) : null);
  return h("table", { class: "facts" },
    row("Validates", t.validates), row("Levels", t.levels.map((l) => `${l} ${L.LEVEL_NAMES[l].toLowerCase()}`).join(", "), false),
    row("Risk", t.risk, false), row("Time", t.time, false), row("Stock", t.stock), row("Bits", t.bits),
    row("Project files", t.projects.map((p) => `projects/${p}`).join(", "), false), row("Status", t.status));
}

function viewTest(id) {
  const t = testById(id);
  if (!t) { show(h("p", {}, `No test ${id}. `, h("a", { href: "#/tests" }, "Back to my tests"))); return; }
  setTitle(`${t.id} ${t.title}`);
  const tests = myTests();
  const applies = tests.includes(t);
  const status = L.testStatus(t, S.progress);
  const fam = familyOf(t);
  const unmet = L.unmetPrerequisites(t, tests, S.progress);
  const cur = L.currentLevel(t, S.progress);
  const e = S.progress.tests[t.id] || { levels: {} };

  const kids = [
    h("p", { class: "crumbs" }, h("a", { href: "#/tests" }, "My tests"), " › ", fam.title),
    h("div", { class: "thead" }, h("span", { class: "tid big" }, t.id), h("h1", {}, t.title), chip(status)),
    !applies && S.profile?.controller ? h("div", { class: "callout note" }, h("p", {}, `This test doesn't apply to your machine (${L.whyNotApplicable(t, S.content, S.profile)}). You can read it, but it isn't counted.`)) : null,
    !t.runOnMachine ? h("p", { class: "unverified" }, "Not yet run on a real machine: treat its files as unverified.") : null,
    unmet.length ? h("div", { class: "callout warn" }, h("p", {}, h("strong", {}, "Pass these first: "), unmet.map((u, i) => [i ? ", " : "", h("a", { href: `#/test/${u.id}` }, `${u.id} ${u.title}`)]),
      ". The handbook says nothing else is worth cutting until your controller's test passes.")) : null,
    ...fam.warnings.map((w) => raw(w, "md safety-note")),
    ...t.warnings.map((w) => raw(w, "md safety-note")),
    facts(t),
  ];

  for (const level of t.levels) {
    const r = e.levels?.[level];
    const unlocked = L.unlockedLevels(t, S.progress).includes(level);
    const isCur = level === cur;
    const card = h(isCur ? "section" : "details", { class: `level ${isCur ? "current" : unlocked ? "done" : "locked"}`, id: `level-${level}` });
    const head = h(isCur ? "h2" : "summary", {}, h("span", { class: "lvl" }, `Level ${level}`), ` ${L.LEVEL_NAMES[level]}`,
      r ? h("span", { class: `chip ${r.result === "pass" ? "passed" : r.result === "fail" ? "failed" : "skipped"}` }, { pass: "Worked", fail: "Didn't work", skipped: "Skipped" }[r.result]) : null,
      !unlocked ? h("span", { class: "chip locked" }, "Locked") : null);
    card.append(head);
    if (!unlocked) {
      card.append(h("p", { class: "small" }, `Unlocks when Level ${t.levels[t.levels.indexOf(level) - 1]} is done.`));
      kids.push(card);
      continue;
    }
    if (isCur && L.needsSafety(level, S.progress)) {
      card.append(h("div", { class: "callout warn" }, h("p", {}, h("strong", {}, "This is your first level that moves the machine. "), "Read the handbook's safety rules and tick each one before you go on."),
        h("p", {}, h("a", { class: "btn primary", href: `#/safety/${t.id}` }, "Read Safety first"))));
      kids.push(card);
      continue;
    }
    card.append(levelBody(t, level));
    if (isCur) {
      card.append(h("div", { class: "actions" },
        h("button", { class: "btn good", onclick: () => openReport(t, level, "pass") }, "This worked!"),
        h("button", { class: "btn bad", onclick: () => openReport(t, level, "fail") }, "This didn't work :("),
        L.canSkipLevel(t, level) ? h("button", { class: "btn quiet", onclick: () => { S.progress = L.markLevel(S.progress, t, level, "skipped"); save(); route(); } }, "Skip this level") : null));
      if (r?.result === "fail") card.prepend(h("div", { class: "callout warn" }, h("p", {}, "You reported that this level didn't work. Fix the cause (or report it and wait for a fix) before trying again: don't re-run the same file to see if it happens twice.")));
    }
    kids.push(card);
  }

  const next = L.nextTestAfter(tests, t, S.progress);
  kids.push(h("div", { class: "actions end" },
    status === "passed" || status === "failed" || status === "skipped" ? (next ? h("a", { class: "btn primary", href: `#/test/${next.id}` }, `Next: ${next.id} ${next.title}`) : h("a", { class: "btn primary", href: "#/log" }, "All done: results log")) : null,
    status !== "skipped" ? h("button", { class: "btn quiet", onclick: () => {
      const why = prompt("Skip this test? Say why if you like (no bits, no material, not interested):", "");
      if (why === null) return;
      S.progress = L.skipTest(S.progress, t, why); save(); route();
    } }, "Skip this test") : null,
    S.progress.tests[t.id] ? h("button", { class: "btn quiet", onclick: () => { if (confirm(`Clear your marks for ${t.id}? Reports you sent are kept.`)) { S.progress = L.resetTest(S.progress, t); save(); route(); } } }, "Start this test again") : null));
  if (S.profile?.controller && applies) { S.progress.current = t.id; saveLocal(); }
  show(...kids);
  if (cur !== null) document.getElementById(`level-${cur}`)?.scrollIntoView({ block: "nearest" });
}

function levelBody(t, level) {
  const box = h("div", { class: "level-body" });
  const gen = S.content.levels[String(level)];
  const parts = t.perLevel[String(level)] || [];
  box.append(h("details", { class: "how", open: !S.progress.tests[t.id]?.levels?.[level] && !parts.length }, h("summary", {}, `How to do a ${gen.title}`), raw(gen.html)));
  if (level === t.levels[0]) box.append(commandsBlock(t) || "");
  const common = parts.filter((p) => p.kind === "common");
  if (common.length) box.append(h("h3", {}, "The controller tests' common procedure"), ...common.map((p) => raw(p.html)));
  for (const p of parts.filter((x) => x.kind !== "common")) {
    if (p.title) box.append(h("h3", {}, p.title));
    else if (p.kind === "step" && !box.querySelector(".steps-h")) box.append(h("h3", { class: "steps-h" }, "Steps"));
    box.append(raw(p.html));
  }
  if (!parts.length) box.append(h("p", { class: "small" }, "This page has no steps of its own for this level: follow the steps above and the handbook's procedure."));
  if (level === t.levels[0]) {
    for (const img of t.images) box.append(h("figure", {}, h("img", { src: `/images/${img}`, alt: `Simulated heightmap for ${t.id}`, loading: "lazy" }), h("figcaption", {}, "Simulated result (nativecam-cli sim --png): darker is deeper.")));
    if (t.kitOutput.length) box.append(h("details", { class: "printed" }, h("summary", {}, "What NativeCAM printed when the kit was built"),
      h("p", { class: "small" }, "Every warning and note here is expected for this test unless the page says otherwise. If your build prints something different, say so in your report."),
      t.kitOutput.map((c) => h("div", {}, h("div", { class: "runcmd" }, `$ ${c.command} (exit ${c.exit})`), c.output ? h("pre", {}, c.output) : null))));
  }
  if (level === t.levels.at(-1) && t.criteriaHtml) box.append(h("h3", {}, "Pass criteria"), raw(t.criteriaHtml), h("details", {}, h("summary", {}, "Tolerances (unless the page says otherwise)"), raw(S.content.tolerances)));
  return box;
}

// ------------------------------------------------------------------ report form

async function preparePhoto(file) {
  // Re-encodes through a canvas, which drops EXIF (location, camera serial) and
  // keeps photos to a sensible size. HEIC works where the browser can decode it.
  try {
    const bmp = await createImageBitmap(file);
    const scale = Math.min(1, 2400 / Math.max(bmp.width, bmp.height));
    const canvas = document.createElement("canvas");
    canvas.width = Math.round(bmp.width * scale);
    canvas.height = Math.round(bmp.height * scale);
    canvas.getContext("2d").drawImage(bmp, 0, 0, canvas.width, canvas.height);
    const blob = await new Promise((res) => canvas.toBlob(res, "image/jpeg", 0.85));
    if (!blob) throw new Error("encode");
    return new File([blob], (file.name || "photo").replace(/\.[^.]+$/, "") + ".jpg", { type: "image/jpeg" });
  } catch {
    throw new Error(`${file.name}: this browser can't read that image. Use a JPEG or PNG.`);
  }
}

function openReport(t, level, outcome) {
  const fail = outcome === "fail";
  const p = S.profile || L.emptyProfile();
  const state = { photos: [] };
  const errBox = h("div", { class: "errors", role: "alert" });
  const t_ = (name, attrs = {}) => h("textarea", { name, rows: 3, maxlength: LIMITS.text, ...attrs });
  const i_ = (name, value = "", attrs = {}) => h("input", { type: "text", name, value, maxlength: LIMITS.short, ...attrs });
  const crit = t.criteria;
  const mrows = crit.map((c, i) => h("tr", {},
    h("td", { html: c.checkHtml }), h("td", { html: c.target }), h("td", { html: c.tolerance || "—" }),
    h("td", {}, i_(`m${i}`, "", { "aria-label": `Measured: ${c.check}`, placeholder: "what you measured" })),
    h("td", {}, h("select", { name: `ok${i}`, "aria-label": `Within tolerance: ${c.check}` }, h("option", { value: "" }, "—"), h("option", { value: "yes" }, "✓"), h("option", { value: "no" }, "✗")))));
  const thumbs = h("div", { class: "thumbs" });
  const photoInput = h("input", { type: "file", accept: "image/jpeg,image/png,image/heic,image/webp", multiple: true, onchange: async (e) => {
    errBox.replaceChildren();
    for (const f of e.target.files) {
      if (state.photos.length >= LIMITS.photos) { errBox.append(h("p", {}, `At most ${LIMITS.photos} photos.`)); break; }
      try {
        const ph = await preparePhoto(f);
        const prob = photoProblem(ph);
        if (prob) throw new Error(prob);
        state.photos.push(ph);
      } catch (err) { errBox.append(h("p", {}, err.message)); }
    }
    e.target.value = "";
    drawThumbs();
  } });
  function drawThumbs() {
    thumbs.replaceChildren(...state.photos.map((ph, i) => h("figure", {}, h("img", { src: URL.createObjectURL(ph), alt: `Photo ${i + 1}` }),
      h("button", { type: "button", class: "btn quiet small", onclick: () => { state.photos.splice(i, 1); drawThumbs(); } }, "Remove"))));
  }
  const form = h("form", { method: "dialog", class: "report", onsubmit: async (e) => {
    e.preventDefault();
    const fd = new FormData(form);
    const report = {
      testId: t.id, level, outcome,
      whatHappened: fd.get("whatHappened"), stoppedAtLine: fd.get("stoppedAtLine") || "", postOutput: fd.get("postOutput"),
      notes: fd.get("notes"), material: fd.get("material"), safety: fd.get("safety") === "on",
      measurements: crit.map((c, i) => ({ check: c.check, target: c.target.replace(/<[^>]+>/g, ""), tolerance: c.tolerance.replace(/<[^>]+>/g, ""), measured: fd.get(`m${i}`), ok: fd.get(`ok${i}`) === "yes" ? true : fd.get(`ok${i}`) === "no" ? false : null })),
      setup: {
        machine: fd.get("machine"), controller: ctlLabel(p.controller), controllerVersion: fd.get("controllerVersion"), sender: fd.get("sender"),
        units: p.units, toolChange: L.TOOL_CHANGES.find((x) => x.id === p.toolChange)?.label || "", spindle: p.spindle, nativecamBuild: fd.get("nativecamBuild"),
        rotary: p.rotary.type === "none" ? "none" : `${p.rotary.type === "hand" ? "indexer turned by hand" : "driven axis"}, ${p.rotary.mount.replace("-", " ")}`,
        travel: [p.travel.x, p.travel.y, p.travel.z].some(Boolean) ? `X ${p.travel.x || "?"} Y ${p.travel.y || "?"} Z ${p.travel.z || "?"} ${p.travel.unit}` : "",
      },
      contact: { name: fd.get("name"), email: fd.get("email"), github: fd.get("github") },
      website: fd.get("website") || "",
    };
    const { errors } = validateReport(report, S.content);
    errBox.replaceChildren(...errors.map((x) => h("p", {}, x)));
    if (errors.length) return;
    const submit = form.querySelector("button[type=submit]");
    submit.disabled = true;
    submit.textContent = "Sending…";
    let reportId = null;
    try {
      if (!(await ensureSession())) throw new Error("The server can't be reached.");
      const body = new FormData();
      body.append("report", JSON.stringify(report));
      for (const ph of state.photos) body.append("photo", ph, ph.name);
      reportId = (await api("POST", "/api/reports", body, { form: true })).id;
    } catch (err) {
      submit.disabled = false;
      submit.textContent = "Send report";
      errBox.replaceChildren(h("p", {}, `Not sent: ${err.data?.errors?.join("; ") || err.message}`),
        h("p", {}, h("button", { type: "button", class: "btn quiet", onclick: () => finish(null) }, "Mark it on this device only, without sending")));
      return;
    }
    finish(reportId);
  } },
  h("h2", {}, fail ? `${t.id} Level ${level}: this didn't work` : `${t.id} Level ${level}: this worked!`),
  fail ? h("div", { class: "callout warn" }, h("p", {}, h("strong", {}, "Stop. "), "Keep the file and your notes exactly as they were. Don't run the file again to see if it happens twice.")) : null,
  fail && t.failureHtml ? h("details", { open: true }, h("summary", {}, "What to report for this test"), raw(t.failureHtml)) : null,
  h("label", { class: "field" }, h("span", {}, fail ? "What happened (required)" : "What happened (optional)"), t_("whatHappened", { required: fail, placeholder: fail ? "What the machine did, and what you expected" : "Anything worth knowing" })),
  fail ? h("label", { class: "field" }, h("span", {}, "Line the controller stopped at, if it stopped"), i_("stoppedAtLine")) : null,
  fail ? h("label", { class: "field check" }, h("input", { type: "checkbox", name: "safety" }), " This was a safety problem: a crash, a cut into the finished part, a cut deeper than asked, or wrong G-code (wrong units, a missing tool change, a dwell in the wrong unit, a rapid through material)") : null,
  crit.length ? h("fieldset", {}, h("legend", {}, "Measurements against the pass criteria"),
    h("p", { class: "small" }, "Fill in only what you measured at this level. Leave the rest blank: never estimate a measurement."),
    h("div", { class: "scroll" }, h("table", { class: "md measure" }, h("thead", {}, h("tr", {}, ["Check", "Target", "Tolerance", "Measured", "✓"].map((x) => h("th", {}, x)))), h("tbody", {}, mrows)))) : null,
  h("fieldset", {}, h("legend", {}, "Your setup"),
    h("p", { class: "small" }, `From My machine: ${ctlLabel(p.controller)}, ${p.units === "mm" ? "millimetres" : "inches"}, ${L.TOOL_CHANGES.find((x) => x.id === p.toolChange)?.label.toLowerCase() || ""}.`),
    h("div", { class: "grid2" },
      h("label", { class: "field" }, h("span", {}, "Machine"), i_("machine", p.machine)),
      h("label", { class: "field" }, h("span", {}, "Controller version"), i_("controllerVersion", p.controllerVersion)),
      h("label", { class: "field" }, h("span", {}, "Sender"), i_("sender", p.sender)),
      h("label", { class: "field" }, h("span", {}, "NativeCAM build"), i_("nativecamBuild", p.nativecamBuild)),
      h("label", { class: "field" }, h("span", {}, "Material"), i_("material", "", { placeholder: t.stock.replace(/<[^>]+>/g, "").slice(0, 60) })))),
  h("label", { class: "field" }, h("span", {}, "post's output or the app's Checks, word for word (optional)"), t_("postOutput", { rows: 4, class: "mono" })),
  h("label", { class: "field" }, h("span", {}, "Notes"), t_("notes")),
  h("fieldset", {}, h("legend", {}, "Photos (optional)"),
    h("p", { class: "small" }, `Up to ${LIMITS.photos}: the part with the calipers on it, the controller's screen, the setup. Location and camera details are removed before upload. Leave out anything personal: names, serial numbers, your address.`),
    photoInput, thumbs),
  h("details", { class: "contact" }, h("summary", {}, "Contact details (optional)"),
    h("p", { class: "small" }, "Only if you're happy for a maintainer to ask you about this result. They're stored with this report only, never shown publicly, and deleted with your data."),
    h("div", { class: "grid2" },
      h("label", { class: "field" }, h("span", {}, "Name"), i_("name", "", { maxlength: 100, autocomplete: "name" })),
      h("label", { class: "field" }, h("span", {}, "Email"), i_("email", "", { type: "email", maxlength: 200, autocomplete: "email" })),
      h("label", { class: "field" }, h("span", {}, "GitHub user"), i_("github", "", { maxlength: 39 })))),
  h("label", { class: "hp", "aria-hidden": "true" }, "Leave this empty ", h("input", { type: "text", name: "website", tabindex: "-1", autocomplete: "off" })),
  errBox,
  h("div", { class: "actions" },
    h("button", { type: "submit", class: `btn ${fail ? "bad" : "good"}` }, "Send report"),
    h("button", { type: "button", class: "btn quiet", onclick: () => dialog.close() }, "Cancel")),
  h("p", { class: "small" }, "Reports are stored for the NativeCAM maintainers, not posted anywhere. A maintainer may turn a failure into a GitHub issue, without your contact details. ", h("a", { href: "#/privacy", onclick: () => dialog.close() }, "What's stored")),
  );
  function finish(reportId) {
    S.progress = L.markLevel(S.progress, t, level, outcome, reportId);
    save();
    dialog.close();
    route();
  }
  dialog.replaceChildren(form);
  dialog.showModal();
}

// ------------------------------------------------------------------ other pages

function viewSafety(returnTo) {
  setTitle("Safety first");
  const s = S.content.safety;
  const boxes = s.checklist.map((item) => h("label", { class: "rule" }, h("input", { type: "checkbox", required: true }), " ", h("span", { html: item })));
  const rest = raw(s.html.replace(/<ul class="check">[\s\S]*?<\/ul>/, ""));
  const form = h("form", { class: "card", onsubmit: (e) => {
    e.preventDefault();
    S.progress = { ...S.progress, safetyAck: new Date().toISOString() };
    save();
    location.hash = returnTo ? `#/test/${returnTo}` : "#/tests";
  } },
  h("h1", {}, s.title),
  h("p", {}, "Tick each rule to show you've read it. You'll be asked once, before your first level that moves the machine; the rules hold for every run after."),
  h("div", { class: "rules" }, boxes),
  rest,
  S.progress.safetyAck ? h("p", { class: "small" }, `You confirmed these on ${fmtDate(S.progress.safetyAck)}.`) : null,
  h("p", {}, h("button", { class: "btn primary", type: "submit" }, "I've read these rules and will follow them")));
  show(form);
}

async function viewMine() {
  setTitle("My reports");
  const list = h("div", {}, h("p", { class: "small" }, "Loading…"));
  const resume = h("input", { type: "text", placeholder: "Paste a resume code", maxlength: 100, "aria-label": "Resume code" });
  show(h("h1", {}, "My reports and progress"),
    h("section", { class: "card" }, h("h2", {}, "Resume on another device"),
      S.token ? [h("p", {}, "Your resume code. Anyone with it can see and change your progress and reports, so keep it to yourself:"), h("pre", { class: "code" }, S.token),
        h("button", { class: "btn", onclick: () => navigator.clipboard?.writeText(S.token) }, "Copy")]
        : h("p", {}, "You don't have a resume code yet: it's made when you first save your machine (and the server is reachable)."),
      h("form", { class: "row", onsubmit: async (e) => {
        e.preventDefault();
        const code = resume.value.trim();
        if (!/^[A-Za-z0-9_-]{20,100}$/.test(code)) { alert("That isn't a resume code."); return; }
        if (!confirm("Switch to that code? This device's progress is replaced by the code's.")) return;
        S.token = code; store.set("token", code); S.savedAt = null; store.set("state", null);
        await pull();
        S.sync === "saved" ? (location.hash = "#/tests") : alert("That code wasn't recognised.");
      } }, resume, h("button", { class: "btn", type: "submit" }, "Use this code"))),
    h("section", { class: "card" }, h("h2", {}, "Reports you sent"), list),
    h("section", { class: "card" }, h("h2", {}, "Delete my data"),
      h("p", {}, "Deletes your profile, progress, every report you sent and its photos from the server, and clears this device. It can't be undone."),
      h("button", { class: "btn bad", onclick: deleteAll }, "Delete everything")));
  if (!S.token) { list.replaceChildren(h("p", {}, "None yet.")); return; }
  try {
    const { reports } = await api("GET", "/api/reports");
    list.replaceChildren(reports.length ? h("table", { class: "md" }, h("thead", {}, h("tr", {}, ["Date", "Test", "Level", "Result", "Photos"].map((x) => h("th", {}, x)))),
      h("tbody", {}, reports.map((r) => h("tr", {}, h("td", {}, fmtDate(r.created_at)), h("td", {}, h("a", { href: `#/test/${r.test_id}` }, r.test_id)), h("td", {}, String(r.level)),
        h("td", {}, r.outcome === "pass" ? "Worked" : `Didn't work${r.safety ? " (safety)" : ""}`), h("td", {}, String(r.photos))))))
      : h("p", {}, "None yet."));
  } catch { list.replaceChildren(h("p", {}, "The server can't be reached right now.")); }
}

async function deleteAll() {
  if (!confirm("Delete your profile, progress, reports and photos? This can't be undone.")) return;
  if (S.token) {
    try { await api("DELETE", "/api/me"); } catch (e) { if (e.status !== 401) { alert(`Couldn't delete on the server: ${e.message}. Nothing was deleted.`); return; } }
  }
  store.set("token", null); store.set("state", null);
  Object.assign(S, { profile: null, progress: L.emptyProgress(), token: null, savedAt: null, sync: "local" });
  location.hash = "#/";
  route();
}

function viewPrivacy() {
  setTitle("Privacy");
  show(h("article", { class: "card md" },
    h("h1", {}, "What this site stores"),
    h("p", {}, "No account, no name and no email are needed. The site stores only what it needs to remember your progress and to let the NativeCAM maintainers act on your results."),
    h("h2", {}, "On the server"),
    h("ul", {},
      h("li", {}, h("strong", {}, "A random resume code. "), "It's made the first time you save your machine. Only a fingerprint (SHA-256) of it is stored, so the server can recognise it but can't show it."),
      h("li", {}, h("strong", {}, "Your machine profile and progress: "), "what you entered under My machine, and which levels you marked."),
      h("li", {}, h("strong", {}, "Each report you send: "), "the test and level, what happened, your measurements, your setup as above, notes, and the time."),
      h("li", {}, h("strong", {}, "Photos you attach, "), "up to 6 per report, 8 MB each, JPEG or PNG. Location, camera and other metadata are removed in your browser and again on the server."),
      h("li", {}, h("strong", {}, "Contact details, only if you give them: "), "a name, email or GitHub user, stored with that one report.")),
    h("p", {}, "Not stored: your IP address (beyond the hosting provider's own short-lived logs), cookies, analytics, or anything from other sites."),
    h("h2", {}, "On this device"),
    h("p", {}, "Your resume code, profile and progress are kept in this browser's local storage, so you can carry on offline. Clearing the site's data removes them."),
    h("h2", {}, "Who sees it"),
    h("p", {}, "Only the NativeCAM maintainers. Nothing is published or posted to GitHub automatically. A maintainer may copy a failure into a public GitHub issue so it can be fixed: the issue holds the report's technical content and may link photos, never your contact details."),
    h("h2", {}, "Deleting it"),
    h("p", {}, h("a", { href: "#/mine" }, "My reports"), " has a button that deletes everything stored for your resume code, immediately."),
  ));
}

function viewPages(id) {
  const pages = [...S.content.front, ...S.content.back.filter((b) => !b.id.endsWith("results-log"))];
  if (id) {
    const pg = pages.find((x) => x.id === id);
    if (pg) { setTitle(pg.title); show(h("p", { class: "crumbs" }, h("a", { href: "#/pages" }, "Handbook")), h("article", { class: "card" }, h("h1", {}, pg.title), raw(pg.html))); return; }
  }
  setTitle("Handbook");
  show(h("h1", {}, "The handbook"),
    h("p", {}, "The handbook's own pages. The tests themselves are under ", h("a", { href: "#/tests" }, "Tests"), ". ",
      h("a", { href: S.content.handbookPdf }, "The printable PDF"), " has everything in one book."),
    h("ul", { class: "pages" }, pages.map((pg) => h("li", {}, h("a", { href: `#/page/${pg.id}` }, pg.title)))));
}

function viewLog() {
  setTitle("Results log");
  const tests = myTests();
  const rows = tests.map((t) => {
    const e = S.progress.tests[t.id] || { levels: {} };
    const passed = t.levels.filter((l) => e.levels?.[l]?.result === "pass");
    const dates = Object.values(e.levels || {}).map((x) => x.at).sort();
    const st = L.testStatus(t, S.progress);
    return h("tr", {}, h("td", {}, h("a", { href: `#/test/${t.id}` }, t.id)), h("td", {}, t.title), h("td", {}, t.levels.join(", ")),
      h("td", {}, passed.length ? String(passed.at(-1)) : "—"), h("td", {}, { passed: "Pass", failed: "Fail", skipped: "Skipped", "in-progress": "In progress", "not-started": "Not run" }[st]), h("td", {}, fmtDate(dates.at(-1))));
  });
  show(h("h1", {}, "Results log"),
    h("p", {}, "The handbook's results log, filled in from your marks. Attach it, with your setup, to anything you report elsewhere."),
    h("div", { class: "scroll" }, h("table", { class: "md log" }, h("thead", {}, h("tr", {}, ["Test", "Title", "Levels", "Highest level passed", "Result", "Date"].map((x) => h("th", {}, x)))), h("tbody", {}, rows))));
}

// ------------------------------------------------------------------ routing

function route() {
  if (!S.content) return;
  const [, view, arg] = (location.hash || "#/").split("/");
  drawOverall();
  if (dialog.open && view !== "test") dialog.close();
  switch (view) {
    case "profile": viewProfile(); break;
    case "tests": viewTests(); break;
    case "test": viewTest(decodeURIComponent(arg || "")); break;
    case "safety": viewSafety(arg && decodeURIComponent(arg)); break;
    case "mine": viewMine(); break;
    case "privacy": viewPrivacy(); break;
    case "pages": viewPages(); break;
    case "page": viewPages(decodeURIComponent(arg || "")); break;
    case "log": viewLog(); break;
    default: viewHome();
  }
  app.focus({ preventScroll: true });
  if (view !== "test") window.scrollTo(0, 0);
}

async function boot() {
  try {
    S.content = await (await fetch("/content.json", { cache: "no-cache" })).json();
  } catch {
    show(h("p", {}, "The handbook content couldn't be loaded. Run npm run content to build it."));
    return;
  }
  document.getElementById("built").textContent = `Handbook built ${S.content.built} from NativeCAM ${S.content.commit}. ${S.content.tests.length} tests.`;
  const local = store.get("state");
  if (local) {
    S.profile = local.profile ? { ...L.emptyProfile(), ...local.profile } : null;
    S.progress = local.progress || L.emptyProgress();
    S.savedAt = local.savedAt || null;
  }
  S.token = store.get("token");
  route();
  await pull();
  route();
}

window.addEventListener("hashchange", route);
boot();
