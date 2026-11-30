import Darwin
import Foundation

/// Which version of GitHub's runner a runner folder holds.
public enum RunnerVersionReader {
    static let markerName = ".helmr-version"

    /// The runner updates itself by unpacking `bin.<version>` and pointing `bin` at it, so a
    /// symlinked `bin` names the running version. A fresh install has a real `bin` folder; then
    /// the version is the one Helmr recorded at setup.
    public static func version(root: URL) -> String? {
        let bin = root.appendingPathComponent("bin").path
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: bin) {
            let name = URL(fileURLWithPath: target).lastPathComponent
            if name.hasPrefix("bin."), name.count > 4 { return String(name.dropFirst(4)) }
        }
        let marker = root.appendingPathComponent(markerName)
        guard let text = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        let version = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    /// Best effort: a folder that does not exist is left alone.
    public static func record(_ version: String, root: URL) {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try? version.write(to: root.appendingPathComponent(markerName), atomically: true, encoding: .utf8)
    }
}

/// When a process started, from the kernel. One cheap call; no child process.
public enum ProcessStart {
    public static func date(pid: Int) -> Date? {
        guard pid > 0, pid <= Int(Int32.max) else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0,
              info.kp_proc.p_pid == pid_t(pid) else { return nil }
        let started = info.kp_proc.p_starttime
        guard started.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(started.tv_sec) + TimeInterval(started.tv_usec) / 1_000_000)
    }
}
