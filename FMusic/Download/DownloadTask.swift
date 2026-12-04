import Foundation

enum DownloadStatus: String, Codable {
    case queued      // 等待下载
    case downloading // 正在下载
    case paused      // 暂停
    case completed   // 下载完成
    case failed      // 下载失败
    case cancelled   // 已取消

    var title: String {
        switch self {
        case .queued: return "等待下载"
        case .downloading: return "正在下载"
        case .paused: return "暂停"
        case .completed: return "下载完成"
        case .failed: return "下载失败"
        case .cancelled: return "已取消"
        }
    }
}

enum DownloadKind: String, Codable {
    case audio
    case lyric
    case cover
}

struct DownloadTask: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var kind: DownloadKind
    var music: MusicItem
    var info: MusicInfo?
    /// 远端地址（歌词任务为空）
    var remoteURL: String
    /// 不含扩展名的文件名
    var baseName: String
    var fileExtension: String
    var status: DownloadStatus = .queued
    var progress: Double = 0
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var createdAt: Date = Date()
    var finishedAt: Date?
    /// 相对于 Documents 的路径
    var relativePath: String?
    var errorMessage: String?
    var embedTags: Bool = true

    var fileName: String { "\(baseName).\(fileExtension)" }

    var qualityName: String {
        switch kind {
        case .lyric: return QualityLevel.lyric.displayName(bitrate: 0)
        case .cover: return QualityLevel.image.displayName(bitrate: 0)
        case .audio: return info?.qualityName ?? "未知音质"
        }
    }

    var detailLine: String {
        switch kind {
        case .audio: return info?.subtitle ?? ""
        case .lyric: return "歌词文件 LRC"
        case .cover: return "专辑封面 JPG"
        }
    }

    var localURL: URL? {
        guard let rel = relativePath else { return nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(rel)
    }

    var fileExists: Bool {
        guard let url = localURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    var sizeText: String {
        if totalBytes > 0 { return ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) }
        if let url = localURL,
           let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value {
            return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        }
        return info?.size.uppercased() ?? "--"
    }
}
