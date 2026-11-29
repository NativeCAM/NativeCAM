import CAMCore
import Foundation
import Testing
import UniformTypeIdentifiers

/// NativeCAM.app's Info.plist (`Resources/Info.plist`, copied into the bundle by `scripts/build-app.sh`) declares the
/// `.nativecam` document type, so Finder opens projects with the app (#217).
@Suite struct InfoPlistTests {
    static let plistURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Info.plist")

    static func plist() throws -> [String: Any] {
        let data = try Data(contentsOf: plistURL)
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func exportsTheProjectType() throws {
        let plist = try Self.plist()
        let exported = try #require(plist["UTExportedTypeDeclarations"] as? [[String: Any]])
        let project = try #require(exported.first { $0["UTTypeIdentifier"] as? String == Project.documentTypeIdentifier })
        let conforms = try #require(project["UTTypeConformsTo"] as? [String])
        #expect(conforms.contains(UTType.json.identifier))
        #expect(conforms.contains(UTType.data.identifier))
        let tags = try #require(project["UTTypeTagSpecification"] as? [String: Any])
        #expect(tags["public.filename-extension"] as? [String] == [Project.fileExtension])
        #expect(project["UTTypeDescription"] as? String == "NativeCAM Project")
    }

    @Test func opensProjectsAsTheirEditorAndOwner() throws {
        let plist = try Self.plist()
        let types = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        let project = try #require(types.first { ($0["LSItemContentTypes"] as? [String])?.contains(Project.documentTypeIdentifier) == true })
        #expect(project["CFBundleTypeRole"] as? String == "Editor")
        #expect(project["LSHandlerRank"] as? String == "Owner")
        // SwiftUI's DocumentGroup supplies the document class; plain NSDocument here can't read a project.
        #expect(project["NSDocumentClass"] == nil)
    }

    @Test func templatesAreExportedWithTheirExtension() throws {
        let plist = try Self.plist()
        let exported = try #require(plist["UTExportedTypeDeclarations"] as? [[String: Any]])
        let template = try #require(exported.first { $0["UTTypeIdentifier"] as? String == "com.nativecam.toolpath-template" })
        let tags = try #require(template["UTTypeTagSpecification"] as? [String: Any])
        #expect(tags["public.filename-extension"] as? [String] == [ToolpathTemplate.fileExtension])
    }

    @Test func bundleKeysTheAppNeeds() throws {
        let plist = try Self.plist()
        #expect(plist["CFBundleIdentifier"] as? String == "com.nativecam.app")
        #expect(plist["CFBundleExecutable"] as? String == "NativeCAM")
        #expect(plist["CFBundlePackageType"] as? String == "APPL")
        #expect(plist["LSMinimumSystemVersion"] as? String == "14.0")
    }

    /// The type as Launch Services resolves the extension, once NativeCAM.app has been registered (it is on a Mac where
    /// the app has been launched). A machine that has never registered it, such as CI, knows nothing of the type's
    /// conformances, so this checks only what's registered; `exportsTheProjectType` checks the declaration itself.
    @Test func registeredProjectTypeConformsToJSON() {
        guard let resolved = UTType(filenameExtension: Project.fileExtension),
              resolved.identifier == Project.documentTypeIdentifier else { return }
        #expect(resolved.conforms(to: .json))
        #expect(resolved.preferredFilenameExtension == Project.fileExtension)
    }
}
