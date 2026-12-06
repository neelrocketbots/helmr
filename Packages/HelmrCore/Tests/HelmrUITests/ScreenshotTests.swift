#if DEBUG
import AppKit
import SwiftUI
import Testing
import HelmrCore
@testable import HelmrTestSupport
@testable import HelmrUI

/// Never ordered onto the screen, but says it is the key window, so controls draw in their
/// active colours (the accent on the default button, the selected tab and the switches).
private final class ActiveApplication: NSApplication {
    override var isActive: Bool { true }
}

private final class OffscreenWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

/// Renders a view the way the app draws it: in a real window with the wanted appearance, so the
/// AppKit-backed controls (icon buttons, bordered buttons, toggles, tabs) draw too.
@MainActor private func screenshot<Content: View>(_ content: Content, dark: Bool, margin: CGFloat = 16) throws -> Data {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let framed = content
        .padding(margin)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.controlActiveState, .key)
        .environment(\.locale, Locale(identifier: "en_US"))
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)
    let host = NSHostingView(rootView: framed)
    host.appearance = appearance
    let size = host.fittingSize
    let window = OffscreenWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                 backing: .buffered, defer: false)
    window.appearance = appearance
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    // Controls draw their active look only in a window the system counts as shown, and the test
    // process cannot become the active app. So the window is transparent and far off every display,
    // and the application says it is active.
    if !(NSApp is ActiveApplication) { object_setClass(NSApp, ActiveApplication.self) }
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    // Let SwiftUI finish its first pass, including .task work.
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    host.layoutSubtreeIfNeeded()
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    appearance?.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: rep) }
    // 2x: the rep is made at the backing scale; draw it again at 2x if the screen gave 1x.
    let scaled = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    scaled.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: scaled)
    NSGraphicsContext.current?.imageInterpolation = .high
    rep.draw(in: NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    return try #require(scaled.representation(using: .png, properties: [:]))
}

private func panelCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    content()
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.15)))
}

@MainActor private final class ShotRig {
    let scratch = ScratchDefaults("shot")
    let defaults: UserDefaults
    let settings: SettingsStore
    let account = FakeAccount()

    init() {
        defaults = scratch.make()
        settings = SettingsStore(defaults: defaults)
        account.login = .success("example-user")
        account.repos = .success([
            RepoSummary(owner: "acme", name: "widget", isPrivate: true),
            RepoSummary(owner: "acme", name: "gadget", isPrivate: true),
            RepoSummary(owner: "acme", name: "docs-site", isPrivate: true),
            RepoSummary(owner: "acme", name: "website", isPrivate: false),
        ])
    }

    deinit { scratch.discard() }

    func setupModel(engines: [EngineStatus] = []) -> SetupModel {
        let commands = FakeCommands()
        commands.result = CommandResult(exitCode: 0, stdout: "gho_example\n")
        let gh = GHCLI(executable: URL(fileURLWithPath: "/opt/homebrew/bin/gh"), commands: commands)
        let account = account
        return SetupModel(services: SetupServices(
            gh: gh, keychain: InMemoryTokenStore(), credentials: CredentialSwitch(),
            makeAccount: { _ in account }, settings: settings, hostName: "Example’s MacBook Pro",
            runSetup: { _, progress in progress(.installing) },
            onAdded: { _ in }, detectEngines: { engines }, machineCPUs: 10, machineMemoryGB: 16), startAtChoose: false)
    }
}

