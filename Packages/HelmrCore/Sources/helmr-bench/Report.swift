import Foundation
import HelmrCore

struct PanelBuild {
    /// The controller made and its view laid out.
    var milliseconds: Double
    /// The same, then sized, laid out at that size and drawn offscreen once.
    var drawnMilliseconds: Double
    /// The panel's preferred size, as the build measured it.
    var size: CGSize
}

/// One fleet refresh round: a tick of every runner, close together, and the GitHub calls they made.
struct Round {
    var start: UInt64
    var ticks = 0
    var calls = 0
    var notModified = 0
}

struct Results {
    let options: Options
    var settleSeconds = 0.0
    var awakeSeconds = 0.0
    var wallSeconds = 0.0
    var cpuSeconds = 0.0
    /// Nil bytes: `task_info` failed for that sample.
    var footprintSamples: [(seconds: Double, bytes: UInt64?)] = []
    var kernelStart: Probe.KernelUsage?
    var kernelEnd: Probe.KernelUsage?
    /// Every round since launch, in order.
    var rounds: [Round] = []
    var windowStart: UInt64 = 0
    var windowEnd: UInt64 = 0
    /// GitHub calls in the window, and those among them that no round made.
    var callsInWindow = 0
    var notModifiedInWindow = 0
    var strayCalls = 0
    var panelList: [PanelBuild] = []
    var panelPage: [PanelBuild] = []
    var unexpected: [String] = []
    var finalStates: [String] = []
    /// Read a second after the last panel build was released.
    var afterPanels: Reading?

    init(options: Options) {
        self.options = options
    }

    /// Ticks this far apart or more belong to different rounds. A round of a few runners takes
    /// about a second (two calls of 150 ms per runner, one after another).
    static let roundGap: UInt64 = 10_000_000_000

    mutating func measure(start: Reading, end: Reading, launched: UInt64, ticks: [UInt64], requests: [GitHubRequest]) {
        windowStart = start.awake
        windowEnd = end.awake
        awakeSeconds = Probe.seconds(end.awake - start.awake)
        wallSeconds = Probe.seconds(end.wall - start.wall)
        cpuSeconds = end.cpu - start.cpu
        kernelStart = start.kernel
        kernelEnd = end.kernel

        for tick in ticks.sorted() where tick >= launched {
            if let last = rounds.last, tick - last.start < Self.roundGap {
                rounds[rounds.count - 1].ticks += 1
            } else {
                rounds.append(Round(start: tick, ticks: 1))
            }
        }
        for request in requests {
            let inWindow = request.awakeNanos >= start.awake && request.awakeNanos <= end.awake
            if inWindow {
                callsInWindow += 1
                if request.status == 304 { notModifiedInWindow += 1 }
            }
            // A supervisor asks GitHub after its tick starts, so a call belongs to the latest
            // round that began before it, if that round is still going.
            if let index = rounds.lastIndex(where: { $0.start <= request.awakeNanos }),
               request.awakeNanos - rounds[index].start < Self.roundGap {
                rounds[index].calls += 1
                if request.status == 304 { rounds[index].notModified += 1 }
            } else if inWindow {
                strayCalls += 1
            }
        }
    }

    var windowRounds: [Round] { rounds.filter { $0.start >= windowStart && $0.start <= windowEnd } }

    /// Seconds between the starts of consecutive rounds, for each round in the window.
    var gapsBeforeWindowRounds: [Double] {
        rounds.indices.compactMap { index in
            guard index > 0, rounds[index].start >= windowStart, rounds[index].start <= windowEnd else { return nil }
            return Probe.seconds(rounds[index].start - rounds[index - 1].start)
        }
    }

    var maxFootprint: UInt64? { footprintSamples.compactMap(\.bytes).max() }
}

struct Report {
    let results: Results

    /// The spec's budgets ("Performance budgets"), unchanged.
    static let cpuBudgetPercent = 0.1
    static let memoryBudgetMB = 40.0
    static let healthyInterval = Supervisor.healthyInterval
    static let panelBudgetMilliseconds = 100.0

