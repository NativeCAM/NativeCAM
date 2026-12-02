import Foundation
import Testing
@testable import CAMCore

/// Message wording (#292): the article before a kind of bit, the rotary header's zero line kept whole on a controller
/// with a line limit, and the true-size thickness warning in the project's unit.
struct MessageWordingTests {
    // MARK: "is a End Mill"

    /// Every kind of bit reads with the right article and in lower case, as a message names it.
    @Test func everyKindOfBitHasItsArticle() {
        for shape in ToolShape.allCases {
            let words = shape.withArticle
            let article = words.hasPrefix("an ") ? "an" : "a"
            let noun = words.dropFirst(article.count + 1)
            let vowel = "aeiou".contains(noun.first!)
            #expect(article == (vowel ? "an" : "a"), "\(shape): \(words)")
            #expect(noun == noun.lowercased() || noun.hasPrefix("V-bit"), "\(shape): \(words)")
        }
        #expect(ToolShape.flatEndMill.withArticle == "an end mill")
        #expect(ToolShape.engraving.withArticle == "an engraving bit")
        #expect(ToolShape.vBit.withArticle == "a V-bit")
    }

    /// The V-carve warning #292 found: an end mill given to a V-carve.
    @Test func aVCarveWithAnEndMillSaysAnEndMill() {
        var p = Project.demoSign()
        let i = p.operations.firstIndex { if case .vcarve = $0.kind { true } else { false } }!
        p.operations[i].tool = ToolLibrary.starter.tool(number: 2)!
        #expect(p.operations[i].tool.shape == .flatEndMill)
        let messages = CAMEngine.generate(p).issues.map(\.message)
        #expect(messages.contains { $0.contains("is an end mill.") }, "\(messages)")
        #expect(!messages.contains { $0.contains("is a End Mill") || $0.contains("is a end mill") }, "\(messages)")
    }

    // MARK: The rotary header on Carbide Motion

    /// A blank held in the chuck makes the zero line longer than Grbl's 79-character lines. Carbide Motion, like the
    /// rest of the Grbl family, writes it whole, each zero starting its own comment line, rather than cutting it off.
    @Test func carbideMotionWritesTheZeroLineWhole() throws {
        let (p, toolpaths) = GoldenPostTests.rotaryJob(blank: RotaryStock(shape: .cylinder, diameter: 50, length: 300, chuckGrip: 25),
                                                       slotAngles: [0, 180], holeAngles: [0, 90]) { p in
            p.machine.model = .custom
            p.machine.controller = ControllerProfile(family: .carbideMotion)
            p.machine.outputUnits = .mm
            p.machine.rotary?.turnsByHand = true
        }
        let header = RotaryOutput.header(p.stock, units: .mm, num: { String(format: "%.3f", $0) }, avid: false,
                                         axis: p.machine.rotary)
        let zero = try #require(header.first { $0.contains("X ZERO") })
        #expect(zero.count + 2 > 79, "the line this guards: \(zero)")

        var post = try #require(PostProcessors.post(for: p, date: GoldenPostTests.date) as? GenericGCodePost)
        post.timeZone = TimeZone(identifier: "UTC")!
        #expect(post.dialect.id == "carbide-motion")
        for f in post.files(toolpaths) {
            let lines = f.gcode.components(separatedBy: "\n")
            #expect(lines.allSatisfy { $0.count <= 79 })
            // Each zero on a comment line of its own; the X zero's words, read in order, are the whole of it.
            #expect(lines.contains("(Y ZERO = AXIS CENTRELINE)"), "\(lines.prefix(14))")
            let start = try #require(lines.firstIndex { $0.hasPrefix("(X ZERO = ") })
            var words: [Substring] = []
            for line in lines[start...] {
                guard line.hasPrefix("("), !line.hasPrefix("(HELD IN CHUCK"), !line.hasPrefix("(Raise") else { break }
                words += line.dropFirst().dropLast().split(separator: " ")
            }
            let xZero = zero.components(separatedBy: "   ")[1]
            #expect(words.joined(separator: " ") == xZero, "\(lines.prefix(14))")
            #expect(xZero.hasSuffix("OUT OF THE CHUCK"))
            let issues = GCodeCheck.run(f.gcode, toolpaths: f.toolpaths, project: p, dialect: post.dialect)
            #expect(issues.filter { $0.severity != .info }.isEmpty, "\(issues.map(\.text))")
        }
    }

    /// A line that fits is written as it always was, gaps and all.
    @Test func aShortZeroLineIsUnchanged() throws {
        let (p, toolpaths) = GoldenPostTests.rotaryJob(blank: RotaryStock(shape: .cylinder, diameter: 50, length: 300, chuckGrip: 0),
                                                       slotAngles: [0], holeAngles: []) { p in
            p.machine.model = .custom
            p.machine.controller = ControllerProfile(family: .carbideMotion)
            p.machine.outputUnits = .mm
            p.machine.rotary?.turnsByHand = true
        }
        let post = try #require(PostProcessors.post(for: p, date: GoldenPostTests.date) as? GenericGCodePost)
        let g = try #require(post.files(toolpaths).first).gcode
        #expect(g.contains("(Y ZERO = AXIS CENTRELINE   X ZERO = LEFT END OF THE BLANK)\n"), "\(g.prefix(600))")
    }

    // MARK: True-size thickness warning

    /// On an inch job the warning gives the model's and the material's thickness in inches.
    @Test func theTrueSizeThicknessWarningUsesTheJobsUnit() throws {
        let thin = Stock(width: 300, height: 200, thickness: 0.5.inch, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2,
                         materialKind: .mdf)
        var inch = Project(name: "Block", displayUnits: .inch, stock: thin, machine: .avidPRO6060, shapes: [], operations: [])
        let file = try inch.importFile(at: FromModelSectionsTests.url("test-block.stl"), options: ImportOptions(trueSize: true))
        let warning = try #require(file.warnings.first { $0.contains("more than the material") }, "\(file.warnings)")
        #expect(warning.contains("more than the material's 0.5000 in"), "\(warning)")
        #expect(warning.contains(" in thick"), "\(warning)")
        #expect(!warning.contains("mm"), "\(warning)")

        var mm = Project(name: "Block", displayUnits: .mm, stock: thin, machine: .avidPRO6060, shapes: [], operations: [])
        let mmFile = try mm.importFile(at: FromModelSectionsTests.url("test-block.stl"), options: ImportOptions(trueSize: true))
        #expect(mmFile.warnings.contains { $0.contains("more than the material's 12.700 mm") }, "\(mmFile.warnings)")
    }
}
