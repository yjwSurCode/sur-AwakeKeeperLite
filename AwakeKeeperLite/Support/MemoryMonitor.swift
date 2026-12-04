import Darwin
import Foundation
import Observation

struct MemorySample: Sendable {
    var usagePercent: Int
    var usedBytes: UInt64
    var totalBytes: UInt64
    /// Bytes of swap still available. Zero when the system has no swap stats.
    var swapAvailableBytes: UInt64
    /// `kern.memorystatus_level`: percent of memory the kernel still treats as available.
    var memoryStatusLevel: Int
}

/// Samples memory the way Activity Monitor's Memory tab does.
@MainActor
@Observable
final class MemoryMonitor {
    static let shared = MemoryMonitor()

    /// Activity Monitor's "Memory Used" as a percent of physical RAM.
    private(set) var usagePercent = 0

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let refreshInterval: TimeInterval = 2

    private init() {
        refresh()
        start()
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        usagePercent = Self.sample().usagePercent
    }

    nonisolated static func sample() -> MemorySample {
        let empty = MemorySample(
            usagePercent: 0,
            usedBytes: 0,
            totalBytes: ProcessInfo.processInfo.physicalMemory,
            swapAvailableBytes: swapAvailableBytes(),
            memoryStatusLevel: memoryStatusLevel()
        )
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return empty }

        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS, pageSize > 0 else {
            return empty
        }

        // Activity Monitor: App + Wired + Compressed.
        // App memory is anonymous pages that are not purgeable.
        // Compressed is the physical RAM the compressor occupies, which is the "被压缩" column.
        let internalPages = UInt64(stats.internal_page_count)
        let purgeablePages = UInt64(stats.purgeable_count)
        let appPages = internalPages > purgeablePages ? internalPages - purgeablePages : 0
        let usedPages = appPages
            + UInt64(stats.wire_count)
            + UInt64(stats.compressor_page_count)
        let usedBytes = usedPages * UInt64(pageSize)
        let totalBytes = ProcessInfo.processInfo.physicalMemory
        guard totalBytes > 0 else { return empty }

        let percent = Int((Double(usedBytes) / Double(totalBytes) * 100).rounded())
        return MemorySample(
            usagePercent: min(max(percent, 0), 100),
            usedBytes: usedBytes,
            totalBytes: totalBytes,
            swapAvailableBytes: swapAvailableBytes(),
            memoryStatusLevel: memoryStatusLevel()
        )
    }

    nonisolated static func swapAvailableBytes() -> UInt64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let result = sysctlbyname("vm.swapusage", &usage, &size, nil, 0)
        guard result == 0 else { return 0 }
        return usage.xsu_avail
    }

    nonisolated static func memoryStatusLevel() -> Int {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 else { return 100 }
        return Int(level)
    }
}
