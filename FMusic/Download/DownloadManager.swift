import Foundation
import Combine
import UserNotifications

/// 下载管理器，对应 Android 版的 Ketch 下载库 + Room 任务表。
/// 使用后台 `URLSession`，支持暂停 / 继续 / 删除，完成后写入歌曲信息并保存到「文件」App 可见目录。
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    static let sessionIdentifier = "com.masterj.fmusic.downloads"

    @Published private(set) var tasks: [DownloadTask] = []
    @Published var lastMessage: String?

    var backgroundCompletionHandler: (() -> Void)?

    private let sessionDelegate = SessionDelegate()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForRequest = 30
        config.httpAdditionalHeaders = ["User-Agent": "okhttp/4.12.0"]
        return URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: nil)
    }()

    private var activeTasks: [UUID: URLSessionDownloadTask] = [:]
    private var resumeData: [UUID: Data] = [:]

    private init() {
        load()
        restoreSession()
    }

    // MARK: - 存储位置

    private static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var storeURL: URL { supportDirectory.appendingPathComponent("tasks.json") }

    nonisolated static func stagingURL(for id: UUID) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FMusic/staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(id.uuidString + ".part")
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.storeURL),
              let list = try? JSONDecoder().decode([DownloadTask].self, from: data) else { return }
        tasks = list
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(tasks) else { return }
        try? data.write(to: Self.storeURL, options: .atomic)
    }

    private func restoreSession() {
        // 重新关联应用被杀后仍在后台进行的任务
        session.getAllTasks { [weak self] running in
            Task { @MainActor in
                guard let self else { return }
                var alive = Set<UUID>()
                for t in running {
                    guard let dl = t as? URLSessionDownloadTask,
                          let idText = dl.taskDescription, let id = UUID(uuidString: idText) else { continue }
                    self.activeTasks[id] = dl
                    alive.insert(id)
                }
                for index in self.tasks.indices {
                    let task = self.tasks[index]
                    if task.status == .downloading || task.status == .queued {
                        if !alive.contains(task.id) {
                            self.tasks[index].status = .paused
                        }
                    }
                }
                self.save()
            }
        }
    }

    // MARK: - 查询

    func task(id: UUID) -> DownloadTask? { tasks.first { $0.id == id } }

    private func update(_ id: UUID, _ change: (inout DownloadTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
        save()
    }

    /// 是否已存在相同歌曲 + 相同音源的任务
    func existingTask(music: MusicItem, info: MusicInfo?, kind: DownloadKind) -> DownloadTask? {
        tasks.first { $0.music.id == music.id && $0.kind == kind && $0.info?.id == info?.id && $0.status != .cancelled }
    }

    // MARK: - 添加任务

    /// 添加音频下载任务。返回提示文案。
    @discardableResult
    func enqueueAudio(music: MusicItem, info: MusicInfo) async -> String {
        if let existing = existingTask(music: music, info: info, kind: .audio) {
            if existing.status == .completed, existing.fileExists {
                return "下载中断，文件已存在: \(existing.fileName)"
            }
            if existing.status == .downloading || existing.status == .queued {
                return "任务已在下载队列中"
            }
        }
        let url = await KuwoAPI.shared.downloadURL(rid: music.id, info: info)
        guard !url.isEmpty, URL(string: url) != nil else {
            return "获取资源失败"
        }
        let settings = AppSettings.shared
        var ext = info.format.lowercased()
        if let remoteExt = URL(string: url)?.pathExtension.lowercased(), !remoteExt.isEmpty, remoteExt.count <= 4 {
            ext = remoteExt
        }
        var task = DownloadTask(
            kind: .audio,
            music: music,
            info: info,
            remoteURL: url,
            baseName: music.baseFileName(rule: settings.fileNameRule),
            fileExtension: ext
        )
        task.embedTags = settings.embedTags
        // 如果存在旧的失败/取消任务，替换掉
        tasks.removeAll { $0.music.id == music.id && $0.kind == .audio && $0.info?.id == info.id }
        tasks.insert(task, at: 0)
        save()
        start(task)
        requestNotificationPermissionIfNeeded()
        return "已添加下载任务"
    }

    @discardableResult
    func enqueueCover(music: MusicItem) -> String {
        guard !music.coverURL.isEmpty, URL(string: music.coverURL) != nil else { return "该歌曲没有专辑封面" }
        if let existing = existingTask(music: music, info: nil, kind: .cover), existing.status == .completed, existing.fileExists {
            return "下载中断，文件已存在: \(existing.fileName)"
        }
        let task = DownloadTask(
            kind: .cover,
            music: music,
            info: nil,
            remoteURL: music.coverURL,
            baseName: music.baseFileName(rule: AppSettings.shared.fileNameRule),
            fileExtension: "jpg"
        )
        tasks.removeAll { $0.music.id == music.id && $0.kind == .cover }
        tasks.insert(task, at: 0)
        save()
        start(task)
        return "已添加下载任务"
    }

    @discardableResult
    func enqueueLyric(music: MusicItem) -> String {
        if let existing = existingTask(music: music, info: nil, kind: .lyric), existing.status == .completed, existing.fileExists {
            return "下载中断，文件已存在: \(existing.fileName)"
        }
        var task = DownloadTask(
            kind: .lyric,
            music: music,
            info: nil,
            remoteURL: "",
            baseName: music.baseFileName(rule: AppSettings.shared.fileNameRule),
            fileExtension: "lrc"
        )
        task.status = .downloading
        tasks.removeAll { $0.music.id == music.id && $0.kind == .lyric }
        tasks.insert(task, at: 0)
        save()
        let id = task.id
        Task {
            do {
                let lyric = try await KuwoAPI.shared.lyric(musicId: music.id)
                guard !lyric.rawLrc.isEmpty else { throw APIError.noResource }
                let dest = Self.uniqueDestination(in: AppSettings.shared.downloadDirectory, base: task.baseName, ext: "lrc")
                try lyric.rawLrc.write(to: dest, atomically: true, encoding: .utf8)
                self.markCompleted(id, fileURL: dest)
            } catch {
                self.update(id) { $0.status = .failed; $0.errorMessage = "下载歌词失败：\(error.localizedDescription)" }
            }
        }
        return "已添加下载任务"
    }

    // MARK: - 控制

    private func start(_ task: DownloadTask, resumeWith data: Data? = nil) {
        guard task.kind != .lyric, let url = URL(string: task.remoteURL) else { return }
        let dl: URLSessionDownloadTask
        if let data {
            dl = session.downloadTask(withResumeData: data)
        } else {
            var request = URLRequest(url: url)
            request.setValue("okhttp/4.12.0", forHTTPHeaderField: "User-Agent")
            dl = session.downloadTask(with: request)
        }
        dl.taskDescription = task.id.uuidString
        activeTasks[task.id] = dl
        update(task.id) { $0.status = .downloading; $0.errorMessage = nil }
        dl.resume()
    }

    func pause(_ id: UUID) {
        guard let dl = activeTasks[id] else {
            update(id) { if $0.status == .downloading || $0.status == .queued { $0.status = .paused } }
            return
        }
        dl.cancel { [weak self] data in
            Task { @MainActor in
                guard let self else { return }
                if let data { self.resumeData[id] = data }
                self.activeTasks[id] = nil
                self.update(id) { $0.status = .paused }
            }
        }
    }

    func resume(_ id: UUID) {
        guard let task = task(id: id) else { return }
        if task.kind == .lyric {
            _ = enqueueLyric(music: task.music)
            return
        }
        if let data = resumeData.removeValue(forKey: id) {
            start(task, resumeWith: data)
        } else {
            start(task)
        }
    }

    func retry(_ id: UUID) {
        guard let task = task(id: id) else { return }
        switch task.kind {
        case .audio:
            guard let info = task.info else { return }
            let music = task.music
            tasks.removeAll { $0.id == id }
            save()
            Task { lastMessage = await enqueueAudio(music: music, info: info) }
        case .cover:
            tasks.removeAll { $0.id == id }
            lastMessage = enqueueCover(music: task.music)
        case .lyric:
            tasks.removeAll { $0.id == id }
            lastMessage = enqueueLyric(music: task.music)
        }
    }

    /// 删除任务；`deleteFile` 为 true 时同时删除已下载的文件。
    func remove(_ id: UUID, deleteFile: Bool) {
        if let dl = activeTasks.removeValue(forKey: id) { dl.cancel() }
        resumeData[id] = nil
        if let task = task(id: id) {
            try? FileManager.default.removeItem(at: Self.stagingURL(for: task.id))
            if deleteFile, let url = task.localURL {
                try? FileManager.default.removeItem(at: url)
            }
        }
        tasks.removeAll { $0.id == id }
        save()
    }

    func removeAll(deleteFiles: Bool) {
        for task in tasks { remove(task.id, deleteFile: deleteFiles) }
    }

    /// 仅删除文件，保留记录（标记为已取消，便于重新下载）
    func deleteFile(_ id: UUID) {
        guard let task = task(id: id), let url = task.localURL else { return }
        try? FileManager.default.removeItem(at: url)
        update(id) { $0.status = .cancelled; $0.relativePath = nil; $0.progress = 0 }
    }

    // MARK: - 会话回调（由 SessionDelegate 转发）

    fileprivate func handleProgress(id: UUID, written: Int64, expected: Int64) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].receivedBytes = written
        tasks[index].totalBytes = max(expected, 0)
        if expected > 0 { tasks[index].progress = Double(written) / Double(expected) }
        if tasks[index].status != .downloading { tasks[index].status = .downloading }
    }

    fileprivate func handleFinished(id: UUID, staged: URL) {
        activeTasks[id] = nil
        guard let task = task(id: id) else {
            try? FileManager.default.removeItem(at: staged)
            return
        }
        update(id) { $0.progress = 1 }
        let settings = AppSettings.shared
        let autoLyric = settings.autoSaveLyric
        let autoCover = settings.autoSaveCover
        let directory = settings.downloadDirectory
        Task.detached(priority: .utility) {
            do {
                let dest = Self.uniqueDestination(in: directory, base: task.baseName, ext: task.fileExtension)
                if task.kind == .audio {
                    var meta = TagWriter.Metadata(title: task.music.title, artist: task.music.artist, album: task.music.album)
                    var lyric: Lyric?
                    if task.embedTags || autoLyric {
                        lyric = try? await KuwoAPI.shared.lyric(musicId: task.music.id)
                    }
                    var coverData: Data?
                    if (task.embedTags || autoCover), let coverURL = URL(string: task.music.coverURL) {
                        coverData = try? await URLSession.shared.data(from: coverURL).0
                    }
                    if task.embedTags {
                        meta.lyrics = lyric?.rawLrc
                        meta.coverJPEG = coverData
                        do {
                            try TagWriter.write(meta, from: staged, to: dest)
                        } catch {
                            // 写入标签失败则直接保存原文件
                            try? FileManager.default.removeItem(at: dest)
                            try FileManager.default.moveItem(at: staged, to: dest)
                        }
                    } else {
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: staged, to: dest)
                    }
                    if autoLyric, let raw = lyric?.rawLrc, !raw.isEmpty {
                        let lrcURL = dest.deletingPathExtension().appendingPathExtension("lrc")
                        try? raw.write(to: lrcURL, atomically: true, encoding: .utf8)
                    }
                    if autoCover, let coverData {
                        let jpgURL = dest.deletingPathExtension().appendingPathExtension("jpg")
                        try? coverData.write(to: jpgURL)
                    }
                } else {
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: staged, to: dest)
                }
                await MainActor.run { DownloadManager.shared.markCompleted(id, fileURL: dest) }
            } catch {
                try? FileManager.default.removeItem(at: staged)
                await MainActor.run {
                    DownloadManager.shared.update(id) {
                        $0.status = .failed
                        $0.errorMessage = "保存文件失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    fileprivate func handleError(id: UUID, error: Error?, resume: Data?) {
        activeTasks[id] = nil
        guard let error else { return }
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled {
            if let resume { resumeData[id] = resume }
            update(id) { if $0.status == .downloading || $0.status == .queued { $0.status = .paused } }
            return
        }
        if let resume { resumeData[id] = resume }
        update(id) {
            $0.status = .failed
            $0.errorMessage = error.localizedDescription
        }
    }

    fileprivate func handleBackgroundEventsFinished() {
        backgroundCompletionHandler?()
        backgroundCompletionHandler = nil
    }

    private func markCompleted(_ id: UUID, fileURL: URL) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let rel = fileURL.path.replacingOccurrences(of: docs.path + "/", with: "")
        var finished: DownloadTask?
        update(id) {
            $0.status = .completed
            $0.progress = 1
            $0.finishedAt = Date()
            $0.relativePath = rel
            if $0.totalBytes == 0,
               let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value {
                $0.totalBytes = size
            }
            finished = $0
        }
        if let finished { notifyCompleted(finished) }
    }

    // MARK: - 文件路径

    nonisolated private static func uniqueDestination(in dir: URL, base: String, ext: String) -> URL {
        var candidate = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) (\(counter))").appendingPathExtension(ext)
            counter += 1
        }
        return candidate
    }

    // MARK: - 通知

    private func requestNotificationPermissionIfNeeded() {
        guard AppSettings.shared.notifyOnComplete else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }
        }
    }

    private func notifyCompleted(_ task: DownloadTask) {
        guard AppSettings.shared.notifyOnComplete else { return }
        let content = UNMutableNotificationContent()
        content.title = "下载完成"
        content.body = task.fileName
        content.sound = .default
        let request = UNNotificationRequest(identifier: task.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

// MARK: - URLSession 代理

private final class SessionDelegate: NSObject, URLSessionDownloadDelegate {
    private func id(of task: URLSessionTask) -> UUID? {
        guard let text = task.taskDescription else { return nil }
        return UUID(uuidString: text)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = id(of: downloadTask) else { return }
        let staged = DownloadManager.stagingURL(for: id)
        try? FileManager.default.removeItem(at: staged)
        do {
            try FileManager.default.moveItem(at: location, to: staged)
        } catch {
            Task { @MainActor in
                DownloadManager.shared.handleError(id: id, error: error, resume: nil)
            }
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: staged)
            Task { @MainActor in
                DownloadManager.shared.handleError(id: id, error: APIError.httpStatus(http.statusCode), resume: nil)
            }
            return
        }
        Task { @MainActor in
            DownloadManager.shared.handleFinished(id: id, staged: staged)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = id(of: downloadTask) else { return }
        Task { @MainActor in
            DownloadManager.shared.handleProgress(id: id, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = id(of: task) else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in
            DownloadManager.shared.handleError(id: id, error: error, resume: resume)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            DownloadManager.shared.handleBackgroundEventsFinished()
        }
    }
}
