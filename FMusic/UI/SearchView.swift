import SwiftUI

@MainActor
final class SearchViewModel: ObservableObject {
    @Published var keyword = ""
    @Published var suggestions: [String] = []
    @Published var results: [MusicItem] = []
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var errorMessage: String?
    @Published var hasSearched = false

    private var page = 1
    private var reachedEnd = false
    private var currentKeyword = ""
    private var suggestionTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private let pageSize = 30

    func updateSuggestions() {
        suggestionTask?.cancel()
        let text = keyword.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text != currentKeyword else {
            suggestions = []
            return
        }
        suggestionTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let list = (try? await KuwoAPI.shared.searchKey(text)) ?? []
            guard !Task.isCancelled else { return }
            suggestions = list
        }
    }

    func search(_ text: String? = nil) {
        let word = (text ?? keyword).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        keyword = word
        suggestions = []
        suggestionTask?.cancel()
        searchTask?.cancel()
        currentKeyword = word
        page = 1
        reachedEnd = false
        results = []
        errorMessage = nil
        isLoading = true
        hasSearched = true
        AppSettings.shared.addSearchHistory(word)
        searchTask = Task {
            do {
                let list = try await KuwoAPI.shared.searchMusic(word, page: 1, pageSize: pageSize)
                guard !Task.isCancelled else { return }
                results = list
                reachedEnd = list.count < pageSize
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    func loadMoreIfNeeded(current item: MusicItem) {
        guard !isLoading, !isLoadingMore, !reachedEnd,
              let index = results.firstIndex(of: item),
              index >= results.count - 5 else { return }
        isLoadingMore = true
        let nextPage = page + 1
        let word = currentKeyword
        Task {
            defer { isLoadingMore = false }
            do {
                let list = try await KuwoAPI.shared.searchMusic(word, page: nextPage, pageSize: pageSize)
                guard word == currentKeyword else { return }
                let existing = Set(results.map(\.id))
                results.append(contentsOf: list.filter { !existing.contains($0.id) })
                page = nextPage
                reachedEnd = list.count < pageSize
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func clear() {
        searchTask?.cancel()
        suggestionTask?.cancel()
        keyword = ""
        suggestions = []
        results = []
        hasSearched = false
        errorMessage = nil
        isLoading = false
        currentKeyword = ""
    }
}

struct SearchView: View {
    @StateObject private var model = SearchViewModel()
    @EnvironmentObject private var settings: AppSettings
    @State private var selectedMusic: MusicItem?
    @State private var toast: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                content
            }
            .pageBackground()
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: model.keyword) { _ in
                if model.keyword.isEmpty { model.clear() } else { model.updateSuggestions() }
            }
            .sheet(item: $selectedMusic) { music in
                MusicDetailView(music: music, toast: $toast)
                    .presentationDetents([.large])
            }
            .toast($toast)
        }
    }

    // MARK: - 头部（品牌 + 搜索框）

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !searchFocused && !model.hasSearched {
                HStack(alignment: .center, spacing: 12) {
                    if let icon = AppInfo.iconImage {
                        Image(uiImage: icon)
                            .resizable()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("敦伦调调").font(Theme.display(28)).foregroundStyle(Theme.ink)
                        Text("搜索 · 试听 · 高品质下载").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(searchFocused ? Theme.accentInk : .secondary)
                    TextField("搜索歌曲、歌手、专辑", text: $model.keyword)
                        .font(.body)
                        .foregroundStyle(Theme.ink)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit { model.search(); searchFocused = false }
                    if !model.keyword.isEmpty {
                        Button {
                            model.clear()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                        .strokeBorder(searchFocused ? Theme.accent : Theme.separator, lineWidth: searchFocused ? 1.5 : 0.5)
                )
                .shadow(color: Theme.ink.opacity(searchFocused ? 0.08 : 0.03), radius: 10, y: 4)

                if searchFocused || model.hasSearched {
                    Button(searchFocused ? "取消" : "清除") {
                        if searchFocused {
                            searchFocused = false
                            if !model.hasSearched { model.clear() }
                        } else {
                            model.clear()
                        }
                    }
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.accentInk)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: searchFocused)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: model.hasSearched)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if !model.suggestions.isEmpty {
            suggestionList
        } else if model.hasSearched {
            resultList
        } else {
            homeView
        }
    }

    private var suggestionList: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(model.suggestions, id: \.self) { word in
                    Button {
                        model.search(word)
                        searchFocused = false
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "magnifyingglass").font(.footnote).foregroundStyle(.tertiary)
                            Text(word).foregroundStyle(Theme.ink)
                            Spacer()
                            Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                    }
                    .buttonStyle(.plain)
                    if word != model.suggestions.last {
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .card(padding: 0)
            .padding(.horizontal, Theme.pagePadding)
            .padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var homeView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !settings.searchHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            SectionLabel(text: "最近搜索")
                            Button("清空") { settings.clearSearchHistory() }
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Theme.accentInk)
                        }
                        FlowLayout(spacing: 8) {
                            ForEach(settings.searchHistory, id: \.self) { word in
                                Button { model.search(word) } label: {
                                    Text(word)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(Theme.ink)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(Theme.card, in: Capsule())
                                        .overlay(Capsule().strokeBorder(Theme.separator, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) { settings.removeSearchHistory(word) } label: {
                                        Label("删除「\(word)」", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    SectionLabel(text: "使用指南")
                    VStack(spacing: 0) {
                        guideRow(icon: "magnifyingglass", title: "搜索歌曲", detail: "支持歌名、歌手、专辑，输入时自动联想")
                        Divider().padding(.leading, 60)
                        guideRow(icon: "waveform", title: "选择音质", detail: "标准 / 超高 / 无损 FLAC，可先试听再下载")
                        Divider().padding(.leading, 60)
                        guideRow(icon: "heart", title: "收藏与循环播放", detail: "收藏后在「收藏」页一键播放全部")
                        Divider().padding(.leading, 60)
                        guideRow(icon: "folder", title: "文件随时可用", detail: "下载内容保存在「文件」App，可分享到其他播放器")
                    }
                    .card(padding: 0)
                }
            }
            .padding(.horizontal, Theme.pagePadding)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func guideRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.accentInk)
                .frame(width: 34, height: 34)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var resultList: some View {
        if model.isLoading {
            VStack(spacing: 14) {
                ProgressView().tint(Theme.accentInk).controlSize(.large)
                Text("正在搜索…").font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.errorMessage, model.results.isEmpty {
            EmptyState(icon: "wifi.exclamationmark", title: "搜索失败", message: error, actionTitle: "重试") {
                model.search()
            }
        } else if model.results.isEmpty {
            EmptyState(icon: "music.note.list", title: "没有找到相关歌曲", message: "换个关键词试试，或检查歌名是否正确")
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    HStack {
                        SectionLabel(text: "搜索结果", trailing: "\(model.results.count) 首")
                    }
                    .padding(.bottom, 2)
                    ForEach(model.results) { item in
                        SearchResultRow(item: item)
                            .contentShape(Rectangle())
                            .onTapGesture { selectedMusic = item }
                            .onAppear { model.loadMoreIfNeeded(current: item) }
                    }
                    if model.isLoadingMore {
                        ProgressView().tint(Theme.accentInk).padding()
                    }
                }
                .padding(.horizontal, Theme.pagePadding)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
        }
    }
}

struct SearchResultRow: View {
    let item: MusicItem
    @EnvironmentObject private var favorites: FavoritesStore

    private var best: MusicInfo? {
        item.infos.max(by: { $0.bitrate < $1.bitrate })
    }

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: item.coverURL, size: 58, cornerRadius: 12)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text([item.artist, item.album].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if let best {
                        Chip(text: best.qualityName)
                        Chip(text: best.format.uppercased(), tint: .secondary, background: Theme.fill)
                    }
                    Text(item.durationText).font(Theme.mono(11)).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 4)
            FavoriteButton(music: item)
        }
        .card(padding: 12)
    }
}

/// 收藏切换按钮
struct FavoriteButton: View {
    let music: MusicItem
    var size: Font = .title3
    @EnvironmentObject private var favorites: FavoritesStore

    var body: some View {
        let liked = favorites.contains(music)
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) {
                _ = favorites.toggle(music)
            }
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(size)
                .foregroundStyle(liked ? Theme.favorite : Color.secondary)
                .scaleEffect(liked ? 1.12 : 1.0)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(liked ? "取消收藏" : "收藏")
    }
}

/// 简单的流式布局（用于历史记录标签）
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
