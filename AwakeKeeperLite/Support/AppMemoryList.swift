import AppKit
import Darwin
import Foundation
import Observation

@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsibilityPID(for pid: Int32) -> Int32

/// One running application whose processes together use more than 500 MB.
struct HeavyApp: Identifiable, Equatable, Sendable {
    let bundlePath: String
    let bundleIdentifier: String?
    let name: String
    let bytes: UInt64
    /// Every process counted toward `bytes`, including helpers inside the app.
    let pids: [Int32]

    var id: String { bundlePath }
}

/// Lists GUI apps by Activity Monitor's memory footprint, largest first.
@MainActor
@Observable
final class HeavyAppList {
    static let shared = HeavyAppList()
    static let threshold: UInt64 = 500 * 1024 * 1024

    private(set) var apps: [HeavyApp] = []
    private(set) var hasLoaded = false
    private(set) var lastError: String?
    private var pollTask: Task<Void, Never>?

    /// Scans while the panel is open. A full process list is expensive, and reading bundles on an
    /// external disk wakes that disk, so this stays off when the panel is closed.
    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh() async {
        let threshold = Self.threshold
        let apps = await Task.detached(priority: .utility) {
            AppMemorySnapshot.apps(over: threshold)
        }.value
        guard !Task.isCancelled else { return }
        self.apps = apps
        hasLoaded = true
    }

    /// Force-quits every selected app, including helpers that live outside the bundle.
    func forceQuit(ids: Set<String>) {
        let chosen = apps.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return }
        lastError = nil
        for app in chosen {
            AppMemorySnapshot.requestTermination(of: app)
        }
        Task {
            let round = await Task.detached(priority: .userInitiated) {
                AppMemorySnapshot.killAndClassify(chosen, wakeExternalVolumes: true, sweepLeftovers: false)
            }.value
            let stuckIDs = Set(round.stuckIDs)
            apps.removeAll { round.closedIDs.contains($0.id) && !stuckIDs.contains($0.id) }
            if !round.stuckNames.isEmpty {
                lastError = String(localized: "Couldn't force quit \(round.stuckNames.joined(separator: ", ")).")
            }
        }
    }

    /// Every running app except Docker, Grok Build, Cursor, RustDesk, this app, and macOS's own small features.
    /// Apps of any size are included, so a leftover helper on an external disk is not skipped.
    func unkeptApps() async -> [HeavyApp] {
        let candidates = await Task.detached(priority: .utility) {
            AppMemorySnapshot.apps(over: 0)
        }.value
        let victims = candidates.filter { !Self.shouldKeep($0) }
        #if DEBUG
        if let only = ProcessInfo.processInfo.environment["AWAKEKEEPER_RECLAIM_ONLY"] {
            return victims.filter { $0.bundlePath.hasPrefix(only) }
        }
        #endif
        return victims
    }

    /// Asks the apps to quit and gives them `grace` to save and close, then force-quits whatever is left, helpers included.
    /// `sweepLeftovers` also kills ego lite and Feishu helpers that outlived their app; only a full memory release wants that.
    func quit(
        _ targets: [HeavyApp],
        grace: Duration = .zero,
        wakeExternalVolumes: Bool,
        sweepLeftovers: Bool
    ) async -> QuitRound {
        guard !targets.isEmpty else { return QuitRound(closed: [], stuck: [], stuckVolumes: []) }
        if grace > .zero {
            let asked = targets.flatMap { AppMemorySnapshot.askToQuit($0) }
            let deadline = ContinuousClock.now + grace
            while asked.contains(where: { !$0.isTerminated }), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        for app in targets {
            AppMemorySnapshot.requestTermination(of: app)
        }
        #if DEBUG
        let sweep = sweepLeftovers && ProcessInfo.processInfo.environment["AWAKEKEEPER_RECLAIM_ONLY"] == nil
        #else
        let sweep = sweepLeftovers
        #endif
        let round = await Task.detached(priority: .userInitiated) {
            AppMemorySnapshot.killAndClassify(targets, wakeExternalVolumes: wakeExternalVolumes, sweepLeftovers: sweep)
        }.value
        let stuckIDs = Set(round.stuckIDs)
        apps.removeAll { round.closedIDs.contains($0.id) && !stuckIDs.contains($0.id) }
        return QuitRound(closed: round.closedNames, stuck: round.stuckNames, stuckVolumes: round.stuckVolumes)
    }

    /// Groups processes into the apps that own them, the way the heavy-app list does.
    nonisolated static func owners(of pids: Set<Int32>) -> [HeavyApp] {
        AppMemorySnapshot.apps(holding: pids)
    }

    /// A process outside any `.app`, as returned by `owners(of:)`. It is shown by name but `quit` never touches it.
    nonisolated static func isLooseProcess(_ app: HeavyApp) -> Bool {
        AppMemorySnapshot.isLoose(app)
    }

    /// Docker, Grok Build, Cursor, and RustDesk stay open. So does AwakeKeeper Lite, and the small macOS features
    /// that live in /System/Library, such as the menu bar, Control Center, Wi-Fi, wallpaper, and input method.
    /// Full apps in /System/Applications, such as Safari and Mail, are still closed.
    /// The updated Cursor build is `Grok Build.app`. On an external disk the bundle identifier is not read, so the folder name has to match too.
    static func shouldKeep(_ app: HeavyApp) -> Bool {
        if Self.isSystemFeature(app.bundlePath) {
            return true
        }
        let keptIDs: Set<String> = [
            Bundle.main.bundleIdentifier ?? "",
            "com.docker.docker",
            "com.todesktop.230313mzl4w4u92",
            "com.carriez.rustdesk",
        ]
        if let identifier = app.bundleIdentifier, keptIDs.contains(identifier) {
            return true
        }
        let path = app.bundlePath
        return path.contains("/Cursor.app")
            || path.contains("/Grok Build.app")
            || path.contains("/Docker.app")
            || path.contains("/RustDesk.app")
            || path.contains("AwakeKeeper Lite.app")
    }

    /// Menu bar, window manager, Wi-Fi, wallpaper, input method, and the other pieces macOS runs for itself.
    private static func isSystemFeature(_ path: String) -> Bool {
        path.hasPrefix("/System/Library/") || path.hasPrefix("/Library/Apple/")
    }
}

