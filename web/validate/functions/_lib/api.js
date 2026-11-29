// api.js: the validate site's API, as a plain (request, env) handler so tests can
// call it with an in-memory D1 and R2. functions/api/[[path]].js mounts it.
//
//   POST   /api/sessions            a new anonymous participant; returns its resume code
//   GET    /api/state               profile and progress           (Authorization: Bearer <code>)
//   PUT    /api/state               save profile and progress
//   POST   /api/reports             a result: multipart, `report` (JSON) and up to 6 `photo` files
//   GET    /api/reports             the participant's own reports
//   DELETE /api/me                  delete everything stored for the participant
//   GET    /api/admin/reports       maintainers: reports, with an issue draft each (Bearer ADMIN_TOKEN)
//   GET    /api/admin/photos/<id>   maintainers: one photo
//   PATCH  /api/admin/reports/<id>  maintainers: set triage and issue_url
//
// It never creates GitHub issues and never talks to a machine.
//
// SPDX-License-Identifier: GPL-3.0-or-later

import { LIMITS, issueDraft, sniffImage, stripMetadata, validateReport } from "../../public/src/report.js";

const JSON_HEADERS = { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" };

function json(data, status = 200) {
  return new Response(JSON.stringify(data), { status, headers: JSON_HEADERS });
}

function error(status, message, extra = {}) {
  return json({ error: message, ...extra }, status);
}

function randomId(bytes = 16) {
  const b = crypto.getRandomValues(new Uint8Array(bytes));
  return btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function sha256(text) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(d)].map((x) => x.toString(16).padStart(2, "0")).join("");
}

function bearer(request) {
  const m = /^Bearer\s+([A-Za-z0-9_-]{20,100})$/.exec(request.headers.get("authorization") || "");
  return m ? m[1] : null;
}

async function participant(request, env) {
  const token = bearer(request);
  if (!token) return null;
  return env.DB.prepare("SELECT * FROM participants WHERE token_hash = ?").bind(await sha256(token)).first();
}

function safeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

function isAdmin(request, env) {
  const m = /^Bearer\s+(\S+)$/.exec(request.headers.get("authorization") || "");
  return !!(env.ADMIN_TOKEN && env.ADMIN_TOKEN.length >= 24 && m && safeEqual(m[1], env.ADMIN_TOKEN));
}

function parseJSON(text, fallback = null) {
  try { return JSON.parse(text); } catch { return fallback; }
}

let contentCache = null;
async function loadContent(request, env) {
  if (contentCache) return contentCache;
  try {
    const url = new URL("/content.json", request.url);
    const res = env.ASSETS ? await env.ASSETS.fetch(url) : null;
    if (res?.ok) contentCache = await res.json();
  } catch { /* checked without content: IDs and levels are still validated by shape */ }
  return contentCache;
}

// ------------------------------------------------------------------ handlers

// Spam protection without storing IP addresses: site-wide hourly caps on new
// resume codes and reports, a resume code must be a little while old before it
// can report, and a hidden form field that people never fill in (bots do).
async function overHourlyCap(env, table, name, fallback) {
  const max = Number(env[name] || fallback);
  const since = new Date(Date.now() - 3600e3).toISOString();
  const row = await env.DB.prepare(`SELECT COUNT(*) AS n FROM ${table} WHERE created_at > ?`).bind(since).first();
  return (row?.n || 0) >= max;
}

async function createSession(request, env) {
  if (await overHourlyCap(env, "participants", "MAX_SESSIONS_PER_HOUR", 200)) return error(429, "too many new visitors right now: try again in a while");
  const token = randomId(24);
  const now = new Date().toISOString();
  const id = randomId(12);
  await env.DB.prepare("INSERT INTO participants (id, token_hash, created_at, updated_at) VALUES (?, ?, ?, ?)")
    .bind(id, await sha256(token), now, now).run();
  return json({ token, createdAt: now }, 201);
}

async function getState(p) {
  return json({ profile: parseJSON(p.profile), progress: parseJSON(p.progress), updatedAt: p.updated_at });
}

async function putState(request, env, p) {
  const text = await request.text();
  if (text.length > LIMITS.stateBytes) return error(413, "state too large");
  const body = parseJSON(text);
  if (!body || typeof body !== "object") return error(400, "expected JSON");
  const { profile, progress } = body;
  if (profile != null && typeof profile !== "object") return error(400, "profile must be an object");
  if (progress != null && (typeof progress !== "object" || typeof progress.tests !== "object")) return error(400, "progress must have tests");
  const now = new Date().toISOString();
  await env.DB.prepare("UPDATE participants SET profile = ?, progress = ?, updated_at = ? WHERE id = ?")
    .bind(profile == null ? p.profile : JSON.stringify(profile), progress == null ? p.progress : JSON.stringify(progress), now, p.id).run();
  return json({ updatedAt: now });
}

