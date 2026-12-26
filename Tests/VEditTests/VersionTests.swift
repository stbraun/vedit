import Foundation
import Testing
@testable import VEdit

@Suite("Version, About and Help")
struct VersionTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func read(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    private static func setting(_ key: String) throws -> String? {
        try read("Config/Version.xcconfig").split(separator: "\n")
            .first { $0.hasPrefix("\(key) =") }
            .map { $0.dropFirst(key.count + 2).trimmingCharacters(in: .whitespaces) }
    }

    @Test func versionIsSemanticAndBuildIsANumber() throws {
        let version = try #require(try Self.setting("MARKETING_VERSION"))
        #expect(version.wholeMatch(of: /\d+\.\d+\.\d+/) != nil)
        let build = try #require(try Self.setting("CURRENT_PROJECT_VERSION"))
        #expect(Int(build).map { $0 >= 1 } == true)
    }

    @Test func unbundledRunIsDev() {
        // Tests run without VEdit's Info.plist.
        #expect(VEditVersion.current == "dev" || VEditVersion.current.wholeMatch(of: /\d+\.\d+\.\d+/) != nil)
    }

    @Test func infoPlistTemplateUsesVersionSettingsAndCopyright() throws {
        let data = try Data(contentsOf: Self.root.appending(path: "Packaging/Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["CFBundleShortVersionString"] as? String == "$(MARKETING_VERSION)")
        #expect(plist["CFBundleVersion"] as? String == "$(CURRENT_PROJECT_VERSION)")
        #expect(plist["NSHumanReadableCopyright"] as? String == VEditVersion.copyright)
        #expect(plist["CFBundleIconFile"] as? String == "AppIcon")
        #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: "resrc/AppIcon.icns").path))
    }

    @Test func licenseNamesTheSameHolder() throws {
        let license = try Self.read("LICENSE.txt")
        let holder = VEditVersion.copyright.replacingOccurrences(of: "Copyright © ", with: "")
        #expect(license.contains("MIT License"))
        #expect(license.contains("Copyright (c) \(holder)"))
    }

    @Test @MainActor func aboutPanelLinksTheRepository() {
        let credits = AboutPanel.credits
        #expect(credits.string.contains(VEditVersion.repository.absoluteString))
        let link = credits.attribute(.link, at: credits.length - 1, effectiveRange: nil) as? URL
        #expect(link == VEditVersion.repository)
    }

    @Test func shortcutTableHasNoDuplicateKeys() {
        let keys = HelpContent.shortcuts.flatMap { $0.entries.map(\.keys) }
        #expect(Set(keys).count == keys.count)
    }

    @Test func everyTopicHasTextAndSearchFindsIt() {
        for topic in HelpTopic.allCases {
            #expect(!topic.sections.isEmpty, "\(topic)")
            #expect(topic.matches(""))
            #expect(topic.matches(topic.title.uppercased()))
        }
        #expect(HelpTopic.editing.matches("ripple"))
        #expect(HelpTopic.shortcuts.matches("Duplicate the selected"))
        #expect(!HelpTopic.audio.matches("xyzzy"))
    }
}
