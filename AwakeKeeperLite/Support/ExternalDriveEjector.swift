import Foundation
import Observation

/// Ejects external disks the way Finder does. A disk that is still in use stays mounted.
@MainActor
@Observable
final class ExternalDriveEjector {
    static let shared = ExternalDriveEjector()

    private(set) var isRunning = false
    private(set) var statusMessage: String?
    /// True when every connected external disk was ejected.
    private(set) var didEject = false
    /// True when a disk stayed mounted because it is in use.
    private(set) var showsAsError = false

    func eject() {
        guard !isRunning else { return }
        isRunning = true
        statusMessage = nil
        didEject = false
        showsAsError = false

        Task {
            defer { isRunning = false }
            let outcome = await Task.detached(priority: .userInitiated) {
                ExternalDisks.ejectAll()
            }.value
            didEject = !outcome.ejected.isEmpty && outcome.busy.isEmpty
            showsAsError = !outcome.busy.isEmpty
            if outcome.ejected.isEmpty && outcome.busy.isEmpty {
                statusMessage = String(localized: "No external drive is connected")
            } else if outcome.busy.isEmpty {
                let names = outcome.ejected.joined(separator: ", ")
                statusMessage = String(localized: "Ejected \(names)")
            } else if outcome.ejected.isEmpty {
                let names = outcome.busy.joined(separator: ", ")
                statusMessage = String(localized: "\(names) is in use and was not ejected")
            } else {
                let ejected = outcome.ejected.joined(separator: ", ")
                let busy = outcome.busy.joined(separator: ", ")
                statusMessage = String(localized: "Ejected \(ejected). \(busy) is in use and was not ejected")
            }
        }
    }
}

private enum ExternalDisks {
    struct Outcome: Sendable {
        var ejected: [String]
        var busy: [String]
    }

    private struct Drive {
        var disk: String
        var name: String
    }

    static func ejectAll() -> Outcome {
        var seen: Set<String> = []
        var drives: [Drive] = []
        let volumes = (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []
        for name in volumes where !name.hasPrefix(".") {
            let mount = "/Volumes/\(name)"
            guard let info = diskInfo(mount),
                  info.external,
                  let disk = info.wholeDisk,
                  seen.insert(disk).inserted else { continue }
            drives.append(Drive(disk: disk, name: info.volumeName ?? name))
        }

        var ejected: [String] = []
        var busy: [String] = []
        for drive in drives {
            if eject(drive.disk) {
                ejected.append(drive.name)
            } else {
                busy.append(drive.name)
            }
        }
        return Outcome(ejected: ejected, busy: busy)
    }

    private struct Info {
        var external: Bool
        var wholeDisk: String?
        var volumeName: String?
    }

    private static func diskInfo(_ mount: String) -> Info? {
        let result = run(["info", "-plist", mount])
        guard result.status == 0,
              let root = try? PropertyListSerialization.propertyList(from: result.data, format: nil) as? [String: Any] else {
            return nil
        }
        let mountPoint = root["MountPoint"] as? String ?? ""
        guard mountPoint.hasPrefix("/Volumes/") else { return nil }
        let external = (root["Internal"] as? Bool) == false
            && (root["RemovableMediaOrExternalDevice"] as? Bool) == true
        let whole = (root["ParentWholeDisk"] as? String) ?? (root["DeviceIdentifier"] as? String)
        return Info(external: external, wholeDisk: whole, volumeName: root["VolumeName"] as? String)
    }

    /// Finder's eject: unmount, then power off the disk. A busy disk is left mounted.
    private static func eject(_ disk: String) -> Bool {
        guard disk.hasPrefix("disk") else { return false }
        return run(["eject", disk]).status == 0
    }

    private static func run(_ arguments: [String]) -> (status: Int32, data: Data) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        task.arguments = arguments
        let output = Pipe()
        task.standardOutput = output
        task.standardError = Pipe()
        do {
            try task.run()
        } catch {
            return (1, Data())
        }
        task.waitUntilExit()
        return (task.terminationStatus, output.fileHandleForReading.readDataToEndOfFile())
    }
}