/// Apps a memory-release pass closed, and apps that were signaled but are still alive.
struct QuitRound: Sendable {
    var closed: [String]
    var stuck: [String]
    var stuckVolumes: [String]
}

struct QuitClassification: Sendable {
    var closedIDs: [String]
    var closedNames: [String]
    var stuckIDs: [String]
    var stuckNames: [String]
    var stuckVolumes: [String]
}

private enum AppMemorySnapshot {
    private struct ProcessInfo {
        var parent: Int32
        var path: String
        var name: String
        var group: Int32
        var bytes: UInt64
    }

    /// ego lite and Feishu keep helpers outside the `.app`, and on an external disk their path can be unreadable.
    private enum StubbornFamily: Hashable {
        case ego
        case feishu
    }

    static func apps(over threshold: UInt64) -> [HeavyApp] {
        let processes = listProcesses()
        guard !processes.isEmpty else { return [] }

        var grouped: [String: (bytes: UInt64, pids: [Int32])] = [:]
        for (pid, process) in processes {
            guard let bundlePath = owningApp(of: pid, processes: processes) else { continue }
            var group = grouped[bundlePath] ?? (0, [])
            group.bytes += process.bytes
            group.pids.append(pid)
            grouped[bundlePath] = group
        }

        return grouped.compactMap { path, group in
            guard group.bytes >= threshold else { return nil }
            return HeavyApp(
                bundlePath: path,
                bundleIdentifier: bundleIdentifier(for: path),
                name: displayName(for: path),
                bytes: group.bytes,
                pids: group.pids
            )
        }
        .sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Processes under these pids, grouped by the app that owns them. A process outside any `.app` is listed by itself,
    /// keyed by its pid so that quitting it can never match other copies of the same executable.
    static func apps(holding pids: Set<Int32>) -> [HeavyApp] {
        guard !pids.isEmpty else { return [] }
        let processes = listProcesses()
        var grouped: [String: (bytes: UInt64, pids: [Int32])] = [:]
        var loose: [HeavyApp] = []
        for pid in pids.sorted() {
            guard let process = processes[pid] else { continue }
            if let bundlePath = owningApp(of: pid, processes: processes) {
                var group = grouped[bundlePath] ?? (0, [])
                group.bytes += process.bytes
                group.pids.append(pid)
                grouped[bundlePath] = group
            } else {
                let name = process.name.isEmpty ? URL(fileURLWithPath: process.path).lastPathComponent : process.name
                loose.append(HeavyApp(bundlePath: loosePrefix + String(pid), bundleIdentifier: nil, name: name, bytes: process.bytes, pids: [pid]))
            }
        }
        let bundles = grouped.map { path, group in
            HeavyApp(
                bundlePath: path,
                bundleIdentifier: bundleIdentifier(for: path),
                name: displayName(for: path),
                bytes: group.bytes,
                pids: group.pids
            )
        }
        return (bundles + loose).sorted { $0.bytes > $1.bytes }
    }

    /// Sends each matching app a normal quit, so it can save its windows. Returns the apps that were asked.
    @MainActor
    static func askToQuit(_ app: HeavyApp) -> [NSRunningApplication] {
        let matches = runningApplications(matching: app)
        for application in matches {
            application.terminate()
        }
        return matches
    }

    /// Asks Launch Services to kill the app.
    @MainActor
    @discardableResult
    static func requestTermination(of app: HeavyApp) -> Bool {
        let matches = runningApplications(matching: app)
        for application in matches {
            application.forceTerminate()
        }
        return !matches.isEmpty
    }

    /// External disks skip the bundle read, so ego lite and Feishu are matched by their known identifiers and by both the symlink and the real path.
    @MainActor
    private static func runningApplications(matching app: HeavyApp) -> [NSRunningApplication] {
        guard !isLoose(app) else { return [] }
        let family = stubbornFamily(of: app.bundlePath)
        let identifier = app.bundleIdentifier ?? bundleIdentifier(for: app.bundlePath) ?? ""
        return NSWorkspace.shared.runningApplications.filter { application in
            guard application.processIdentifier != getpid() else { return false }
            let url = application.bundleURL?.path ?? ""
            let id = application.bundleIdentifier ?? ""
            let sameBundle = !url.isEmpty && aliases(of: app.bundlePath).contains { alias in
                url == alias || url.hasPrefix(alias.hasSuffix("/") ? alias : alias + "/")
            }
            let sameFamily: Bool = switch family {
            case .ego:
                id.hasPrefix("com.citrolabs.ego") || id == "com.citrolabs.EgoUpdater" || id == "com.citrolabs.Keystone"
            case .feishu:
                id.hasPrefix("com.electron.lark") || id.hasPrefix("com.aha.locked-use")
            case nil:
                !identifier.isEmpty && id == identifier
            }
            return sameBundle || sameFamily
        }
    }

    /// Loose processes from `apps(holding:)` have no bundle to match against.
    private static let loosePrefix = "pid:"

    static func isLoose(_ app: HeavyApp) -> Bool {
        app.bundlePath.hasPrefix(loosePrefix)
    }

    /// Kills every process inside these bundles. When asked, reads a file on the external volume first,
    /// so a process already stuck exiting can finish once the disk answers.
    /// ego lite and Feishu are killed again for a short while, because their helpers restart each other
    /// and their paths on an external disk are sometimes blank.
    /// With `sweepLeftovers`, their helpers are found and killed even when neither app was asked to quit.
    static func killAndClassify(_ apps: [HeavyApp], wakeExternalVolumes: Bool, sweepLeftovers: Bool) -> QuitClassification {
        var targets = apps.filter { !isLoose($0) }
        if wakeExternalVolumes {
            var woken: Set<String> = []
            for app in targets {
                guard let volume = externalVolume(forBundle: app.bundlePath), woken.insert(volume).inserted else { continue }
                wake(bundlePath: app.bundlePath)
            }
        }
        var processes = listProcesses()
        if sweepLeftovers {
            targets.append(contentsOf: uncoveredFamilies(in: processes, coveredBy: targets))
        }
        let families = Set(targets.compactMap { stubbornFamily(of: $0.bundlePath) })
        for _ in 0..<5 {
            var signaled = false
            for app in targets {
                let pids = pidsToQuit(app, in: processes)
                guard !pids.isEmpty else { continue }
                signaled = true
                signal(pids, in: processes)
            }
            for family in families {
                killLaunchJobs(for: family)
            }
            if !signaled { break }
            Thread.sleep(forTimeInterval: 0.25)
            processes = listProcesses()
            let stillThere = targets.contains { !pidsToQuit($0, in: processes).isEmpty }
            if !stillThere { break }
        }
        for family in families {
            bootoutLaunchJobs(for: family)
        }
        processes = listProcesses()
        var closedIDs: [String] = []
        var closedNames: [String] = []
        var stuckIDs: [String] = []
        var stuckNames: [String] = []
        var stuckVolumes: Set<String> = []
        for app in targets {
            let remaining = pidsToQuit(app, in: processes)
            if remaining.isEmpty {
                closedIDs.append(app.id)
                closedNames.append(app.name)
            } else {
                stuckIDs.append(app.id)
                stuckNames.append(app.name)
                if let volume = externalVolume(forBundle: app.bundlePath) {
                    stuckVolumes.insert(volume)
                }
                for pid in remaining {
                    if let path = processes[pid]?.path, let volume = externalVolume(of: path) {
                        stuckVolumes.insert(volume)
                    }
                }
            }
        }
        return QuitClassification(
            closedIDs: closedIDs,
            closedNames: closedNames,
            stuckIDs: stuckIDs,
            stuckNames: stuckNames,
            stuckVolumes: stuckVolumes.sorted()
        )
    }

    private static let pathQueue = DispatchQueue(label: "awakekeeper.process-paths", attributes: .concurrent)

    private static func listProcesses() -> [Int32: ProcessInfo] {
        let capacity = max(Int(proc_listallpids(nil, 0)), 0)
        guard capacity > 0 else { return [:] }
        var pidBuffer = [Int32](repeating: 0, count: capacity + 32)
        let listed = proc_listallpids(&pidBuffer, Int32(pidBuffer.count * MemoryLayout<Int32>.size))
        guard listed > 0 else { return [:] }
        var processes: [Int32: ProcessInfo] = [:]
        for pid in pidBuffer.prefix(Int(listed)) where pid > 1 {
            let facts = identity(of: pid)
            processes[pid] = ProcessInfo(
                parent: facts.parent,
                path: "",
                name: facts.name,
                group: facts.group,
                bytes: footprint(pid)
            )
        }
        fillPaths(&processes)
        return processes
    }

    /// `proc_pidpath` blocks when a process is stuck reading an external disk. Wait briefly, then keep going with the paths that arrived.
    private static func fillPaths(_ processes: inout [Int32: ProcessInfo]) {
        let pids = Array(processes.keys)
        let lock = NSLock()
        var paths: [Int32: String] = [:]
        let group = DispatchGroup()
        for pid in pids {
            group.enter()
            pathQueue.async {
                let path = executablePath(pid)
                lock.lock()
                paths[pid] = path
                lock.unlock()
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + .milliseconds(500))
        for (pid, path) in paths {
            processes[pid]?.path = path
        }
    }

    /// The app's own executable plus every helper whose path is inside the same `.app`.
    /// `/Applications/ego lite.app` and the external-disk path it points at count as the same bundle.
    private static func processIDs(in processes: [Int32: ProcessInfo], under bundlePath: String, extra: [Int32]) -> [Int32] {
        let roots = aliases(of: bundlePath)
        var ids = Set<Int32>()
        for (pid, process) in processes where !isProtected(pid, processes) {
            if roots.contains(where: { process.path == $0 || process.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) {
                ids.insert(pid)
            }
        }
        for pid in extra {
            guard let process = processes[pid], !isProtected(pid, processes) else { continue }
            if process.path.isEmpty || roots.contains(where: { process.path == $0 || process.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) {
                ids.insert(pid)
            }
        }
        grow(&ids, in: processes)
        return Array(ids)
    }

    private static func pidsToQuit(_ app: HeavyApp, in processes: [Int32: ProcessInfo]) -> Set<Int32> {
        var ids = Set(processIDs(in: processes, under: app.bundlePath, extra: app.pids))
        if let family = stubbornFamily(of: app.bundlePath) {
            ids.formUnion(stubbornPIDs(in: processes, family: family))
        }
        ids = ids.filter { !isProtected($0, processes) }
        return ids
    }

    /// Helpers still running after the main app is gone. They no longer have a bundle path, so the normal list misses them.
    private static func uncoveredFamilies(in processes: [Int32: ProcessInfo], coveredBy apps: [HeavyApp]) -> [HeavyApp] {
        let covered = Set(apps.compactMap { stubbornFamily(of: $0.bundlePath) })
        var extra: [HeavyApp] = []
        let families: [StubbornFamily] = [.ego, .feishu]
        for family in families where !covered.contains(family) {
            let pids = stubbornPIDs(in: processes, family: family)
            guard !pids.isEmpty else { continue }
            extra.append(HeavyApp(
                bundlePath: knownInstallPath(for: family),
                bundleIdentifier: nil,
                name: family == .ego ? "ego lite" : "飞书",
                bytes: 0,
                pids: Array(pids)
            ))
        }
        return extra
    }

    private static func stubbornFamily(of path: String) -> StubbornFamily? {
        if path.contains("ego lite.app") || path.contains("EgoUpdater.app") || path.contains("Citro Labs/EgoUpdater") {
            return .ego
        }
        if path.contains("/Lark.app") || path.contains("/Feishu.app") || path.contains("LarkShell") {
            return .feishu
        }
        return nil
    }

    private static func knownInstallPath(for family: StubbornFamily) -> String {
        switch family {
        case .ego:
            return "/Applications/ego lite.app"
        case .feishu:
            return "/Applications/Lark.app"
        }
    }

    /// ego lite's updater and Feishu's MCP, LarkShell, and 剪映 are not inside the `.app`.
    /// A `node` process is included only when its arguments name one of those, and not when Cursor started it.
    private static func stubbornPIDs(in processes: [Int32: ProcessInfo], family: StubbornFamily) -> Set<Int32> {
        var ids = Set<Int32>()
        for (pid, process) in processes where !isProtected(pid, processes) {
            if familyPath(process.path, family) || familyName(process.name, family) {
                ids.insert(pid)
            }
        }
        for (pid, process) in processes where !ids.contains(pid) && !isProtected(pid, processes) {
            guard process.name == "node" || process.name == "npx" || process.name.hasPrefix("node") else { continue }
            if argvMatches(arguments(of: pid), family: family) {
                ids.insert(pid)
            }
        }
        var grew = true
        while grew {
            grew = false
            for (pid, process) in processes where !ids.contains(pid) && !isProtected(pid, processes) {
                let responsible = responsibilityPID(for: pid)
                let belongs = ids.contains(process.parent)
                    || (responsible > 1 && responsible != pid && ids.contains(responsible))
                guard belongs else { continue }
                if process.name == "chrome_crashpad_handler" && !process.path.isEmpty && !familyPath(process.path, family) {
                    continue
                }
                ids.insert(pid)
                grew = true
            }
        }
        return ids
    }

    private static func familyPath(_ path: String, _ family: StubbornFamily) -> Bool {
        switch family {
        case .ego:
            return path.contains("/ego lite.app/")
                || path.hasSuffix("/ego lite.app")
                || path.contains("ego lite.app/")
                || path.contains("/EgoUpdater.app/")
                || path.contains("Citro Labs/EgoUpdater")
                || path.contains("Citro Labs/ego lite")
        case .feishu:
            return path.contains("/Lark.app/")
                || path.hasSuffix("/Lark.app")
                || path.contains("/Feishu.app/")
                || path.hasSuffix("/Feishu.app")
                || path.contains("LarkShell")
                || path.contains("/Lark/")
                || path.contains("jianying")
                || path.contains("Jianying")
                || path.contains("剪映")
        }
    }

    private static func familyName(_ name: String, _ family: StubbornFamily) -> Bool {
        switch family {
        case .ego:
            return name == "ego lite"
                || name.hasPrefix("ego Helper")
                || name == "EgoUpdater"
                || name == "EgoSoftwareUpdate"
        case .feishu:
            return name == "Feishu"
                || name.hasPrefix("Lark Helper")
                || name == "McpService"
                || name == "AgentInfraService"
                || name == "AhaLockedUseService"
                || name == "AhaLockedUseAuthorization"
        }
    }

    private static func argvMatches(_ arguments: [String], family: StubbornFamily) -> Bool {
        let blob = arguments.joined(separator: " ")
        switch family {
        case .ego:
            return blob.contains("ego lite.app") || blob.contains("EgoUpdater") || blob.contains("Citro Labs/ego")
        case .feishu:
            return blob.contains("jianying") || blob.contains("Jianying") || blob.contains("剪映")
                || blob.contains("LarkShell") || blob.contains("/Lark.app") || blob.contains("/Feishu.app")
                || blob.contains("com.electron.lark")
        }
    }

    /// Sends SIGKILL. Helpers go before the main executable so a still-living main process cannot start them again.
    /// A process group is signaled only when every member is one of these pids.
    private static func signal(_ pids: Set<Int32>, in processes: [Int32: ProcessInfo]) {
        let targets = Set(pids.filter { !isProtected($0, processes) })
        guard !targets.isEmpty else { return }
        let crashpads = Set(targets.filter { processes[$0]?.name == "chrome_crashpad_handler" })
        for pid in crashpads {
            _ = kill(pid, SIGKILL)
        }
        let remaining = targets.subtracting(crashpads)
        var members: [Int32: Set<Int32>] = [:]
        for (pid, process) in processes where process.group > 1 {
            members[process.group, default: []].insert(pid)
        }
        var signaledGroups: Set<Int32> = []
        for pid in remaining {
            let group = processes[pid]?.group ?? 0
            guard group > 1, let groupMembers = members[group], groupMembers.isSubset(of: remaining) else { continue }
            guard signaledGroups.insert(group).inserted else { continue }
            _ = kill(-group, SIGKILL)
        }
        let leaders: Set<String> = ["ego lite", "Feishu", "EgoUpdater"]
        let followers = Set(remaining.filter { !leaders.contains(processes[$0]?.name ?? "") })
        let mains = remaining.subtracting(followers)
        for pid in followers {
            _ = kill(pid, SIGKILL)
        }
        for pid in mains {
            _ = kill(pid, SIGKILL)
        }
    }

    private static func killLaunchJobs(for family: StubbornFamily) {
        let uid = getuid()
        for service in launchServices(for: family) {
            runLaunchctl(["kill", "SIGKILL", "gui/\(uid)/\(service)"], timeout: 1)
        }
    }

    /// Unloads the login job after the processes are dead, so a helper cannot start the app again.
    /// The Dock tile is a separate bookmark and is left alone. `bootout` can wait on a stuck read, so it is cut off.
    private static func bootoutLaunchJobs(for family: StubbornFamily) {
        let uid = getuid()
        for service in launchServices(for: family) {
            runLaunchctl(["bootout", "gui/\(uid)/\(service)"], timeout: 1)
        }
    }

    private static func launchServices(for family: StubbornFamily) -> [String] {
        let prefixes: [String]
        switch family {
        case .ego:
            prefixes = ["application.com.citrolabs.ego", "com.citrolabs.EgoUpdater", "com.citrolabs.keystone"]
        case .feishu:
            prefixes = ["application.com.electron.lark", "com.electron.lark", "application.com.aha.locked-use", "com.aha.locked-use"]
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["list"]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = Pipe()
        guard (try? task.run()) != nil else { return [] }
        task.waitUntilExit()
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        var services: [String] = []
        for line in text.split(separator: "\n") {
            guard let service = line.split(separator: "\t").last.map(String.init) else { continue }
            guard prefixes.contains(where: { service.contains($0) }) else { continue }
            services.append(service)
        }
        return services
    }

    private static func runLaunchctl(_ arguments: [String], timeout: TimeInterval) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        guard (try? task.run()) != nil else { return }
        let deadline = Date().addingTimeInterval(timeout)
        while task.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if task.isRunning {
            task.terminate()
        }
    }

    private static func isProtected(_ pid: Int32, _ processes: [Int32: ProcessInfo]) -> Bool {
        if pid <= 1 || pid == getpid() { return true }
        if let path = processes[pid]?.path, isKeptBundle(path) { return true }
        var current = processes[pid]?.parent ?? 0
        var seen: Set<Int32> = [pid]
        while current > 1, seen.insert(current).inserted {
            if let path = processes[current]?.path, isKeptBundle(path) { return true }
            current = processes[current]?.parent ?? 0
        }
        return false
    }

    private static func isKeptBundle(_ path: String) -> Bool {
        path.contains("/Cursor.app")
            || path.contains("/Grok Build.app")
            || path.contains("/Docker.app")
            || path.contains("/RustDesk.app")
            || path.contains("AwakeKeeper Lite.app")
            || path.hasPrefix("/System/Library/")
    }

    private static func grow(_ ids: inout Set<Int32>, in processes: [Int32: ProcessInfo]) {
        var grew = true
        while grew {
            grew = false
            for (pid, process) in processes where !ids.contains(pid) && !isProtected(pid, processes) && ids.contains(process.parent) {
                ids.insert(pid)
                grew = true
            }
        }
    }

    /// The path itself, where a symlink points, and `/Applications/Name.app` when that shortcut points here.
    private static func aliases(of bundlePath: String) -> [String] {
        var result: [String] = [bundlePath]
        if let target = symlinkTarget(bundlePath) {
            result.append(target)
        }
        let leaf = URL(fileURLWithPath: bundlePath).lastPathComponent
        let applications = "/Applications/\(leaf)"
        if applications != bundlePath, let target = symlinkTarget(applications) {
            let bundle = bundlePath.hasSuffix("/") ? String(bundlePath.dropLast()) : bundlePath
            if target == bundle || bundle.hasPrefix(target + "/") || target.hasPrefix(bundle) {
                result.append(applications)
            }
        }
        return Array(Set(result))
    }

    private static func symlinkTarget(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let count = readlink(path, &buffer, buffer.count - 1)
        guard count > 0 else { return nil }
        buffer[Int(count)] = 0
        let raw = String(cString: buffer)
        if raw.hasPrefix("/") { return raw }
        let base = (path as NSString).deletingLastPathComponent
        return (base as NSString).appendingPathComponent(raw)
    }

    private static func externalVolume(forBundle bundlePath: String) -> String? {
        for alias in aliases(of: bundlePath) {
            if let volume = externalVolume(of: alias) { return volume }
        }
        return nil
    }

    private static func arguments(of pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buffer.withUnsafeBytes { raw -> Int32 in
            guard raw.count >= 4 else { return 0 }
            return raw.load(as: Int32.self)
        }
        guard argc > 0, argc < 512 else { return [] }
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var args: [String] = []
        while args.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            if index > start, let text = String(bytes: buffer[start..<index], encoding: .utf8) {
                args.append(text)
            }
            index += 1
        }
        return args
    }

    private static func identity(of pid: Int32) -> (parent: Int32, name: String, group: Int32) {
        var info = proc_bsdinfo()
        let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        guard size > 0 else { return (0, "", 0) }
        let name = cString(info.pbi_name)
        let command = cString(info.pbi_comm)
        return (Int32(info.pbi_ppid), name.isEmpty ? command : name, Int32(info.pbi_pgid))
    }

    private static func cString<T>(_ value: T) -> String {
        var value = value
        return withUnsafePointer(to: &value) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { pointer in
                var bytes: [CChar] = []
                for index in 0..<MemoryLayout<T>.size {
                    let byte = pointer[index]
                    if byte == 0 { break }
                    bytes.append(byte)
                }
                bytes.append(0)
                return String(cString: bytes)
            }
        }
    }

    private static func externalVolume(of path: String) -> String? {
        let prefix = "/Volumes/"
        guard path.hasPrefix(prefix) else { return nil }
        let rest = path.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        return prefix + rest[..<slash]
    }

    /// Reads the bundle's property list, but gives up after two seconds if the disk does not answer.
    private static func wake(bundlePath: String) {
        let sample = (bundlePath as NSString).appendingPathComponent("Contents/Info.plist")
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            let fd = open(sample, O_RDONLY)
            if fd >= 0 {
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = buffer.withUnsafeMutableBytes { raw in
                    read(fd, raw.baseAddress, raw.count)
                }
                close(fd)
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + .seconds(2))
    }

    private static func footprint(_ pid: Int32) -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer -> Int32 in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }
        guard result == 0 else { return 0 }
        return info.ri_phys_footprint
    }

