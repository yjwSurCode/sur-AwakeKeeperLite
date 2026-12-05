import AppKit
import DiskArbitration
import Foundation
import Observation

/// A connected external disk. Partitions and APFS volumes on the same device are one drive.
struct ExternalDrive: Identifiable, Hashable, Sendable {
    /// Whole-disk identifier such as `disk5`. Ejecting it unmounts every volume on the device.
    let disk: String
    let volumeNames: [String]
    let mountPaths: [String]

    var id: String { disk }
    var name: String { volumeNames.formatted(.list(type: .and)) }
}

/// Ejects external disks the way Finder does. A disk that is still in use stays mounted, and the panel names
/// the apps holding it so they can be quit first. Disk images, such as the Grok Build installer Grok Build runs from, are not drives.
@MainActor
@Observable
final class ExternalDriveEjector {
    static let shared = ExternalDriveEjector()

    /// Drives connected right now, or nil before the first look.
    private(set) var drives: [ExternalDrive]?
    private(set) var isRunning = false
    private(set) var progressText: String?
    private(set) var statusMessage: String?
    /// True when every connected external disk was ejected.
    private(set) var didEject = false
    /// True when a disk stayed mounted.
    private(set) var showsAsError = false
    /// Apps keeping a drive mounted that the panel may quit. Kept apps such as Grok Build are never listed.
    private(set) var quittableBlockers: [HeavyApp] = []
    /// The drives `quittableBlockers` are holding.
    private(set) var blockedDrives: [ExternalDrive] = []

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// How long a blocking app gets to close on its own before it is force-quit.
    private static let grace: Duration = .seconds(4)

    private init() {}

    /// Follows drives being connected and removed while the panel is open.
    func startWatching() {
        refresh()
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    ExternalDriveEjector.shared.refresh()
                }
            }
        }
    }

    func stopWatching() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers {
            center.removeObserver(observer)
        }
        observers = []
    }

    func refresh() {
        Task {
            let found = await Task.detached(priority: .utility) {
                ExternalDisks.connected()
            }.value
            guard !isRunning else { return }
            drives = found
            let connected = Set(found.map(\.id))
            if blockedDrives.contains(where: { !connected.contains($0.id) }) {
                clearBlockers()
                statusMessage = nil
                showsAsError = false
            }
        }
    }

    var subtitle: String {
        if isRunning, let progressText {
            return progressText
        }
        guard let drives else {
            return String(localized: "Ejects connected drives the way Finder does. A drive in use stays mounted")
        }
        guard !drives.isEmpty else {
            return String(localized: "No external drive is connected")
        }
        let names = drives.map(\.name).formatted(.list(type: .and))
        return String(localized: "Connected: \(names). A drive in use stays mounted")
    }

    var quitButtonTitle: String {
        let names = AppNameList.summary(quittableBlockers.map(\.name))
        return String(localized: "Quit \(names) and Eject")
    }

    var quitConfirmation: String {
        let apps = AppNameList.summary(quittableBlockers.map(\.name))
        let drives = blockedDrives.map(\.name).formatted(.list(type: .and))
        return String(localized: "Quit \(apps) and eject \(drives)? Anything unsaved in these apps may be lost.")
    }

    func eject() {
        run(quitting: [])
    }

    func quitBlockersAndEject() {
        run(quitting: quittableBlockers)
    }

    private func run(quitting blockers: [HeavyApp]) {
        guard !isRunning else { return }
        isRunning = true
        statusMessage = nil
        didEject = false
        showsAsError = false
        clearBlockers()

        Task {
            defer {
                isRunning = false
                progressText = nil
            }
            if !blockers.isEmpty {
                progressText = String(localized: "Quitting \(AppNameList.summary(blockers.map(\.name)))…")
                _ = await HeavyAppList.shared.quit(
                    blockers,
                    grace: Self.grace,
                    wakeExternalVolumes: true,
                    sweepLeftovers: false
                )
                // Give the kernel a moment to close the files the killed processes held.
                try? await Task.sleep(for: .milliseconds(500))
            }

            let connected = await Task.detached(priority: .userInitiated) {
                ExternalDisks.connected()
            }.value
            guard !connected.isEmpty else {
                drives = []
                statusMessage = String(localized: "No external drive is connected")
                return
            }

            var ejected: [ExternalDrive] = []
            var refused: [(drive: ExternalDrive, dissenters: [String])] = []
            var silent: [ExternalDrive] = []
            for drive in connected {
                progressText = String(localized: "Ejecting \(drive.name)…")
                let result = await Task.detached(priority: .userInitiated) {
                    ExternalDisks.eject(drive)
                }.value
                switch result {
                case .ejected:
                    ejected.append(drive)
                case .busy(let dissenters):
                    refused.append((drive, dissenters))
                case .noResponse:
                    silent.append(drive)
                }
            }

            var holders: [ExternalDrive: [HeavyApp]] = [:]
            for (drive, _) in refused {
                let paths = drive.mountPaths
                holders[drive] = await Task.detached(priority: .userInitiated) {
                    let pids = paths.reduce(into: Set<Int32>()) { $0.formUnion(OpenFiles.pids(onVolume: $1)) }
                    return HeavyAppList.owners(of: pids)
                }.value
            }

            var sentences: [String] = []
            if !ejected.isEmpty {
                let names = ejected.map(\.name).formatted(.list(type: .and))
                sentences.append(refused.isEmpty && silent.isEmpty
                    ? String(localized: "Ejected \(names). It is safe to unplug")
                    : String(localized: "Ejected \(names)"))
            }
            var quittable: [HeavyApp] = []
            for (drive, dissenters) in refused {
                let owners = holders[drive] ?? []
                for owner in owners where !HeavyAppList.isLooseProcess(owner) && !HeavyAppList.shouldKeep(owner) {
                    if !quittable.contains(where: { $0.id == owner.id }) {
                        quittable.append(owner)
                    }
                }
                var users = owners.map(\.name)
                if users.isEmpty {
                    users = dissenters
                }
                var unique: [String] = []
                for name in users where !unique.contains(name) {
                    unique.append(name)
                }
                if unique.isEmpty {
                    sentences.append(String(localized: "\(drive.name) is in use and was not ejected"))
                } else {
                    sentences.append(String(localized: "\(drive.name) was not ejected. \(AppNameList.summary(unique)) is using it"))
                }
            }
            for drive in silent {
                sentences.append(String(localized: "\(drive.name) did not respond. Try again in a moment"))
            }

            let separator = String(localized: "SentenceSeparator", defaultValue: ". ", comment: "Joins two sentences in one status line. Chinese uses 。")
            statusMessage = sentences.joined(separator: separator)
            didEject = refused.isEmpty && silent.isEmpty
            showsAsError = !didEject
            quittableBlockers = quittable
            blockedDrives = quittable.isEmpty ? [] : refused.map(\.drive)
            drives = await Task.detached(priority: .utility) {
                ExternalDisks.connected()
            }.value
        }
    }

    private func clearBlockers() {
        quittableBlockers = []
        blockedDrives = []
    }
}

