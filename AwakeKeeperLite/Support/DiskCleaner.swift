import Darwin
import Foundation
import Observation

/// Finds caches, logs, iPhone debug symbols, unused Docker images, and Docker build cache.
/// Nothing is deleted until the user checks the items and taps Clean.
/// A folder a running app has open is skipped: deleting it frees nothing until the app quits, and can break the app.
@MainActor
@Observable
final class DiskCleaner {
    static let shared = DiskCleaner()

    private static let selectionKey = "diskCleanerSelection"

    enum Phase: Equatable {
        case idle
        case analyzing
        case choosing
        case cleaning
    }

    /// One row in the checklist. The bytes were measured before the row appeared.
    struct Choice: Identifiable, Equatable {
        let id: String
        let title: String
        let detail: String
        let bytes: Int64
    }

    private(set) var isRunning = false
    private(set) var phase: Phase = .idle
    private(set) var estimatedBytes: Int64 = 0
    private(set) var processedBytes: Int64 = 0
    private(set) var choices: [Choice] = []
    private(set) var selectedIDs: Set<String> = []
    private(set) var statusMessage: String?
    private(set) var didFreeSpace = false
    /// Explains which folders were left out because apps are using them. Shown under the checklist.
    private(set) var skippedNote: String?

    private var plans: [String: FoundGroup] = [:]
    private var activity: DiskCleanActivity?
    private var generation = 0

    private init() {}

    var fractionComplete: Double {
        guard estimatedBytes > 0 else { return 0 }
        return min(1, max(0, Double(processedBytes) / Double(estimatedBytes)))
    }

    var selectedBytes: Int64 {
        choices.reduce(Int64(0)) { partial, choice in
            selectedIDs.contains(choice.id) ? partial + choice.bytes : partial
        }
    }

    func isSelected(_ id: String) -> Bool {
        selectedIDs.contains(id)
    }

    var buttonSubtitle: String {
        switch phase {
        case .analyzing:
            guard estimatedBytes >= 1_000_000 else {
                return String(localized: "Analyzing disk…")
            }
            let amount = DiskByteFormat.string(from: estimatedBytes)
            return String(localized: "Analyzing… \(amount) found")
        case .choosing:
            return String(localized: "Select what to remove")
        case .cleaning:
            return String(localized: "Cleaning the selected items…")
        case .idle:
            return String(localized: "Analyze the disk, then choose what to remove")
        }
    }

    var cleanButtonTitle: String {
        guard selectedBytes > 0 else { return String(localized: "Clean Selected") }
        let amount = DiskByteFormat.string(from: selectedBytes)
        return String(localized: "Clean \(amount)")
    }

    var progressAmounts: String? {
        guard phase == .cleaning, estimatedBytes > 0, processedBytes > 0 else { return nil }
        let done = DiskByteFormat.string(from: min(max(processedBytes, 0), estimatedBytes))
        let total = DiskByteFormat.string(from: estimatedBytes)
        return String(localized: "Cleaned \(done) of \(total)")
    }

    var activityText: String? {
        switch activity {
        case .group(let kind):
            return String(localized: "Cleaning \(kind.title)")
        case nil:
            return nil
        }
    }

    func analyze() {
        guard phase == .idle || phase == .choosing else { return }
        isRunning = true
        phase = .analyzing
        estimatedBytes = 0
        processedBytes = 0
        activity = nil
        statusMessage = nil
        didFreeSpace = false
        skippedNote = nil
        choices = []
        generation += 1
        let generation = generation
        let kept = selectedIDs

        let relay = ProgressRelay { event in
            Task { @MainActor in
                DiskCleaner.shared.apply(event, generation: generation)
            }
        }

        diskCleanerQueue.async {
            let analysis = analyzeDisk(relay: relay)
            Task { @MainActor in
                DiskCleaner.shared.show(analysis, kept: kept, generation: generation)
            }
        }
    }

