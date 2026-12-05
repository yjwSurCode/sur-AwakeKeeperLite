import Darwin
import Foundation

/// Which processes are holding files. Only this user's processes can be read, which covers every app the user runs;
/// system daemons are invisible here.
enum OpenFiles {
    /// Processes with a file, folder, or working directory on the volume mounted at `mountPath`.
    /// Event-only handles, such as Finder watching a window, do not keep a disk mounted and are left out.
    static func pids(onVolume mountPath: String) -> Set<Int32> {
        let flags = UInt32(PROC_LISTPIDSPATH_PATH_IS_VOLUME | PROC_LISTPIDSPATH_EXCLUDE_EVTONLY)
        var capacity = 1024
        while capacity <= 65_536 {
            var buffer = [Int32](repeating: 0, count: capacity)
            let bytes = proc_listpidspath(
                UInt32(PROC_ALL_PIDS),
                0,
                mountPath,
                flags,
                &buffer,
                Int32(capacity * MemoryLayout<Int32>.size)
            )
            guard bytes > 0 else { return [] }
            let count = Int(bytes) / MemoryLayout<Int32>.size
            if count < capacity {
                return Set(buffer.prefix(count).filter { $0 > 0 && $0 != getpid() })
            }
            capacity *= 4
        }
        return []
    }

    /// Top-level items inside `roots` that a running process holds open, keyed by `childKey(root:name:)`.
    /// A file, a folder handle, or a working directory anywhere below the item counts.
    static func openChildren(of roots: [URL]) -> [String: Set<Int32>] {
        let prefixes = roots.map { canonicalPath($0) + "/" }
        guard !prefixes.isEmpty else { return [:] }

        var held: [String: Set<Int32>] = [:]
        func note(_ path: String, _ pid: Int32) {
            for prefix in prefixes where path.hasPrefix(prefix) {
                guard let name = path.dropFirst(prefix.count).split(separator: "/", maxSplits: 1).first else { continue }
                held[prefix + name, default: []].insert(pid)
            }
        }

        let me = getuid()
        for pid in allPIDs() where pid != getpid() {
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize, bsd.pbi_uid == me else { continue }

            var directories = proc_vnodepathinfo()
            let directoriesSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &directories, directoriesSize) == directoriesSize {
                note(cString(directories.pvi_cdir.vip_path), pid)
            }

            for fd in vnodeDescriptors(of: pid) {
                var info = vnode_fdinfowithpath()
                let infoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                guard proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &info, infoSize) == infoSize else { continue }
                note(cString(info.pvip.vip_path), pid)
            }
        }
        return held
    }

    /// The key `openChildren(of:)` uses for `name` directly inside `root`.
    static func childKey(root: URL, name: String) -> String {
        canonicalPath(root) + "/" + name
    }

    /// The path the kernel reports for open files. `resolvingSymlinksInPath` would strip `/private` and never match.
    private static func canonicalPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if let resolved = realpath(path, nil) {
            path = String(cString: resolved)
            free(resolved)
        }
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private static func allPIDs() -> [Int32] {
        let capacity = max(Int(proc_listallpids(nil, 0)), 0)
        guard capacity > 0 else { return [] }
        var buffer = [Int32](repeating: 0, count: capacity + 64)
        let listed = proc_listallpids(&buffer, Int32(buffer.count * MemoryLayout<Int32>.size))
        guard listed > 0 else { return [] }
        return buffer.prefix(Int(listed)).filter { $0 > 1 }
    }

    private static func vnodeDescriptors(of pid: Int32) -> [Int32] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard filled > 0 else { return [] }
        return fds.prefix(Int(filled) / stride)
            .filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) }
            .map(\.proc_fd)
    }

    private static func cString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
