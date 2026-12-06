#if DEBUG
import AppKit
import SwiftUI
import Testing
import HelmrCore
@testable import HelmrUI

private func kind(_ state: RunnerState) -> String {
    switch state {
    case .online: "online"
    case .busy: "busy"
    case .connecting: "connecting"
    case .offline: "offline"
    case .registrationLost: "registrationLost"
    case .updating: "updating"
    case .stopped: "stopped"
    case .needsAttention: "needsAttention"
    case .unknown: "unknown"
    case .blockedPublicRepo: "blockedPublicRepo"
    case .preparing: "preparing"
    }
}

@MainActor @Test func theGalleryCoversEveryStateAndLongText() {
    let kinds = Set(GalleryData.scenes.map { kind($0.runner.status.state) })
    #expect(kinds == ["online", "busy", "connecting", "offline", "registrationLost", "updating", "stopped",
                      "needsAttention", "unknown", "blockedPublicRepo", "preparing"])
    // Every fix an isolated runner offers has a scene.
    let fixes = GalleryData.scenes.compactMap(\.runner.answer.fix)
    #expect(fixes.contains(.startEngine(.colima)) && fixes.contains(.openForkSettings)
            && fixes.contains(.installEngine(.colima)))
    #expect(GalleryData.scenes.contains { $0.runner.name.count >= 80 })
    #expect(GalleryData.scenes.contains { ($0.runner.answer.reason ?? "").count >= 200 })
    #expect(GalleryData.scenes.contains { !$0.runner.history.isEmpty })
    #expect(GalleryData.list.count == 3)
    #expect(Set(GalleryData.scenes.map(\.title)).count == GalleryData.scenes.count)
}

/// Writes gallery-light.png and gallery-dark.png into HELMR_GALLERY_DIR.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_GALLERY_DIR"] != nil))
func rendersTheGalleryInLightAndDark() throws {
    let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HELMR_GALLERY_DIR"]))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
        let renderer = ImageRenderer(content: GalleryView().environment(\.colorScheme, scheme))
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("gallery-\(name).png"))
        #expect(png.count > 20_000, "the \(name) render looks empty")
    }
}
#endif