    private static func executablePath(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        return String(cString: buffer)
    }

    /// The .app that should display this process: its own bundle, the app responsible for it, or an ancestor.
    private static func owningApp(of pid: Int32, processes: [Int32: ProcessInfo]) -> String? {
        if let path = processes[pid]?.path, let app = outermostApp(in: path) {
            return canonicalBundle(app)
        }
        let responsible = responsibilityPID(for: pid)
        if responsible > 1, responsible != pid,
           let path = processes[responsible]?.path, let app = outermostApp(in: path) {
            return canonicalBundle(app)
        }
        var current = processes[pid]?.parent ?? 0
        var seen: Set<Int32> = [pid]
        while current > 1, seen.insert(current).inserted {
            if let path = processes[current]?.path, let app = outermostApp(in: path) {
                return canonicalBundle(app)
            }
            current = processes[current]?.parent ?? 0
        }
        return nil
    }

    /// Prefer the external-disk path when `/Applications/Name.app` is only a shortcut to it.
    private static func canonicalBundle(_ path: String) -> String {
        aliases(of: path).first { $0.hasPrefix("/Volumes/") } ?? path
    }

    /// `/Applications/Docker.app/.../Docker Desktop.app/...` belongs to Docker.app.
    /// `.apple` is not a bundle; only a real `.app` path component counts.
    private static func outermostApp(in path: String) -> String? {
        if let range = path.range(of: ".app/") {
            return String(path[..<range.upperBound].dropLast())
        }
        if path.hasSuffix(".app") {
            return path
        }
        return nil
    }

