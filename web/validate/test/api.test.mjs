// The report rules and the API, against an in-memory SQLite (node:sqlite) that
// stands in for D1 and a Map that stands in for R2.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { handle } from "../functions/_lib/api.js";
import { issueDraft, photoProblem, sniffImage, stripMetadata, validateReport } from "../public/src/report.js";

const content = JSON.parse(readFileSync(new URL("../public/content.json", import.meta.url)));

// ------------------------------------------------------------------ fakes

function fakeD1() {
  const db = new DatabaseSync(":memory:");
  db.exec("PRAGMA foreign_keys = ON");
  db.exec(readFileSync(new URL("../migrations/0001_init.sql", import.meta.url), "utf8"));
  const stmt = (sql, args = []) => ({
    sql, args,
    bind: (...a) => stmt(sql, a),
    first: async () => db.prepare(sql).get(...args) ?? null,
    all: async () => ({ results: db.prepare(sql).all(...args) }),
    run: async () => { const r = db.prepare(sql).run(...args); return { meta: { changes: Number(r.changes) } }; },
  });
  return {
    db,
    prepare: (sql) => stmt(sql),
    batch: async (stmts) => {
      db.exec("BEGIN");
      try { const out = stmts.map((s) => db.prepare(s.sql).run(...s.args)); db.exec("COMMIT"); return out; } catch (e) { db.exec("ROLLBACK"); throw e; }
    },
  };
}

function fakeR2() {
  const m = new Map();
  return { m, put: async (k, v, o) => { m.set(k, { v, o }); }, get: async (k) => (m.has(k) ? { body: m.get(k).v } : null), delete: async (k) => { m.delete(k); } };
}

const ADMIN = "admin-token-for-tests-0123456789";
function env() {
  return {
    DB: fakeD1(), PHOTOS: fakeR2(), ADMIN_TOKEN: ADMIN, MAX_REPORTS_PER_DAY: "3", MIN_SESSION_AGE_S: "0",
    ASSETS: { fetch: async () => new Response(JSON.stringify(content)) },
  };
}

const B = "http://localhost";
const call = (e, method, path, { token, body, headers = {} } = {}) =>
  handle(new Request(B + path, { method, body, headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), ...headers } }), e);

