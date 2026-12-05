import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Observation
import os

private let screenshotLog = AppInfo.logger("Screenshot")

/// Command-F1 starts a screenshot from any app. The picture is saved on the Desktop.
/// The key printed F1 is brightness-down unless function keys are standard, so that media key is watched too.
@MainActor
@Observable
final class ScreenshotHotkey {
    static let shared = ScreenshotHotkey()

    private(set) var lastError: String?
    @ObservationIgnored private var hotKey: EventHotKeyRef?
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var eventTapSource: CFRunLoopSource?
    @ObservationIgnored private var globalMonitor: Any?
    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var captureProcess: Process?
    @ObservationIgnored private var lastTrigger: ContinuousClock.Instant?

    nonisolated(unsafe) static var tapPort: CFMachPort?

    func install() {
        installCarbonHotKey()
        installMonitors()
        installEventTap()
        let trusted = AXIsProcessTrusted()
        screenshotLog.info("install trusted=\(trusted) tap=\(self.eventTap != nil) carbon=\(self.hotKey != nil)")
        if !trusted {
            promptForKeyboardControl()
        }
    }

    /// Picks up a permission granted in System Settings while the app was running, so the warning goes away
    /// and the brightness key gets swallowed without a relaunch.
    func recheckPermission() {
        guard AXIsProcessTrusted() else { return }
        // No tap yet means the app started without permission; monitors added back then may never be fed.
        if eventTap == nil {
            removeMonitors()
            installMonitors()
            installEventTap()
        }
        if lastError == Self.keyboardControlMessage {
            lastError = nil
        }
    }

    private func removeMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        globalMonitor = nil
        localMonitor = nil
    }

    private static var keyboardControlMessage: String {
        String(localized: "Allow AwakeKeeper Lite to control this Mac so Command-F1 can take a screenshot")
    }

    func capture() {
        let now = ContinuousClock.now
        if let lastTrigger, lastTrigger.duration(to: now) < .milliseconds(500) { return }
        if let captureProcess, captureProcess.isRunning { return }
        lastTrigger = now
        lastError = nil
        screenshotLog.info("capture")
        StatusBarController.shared.closePanel()
        startCapture()
    }

    private func installCarbonHotKey() {
        guard hotKey == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            screenshotHotKeyPressed,
            1,
            &eventSpec,
            nil,
            &handler
        )
        guard installed == noErr else { return }
        let hotKeyID = EventHotKeyID(signature: OSType(0x41574B31), id: 1)
        let registered = RegisterEventHotKey(
            UInt32(kVK_F1),
            UInt32(cmdKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKey
        )
        if registered != noErr {
            hotKey = nil
        }
    }

    /// Hears the brightness key. A global event tap often never receives it without Input Monitoring,
    /// while this monitor is delivered once Accessibility is allowed.
    /// Ordinary key presses are only watched when the Carbon hot key could not be registered: a global key-down
    /// monitor wakes the app on every keystroke in every app.
    private func installMonitors() {
        guard globalMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = hotKey == nil ? [.systemDefined, .keyDown] : [.systemDefined]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            guard commandHeld(event) else { return }
            MainActor.assumeIsolated {
                guard screenshotEventMatches(event) else { return }
                ScreenshotHotkey.shared.capture()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            guard commandHeld(event) else { return event }
            MainActor.assumeIsolated {
                guard screenshotEventMatches(event) else { return }
                ScreenshotHotkey.shared.capture()
            }
            return event
        }
    }

    /// Swallows the brightness key when the tap is allowed, so the screen does not dim as well.
    private func installEventTap() {
        guard eventTap == nil, AXIsProcessTrusted() else { return }
        let keyDown = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let systemDefined = CGEventMask(1 << 14)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: keyDown | systemDefined,
            callback: screenshotEventTap,
            userInfo: nil
        ) else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        eventTapSource = source
        Self.tapPort = tap
    }

    private func promptForKeyboardControl() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        lastError = Self.keyboardControlMessage
    }

    /// Local time, the way macOS names its own screenshots. A UTC stamp reads eight hours off in China.
    private static let fileStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()

    private func startCapture() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let stamp = Self.fileStamp.string(from: Date())
        let destination = desktop.appendingPathComponent(String(localized: "Screenshot \(stamp).png")).path
        task.arguments = ["-i", "-d", destination]
        let started = ContinuousClock.now
        task.terminationHandler = { process in
            let failedImmediately = process.terminationStatus != 0
                && started.duration(to: ContinuousClock.now) < .milliseconds(800)
            let shot = URL(fileURLWithPath: destination)
            Task { @MainActor in
                ScreenshotHotkey.shared.captureEnded(
                    failedImmediately: failedImmediately,
                    status: process.terminationStatus,
                    file: shot
                )
            }
        }
        do {
            try task.run()
            captureProcess = task
            screenshotLog.info("screencapture pid=\(task.processIdentifier)")
        } catch {
            screenshotLog.error("screencapture launch failed")
            openSystemScreenshot()
        }
    }

    private func captureEnded(failedImmediately: Bool, status: Int32, file: URL) {
        captureProcess = nil
        screenshotLog.info("screencapture exit=\(status) fast=\(failedImmediately)")
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if status == 0, size > 0 {
            ShotPresenter.shared.present(file: file)
            return
        }
        guard failedImmediately else { return }
        lastError = String(localized: "Allow screen recording to take a screenshot")
        _ = CGRequestScreenCaptureAccess()
        openSystemScreenshot()
    }

    /// The system screenshot app already has permission to draw the capture controls.
    private func openSystemScreenshot() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")
        if NSWorkspace.shared.open(url) {
            screenshotLog.info("opened Screenshot.app")
            return
        }
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(settings)
        }
        StatusBarController.shared.openPanel()
    }
}

private func commandHeld(_ event: NSEvent) -> Bool {
    event.modifierFlags.contains(.command) || CGEventSource.flagsState(.hidSystemState).contains(.maskCommand)
}

private func screenshotHotKeyPressed(
    _ call: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    Task { @MainActor in
        ScreenshotHotkey.shared.capture()
    }
    return noErr
}

private func screenshotEventTap(
    _ proxy: CGEventTapProxy,
    _ type: CGEventType,
    _ event: CGEvent,
    _ userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = ScreenshotHotkey.tapPort {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        return Unmanaged.passUnretained(event)
    }
    guard let nsEvent = NSEvent(cgEvent: event), screenshotEventMatches(nsEvent) else {
        return Unmanaged.passUnretained(event)
    }
    DispatchQueue.main.async {
        ScreenshotHotkey.shared.capture()
    }
    return nil
}

private func screenshotEventMatches(_ event: NSEvent) -> Bool {
    let held = CGEventSource.flagsState(.hidSystemState)
    let command = held.contains(.maskCommand) || event.modifierFlags.contains(.command)
    let shift = held.contains(.maskShift) || event.modifierFlags.contains(.shift)
    let option = held.contains(.maskAlternate) || event.modifierFlags.contains(.option)
    let control = held.contains(.maskControl) || event.modifierFlags.contains(.control)
    guard command, !shift, !option, !control else { return false }
    if event.type == .keyDown {
        return event.keyCode == UInt16(kVK_F1)
    }
    guard event.type == .systemDefined, event.subtype.rawValue == 8 else { return false }
    let data = event.data1
    let keyCode = (data & 0xFFFF0000) >> 16
    let keyState = (data & 0xFF00) >> 8
    let isRepeat = (data & 0x1) != 0
    // The key printed F1 is NX_KEYTYPE_BRIGHTNESS_DOWN.
    return keyCode == 3 && keyState == 0x0A && !isRepeat
}
