#!/usr/bin/env python3
# build-content.py: turns the Validation Handbook's sources into the data the
# validate site runs on, so a kit rebuild updates the site.
#
#   python3 web/validate/tools/build-content.py [out-dir]   (default web/validate/public)
#
# Reads docs/validation/handbook/{front,families,tests,back}/*.md with the same
# parser and Markdown renderer as the PDF (docs/validation/tools/kitlib.py and
# mdlib.py), docs/validation/images/*.png, build/kit-results.json if a kit build
# left one, and web/validate/data/controllers.json. Writes:
#
#   <out>/content.json      every page, split into what each level shows
#   <out>/images/*.png      the heightmaps the tests show
#
# How a test page is split into levels: "What to check at Level 0" goes with
# Level 0, "Setup" with the first level that moves the machine. Each item of the
# "Steps" list goes with the levels it names ("Level 3", "Levels 0, 1 and 3",
# "air cut" = 1); an item that names none goes with the item before it. "Pass
# criteria" is shown at the test's last level and becomes the report form's
# measurement rows. "Failure and what to report" is shown in the report form.
#
# It writes files only. SPDX-License-Identifier: GPL-3.0-or-later

import datetime, glob, json, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
WEB = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(WEB))
sys.path.insert(0, os.path.join(ROOT, "docs", "validation", "tools"))
from kitlib import BUILD, HANDBOOK, IMAGES, read_page, tests  # noqa: E402
from mdlib import inline, markdown  # noqa: E402

OUT = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(WEB, "public")
RESULTS_PATH = os.path.join(BUILD, "kit-results.json")
RESULTS = json.load(open(RESULTS_PATH)) if os.path.exists(RESULTS_PATH) else {}
CONTROLLERS = json.load(open(os.path.join(WEB, "data", "controllers.json")))["controllers"]
FEATURES = {"rotary", "rotary-driven", "rotary-hand", "g93", "form-bits"}


def fail(msg):
    sys.exit(f"build-content: {msg}")


# ------------------------------------------------------------------ splitting

def sections(body):
    """[(heading or None, markdown)] split at '## ' headings."""
    out, head, buf = [], None, []
    for line in body.split("\n"):
        m = re.match(r"## (.*)", line)
        if m:
            if head is not None or "".join(buf).strip():
                out.append((head, "\n".join(buf).strip()))
            head, buf = m.group(1).strip(), []
        else:
            buf.append(line)
    if head is not None or "".join(buf).strip():
        out.append((head, "\n".join(buf).strip()))
    return out


def mentioned_levels(text):
    """The levels an item names: 'Level 3', 'Levels 0, 1 and 3', 'Levels 1-3', 'air cut'."""
    found = set()
    for m in re.finditer(r"\bLevels? ((?:\d(?:\s*(?:,|and|or|to|–|-)\s*)?)+)", text):
        nums = [int(n) for n in re.findall(r"\d", m.group(1))]
        if re.search(r"\d\s*(?:to|–|-)\s*\d", m.group(1)) and len(nums) == 2:
            nums = list(range(nums[0], nums[1] + 1))
        found.update(nums)
    if re.search(r"\bair[- ]cut", text, re.I) and not re.search(r"--air-cut", text):
        found.add(1)
    return found


def split_list(md, levels, default):
    """Splits a section's Markdown into chunks, each with the levels it belongs to.

    Top-level ordered list items are chunks of their own (keeping their number);
    other blocks (a paragraph, a table) join the item before them, or the section's
    default levels if they come first."""
    chunks, cur = [], None          # chunk: {"md": [...], "n": item number or None}
    for line in md.split("\n"):
        m = re.match(r"(\d+)\. ", line)
        if m:
            cur = {"md": [line], "n": int(m.group(1))}
            chunks.append(cur)
        elif cur is None:
            cur = {"md": [line], "n": None}
            chunks.append(cur)
        else:
            cur["md"].append(line)
    named = [set(l for l in mentioned_levels("\n".join(c["md"])) if l in levels) for c in chunks]
    out, prev = [], set(default)
    if not any(named):
        named = [set(default)] * len(chunks)
    for c, lv in zip(chunks, named):
        lv = lv or prev
        prev = lv
        html_ = markdown("\n".join(c["md"]).strip(), shift=1)
        if c["n"] is not None:
            html_ = html_.replace("<ol>", f'<ol start="{c["n"]}">', 1)
        out.append({"levels": sorted(lv), "html": html_})
    return out


def table_rows(md):
    """The rows of the first pipe table in md, as dicts keyed by lower-case header."""
    lines = [l for l in md.split("\n") if l.startswith("|")]
    if len(lines) < 3:
        return []
    cells = [[c.strip() for c in l.strip().strip("|").split("|")] for l in lines]
    head = [h.lower() for h in cells[0]]
    return [dict(zip(head, r + [""] * (len(head) - len(r)))) for r in cells[2:]]


