import AppKit

/// Remembers the app the user is actually working in, even while this panel is open.
@MainActor
final class FrontAppTracker {
    static let shared = FrontAppTracker()

    private var lastOtherBundleID: String?
    private var observer: NSObjectProtocol?

    private let alwaysProtected: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.loginwindow",
    ]

    func start() {
        remember(NSWorkspace.shared.frontmostApplication)
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                FrontAppTracker.shared.remember(app)
            }
        }
    }

    /// Bundle IDs that a one-click memory release must leave running.
    func protectedBundleIDs() -> Set<String> {
        var ids = alwaysProtected
        if let own = Bundle.main.bundleIdentifier {
            ids.insert(own)
        }
        if let lastOtherBundleID {
            ids.insert(lastOtherBundleID)
        }
        if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           front != Bundle.main.bundleIdentifier {
            ids.insert(front)
        }
        return ids
    }

    private func remember(_ app: NSRunningApplication?) {
        guard let identifier = app?.bundleIdentifier,
              identifier != Bundle.main.bundleIdentifier else { return }
        lastOtherBundleID = identifier
    }
}