async function postReport(request, env, p) {
  const len = Number(request.headers.get("content-length") || 0);
  if (len > LIMITS.photos * LIMITS.photoBytes + 256 * 1024) return error(413, "upload too large");
  const max = Number(env.MAX_REPORTS_PER_DAY || 40);
  const since = new Date(Date.now() - 86400e3).toISOString();
  const count = await env.DB.prepare("SELECT COUNT(*) AS n FROM reports WHERE participant_id = ? AND created_at > ?").bind(p.id, since).first();
  if ((count?.n || 0) >= max) return error(429, `at most ${max} reports a day`);
  const minAge = Number(env.MIN_SESSION_AGE_S ?? 10);
  if (Date.now() - Date.parse(p.created_at) < minAge * 1000) return error(429, "too fast: try again in a few seconds");
  if (await overHourlyCap(env, "reports", "MAX_REPORTS_PER_HOUR", 300)) return error(429, "too many reports right now: try again in a while");

  let form;
  try { form = await request.formData(); } catch { return error(400, "expected multipart/form-data"); }
  const raw = parseJSON(String(form.get("report") || ""));
  if (!raw) return error(400, "report must be JSON");
  if (raw.website) return json({ id: randomId(12), createdAt: new Date().toISOString(), photos: 0 }, 201); // honeypot: looks accepted, stores nothing
  const { report, errors } = validateReport(raw, await loadContent(request, env));
  const files = form.getAll("photo").filter((f) => typeof f === "object" && f && "arrayBuffer" in f);
  if (files.length > LIMITS.photos) errors.push(`at most ${LIMITS.photos} photos`);
  const photos = [];
  for (const f of files.slice(0, LIMITS.photos)) {
    if (f.size > LIMITS.photoBytes) { errors.push(`${f.name}: larger than 8 MB`); continue; }
    const bytes = new Uint8Array(await f.arrayBuffer());
    const type = sniffImage(bytes);
    if (!type) { errors.push(`${f.name}: not a JPEG or PNG`); continue; }
    const clean = stripMetadata(bytes);
    if (!clean) { errors.push(`${f.name}: couldn't read the image`); continue; }
    photos.push({ type, bytes: clean });
  }
  if (errors.length) return error(400, "the report has problems", { errors });

  const id = randomId(12);
  const now = new Date().toISOString();
  const content = await loadContent(request, env);
  const stmts = [env.DB.prepare(
    "INSERT INTO reports (id, participant_id, created_at, test_id, level, outcome, safety, controller, body, contact, content_commit) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
  ).bind(id, p.id, now, report.testId, report.level, report.outcome, report.safety ? 1 : 0, report.setup.controller || null,
    JSON.stringify({ ...report, contact: undefined }), report.contact ? JSON.stringify(report.contact) : null, content?.commit || null)];
  const stored = [];
  try {
    for (const [i, ph] of photos.entries()) {
      const pid = randomId(12);
      const key = `reports/${id}/${i + 1}-${pid}.${ph.type === "image/png" ? "png" : "jpg"}`;
      await env.PHOTOS.put(key, ph.bytes, { httpMetadata: { contentType: ph.type } });
      stored.push(key);
      stmts.push(env.DB.prepare("INSERT INTO photos (id, report_id, r2_key, content_type, bytes, created_at) VALUES (?, ?, ?, ?, ?, ?)")
        .bind(pid, id, key, ph.type, ph.bytes.length, now));
    }
    await env.DB.batch(stmts);
  } catch (e) {
    for (const key of stored) await env.PHOTOS.delete(key).catch(() => {});
    throw e;
  }
  return json({ id, createdAt: now, photos: photos.length }, 201);
}

async function listOwnReports(env, p) {
  const { results } = await env.DB.prepare(
    "SELECT r.id, r.created_at, r.test_id, r.level, r.outcome, r.safety, (SELECT COUNT(*) FROM photos WHERE report_id = r.id) AS photos FROM reports r WHERE participant_id = ? ORDER BY created_at DESC",
  ).bind(p.id).all();
  return json({ reports: results });
}

async function deleteMe(env, p) {
  const { results } = await env.DB.prepare(
    "SELECT ph.r2_key FROM photos ph JOIN reports r ON ph.report_id = r.id WHERE r.participant_id = ?",
  ).bind(p.id).all();
  for (const { r2_key } of results) await env.PHOTOS.delete(r2_key);
  await env.DB.batch([
    env.DB.prepare("DELETE FROM photos WHERE report_id IN (SELECT id FROM reports WHERE participant_id = ?)").bind(p.id),
    env.DB.prepare("DELETE FROM reports WHERE participant_id = ?").bind(p.id),
    env.DB.prepare("DELETE FROM participants WHERE id = ?").bind(p.id),
  ]);
  return json({ deleted: true, photos: results.length });
}

