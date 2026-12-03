import Foundation

/// A defaults suite kept in its own temporary folder. A suite named like a domain lives in
/// ~/Library/Preferences, and removing it there still leaves an empty plist behind, one per test
/// run; a suite named by a path keeps its plist beside that path instead.
struct ScratchDefaults: Sendable {
    let folder: URL
    /// The suite name for `UserDefaults(suiteName:)` and `persistentDomain(forName:)`.
    let suite: String

    init(_ label: String) {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("helmr-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = folder.appendingPathComponent("defaults").path
    }

    func make() -> UserDefaults {
        guard let defaults = UserDefaults(suiteName: suite) else {
            preconditionFailure("No defaults suite at \(suite)")
        }
        return defaults
    }

    /// Clears the suite and deletes its folder.
    func discard() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
}
