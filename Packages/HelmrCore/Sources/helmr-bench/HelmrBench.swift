import AppKit
import Foundation
import HelmrCore
import HelmrUI
import SwiftUI

struct Options {
    var runners = 3
    var minutes = 10.0
    var out: String?
    var home: String?

    static let usage = """
        usage: helmr-bench [--runners N] [--minutes M] [--out FILE] [--home DIR]

          --runners N   idle runners to supervise (1 to 20, default 3)
          --minutes M   length of the measured window (default 10; fractions allowed)
          --out FILE    also write the report to FILE
          --home DIR    throwaway home folder, emptied first; it must be missing, an
                        empty folder, or one helmr-bench made on an earlier run; anything
                        else stops the bench and nothing is deleted (default:
                        .worktrees/_bench/bench-home under the current folder, which
                        must be the repository root)
        """

    struct Invalid: Error, CustomStringConvertible {
        var description: String
    }

    static func parse(_ arguments: [String]) throws -> Options {
        var options = Options()
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            guard let value = rest.popFirst() else { throw Invalid(description: "\(flag) needs a value") }
            switch flag {
            case "--runners":
                guard let count = Int(value), (1...20).contains(count) else {
                    throw Invalid(description: "--runners takes a whole number from 1 to 20")
                }
                options.runners = count
            case "--minutes":
                guard let minutes = Double(value), minutes > 0, minutes <= 24 * 60 else {
                    throw Invalid(description: "--minutes takes a positive number")
                }
                options.minutes = minutes
            case "--out": options.out = value
            case "--home": options.home = value
            default: throw Invalid(description: "unknown option \(flag)")
            }
        }
        return options
    }
}

@main
enum HelmrBench {
    @MainActor
    static func main() async {
        let options: Options
        do {
            options = try Options.parse(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("helmr-bench: \(error)\n\n\(Options.usage)\n".utf8))
            exit(2)
        }
        do {
            let report = try await Bench(options: options).run()
            print(report)
            if let out = options.out {
                let url = URL(fileURLWithPath: out)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try report.write(to: url, atomically: true, encoding: .utf8)
                FileHandle.standardError.write(Data("helmr-bench: wrote \(url.path)\n".utf8))
            }
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("helmr-bench: \(error)\n".utf8))
            exit(1)
        }
    }
}

/// Builds the real fleet and app model on fakes, lets them idle, and measures.
@MainActor
final class Bench {
    /// The private defaults domain the bench's settings live in. Emptied before and after.
    nonisolated static let defaultsSuite = "app.helmr.bench"
    static let panelBuilds = 20
    static let sampleEvery: TimeInterval = 60

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private let options: Options
    private let runners: [BenchRunner]

    init(options: Options) {
        self.options = options
        runners = BenchRunner.make(count: options.runners)
    }