    func toggle(_ id: String) {
        guard phase == .choosing else { return }
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    func cleanSelected() {
        guard phase == .choosing else { return }
        let chosen = selectedIDs.compactMap { plans[$0] }
        let total = chosen.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > 0 else { return }
        UserDefaults.standard.set(Array(selectedIDs).sorted(), forKey: Self.selectionKey)

        isRunning = true
        phase = .cleaning
        estimatedBytes = total
        processedBytes = 0
        activity = nil
        statusMessage = nil
        didFreeSpace = false
        skippedNote = nil
        generation += 1
        let generation = generation

        let relay = ProgressRelay { event in
            Task { @MainActor in
                DiskCleaner.shared.apply(event, generation: generation)
            }
        }

        diskCleanerQueue.async {
            let freed = cleanGroups(chosen, relay: relay)
            Task { @MainActor in
                DiskCleaner.shared.finish(freed: freed, selected: total, generation: generation)
            }
        }
    }

    private func apply(_ event: DiskCleanEvent, generation: Int) {
        guard generation == self.generation, isRunning else { return }
        switch event {
        case .estimate(let found):
            guard phase == .analyzing else { return }
            estimatedBytes = max(estimatedBytes, found)
        case .cleaning(let processed, let total, let activity):
            phase = .cleaning
            estimatedBytes = total
            let shown = min(max(processed, 0), total)
            processedBytes = max(processedBytes, shown)
            self.activity = activity
        }
    }

    private func show(_ analysis: DiskAnalysis, kept: Set<String>, generation: Int) {
        guard generation == self.generation, phase == .analyzing else { return }
        let groups = analysis.groups
        plans = Dictionary(uniqueKeysWithValues: groups.map { ($0.kind.rawValue, $0) })
        choices = groups.map { group in
            Choice(id: group.kind.rawValue, title: group.kind.title, detail: group.kind.detail, bytes: group.bytes)
        }
        let remembered = Set(UserDefaults.standard.stringArray(forKey: Self.selectionKey) ?? [])
        selectedIDs = Set(choices.map(\.id)).intersection(kept.union(remembered))
        estimatedBytes = groups.reduce(Int64(0)) { $0 + $1.bytes }
        processedBytes = 0
        activity = nil
        isRunning = false
        skippedNote = Self.skippedNote(analysis.skipped)
        if choices.isEmpty {
            phase = .idle
            statusMessage = String(localized: "Nothing to remove")
            didFreeSpace = false
        } else {
            phase = .choosing
            statusMessage = nil
        }
    }

    private func finish(freed: Int64, selected: Int64, generation: Int) {
        guard generation == self.generation else { return }
        DiskSpaceMonitor.shared.refresh()
        let amount = DiskByteFormat.string(from: max(freed, 0))
        if freed <= 0 {
            statusMessage = String(localized: "Nothing could be removed. The selected items are protected or in use")
        } else if Double(freed) < Double(selected) * 0.9 {
            let chosen = DiskByteFormat.string(from: selected)
            statusMessage = String(localized: "Freed \(amount) of the \(chosen) selected. The rest is protected or in use")
        } else {
            statusMessage = String(localized: "Freed \(amount)")
        }
        didFreeSpace = freed > 0
        choices = []
        selectedIDs = []
        plans = [:]
        phase = .idle
        activity = nil
        isRunning = false
    }

    private static func skippedNote(_ skipped: SkippedFolders) -> String? {
        guard skipped.bytes > 0 else { return nil }
        let amount = DiskByteFormat.string(from: skipped.bytes)
        var names = skipped.apps
        if skipped.byMacOS {
            names.append(String(localized: "macOS services"))
        }
        guard !names.isEmpty else {
            return String(localized: "Skipped \(amount) that open apps are using")
        }
        let shown = names.count > 3
            ? String(localized: "\(names.prefix(3).formatted(.list(type: .and))) and others")
            : names.formatted(.list(type: .and))
        return String(localized: "Skipped \(amount) in use by \(shown). Quit the app, then clean again to remove it")
    }
}

// MARK: - Cleanup

private let diskCleanerQueue = DispatchQueue(label: "com.xuandou.AwakeKeeperLite.DiskCleaner", qos: .utility)

private enum CleanKind: String, Sendable, Equatable {
    case caches
    case logs
    case deviceSupport
    case dockerImages
    case dockerBuildCache

    var title: String {
        switch self {
        case .caches: String(localized: "User caches")
        case .logs: String(localized: "User logs")
        case .deviceSupport: String(localized: "iPhone debug symbols")
        case .dockerImages: String(localized: "Unused Docker images")
        case .dockerBuildCache: String(localized: "Docker build cache")
        }
    }

