import Foundation

/// The label stock a part label page is laid out for (#179).
public enum LabelTemplate: String, Codable, CaseIterable, Sendable, Hashable {
    /// 2" × 4", 10 to a US Letter sheet (2 across, 5 down): the default.
    case sheet2x4 = "2x4"
    /// 1" × 2-5/8", 30 to a US Letter sheet (3 across, 10 down): address-label size.
    case sheet1x2_625 = "1x2-5/8"
    /// 4" × 6", one to a page: a roll for a label printer.
    case roll4x6 = "4x6"

    public var label: String {
        switch self {
        case .sheet2x4: "2\" × 4\" (10 per Letter sheet)"
        case .sheet1x2_625: "1\" × 2-5/8\" (30 per Letter sheet)"
        case .roll4x6: "4\" × 6\" (roll, one per label)"
        }
    }

    /// Inches: the page, the label, how many across and down, the page's top and left margins, and the gaps between.
    struct Layout {
        var page: (w: Double, h: Double)
        var label: (w: Double, h: Double)
        var columns: Int, rows: Int
        var top: Double, left: Double
        var columnGap: Double, rowGap: Double
        var perPage: Int { columns * rows }
    }

    var layout: Layout {
        switch self {
        case .sheet2x4: Layout(page: (8.5, 11), label: (4, 2), columns: 2, rows: 5, top: 0.5, left: 0.15625, columnGap: 0.1875, rowGap: 0)
        case .sheet1x2_625: Layout(page: (8.5, 11), label: (2.625, 1), columns: 3, rows: 10, top: 0.5, left: 0.1875, columnGap: 0.125, rowGap: 0)
        case .roll4x6: Layout(page: (4, 6), label: (4, 6), columns: 1, rows: 1, top: 0, left: 0, columnGap: 0, rowGap: 0)
        }
    }
}

/// How part labels are printed, kept with the project (`Project.labelSettings`). Optional and changes no cut, so it
/// doesn't raise the file format: an older build drops it.
public struct LabelSettings: Codable, Sendable, Hashable {
    public var template: LabelTemplate = .sheet2x4
    /// A QR code of the label's text (no URL), off to start with.
    public var qrCode = false

    public init(template: LabelTemplate = .sheet2x4, qrCode: Bool = false) {
        self.template = template
        self.qrCode = qrCode
    }

    private enum CodingKeys: String, CodingKey { case template, qrCode }

    /// Lenient: a template a later build added reads as the default, so the project still opens.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        template = (try? c.decodeIfPresent(LabelTemplate.self, forKey: .template)) ?? .sheet2x4
        qrCode = try c.decodeIfPresent(Bool.self, forKey: .qrCode) ?? false
    }
}

/// A page of labels, one per part cut free, for whoever takes the parts off the sheet (#179): each with its ID, name,
/// size, sheet, the part's outline and where it was on the sheet, and optionally a QR code of the same text. Built from
/// the nest report, so the labels, the report and the setup sheet give the same IDs.
public enum PartLabels {
    /// The QR code's text: "NativeCAM · <project> · sheet 2 of 3 · 2-07 · Shelf". Names are shortened to fit the
    /// largest code it makes (106 bytes).
    public static func payload(project: String, part: IdentifiedPart, sheets: Int) -> String {
        func text(_ p: String, _ n: String) -> String { "NativeCAM · \(p) · sheet \(part.sheet + 1) of \(sheets) · \(part.id) · \(n)" }
        var p = project, n = part.name
        while text(p, n).utf8.count > QRCode.capacity.last! {
            if p.count > 12 || (p.count > 1 && p.count >= n.count) { p = String(p.dropLast(p.hasSuffix("…") ? 2 : 1)) + "…" }
            else if n.count > 1 { n = String(n.dropLast(n.hasSuffix("…") ? 2 : 1)) + "…" }
            else { break }
        }
        return text(p, n)
    }

