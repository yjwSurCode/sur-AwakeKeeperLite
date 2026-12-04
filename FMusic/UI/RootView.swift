import SwiftUI

struct RootView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @State private var selection = 0
    @State private var globalToast: String?

    private var activeDownloadCount: Int {
        downloads.tasks.filter { $0.status == .downloading || $0.status == .queued }.count
    }

    init() {
        let tabBar = UITabBarAppearance()
        tabBar.configureWithDefaultBackground()
        UITabBar.appearance().scrollEdgeAppearance = tabBar
        UITabBar.appearance().standardAppearance = tabBar
    }

    var body: some View {
        TabView(selection: $selection) {
            SearchView()
                .withMiniPlayer()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(0)

            FavoritesView()
                .withMiniPlayer()
                .tabItem { Label("收藏", systemImage: "heart") }
                .tag(1)

            DownloadsView()
                .withMiniPlayer()
                .tabItem { Label("下载", systemImage: "arrow.down.circle") }
                .badge(activeDownloadCount)
                .tag(2)

            SettingsView()
                .withMiniPlayer()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .tint(Theme.accentInk)
        .onChange(of: player.errorMessage) { message in
            if let message {
                globalToast = message
                player.errorMessage = nil
            }
        }
        .onChange(of: player.infoMessage) { message in
            if let message {
                globalToast = message
                player.infoMessage = nil
            }
        }
        .toast($globalToast)
    }
}

private struct MiniPlayerInset: ViewModifier {
    @EnvironmentObject private var player: PlayerManager

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if player.nowPlaying != nil {
                    MiniPlayerBar()
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: player.nowPlaying != nil)
    }
}

extension View {
    /// 在 Tab 栏上方显示迷你播放条
    func withMiniPlayer() -> some View { modifier(MiniPlayerInset()) }
}

// MARK: - 迷你播放条

struct MiniPlayerBar: View {
    @EnvironmentObject private var player: PlayerManager
    @State private var showFullPlayer = false

    var body: some View {
        if let now = player.nowPlaying {
            HStack(spacing: 12) {
                CoverImage(url: now.music.coverURL, size: 46, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(now.music.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(player.isLoading ? "正在加载…" : (player.isPlaying ? (player.currentLyricText ?? "\(now.music.artist) · \(now.subtitle)") : "\(now.music.artist) · \(now.subtitle)"))
                        .font(.caption)
                        .foregroundStyle(player.isPlaying && player.currentLyricText != nil ? Theme.accentInk : .secondary)
                        .lineLimit(1)
                        .animation(.easeInOut(duration: 0.2), value: player.currentLyricText)
                }
                Spacer(minLength: 4)
                if player.isLoading {
                    ProgressView().tint(Theme.accentInk).frame(width: 40, height: 40)
                } else {
                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(IconButtonStyle(size: 40, filled: true))
                }
                if player.hasQueue {
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill")
                    }
                    .buttonStyle(IconButtonStyle(size: 40))
                }
                Button { player.stop() } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 40)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Theme.card)
                    .shadow(color: Theme.ink.opacity(0.12), radius: 18, y: 6)
            )
            .overlay(alignment: .bottom) {
                // 底部细进度条
                GeometryReader { proxy in
                    let ratio = player.duration > 0 ? min(player.currentTime / player.duration, 1) : 0
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: max(proxy.size.width * ratio, 0), height: 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 3)
                .padding(.horizontal, 18)
                .padding(.bottom, 4)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture { showFullPlayer = true }
            .sheet(isPresented: $showFullPlayer) {
                FullPlayerView()
                    .presentationDragIndicator(.hidden)
            }
        }
    }
}

// MARK: - 播放详情

