import AppKit
import HelmrCore
import Observation
import SwiftUI

/// The menu bar icon and the panel it opens.
@MainActor
public final class StatusItemController: NSObject, NSPopoverDelegate {
    private let item: NSStatusItem
    private let popover = NSPopover()
    private let model: AppModel
    private let onAdd: () -> Void
    private let onSettings: () -> Void

    public init(model: AppModel, onAdd: @escaping () -> Void, onSettings: @escaping () -> Void) {
        self.model = model
        self.onAdd = onAdd
        self.onSettings = onSettings
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        item.button?.target = self
        item.button?.action = #selector(toggle(_:))
        updateIcon()
        observeAnswer()
    }

    /// Redraws the icon whenever the overall answer changes. Observation fires once, so re-arm.
    private func observeAnswer() {
        withObservationTracking {
            _ = model.overall
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateIcon()
                self?.observeAnswer()
            }
        }
    }

    private func updateIcon() {
        let answer = model.overall
        let image = NSImage(systemSymbolName: answer.symbolName, accessibilityDescription: nil)
        image?.isTemplate = true // macOS tints it for any menu bar
        item.button?.image = image
        item.button?.toolTip = "Helmr: \(answer.headline)"
        item.button?.setAccessibilityLabel("Helmr: \(answer.headline)")
    }

    @objc private func toggle(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            show()
        }
    }

    private func show() {
        guard let button = item.button else { return }
        // Built now, from state the model already holds; released in popoverDidClose.
        let host = NSHostingController(rootView: WholePoints {
            PanelView(
                model: model,
                onAdd: { [weak self] in
                    self?.close()
                    self?.onAdd()
                },
                onSettings: { [weak self] in
                    self?.close()
                    self?.onSettings()
                })
        })
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        // An agent app is not made active by a click on its status item. Without this the panel
        // gets no keyboard focus, and a transient popover may not close on an outside click or Esc.
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        host.view.window?.makeKey()
        // Freshen in the background; the panel is already on screen with what the model had.
        Task { await model.refresh() }
    }

    public func close() {
        popover.performClose(nil)
    }

    public func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
    }
}
