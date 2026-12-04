import Darwin
import Foundation
import Observation

/// Finds caches, logs, iPhone debug symbols, unused Docker images, and Docker build cache.
/// Nothing is deleted until the user checks the items and taps Clean.
@MainActor
@Observable
final class DiskCleaner {
    static let shared = DiskCleaner()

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
            let amount = MemoryByteFormat.string(from: UInt64(estimatedBytes))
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
        let amount = MemoryByteFormat.string(from: UInt64(selectedBytes))
        return String(localized: "Clean \(amount)")
    }

    var progressAmounts: String? {
        guard phase == .cleaning, estimatedBytes > 0, processedBytes > 0 else { return nil }
        let done = MemoryByteFormat.string(from: UInt64(min(max(processedBytes, 0), estimatedBytes)))
        let total = MemoryByteFormat.string(from: UInt64(estimatedBytes))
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
            let groups = analyzeDisk(relay: relay)
            Task { @MainActor in
                DiskCleaner.shared.show(groups, kept: kept, generation: generation)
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

        isRunning = true
        phase = .cleaning
        estimatedBytes = total
        processedBytes = 0
        activity = nil
        statusMessage = nil
        didFreeSpace = false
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
                DiskCleaner.shared.finish(freed: freed, generation: generation)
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

    private func show(_ groups: [FoundGroup], kept: Set<String>, generation: Int) {
        guard generation == self.generation, phase == .analyzing else { return }
        plans = Dictionary(uniqueKeysWithValues: groups.map { ($0.kind.rawValue, $0) })
        choices = groups.map { group in
            Choice(id: group.kind.rawValue, title: group.kind.title, detail: group.kind.detail, bytes: group.bytes)
        }
        selectedIDs = Set(choices.map(\.id)).intersection(kept)
        estimatedBytes = groups.reduce(Int64(0)) { $0 + $1.bytes }
        processedBytes = 0
        activity = nil
        isRunning = false
        if choices.isEmpty {
            phase = .idle
            statusMessage = String(localized: "Nothing to remove")
            didFreeSpace = false
        } else {
            phase = .choosing
            statusMessage = nil
        }
    }

    private func finish(freed: Int64, generation: Int) {
        guard generation == self.generation else { return }
        DiskSpaceMonitor.shared.refresh()
        let amount = MemoryByteFormat.string(from: UInt64(max(freed, 0)))
        statusMessage = freed > 0
            ? String(localized: "Freed \(amount)")
            : String(localized: "Nothing to remove")
        didFreeSpace = freed > 0
        choices = []
        selectedIDs = []
        plans = [:]
        phase = .idle
        activity = nil
        isRunning = false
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
}

private struct FoundGroup: Sendable {
    var kind: CleanKind
    var bytes: Int64
    var items: [MeasuredItem]
}

private struct DockerSizes: Sendable {
    var images: Int64
    var buildCache: Int64
}

private let minimumCleanBytes = Int64(1_000_000)

private func analyzeDisk(relay: ProgressRelay) -> [FoundGroup] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let roots: [(CleanKind, URL)] = [
        (.caches, home.appendingPathComponent("Library/Caches", isDirectory: true)),
        (.logs, home.appendingPathComponent("Library/Logs", isDirectory: true)),
        (.deviceSupport, home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport", isDirectory: true)),
    ]

    let totals = ByteCounter()
    let grouped = GroupedItems()
    let dockerBox = DockerBox()
    let group = DispatchGroup()

    for (kind, url) in roots {
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            grouped.set(kind, measureRoot(url, totals: totals, relay: relay))
            group.leave()
        }
    }
    group.enter()
    DispatchQueue.global(qos: .utility).async {
        let sizes = dockerReclaimableSizes()
        dockerBox.set(sizes)
        let extra = sizes.images + sizes.buildCache
        if extra > 0 {
            relay.send(.estimate(found: totals.add(extra)))
        }
        group.leave()
    }
    group.wait()

    var found: [FoundGroup] = []
    for (kind, _) in roots {
        let items = grouped.items(kind)
        let bytes = items.reduce(Int64(0)) { $0 + $1.bytes }
        guard bytes >= minimumCleanBytes else { continue }
        found.append(FoundGroup(kind: kind, bytes: bytes, items: items))
    }
    let docker = dockerBox.value()
    if docker.images >= minimumCleanBytes {
        found.append(FoundGroup(kind: .dockerImages, bytes: docker.images, items: []))
    }
    if docker.buildCache >= minimumCleanBytes {
        found.append(FoundGroup(kind: .dockerBuildCache, bytes: docker.buildCache, items: []))
    }
    return found.sorted { $0.bytes > $1.bytes }
}

private func cleanGroups(_ groups: [FoundGroup], relay: ProgressRelay) -> Int64 {
    let total = groups.reduce(Int64(0)) { $0 + $1.bytes }
    guard total > 0 else { return 0 }

    var freed = Int64(0)
    var processed = Int64(0)
    for group in groups.sorted(by: { $0.bytes > $1.bytes }) {
        switch group.kind {
        case .caches, .logs, .deviceSupport:
            for item in group.items.sorted(by: { $0.bytes > $1.bytes }) {
                relay.commit(.cleaning(processed: processed, total: total, activity: .group(group.kind)))
                let deleted = remove(item) { partial in
                    relay.send(.cleaning(processed: processed + partial, total: total, activity: .group(group.kind)))
                }
                if deleted { freed += item.bytes }
                processed += item.bytes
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
private func measureRoot(_ root: URL, totals: ByteCounter, relay: ProgressRelay) -> [MeasuredItem] {
    let manager = FileManager.default
    var isDirectory = ObjCBool(false)
    guard manager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { return [] }

    let rootVolume = try? root.resourceValues(forKeys: [.volumeURLKey]).volume?.standardizedFileURL
    guard let children = try? manager.contentsOfDirectory(
        at: root,
        includingPropertiesForKeys: [.volumeURLKey],
        options: []
    ) else { return [] }

    let deletable = children.filter { isDeletableChild($0, rootVolume: rootVolume) }
    guard !deletable.isEmpty else { return [] }
    let byName = Dictionary(uniqueKeysWithValues: deletable.map { ($0.lastPathComponent, $0) })
    let sizes = SizeTable()
    let splitter = LineSplitter { line in
        guard let parsed = parseDuLine(line) else { return }
        let name = URL(fileURLWithPath: parsed.path).lastPathComponent
        guard byName[name] != nil else { return }
        let bytes = parsed.kb * 1024
        guard sizes.insert(name, bytes: bytes) else { return }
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
    return deletable.compactMap { url in
        let name = url.lastPathComponent
        if let bytes = known[name] {
            return MeasuredItem(url: url, name: name, bytes: bytes)
        }
        // A finished scan skips protected directories. Symlinks and loose files are still removed.
        guard !result.timedOut, let bytes = looseItemBytes(url) else { return nil }
        relay.send(.estimate(found: totals.add(bytes)))
        return MeasuredItem(url: url, name: name, bytes: bytes)
    }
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

private func remove(_ item: MeasuredItem, onAdvance: (Int64) -> Void) -> Bool {
    let completion = Completion()
    DispatchQueue.global(qos: .utility).async {
        completion.finish(deleted: deleteOne(item.url))
    }
    let started = Date()
    while !completion.poll(for: 0.2) {
        let elapsed = Date().timeIntervalSince(started)
        // A delete stuck on a wedged file must not hold the rest of the cleanup.
        if elapsed >= 180 {
            onAdvance(item.bytes)
            return false
        }
        let fraction = min(0.9, elapsed / 12)
        onAdvance(Int64((fraction * Double(item.bytes)).rounded()))
    }
    onAdvance(item.bytes)
    return completion.deleted
}

private func deleteOne(_ url: URL) -> Bool {
    do {
        try FileManager.default.removeItem(at: url)
        return true
    } catch {
        return !FileManager.default.fileExists(atPath: url.path)
    }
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

// MARK: - Process

private struct CommandResult: Sendable {
    var status: Int32
    var stdout: Data
    var timedOut: Bool
}

/// Runs a command and always drains both pipes. Waiting for Docker without reading its output fills the pipe and the button never leaves "Cleaning disk…".
private func runCommand(
    _ executable: String,
    arguments: [String],
    timeout: TimeInterval,
    stallTimeout: TimeInterval? = nil,
    onStdout: (@Sendable (Data) -> Void)? = nil,
    onTick: (@Sendable (TimeInterval) -> Void)? = nil
) -> CommandResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    process.standardInput = FileHandle.nullDevice

    let stdoutFD = dup(stdoutPipe.fileHandleForReading.fileDescriptor)
    let stderrFD = dup(stderrPipe.fileHandleForReading.fileDescriptor)
    guard stdoutFD >= 0, stderrFD >= 0 else {
        if stdoutFD >= 0 { Darwin.close(stdoutFD) }
        if stderrFD >= 0 { Darwin.close(stderrFD) }
        return CommandResult(status: 1, stdout: Data(), timedOut: false)
    }

    do {
        try process.run()
    } catch {
        Darwin.close(stdoutFD)
        Darwin.close(stderrFD)
        return CommandResult(status: 1, stdout: Data(), timedOut: false)
    }

    let clock = OutputClock()
    let stdoutBox = DataBox()
    let readers = DispatchGroup()
    readers.enter()
    DispatchQueue.global(qos: .utility).async {
        drain(fd: stdoutFD, into: stdoutBox, clock: clock, store: true, onChunk: onStdout)
        readers.leave()
    }
    readers.enter()
    DispatchQueue.global(qos: .utility).async {
        drain(fd: stderrFD, into: DataBox(), clock: clock, store: false, onChunk: nil)
        readers.leave()
    }

    let started = Date()
    var timedOut = false
    while process.isRunning {
        let elapsed = Date().timeIntervalSince(started)
        let stalled = stallTimeout.map { clock.idle >= $0 } ?? false
        if elapsed >= timeout || stalled {
            timedOut = true
            process.terminate()
            break
        }
        onTick?(elapsed)
        Thread.sleep(forTimeInterval: 0.2)
    }
    if process.isRunning {
        let killAfter = Date().addingTimeInterval(2)
        while process.isRunning, Date() < killAfter {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }
    process.waitUntilExit()

    let finished = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .utility).async {
        readers.wait()
        finished.signal()
    }
    _ = finished.wait(timeout: .now() + 3)
    return CommandResult(status: process.terminationStatus, stdout: stdoutBox.copy(), timedOut: timedOut)
}

private func drain(
    fd: Int32,
    into box: DataBox,
    clock: OutputClock,
    store: Bool,
    onChunk: (@Sendable (Data) -> Void)?
) {
    defer { Darwin.close(fd) }
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.read(fd, base, raw.count)
        }
        if count > 0 {
            clock.mark()
            guard store else { continue }
            let chunk = Data(buffer.prefix(count))
            box.append(chunk)
            onChunk?(chunk)
            continue
        }
        if count < 0, errno == EINTR { continue }
        break
    }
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
    private var stored: [CleanKind: [MeasuredItem]] = [:]

    func set(_ kind: CleanKind, _ items: [MeasuredItem]) {
        lock.lock()
        stored[kind] = items
        lock.unlock()
    }

    func items(_ kind: CleanKind) -> [MeasuredItem] {
        lock.lock()
        let items = stored[kind] ?? []
        lock.unlock()
        return items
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

private final class Completion: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var didDelete = false

    func finish(deleted: Bool) {
        lock.lock()
        didDelete = deleted
        lock.unlock()
        semaphore.signal()
    }

    func poll(for timeout: TimeInterval) -> Bool {
        semaphore.wait(timeout: .now() + timeout) == .success
    }

    var deleted: Bool {
        lock.lock()
        let didDelete = didDelete
        lock.unlock()
        return didDelete
    }
}

private final class OutputClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()

    func mark() {
        lock.lock()
        last = Date()
        lock.unlock()
    }

    var idle: TimeInterval {
        lock.lock()
        let last = last
        lock.unlock()
        return Date().timeIntervalSince(last)
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func copy() -> Data {
        lock.lock()
        let data = data
        lock.unlock()
        return data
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