    var detail: String {
        switch self {
        case .caches: String(localized: "Rebuilt the next time an app needs them")
        case .logs: String(localized: "Log files")
        case .deviceSupport: String(localized: "Downloaded again the next time that iPhone is connected")
        case .dockerImages: String(localized: "Images no container is using")
        case .dockerBuildCache: String(localized: "The next build will be slower")
        }
    }
}

private enum DiskCleanActivity: Sendable, Equatable {
    case group(CleanKind)
}

private enum DiskCleanEvent: Sendable {
    case estimate(found: Int64)
    case cleaning(processed: Int64, total: Int64, activity: DiskCleanActivity)
}

private struct MeasuredItem: Sendable {
    var url: URL
    var name: String
    var bytes: Int64
    /// Matches `OpenFiles.openChildren(of:)`, so the item can be checked again right before it is deleted.
    var key: String
}

private struct FoundGroup: Sendable {
    var kind: CleanKind
    var bytes: Int64
    var items: [MeasuredItem]
}

/// A top-level folder or file a running process holds open.
private struct BusyItem: Sendable {
    var bytes: Int64
    var pids: Set<Int32>
}

private struct MeasuredRoot: Sendable {
    var items: [MeasuredItem]
    var busy: [BusyItem]
}

/// What the checklist left out because apps are using it.
private struct SkippedFolders: Sendable {
    var bytes: Int64
    var apps: [String]
    var byMacOS: Bool
}

private struct DiskAnalysis: Sendable {
    var groups: [FoundGroup]
    var skipped: SkippedFolders
}

private struct DockerSizes: Sendable {
    var images: Int64
    var buildCache: Int64
}

private let minimumCleanBytes = Int64(1_000_000)

/// Homebrew and pnpm keep their downloads in Caches. Clearing them means downloading every package again, so they stay.
private let keptCacheNames: Set<String> = ["Homebrew", "pnpm"]

/// The folders the checklist measures.
private func cleanupRoots() -> [(CleanKind, URL)] {
    var home = FileManager.default.homeDirectoryForCurrentUser
    #if DEBUG
    if let scratch = ProcessInfo.processInfo.environment["AWAKEKEEPER_CLEAN_HOME"] {
        home = URL(fileURLWithPath: scratch, isDirectory: true)
    }
    #endif
    return [
        (.caches, home.appendingPathComponent("Library/Caches", isDirectory: true)),
        (.logs, home.appendingPathComponent("Library/Logs", isDirectory: true)),
        (.deviceSupport, home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport", isDirectory: true)),
    ]
}

private func analyzeDisk(relay: ProgressRelay) -> DiskAnalysis {
    let roots = cleanupRoots()
    let inUse = OpenFiles.openChildren(of: roots.map(\.1))

    let totals = ByteCounter()
    let grouped = GroupedItems()
    let dockerBox = DockerBox()
    let group = DispatchGroup()

    for (kind, url) in roots {
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let kept = kind == .caches ? keptCacheNames : []
            grouped.set(kind, measureRoot(url, kept: kept, inUse: inUse, totals: totals, relay: relay))
            group.leave()
        }
    }
    group.enter()
    DispatchQueue.global(qos: .utility).async {
        #if DEBUG
        let sizes = ProcessInfo.processInfo.environment["AWAKEKEEPER_CLEAN_HOME"] == nil
            ? dockerReclaimableSizes()
            : DockerSizes(images: 0, buildCache: 0)
        #else
        let sizes = dockerReclaimableSizes()
        #endif
        dockerBox.set(sizes)
        let extra = sizes.images + sizes.buildCache
        if extra > 0 {
            relay.send(.estimate(found: totals.add(extra)))
        }
        group.leave()
    }
    group.wait()

    var found: [FoundGroup] = []
    var busy: [BusyItem] = []
    for (kind, _) in roots {
        let measured = grouped.root(kind)
        busy.append(contentsOf: measured.busy.filter { $0.bytes >= minimumCleanBytes })
        let bytes = measured.items.reduce(Int64(0)) { $0 + $1.bytes }
        guard bytes >= minimumCleanBytes else { continue }
        found.append(FoundGroup(kind: kind, bytes: bytes, items: measured.items))
    }
    let docker = dockerBox.value()
    if docker.images >= minimumCleanBytes {
        found.append(FoundGroup(kind: .dockerImages, bytes: docker.images, items: []))
    }
    if docker.buildCache >= minimumCleanBytes {
        found.append(FoundGroup(kind: .dockerBuildCache, bytes: docker.buildCache, items: []))
    }
    return DiskAnalysis(groups: found.sorted { $0.bytes > $1.bytes }, skipped: describe(busy))
}

/// Names the apps behind the skipped folders. Daemons and the apps inside /System are reported together as macOS.
private func describe(_ busy: [BusyItem]) -> SkippedFolders {
    let bytes = busy.reduce(Int64(0)) { $0 + $1.bytes }
    guard bytes > 0 else { return SkippedFolders(bytes: 0, apps: [], byMacOS: false) }
    let pids = busy.reduce(into: Set<Int32>()) { $0.formUnion($1.pids) }
    var apps: [String] = []
    var byMacOS = false
    for owner in HeavyAppList.owners(of: pids) {
        if HeavyAppList.isLooseProcess(owner) || owner.bundlePath.hasPrefix("/System/") {
            byMacOS = true
        } else if !apps.contains(owner.name) {
            apps.append(owner.name)
        }
    }
    return SkippedFolders(bytes: bytes, apps: apps, byMacOS: byMacOS)
}

private func cleanGroups(_ groups: [FoundGroup], relay: ProgressRelay) -> Int64 {
    let total = groups.reduce(Int64(0)) { $0 + $1.bytes }
    guard total > 0 else { return 0 }

    // Minutes can pass between analysis and Clean; an app opened since then keeps its folder.
    let inUse = OpenFiles.openChildren(of: cleanupRoots().map(\.1))
    var freed = Int64(0)
    var processed = Int64(0)
    for group in groups.sorted(by: { $0.bytes > $1.bytes }) {
        switch group.kind {
        case .caches, .logs, .deviceSupport:
            for item in group.items.sorted(by: { $0.bytes > $1.bytes }) {
                defer { processed += item.bytes }
                guard inUse[item.key] == nil else { continue }
                relay.commit(.cleaning(processed: processed, total: total, activity: .group(group.kind)))
                let base = processed
                freed += remove(item) { partial in
                    relay.send(.cleaning(processed: base + partial, total: total, activity: .group(group.kind)))
                }
            }
        case .dockerImages:
            relay.commit(.cleaning(processed: processed, total: total, activity: .group(.dockerImages)))
            freed += pruneDocker(
                arguments: ["image", "prune", "-a", "-f"],
                processed: processed,
                slice: group.bytes,
                total: total,
                kind: .dockerImages,
                relay: relay
            )
            processed += group.bytes
        case .dockerBuildCache:
            relay.commit(.cleaning(processed: processed, total: total, activity: .group(.dockerBuildCache)))
            freed += pruneDocker(
                arguments: ["builder", "prune", "-a", "-f"],
                processed: processed,
                slice: group.bytes,
                total: total,
                kind: .dockerBuildCache,
                relay: relay
            )
            processed += group.bytes
        }
    }
    return freed
}

/// Sizes one cleanup root. A single slow directory cannot hold the others: `du` is cut off, then only the unfinished children are measured on their own.
/// Children a process holds open are measured too, but come back as `busy` and never reach the checklist.
private func measureRoot(
    _ root: URL,
    kept: Set<String>,
    inUse: [String: Set<Int32>],
    totals: ByteCounter,
    relay: ProgressRelay
) -> MeasuredRoot {
    let empty = MeasuredRoot(items: [], busy: [])
    let manager = FileManager.default
    var isDirectory = ObjCBool(false)
    guard manager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { return empty }

    let rootVolume = try? root.resourceValues(forKeys: [.volumeURLKey]).volume?.standardizedFileURL
    guard let children = try? manager.contentsOfDirectory(
        at: root,
        includingPropertiesForKeys: [.volumeURLKey],
        options: []
    ) else { return empty }

    let candidates = children.filter { child in
        !kept.contains(child.lastPathComponent) && isDeletableChild(child, rootVolume: rootVolume)
    }
    guard !candidates.isEmpty else { return empty }
    let holders = Dictionary(uniqueKeysWithValues: candidates.compactMap { url -> (String, Set<Int32>)? in
        let name = url.lastPathComponent
        return inUse[OpenFiles.childKey(root: root, name: name)].map { (name, $0) }
    })
    let deletable = candidates.filter { holders[$0.lastPathComponent] == nil }
    let byName = Set(candidates.map(\.lastPathComponent))
    let sizes = SizeTable()
    let splitter = LineSplitter { line in
        guard let parsed = parseDuLine(line) else { return }
        let name = URL(fileURLWithPath: parsed.path).lastPathComponent
        guard byName.contains(name) else { return }
        let bytes = parsed.kb * 1024
        guard sizes.insert(name, bytes: bytes), holders[name] == nil else { return }
        relay.send(.estimate(found: totals.add(bytes)))
    }

    let result = runCommand(
        "/usr/bin/du",
        arguments: ["-Pkx", "-d", "1", root.path],
        timeout: 120,
        stallTimeout: 90,
        onStdout: { splitter.append($0) }
    )
    if result.timedOut {
        let known = sizes.snapshot()
        let missing = deletable.filter { known[$0.lastPathComponent] == nil }
        measureMissing(missing, sizes: sizes, totals: totals, relay: relay)
    }

    let known = sizes.snapshot()
    let items = deletable.compactMap { url -> MeasuredItem? in
        let name = url.lastPathComponent
        let key = OpenFiles.childKey(root: root, name: name)
        if let bytes = known[name] {
            return MeasuredItem(url: url, name: name, bytes: bytes, key: key)
        }
        // A finished scan skips protected directories. Symlinks and loose files are still removed.
        guard !result.timedOut, let bytes = looseItemBytes(url) else { return nil }
        relay.send(.estimate(found: totals.add(bytes)))
        return MeasuredItem(url: url, name: name, bytes: bytes, key: key)
    }
    let busy = holders.map { name, pids in
        BusyItem(bytes: known[name] ?? 0, pids: pids)
    }
    return MeasuredRoot(items: items, busy: busy)
}

/// Size of a symlink or file `du` did not report. `lstat` does not follow the link, so a link onto a stuck volume cannot hang the estimate. Directories `du` skipped are protected and left untouched.
private func looseItemBytes(_ url: URL) -> Int64? {
    var info = Darwin.stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    let kind = info.st_mode & S_IFMT
    guard kind == S_IFLNK || kind != S_IFDIR else { return nil }
    return Int64(info.st_blocks) * 512
}

private func measureMissing(_ urls: [URL], sizes: SizeTable, totals: ByteCounter, relay: ProgressRelay) {
    guard !urls.isEmpty else { return }
    let group = DispatchGroup()
    let limit = DispatchSemaphore(value: 4)
    for url in urls {
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            limit.wait()
            defer {
                limit.signal()
                group.leave()
            }
            guard let bytes = directorySize(url) else { return }
            guard sizes.insert(url.lastPathComponent, bytes: bytes) else { return }
            relay.send(.estimate(found: totals.add(bytes)))
        }
    }
    group.wait()
}