def criteria(md, source=""):
    rows = []
    for r in table_rows(md):
        check = r.get("check") or r.get("feature (cut on the line, 1/4 in bit, 0.5 mm deep)") or next(iter(r.values()), "")
        if not check:
            continue
        rows.append({"check": check, "checkHtml": inline(check), "target": inline(r.get("target", "")),
                     "tolerance": inline(r.get("tolerance", "")), "source": source})
    return rows


def warnings_in(md):
    """Each '> **Warning.** …' callout, as HTML."""
    out, buf = [], []
    for line in md.split("\n") + [""]:
        if line.startswith(">"):
            buf.append(line)
        elif buf:
            text = "\n".join(buf)
            if re.search(r"\*\*(Warning|Danger|Stop|Safety)", text):
                out.append(markdown(text))
            buf = []
    return out


def level_sections(body):
    """05-levels.md: {level: html} plus the tolerances table."""
    out, tol = {}, ""
    for head, md in sections(body):
        if not head:
            continue
        m = re.match(r"Level (\d)", head)
        if m:
            out[m.group(1)] = {"title": head, "html": markdown(md, shift=1)}
        elif head.lower().startswith("tolerances"):
            tol = markdown(md, shift=1)
    return out, tol


def kit_output(tid):
    entry = RESULTS.get(tid)
    if not entry:
        return []
    out = []
    for c in entry.get("commands", []):
        lines = []
        for line in c["output"].splitlines():
            line = re.sub(r" -> \S.*$", lambda m: " -> " + os.path.basename(m.group(0)[4:]), line)
            lines.append(line if len(line) < 400 else line[:397] + "…")
        out.append({"command": c["command"], "exit": c["exit"], "output": "\n".join(lines[:60])})
    return out


# ------------------------------------------------------------------ build

def page(path):
    meta, body = read_page(path)
    sid = os.path.splitext(os.path.basename(path))[0]
    title = meta.get("title") or re.search(r"^# (.*)$", body, re.M).group(1)
    body = re.sub(r"^# .*\n", "", body, count=1, flags=re.M)
    return meta, sid, title, body


def checklist(md):
    return [inline(re.sub(r"^\s*- \[ \] ", "", l)) for l in md.split("\n") if re.match(r"\s*- \[ \] ", l)]


