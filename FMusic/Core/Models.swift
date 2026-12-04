import Foundation

// MARK: - 音质

/// 对应 Android 版 `R3.b`（FileInfo.type）。
enum QualityLevel: String, Codable, CaseIterable {
    case lossless = "ff"
    case superHigh = "p"
    case high = "h"
    case standard = "s"
    case lyric = "lrc"
    case image = "image"
    case other = "other"

    init(level: String) {
        self = QualityLevel(rawValue: level) ?? .other
    }

    /// 对应 Android 版 `L2.z` 中的显示名称逻辑。
    func displayName(bitrate: Int) -> String {
        switch self {
        case .lossless: return "无损音质"
        case .superHigh: return "超高音质"
        case .high: return "标准音质"
        case .standard: return "低音质"
        case .lyric: return "歌词文件"
        case .image: return "专辑封面"
        case .other:
            switch bitrate {
            case 0...100: return "低音质"
            case 101...150: return "标准音质"
            case 151...320: return "超高音质"
            case 321...2000: return "无损音质"
            case 2001...: return "Hi-Res"
            default: return "未知音质"
            }
        }
    }
}

/// 一条可下载的音源信息（来自搜索结果 `MINFO` 字段）。
struct MusicInfo: Codable, Hashable, Identifiable {
    var level: String
    var bitrate: Int
    var format: String
    var size: String

    var id: String { "\(level)-\(bitrate)-\(format)" }
    var quality: QualityLevel { QualityLevel(level: level) }
    var qualityName: String { quality.displayName(bitrate: bitrate) }

    var subtitle: String {
        let br = bitrate == 0 ? "" : "\(bitrate) kbps"
        return [qualityName, br, format.uppercased()].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// 解析 `level:ff,bitrate:2000,format:flac,size:52.83Mb;...`
    static func parse(minfo: String) -> [MusicInfo] {
        let pattern = #"level:(\w+),bitrate:(\d+),format:(\w+),size:(\d+\.\d+)([KMG]?b)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = minfo as NSString
        return regex.matches(in: minfo, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges == 6,
                  let bitrate = Int(ns.substring(with: m.range(at: 2))) else { return nil }
            return MusicInfo(
                level: ns.substring(with: m.range(at: 1)),
                bitrate: bitrate,
                format: ns.substring(with: m.range(at: 3)),
                size: ns.substring(with: m.range(at: 4)) + ns.substring(with: m.range(at: 5))
            )
        }
    }
}

// MARK: - 文件名规则

/// 对应 Android 版 `Z3.k`。
enum FileNameRule: Int, Codable, CaseIterable, Identifiable {
    case songArtist = 0
    case artistSong = 1
    case onlySong = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .songArtist: return "歌曲 - 歌手"
        case .artistSong: return "歌手 - 歌曲"
        case .onlySong: return "仅歌曲名"
        }
    }
}

// MARK: - 播放

/// 在线播放时优先选择的音质
enum PlaybackQuality: String, Codable, CaseIterable, Identifiable {
    case lossless
    case high
    case standard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lossless: return "无损优先"
        case .high: return "超高音质优先"
        case .standard: return "标准音质优先（省流量）"
        }
    }

    /// 从歌曲的音源列表中挑选最合适的一条
    func pick(from infos: [MusicInfo]) -> MusicInfo? {
        guard !infos.isEmpty else { return nil }
        let sorted = infos.sorted { $0.bitrate > $1.bitrate }
        let mp3 = sorted.filter { $0.format.lowercased() == "mp3" }
        switch self {
        case .lossless:
            return sorted.first { $0.format.lowercased() == "flac" } ?? mp3.first ?? sorted.first
        case .high:
            return mp3.first { $0.bitrate >= 320 } ?? mp3.first ?? sorted.first
        case .standard:
            return mp3.first { $0.bitrate <= 128 } ?? mp3.last ?? sorted.last
        }
    }
}

/// 循环模式
enum RepeatMode: String, Codable, CaseIterable, Identifiable {
    case all
    case one
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "列表循环"
        case .one: return "单曲循环"
        case .off: return "顺序播放"
        }
    }

    var icon: String {
        switch self {
        case .all: return "repeat"
        case .one: return "repeat.1"
        case .off: return "arrow.right.to.line"
        }
    }

    var next: RepeatMode {
        switch self {
        case .all: return .one
        case .one: return .off
        case .off: return .all
        }
    }
}

// MARK: - 歌曲