private func directorySize(_ url: URL) -> Int64? {
    let result = runCommand(
        "/usr/bin/du",
        arguments: ["-skxP", url.path],
        timeout: 40,
        stallTimeout: 40
    )
    guard !result.timedOut, let text = String(data: result.stdout, encoding: .utf8) else { return nil }
    guard let line = text.split(separator: "\n").first, let parsed = parseDuLine(String(line)) else { return nil }
    return parsed.kb * 1024
}

/// A child on another volume, or a mount point, is left alone so cleanup cannot walk off the startup disk.
private func isDeletableChild(_ url: URL, rootVolume: URL?) -> Bool {
    guard let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume?.standardizedFileURL else {
        return true
    }
    if volume.path == url.standardizedFileURL.path { return false }
    if let rootVolume, volume.path != rootVolume.path { return false }
    return true
}

/// Deletes everything it can and returns the bytes that are really gone.
/// `FileManager.removeItem` gives up on the whole folder when one file inside is protected; `rm` removes the rest.
/// A delete stuck on a wedged file is cut off so it cannot hold the rest of the cleanup.
private func remove(_ item: MeasuredItem, onAdvance: @escaping @Sendable (Int64) -> Void) -> Int64 {
    let bytes = item.bytes
    let result = runCommand(
        "/bin/rm",
        arguments: ["-rfx", "--", item.url.path],
        timeout: 180,
        onTick: { elapsed in
            let fraction = min(0.9, elapsed / 12)
            onAdvance(Int64((fraction * Double(bytes)).rounded()))
        }
    )
    onAdvance(bytes)
    if !result.timedOut, result.status == 0 {
        return bytes
    }
    guard let left = remainingBytes(item.url) else { return 0 }
    return max(0, bytes - left)
}