def build():
    front, safety, levels_info, tolerances = [], None, {}, ""
    for path in sorted(glob.glob(os.path.join(HANDBOOK, "front", "*.md"))):
        meta, sid, title, body = page(path)
        front.append({"id": sid, "title": title, "html": markdown(body, shift=1)})
        if sid.endswith("safety"):
            safety = {"id": sid, "title": title, "html": markdown(body, shift=1), "checklist": checklist(body)}
        if sid.endswith("levels"):
            levels_info, tolerances = level_sections(body)
    if not safety or not safety["checklist"]:
        fail("no safety page with a checklist in handbook/front/")
    if sorted(levels_info) != ["0", "1", "2", "3"]:
        fail(f"handbook/front/*levels.md must have Level 0–3 sections, found {sorted(levels_info)}")

    back = []
    for path in sorted(glob.glob(os.path.join(HANDBOOK, "back", "*.md"))):
        meta, sid, title, body = page(path)
        if "{{RESULTS_LOG}}" in body:
            body = body.replace("{{RESULTS_LOG}}", "")
        back.append({"id": sid, "title": title, "html": markdown(body, shift=1)})

    families, common = [], {}
    for path in sorted(glob.glob(os.path.join(HANDBOOK, "families", "*.md"))):
        meta, sid, title, body = page(path)
        fam = meta.get("family")
        intro, extra = [], []
        for head, md in sections(body):
            if head and "common procedure" in head.lower():
                common[fam] = md
            elif head:
                extra.append(f"## {head}\n\n{md}")
            else:
                intro.append(md)
        requires = [r.strip() for r in meta.get("requires", "").split(",") if r.strip()]
        for r in requires:
            if r not in FEATURES:
                fail(f"{path}: unknown requires '{r}'")
        families.append({"family": fam, "title": title, "requires": requires,
                         "html": markdown("\n\n".join(intro + extra), shift=1), "warnings": warnings_in(body)})
    fam_ids = {f["family"] for f in families}

    ctl_ids = {c["id"] for c in CONTROLLERS}
    out_tests, seen_ctl = [], {}
    for meta, body in tests():
        tid = meta["id"]
        if meta.get("family") not in fam_ids:
            fail(f"{tid}: family '{meta.get('family')}' has no page")
        levels = [int(x) for x in re.findall(r"\d", meta.get("levels", ""))]
        if not levels:
            fail(f"{tid}: no levels")
        machine = [l for l in levels if l >= 1]
        first_machine = machine[0] if machine else levels[0]
        requires = [r.strip() for r in meta.get("requires", "").split(",") if r.strip()]
        for r in requires:
            if r not in FEATURES:
                fail(f"{tid}: unknown requires '{r}'")
        ctl = meta.get("controller")
        if ctl:
            if ctl not in ctl_ids:
                fail(f"{tid}: controller '{ctl}' isn't in data/controllers.json")
            seen_ctl[ctl] = tid
        per_level = {str(l): [] for l in levels}
        crit, crit_intro, failure, setup_html = [], "", "", ""
        if meta.get("family") in common:
            for chunk in split_list(common[meta["family"]], levels, [first_machine]):
                for l in chunk["levels"]:
                    per_level[str(l)].append({"kind": "common", "html": chunk["html"]})
            crit += criteria(common[meta["family"]], "common")
        for head, md in sections(body):
            h = (head or "").lower()
            if h.startswith("what to check at level 0"):
                per_level[str(levels[0])].append({"kind": "check0", "title": head, "html": markdown(md, shift=1)})
            elif h == "setup":
                setup_html = markdown(md, shift=1)
                per_level[str(first_machine)].insert(0, {"kind": "setup", "title": head, "html": setup_html})
            elif h == "steps":
                for chunk in split_list(md, levels, [first_machine]):
                    for l in chunk["levels"]:
                        per_level[str(l)].append({"kind": "step", "html": chunk["html"]})
            elif h.startswith("pass criteria"):
                crit += criteria(md, "page")
                crit_intro = markdown(md, shift=1)
            elif h.startswith("failure"):
                failure = markdown(md, shift=1)
            elif head:
                per_level[str(levels[0])].append({"kind": "other", "title": head, "html": markdown(md, shift=1)})
        images = [os.path.basename(p) for p in sorted(glob.glob(os.path.join(IMAGES, f"{tid}*.png")))]
        status = meta.get("status", "Not yet run on a real machine")
        out_tests.append({
            "id": tid, "title": meta["title"], "family": meta["family"], "levels": levels,
            "controller": ctl, "requires": requires,
            "validates": inline(meta.get("validates", "")), "risk": meta.get("risk", ""),
            "time": meta.get("time", ""), "stock": inline(meta.get("stock", "")), "bits": inline(meta.get("bits", "")),
            "status": inline(status), "runOnMachine": not status.lower().startswith("not yet run"),
            "optional": "(optional)" in meta["title"].lower(),
            "projects": meta.get("projects", []), "commands": meta.get("commands", []),
            "refused": meta.get("refused", []), "manual": meta.get("manual", []),
            "images": images, "warnings": warnings_in(body), "perLevel": per_level,
            "criteria": crit, "criteriaHtml": crit_intro, "failureHtml": failure, "kitOutput": kit_output(tid),
        })
    missing = ctl_ids - set(seen_ctl)
    if missing:
        fail(f"controllers with no test page: {sorted(missing)}")
    controllers = [dict(c, test=seen_ctl[c["id"]]) for c in CONTROLLERS]

    commit = subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, capture_output=True,
                            text=True).stdout.strip() or "unknown"
    return {
        "built": datetime.date.today().isoformat(), "commit": commit,
        "handbookPdf": "https://github.com/NativeCAM/NativeCAM/raw/main/docs/validation/NativeCAM-Validation-Handbook.pdf",
        "reportingIssues": "https://github.com/NativeCAM/NativeCAM/issues",
        "front": front, "safety": safety, "levels": levels_info, "tolerances": tolerances, "back": back,
        "families": families, "tests": out_tests, "controllers": controllers,
    }


def main():
    content = build()
    os.makedirs(os.path.join(OUT, "images"), exist_ok=True)
    wanted = {i for t in content["tests"] for i in t["images"]}
    for old in glob.glob(os.path.join(OUT, "images", "*.png")):
        if os.path.basename(old) not in wanted:
            os.remove(old)
    for name in wanted:
        shutil.copy2(os.path.join(IMAGES, name), os.path.join(OUT, "images", name))
    with open(os.path.join(OUT, "content.json"), "w", encoding="utf-8") as f:
        json.dump(content, f, ensure_ascii=False, indent=1)
    print(f"Wrote {os.path.join(OUT, 'content.json')}: {len(content['tests'])} tests, "
          f"{len(content['families'])} families, {len(wanted)} images"
          + ("" if RESULTS else " (no build/kit-results.json: run build-kit.sh for the printed output)"))


if __name__ == "__main__":
    main()
