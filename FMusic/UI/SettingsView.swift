import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: DownloadManager
    @State private var editingFolder = false
    @State private var folderDraft = ""
    @State private var toast: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    PageTitle(title: "设置")
                        .padding(.top, 12)

                    brandCard

                    group("下载") {
                        settingRow(icon: "folder", title: "保存位置", value: "文件 / 敦伦调调 / \(settings.downloadFolder)") {
                            folderDraft = settings.downloadFolder
                            editingFolder = true
                        }
                        Divider().padding(.leading, 58)
                        pickerRow(icon: "textformat", title: "文件命名", selection: $settings.fileNameRule, options: FileNameRule.allCases) { $0.title }
                    }

                    group("歌曲信息", footer: "支持 MP3（ID3v2.3）与 FLAC（Vorbis Comment），写入标题、歌手、专辑、歌词与封面。") {
                        toggleRow(icon: "tag", title: "写入歌曲信息", detail: "下载后自动嵌入标签与封面", isOn: $settings.embedTags)
                        Divider().padding(.leading, 58)
                        toggleRow(icon: "text.quote", title: "同时保存歌词文件", detail: ".lrc，与歌曲同名", isOn: $settings.autoSaveLyric)
                        Divider().padding(.leading, 58)
                        toggleRow(icon: "photo", title: "同时保存专辑封面", detail: ".jpg，与歌曲同名", isOn: $settings.autoSaveCover)
                    }

                    group("播放", footer: "收藏列表播放时，已下载的歌曲优先播放本地文件，其余按此音质在线获取。") {
                        pickerRow(icon: "waveform", title: "在线播放音质", selection: $settings.playbackQuality, options: PlaybackQuality.allCases) { $0.title }
                        Divider().padding(.leading, 58)
                        pickerRow(icon: "repeat", title: "循环模式", selection: $settings.repeatMode, options: RepeatMode.allCases) { $0.title }
                    }

                    group("通知") {
                        toggleRow(icon: "bell", title: "下载完成提醒", detail: "通过系统通知告知下载结果", isOn: $settings.notifyOnComplete)
                    }

                    group("数据") {
                        actionRow(icon: "clock.arrow.circlepath", title: "清空搜索历史", destructive: false, disabled: settings.searchHistory.isEmpty) {
                            settings.clearSearchHistory()
                            toast = "已清空搜索历史"
                        }
                        Divider().padding(.leading, 58)
                        actionRow(icon: "trash", title: "删除所有下载记录（保留文件）", destructive: true, disabled: downloads.tasks.isEmpty) {
                            downloads.removeAll(deleteFiles: false)
                            toast = "已删除所有下载记录"
                        }
                    }

                    group("关于") {
                        NavigationLink { AboutView() } label: {
                            rowLabel(icon: "info.circle", title: "关于敦伦调调", value: "v\(AppInfo.version)")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.pagePadding)
                .padding(.bottom, 32)
            }
            .pageBackground()
            .toolbar(.hidden, for: .navigationBar)
            .alert("保存位置", isPresented: $editingFolder) {
                TextField("文件夹名称", text: $folderDraft)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let name = folderDraft.sanitizedFileName
                    settings.downloadFolder = name
                    toast = "已保存到：文件 / 敦伦调调 / \(name)"
                }
            } message: {
                Text("在 App 文档目录下的子文件夹名称，可在「文件」App 中访问。")
            }
            .toast($toast)
        }
    }

    // MARK: - 品牌卡

    private var brandCard: some View {
        HStack(spacing: 14) {
            if let icon = AppInfo.iconImage {
                Image(uiImage: icon)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("敦伦调调").font(Theme.display(20, .semibold)).foregroundStyle(Theme.ink)
                Text("版本 \(AppInfo.version) (\(AppInfo.build))").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Text("iOS")
                .font(Theme.mono(11, .bold))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Theme.accentSoft, in: Capsule())
                .foregroundStyle(Theme.accentInk)
        }
        .card(padding: 16)
    }

    // MARK: - 构件

    @ViewBuilder
    private func group<Content: View>(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: title)
            VStack(spacing: 0) { content() }
                .card(padding: 0)
            if let footer {
                Text(footer).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
    }

    private func rowLabel(icon: String, title: String, value: String? = nil, detail: String? = nil) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.accentInk)
                .frame(width: 32, height: 32)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if let value {
                Text(value).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func settingRow(icon: String, title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            rowLabel(icon: icon, title: title, value: value)
        }
        .buttonStyle(.plain)
    }

    private func toggleRow(icon: String, title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.accentInk)
                .frame(width: 32, height: 32)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().tint(Theme.accentInk)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func pickerRow<T: Hashable & Identifiable>(icon: String, title: String, selection: Binding<T>, options: [T], label: @escaping (T) -> String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.accentInk)
                .frame(width: 32, height: 32)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
            Spacer()
            Menu {
                Picker(title, selection: selection) {
                    ForEach(options) { option in
                        Text(label(option)).tag(option)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(label(selection.wrappedValue)).font(.footnote.weight(.medium))
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold))
                }
                .foregroundStyle(Theme.accentInk)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Theme.fill, in: Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func actionRow(icon: String, title: String, destructive: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(destructive ? Theme.danger : Theme.accentInk)
                    .frame(width: 32, height: 32)
                    .background((destructive ? Theme.danger : Theme.accentInk).opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(destructive ? Theme.danger : Theme.ink)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var toast: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 14) {
                    if let icon = AppInfo.iconImage {
                        Image(uiImage: icon)
                            .resizable()
                            .frame(width: 104, height: 104)
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .shadow(color: Theme.ink.opacity(0.15), radius: 18, y: 8)
                    }
                    Text("敦伦调调").font(Theme.display(26)).foregroundStyle(Theme.ink)
                    Text("版本 \(AppInfo.version) (\(AppInfo.build))")
                        .font(Theme.mono(13))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 24)

                VStack(spacing: 0) {
                    Button {
                        UIPasteboard.general.string = AppInfo.contactEmail
                        toast = "已复制邮箱"
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "envelope")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Theme.accentInk)
                                .frame(width: 32, height: 32)
                                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("联系邮箱").font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                                Text(AppInfo.contactEmail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "doc.on.doc").font(.footnote).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .card(padding: 0)

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "说明")
                    Text("本项目为 Android 版 FMusic 1.0.10 的 iOS 移植，音乐数据来自酷我音乐公开接口，仅供学习交流使用，请勿用于商业目的。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card()
                }
            }
            .padding(.horizontal, Theme.pagePadding)
            .padding(.bottom, 32)
        }
        .pageBackground()
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toast($toast)
    }
}