/// What is still on disk after a partial delete. Nil when it cannot be measured in time.
private func remainingBytes(_ url: URL) -> Int64? {
    var info = Darwin.stat()
    guard lstat(url.path, &info) == 0 else { return errno == ENOENT ? 0 : nil }
    guard info.st_mode & S_IFMT == S_IFDIR else { return Int64(info.st_blocks) * 512 }
    return directorySize(url)
}

/// `docker system df` is the estimate. If the daemon does not answer, Docker rows are left out of the checklist.
private func dockerReclaimableSizes() -> DockerSizes {
    let docker = dockerExecutable()
    guard FileManager.default.isExecutableFile(atPath: docker) else {
        return DockerSizes(images: 0, buildCache: 0)
    }

    let formatted = runCommand(
        docker,
        arguments: ["system", "df", "--format", "{{.Type}}\t{{.Reclaimable}}"],
        timeout: 20
    )
    if formatted.timedOut {
        return DockerSizes(images: 0, buildCache: 0)
    }
    if formatted.status == 0, let text = String(data: formatted.stdout, encoding: .utf8), text.localizedCaseInsensitiveContains("images") {
        return DockerSizes(
            images: reclaimableAmount(in: text, prefix: "images"),
            buildCache: reclaimableAmount(in: text, prefix: "build")
        )
    }

    let table = runCommand(docker, arguments: ["system", "df"], timeout: 20)
    if table.timedOut || table.status != 0 {
        return DockerSizes(images: 0, buildCache: 0)
    }
    let text = String(data: table.stdout, encoding: .utf8) ?? ""
    return DockerSizes(
        images: reclaimableAmount(in: text, prefix: "images"),
        buildCache: reclaimableAmount(in: text, prefix: "build")
    )
}