struct FullPlayerView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var dragging = false
    @State private var dragValue: Double = 0
    @State private var toast: String?
    @State private var showLyrics = false

    var body: some View {
        if let now = player.nowPlaying {
            ZStack {
                BlurredCoverBackdrop(url: now.music.coverURL, intensity: 80)
                VStack(spacing: 0) {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.down")
                        }
                        .buttonStyle(IconButtonStyle(size: 36))
                        Spacer()
                        if player.hasQueue, let i = player.currentIndex {
                            Text("\(i + 1) / \(player.queue.count)")
                                .font(Theme.mono(13))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Theme.fill, in: Capsule())
                        }
                        Spacer()
                        Button {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showLyrics.toggle() }
                        } label: {
                            Image(systemName: "text.quote")
                                .foregroundStyle(showLyrics ? Color(light: 0x1B1A22, dark: 0x1B1A22) : Theme.ink)
                        }
                        .buttonStyle(IconButtonStyle(size: 36, filled: showLyrics))
                        .accessibilityLabel(showLyrics ? "显示封面" : "显示歌词")
                        FavoriteButton(music: now.music, size: .body)
                            .frame(width: 36, height: 36)
                            .background(Theme.fill, in: Circle())
                    }
                    .padding(.horizontal, Theme.pagePadding)
                    .padding(.top, 16)

                    // 封面 / 歌词 切换区域
                    ZStack {
                        if showLyrics {
                            LyricsPanel()
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        } else {
                            VStack(spacing: 0) {
                                Spacer(minLength: 12)
                                CoverImage(url: now.music.coverURL, size: 280, cornerRadius: 28)
                                    .shadow(color: Theme.ink.opacity(0.25), radius: 30, y: 16)
                                Spacer(minLength: 12)
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showLyrics.toggle() }
                    }

                    VStack(spacing: 6) {
                        Text(now.music.title)
                            .font(Theme.display(showLyrics ? 20 : 26))
                            .foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.center)
                            .lineLimit(showLyrics ? 1 : 2)
                        Text(now.music.artist)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.secondary)
                        if !showLyrics {
                            Text(now.subtitle)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                            currentLyricStrip
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 8)

                    VStack(spacing: 6) {
                        Slider(
                            value: Binding(
                                get: { dragging ? dragValue : player.currentTime },
                                set: { dragValue = $0 }
                            ),
                            in: 0...max(player.duration, 1),
                            onEditingChanged: { editing in
                                dragging = editing
                                if !editing { player.seek(to: dragValue) }
                            }
                        )
                        .tint(Theme.accent)
                        HStack {
                            Text(timeText(dragging ? dragValue : player.currentTime))
                            Spacer()
                            Text(timeText(player.duration))
                        }
                        .font(Theme.mono(12))
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 28)

                    HStack(spacing: 22) {
                        Button { player.cycleRepeatMode() } label: {
                            Image(systemName: settings.repeatMode.icon)
                                .foregroundStyle(settings.repeatMode == .off ? Color.secondary : Theme.accentInk)
                        }
                        .buttonStyle(IconButtonStyle(size: 44))

                        Button {
                            if player.hasQueue { player.previous() } else { player.seek(to: max(player.currentTime - 15, 0)) }
                        } label: {
                            Image(systemName: player.hasQueue ? "backward.fill" : "gobackward.15")
                        }
                        .buttonStyle(IconButtonStyle(size: 52))

                        Button { player.togglePlayPause() } label: {
                            if player.isLoading {
                                ProgressView().tint(Color(light: 0x1B1A22, dark: 0x1B1A22))
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            }
                        }
                        .buttonStyle(IconButtonStyle(size: 76, filled: true))
                        .shadow(color: Theme.accent.opacity(0.4), radius: 16, y: 8)

                        Button {
                            if player.hasQueue { player.next() } else { player.seek(to: min(player.currentTime + 15, player.duration)) }
                        } label: {
                            Image(systemName: player.hasQueue ? "forward.fill" : "goforward.15")
                        }
                        .buttonStyle(IconButtonStyle(size: 52))

                        Button { player.stop(); dismiss() } label: {
                            Image(systemName: "stop.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(IconButtonStyle(size: 44))
                    }
                    .padding(.top, 24)

                    Text(settings.repeatMode.title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 14)

                    Spacer(minLength: 24)
                }
            }
            .onChange(of: player.infoMessage) { message in
                if let message { toast = message }
            }
            .onChange(of: player.errorMessage) { message in
                if let message { toast = message }
            }
            .toast($toast)
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }

    /// 封面模式下标题下方的一行当前歌词
    @ViewBuilder
    private var currentLyricStrip: some View {
        Group {
            if player.lyricLoading {
                Text("歌词加载中…")
            } else if let line = player.currentLyricText {
                Text(line)
                    .id(line)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if player.lyricLines.isEmpty {
                Text("暂无歌词")
            } else {
                Text("♪")
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Theme.accentInk)
        .lineLimit(1)
        .frame(height: 22)
        .padding(.top, 4)
        .animation(.easeInOut(duration: 0.25), value: player.currentLyricText)
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - 歌词面板

struct LyricsPanel: View {
    @EnvironmentObject private var player: PlayerManager
    @State private var userScrolling = false
    @State private var resumeTask: Task<Void, Never>?

    var body: some View {
        Group {
            if player.lyricLoading {
                VStack(spacing: 12) {
                    ProgressView().tint(Theme.accentInk)
                    Text("歌词加载中…").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if player.lyricLines.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(Theme.accentInk.opacity(0.6))
                    Text("暂无歌词").font(.subheadline).foregroundStyle(.secondary)
                    Text("点击返回封面").font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                lyricsScroll
            }
        }
    }

    private var lyricsScroll: some View {
        GeometryReader { proxy in
            let current = player.currentLyricIndex
            ScrollViewReader { reader in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .center, spacing: 0) {
                        Color.clear.frame(height: proxy.size.height * 0.38)
                        ForEach(Array(player.lyricLines.enumerated()), id: \.element.id) { index, line in
                            let isCurrent = index == current
                            let distance = current.map { abs($0 - index) } ?? 3
                            Text(line.text)
                                .font(isCurrent ? Theme.display(22, .bold) : .system(size: 17, weight: .medium))
                                .foregroundStyle(isCurrent ? Theme.ink : Theme.ink.opacity(distance == 1 ? 0.5 : 0.3))
                                .multilineTextAlignment(.center)
                                .lineSpacing(4)
                                .padding(.horizontal, 28)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity)
                                .scaleEffect(isCurrent ? 1 : 0.96)
                                .blur(radius: isCurrent || distance <= 2 ? 0 : 0.6)
                                .id(index)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    player.seek(to: line.time)
                                    if !player.isPlaying { player.togglePlayPause() }
                                }
                        }
                        Color.clear.frame(height: proxy.size.height * 0.45)
                    }
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.12),
                            .init(color: .black, location: 0.82),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .simultaneousGesture(
                    DragGesture().onChanged { _ in
                        userScrolling = true
                        resumeTask?.cancel()
                        resumeTask = Task {
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                            guard !Task.isCancelled else { return }
                            userScrolling = false
                            if let current { withAnimation(.easeInOut(duration: 0.4)) { reader.scrollTo(current, anchor: .center) } }
                        }
                    }
                )
                .onChange(of: current) { newValue in
                    guard let newValue, !userScrolling else { return }
                    withAnimation(.easeInOut(duration: 0.4)) { reader.scrollTo(newValue, anchor: .center) }
                }
                .onAppear {
                    if let current { reader.scrollTo(current, anchor: .center) }
                }
            }
        }
    }
}

