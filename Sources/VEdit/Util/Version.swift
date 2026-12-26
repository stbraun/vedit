import Foundation

/// Version of the running app, from its Info.plist. Packaging fills that in from
/// Config/Version.xcconfig; see scripts/build_app.sh.
enum VEditVersion {
    /// Marketing version, or "dev" when run unbundled (`swift run`, tests).
    static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    /// Build number, or nil when run unbundled.
    static var build: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// Shown in the About panel; Packaging/Info.plist repeats it for Finder
    /// (`VersionTests` keeps both in step with LICENSE.txt).
    static let copyright = "Copyright © 2026 Stefan Braun"

    static let repository = URL(string: "https://github.com/stbraun/vedit")!
}