    private static func megabytes(_ bytes: UInt64) -> Double { Double(bytes) / 1_048_576 }
    private static func mb(_ bytes: UInt64?) -> String {
        bytes.map { String(format: "%.1f MB", megabytes($0)) } ?? "not read"
    }
    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return .nan }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
    /// Every verdict is for this headless bench only: see "What the fakes leave out".
    private static func verdict(_ passed: Bool) -> String {
        passed ? "within budget in this headless bench" : "**over budget**"
    }
    /// A window this long holds at least one round of a working timer: the fleet sleeps the
    /// healthy interval plus at most 10% tolerance after the round that ends just before it opens.
    static let windowThatMustHoldARound = Supervisor.healthyInterval * 1.1

    func markdown() -> String {
        let r = results
        let runners = r.options.runners
        let cpuPercent = r.awakeSeconds > 0 ? r.cpuSeconds / r.awakeSeconds * 100 : .nan
        let start = r.footprintSamples.first?.bytes
        let end = r.footprintSamples.last?.bytes
        let listMedian = Self.median(r.panelList.map(\.milliseconds))
        let windowRounds = r.windowRounds
        let gaps = r.gapsBeforeWindowRounds
        let callsPerRound = 2 * runners
        let roundsHealthy = windowRounds.allSatisfy { $0.ticks == runners && $0.calls == callsPerRound }
            && gaps.allSatisfy { $0 >= Self.healthyInterval }
        // A window long enough to hold a round must hold one, so a broken timer cannot pass.
        let roundMissing = windowRounds.isEmpty && r.awakeSeconds >= Self.windowThatMustHoldARound
        let periodicOK = roundsHealthy && !roundMissing && r.strayCalls == 0 && r.unexpected.isEmpty
        let slept = r.wallSeconds - r.awakeSeconds
        let emptyBuilds = (r.panelList + r.panelPage).filter { $0.size.width < 1 || $0.size.height < 1 }.count

        var lines: [String] = []
        func add(_ line: String = "") { lines.append(line) }

        add("# Helmr idle benchmark")
        add()
        add("Measured by `helmr-bench`: the real `Fleet` and `AppModel`, headless, with \(runners) idle runners "
            + "whose GitHub and launchd are in-process fakes. Budgets from the design spec's \"Performance budgets\".")
        add()
        add("| | |")
        add("|---|---|")
        add("| Date | \(ISO8601DateFormatter().string(from: Date())) |")
        add("| Build | \(Self.configuration) (`swift run -c \(Self.configuration)`) |")
        add("| Machine | \(Probe.sysctlString("hw.model") ?? "unknown"), "
            + "\(Probe.sysctlString("machdep.cpu.brand_string") ?? "unknown CPU"), "
            + String(format: "%.0f GB", Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824) + " |")
        add("| macOS | \(ProcessInfo.processInfo.operatingSystemVersionString) |")
        add("| Power | \(PowerSource.isOnACPower() ? "mains" : "battery")"
            + "\(ProcessInfo.processInfo.isLowPowerModeEnabled ? ", Low Power Mode on" : "") |")
        add("| Runners | \(runners), each online and idle; keep-awake off (the default) |")
        add("| Window | \(String(format: "%g", r.options.minutes)) minutes asked; \(String(format: "%.1f", r.awakeSeconds)) s awake"
            + (slept > 1 ? String(format: " (**the Mac slept %.0f s during it**)", slept) : "") + " |")
        add()

        add("## Against the budgets")
        add()
        add("| Measure | Result | Budget | Verdict |")
        add("|---|---|---|---|")
        add("| Idle CPU, average over the window | " + String(format: "%.4f%%", cpuPercent)
            + String(format: " (%.3f s CPU in %.0f s)", r.cpuSeconds, r.awakeSeconds)
            + " | under \(Self.cpuBudgetPercent)% | \(Self.verdict(cpuPercent < Self.cpuBudgetPercent)) |")
        let afterPanels = r.afterPanels?.footprint
        // Every reading must have succeeded: a failed one is not a small one.
        let readings = r.footprintSamples.map(\.bytes) + [afterPanels]
        let failedReads = readings.filter { $0 == nil }.count
        let closedMax = readings.compactMap { $0 }.max()
        let memoryOK = failedReads == 0 && closedMax.map { Self.megabytes($0) < Self.memoryBudgetMB } == true
        add("| Memory (physical footprint), panel closed | window: start \(Self.mb(start)), end \(Self.mb(end)), "
            + "largest sample \(Self.mb(r.maxFootprint)); after the panel was built and closed: "
            + "\(Self.mb(afterPanels))"
            + (failedReads > 0 ? "; **\(failedReads) readings failed**" : "")
            + " | under \(Int(Self.memoryBudgetMB)) MB | "
            + "\(failedReads > 0 ? "**not measured**" : Self.verdict(memoryOK)) |")
        add("| Periodic work | \(windowRounds.count) refresh round\(windowRounds.count == 1 ? "" : "s"), \(r.callsInWindow) GitHub calls "
            + "(\(r.notModifiedInWindow) answered 304), \(r.strayCalls) calls outside a round | "
            + "nothing but the \(Int(Self.healthyInterval / 60))-minute GitHub check | "
            + "\(periodicOK ? "within budget in this headless bench" : "**not met**")"
            + (roundMissing ? " (no round in a window that must hold one)" : "") + " |")
        let listFirst = r.panelList.first?.milliseconds ?? .nan
        add("| Panel build, median of \(r.panelList.count) (the list of \(runners)) | "
            + String(format: "%.1f ms (the first build after launch: %.1f ms)", listMedian, listFirst)
            + " | appears within \(Int(Self.panelBudgetMilliseconds)) ms of the click | "
            + "\(listMedian < Self.panelBudgetMilliseconds ? "within budget in this headless bench, for the build alone" : "**over budget**")"
            + (listFirst < Self.panelBudgetMilliseconds ? "" : "; **the first build is over**") + " |")
        add("| Energy impact in Activity Monitor | not measured | 0.0 | see below |")
        add()

        add("## Detail")
        add()
        add("**CPU.** `getrusage(RUSAGE_SELF)` user plus system time over the window, divided by the time the Mac "
            + "was awake in it (`CLOCK_UPTIME_RAW`). The window opens after the first round has shown every runner "
            + String(format: "online (%.1f s after `model.load()`)", r.settleSeconds)
            + ", so launch and that first round are not in it. It includes the fake GitHub's own work, which "
            + "runs in this process, and the bench's one sample a minute.")
        add()
        add("**Memory.** `task_info(TASK_VM_INFO).phys_footprint`, the figure Activity Monitor shows as Memory; "
            + "1 MB here is 1,048,576 bytes. Samples (seconds into the window: footprint):")
        add()
        add(r.footprintSamples.map { String(format: "%.0f s: ", $0.seconds) + Self.mb($0.bytes) }
            .joined(separator: " · "))
        if let after = r.afterPanels {
            add()
            add("After the \(r.panelList.count + r.panelPage.count) panel builds below, with every panel released "
                + "again: \(Self.mb(after.footprint)). The window's samples come before any panel was built, so "
                + "they do not include what SwiftUI keeps once the panel has been shown; this figure does, and "
                + "the verdict takes the larger."
                + (after.kernel.map { " The largest footprint over the process's whole life, launch and the "
                    + "panel builds included: \(Self.mb($0.lifetimeMaxFootprint)) (`ri_lifetime_max_phys_footprint`)." } ?? ""))
        }
        add()
        add("**Periodic work.** Rounds counted from the fake launchd (the supervisor asks it once per tick), "
            + "calls from the fake GitHub. A healthy round asks GitHub twice per runner (the repository, then the "
            + "runner by name): \(callsPerRound) calls for \(runners) runners.")
        add()
        add("| Round | Starts, seconds into the window | Seconds since the previous round | Ticks | GitHub calls | Answered 304 |")
        add("|---|---|---|---|---|---|")
        for (index, round) in r.rounds.enumerated() {
            let offset = round.start >= r.windowStart
                ? String(format: "%.1f", Probe.seconds(round.start - r.windowStart))
                : String(format: "%.1f (before the window)", -Probe.seconds(r.windowStart - round.start))
            let gap = index == 0 ? "the first, as the timer starts"
                : String(format: "%.1f", Probe.seconds(round.start - r.rounds[index - 1].start))
            add("| \(index) | \(offset) | \(gap) | \(round.ticks) | \(round.calls) | \(round.notModified) |")
        }
        if roundMissing {
            add()
            add("**No round fell in the window**, though it lasted at least "
                + "\(Int(Self.windowThatMustHoldARound)) s: the fleet's timer did not fire. It waits "
                + "\(Int(Self.healthyInterval)) s (up to 10% more, as timer tolerance) after each round while "
                + "every runner is healthy.")
        } else if windowRounds.isEmpty {
            add()
            add("No round fell in the window. The fleet waits \(Int(Self.healthyInterval)) s (up to 10% more, "
                + "as timer tolerance) after each round while every runner is healthy, so a window shorter than "
                + "\(Int(Self.windowThatMustHoldARound)) s need not see one.")
        }
        if !r.unexpected.isEmpty {
            add()
            add("Unexpected calls (a healthy runner needs none): \(r.unexpected.joined(separator: ", ")).")
        }
        add()
        if let first = r.kernelStart, let last = r.kernelEnd {
            let idle = last.idleWakeups - first.idleWakeups
            let interrupts = last.interruptWakeups - first.interruptWakeups
            let minutes = max(r.awakeSeconds / 60, 1e-9)
            add("**Wake-ups the kernel counted** (`proc_pid_rusage`, `RUSAGE_INFO_V6`), for every thread of the "
                + "process, AppKit's and the Swift runtime's included: "
                + String(format: "%llu idle wake-ups (%.1f a minute; Activity Monitor's \"Idle Wake Ups\"), "
                         + "%llu interrupt wake-ups (%.1f a minute).", idle, Double(idle) / minutes,
                         interrupts, Double(interrupts) / minutes)
                + " The bench's own once-a-minute sample accounts for about one a minute.")
            let energy = last.energyNanojoules &- first.energyNanojoules
            if energy > 0, last.energyNanojoules >= first.energyNanojoules {
                add()
                add("**Energy.** " + String(format: "%.1f mJ billed to the process over the window (%.3f mW on average), ",
                                            Double(energy) / 1e6, Double(energy) / 1e6 / max(r.awakeSeconds, 1e-9))
                    + "from `ri_energy_nj`. Activity Monitor's Energy Impact is its own score, computed from CPU "
                    + "time, wake-ups and more; it is not reproduced here. The figures above are its main inputs.")
            } else {
                add()
                add("**Energy.** The kernel reported no energy figure for the process. Activity Monitor's Energy "
                    + "Impact is its own score, computed from CPU time, wake-ups and more; it is not reproduced here.")
            }
        }
        add()
        add("**Panel build.** `NSHostingController(rootView: PanelView(...))` with `sizingOptions = "
            + "[.preferredContentSize]`, as the status item makes it on each click, then "
            + "`view.layoutSubtreeIfNeeded()`; built offscreen \(r.panelList.count) times after the window, from "
            + "the model's held state.")
        add()
        add("| Panel | Size | Build: first | Build: median | Build: slowest | Built and drawn: first | Built and drawn: median |")
        add("|---|---|---|---|---|---|---|")
        for (name, builds) in [("The list of \(runners) runners", r.panelList), ("One runner's page", r.panelPage)] {
            let times = builds.map(\.milliseconds)
            let drawn = builds.map(\.drawnMilliseconds)
            let size = builds.first.map { String(format: "%.0f × %.0f pt", $0.size.width, $0.size.height) } ?? "none"
            add("| \(name) | \(size) | "
                + String(format: "%.1f ms | %.1f ms | %.1f ms | %.1f ms | %.1f ms |", times.first ?? .nan,
                         Self.median(times), times.max() ?? .nan, drawn.first ?? .nan, Self.median(drawn)))
        }
        add()
        add("\"Build\" is the measure against the budget. \"Built and drawn\" goes on to size the view to the "
            + "panel's preferred size, lay it out there and draw it once into a bitmap, as the popover's first "
            + "display would. The first build is the first panel since launch: what the first click costs. "
            + "The time from click to panel also includes the popover's window, Core Animation and the window "
            + "server, which no offscreen build has, so these times are a floor for the budget, not the whole of it."
            + (emptyBuilds > 0 ? " **\(emptyBuilds) builds measured no content**, so their times may be too low." : ""))
        add()
        add("Runner states at the end: \(r.finalStates.joined(separator: "; ")).")
        add()

        add("## What the fakes leave out")
        add()
        add("- **Real network latency and the network stack.** GitHub is a `URLProtocol` in this process that "
            + "answers every request after 150 ms: no DNS, TLS, sockets or connection pool, whose CPU and memory "
            + "the app pays. The real `GitHubTransport` and `GitHubClient` run on it, with their ETag cache, and "
            + "GitHub's 304s for unchanged answers are modelled.")
        add("- **`URLSession.shared` and its `URLCache`.** The app's transport uses the shared session, whose "
            + "default configuration keeps a `URLCache` in memory and on disk. The bench uses an ephemeral "
            + "session with no cache.")
        add("- **Real `launchctl` process spawns.** `LaunchAgentService` is not used: it would run `launchctl`. "
            + "The real app runs `launchctl print` once per runner per round (\(runners) child processes every "
            + "5 minutes); spawning them costs Helmr some CPU, and their own CPU is not Helmr's.")
        add("- **What a click on the menu bar icon starts.** Besides building the panel, the status item "
            + "activates the app, shows the popover, makes it key, and starts a refresh of every runner, which "
            + "in the app runs `launchctl print` once per runner (and asks GitHub if a check is due). Part of "
            + "that refresh runs on the main actor while the panel opens. The bench times the panel build only.")
        add("- **File reads on each tick.** The real `repairSessionCreate` reads the runner's launch agent plist "
            + "on every tick; the fake answers from memory. The real registrar reads the folder's `.runner` file "
            + "only when repairing or removing a runner, never on a healthy tick, so a healthy round reads none "
            + "in the app either. The fleet's own reads (the listener log and the runner version) are real.")
        add("- **The menu bar status item, the popover and AppKit's own idle cost.** The bench sets the accessory "
            + "activation policy but shows no status item or window and does not run `NSApplication`'s event "
            + "loop; the main run loop turns only for the fleet's timer and the bench's samples.")
        add("- **The real runner.** No `Runner.Listener` writes to the log, so the fleet's file watchers never fire. "
            + "A real idle listener appends to its log from time to time; each append wakes Helmr to read the "
            + "new lines (without asking GitHub unless a job starts or ends). How often that happens was not "
            + "measured here. The process the fleet watches is the bench itself.")
        add("- **The credential, notifications and the login item.** The token is a constant in memory. In the "
            + "app, a pasted token is read from the Keychain on every request (a round trip to `securityd`, "
            + "\(callsPerRound) per round here), and a GitHub CLI token is asked of `gh` once and kept. "
            + "Notifications and the login item are no-ops; keep-awake is off, so no queued-job lookups and no "
            + "power assertion.")
        add("- **Sleep and wake, network changes, and the user.** Nothing sleeps, wakes, changes networks or "
            + "clicks during the window.")
        add()
        add("Settings live in the private defaults domain `\(Bench.defaultsSuite)`, emptied before and after; "
            + "files in a throwaway home that the bench made and empties first. Nothing touches Helmr's "
            + "settings, `~/.helmr` or launchd.")
        return lines.joined(separator: "\n") + "\n"
    }

    static var configuration: String {
        #if DEBUG
        "debug"
        #else
        "release"
        #endif
    }
}
