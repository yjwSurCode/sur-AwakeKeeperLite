import Foundation
import Observation

/// Force-quits every app except Docker, Grok Build, Cursor, RustDesk, this app, and macOS's own small features, then checks whether the machine
/// is still stalling. A stuck quit on an external disk is killed again, but the disk stays mounted so Dock icons for apps
/// installed there, including ego lite and Feishu, remain.
@MainActor
@Observable
final class MemoryReclaimer {
    static let shared = MemoryReclaimer()

    private(set) var isRunning = false
    private(set) var statusMessage: String?
    private(set) var didReachTarget = false

    func reclaim() {
        guard !isRunning else { return }
        isRunning = true
        statusMessage = nil
        didReachTarget = false

        Task {
            defer { isRunning = false }
            var closed: [String] = []
            var stuck: [String] = []
            var wakeNext = false
            var smooth = Smoothness.measure()
            for _ in 0..<4 {
                let round = await HeavyAppList.shared.quitUnkeptApps(wakeExternalVolumes: wakeNext)
                for name in round.closed where !closed.contains(name) {
                    closed.append(name)
                }
                for name in stuck where !round.stuck.contains(name) && !closed.contains(name) {
                    closed.append(name)
                }
                stuck = round.stuck
                try? await Task.sleep(for: .milliseconds(stuck.isEmpty ? 700 : 1200))
                smooth = await Task.detached(priority: .userInitiated) {
                    Smoothness.measure()
                }.value
                wakeNext = !stuck.isEmpty
                if stuck.isEmpty && (round.closed.isEmpty || !smooth.laggy) { break }
            }
            if !stuck.isEmpty {
                let check = await HeavyAppList.shared.quitUnkeptApps(wakeExternalVolumes: true)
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
            let shown = MemoryMonitor.shared.usagePercent
            didReachTarget = stuck.isEmpty && !smooth.laggy
            let closedNames = closed.joined(separator: ", ")
            let stuckNames = stuck.joined(separator: ", ")
            if !stuck.isEmpty && closed.isEmpty {
                statusMessage = String(localized: "Couldn't force quit \(stuckNames). It is stuck on an external drive")
            } else if !stuck.isEmpty {
                statusMessage = String(localized: "Closed \(closedNames). \(stuckNames) is still stuck on an external drive")
            } else if closed.isEmpty {
                statusMessage = String(localized: "Nothing else to close. Memory is \(shown) percent")
            } else if smooth.laggy {
                statusMessage = String(localized: "Closed \(closedNames). Still slow at \(shown) percent because Grok Build, Docker, and RustDesk are still open")
            } else {
                statusMessage = String(localized: "Closed \(closedNames). Memory is now \(shown) percent")
            }
            #if DEBUG
            if ProcessInfo.processInfo.environment["AWAKEKEEPER_RECLAIM"] != nil {
                let line = "\(statusMessage ?? "") laggy=\(smooth.laggy) percent=\(smooth.percent) level=\(smooth.level) touchMs=\(smooth.touchMilliseconds)\n"
                try? line.write(toFile: "/tmp/dkl/reclaim-result.txt", atomically: true, encoding: .utf8)
            }
            #endif
        }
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
