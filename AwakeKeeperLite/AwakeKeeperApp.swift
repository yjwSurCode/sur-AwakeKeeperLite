import SwiftUI

@main
struct AwakeKeeperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Menu bar UI is owned by StatusBarController so the percentage can keep its color.
        Settings {
            EmptyView()
        }
    }
}
