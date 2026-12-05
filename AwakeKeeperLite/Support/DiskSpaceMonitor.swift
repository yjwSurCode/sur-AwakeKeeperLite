import Foundation
import Observation

struct DiskUsage: Equatable, Sendable {
    var usedBytes: Int64
    var totalBytes: Int64

    var usedText: String { Self.gigabytes(usedBytes) }
    var totalText: String { Self.gigabytes(totalBytes) }

    /// Decimal gigabytes, two fraction digits, matching Finder and System Settings.
    static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
    }
}

/// Disk amounts in decimal units, the way Finder counts them, so cleanup sizes add up with the header.
enum DiskByteFormat {
    static func string(from bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(bytes, 0), countStyle: .file)
    }
}

/// The startup disk: used space over total capacity.
@MainActor
@Observable
final class DiskSpaceMonitor {
    static let shared = DiskSpaceMonitor()

    private(set) var usage: DiskUsage?
    private var pollTask: Task<Void, Never>?

    private init() {}

    /// Reads the startup disk while the panel is open. The menu bar does not show this number.
    func startPolling() {
        refresh()
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh() {
        usage = Self.sample()
    }

    nonisolated static func sample() -> DiskUsage? {
        let url = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity,
              let available = values.volumeAvailableCapacity,
              total > 0 else { return nil }
        let used = max(Int64(total) - Int64(available), 0)
        return DiskUsage(usedBytes: used, totalBytes: Int64(total))
    }
}