private func pruneDocker(
    arguments: [String],
    processed: Int64,
    slice: Int64,
    total: Int64,
    kind: CleanKind,
    relay: ProgressRelay
) -> Int64 {
    let docker = dockerExecutable()
    guard FileManager.default.isExecutableFile(atPath: docker) else { return 0 }

    let result = runCommand(
        docker,
        arguments: arguments,
        timeout: 240,
        stallTimeout: 120,
        onTick: { elapsed in
            let fraction = min(0.92, elapsed / 40)
            let shown = processed + Int64((fraction * Double(slice)).rounded())
            relay.send(.cleaning(processed: shown, total: total, activity: .group(kind)))
        }
    )
    guard !result.timedOut, result.status == 0 else { return 0 }
    return reclaimedBytes(in: String(data: result.stdout, encoding: .utf8) ?? "")
}

private func dockerExecutable() -> String {
    let candidates = [
        "/usr/local/bin/docker",
        "/opt/homebrew/bin/docker",
        "/Applications/Docker.app/Contents/Resources/bin/docker",
    ]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/local/bin/docker"
}

private func reclaimableAmount(in text: String, prefix: String) -> Int64 {
    for raw in text.split(separator: "\n") {
        let line = String(raw).trimmingCharacters(in: .whitespaces)
        guard line.lowercased().hasPrefix(prefix) else { continue }
        return lastByteCount(in: line) ?? 0
    }
    return 0
}

/// Reads "Total reclaimed space: 176.5MB" from `docker image prune`.
private func reclaimedBytes(in text: String) -> Int64 {
    guard let line = text.split(separator: "\n").last(where: { $0.localizedCaseInsensitiveContains("reclaimed space") }) else {
        return 0
    }
    return lastByteCount(in: String(line)) ?? 0
}