function png({ text = false } = {}) {
  const crcTable = [...Array(256)].map((_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (b) => { let c = 0xffffffff; for (const x of b) c = crcTable[(c ^ x) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (type, data) => {
    const t = new TextEncoder().encode(type);
    const out = new Uint8Array(12 + data.length);
    new DataView(out.buffer).setUint32(0, data.length);
    out.set(t, 4); out.set(data, 8);
    new DataView(out.buffer).setUint32(8 + data.length, crc(new Uint8Array([...t, ...data])));
    return out;
  };
  const ihdr = new Uint8Array(13); new DataView(ihdr.buffer).setUint32(0, 1); new DataView(ihdr.buffer).setUint32(4, 1); ihdr[8] = 8; ihdr[9] = 2;
  const parts = [new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk("IHDR", ihdr)];
  if (text) parts.push(chunk("tEXt", new TextEncoder().encode("GPS\0 51.5N 0.1W")));
  parts.push(chunk("IDAT", new Uint8Array([0x78, 0x9c, 0x63, 0x60, 0x60, 0x60, 0, 0, 0, 4, 0, 1])), chunk("IEND", new Uint8Array()));
  return new Uint8Array(parts.reduce((a, p) => [...a, ...p], []));
}

function jpegWithExif() {
  const app0 = [0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 1, 1, 0, 0, 1, 0, 1, 0, 0];
  const exif = [0xff, 0xe1, 0x00, 0x0c, ...new TextEncoder().encode("Exif\0\0GPS!")];
  const sos = [0xff, 0xda, 0x00, 0x08, 1, 1, 0, 0, 0x3f, 0, 0x12, 0x34, 0xff, 0xd9];
  return new Uint8Array([0xff, 0xd8, ...app0, ...exif, ...sos]);
}

async function session(e) {
  const r = await call(e, "POST", "/api/sessions");
  assert.equal(r.status, 201);
  return (await r.json()).token;
}

function reportForm(report, photos = []) {
  const fd = new FormData();
  fd.append("report", JSON.stringify(report));
  for (const [i, p] of photos.entries()) fd.append("photo", new File([p.bytes], p.name || `p${i}.png`, { type: p.type || "image/png" }));
  return fd;
}

const good = { testId: "VH-PRF-01", level: 3, outcome: "fail", whatHappened: "Square 0.012 in oversize", safety: false,
  measurements: [{ check: "Outside square, X", target: "3.000 in", tolerance: "±0.005 in", measured: "3.012 in", ok: false }, { check: "unfilled", measured: "" }],
  setup: { controller: "Grbl 1.1", controllerVersion: "1.1h", units: "inch" }, contact: { email: "maker@example.com" } };

// ------------------------------------------------------------------ report rules

test("validateReport accepts a good report and drops empty measurement rows", () => {
  const { report, errors } = validateReport(good, content);
  assert.deepEqual(errors, []);
  assert.equal(report.measurements.length, 1);
  assert.equal(report.contact.email, "maker@example.com");
});

test("validateReport rejects bad IDs, levels a test doesn't have, and missing failure text", () => {
  assert.match(validateReport({ ...good, testId: "PRF-01" }).errors.join(), /isn't a handbook test ID/);
  assert.match(validateReport({ ...good, testId: "VH-ZZZ-99" }, content).errors.join(), /no test/);
  assert.match(validateReport({ ...good, testId: "VH-BAS-01", level: 3 }, content).errors.join(), /has no Level 3/);
  assert.match(validateReport({ ...good, whatHappened: "" }).errors.join(), /What happened is required/);
  assert.deepEqual(validateReport({ ...good, outcome: "pass", whatHappened: "" }).errors, []);
  assert.match(validateReport({ ...good, notes: "x".repeat(5000) }).errors.join(), /longer than/);
  assert.match(validateReport({ ...good, contact: { email: "nope" } }).errors.join(), /Email/);
  assert.equal(validateReport({ ...good, contact: { name: "", email: "" } }).report.contact, null);
});

test("photos: type and size limits, sniffing, metadata stripped", () => {
  assert.equal(photoProblem({ name: "a.gif", type: "image/gif", size: 10 }), "a.gif: only JPEG and PNG photos");
  assert.match(photoProblem({ name: "a.jpg", type: "image/jpeg", size: 9 * 1024 * 1024 }), /8 MB/);
  assert.equal(photoProblem({ name: "a.jpg", type: "image/jpeg", size: 1000 }), null);
  assert.equal(sniffImage(new TextEncoder().encode("<svg>")), null);
  const p = png({ text: true });
  const sp = stripMetadata(p);
  assert.equal(sniffImage(sp), "image/png");
  assert.ok(!new TextDecoder().decode(sp).includes("GPS"));
  assert.ok(sp.length < p.length);
  const j = jpegWithExif();
  const sj = stripMetadata(j);
  assert.equal(sniffImage(sj), "image/jpeg");
  assert.ok(!new TextDecoder().decode(sj).includes("Exif"));
  assert.equal(sj.length, j.length - 14);
  assert.equal(stripMetadata(j.subarray(0, 12)), null);
});

test("issueDraft follows the handbook's reporting form, without contact details", () => {
  const { report } = validateReport({ ...good, safety: true }, content);
  const d = issueDraft({ ...report, id: "r1", photoCount: 2 }, content.tests.find((t) => t.id === "VH-PRF-01"));
  assert.equal(d.title, "safety: VH-PRF-01 Level 3: Square 0.012 in oversize");
  assert.deepEqual(d.labels, ["safety", "validation"]);
  assert.match(d.body, /\| Outside square, X \| 3.000 in \| ±0.005 in \| 3.012 in \| ✗ \|/);
  assert.match(d.body, /2 photo\(s\) stored with report r1/);
  assert.ok(!d.body.includes("maker@example.com"));
});

// ------------------------------------------------------------------ API

test("state needs a resume code, and saves and loads", async () => {
  const e = env();
  assert.equal((await call(e, "GET", "/api/state")).status, 401);
  assert.equal((await call(e, "GET", "/api/state", { token: "x".repeat(32) })).status, 401);
  const token = await session(e);
  assert.ok(!e.DB.db.prepare("SELECT token_hash FROM participants").get().token_hash.includes(token), "only the hash is stored");
  const put = await call(e, "PUT", "/api/state", { token, body: JSON.stringify({ profile: { controller: "grbl" }, progress: { tests: { "VH-CTL-02": { levels: { 0: { result: "pass" } } } } } }) });
  assert.equal(put.status, 200);
  const got = await (await call(e, "GET", "/api/state", { token })).json();
  assert.equal(got.profile.controller, "grbl");
  assert.equal(got.progress.tests["VH-CTL-02"].levels[0].result, "pass");
  assert.equal((await call(e, "PUT", "/api/state", { token, body: JSON.stringify({ progress: { nope: 1 } }) })).status, 400);
  assert.equal((await call(e, "PUT", "/api/state", { token, body: "x".repeat(200 * 1024) })).status, 413);
});

test("a report with photos is stored in the database and the bucket, metadata stripped", async () => {
  const e = env();
  const token = await session(e);
  const r = await call(e, "POST", "/api/reports", { token, body: reportForm(good, [{ bytes: png({ text: true }) }, { bytes: jpegWithExif(), type: "image/jpeg", name: "c.jpg" }]) });
  assert.equal(r.status, 201, await r.clone().text());
  const { id, photos } = await r.json();
  assert.equal(photos, 2);
  const row = e.DB.db.prepare("SELECT * FROM reports WHERE id = ?").get(id);
  assert.equal(row.test_id, "VH-PRF-01");
  assert.equal(row.outcome, "fail");
  assert.equal(row.controller, "Grbl 1.1");
  assert.ok(!row.body.includes("maker@example.com"), "contact kept out of the body");
  assert.equal(JSON.parse(row.contact).email, "maker@example.com");
  assert.equal(row.content_commit, content.commit);
  assert.equal(e.PHOTOS.m.size, 2);
  for (const { v } of e.PHOTOS.m.values()) assert.ok(!/GPS|Exif/.test(new TextDecoder().decode(v)));
  const mine = await (await call(e, "GET", "/api/reports", { token })).json();
  assert.equal(mine.reports.length, 1);
  assert.equal(mine.reports[0].photos, 2);
});

test("bad reports and bad photos are refused, and nothing is stored", async () => {
  const e = env();
  const token = await session(e);
  const bad = await call(e, "POST", "/api/reports", { token, body: reportForm({ ...good, level: 7 }) });
  assert.equal(bad.status, 400);
  const notImage = await call(e, "POST", "/api/reports", { token, body: reportForm(good, [{ bytes: new TextEncoder().encode("<svg onload=alert(1)>"), type: "image/png" }]) });
  assert.equal(notImage.status, 400);
  assert.match((await notImage.json()).errors.join(), /not a JPEG or PNG/);
  const many = await call(e, "POST", "/api/reports", { token, body: reportForm(good, Array(7).fill({ bytes: png() })) });
  assert.equal(many.status, 400);
  assert.equal((await call(e, "POST", "/api/reports", { token, body: "not form" , headers: { "content-type": "text/plain" } })).status, 400);
  assert.equal(e.DB.db.prepare("SELECT COUNT(*) AS n FROM reports").get().n, 0);
  assert.equal(e.PHOTOS.m.size, 0);
});

test("reports per day are capped", async () => {
  const e = env();
  const token = await session(e);
  for (let i = 0; i < 3; i++) assert.equal((await call(e, "POST", "/api/reports", { token, body: reportForm(good) })).status, 201);
  assert.equal((await call(e, "POST", "/api/reports", { token, body: reportForm(good) })).status, 429);
});

test("admin endpoints need the admin token and give an issue draft and the photos", async () => {
  const e = env();
  const token = await session(e);
  await call(e, "POST", "/api/reports", { token, body: reportForm(good, [{ bytes: png() }]) });
  assert.equal((await call(e, "GET", "/api/admin/reports")).status, 401);
  assert.equal((await call(e, "GET", "/api/admin/reports", { token })).status, 401, "a participant's code isn't an admin token");
  const list = await (await call(e, "GET", "/api/admin/reports?outcome=fail", { token: ADMIN })).json();
  assert.equal(list.reports.length, 1);
  const rep = list.reports[0];
  assert.match(rep.issue.title, /^VH-PRF-01 Level 3/);
  assert.equal(rep.profile, null);
  const photo = await call(e, "GET", rep.photos[0].url, { token: ADMIN });
  assert.equal(photo.status, 200);
  assert.equal(photo.headers.get("content-type"), "image/png");
  assert.equal((await call(e, "PATCH", `/api/admin/reports/${rep.id}`, { token: ADMIN, body: JSON.stringify({ triage: "filed", issueUrl: "https://github.com/NativeCAM/NativeCAM/issues/999" }) })).status, 200);
  assert.equal((await call(e, "PATCH", `/api/admin/reports/${rep.id}`, { token: ADMIN, body: JSON.stringify({ issueUrl: "https://evil.example/1" }) })).status, 400);
  assert.equal(e.DB.db.prepare("SELECT triage FROM reports").get().triage, "filed");
  const none = await (await call(e, "GET", "/api/admin/reports?outcome=pass", { token: ADMIN })).json();
  assert.equal(none.reports.length, 0);
});

test("an admin token that's unset or short never works", async () => {
  const e = { ...env(), ADMIN_TOKEN: "" };
  assert.equal((await call(e, "GET", "/api/admin/reports", { token: "" })).status, 401);
  const e2 = { ...env(), ADMIN_TOKEN: "short" };
  assert.equal((await call(e2, "GET", "/api/admin/reports", { token: "short" })).status, 401);
});

test("deleting my data removes the participant, reports and photos", async () => {
  const e = env();
  const token = await session(e);
  const other = await session(e);
  await call(e, "POST", "/api/reports", { token, body: reportForm(good, [{ bytes: png() }]) });
  await call(e, "POST", "/api/reports", { token: other, body: reportForm(good, [{ bytes: png() }]) });
  const del = await call(e, "DELETE", "/api/me", { token });
  assert.equal(del.status, 200);
  assert.equal((await del.json()).photos, 1);
  assert.equal(e.DB.db.prepare("SELECT COUNT(*) AS n FROM reports").get().n, 1);
  assert.equal(e.DB.db.prepare("SELECT COUNT(*) AS n FROM participants").get().n, 1);
  assert.equal(e.PHOTOS.m.size, 1);
  assert.equal((await call(e, "GET", "/api/state", { token })).status, 401);
});

test("spam protection: honeypot, new codes wait, site-wide hourly caps", async () => {
  const e = env();
  const token = await session(e);
  const hp = await call(e, "POST", "/api/reports", { token, body: reportForm({ ...good, website: "http://spam" }) });
  assert.equal(hp.status, 201, "looks accepted");
  assert.equal(e.DB.db.prepare("SELECT COUNT(*) AS n FROM reports").get().n, 0, "but nothing is stored");
  const slow = { ...env(), MIN_SESSION_AGE_S: "60" };
  const t2 = await session(slow);
  assert.equal((await call(slow, "POST", "/api/reports", { token: t2, body: reportForm(good) })).status, 429);
  const capped = { ...env(), MAX_SESSIONS_PER_HOUR: "2" };
  await session(capped); await session(capped);
  assert.equal((await call(capped, "POST", "/api/sessions")).status, 429);
  const busy = { ...env(), MAX_REPORTS_PER_HOUR: "1", MAX_REPORTS_PER_DAY: "10" };
  const a = await session(busy), b = await session(busy);
  assert.equal((await call(busy, "POST", "/api/reports", { token: a, body: reportForm(good) })).status, 201);
  assert.equal((await call(busy, "POST", "/api/reports", { token: b, body: reportForm(good) })).status, 429);
});

test("unknown routes are 404", async () => {
  const e = env();
  assert.equal((await call(e, "GET", "/api/nope")).status, 404);
  assert.equal((await call(e, "GET", "/api/sessions")).status, 404);
});
