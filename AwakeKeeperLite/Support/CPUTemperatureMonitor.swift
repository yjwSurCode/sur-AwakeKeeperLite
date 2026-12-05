import Foundation
import IOKit
import Observation

/// How warm the hottest die reading is.
enum CPUTemperatureBand {
    case normal
    case warm
    case hot

    /// Under 75° is normal for Apple silicon, 75–89° is warm, 90° and above is hot.
    init(celsius: Int) {
        if celsius < 75 {
            self = .normal
        } else if celsius < 90 {
            self = .warm
        } else {
            self = .hot
        }
    }
}

/// Samples the SoC die temperature for the menu bar and the panel header.
@MainActor
@Observable
final class CPUTemperatureMonitor {
    static let shared = CPUTemperatureMonitor()

    /// Hottest die temperature in Celsius. Nil when the sensors cannot be read.
    private(set) var celsius: Int?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var client: CFTypeRef?
    @ObservationIgnored private let refreshInterval: TimeInterval = 2
    /// Every HID service, as last copied. Only the die sensors in it are read each tick.
    @ObservationIgnored private var services: CFArray?
    @ObservationIgnored private var dieIndices: [CFIndex] = []
    /// Copying the service list walks every HID device, so it is redone about once a minute rather than every two seconds.
    @ObservationIgnored private var ticksUntilRescan = 0
    private static let rescanEvery = 30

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
        services = nil
        dieIndices = []
        client = nil
    }

    func refresh() {
        celsius = hottestDieCelsius()
    }

    /// Apple silicon exposes one diode per die region as an HID temperature service
    /// named `PMU tdie` / `PMU2 tdie`. Skin, battery, and NAND sensors are separate.
    /// The hottest diode is the number shown as the CPU temperature.
    private func hottestDieCelsius() -> Int? {
        if services == nil || dieIndices.isEmpty || ticksUntilRescan <= 0 {
            rescanServices()
        }
        ticksUntilRescan -= 1
        guard let services else { return nil }

        var hottest: Double?
        let count = CFArrayGetCount(services)
        for index in dieIndices where index < count {
            guard let service = CFArrayGetValueAtIndex(services, index),
                  let event = IOHIDServiceClientCopyEvent(service, Self.temperatureEventType, 0, 0)?.takeRetainedValue() else {
                continue
            }
            let value = IOHIDEventGetFloatValue(
                Unmanaged.passUnretained(event).toOpaque(),
                Self.temperatureField
            )
            guard value.isFinite, value > 0, value < 125 else { continue }
            hottest = max(hottest ?? value, value)
        }

        guard let hottest else {
            // A sensor list that reads nothing is stale; copy it again on the next tick.
            ticksUntilRescan = 0
            return nil
        }
        return Int(hottest.rounded())
    }

    private func rescanServices() {
        ticksUntilRescan = Self.rescanEvery
        services = nil
        dieIndices = []
        guard let client = ensureClient() else { return }
        let clientPointer = Unmanaged.passUnretained(client).toOpaque()
        let matching = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary
        IOHIDEventSystemClientSetMatching(clientPointer, matching)
        guard let copied = IOHIDEventSystemClientCopyServices(clientPointer)?.takeRetainedValue() else { return }
        services = copied
        for index in 0..<CFArrayGetCount(copied) {
            guard let service = CFArrayGetValueAtIndex(copied, index),
                  let name = productName(service), Self.isDieSensor(name) else { continue }
            dieIndices.append(index)
        }
    }

    private func ensureClient() -> CFTypeRef? {
        if let client { return client }
        guard let created = IOHIDEventSystemClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else {
            return nil
        }
        client = created
        return created
    }

    private func productName(_ service: UnsafeRawPointer) -> String? {
        guard let value = IOHIDServiceClientCopyProperty(service, "Product" as CFString)?.takeRetainedValue() else {
            return nil
        }
        return value as? String
    }

    /// `tdie` is the die diode on Apple silicon. A name containing "cpu" covers other Macs.
    private static func isDieSensor(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("tdie") || lower.contains("cpu")
    }

    private static let temperatureEventType: Int64 = 15
    private static let temperatureField = Int32(temperatureEventType << 16)
}

// MARK: - Private IOKit temperature services

private typealias HIDClient = UnsafeMutableRawPointer
private typealias HIDObject = UnsafeRawPointer

@_silgen_name("IOHIDEventSystemClientCreate")
private func IOHIDEventSystemClientCreate(_ allocator: CFAllocator?) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOHIDEventSystemClientSetMatching")
private func IOHIDEventSystemClientSetMatching(_ client: HIDClient, _ matching: CFDictionary)

@_silgen_name("IOHIDEventSystemClientCopyServices")
private func IOHIDEventSystemClientCopyServices(_ client: HIDClient) -> Unmanaged<CFArray>?

@_silgen_name("IOHIDServiceClientCopyProperty")
private func IOHIDServiceClientCopyProperty(_ service: HIDObject, _ key: CFString) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOHIDServiceClientCopyEvent")
private func IOHIDServiceClientCopyEvent(
    _ service: HIDObject,
    _ type: Int64,
    _ options: Int32,
    _ timestamp: Int64
) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOHIDEventGetFloatValue")
private func IOHIDEventGetFloatValue(_ event: HIDObject, _ field: Int32) -> Double