    func run() async throws -> String {
        // Headless: no Dock icon, no window, no status item. AppKit is loaded because the panel
        // is built with it, and because the app has it loaded too.
        NSApplication.shared.setActivationPolicy(.accessory)

        let home = try prepareHome()
        let paths = HelmrPaths(home: home)
        guard let defaults = UserDefaults(suiteName: Self.defaultsSuite) else {
            throw Failure(description: "cannot open the defaults suite \(Self.defaultsSuite)")
        }
        defaults.removePersistentDomain(forName: Self.defaultsSuite)
        defer { defaults.removePersistentDomain(forName: Self.defaultsSuite) }
        let settings = SettingsStore(defaults: defaults)
        settings.runners = runners.map(\.config)
        for runner in runners { try writeRunnerFolder(runner.config, paths: paths) }

        FakeGitHubLog.shared.serve(runners)
        // As in the app: one transport, so one ETag cache, for every runner.
        let transport = GitHubTransport(token: { "bench-not-a-token" }, session: FakeGitHubProtocol.session())
        let service = BenchService()
        let registrar = BenchRegistrar(runners)
        let history = HistoryStore(fileURL: paths.historyFile)
        let fleet = Fleet(FleetEnvironment(
            paths: paths, service: service, registrar: registrar, history: history,
            makeGitHub: { GitHubClient(owner: $0.owner, repo: $0.repo, transport: transport) }))
        let notifier = SilentNotifier()
        let asserter = CountingAsserter()
        let model = AppModel(services: AppServices(
            fleet: fleet, settings: settings, history: history, paths: paths,
            notifier: notifier, loginItem: InertLoginItem(),
            sleepGuard: SleepGuard(asserter: asserter, isOnACPower: PowerSource.isOnACPower),
            isOnACPower: PowerSource.isOnACPower, now: { Date() },
            open: { _ in }, reveal: { _ in },
            formatTime: { $0.formatted(date: .omitted, time: .shortened) },
            waitForNetwork: {}))

        var results = Results(options: options)
        let launched = Probe.awakeNanos()
        await model.load()
        model.start() // the real timer: Fleet.run()
        try await settle(model)
        results.settleSeconds = Probe.seconds(Probe.awakeNanos() - launched)

        // The window. Nothing in it but the fleet's own timer and one sample a minute.
        let start = Reading.now()
        results.footprintSamples.append((0, start.footprint))
        let length = options.minutes * 60
        while true {
            let elapsed = Probe.seconds(Probe.awakeNanos() - start.awake)
            if elapsed >= length { break }
            let next = (floor(elapsed / Self.sampleEvery) + 1) * Self.sampleEvery
            try? await Task.sleep(for: .seconds(min(next, length) - elapsed), tolerance: .seconds(1))
            let now = Probe.awakeNanos()
            if Probe.seconds(now - start.awake) < length {
                results.footprintSamples.append((Probe.seconds(now - start.awake), Probe.footprintBytes()))
            }
        }
        let end = Reading.now()
        results.footprintSamples.append((Probe.seconds(end.awake - start.awake), end.footprint))
        results.measure(start: start, end: end, launched: launched,
                        ticks: service.tickTimes, requests: FakeGitHubLog.shared.requests)

        // The panel, built offscreen as the status item builds it on each click.
        let ids = model.runners.map(\.id)
        results.panelList = (0..<Self.panelBuilds).map { _ in buildPanel(model) }
        model.selectedID = ids.first
        results.panelPage = (0..<Self.panelBuilds).map { _ in buildPanel(model) }
        model.selectedID = nil
        // Let the released panels go, then read again: the panel is closed once more.
        try? await Task.sleep(for: .seconds(1))
        results.afterPanels = Reading.now()
        model.stop()

        results.unexpected = service.unexpectedCalls.map { "service.\($0)" }
            + registrar.unexpectedCalls.map { "registrar.\($0)" }
            + (asserter.holds > 0 ? ["power assertion taken \(asserter.holds) times"] : [])
            + (notifier.posted > 0 ? ["\(notifier.posted) notifications"] : [])
        results.finalStates = model.runners.map { "\($0.name): \($0.status.state)" }
        return Report(results: results).markdown()
    }

    /// The throwaway home: emptied, then given one runner folder per runner.
    private func prepareHome() throws -> URL {
        let fileManager = FileManager.default
        let home: URL
        if let given = options.home {
            home = URL(fileURLWithPath: given, isDirectory: true).standardizedFileURL
        } else {
            let root = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
            guard fileManager.fileExists(atPath: root.appendingPathComponent("Packages/HelmrCore/Package.swift").path) else {
                throw Failure(description: "run from the repository root, or pass --home")
            }
            home = root.appendingPathComponent(".worktrees/_bench/bench-home", isDirectory: true)
        }
        try Self.claimHome(home)
        return home
    }

    static let homeMark = ".helmr-bench-home"

