import AppKit
import SwiftUI

/// Clears keyboard focus whenever the panel becomes key, so opening it never lands the
/// insertion point in a duration field.
struct PanelFocusReset: NSViewRepresentable {
    func makeNSView(context: Context) -> HookView {
        HookView()
    }

    func updateNSView(_ nsView: HookView, context: Context) {}

    final class HookView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowKeyStateDidChange(_:)),
                name: NSWindow.didBecomeKeyNotification,
                object: window
            )
        }

        @objc private func windowKeyStateDidChange(_ notification: Notification) {
            window?.makeFirstResponder(nil)
        }
    }
}
