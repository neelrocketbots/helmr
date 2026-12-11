import Foundation

/// Measuring and clearing a runner's `_work` folder.
public enum WorkFolder {
    /// How often, in seconds, a runner's work folder size is checked.
    public static let checkInterval: TimeInterval = 21_600

    /// The disk space `folder` takes, counting every item under it. Symlinks
    /// are not followed. A missing folder is 0.
    public static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [
            .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isSymbolicLinkKey,
        ]
        guard let items = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: [])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in items {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// Renames `folder` to a sibling named `<name>.cleaning-<UUID>` and returns
    /// the new location, or nil when `folder` does not exist.
    public static func moveAside(_ folder: URL) throws -> URL? {
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        let target = folder.deletingLastPathComponent().appendingPathComponent(
            "\(folder.lastPathComponent).cleaning-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: folder, to: target)
        return target
    }

    /// Removes every sibling of `folder` left behind by `moveAside`. Errors are
    /// ignored.
    public static func deleteLeftovers(beside folder: URL) {
        let parent = folder.deletingLastPathComponent()
        let prefix = "\(folder.lastPathComponent).cleaning-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
        }
    }
}