    /// Makes `home` an empty folder carrying the bench's mark, deleting nothing the bench did not
    /// make. A missing folder is created. An existing one is used only if it is a folder (not a
    /// link) that is empty, or that carries the mark a previous run wrote; only then are its
    /// contents removed. Anything else, or anything that cannot be read, stops the bench.
    static func claimHome(_ home: URL) throws {
        let fileManager = FileManager.default
        let path = home.path
        func refuse(_ reason: String) -> Failure {
            Failure(description: "refusing to use \(path) as the throwaway home: \(reason). It must be an empty "
                + "folder, or one helmr-bench made on an earlier run. Nothing was deleted.")
        }
        let mark = home.appendingPathComponent(homeMark)
        let attributes: [FileAttributeKey: Any]
        do {
            // Does not follow a final symbolic link, so a link is seen as one.
            attributes = try fileManager.attributesOfItem(atPath: path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            try fileManager.createDirectory(at: home, withIntermediateDirectories: true)
            try Data().write(to: mark)
            return
        } catch {
            throw refuse("it cannot be read (\(error.localizedDescription))")
        }
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw refuse("it is not a folder")
        }
        let contents: [String]
        do {
            contents = try fileManager.contentsOfDirectory(atPath: path)
        } catch {
            throw refuse("its contents cannot be listed (\(error.localizedDescription))")
        }
        if !contents.isEmpty {
            let markType = (try? fileManager.attributesOfItem(atPath: mark.path))?[.type] as? FileAttributeType
            guard markType == .typeRegular else {
                throw refuse("it is not empty and helmr-bench did not make it")
            }
            for name in contents {
                try fileManager.removeItem(at: home.appendingPathComponent(name))
            }
        }
        try Data().write(to: mark)
    }

    /// What setup leaves behind that the fleet reads on each check: the listener's log, which
    /// says it is listening, and the recorded runner version.
    private func writeRunnerFolder(_ config: RunnerConfig, paths: HelmrPaths) throws {
        let diag = paths.diagDir(config)
        try FileManager.default.createDirectory(at: diag, withIntermediateDirectories: true)
        let log = """
            [2026-11-30 00:00:00Z INFO RunnerServer] Establish connection with retry.
            [2026-11-30 00:00:01Z INFO Terminal] WRITE LINE: √ Connected to GitHub
            [2026-11-30 00:00:02Z INFO Terminal] WRITE LINE: 2026-11-30 00:00:02Z: Listening for Jobs

            """
        try Data(log.utf8).write(to: diag.appendingPathComponent("Runner_20261130-000000-utc.log"))
        try Data("2.330.0\n".utf8).write(to: paths.runnerRoot(config).appendingPathComponent(".helmr-version"))
    }

    /// Waits until the first round has asked GitHub about every runner and the model shows each
    /// online.
    private func settle(_ model: AppModel) async throws {
        let deadline = Probe.awakeNanos() + 30_000_000_000
        while Probe.awakeNanos() < deadline {
            if model.runners.count == runners.count, model.runners.allSatisfy({ $0.status.state == .online }) {
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let states = model.runners.map { "\($0.name): \($0.status.state)" }.joined(separator: ", ")
        throw Failure(description: "the runners did not come online within 30 seconds (\(states))")
    }

    /// One panel build: the hosting controller, as the status item makes it, then a layout of
    /// its view. Then, timed on, what the popover does next and an offscreen build skips: the
    /// view sized to the panel's preferred size, laid out at it, and drawn once into a bitmap.
    private func buildPanel(_ model: AppModel) -> PanelBuild {
        autoreleasepool {
            let started = Probe.wallNanos()
            let host = NSHostingController(rootView: PanelView(model: model, onAdd: {}, onSettings: {}))
            host.sizingOptions = [.preferredContentSize]
            host.view.layoutSubtreeIfNeeded()
            let built = Probe.wallNanos()
            // Set by the build only if SwiftUI evaluated and measured the panel's content.
            let size = host.preferredContentSize
            host.view.setFrameSize(size)
            host.view.layoutSubtreeIfNeeded()
            if let bitmap = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) {
                host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
            }
            let drawn = Probe.wallNanos()
            return PanelBuild(milliseconds: Double(built - started) / 1e6,
                              drawnMilliseconds: Double(drawn - started) / 1e6, size: size)
        }
    }
}

/// Everything read at one edge of the window.
struct Reading {
    var awake: UInt64
    var wall: UInt64
    var cpu: Double
    /// Nil when `task_info` failed.
    var footprint: UInt64?
    var kernel: Probe.KernelUsage?

    static func now() -> Reading {
        Reading(awake: Probe.awakeNanos(), wall: Probe.wallNanos(), cpu: Probe.cpuSeconds(),
                footprint: Probe.footprintBytes(), kernel: Probe.kernelUsage())
    }
}
