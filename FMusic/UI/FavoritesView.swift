import SwiftUI

struct FavoritesView: View {
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var settings: AppSettings

    @State private var selectedMusic: MusicItem?
    @State private var confirmClear = false
    @State private var editMode: EditMode = .inactive
    @State private var toast: String?

    private var isPlayingFromFavorites: Bool {
        guard !favorites.entries.isEmpty, !player.queue.isEmpty else { return false }
        return player.queue.map(\.id) == favorites.musics.map(\.id)
    }

    var body: some View {
        NavigationStack {
            Group {
                if favorites.entries.isEmpty {
                    VStack(spacing: 0) {
                        PageTitle(title: "收藏")
                            .padding(.horizontal, Theme.pagePadding)
                            .padding(.top, 12)
                        EmptyState(
                            icon: "heart",
                            title: "还没有收藏",
                            message: "在搜索结果中点击 ♡ 收藏歌曲，之后就能在这里一键循环播放"
                        )
                    }
                } else {
                    list
                }
            }
            .pageBackground()
            .toolbar(.hidden, for: .navigationBar)
            .environment(\.editMode, $editMode)
            .confirmationDialog("确认清空收藏？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空全部收藏", role: .destructive) { favorites.removeAll(); player.updateQueue([]) }
                Button("取消", role: .cancel) {}
            }
            .sheet(item: $selectedMusic) { music in
                MusicDetailView(music: music, toast: $toast)
                    .presentationDetents([.large])
            }
            .toast($toast)
        }
    }

    // MARK: - 列表

    private var list: some View {
        List {
            Group {
                header
                heroCard
            }
            .listRowInsets(EdgeInsets(top: 0, leading: Theme.pagePadding, bottom: 14, trailing: Theme.pagePadding))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            Section {
                ForEach(Array(favorites.entries.enumerated()), id: \.element.id) { index, entry in
                    FavoriteRow(
                        index: index,
                        music: entry.music,
                        isCurrent: player.currentMusic?.id == entry.music.id && player.nowPlaying != nil,
                        isPlaying: player.isPlaying,
                        isDownloaded: isDownloaded(entry.music)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { play(from: index) }
                    .listRowInsets(EdgeInsets(top: 5, leading: Theme.pagePadding, bottom: 5, trailing: Theme.pagePadding))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            favorites.remove(entry.music)
                            syncQueue()
                        } label: { Label("取消收藏", systemImage: "heart.slash") }
                    }
                    .swipeActions(edge: .leading) {
                        Button { selectedMusic = entry.music } label: {
                            Label("下载", systemImage: "arrow.down.circle")
                        }
                        .tint(Theme.accentInk)
                    }
                    .contextMenu {
                        Button { play(from: index) } label: { Label("从这里开始播放", systemImage: "play.fill") }
                        Button { selectedMusic = entry.music } label: { Label("查看 / 下载", systemImage: "arrow.down.circle") }
                        Divider()
                        Button(role: .destructive) {
                            favorites.remove(entry.music)
                            syncQueue()
                        } label: { Label("取消收藏", systemImage: "heart.slash") }
                    }
                }
                .onDelete { offsets in
                    favorites.remove(atOffsets: offsets)
                    syncQueue()
                }
                .onMove { source, destination in
                    favorites.move(fromOffsets: source, toOffset: destination)
                    syncQueue()
                }
            } header: {
                SectionLabel(text: "歌曲列表", trailing: editMode.isEditing ? "拖动排序" : nil)
                    .padding(.horizontal, Theme.pagePadding)
                    .padding(.bottom, 4)
                    .textCase(nil)
            }
            .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            PageTitle(title: "收藏")
            Button(editMode.isEditing ? "完成" : "编辑") {
                withAnimation { editMode = editMode.isEditing ? .inactive : .active }
            }
            .font(.body.weight(.medium))
            .foregroundStyle(Theme.accentInk)
            Menu {
                Picker("循环模式", selection: Binding(get: { settings.repeatMode }, set: { player.repeatMode = $0 })) {
                    ForEach(RepeatMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.icon).tag(mode)
                    }
                }
                Divider()
                Button(role: .destructive) { confirmClear = true } label: {
                    Label("清空收藏", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 34, height: 34)
                    .background(Theme.fill, in: Circle())
            }
        }
        .padding(.top, 12)
    }

    /// 顶部播放卡片：封面拼贴 + 播放全部
    private var heroCard: some View {
        let covers = Array(favorites.musics.prefix(4))
        return HStack(spacing: 16) {
            ZStack {
                ForEach(Array(covers.enumerated()), id: \.element.id) { i, m in
                    CoverImage(url: m.coverURL, size: 64, cornerRadius: 14)
                        .rotationEffect(.degrees(Double(i - 1) * 6))
                        .offset(x: CGFloat(i) * 10 - 15, y: CGFloat(i % 2) * 4)
                        .shadow(color: Theme.ink.opacity(0.15), radius: 8, y: 4)
                }
            }
            .frame(width: 100, height: 76)

            VStack(alignment: .leading, spacing: 4) {
                Text("我的收藏").font(Theme.display(18, .semibold)).foregroundStyle(Theme.ink)
                Text("\(favorites.entries.count) 首 · \(downloadedCount) 首已下载")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button {
                        if isPlayingFromFavorites, player.nowPlaying != nil {
                            player.togglePlayPause()
                        } else {
                            play(from: 0)
                        }
                    } label: {
                        Label(
                            isPlayingFromFavorites && player.isPlaying ? "暂停" : "播放全部",
                            systemImage: isPlayingFromFavorites && player.isPlaying ? "pause.fill" : "play.fill"
                        )
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))

                    Button { player.cycleRepeatMode() } label: {
                        Image(systemName: settings.repeatMode.icon)
                            .foregroundStyle(Theme.accentInk)
                    }
                    .buttonStyle(IconButtonStyle(size: 36))
                    .accessibilityLabel(settings.repeatMode.title)
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .card(padding: 16)
    }

    // MARK: - 操作

    private var downloadedCount: Int {
        favorites.musics.filter(isDownloaded).count
    }

    private func play(from index: Int) {
        player.playQueue(favorites.musics, startAt: index)
    }

    private func syncQueue() {
        if isPlayingFromFavorites || player.hasQueue {
            player.updateQueue(favorites.musics)
        }
    }

    private func isDownloaded(_ music: MusicItem) -> Bool {
        downloads.tasks.contains { $0.kind == .audio && $0.music.id == music.id && $0.status == .completed && $0.fileExists }
    }
}

struct FavoriteRow: View {
    let index: Int
    let music: MusicItem
    let isCurrent: Bool
    let isPlaying: Bool
    let isDownloaded: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                CoverImage(url: music.coverURL, size: 52, cornerRadius: 12)
                if isCurrent {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.ink.opacity(0.45))
                        .frame(width: 52, height: 52)
                    Image(systemName: isPlaying ? "waveform" : "pause.fill")
                        .foregroundStyle(Theme.accent)
                        .font(.title3.weight(.semibold))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(music.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isCurrent ? Theme.accentInk : Theme.ink)
                    .lineLimit(1)
                Text([music.artist, music.album].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 6) {
                Text(music.durationText).font(Theme.mono(12)).foregroundStyle(.tertiary)
                if isDownloaded {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.success)
                        .accessibilityLabel("已下载")
                }
            }
        }
        .card(padding: 10)
        .overlay(alignment: .leading) {
            if isCurrent {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.accent)
                    .frame(width: 3, height: 32)
                    .offset(x: -1)
            }
        }
    }
}