async function adminReports(request, env, url) {
  const where = [], args = [];
  for (const [col, param] of [["outcome", "outcome"], ["test_id", "test"], ["triage", "triage"]]) {
    const v = url.searchParams.get(param);
    if (v) { where.push(`r.${col} = ?`); args.push(v); }
  }
  const { results } = await env.DB.prepare(
    `SELECT r.*, p.profile FROM reports r JOIN participants p ON p.id = r.participant_id ${where.length ? "WHERE " + where.join(" AND ") : ""} ORDER BY r.created_at DESC LIMIT 500`,
  ).bind(...args).all();
  const content = await loadContent(request, env);
  const out = [];
  for (const r of results) {
    const body = parseJSON(r.body, {});
    const { results: photos } = await env.DB.prepare("SELECT id, content_type, bytes FROM photos WHERE report_id = ?").bind(r.id).all();
    const full = { ...body, id: r.id, photoCount: photos.length, contentCommit: r.content_commit };
    out.push({
      id: r.id, createdAt: r.created_at, testId: r.test_id, level: r.level, outcome: r.outcome, safety: !!r.safety,
      triage: r.triage, issueUrl: r.issue_url, contact: parseJSON(r.contact), report: body, profile: parseJSON(r.profile),
      photos: photos.map((ph) => ({ ...ph, url: `/api/admin/photos/${ph.id}` })),
      issue: issueDraft(full, content?.tests?.find((t) => t.id === r.test_id)),
    });
  }
  return json({ reports: out });
}

async function adminPhoto(env, id) {
  const row = await env.DB.prepare("SELECT r2_key, content_type FROM photos WHERE id = ?").bind(id).first();
  if (!row) return error(404, "no such photo");
  const obj = await env.PHOTOS.get(row.r2_key);
  if (!obj) return error(404, "photo missing from storage");
  return new Response(obj.body, { headers: { "content-type": row.content_type, "cache-control": "private, no-store" } });
}

async function adminPatch(request, env, id) {
  const body = parseJSON(await request.text(), {});
  const triage = ["new", "filed", "duplicate", "not-a-bug"].includes(body.triage) ? body.triage : null;
  const issue = typeof body.issueUrl === "string" && /^https:\/\/github\.com\/NativeCAM\/NativeCAM\/issues\/\d+$/.test(body.issueUrl) ? body.issueUrl : null;
  if (!triage && !issue) return error(400, "give triage (new, filed, duplicate, not-a-bug) or an issueUrl on NativeCAM/NativeCAM");
  const res = await env.DB.prepare("UPDATE reports SET triage = COALESCE(?, triage), issue_url = COALESCE(?, issue_url) WHERE id = ?").bind(triage, issue, id).run();
  return res.meta?.changes === 0 ? error(404, "no such report") : json({ updated: true });
}

// ------------------------------------------------------------------ router

export async function handle(request, env) {
  const url = new URL(request.url);
  const path = url.pathname.replace(/\/+$/, "");
  const method = request.method;
  try {
    if (path === "/api/sessions" && method === "POST") return await createSession(request, env);
    if (path.startsWith("/api/admin/")) {
      if (!isAdmin(request, env)) return error(401, "maintainers only");
      if (path === "/api/admin/reports" && method === "GET") return await adminReports(request, env, url);
      let m = /^\/api\/admin\/photos\/([A-Za-z0-9_-]+)$/.exec(path);
      if (m && method === "GET") return await adminPhoto(env, m[1]);
      m = /^\/api\/admin\/reports\/([A-Za-z0-9_-]+)$/.exec(path);
      if (m && method === "PATCH") return await adminPatch(request, env, m[1]);
      return error(404, "not found");
    }
    const routes = { "GET /api/state": 1, "PUT /api/state": 1, "POST /api/reports": 1, "GET /api/reports": 1, "DELETE /api/me": 1 };
    if (!routes[`${method} ${path}`]) return error(404, "not found");
    const p = await participant(request, env);
    if (!p) return error(401, "unknown or missing resume code");
    if (path === "/api/state") return method === "GET" ? await getState(p) : await putState(request, env, p);
    if (path === "/api/reports") return method === "POST" ? await postReport(request, env, p) : await listOwnReports(env, p);
    return await deleteMe(env, p);
  } catch (e) {
    console.error(e);
    return error(500, "server error");
  }
}
