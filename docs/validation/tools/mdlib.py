# mdlib.py: the small Markdown subset the Validation Handbook is written in,
# shared by build-handbook.py (the PDF) and web/validate's content builder.
#
# #–#### headings, paragraphs, - and 1. lists (nested by indent), pipe tables,
# ``` code blocks, > callouts, **bold**, *italic*, `code` and [links](url).
#
# SPDX-License-Identifier: GPL-3.0-or-later

import html, re

def inline(s):
    s = html.escape(s, quote=False)
    codes = []

    def keep(m):
        codes.append("<code>" + m.group(1) + "</code>")
        return f"\x00{len(codes) - 1}\x00"
    s = re.sub(r"`([^`]+)`", keep, s)
    s = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r'<a href="\2">\1</a>', s)
    s = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", s)
    s = re.sub(r"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])", r"<em>\1</em>", s)
    s = s.replace("[ ]", '<span class="box"></span>')
    return re.sub(r"\x00(\d+)\x00", lambda m: codes[int(m.group(1))], s)


def table(rows):
    cells = [[c.strip() for c in r.strip().strip("|").split("|")] for r in rows]
    head, body = cells[0], [r for r in cells[2:]]
    fill = [h.lower() in ("measured", "result", "✓", "pass", "pass?", "notes", "initials", "date", "value", "answer",
                          "count", "name", "signature") for h in head]
    wide = len(head) <= 3
    out = ['<table class="md"><thead><tr>' + "".join(f"<th>{inline(h)}</th>" for h in head) + "</tr></thead><tbody>"]
    for r in body:
        r = r + [""] * (len(head) - len(r))
        out.append("<tr>" + "".join(
            f'<td class="{("fill" + (" wide" if wide else "")) if fill[i] and not c else ""}">{inline(c)}</td>'
            for i, c in enumerate(r)) + "</tr>")
    out.append("</tbody></table>")
    return "".join(out)


def lists(lines):
    """Nested lists from lines with their indents."""
    out, stack = [], []
    for line in lines:
        indent = len(line) - len(line.lstrip())
        text = line.strip()
        ordered = bool(re.match(r"\d+\. ", text))
        item = re.sub(r"^(\d+\.|[-*]) ", "", text)
        while stack and indent < stack[-1][0]:
            out.append(f"</li></{stack.pop()[1]}>")
        if not stack or indent > stack[-1][0]:
            tag = "ol" if ordered else "ul"
            cls = ' class="check"' if item.startswith("[ ]") else ""
            out.append(f"<{tag}{cls}><li>")
            stack.append((indent, tag))
        else:
            out.append("</li><li>")
        out.append(inline(item))
    while stack:
        out.append(f"</li></{stack.pop()[1]}>")
    return "".join(out)


def markdown(text, shift=0):
    lines = text.split("\n")
    out, i = [], 0
    while i < len(lines):
        line = lines[i]
        if not line.strip():
            i += 1
            continue
        if line.startswith("```"):
            j = i + 1
            while j < len(lines) and not lines[j].startswith("```"):
                j += 1
            out.append("<pre>" + html.escape("\n".join(lines[i + 1:j])) + "</pre>")
            i = j + 1
            continue
        m = re.match(r"(#{1,4}) (.*)", line)
        if m:
            level = min(len(m.group(1)) + shift, 6)
            out.append(f"<h{level}>{inline(m.group(2))}</h{level}>")
            i += 1
            continue
        if line.startswith("|"):
            j = i
            while j < len(lines) and lines[j].startswith("|"):
                j += 1
            out.append(table(lines[i:j]))
            i = j
            continue
        if line.startswith(">"):
            j = i
            while j < len(lines) and lines[j].startswith(">"):
                j += 1
            inner = "\n".join(l[1:].lstrip() if l.startswith("> ") or l == ">" else l[1:] for l in lines[i:j])
            kind = "warn" if re.match(r"\*\*(Warning|Danger|Stop|Safety)", inner) else "note"
            out.append(f'<div class="callout {kind}">{markdown(inner)}</div>')
            i = j
            continue
        if re.match(r"\s*([-*]|\d+\.) ", line):
            j = i
            while j < len(lines) and (re.match(r"\s*([-*]|\d+\.) ", lines[j]) or
                                      (lines[j].startswith("   ") and lines[j].strip())):
                j += 1
            block, merged = lines[i:j], []
            for b in block:
                if re.match(r"\s*([-*]|\d+\.) ", b) or not merged:
                    merged.append(b)
                else:
                    merged[-1] += " " + b.strip()
            out.append(lists(merged))
            i = j
            continue
        j = i
        while j < len(lines) and lines[j].strip() and not re.match(r"(#{1,4} |\||>|```|\s*([-*]|\d+\.) )", lines[j]):
            j += 1
        out.append("<p>" + inline(" ".join(l.strip() for l in lines[i:j])) + "</p>")
        i = j
    return "\n".join(out)

