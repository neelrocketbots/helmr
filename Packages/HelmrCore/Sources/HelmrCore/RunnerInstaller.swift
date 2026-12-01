import CryptoKit
import Foundation

public enum SHA256Hasher {
    /// Lowercase hex digest, read in 1 MB pieces so a 130 MB archive stays off the heap.
    public static func hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public enum InstallError: Error, Equatable {
    case checksumMismatch(expected: String, actual: String)
    case extractFailed(String)
    case incompleteArchive
}

public protocol RunnerInstalling: Sendable {
    /// Downloads the release, checks its SHA-256 and unpacks it into `root`.
    func install(_ release: RunnerRelease, into root: URL) async throws
}

public extension HelmrPaths {
    /// Downloaded runner releases, one folder per version, shared by every runner.
    var cacheDir: URL { home.appendingPathComponent(".helmr/_cache") }
}

public struct RunnerInstaller: RunnerInstalling {
    private let cacheDir: URL
    private let session: URLSession
    private let commands: any CommandRunning

    public init(cacheDir: URL, session: URLSession = .shared, commands: any CommandRunning) {
        self.cacheDir = cacheDir
        self.session = session
        self.commands = commands
    }

    private func holdsRunner(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.sh").path)
    }

    public func install(_ release: RunnerRelease, into root: URL) async throws {
        if holdsRunner(root) { return }
        let cached = cacheDir.appendingPathComponent(release.version)
        if !holdsRunner(cached) {
            let (downloaded, _) = try await session.download(from: release.assetURL)
            defer { try? FileManager.default.removeItem(at: downloaded) }
            // Extract beside the final place, then rename, so a half-extracted folder is never used.
            let staging = cacheDir.appendingPathComponent("\(release.version).partial-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: staging) }
            try await verifyAndExtract(archive: downloaded, expectedSHA256: release.sha256, into: staging)
            try? FileManager.default.removeItem(at: cached)
            try FileManager.default.moveItem(at: staging, to: cached)
        }
        try FileManager.default.createDirectory(
            at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: root.path) {
            // Only an empty folder from an earlier attempt may be replaced. Never delete someone's files.
            let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
            guard contents.isEmpty else {
                throw InstallError.extractFailed("\(root.path) exists and is not a runner folder.")
            }
            try FileManager.default.removeItem(at: root)
        }
        try FileManager.default.copyItem(at: cached, to: root) // an APFS clone: no extra disk
    }

    public func verifyAndExtract(archive: URL, expectedSHA256: String, into root: URL) async throws {
        let actual = try SHA256Hasher.hex(ofFileAt: archive)
        guard actual == expectedSHA256.lowercased() else {
            throw InstallError.checksumMismatch(expected: expectedSHA256, actual: actual)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let result = try await commands.run(
            URL(fileURLWithPath: "/usr/bin/tar"), ["xzf", archive.path, "-C", root.path],
            environment: [:], cwd: nil, timeout: 300)
        guard result.exitCode == 0 else {
            throw InstallError.extractFailed(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // GitHub's archive has runsvc.sh only in bin/. Its `svc.sh install` copies it to the top,
        // where the launch agent starts it; Helmr does the same here, once, for every runner.
        for script in ["config.sh", "bin/runsvc.sh"]
        where !FileManager.default.fileExists(atPath: root.appendingPathComponent(script).path) {
            throw InstallError.incompleteArchive
        }
        let runsvc = root.appendingPathComponent("runsvc.sh")
        try? FileManager.default.removeItem(at: runsvc)
        try FileManager.default.copyItem(at: root.appendingPathComponent("bin/runsvc.sh"), to: runsvc)
        let mode = (try FileManager.default.attributesOfItem(atPath: runsvc.path)[.posixPermissions] as? Int) ?? 0o644
        try FileManager.default.setAttributes([.posixPermissions: mode | 0o100], ofItemAtPath: runsvc.path)
    }
}
