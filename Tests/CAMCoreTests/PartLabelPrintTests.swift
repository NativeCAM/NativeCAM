import CoreImage
import Foundation
import Testing
@testable import CAMCore

/// Printed part labels (#179): a page per sheet of label stock, one label per part cut free, with an optional QR code
/// of the label's plain text from NativeCAM's own encoder (byte mode, level M, versions 1–6).
struct PartLabelPrintTests {
    typealias L = PartLabelTests

    static let utc = TimeZone(identifier: "UTC")!

    static func shelfReport() throws -> (Project, NestReport) {
        let p = try NestReportTests.shelf()
        return (p, NestReport(project: p, job: CAMEngine.generate(p), gcodeFile: "Shelf.tap", date: GoldenPostTests.date))
    }

    // MARK: QR codes

    /// Reed–Solomon against the worked example in Thonky's QR code tutorial: "HELLO WORLD" at 1-M, whose 16 data
    /// codewords give these 10 error correction codewords.
    @Test func errorCorrectionMatchesThePublishedExample() {
        let data: [UInt8] = [32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17]
        #expect(QRCode.errorCorrection(data, count: 10) == [196, 35, 39, 119, 235, 215, 231, 226, 93, 23])
    }

    /// The smallest version that holds the bytes, up to 106 bytes at version 6; past that, none.
    @Test func versionsAndCapacity() throws {
        #expect(QRCode("hi")?.version == 1)
        #expect(QRCode(String(repeating: "x", count: 14))?.version == 1)
        #expect(QRCode(String(repeating: "x", count: 15))?.version == 2)
        #expect(QRCode(String(repeating: "x", count: 106))?.version == 6)
        #expect(QRCode(String(repeating: "x", count: 107)) == nil)
        // UTF-8: "é" is two bytes.
        #expect(QRCode(String(repeating: "é", count: 53))?.version == 6)
        #expect(QRCode(String(repeating: "é", count: 54)) == nil)
        let q = try #require(QRCode("NativeCAM · 1-01"))
        #expect(q.size == 17 + 4 * q.version && q.modules.count == q.size * q.size)
        // Finder patterns in three corners, the dark module, the timing row.
        for (x, y) in [(0, 0), (q.size - 7, 0), (0, q.size - 7)] {
            #expect(q.isDark(x, y) && q.isDark(x + 6, y + 6) && !q.isDark(x + 1, y + 1) && q.isDark(x + 3, y + 3))
        }
        #expect(q.isDark(8, q.size - 8))
        #expect((8..<(q.size - 8)).allSatisfy { q.isDark($0, 6) == ($0 % 2 == 0) && q.isDark(6, $0) == ($0 % 2 == 0) })
    }

    /// Against Core Image's own encoder (Apple's, from the same standard): with the mask Core Image chose, the
    /// matrix is module for module the same; and Core Image's QR detector reads ours back as the text.
    @Test func matchesCoreImageAndReadsBack() throws {
        let texts = ["NativeCAM · Shelf two sheets · sheet 2 of 2 · 2-07 · Coaster 6", "hi", "NativeCAM · 1-01 · Shelf",
                     String(repeating: "é", count: 53), "NativeCAM · Kitchen · sheet 1 of 3 · 1-12 · Drawer front"]
        for text in texts {
            let q = try #require(QRCode(text))
            let reference = try #require(Self.coreImage(text))
            #expect(reference.size == q.size, "\(text)")
            let codewords = QRCode.interleaved(QRCode.dataCodewords(Array(text.utf8), version: q.version), version: q.version)
            #expect((0..<8).contains { QRCode.matrix(codewords, version: q.version, mask: $0) == reference.modules }, "\(text)")
            #expect(Self.read(q) == [text], "\(text)")
        }
    }

    /// Core Image's QR code for `text` at level M, its modules row by row from the top left.
    static func coreImage(_ text: String) -> (size: Int, modules: [Bool])? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = f.outputImage else { return nil }
        let ctx = CIContext()
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var pixels = [UInt8](repeating: 0, count: w * h)
        ctx.render(image, toBitmap: &pixels, rowBytes: w, bounds: image.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        // A 1-module margin all round; the bitmap's rows run from the top.
        let n = w - 2
        var modules: [Bool] = []
        for y in 0..<n { for x in 0..<n { modules.append(pixels[(y + 1) * w + x + 1] < 128) } }
        return (n, modules)
    }

    /// Reads a code back with Core Image's detector, drawn 8 pixels a module with its quiet zone.
    static func read(_ q: QRCode) -> [String] {
        let scale = 8, side = (q.size + 8) * scale
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return [] }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.setFillColor(gray: 0, alpha: 1)
        for y in 0..<q.size { for x in 0..<q.size where q.isDark(x, y) {
            ctx.fill(CGRect(x: (x + 4) * scale, y: side - (y + 5) * scale, width: scale, height: scale))
        } }
        guard let image = ctx.makeImage(),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        else { return [] }
        return detector.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    // MARK: Labels

    /// The QR text: "NativeCAM · <project> · sheet k of n · <id> · <name>", shortened to fit, never a web address.
    @Test func theQRTextIsPlainAndFits() throws {
        let (_, report) = try Self.shelfReport()
        let part = try #require(report.parts.first { $0.id == "2-07" })
        #expect(PartLabels.payload(project: "Shelf two sheets", part: part, sheets: 2) == "NativeCAM · Shelf two sheets · sheet 2 of 2 · 2-07 · Coaster 6")
        var long = part
        long.name = String(repeating: "Very long part name ", count: 6)
        let text = PartLabels.payload(project: String(repeating: "A long project name ", count: 5), part: long, sheets: 2)
        #expect(text.utf8.count <= 106)
        #expect(text.contains(" · sheet 2 of 2 · 2-07 · ") && text.hasPrefix("NativeCAM · "))
        #expect(QRCode(text) != nil)
        #expect(!text.contains("http"))
    }

