import Foundation

/// The two ways the app can hold the Mac awake. Each maps to one IOKit power assertion.
enum SleepBlockMode: String, CaseIterable, Identifiable, Sendable {
    /// Blocks idle system sleep; the display is still allowed to turn off.
    case preventIdleSleep
    /// Blocks idle display sleep, which also keeps the system awake.
    case keepDisplayAwake

    var id: String { rawValue }

    /// The IOKit assertion type string (`kIOPMAssertionType…`).
    var assertionType: String {
        switch self {
        case .preventIdleSleep: "PreventUserIdleSystemSleep"
        case .keepDisplayAwake: "PreventUserIdleDisplaySleep"
        }
    }

    var title: String {
        switch self {
        case .preventIdleSleep: String(localized: "Keep Mac Awake")
        case .keepDisplayAwake: String(localized: "Keep Display On")
        }
    }

    var subtitle: String {
        switch self {
        case .preventIdleSleep:
            String(localized: "Display can turn off; background tasks keep running")
        case .keepDisplayAwake:
            String(localized: "Display stays on — ideal for videos and presentations")
        }
    }

    var symbolName: String {
        switch self {
        case .preventIdleSleep: "cup.and.saucer.fill"
        case .keepDisplayAwake: "sun.max.fill"
        }
    }
}
