import AppKit
import SwiftUI

/// One window that hosts a SwiftUI view. The view exists only while the window is open.
@MainActor
public final class HostedWindow: NSObject, NSWindowDelegate {
    private let title: String
    private var window: NSWindow?
    /// Called when the window closes, however it was closed.
    public var onClose: (() -> Void)?

    public init(title: String) {
        self.title = title
    }

    public var isOpen: Bool { window != nil }

    /// Opens the window with this content, or brings the open one to the front.
    public func show(_ content: () -> some View) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let host = NSHostingController(rootView: content())
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    public func close() {
        window?.close()
    }

    public func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        onClose?()
    }
}
