import Foundation
import Combine
import UIKit

/// 用户设置（对应 Android 版 DataStore 中的 `setting_*` 键）。
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    @Published var downloadFolder: String { didSet { defaults.set(downloadFolder, forKey: "setting_path") } }
    @Published var fileNameRule: FileNameRule { didSet { defaults.set(fileNameRule.rawValue, forKey: "setting_filename_rule") } }
    @Published var embedTags: Bool { didSet { defaults.set(embedTags, forKey: "setting_embed_tags") } }
    @Published var autoSaveLyric: Bool { didSet { defaults.set(autoSaveLyric, forKey: "setting_auto_lyric") } }
    @Published var autoSaveCover: Bool { didSet { defaults.set(autoSaveCover, forKey: "setting_auto_cover") } }
    @Published var notifyOnComplete: Bool { didSet { defaults.set(notifyOnComplete, forKey: "setting_notification") } }
    @Published var searchHistory: [String] { didSet { defaults.set(searchHistory, forKey: "search_history") } }
    @Published var playbackQuality: PlaybackQuality { didSet { defaults.set(playbackQuality.rawValue, forKey: "setting_playback_quality") } }
    @Published var repeatMode: RepeatMode { didSet { defaults.set(repeatMode.rawValue, forKey: "setting_repeat_mode") } }

    private init() {
        downloadFolder = defaults.string(forKey: "setting_path") ?? "FMusic"
        fileNameRule = FileNameRule(rawValue: defaults.integer(forKey: "setting_filename_rule")) ?? .songArtist
        embedTags = defaults.object(forKey: "setting_embed_tags") as? Bool ?? true
        autoSaveLyric = defaults.object(forKey: "setting_auto_lyric") as? Bool ?? false
        autoSaveCover = defaults.object(forKey: "setting_auto_cover") as? Bool ?? false
        notifyOnComplete = defaults.object(forKey: "setting_notification") as? Bool ?? true
        searchHistory = defaults.stringArray(forKey: "search_history") ?? []
        playbackQuality = PlaybackQuality(rawValue: defaults.string(forKey: "setting_playback_quality") ?? "") ?? .high
        repeatMode = RepeatMode(rawValue: defaults.string(forKey: "setting_repeat_mode") ?? "") ?? .all
    }

    /// 下载根目录：`Documents/<downloadFolder>`，可在「文件」App 中访问。
    var downloadDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = downloadFolder.sanitizedFileName
        let dir = docs.appendingPathComponent(folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func addSearchHistory(_ keyword: String) {
        let word = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        var list = searchHistory.filter { $0 != word }
        list.insert(word, at: 0)
        if list.count > 20 { list = Array(list.prefix(20)) }
        searchHistory = list
    }

    func removeSearchHistory(_ keyword: String) {
        searchHistory.removeAll { $0 == keyword }
    }

    func clearSearchHistory() {
        searchHistory = []
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.10"
    }
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "11"
    }
    static let contactEmail = "mail@4848948.xyz"

    /// 从 Info.plist 中读取主图标文件名并加载
    static var iconImage: UIImage? {
        guard let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let name = files.last else { return nil }
        return UIImage(named: name)
    }
}