/// Writes the README images into HELMR_SCREENSHOT_DIR, in the dark appearance.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_SCREENSHOT_DIR"] != nil))
func rendersTheReadmeScreenshots() async throws {
    let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HELMR_SCREENSHOT_DIR"]))
    // Date.formatted reads the process time zone, not the environment's, so the images do not
    // depend on the machine that renders them.
    let savedZone = getenv("TZ").map { String(cString: $0) }
    setenv("TZ", "UTC", 1)
    tzset()
    NSTimeZone.resetSystemTimeZone()
    defer {
        if let savedZone { setenv("TZ", savedZone, 1) } else { unsetenv("TZ") }
        tzset()
        NSTimeZone.resetSystemTimeZone()
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let now = GalleryData.now
    let format: (Date) -> String = { _ in "14:43" }
    let running = try #require(GalleryData.scenes.first { $0.title == "Running a job" }).runner
    let needsYou = try #require(GalleryData.scenes.first { $0.title == "Needs you: sign in again" }).runner

    let list = [
        GalleryData.runner("widget", .busy(job: "build and test"), job: GalleryData.job,
                           jobStartedAt: now.addingTimeInterval(-150)),
        GalleryData.runner("gadget", .online),
        GalleryData.runner("docs-site", .online),
    ]

    let rig = ShotRig()
    let runnerType = rig.setupModel()
    await runnerType.connect()
    runnerType.runnerType = .isolated
    let engine = rig.setupModel(engines: [
        EngineStatus(kind: .appleContainer, availability: .ready),
        EngineStatus(kind: .dockerDesktop, availability: .notInstalled, dockerContext: "desktop-linux"),
        EngineStatus(kind: .orbStack, availability: .notRunning, dockerContext: "orbstack"),
        EngineStatus(kind: .colima, availability: .ready, dockerContext: "colima"),
    ])
    await engine.connect()
    engine.runnerType = .isolated
    await engine.continueToNext()
    #expect(engine.page == .engine)
    let choose = rig.setupModel()
    await choose.connect()
    await choose.continueToNext()
    #expect(choose.page == .repository)
    let done = rig.setupModel()
    await done.connect()
    await done.addRunner()
    #expect(done.stage == .done)

    let services = ModelRig()
    let appModel = services.model()
    let account = AccountInfo()
    account.lookupSucceeded("example-user")
    account.source = .githubCLI

    do {
        let dark = true
        let suffix = "dark"
        func write(_ name: String, _ data: Data) throws {
            try data.write(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
            #expect(data.count > 10_000, "\(name) \(suffix) looks empty")
        }
        try write("panel", screenshot(panelCard {
            RunnerListContent(runners: list, overall: AnswerBuilder.overall(list.map { ($0.name, $0.answer) }),
                              now: now, actions: .none)
        }, dark: dark))
        try write("runner-running", screenshot(panelCard {
            RunnerPageContent(runner: running, canGoBack: true, isBusy: false, detailsOpen: .constant(true),
                              now: now, formatTime: format, actions: .none)
        }, dark: dark))
        try write("runner-needs-you", screenshot(panelCard {
            RunnerPageContent(runner: needsYou, canGoBack: true, isBusy: false, detailsOpen: .constant(false),
                              now: now, formatTime: format, actions: .none)
        }, dark: dark))
        try write("setup-runner-type", screenshot(panelCard { SetupView(model: runnerType, onClose: {}) }, dark: dark))
        try write("setup-engine", screenshot(panelCard { SetupView(model: engine, onClose: {}) }, dark: dark))
        try write("setup-choose", screenshot(panelCard { SetupView(model: choose, onClose: {}) }, dark: dark))
        let isolated = try #require(GalleryData.scenes.first { $0.title == "Isolated: waiting for a job" }).runner
        try write("runner-isolated", screenshot(panelCard {
            RunnerPageContent(runner: isolated, canGoBack: true, isBusy: false, detailsOpen: .constant(true),
                              now: now, formatTime: format, actions: .none)
        }, dark: dark))
        try write("setup-done", screenshot(panelCard { SetupView(model: done, onClose: {}) }, dark: dark))
        // The whole Settings window's content, as the window shows it: no card around it. With the
        // released version and the update controls, as a release build has them.
        let versionFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../version.txt").standardized
        let version = try String(contentsOf: versionFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let updates = UpdatesModel()
        updates.canCheck = true
        updates.automaticallyChecks = true
        try write("settings", screenshot(
            SettingsView(model: appModel, account: account, version: version, updates: updates, onSignIn: {},
                         onShowLogs: {}, onQuit: {}),
            dark: dark, margin: 0))
    }
}
#endif

