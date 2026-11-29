// report.js: the result form's rules, shared by the page and the Pages Functions,
// so what the browser lets through is exactly what the server accepts.
//
// A report follows the handbook's "Reporting a result": the test and level, what
// happened, the measurements against the page's pass criteria, the setup
// (controller and version, sender, units, tool change, NativeCAM build), notes,
// and photos. Contact details are optional.
//
// SPDX-License-Identifier: GPL-3.0-or-later

export const LIMITS = {
  text: 4000,          // what happened, notes
  short: 200,          // one-line fields
  measurements: 60,    // rows
  photos: 6,
  photoBytes: 8 * 1024 * 1024,
  stateBytes: 128 * 1024,
};

export const PHOTO_TYPES = ["image/jpeg", "image/png"];

const TEST_ID = /^VH-[A-Z0-9]{2,4}-\d{2}$/;

function str(v, max, name, errors, required = false) {
  if (v == null || v === "") {
    if (required) errors.push(`${name} is required`);
    return "";
  }
  if (typeof v !== "string") {
    errors.push(`${name} must be text`);
    return "";
  }
  const s = v.trim();
  if (s.length > max) errors.push(`${name} is longer than ${max} characters`);
  return s.slice(0, max);
}

// Checks and normalises a report. Returns { report, errors }.
export function validateReport(input, content = null) {
  const errors = [];
  const r = input && typeof input === "object" ? input : {};
  const out = {};
  out.testId = str(r.testId, 20, "testId", errors, true);
  if (out.testId && !TEST_ID.test(out.testId)) errors.push("testId isn't a handbook test ID");
  const test = content?.tests?.find((t) => t.id === out.testId);
  if (content && out.testId && !test) errors.push(`no test ${out.testId}`);
  out.level = Number.isInteger(r.level) ? r.level : NaN;
  if (!(out.level >= 0 && out.level <= 3)) errors.push("level must be 0, 1, 2 or 3");
  else if (test && !test.levels.includes(out.level)) errors.push(`${out.testId} has no Level ${out.level}`);
  out.outcome = r.outcome === "pass" || r.outcome === "fail" ? r.outcome : "";
  if (!out.outcome) errors.push("outcome must be pass or fail");
  out.whatHappened = str(r.whatHappened, LIMITS.text, "What happened", errors, out.outcome === "fail");
  out.stoppedAtLine = str(r.stoppedAtLine, LIMITS.short, "Line the controller stopped at", errors);
  out.postOutput = str(r.postOutput, LIMITS.text, "post's output", errors);
  out.notes = str(r.notes, LIMITS.text, "Notes", errors);
  out.safety = r.safety === true;
  out.material = str(r.material, LIMITS.short, "Material", errors);

  const m = Array.isArray(r.measurements) ? r.measurements : [];
  if (m.length > LIMITS.measurements) errors.push(`at most ${LIMITS.measurements} measurement rows`);
  out.measurements = m.slice(0, LIMITS.measurements).map((row, i) => ({
    check: str(row?.check, LIMITS.short, `measurement ${i + 1}`, errors),
    target: str(row?.target, LIMITS.short, `target ${i + 1}`, errors),
    tolerance: str(row?.tolerance, LIMITS.short, `tolerance ${i + 1}`, errors),
    measured: str(row?.measured, LIMITS.short, `measured ${i + 1}`, errors),
    ok: row?.ok === true ? true : row?.ok === false ? false : null,
  })).filter((row) => row.measured || row.ok !== null);

  const s = r.setup && typeof r.setup === "object" ? r.setup : {};
  out.setup = {};
  for (const k of ["machine", "controller", "controllerVersion", "sender", "units", "toolChange", "spindle", "nativecamBuild", "rotary", "travel"]) {
    out.setup[k] = str(s[k], LIMITS.short, `setup ${k}`, errors);
  }

  const c = r.contact && typeof r.contact === "object" ? r.contact : {};
  out.contact = { name: str(c.name, 100, "Name", errors), email: str(c.email, 200, "Email", errors), github: str(c.github, 40, "GitHub user", errors) };
  if (out.contact.email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(out.contact.email)) errors.push("Email doesn't look like an address");
  if (out.contact.github && !/^[A-Za-z0-9-]{1,39}$/.test(out.contact.github)) errors.push("GitHub user isn't a GitHub user name");
  if (!out.contact.name && !out.contact.email && !out.contact.github) out.contact = null;
  return { report: out, errors };
}

