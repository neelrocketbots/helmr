import SwiftUI

@main
struct HelmrApp: App {
    var body: some Scene {
        MenuBarExtra("Helmr", systemImage: "circle.dashed") {
            Button("Quit Helmr") { NSApplication.shared.terminate(nil) }
        }
    }
}
