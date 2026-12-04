import Foundation
import Combine

/// 收藏列表，持久化为 JSON。
@MainActor
final class FavoritesStore: ObservableObject {
    static let shared = FavoritesStore()

    struct Entry: Codable, Identifiable, Hashable {
        var music: MusicItem
        var addedAt: Date = Date()
        var id: String { music.id }
    }

    @Published private(set) var entries: [Entry] = []

    private static var storeURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("favorites.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.storeURL),
           let list = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = list
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: Self.storeURL, options: .atomic)
    }

    var musics: [MusicItem] { entries.map(\.music) }

    func contains(_ music: MusicItem) -> Bool {
        entries.contains { $0.music.id == music.id }
    }

    /// 切换收藏状态，返回切换后是否已收藏
    @discardableResult
    func toggle(_ music: MusicItem) -> Bool {
        if let index = entries.firstIndex(where: { $0.music.id == music.id }) {
            entries.remove(at: index)
            save()
            return false
        }
        entries.insert(Entry(music: music), at: 0)
        save()
        return true
    }

    func remove(_ music: MusicItem) {
        entries.removeAll { $0.music.id == music.id }
        save()
    }

    func remove(atOffsets offsets: IndexSet) {
        entries.remove(atOffsets: offsets)
        save()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        entries.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func removeAll() {
        entries.removeAll()
        save()
    }
}
