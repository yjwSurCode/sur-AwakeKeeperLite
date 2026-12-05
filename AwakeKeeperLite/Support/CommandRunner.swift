import Darwin
import Foundation

struct CommandResult: Sendable {
    var status: Int32
    var stdout: Data
    var stderr: Data
    var timedOut: Bool

    var errorText: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

/// Runs a command and always drains both pipes. Waiting for Docker without reading its output fills the pipe and the button never leaves "Cleaning disk…".
func runCommand(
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
        return CommandResult(status: 1, stdout: Data(), stderr: Data(), timedOut: false)
    }

    do {
        try process.run()
    } catch {
        Darwin.close(stdoutFD)
        Darwin.close(stderrFD)
        return CommandResult(status: 1, stdout: Data(), stderr: Data(), timedOut: false)
    }

    let clock = OutputClock()
    let stdoutBox = DataBox()
    let stderrBox = DataBox()
    let readers = DispatchGroup()
    readers.enter()
    DispatchQueue.global(qos: .utility).async {
        drain(fd: stdoutFD, into: stdoutBox, clock: clock, limit: nil, onChunk: onStdout)
        readers.leave()
    }
    readers.enter()
    DispatchQueue.global(qos: .utility).async {
        drain(fd: stderrFD, into: stderrBox, clock: clock, limit: 64 * 1024, onChunk: nil)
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
    return CommandResult(
        status: process.terminationStatus,
        stdout: stdoutBox.copy(),
        stderr: stderrBox.copy(),
        timedOut: timedOut
    )
}

/// `limit` caps how much is kept; the rest is still read so the child never blocks on a full pipe.
private func drain(
    fd: Int32,
    into box: DataBox,
    clock: OutputClock,
    limit: Int?,
    onChunk: (@Sendable (Data) -> Void)?
) {
    defer { Darwin.close(fd) }
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    var kept = 0
    while true {
        let count = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.read(fd, base, raw.count)
        }
        if count > 0 {
            clock.mark()
            let chunk = Data(buffer.prefix(count))
            let room = limit.map { max(0, $0 - kept) } ?? chunk.count
            if room > 0 {
                let stored = room >= chunk.count ? chunk : chunk.prefix(room)
                kept += stored.count
                box.append(stored)
            }
            onChunk?(chunk)
            continue
        }
        if count < 0, errno == EINTR { continue }
        break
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
