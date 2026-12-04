import AppKit
import SwiftUI

/// Owns the menu bar item: coffee cup, colored memory %, and the control panel popover.
@MainActor
final class StatusBarController: NSObject {
    static let shared = StatusBarController()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var eventMonitor: Any?
    private var isObserving = false

    func install() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeft
            button.imageHugsTitle = true
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityTitle(AppInfo.displayName)
        }
        statusItem = item

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        let host = NSHostingController(rootView: ControlCenterPanel())
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        self.popover = popover

        startObserving()
        refreshButton()
    }

    func openPanel() {
        guard let button = statusItem?.button, let popover, !popover.isShown else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        HeavyAppList.shared.startPolling()
        DiskSpaceMonitor.shared.startPolling()
        // The opening click is still in progress; watching mouse-down now would close it immediately.
        DispatchQueue.main.async { [weak self] in
            self?.installEventMonitor()
        }
    }

    func closePanel() {
        popover?.performClose(nil)
        removeEventMonitor()
        HeavyAppList.shared.stopPolling()
        DiskSpaceMonitor.shared.stopPolling()
    }

    @objc private func togglePanel(_ sender: Any?) {
        guard let popover else { return }
        if popover.isShown {
            closePanel()
        } else {
            openPanel()
        }
    }

    private func installEventMonitor() {
        removeEventMonitor()
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closePanel()
            }
        }
    }

    private func removeEventMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
        eventMonitor = nil
    }

    private func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        observeChanges()
    }

    private func observeChanges() {
        withObservationTracking {
            _ = SleepInhibitor.shared.isActive
            _ = MemoryMonitor.shared.usagePercent
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshButton()
                self?.observeChanges()
            }
        }
    }

    private func refreshButton() {
        guard let button = statusItem?.button else { return }

        let isActive = SleepInhibitor.shared.isActive
        let percent = MemoryMonitor.shared.usagePercent
        let color = Self.color(for: percent)

        let image = MenuBarIcon.image(isActive: isActive)
        image.size = NSSize(width: 16, height: 16)
        button.image = image

        let text = "\(percent)%"
        button.attributedTitle = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: color,
                .baselineOffset: -0.5,
            ]
        )
        let memoryLabel = String(localized: "Memory \(percent) percent")
        button.toolTip = memoryLabel
        button.setAccessibilityValue(memoryLabel)
    }

    /// Under 60% green, 60–79% yellow, 80% and above red.
    private static func color(for percent: Int) -> NSColor {
        if percent < 60 { return .systemGreen }
        if percent < 80 { return .systemYellow }
        return .systemRed
    }
}
