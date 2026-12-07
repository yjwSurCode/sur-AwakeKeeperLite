import AppKit

/// Turns off the built-in display's backlight while the lid is closed and closed-lid mode
/// holds the Mac awake, and puts the old brightness back when the lid opens.
///
/// Without this the panel inside the closed lid stays lit until display sleep, or for good
/// while Keep Display On is on. Only the backlight changes. Letting the display sleep would
/// lock the Mac and interrupt screen sharing. An external display is left alone: with one
/// attached, macOS turns the built-in panel off by itself.
///
/// macOS remembers brightness, so the old value is kept in `UserDefaults` and restored on
/// lid open, on quit, and on the next launch if the app was killed while the lid was closed.
@MainActor
final class LidScreen {
    private static let savedKey = "lidBrightnessBeforeClose"

    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private let getBrightness: GetBrightness?
    private let setBrightness: SetBrightness?

    init() {
        // DisplayServices has no public header. If the symbols are missing, nothing happens.
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        getBrightness = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
            .map { unsafeBitCast($0, to: GetBrightness.self) }
        setBrightness = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
            .map { unsafeBitCast($0, to: SetBrightness.self) }
    }

    private var saved: Float? {
        get { UserDefaults.standard.object(forKey: Self.savedKey) as? Float }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: Self.savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.savedKey)
            }
        }
    }

    func tick(lidClosed: Bool) {
        guard lidClosed else {
            restore()
            return
        }
        guard let getBrightness, let setBrightness else { return }
        let (builtin, external) = displays()
        guard let builtin, !external else { return }
        var current: Float = 0
        guard getBrightness(builtin, &current) == 0, current > 0.001 else { return }
        // The first reading is the one to restore. Anything that raises the brightness later is pushed back to 0.
        if saved == nil { saved = current }
        _ = setBrightness(builtin, 0)
    }

    /// Puts back the brightness from before the lid closed. Keeps the saved value if the
    /// built-in display is offline, so a later call can still restore it.
    func restore() {
        guard let setBrightness, let value = saved, let builtin = displays().builtin else { return }
        if setBrightness(builtin, value) == 0 { saved = nil }
    }

    private func displays() -> (builtin: CGDirectDisplayID?, external: Bool) {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return (nil, false) }
        let online = ids.prefix(Int(count))
        return (online.first { CGDisplayIsBuiltin($0) != 0 }, online.contains { CGDisplayIsBuiltin($0) == 0 })
    }
}