    public static func html(_ report: NestReport, material: String, settings: LabelSettings = LabelSettings(), date: Date = Date(),
                            timeZone: TimeZone = .current) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = timeZone
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let when = df.string(from: date)
        let t = settings.template, l = t.layout
        func n(_ v: Double) -> String { String(format: "%.4g", v) }
        var h = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><title>\(esc(report.projectName)) part labels</title>
        <style>
        @page { size: \(n(l.page.w))in \(n(l.page.h))in; margin: 0; }
        * { box-sizing: border-box; }
        body { margin: 0; font: 9pt/1.2 -apple-system, "Helvetica Neue", Helvetica, sans-serif; color: #000; background: #eee; }
        .banner { font-size: 13px; padding: 12px 16px; background: #fff7e0; border-bottom: 1px solid #e0c36a; }
        .page { position: relative; width: \(n(l.page.w))in; height: \(n(l.page.h))in; background: #fff; margin: 16px auto; overflow: hidden; break-after: page; }
        .page:last-child { break-after: auto; }
        .label { position: absolute; width: \(n(l.label.w))in; height: \(n(l.label.h))in; padding: \(t == .sheet1x2_625 ? "0.06in 0.1in" : "0.12in 0.16in"); display: flex; gap: 0.08in; overflow: hidden; }
        .text { flex: 1; min-width: 0; display: flex; flex-direction: column; }
        .id { font-weight: 700; font-size: \(t == .sheet1x2_625 ? "15pt" : t == .roll4x6 ? "40pt" : "24pt"); line-height: 1; letter-spacing: 0.01em; }
        .name { font-weight: 600; font-size: \(t == .sheet1x2_625 ? "8pt" : t == .roll4x6 ? "18pt" : "11pt"); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; margin-top: 0.03in; }
        .meta { color: #222; font-size: \(t == .sheet1x2_625 ? "6.5pt" : t == .roll4x6 ? "11pt" : "8pt"); margin-top: 0.03in; }
        .foot { margin-top: auto; color: #555; font-size: \(t == .sheet1x2_625 ? "5.5pt" : t == .roll4x6 ? "9pt" : "6.5pt"); }
        .pics { display: flex; flex-direction: \(t == .roll4x6 ? "column" : "row"); gap: 0.06in; align-items: center; }
        .roll { flex-direction: column; } .roll .text { flex: none; } .roll .foot { margin-top: 0.08in; }
        .roll .pics { flex: 1; justify-content: space-evenly; }
        .stack { display: flex; flex-direction: column; gap: 0.06in; }
        .row { display: flex; gap: 0.12in; }
        .nw { white-space: nowrap; }
        svg { display: block; }
        @media print { body { background: #fff; } .banner { display: none; } .page { margin: 0; } }
        </style></head><body>
        <div class="banner"><b>Print at 100 %</b> (Actual size, no scaling, no margins) on \(esc(t.label)) labels. \(report.parts.count) label\(report.parts.count == 1 ? "" : "s") for \(esc(report.projectName)), \(esc(when)). IDs are for the job as exported then: nest again and they change.</div>

        """
        guard !report.isRotary, !report.parts.isEmpty else {
            return h + "<p style=\"padding:16px\">\(report.isRotary ? "No parts on a rotary job." : "No parts cut free to label.")</p>\n</body></html>\n"
        }
        let sheets = report.sheets.count
        for (i, part) in report.parts.enumerated() {
            let slot = i % l.perPage
            if slot == 0 { h += (i == 0 ? "" : "</div>\n") + "<div class=\"page\">\n" }
            let col = slot % l.columns, row = slot / l.columns
            let x = l.left + Double(col) * (l.label.w + l.columnGap), y = l.top + Double(row) * (l.label.h + l.rowGap)
            h += "<div class=\"label\(t == .roll4x6 ? " roll" : "")\" style=\"left:\(n(x))in;top:\(n(y))in\">\n"
            h += label(part, report: report, sheets: sheets, material: material, when: when, settings: settings)
            h += "</div>\n"
        }
        return h + "</div>\n</body></html>\n"
    }

    /// One label's text and pictures.
    static func label(_ part: IdentifiedPart, report: NestReport, sheets: Int, material: String, when: String, settings: LabelSettings) -> String {
        let t = settings.template
        var h = "<div class=\"text\">\n<div class=\"id\">\(esc(part.id))</div>\n<div class=\"name\">\(esc(part.name))</div>\n"
        let sheetText = "Sheet \(part.sheet + 1) of \(sheets)"
        let tiles = part.tiles.isEmpty ? "" : " · tile\(part.tiles.count == 1 ? "" : "s") \(part.tiles.map { String($0 + 1) }.joined(separator: ", "))"
        h += "<div class=\"meta\"><span class=\"nw\">\(report.size(part.bounds.size))</span> · <span class=\"nw\">\(sheetText)\(tiles)</span></div>\n"
        if let inside = part.insideOf { h += "<div class=\"meta\">In the hole of <span class=\"nw\">\(esc(inside))</span></div>\n" }
        if t != .sheet1x2_625 {
            h += "<div class=\"meta\">\(esc(material)), \(report.len(report.thickness))</div>\n"
            h += "<div class=\"foot\">\(esc(report.projectName)) · \(esc(when))</div>\n"
        } else {
            h += "<div class=\"foot\">\(esc(report.projectName))</div>\n"
        }
        h += "</div>\n<div class=\"pics\">\n"
        let sheet = report.sheets.first { $0.index == part.sheet }
        let qr = settings.qrCode ? QRCode(payload(project: report.projectName, part: part, sheets: sheets)) : nil
        switch t {
        case .sheet1x2_625:
            // Room for one picture: the QR code when it's asked for, else where the part was on the sheet.
            if let qr { h += qrSVG(qr, box: 0.8) } else if let sheet { h += thumbnail(part, sheet: sheet, box: 0.8) }
        case .sheet2x4:
            // The part over where it was on the sheet, then the QR code.
            h += "<div class=\"stack\">\n" + outline(part, box: 0.82) + (sheet.map { thumbnail(part, sheet: $0, box: 0.82) } ?? "") + "</div>\n"
            if let qr { h += qrSVG(qr, box: 1.1) }
        case .roll4x6:
            h += outline(part, box: 2.2)
            h += "<div class=\"row\">\n" + (sheet.map { thumbnail(part, sheet: $0, box: 1.5) } ?? "") + (qr.map { qrSVG($0, box: 1.5) } ?? "") + "</div>\n"
        }
        return h + "</div>\n"
    }

    static func n(_ v: Double) -> String { String(format: "%.2f", v) }

    /// The part's outline and holes, filling a `box` inch square, the right way up.
    static func outline(_ part: IdentifiedPart, box: Double) -> String {
        let b = part.bounds
        let side = max(b.width, b.height) * 1.06
        let pad = (side - b.width) / 2, padY = (side - b.height) / 2
        let stroke = side / 90
        var d = ""
        for line in part.outlines + part.holes where line.count >= 2 {
            d += "M" + line.points.map { "\(n($0.x - b.min.x + pad)) \(n(b.max.y - $0.y + padY))" }.joined(separator: "L") + "Z"
        }
        return "<svg width=\"\(String(format: "%.2f", box))in\" height=\"\(String(format: "%.2f", box))in\" viewBox=\"0 0 \(n(side)) \(n(side))\">"
            + "<path d=\"\(d)\" fill=\"#ddd\" fill-rule=\"evenodd\" stroke=\"#000\" stroke-width=\"\(n(stroke))\"/></svg>\n"
    }

    /// The sheet from above with every part on it in outline and this one filled: where it came from.
    static func thumbnail(_ part: IdentifiedPart, sheet: NestReport.Sheet, box: Double) -> String {
        let w = sheet.size.x, hgt = sheet.size.y
        let side = max(w, hgt) * 1.04
        let ox = (side - w) / 2, oy = (side - hgt) / 2
        let stroke = side / 120
        func path(_ lines: [Polyline]) -> String {
            lines.filter { $0.count >= 2 }.map { l in
                "M" + l.points.map { "\(n($0.x + ox)) \(n(hgt - $0.y + oy))" }.joined(separator: "L") + "Z"
            }.joined()
        }
        let others = sheet.parts.filter { $0.id != part.id }.flatMap(\.outlines)
        return "<svg width=\"\(String(format: "%.2f", box))in\" height=\"\(String(format: "%.2f", box))in\" viewBox=\"0 0 \(n(side)) \(n(side))\">"
            + "<rect x=\"\(n(ox))\" y=\"\(n(oy))\" width=\"\(n(w))\" height=\"\(n(hgt))\" fill=\"#fff\" stroke=\"#000\" stroke-width=\"\(n(stroke))\"/>"
            + (others.isEmpty ? "" : "<path d=\"\(path(others))\" fill=\"none\" stroke=\"#888\" stroke-width=\"\(n(stroke * 0.7))\"/>")
            + "<path d=\"\(path(part.outlines))\" fill=\"#000\"/></svg>\n"
    }

    /// The QR code in a `box` inch square, its 4-module quiet zone included.
    static func qrSVG(_ qr: QRCode, box: Double) -> String {
        let side = qr.size + 8
        return "<svg width=\"\(String(format: "%.2f", box))in\" height=\"\(String(format: "%.2f", box))in\" viewBox=\"0 0 \(side) \(side)\" shape-rendering=\"crispEdges\">"
            + "<rect width=\"\(side)\" height=\"\(side)\" fill=\"#fff\"/><path d=\"\(qr.svgPath(x: 4, y: 4, module: 1))\" fill=\"#000\"/></svg>\n"
    }

    static func esc(_ s: String) -> String { SetupSheet.esc(s) }
}
