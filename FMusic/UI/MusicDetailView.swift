import SwiftUI

struct MusicDetailView: View {
    let music: MusicItem
    @Binding var toast: String?

    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    @State private var lyric: Lyric?
    @State private var lyricLoading = true
    @State private var busyInfoID: String?
    @State private var showLyric = false

    private var sortedInfos: [MusicInfo] {
        music.infos.sorted { $0.bitrate > $1.bitrate }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 22) {
                    hero
                    qualitySection
                    extrasSection
                    lyricSection
                }
                .padding(.horizontal, Theme.pagePadding)
                .padding(.bottom, 32)
            }
            .background(alignment: .top) {
                BlurredCoverBackdrop(url: music.coverURL, intensity: 70)
                    .frame(height: 360)
                    .frame(maxHeight: .infinity, alignment: .top)
            }

            HStack {
                Button { dismiss() } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(IconButtonStyle(size: 36))
                Spacer()
                FavoriteButton(music: music, size: .body)
                    .frame(width: 36, height: 36)
                    .background(Theme.fill, in: Circle())
            }
            .padding(.horizontal, Theme.pagePadding)
            .padding(.top, 14)
        }
        .task {
            lyric = try? await KuwoAPI.shared.lyric(musicId: music.id)
            lyricLoading = false
        }
    }

    // MARK: - 头部

    private var hero: some View {
        VStack(spacing: 16) {
            CoverImage(url: music.coverURL, size: 168, cornerRadius: 24)
                .shadow(color: Theme.ink.opacity(0.22), radius: 24, y: 12)
                .padding(.top, 56)
            VStack(spacing: 6) {
                Text(music.title)
                    .font(Theme.display(24))
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(music.artist)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    if !music.album.isEmpty {
                        Chip(text: music.album, tint: .secondary, background: Theme.fill)
                    }
                    Chip(text: music.durationText, tint: .secondary, background: Theme.fill)
                    if let best = sortedInfos.first {
                        Chip(text: best.qualityName)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - 音质

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "选择音质下载", trailing: sortedInfos.isEmpty ? nil : "\(sortedInfos.count) 个音源")
            if sortedInfos.isEmpty {
                Text("暂无可用音源")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .card()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(sortedInfos.enumerated()), id: \.element.id) { index, info in
                        qualityRow(info, highlighted: index == 0)
                        if index < sortedInfos.count - 1 {
                            Divider().padding(.leading, 14)
                        }
                    }
                }
                .card(padding: 0)
            }
        }
    }

    private func qualityRow(_ info: MusicInfo, highlighted: Bool) -> some View {
        let existing = downloads.existingTask(music: music, info: info, kind: .audio)
        let isBusy = busyInfoID == info.id
        let completed = existing?.status == .completed && (existing?.fileExists ?? false)
        let isCurrent = player.nowPlaying?.music.id == music.id && player.nowPlaying?.subtitle == info.subtitle

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(info.qualityName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                    Chip(text: info.format.uppercased(), tint: highlighted ? Theme.accentInk : .secondary, background: highlighted ? Theme.accentSoft : Theme.fill)
                }
                HStack(spacing: 4) {
                    Text("\(info.bitrate) kbps").font(Theme.mono(12))
                    Text("·")
                    Text(info.size.uppercased()).font(Theme.mono(12))
                    if let existing, !completed {
                        Text("· \(statusText(existing))").font(.caption)
                    }
                }
                .foregroundStyle(.secondary)
            }
            Spacer()

            Button {
                Task { await player.preview(music: music, info: info) }
            } label: {
                Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(IconButtonStyle(size: 36))
            .disabled(player.isLoading)

            Button {
                busyInfoID = info.id
                Task {
                    toast = await downloads.enqueueAudio(music: music, info: info)
                    busyInfoID = nil
                }
            } label: {
                HStack(spacing: 5) {
                    if isBusy {
                        ProgressView().controlSize(.mini).tint(Color(light: 0x1B1A22, dark: 0x1B1A22))
                    } else {
                        Image(systemName: completed ? "checkmark" : "arrow.down")
                            .font(.footnote.weight(.bold))
                    }
                    Text(completed ? "已下载" : "下载")
                }
            }
            .buttonStyle(completed ? AnyButtonStyle(SecondaryButtonStyle(compact: true)) : AnyButtonStyle(PrimaryButtonStyle(compact: true)))
            .disabled(isBusy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - 歌词 / 封面

    private var extrasSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "附加内容")
            HStack(spacing: 10) {
                extraCard(
                    icon: "text.quote",
                    title: "歌词文件",
                    detail: "LRC 带时间轴",
                    disabled: !lyricLoading && (lyric?.rawLrc.isEmpty ?? true)
                ) {
                    toast = downloads.enqueueLyric(music: music)
                }
                extraCard(
                    icon: "photo",
                    title: "专辑封面",
                    detail: "500 × 500 JPG",
                    disabled: music.coverURL.isEmpty
                ) {
                    toast = downloads.enqueueCover(music: music)
                }
            }
        }
    }

    private func extraCard(icon: String, title: String, detail: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: icon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.accentInk)
                        .frame(width: 32, height: 32)
                        .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Spacer()
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : Theme.accentInk)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 14)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }

    private var lyricSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: "歌词")
                Button(showLyric ? "收起" : "展开") {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { showLyric.toggle() }
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.accentInk)
                .disabled(lyricLoading || (lyric?.plainText.isEmpty ?? true))
            }
            Group {
                if lyricLoading {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).tint(Theme.accentInk)
                        Text("正在加载歌词…").foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                } else if let text = lyric?.plainText, !text.isEmpty {
                    Text(showLyric ? text : text.split(separator: "\n").prefix(6).joined(separator: "\n"))
                        .font(.callout)
                        .lineSpacing(6)
                        .foregroundStyle(Theme.ink.opacity(0.85))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("暂无歌词").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }

    private func statusText(_ task: DownloadTask) -> String {
        switch task.status {
        case .downloading: return "下载中 \(Int(task.progress * 100))%"
        case .completed: return task.fileExists ? "已下载" : "文件已移除"
        default: return task.status.title
        }
    }
}

/// 允许在三目表达式中切换 ButtonStyle
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView

    init<S: ButtonStyle>(_ style: S) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        make(configuration)
    }
}