    /// The shelf's labels, frozen: 2" × 4" without QR codes (two Letter pages of 10), and 4" × 6" with them.
    @Test func theShelfLabels() throws {
        let (p, report) = try Self.shelfReport()
        let two = PartLabels.html(report, material: p.stock.materialName, date: GoldenPostTests.date, timeZone: Self.utc)
        #expect(two.components(separatedBy: "<div class=\"page\">").count - 1 == 2)
        #expect(two.components(separatedBy: "<div class=\"label").count - 1 == 19)
        #expect(two.contains("@page { size: 8.5in 11in; margin: 0; }"))
        #expect(two.contains("<b>Print at 100 %</b>") && two.contains(".banner { display: none; }"))
        #expect(!two.contains("crispEdges"))
        for part in report.parts { #expect(two.contains("<div class=\"id\">\(part.id)</div>"), "\(part.id)") }
        // The plaque and the apron beside the sheet aren't parts: no label.
        #expect(!two.contains("Plaque") && !two.contains("Spare apron"))
        try NestReportTests.check(two, golden: "part-labels-shelf-labels-2x4.html")

        let four = PartLabels.html(report, material: p.stock.materialName, settings: LabelSettings(template: .roll4x6, qrCode: true),
                                   date: GoldenPostTests.date, timeZone: Self.utc)
        #expect(four.components(separatedBy: "<div class=\"page\">").count - 1 == 19)
        #expect(four.contains("@page { size: 4in 6in; margin: 0; }"))
        #expect(four.components(separatedBy: "crispEdges").count - 1 == 19)
        try NestReportTests.check(four, golden: "part-labels-shelf-labels-4x6.html")

        // 1" × 2-5/8": 30 to a page, so one page.
        let small = PartLabels.html(report, material: p.stock.materialName, settings: LabelSettings(template: .sheet1x2_625))
        #expect(small.components(separatedBy: "<div class=\"page\">").count - 1 == 1)
    }

    /// No labels for a rotary job or a job with no parts cut free.
    @Test func noLabelsWithoutParts() throws {
        let rotary = try L.fixture("rotary-no-report", make: NestReportTests.rotaryNoReport)
        let page = PartLabels.html(NestReport(project: rotary, job: CAMEngine.generate(rotary)), material: "Maple")
        #expect(page.contains("No parts on a rotary job.") && !page.contains("class=\"page\""))
        let drawn = L.rect(1, "Outline", 4, 4, at: 6, 6)
        let none = L.job("Drawn", shapes: [drawn], ops: [])
        #expect(PartLabels.html(NestReport(project: none, job: CAMEngine.generate(none)), material: "Ply").contains("No parts cut free to label."))
    }

    // MARK: Saved settings

    /// `labelSettings` is saved with the project but doesn't raise the format or change the job; a template a later
    /// build adds reads as the default.
    @Test func labelSettingsDontRaiseTheFormat() throws {
        let p = try NestReportTests.shelf()
        var q = p
        q.labelSettings = LabelSettings(template: .roll4x6, qrCode: true)
        #expect(q.formatVersion == p.formatVersion)
        #expect(q.cuttingState == p.cuttingState)
        let back = try Project.decode(q.encoded())
        #expect(back.labelSettings == q.labelSettings)
        #expect(try Project.decode(p.encoded()).labelSettings == nil)
        #expect(!String(decoding: try p.encoded(), as: UTF8.self).contains("labelSettings"))
        let json = String(decoding: try q.encoded(), as: UTF8.self).replacingOccurrences(of: "\"4x6\"", with: "\"9x9\"")
        #expect(try Project.decode(Data(json.utf8)).labelSettings == LabelSettings(template: .sheet2x4, qrCode: true))
    }

    // MARK: Command line

    /// `post --labels` writes the page with the G-code, on the template given; refused as `--report` is.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: CommandLineTests.cli.path)))
    func postWritesLabels() throws {
        let dir = try CommandLineTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = L.folder.appendingPathComponent("shelf-two-sheets.nativecam").path
        let out = dir.appendingPathComponent("labels.html").path
        let run = try CommandLineTests.run(["post", project, "-o", dir.appendingPathComponent("Shelf.tap").path, "--labels", out,
                                            "--label-template", "1x2-5/8"])
        #expect(run.status == 0, "\(run.output)")
        #expect(run.output.contains("Part labels -> \(out) (19 on 1x2-5/8 labels)"), "\(run.output)")
        let page = try String(contentsOfFile: out, encoding: .utf8)
        #expect(page.contains("@page { size: 8.5in 11in; margin: 0; }") && page.contains("2-5/8"))
        let bad = try CommandLineTests.run(["post", project, "-o", dir.appendingPathComponent("b.tap").path, "--labels", out + "2",
                                            "--label-template", "3x5"])
        #expect(bad.status == 1 && bad.output.contains("--label-template takes 2x4, 1x2-5/8, 4x6"), "\(bad.output)")
        let alone = try CommandLineTests.run(["post", project, "-o", dir.appendingPathComponent("c.tap").path, "--label-template", "4x6"])
        #expect(alone.status == 1 && alone.output.contains("--label-template goes with --labels"), "\(alone.output)")
        let air = try CommandLineTests.run(["post", project, "-o", dir.appendingPathComponent("d.tap").path, "--labels", out + "3", "--air-cut", "1"])
        #expect(air.status == 1 && air.output.contains("--labels is for the job as it's cut"), "\(air.output)")
        #expect(!FileManager.default.fileExists(atPath: out + "2") && !FileManager.default.fileExists(atPath: out + "3"))
    }
}