private enum ExternalDisks {
    enum EjectResult: Sendable {
        case ejected
        /// Unmount was refused. `dissenters` are the process names `diskutil` reported.
        case busy(dissenters: [String])
        case noResponse
    }

    /// External drives Finder would show an eject button for. Network shares and disk images are left out;
    /// a removable card in a built-in reader is included.
    static func connected() -> [ExternalDrive] {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return [] }
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeNameKey],
            options: [.skipHiddenVolumes]
        ) ?? []

        var order: [String] = []
        var names: [String: [String]] = [:]
        var paths: [String: [String]] = [:]
        for url in volumes where url.path.hasPrefix("/Volumes/") {
            guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
                  let description = DADiskCopyDescription(disk) as? [String: Any],
                  isExternal(description),
                  let whole = DADiskCopyWholeDisk(disk),
                  let bsd = DADiskGetBSDName(whole).map({ String(cString: $0) }),
                  bsd.hasPrefix("disk") else { continue }
            if names[bsd] == nil {
                order.append(bsd)
            }
            let name = (description[kDADiskDescriptionVolumeNameKey as String] as? String) ?? url.lastPathComponent
            names[bsd, default: []].append(name)
            paths[bsd, default: []].append(url.path)
        }
        return order.map { ExternalDrive(disk: $0, volumeNames: names[$0] ?? [], mountPaths: paths[$0] ?? []) }
    }

    private static func isExternal(_ description: [String: Any]) -> Bool {
        if description[kDADiskDescriptionVolumeNetworkKey as String] as? Bool == true { return false }
        let model = (description[kDADiskDescriptionDeviceModelKey as String] as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        let bus = description[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? ""
        if model == "Disk Image" || bus == "Virtual Interface" {
            #if DEBUG
            if let test = ProcessInfo.processInfo.environment["AWAKEKEEPER_EJECT_TEST_VOLUME"],
               description[kDADiskDescriptionVolumeNameKey as String] as? String == test {
                return true
            }
            #endif
            return false
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["AWAKEKEEPER_EJECT_TEST_VOLUME"] != nil { return false }
        #endif
        let isInternal = description[kDADiskDescriptionDeviceInternalKey as String] as? Bool
        let removable = description[kDADiskDescriptionMediaRemovableKey as String] as? Bool ?? false
        let ejectable = description[kDADiskDescriptionMediaEjectableKey as String] as? Bool ?? false
        return isInternal == false || (removable && ejectable)
    }

    /// Finder's eject: unmount every volume, then power off the device. A busy disk is left mounted.
    static func eject(_ drive: ExternalDrive) -> EjectResult {
        let result = runCommand("/usr/sbin/diskutil", arguments: ["eject", drive.disk], timeout: 45)
        if result.timedOut { return .noResponse }
        if result.status == 0 { return .ejected }
        return .busy(dissenters: dissenters(in: result.errorText))
    }

    /// Reads "Unmount was dissented by PID 63655 (/usr/bin/tail)".
    private static func dissenters(in text: String) -> [String] {
        text.split(separator: "\n").compactMap { line -> String? in
            guard line.contains("dissented by PID"),
                  let open = line.firstIndex(of: "("),
                  let close = line.lastIndex(of: ")"),
                  open < close else { return nil }
            let path = String(line[line.index(after: open)..<close])
            let name = URL(fileURLWithPath: path).lastPathComponent
            return name.isEmpty ? nil : name
        }
    }
}