    private static func displayName(for bundlePath: String) -> String {
        bundleFactCache.facts(for: bundlePath).name
    }

    private static func bundleIdentifier(for bundlePath: String) -> String? {
        bundleFactCache.facts(for: bundlePath).identifier
    }
}

/// Name and identifier for one app bundle. Reading these opens files inside the bundle, so a path is read once.
private struct BundleFacts: Sendable {
    var identifier: String?
    var name: String
}

private final class BundleFactCache: @unchecked Sendable {
    private let lock = NSLock()
    private var facts: [String: BundleFacts] = [:]

    func facts(for bundlePath: String) -> BundleFacts {
        lock.lock()
        if let cached = facts[bundlePath] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let loaded = Self.load(bundlePath)
        lock.lock()
        if facts.count > 256 {
            facts.removeAll()
        }
        facts[bundlePath] = loaded
        lock.unlock()
        return loaded
    }

    private static func load(_ bundlePath: String) -> BundleFacts {
        let url = URL(fileURLWithPath: bundlePath)
        var name = url.deletingPathExtension().lastPathComponent
        var identifier: String?
        // Opening a bundle on a stuck external disk blocks the whole quit, so the name is the folder.
        if bundlePath.hasPrefix("/Volumes/") {
            return BundleFacts(identifier: nil, name: name)
        }
        if let bundle = Bundle(url: url) {
            identifier = bundle.bundleIdentifier
            let display = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String
            let bundleName = bundle.localizedInfoDictionary?["CFBundleName"] as? String
            if let display, !display.isEmpty {
                name = display
            } else if let bundleName, !bundleName.isEmpty {
                name = bundleName
            }
        }
        return BundleFacts(identifier: identifier, name: name)
    }
}

private let bundleFactCache = BundleFactCache()

enum MemoryByteFormat {
    static func string(from bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = bytes >= 1000 * 1000 * 1000 ? [.useGB] : [.useMB]
        formatter.includesUnit = true
        return formatter.string(fromByteCount: Int64(bytes))
    }
}
