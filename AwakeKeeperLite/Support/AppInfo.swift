import Foundation
import os

enum AppInfo {
    static let fallbackName = "AwakeKeeper Lite"

    /// The user-visible app name, used in the Quit button and in assertion names.
    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? fallbackName
    }

    static var subsystem: String {
        Bundle.main.bundleIdentifier ?? "AwakeKeeperLite"
    }

    static func logger(_ category: String) -> Logger {
        Logger(subsystem: subsystem, category: category)
    }
}
