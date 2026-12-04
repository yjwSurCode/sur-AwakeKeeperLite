import Foundation

/// How long the active modes stay on. The mode is derived from the stored minute count:
/// zero means no limit, anything else is a custom duration.
enum SleepTimerMode: CaseIterable, Identifiable, Sendable {
    /// Stay on until the user turns the modes off.
    case indefinite
    /// Turn everything off after a user-chosen number of hours and minutes.
    case custom

    var id: Self { self }

    static let defaultCustomMinutes = 30
    static let hourRange = 0...23
    static let minuteRange = 0...59

    init(minutes: Int) {
        self = minutes > 0 ? .custom : .indefinite
    }

    var title: String {
        switch self {
        case .indefinite: String(localized: "No Limit")
        case .custom: String(localized: "Custom")
        }
    }

    /// The minute count stored when the user picks this mode.
    var initialMinutes: Int {
        switch self {
        case .indefinite: 0
        case .custom: Self.defaultCustomMinutes
        }
    }

    /// Combines the two input fields into a minute count, clamped to 1 minute … 23 h 59 min
    /// so a custom duration can never collapse into "no limit".
    static func totalMinutes(hours: Int, minutes: Int) -> Int {
        let hours = min(max(hours, hourRange.lowerBound), hourRange.upperBound)
        let minutes = min(max(minutes, minuteRange.lowerBound), minuteRange.upperBound)
        return max(1, hours * 60 + minutes)
    }
}
