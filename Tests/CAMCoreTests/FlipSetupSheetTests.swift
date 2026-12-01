import Foundation
import Testing
@testable import CAMCore

/// #263: the two-sided setup sheet lists side B's dowels without a made-up height, marks the registration holes on side
/// A's map, and keeps the cover's "Side A up" label off the turn line. On `Fixtures/projects/flip-shelf-v33b.nativecam`
/// (about X) and `flip-sign-back-v33.nativecam` (about Y).
struct FlipSetupSheetTests {
    static func sheet(_ name: String, make: () -> Project) throws -> (project: Project, html: String) {
        let p = try GoldenPostTests.savedProject(name, make: make)
        return (p, SetupSheet.html(project: p, job: CAMEngine.generate(p), gcodeFile: "Flip.tap", date: GoldenPostTests.date))
    }

    /// The page of each side, from its section to the next.
    static func pages(_ html: String) -> [String] {
        Array(html.components(separatedBy: "<section class=\"tile\">").dropFirst())
    }

    @Test func dowelsAreListedWithoutAHeight() throws {
        let (_, html) = try Self.sheet("flip-shelf-v33b", make: FlipCatalogTests.shelf)
        #expect(!html.contains("0.000 in tall"))
        let sideB = try #require(Self.pages(html).last)
        #expect(sideB.components(separatedBy: "a dowel standing in a registration hole").count - 1 == 4)
        #expect(sideB.contains("Its height isn't known, so links cross it at safe Z."))
    }

    @Test func sideAsMapMarksTheRegistrationHoles() throws {
        let (_, html) = try Self.sheet("flip-shelf-v33b", make: FlipCatalogTests.shelf)
        let pages = Self.pages(html)
        try #require(pages.count == 2)
        #expect(pages[0].components(separatedBy: "<circle ").count - 1 == 4)
        #expect(!pages[1].contains("<circle "))   // side B shows them as keep-out outlines instead
    }

    @Test func coverLabelIsClearOfTheTurnLine() throws {
        for (name, make) in [("flip-shelf-v33b", FlipCatalogTests.shelf), ("flip-sign-back-v33", FlipCatalogTests.signBack)] {
            let (p, html) = try Self.sheet(name, make: make)
            let label = try #require(html.range(of: "\">Side A up</text>").map { html[..<$0.lowerBound] }?.components(separatedBy: "<text ").last)
            func attribute(_ key: String) -> Double? {
                guard let r = label.range(of: "\(key)=\"") else { return nil }
                return Double(label[r.upperBound...].prefix { $0 != "\"" })
            }
            let x = try #require(attribute("x")), y = try #require(attribute("y")), size = try #require(attribute("font-size"))
            // The SVG's Y runs down from the board's top; the turn line runs through the middle of the board.
            let line = p.flip!.mirrorLine(stock: p.stock)
            if line.direction == .horizontal {
                #expect(abs(y - (p.stock.height - line.at)) > size, "\(name): label at y \(y), line at \(p.stock.height - line.at)")
            } else {
                // Centred text about 0.6 em per character wide.
                let half = 0.3 * size * Double("Side A up".count)
                #expect(abs(x - line.at) > half, "\(name): label at x \(x), line at \(line.at)")
            }
        }
    }
}
