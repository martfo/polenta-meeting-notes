// The app's own resource files (the default summary prompt), found without
// Bundle.module.
//
// SwiftPM's generated Bundle.module looks for the resource bundle at the .app
// root and then at the build folder on the machine that built it, and stops
// the app with a fatal error when neither exists. A packaged app keeps the
// bundle in Contents/Resources, so on any Mac without that build folder the
// first use crashed (it did, when a vault was chosen on a second Mac). This
// looks in the places a bundle really is, and returns nil rather than crash.

import Foundation

public enum AppResources {
    /// The resource bundle SwiftPM makes for the MeetingNotesApp target.
    public static let bundleName = "MeetingNotes_MeetingNotesApp.bundle"

    /// Where the resource bundle can be, in order: inside a packaged .app
    /// (Contents/Resources), at the .app root, and beside the executable (a
    /// `swift build` or `swift run` folder).
    public static func searchFolders(main: Bundle = .main) -> [URL] {
        [main.resourceURL, main.bundleURL, main.executableURL?.deletingLastPathComponent()]
            .compactMap { $0 }
    }

    /// The file at `relativePath` inside the resource bundle, for example
    /// "Resources/summary_prompt.md", or nil when no folder holds it.
    public static func url(forResource relativePath: String, in folders: [URL]) -> URL? {
        for folder in folders {
            let candidate = folder.appendingPathComponent(bundleName)
                .appendingPathComponent(relativePath)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// The text of a resource file, or nil when it cannot be found or read.
    public static func text(_ relativePath: String, main: Bundle = .main) -> String? {
        url(forResource: relativePath, in: searchFolders(main: main))
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}