private func lastByteCount(in line: String) -> Int64? {
    var latest: Int64?
    let characters = Array(line)
    var index = 0
    while index < characters.count {
        guard characters[index].isNumber else {
            index += 1
            continue
        }
        var end = index
        var number = ""
        var seenDot = false
        while end < characters.count {
            let character = characters[end]
            if character.isNumber {
                number.append(character)
                end += 1
            } else if character == ".", !seenDot {
                seenDot = true
                number.append(character)
                end += 1
            } else {
                break
            }
        }
        while end < characters.count, characters[end] == " " { end += 1 }
        var unit = ""
        while end < characters.count, characters[end].isLetter {
            unit.append(characters[end])
            end += 1
        }
        if let value = Double(number), let multiplier = byteMultiplier(unit) {
            latest = Int64((value * multiplier).rounded())
        }
        index = max(end, index + 1)
    }
    return latest
}

private func byteMultiplier(_ unit: String) -> Double? {
    switch unit.uppercased() {
    case "B": return 1
    case "KB": return 1_000
    case "KIB": return 1_024
    case "MB": return 1_000_000
    case "MIB": return 1_024 * 1_024
    case "GB": return 1_000_000_000
    case "GIB": return 1_024 * 1_024 * 1_024
    case "TB": return 1_000_000_000_000
    case "TIB": return 1_024 * 1_024 * 1_024 * 1_024
    default: return nil
    }
}

private func parseDuLine(_ line: String) -> (kb: Int64, path: String)? {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let tab = trimmed.firstIndex(of: "\t") else { return nil }
    let kbText = trimmed[..<tab].trimmingCharacters(in: .whitespaces)
    let path = trimmed[trimmed.index(after: tab)...].trimmingCharacters(in: .whitespaces)
    guard let kb = Int64(kbText), !path.isEmpty else { return nil }
    return (kb, path)
}

// MARK: - Shared state

private final class ProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: DiskCleanEvent?
    private var armed = false
    private let handler: @Sendable (DiskCleanEvent) -> Void

    init(handler: @escaping @Sendable (DiskCleanEvent) -> Void) {
        self.handler = handler
    }

    func send(_ event: DiskCleanEvent) {
        lock.lock()
        pending = event
        let shouldArm = !armed
        if shouldArm { armed = true }
        lock.unlock()
        guard shouldArm else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.flush()
        }
    }

    func commit(_ event: DiskCleanEvent) {
        lock.lock()
        pending = nil
        armed = false
        lock.unlock()
        DispatchQueue.main.async { [handler] in
            handler(event)
        }
    }

    private func flush() {
        lock.lock()
        let event = pending
        pending = nil
        armed = false
        lock.unlock()
        guard let event else { return }
        handler(event)
    }
}

private final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Int64(0)

    func add(_ delta: Int64) -> Int64 {
        lock.lock()
        value += delta
        let current = value
        lock.unlock()
        return current
    }
}

private final class DockerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = DockerSizes(images: 0, buildCache: 0)

    func set(_ sizes: DockerSizes) {
        lock.lock()
        stored = sizes
        lock.unlock()
    }

    func value() -> DockerSizes {
        lock.lock()
        let stored = stored
        lock.unlock()
        return stored
    }
}

private final class GroupedItems: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CleanKind: MeasuredRoot] = [:]

    func set(_ kind: CleanKind, _ root: MeasuredRoot) {
        lock.lock()
        stored[kind] = root
        lock.unlock()
    }

    func root(_ kind: CleanKind) -> MeasuredRoot {
        lock.lock()
        let root = stored[kind] ?? MeasuredRoot(items: [], busy: [])
        lock.unlock()
        return root
    }
}

private final class SizeTable: @unchecked Sendable {
    private let lock = NSLock()
    private var sizes: [String: Int64] = [:]

    func insert(_ name: String, bytes: Int64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard sizes[name] == nil else { return false }
        sizes[name] = bytes
        return true
    }

    func snapshot() -> [String: Int64] {
        lock.lock()
        let sizes = sizes
        lock.unlock()
        return sizes
    }
}

private final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let onLine: @Sendable (String) -> Void

    init(onLine: @escaping @Sendable (String) -> Void) {
        self.onLine = onLine
    }

    func append(_ data: Data) {
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 10) {
            let lineData = buffer.subdata(in: 0..<newline)
            buffer.removeSubrange(0...newline)
            if let text = String(data: lineData, encoding: .utf8) {
                lines.append(text)
            }
        }
        for line in lines {
            onLine(line)
        }
    }
}
