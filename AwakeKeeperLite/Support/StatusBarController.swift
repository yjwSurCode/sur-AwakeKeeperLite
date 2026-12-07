import AppKit
import SwiftUI

/// Owns the menu bar item: coffee cup, colored memory %, CPU temperature, and the control panel popover.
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
        ExternalDriveEjector.shared.startWatching()
        LaunchAtLogin.shared.refresh()
        ScreenshotHotkey.shared.recheckPermission()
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
        ExternalDriveEjector.shared.stopWatching()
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
            _ = LidCloseController.shared.isHoldingAwake
            _ = MemoryMonitor.shared.usagePercent
            _ = CPUTemperatureMonitor.shared.celsius
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshButton()
                self?.observeChanges()
            }
        }
    }

    private func refreshButton() {
        guard let button = statusItem?.button else { return }

        let isActive = SleepInhibitor.shared.isActive || LidCloseController.shared.isHoldingAwake
        let percent = MemoryMonitor.shared.usagePercent
        let celsius = CPUTemperatureMonitor.shared.celsius

        let image = MenuBarIcon.image(isActive: isActive)
        image.size = NSSize(width: 16, height: 16)
        button.image = image

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let title = NSMutableAttributedString(
            string: "\(percent)%",
            attributes: [
                .font: font,
                .foregroundColor: Self.memoryColor(for: percent),
                .baselineOffset: -0.5,
            ]
        )
        if let celsius {
            title.append(NSAttributedString(
                string: " \(celsius)°",
                attributes: [
                    .font: font,
                    .foregroundColor: Self.temperatureColor(for: celsius),
                    .baselineOffset: -0.5,
                ]
            ))
        }
        button.attributedTitle = title

        let label = Self.statusLabel(memoryPercent: percent, celsius: celsius)
        button.toolTip = label
        button.setAccessibilityValue(label)
    }

    private static func statusLabel(memoryPercent: Int, celsius: Int?) -> String {
        if let celsius {
            return String(localized: "Memory \(memoryPercent) percent, CPU \(celsius) degrees")
        }
        return String(localized: "Memory \(memoryPercent) percent")
    }

    /// Under 60% green, 60–79% yellow, 80% and above red.
    private static func memoryColor(for percent: Int) -> NSColor {
        if percent < 60 { return .systemGreen }
        if percent < 80 { return .systemYellow }
        return .systemRed
    }

    /// Under 75° green, 75–89° yellow, 90° and above red.
    private static func temperatureColor(for celsius: Int) -> NSColor {
        switch CPUTemperatureBand(celsius: celsius) {
        case .normal: .systemGreen
        case .warm: .systemYellow
        case .hot: .systemRed
        }
    }
}