// Checks one photo's declared type and size (the server also checks its bytes).
export function photoProblem(file) {
  if (!file) return "no file";
  if (!PHOTO_TYPES.includes(file.type)) return `${file.name || "photo"}: only JPEG and PNG photos`;
  if (file.size > LIMITS.photoBytes) return `${file.name || "photo"}: larger than 8 MB`;
  if (file.size === 0) return `${file.name || "photo"}: empty`;
  return null;
}

// The photo's real type from its first bytes, or null.
export function sniffImage(bytes) {
  const b = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  if (b.length > 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return "image/jpeg";
  if (b.length > 8 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47 && b[4] === 0x0d && b[5] === 0x0a && b[6] === 0x1a && b[7] === 0x0a) return "image/png";
  return null;
}

// Removes metadata that can say where and on what a photo was taken: a JPEG's
// APP1–APP15 segments (EXIF, XMP, GPS) and COM comments, and a PNG's text and
// eXIf chunks. Image data is untouched. Returns null if the file is malformed.
export function stripMetadata(bytes) {
  const b = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  const type = sniffImage(b);
  if (type === "image/jpeg") {
    const parts = [b.subarray(0, 2)];
    let i = 2, scan = false;
    while (i + 4 <= b.length) {
      if (b[i] !== 0xff) return null;
      const marker = b[i + 1];
      if (marker === 0xda) { parts.push(b.subarray(i)); scan = true; break; } // start of scan: the rest is image data
      if (marker === 0xd8 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) { parts.push(b.subarray(i, i + 2)); i += 2; continue; }
      const len = (b[i + 2] << 8) | b[i + 3];
      if (len < 2 || i + 2 + len > b.length) return null;
      const drop = (marker >= 0xe1 && marker <= 0xef) || marker === 0xfe;
      if (!drop) parts.push(b.subarray(i, i + 2 + len));
      i += 2 + len;
    }
    return scan ? concat(parts) : null;
  }
  if (type === "image/png") {
    const parts = [b.subarray(0, 8)];
    let i = 8;
    const dropped = new Set(["tEXt", "iTXt", "zTXt", "eXIf", "tIME"]);
    while (i + 12 <= b.length) {
      const len = ((b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]) >>> 0;
      const name = String.fromCharCode(b[i + 4], b[i + 5], b[i + 6], b[i + 7]);
      const end = i + 12 + len;
      if (end > b.length) return null;
      if (!dropped.has(name)) parts.push(b.subarray(i, end));
      i = end;
      if (name === "IEND") break;
    }
    return concat(parts);
  }
  return null;
}

function concat(parts) {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
}

// A GitHub issue a maintainer can file from a stored report, in the form
// "Reporting a result" asks for. Nothing files it automatically.
export function issueDraft(report, test = null) {
  const lvl = `Level ${report.level}`;
  const ctl = report.setup?.controller || "unknown controller";
  const verb = report.outcome === "pass" ? "passed" : "failed";
  const first = (report.whatHappened || "").split("\n")[0].slice(0, 80);
  const title = `${report.safety ? "safety: " : ""}${report.testId} ${lvl}: ${report.outcome === "pass" ? `passed on ${ctl}` : first || `failed on ${ctl}`}`;
  const lines = [
    `**Test:** ${report.testId}${test ? ` (${test.title})` : ""}, ${lvl}, ${verb}.`,
    "",
    "### Setup",
    "",
    "| Item | Value |", "|---|---|",
    ...Object.entries(report.setup || {}).filter(([, v]) => v).map(([k, v]) => `| ${k} | ${String(v).replace(/\|/g, "\\|")} |`),
    "",
  ];
  if (report.whatHappened) lines.push("### What happened", "", report.whatHappened, "");
  if (report.stoppedAtLine) lines.push(`Controller stopped at: ${report.stoppedAtLine}`, "");
  if (report.measurements?.length) {
    lines.push("### Measurements", "", "| Check | Target | Tolerance | Measured | ✓ |", "|---|---|---|---|---|");
    for (const m of report.measurements) {
      lines.push(`| ${[m.check, m.target, m.tolerance, m.measured, m.ok === true ? "✓" : m.ok === false ? "✗" : ""].map((x) => String(x || "").replace(/\|/g, "\\|")).join(" | ")} |`);
    }
    lines.push("");
  }
  if (report.postOutput) lines.push("### post's output", "", "```", report.postOutput, "```", "");
  if (report.notes) lines.push("### Notes", "", report.notes, "");
  if (report.photoCount) lines.push(`${report.photoCount} photo(s) stored with report ${report.id}.`, "");
  lines.push(`Reported through validate.nativecam.org${report.contentCommit ? ` (handbook ${report.contentCommit})` : ""}.`);
  return { title: title.slice(0, 200), body: lines.join("\n"), labels: report.safety ? ["safety", "validation"] : ["validation"] };
}