struct MusicItem: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: Int
    var infos: [MusicInfo]
    var lyric: String?
    var coverURL: String

    var durationText: String {
        String(format: "%d:%02d", duration / 60, duration % 60)
    }

    /// 根据文件名规则生成不含扩展名的文件名（已过滤非法字符）。
    func baseFileName(rule: FileNameRule) -> String {
        let name: String
        switch rule {
        case .songArtist: name = "\(title) - \(artist)"
        case .artistSong: name = "\(artist) - \(title)"
        case .onlySong: name = title
        }
        return name.sanitizedFileName
    }

    static let preview = MusicItem(
        id: "228908", title: "晴天", artist: "周杰伦", album: "叶惠美", duration: 269,
        infos: [
            MusicInfo(level: "ff", bitrate: 2000, format: "flac", size: "52.83Mb"),
            MusicInfo(level: "p", bitrate: 320, format: "mp3", size: "10.29Mb"),
            MusicInfo(level: "h", bitrate: 128, format: "mp3", size: "4.12Mb"),
        ],
        lyric: nil,
        coverURL: "https://img1.kuwo.cn/star/albumcover/500/s3s38/54/1682924022.jpg"
    )
}

// MARK: - 歌词

struct Lyric: Hashable {
    /// 带时间轴 `[mm:ss.xx]` 的 LRC 文本
    var rawLrc: String
    /// 纯文本歌词
    var plainText: String

    /// 解析为带时间的歌词行（按时间排序）
    var timedLines: [LyricLine] {
        LyricLine.parse(lrc: rawLrc)
    }
}

/// 一行带时间戳的歌词
struct LyricLine: Hashable, Identifiable {
    var time: Double
    var text: String
    var id: Double { time }

    /// 解析 `[mm:ss.xx]歌词` 格式；空行会被忽略
    static func parse(lrc: String) -> [LyricLine] {
        guard let regex = try? NSRegularExpression(pattern: #"^\[(\d+):(\d+(?:\.\d+)?)\](.*)$"#) else { return [] }
        var lines: [LyricLine] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            let ns = line as NSString
            guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                  let minutes = Double(ns.substring(with: m.range(at: 1))),
                  let seconds = Double(ns.substring(with: m.range(at: 2))) else { continue }
            let text = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            lines.append(LyricLine(time: minutes * 60 + seconds, text: text))
        }
        return lines.sorted { $0.time < $1.time }
    }

    /// 根据当前播放时间找到应高亮的行下标
    static func currentIndex(in lines: [LyricLine], at time: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0, high = lines.count - 1, result: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time + 0.2 {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }
}

struct DownloadURLResult: Hashable {
    var url: String
    var format: String
    static let empty = DownloadURLResult(url: "", format: "")
    var isEmpty: Bool { url.isEmpty }
}

/// 请求直链时模拟的客户端来源，对应 Android 版 `Z3.n`。
enum SourceProfile: CaseIterable {
    case kwplayerHD43
    case kwplayer51B

    var name: String {
        switch self {
        case .kwplayerHD43: return "kwplayerhd_ar_4.3.0.8"
        case .kwplayer51B: return "kwplayer_ar_5.1.0.0_B"
        }
    }

    func query(rid: String, info: MusicInfo) -> String {
        switch self {
        case .kwplayerHD43:
            return "user=0&android_id=0&prod=kwplayerhd_ar_4.3.0.8&corp=kuwo&vipver=4.3.0.8&source=kwplayerhd_ar_4.3.0.8_tianbao_T1A_qirui.apk&notrace=0&type=convert_url2&rid=\(rid)&br=\(info.bitrate)&format=\(info.format)&sig=0&priority=bitrate&loginUid=0&network=WIFI&loginSid=0&mode=down"
        case .kwplayer51B:
            return "user=0&corp=kuwo&source=kwplayer_ar_5.1.0.0_B_jiakong_vh.apk&p2p=1&type=convert_url2&sig=0&format=\(info.format)&rid=\(rid)"
        }
    }
}

// MARK: - 酷我接口响应模型

struct KuwoSearchResponse: Decodable {
    var show: String?
    var total: String?
    var list: [KuwoSearchItem]

    enum CodingKeys: String, CodingKey {
        case show = "SHOW"
        case total = "TOTAL"
        case list = "abslist"
    }
}

struct KuwoSearchItem: Decodable {
    var musicId: String
    var album: String?
    var albumId: String?
    var artist: String?
    var songName: String?
    var duration: String?
    var minfo: String?
    var albumPicShort: String?

    enum CodingKeys: String, CodingKey {
        case musicId = "DC_TARGETID"
        case album = "ALBUM"
        case albumId = "ALBUMID"
        case artist = "ARTIST"
        case songName = "SONGNAME"
        case duration = "DURATION"
        case minfo = "MINFO"
        case albumPicShort = "web_albumpic_short"
    }
}

struct KuwoSearchKeyResponse: Decodable {
    var code: Int
    var msg: String?
    var data: [String]?
}

struct KuwoLyricResponse: Decodable {
    struct Payload: Decodable {
        var lrclist: [Line]?
    }
    struct Line: Decodable {
        var lineLyric: String
        var time: String
    }
    var code: Int?
    var data: Payload?
}

// MARK: - 工具

extension String {
    /// 移除文件系统非法字符。
    var sanitizedFileName: String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\u{0}")
        let cleaned = unicodeScalars.map { illegal.contains($0) ? "_" : String($0) }.joined()
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名" : trimmed
    }

    /// 兼容 `&amp;` 等 HTML 实体。
    var htmlUnescaped: String {
        replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
