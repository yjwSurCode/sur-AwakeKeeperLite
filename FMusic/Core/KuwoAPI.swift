import Foundation

enum APIError: LocalizedError {
    case badURL
    case httpStatus(Int)
    case emptyBody
    case decode(String)
    case noResource

    var errorDescription: String? {
        switch self {
        case .badURL: return "请求地址无效"
        case .httpStatus(let code): return "服务器返回 HTTP \(code)"
        case .emptyBody: return "服务器返回空数据"
        case .decode(let detail): return "解析数据失败：\(detail)"
        case .noResource: return "获取资源失败"
        }
    }
}

/// 酷我音乐接口封装，对应 Android 版 `MusicApiRepository`（`A1.g`）。
final class KuwoAPI {
    static let shared = KuwoAPI()

    private let session: URLSession
    private let decoder = JSONDecoder()

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 60
        config.httpAdditionalHeaders = ["User-Agent": "okhttp/4.12.0"]
        session = URLSession(configuration: config)
    }

    // MARK: 基础请求（含重试，对应 `S3.n` 拦截器：408/429/5xx 与超时最多重试 3 次）

    private func fetch(_ url: URL) async throws -> Data {
        var lastError: Error?
        for attempt in 0...3 {
            do {
                let (data, response) = try await session.data(from: url)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 200
                if code == 408 || code == 429 || (500..<600).contains(code) {
                    lastError = APIError.httpStatus(code)
                } else if !(200..<300).contains(code) {
                    throw APIError.httpStatus(code)
                } else {
                    return data
                }
            } catch let error as URLError where error.code == .timedOut || error.code == .networkConnectionLost {
                lastError = error
            }
            if attempt < 3 { try await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        throw lastError ?? APIError.emptyBody
    }

    private func makeURL(_ base: String, _ items: [String: String]) throws -> URL {
        guard var comps = URLComponents(string: base) else { throw APIError.badURL }
        comps.queryItems = items.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { throw APIError.badURL }
        return url
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            // 酷我偶尔返回不规范转义，做一次宽松修复后重试
            if let text = String(data: data, encoding: .utf8) {
                let fixed = text.replacingOccurrences(of: "\\'", with: "'")
                if let repaired = fixed.data(using: .utf8),
                   let value = try? decoder.decode(type, from: repaired) {
                    return value
                }
            }
            throw APIError.decode(String(describing: error).prefix(200).description)
        }
    }

    // MARK: 搜索联想

    func searchKey(_ keyword: String) async throws -> [String] {
        let url = try makeURL("https://kuwo.cn/openapi/v1/www/search/searchKey", [
            "key": keyword,
            "httpsStatus": "1",
        ])
        let data = try await fetch(url)
        let result = try decode(KuwoSearchKeyResponse.self, from: data)
        let regex = try NSRegularExpression(pattern: "RELWORD=(.*?)\r\n")
        return (result.data ?? []).compactMap { raw -> String? in
            let ns = raw as NSString
            guard let m = regex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else { return nil }
            let word = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            return word.isEmpty ? nil : word
        }
    }

    // MARK: 搜索歌曲（page 从 1 开始）

    func searchMusic(_ keyword: String, page: Int, pageSize: Int = 30) async throws -> [MusicItem] {
        let url = try makeURL("http://search.kuwo.cn/r.s", [
            "all": keyword,
            "pn": String(max(page - 1, 0)),
            "rn": String(pageSize),
            "vipver": "1",
            "ft": "music",
            "encoding": "utf8",
            "rformat": "json",
            "mobi": "1",
        ])
        let data = try await fetch(url)
        let result = try decode(KuwoSearchResponse.self, from: data)
        return result.list.map { item in
            let pic = (item.albumPicShort ?? "").replacingOccurrences(of: "120/", with: "500/")
            return MusicItem(
                id: item.musicId,
                title: (item.songName ?? "").htmlUnescaped,
                artist: (item.artist ?? "").htmlUnescaped,
                album: (item.album ?? "").htmlUnescaped,
                duration: Int(item.duration ?? "") ?? 0,
                infos: MusicInfo.parse(minfo: item.minfo ?? ""),
                lyric: nil,
                coverURL: pic.isEmpty ? "" : "https://img1.kuwo.cn/star/albumcover/" + pic
            )
        }
    }

    // MARK: 歌词

    func lyric(musicId: String) async throws -> Lyric {
        let url = try makeURL("https://kuwo.cn/openapi/v1/www/lyric/getlyric", ["musicId": musicId])
        let data = try await fetch(url)
        let result = try decode(KuwoLyricResponse.self, from: data)
        var raw = ""
        var plain = ""
        for line in result.data?.lrclist ?? [] {
            plain += line.lineLyric + "\n"
            let t = Double(line.time) ?? 0
            raw += String(format: "[%02d:%05.2f]%@\n", Int(t / 60), t.truncatingRemainder(dividingBy: 60), line.lineLyric)
        }
        return Lyric(rawLrc: raw, plainText: plain)
    }

    // MARK: 直链

    private func requestDownloadURL(profile: SourceProfile, rid: String, info: MusicInfo) async throws -> DownloadURLResult {
        let q = KuwoDES.encrypt(profile.query(rid: rid, info: info))
        guard let url = URL(string: "https://nmobi.kuwo.cn/mobi.s?f=kuwo&q=" + q) else { throw APIError.badURL }
        let data = try await fetch(url)
        let text = String(decoding: data, as: UTF8.self)
        return Self.parseURLResponse(text, requestedRid: rid)
    }

    /// 酷我在无权限/无版权时会返回一段十几 KB 的提示音占位曲目，
    /// Android 版只识别 260839262，这里额外识别新的占位 ID 并校验返回的 rid。
    private static let placeholderRids: Set<String> = ["260839262", "489372288"]

    /// 解析 `format=mp3\r\nbitrate=..\r\nurl=http://...` 文本，对应 Android `g.m()`。
    static func parseURLResponse(_ text: String, requestedRid: String? = nil) -> DownloadURLResult {
        func capture(_ pattern: String) -> String {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: 1), in: text) else { return "" }
            return text[r].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for placeholder in placeholderRids where text.contains(placeholder) { return .empty }
        let responseRid = capture(#"(?:^|[\r\n])rid=([^\r\n]+)"#)
        if let requestedRid, !responseRid.isEmpty, responseRid != requestedRid { return .empty }
        let format = capture(#"(?:^|[\r\n])format=([^\r\n]+)"#)
        var url = capture(#"(?:^|[\r\n])url=([^\r\n]+)"#)
        if url.isEmpty { url = capture(#"(?:^|[?&])url=([^&\r\n]+)"#) }
        return DownloadURLResult(url: url, format: format)
    }

    /// 依次尝试各来源，返回与请求格式一致的直链；全部失败返回空字符串。
    func downloadURL(rid: String, info: MusicInfo) async -> String {
        for profile in SourceProfile.allCases {
            guard let result = try? await requestDownloadURL(profile: profile, rid: rid, info: info),
                  !result.url.isEmpty else { continue }
            if result.format.isEmpty || result.format.caseInsensitiveCompare(info.format) == .orderedSame {
                return result.url
            }
        }
        return ""
    }
}
