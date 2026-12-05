import Foundation
import Observation

/// Quits every app except Docker, Grok Build, Cursor, RustDesk, this app, and macOS's own small features, then checks whether the machine
/// is still stalling. Apps first get a normal quit so they can save; whatever is still open is force-quit.
/// A stuck quit on an external disk is killed again, but the disk stays mounted so Dock icons for apps
/// installed there, including ego lite and Feishu, remain.
@MainActor
@Observable
final class MemoryReclaimer {
    static let shared = MemoryReclaimer()

    enum Outcome {
        /// Memory is back down and the Mac answers quickly.
        case smooth
        /// Everything that may be closed is closed, but the kept apps still fill memory.
        case stillBusy
        /// An app would not die because it is waiting on an external drive.
        case stuck
    }

    private(set) var isRunning = false
    /// What the button is doing right now, shown in place of its subtitle.
    private(set) var progressText: String?
    private(set) var statusMessage: String?
    private(set) var outcome: Outcome?

    /// How long apps get to close on their own before they are force-quit.
    private static let grace: Duration = .seconds(2)

    func reclaim() {
        guard !isRunning else { return }
        isRunning = true
        statusMessage = nil
        outcome = nil
        progressText = String(localized: "Closing other apps…")

        Task {
            defer {
                isRunning = false
                progressText = nil
            }
            let before = MemoryMonitor.sample().usagePercent
            var closed: [String] = []
            var stuck: [String] = []
            var wakeNext = false
            var smooth = Smoothness(percent: before, level: 100, touchMilliseconds: 0)
            for round in 0..<4 {
                let victims = await HeavyAppList.shared.unkeptApps()
                if !victims.isEmpty {
                    progressText = String(localized: "Closing \(victims.count) apps…")
                }
                let result = await HeavyAppList.shared.quit(
                    victims,
                    grace: round == 0 ? Self.grace : .zero,
                    wakeExternalVolumes: wakeNext,
                    sweepLeftovers: true
                )
                for name in result.closed where !closed.contains(name) {
                    closed.append(name)
                }
                for name in stuck where !result.stuck.contains(name) && !closed.contains(name) {
                    closed.append(name)
                }
                stuck = result.stuck
                progressText = String(localized: "Checking whether the Mac is still slow…")
                if !result.closed.isEmpty || !stuck.isEmpty {
                    try? await Task.sleep(for: .milliseconds(stuck.isEmpty ? 700 : 1200))
                }
                smooth = await Task.detached(priority: .userInitiated) {
                    Smoothness.measure()
                }.value
                wakeNext = !stuck.isEmpty
                if stuck.isEmpty && (result.closed.isEmpty || !smooth.laggy) { break }
            }
            if !stuck.isEmpty {
                let remaining = await HeavyAppList.shared.unkeptApps()
                let check = await HeavyAppList.shared.quit(remaining, wakeExternalVolumes: true, sweepLeftovers: true)
                for name in check.closed where !closed.contains(name) {
                    closed.append(name)
                }
                for name in stuck where !check.stuck.contains(name) && !closed.contains(name) {
                    closed.append(name)
                }
                stuck = check.stuck
            }
            closed.removeAll { stuck.contains($0) }
            MemoryMonitor.shared.refresh()
            await HeavyAppList.shared.refresh()
            let after = MemoryMonitor.shared.usagePercent
            outcome = !stuck.isEmpty ? .stuck : (smooth.laggy ? .stillBusy : .smooth)
            statusMessage = Self.message(
                closed: closed,
                stuck: stuck,
                before: before,
                after: after,
                laggy: smooth.laggy,
                holders: smooth.laggy ? Self.keptHolders() : nil
            )
            #if DEBUG
            if ProcessInfo.processInfo.environment["AWAKEKEEPER_RECLAIM"] != nil
                || ProcessInfo.processInfo.environment["AWAKEKEEPER_RECLAIM_ONLY"] != nil {
                let line = "\(statusMessage ?? "") laggy=\(smooth.laggy) percent=\(smooth.percent) level=\(smooth.level) touchMs=\(smooth.touchMilliseconds)\n"
                try? FileManager.default.createDirectory(atPath: "/tmp/dkl", withIntermediateDirectories: true)
                try? line.write(toFile: "/tmp/dkl/reclaim-result.txt", atomically: true, encoding: .utf8)
            }
            #endif
        }
    }

    private static func message(
        closed: [String],
        stuck: [String],
        before: Int,
        after: Int,
        laggy: Bool,
        holders: String?
    ) -> String {
        let closedNames = AppNameList.summary(closed)
        let stuckNames = AppNameList.summary(stuck)
        if !stuck.isEmpty && closed.isEmpty {
            return String(localized: "Couldn't force quit \(stuckNames). It is stuck on an external drive")
        }
        if !stuck.isEmpty {
            return String(localized: "Closed \(closedNames). \(stuckNames) is still stuck on an external drive")
        }
        if closed.isEmpty {
            if let holders {
                return String(localized: "Nothing else to close. Memory is \(after) percent, mostly used by \(holders)")
            }
            return String(localized: "Nothing else to close. Memory is \(after) percent")
        }
        if laggy, let holders {
            return String(localized: "Closed \(closedNames). Memory \(before) → \(after) percent, mostly used by \(holders)")
        }
        return String(localized: "Closed \(closedNames). Memory \(before) → \(after) percent")
    }

    /// The two kept apps using the most memory, such as "Grok Build (4.2 GB) and Docker (3.1 GB)".
    private static func keptHolders() -> String? {
        let kept = HeavyAppList.shared.apps.filter(HeavyAppList.shouldKeep).prefix(2)
        guard !kept.isEmpty else { return nil }
        return kept.map { app in
            String(localized: "\(app.name) (\(MemoryByteFormat.string(from: app.bytes)))")
        }
        .formatted(.list(type: .and))
    }
}

/// App names for one line of status text: all of them when there are three or fewer, otherwise the first three and the total.
enum AppNameList {
    static func summary(_ names: [String]) -> String {
        guard names.count > 3 else { return names.formatted(.list(type: .and)) }
        let separator = String(localized: "NameListSeparator", defaultValue: ", ", comment: "Separator between app names in a shortened list. Chinese uses 、.")
        let shown = names.prefix(3).joined(separator: separator)
        return String(localized: "\(shown) and others, \(names.count) apps in all")
    }
}

private struct Smoothness: Sendable {
    var percent: Int
    var level: Int
    var touchMilliseconds: Int

    /// Low free memory, a high menu-bar percentage, or a slow memory touch means the Mac is stalling.
    var laggy: Bool {
        level < 30 || percent > 75 || touchMilliseconds > 120
    }

    static func measure() -> Smoothness {
        let sample = MemoryMonitor.sample()
        return Smoothness(
            percent: sample.usagePercent,
            level: sample.memoryStatusLevel,
            touchMilliseconds: touchMilliseconds()
        )
    }

    /// Touches 32 MB. On a machine that is paging, this takes noticeably longer.
    private static func touchMilliseconds() -> Int {
        let chunk = 32 * 1024 * 1024
        let started = ContinuousClock.now
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16384)
        defer { pointer.deallocate() }
        var offset = 0
        while offset < chunk {
            pointer.storeBytes(of: UInt8(1), toByteOffset: offset, as: UInt8.self)
            offset += 16 * 1024
        }
        let elapsed = started.duration(to: .now)
        return Int((Double(elapsed.components.seconds) * 1000) + (Double(elapsed.components.attoseconds) / 1e15))
    }
}