// MARK: - 通用组件

struct CoverImage: View {
    let url: String
    var size: CGFloat = 56
    var cornerRadius: CGFloat = 12

    var body: some View {
        Group {
            if let u = URL(string: url), !url.isEmpty {
                AsyncImage(url: u) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure:
                        placeholder
                    default:
                        ZStack { Theme.fill; ProgressView().controlSize(.mini).tint(.secondary) }
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Theme.ink.opacity(0.06), lineWidth: 0.5)
        )
    }

    private var placeholder: some View {
        ZStack {
            Theme.accentSoft
            Image(systemName: "music.note")
                .font(.system(size: size * 0.38, weight: .medium))
                .foregroundStyle(Theme.accentInk.opacity(0.7))
        }
    }
}

/// 简易 Toast
struct ToastModifier: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message {
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(light: 0xFFFFFF, dark: 0x1B1A22))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(Color(light: 0x1B1A22, dark: 0xF5F2FA), in: Capsule())
                    .shadow(color: Theme.ink.opacity(0.2), radius: 12, y: 6)
                    .padding(.bottom, 96)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: message) {
                        try? await Task.sleep(nanoseconds: 2_200_000_000)
                        withAnimation { self.message = nil }
                    }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: message)
    }
}

extension View {
    func toast(_ message: Binding<String?>) -> some View {
        modifier(ToastModifier(message: message))
    }
}
