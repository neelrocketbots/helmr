import AppKit
import SwiftUI

/// Reports its content's size rounded up to whole points.
///
/// A window or popover sized by `preferredContentSize` cannot be a fraction of a point tall. Content
/// that asks for 228.5 is given 228, asks for 228.5 again, and AppKit throws after too many
/// constraint passes ("more Update Constraints in Window passes than there are views in the window").
/// Rounded up, the content asks for 229, gets 229, and the window settles.
public struct WholePoints: Layout {
    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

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
        let host = NSHostingController(rootView: WholePoints { content() })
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
