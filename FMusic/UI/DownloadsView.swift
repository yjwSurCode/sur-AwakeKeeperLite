import SwiftUI
import UIKit

struct DownloadsView: View {
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var settings: AppSettings

    @State private var filter: Filter = .all
    @State private var confirmDeleteAll = false
    @State private var infoTask: DownloadTask?
    @State private var shareItem: ShareItem?
    @State private var toast: String?

    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case active = "进行中"
        case done = "已完成"
        var id: String { rawValue }
    }

    private var filtered: [DownloadTask] {
        switch filter {
        case .all: return downloads.tasks
        case .active: return downloads.tasks.filter { $0.status != .completed }
        case .done: return downloads.tasks.filter { $0.status == .completed }
        }
    }

    private var activeCount: Int { downloads.tasks.filter { $0.status != .completed }.count }
    private var doneCount: Int { downloads.tasks.filter { $0.status == .completed }.count }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if downloads.tasks.isEmpty {
                    EmptyState(
                        icon: "arrow.down.to.line",
                        title: "暂无下载任务",
                        message: "在搜索结果中选择歌曲与音质后开始下载，文件会保存到「文件」App"
                    )
                } else {
                    filterBar
                    taskList
                }
            }
            .pageBackground()
            .toolbar(.hidden, for: .navigationBar)
            .confirmationDialog("删除所有下载任务？", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("仅删除任务记录") { downloads.removeAll(deleteFiles: false) }
                Button("删除任务和文件", role: .destructive) { downloads.removeAll(deleteFiles: true) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("共 \(downloads.tasks.count) 个任务")
            }
            .alert("文件信息", isPresented: Binding(get: { infoTask != nil }, set: { if !$0 { infoTask = nil } })) {
                Button("关闭", role: .cancel) {}
            } message: {
                if let t = infoTask { Text(fileInfoText(t)) }
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
            .onChange(of: downloads.lastMessage) { message in
                if let message { toast = message; downloads.lastMessage = nil }
            }
            .toast($toast)
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            PageTitle(title: "下载", subtitle: downloads.tasks.isEmpty ? nil : "\(doneCount) 已完成 · \(activeCount) 进行中")
            Menu {
                Button { openInFiles() } label: { Label("在「文件」中查看", systemImage: "folder") }
                Button(role: .destructive) { confirmDeleteAll = true } label: {
                    Label("删除所有任务", systemImage: "trash")
                }
                .disabled(downloads.tasks.isEmpty)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 34, height: 34)
                    .background(Theme.fill, in: Circle())
            }
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(Filter.allCases) { f in
                let selected = filter == f
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { filter = f }
                } label: {
                    Text(f.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? Color(light: 0x1B1A22, dark: 0x1B1A22) : Theme.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(selected ? Theme.accent : Theme.fill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.bottom, 10)
    }

    private var taskList: some View {
        List {
            ForEach(filtered) { task in
                DownloadRow(task: task)
                    .contentShape(Rectangle())
                    .onTapGesture { primaryAction(task) }
                    .listRowInsets(EdgeInsets(top: 5, leading: Theme.pagePadding, bottom: 5, trailing: Theme.pagePadding))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            downloads.remove(task.id, deleteFile: true)
                        } label: { Label("删除文件", systemImage: "trash") }
                        Button {
                            downloads.remove(task.id, deleteFile: false)
                        } label: { Label("删除任务", systemImage: "xmark.bin") }
                        .tint(.gray)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        leadingAction(task)
                    }
                    .contextMenu { contextMenu(task) }
            }
            if filtered.isEmpty {
                Text("没有符合条件的任务")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    // MARK: - 操作

    private func primaryAction(_ task: DownloadTask) {
        switch task.status {
        case .completed:
            playLocal(task)
        case .downloading, .queued:
            downloads.pause(task.id)
        case .paused:
            downloads.resume(task.id)
        case .failed, .cancelled:
            downloads.retry(task.id)
        }
    }

    @ViewBuilder
    private func leadingAction(_ task: DownloadTask) -> some View {
        switch task.status {
        case .downloading, .queued:
            Button { downloads.pause(task.id) } label: { Label("暂停", systemImage: "pause") }.tint(.orange)
        case .paused:
            Button { downloads.resume(task.id) } label: { Label("继续", systemImage: "play") }.tint(Theme.success)
        case .failed, .cancelled:
            Button { downloads.retry(task.id) } label: { Label("重新下载", systemImage: "arrow.clockwise") }.tint(.blue)
        case .completed:
            Button { playLocal(task) } label: { Label("播放", systemImage: "play") }.tint(Theme.success)
        }
    }

    @ViewBuilder
    private func contextMenu(_ task: DownloadTask) -> some View {
        if task.status == .completed {
            if task.kind == .audio {
                Button { playLocal(task) } label: { Label("播放", systemImage: "play.fill") }
            }
            Button { share(task) } label: { Label("分享 / 用其他应用打开", systemImage: "square.and.arrow.up") }
            Button { infoTask = task } label: { Label("文件信息", systemImage: "info.circle") }
            Divider()
            Button(role: .destructive) { downloads.deleteFile(task.id) } label: { Label("删除文件", systemImage: "trash") }
        }
        Button(role: .destructive) { downloads.remove(task.id, deleteFile: false) } label: {
            Label("删除任务", systemImage: "xmark.bin")
        }
    }

    private func playLocal(_ task: DownloadTask) {
        guard task.kind == .audio else {
            share(task)
            return
        }
        guard let url = task.localURL, task.fileExists else {
            toast = "文件不存在，可能已被移动或删除"
            return
        }
        player.play(music: task.music, subtitle: task.detailLine, url: url)
    }

    private func share(_ task: DownloadTask) {
        guard let url = task.localURL, task.fileExists else {
            toast = "文件不存在，可能已被移动或删除"
            return
        }
        shareItem = ShareItem(url: url)
    }

    private func openInFiles() {
        let dir = settings.downloadDirectory
        var comps = URLComponents(url: dir, resolvingAgainstBaseURL: false)
        comps?.scheme = "shareddocuments"
        if let url = comps?.url, UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        } else {
            toast = "已保存到：文件 App → 我的 iPhone → 敦伦调调 → \(settings.downloadFolder)"
        }
    }

    private func fileInfoText(_ task: DownloadTask) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var text = "文件名：\(task.fileName)"
        text += "\n文件大小：\(task.sizeText)"
        text += "\n文件路径：\(task.relativePath.map { "Documents/" + $0 } ?? "--")"
        if let finished = task.finishedAt { text += "\n下载时间：\(formatter.string(from: finished))" }
        if let info = task.info { text += "\n音质：\(info.subtitle)" }
        return text
    }
}

struct DownloadRow: View {
    let task: DownloadTask

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: task.music.coverURL, size: 54, cornerRadius: 12)
            VStack(alignment: .leading, spacing: 5) {
                Text(task.music.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(task.music.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    Chip(text: kindLabel, tint: .secondary, background: Theme.fill)
                }
                if task.status == .downloading || task.status == .paused {
                    ProgressView(value: task.progress)
                        .tint(task.status == .paused ? Color.secondary : Theme.accent)
                        .padding(.top, 2)
                }
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(statusLine).font(.caption).foregroundStyle(statusColor).lineLimit(1)
                    Spacer()
                    Text(sizeLine).font(Theme.mono(11)).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            statusIcon
        }
        .card(padding: 12)
    }

    private var kindLabel: String {
        switch task.kind {
        case .audio: return "\(task.info?.qualityName ?? "") \(task.fileExtension.uppercased())".trimmingCharacters(in: .whitespaces)
        case .lyric: return "歌词 LRC"
        case .cover: return "封面 JPG"
        }
    }

    private var sizeLine: String {
        if task.status == .completed { return task.sizeText }
        if task.totalBytes > 0 {
            return "\(ByteCountFormatter.string(fromByteCount: task.receivedBytes, countStyle: .file)) / \(task.sizeText)"
        }
        return task.info?.size.uppercased() ?? ""
    }

    private var statusLine: String {
        switch task.status {
        case .downloading: return "正在下载 \(Int(task.progress * 100))%"
        case .completed: return task.fileExists ? "已完成" : "文件已被移动或删除"
        case .failed: return task.errorMessage ?? "下载失败"
        default: return task.status.title
        }
    }

    private var statusColor: Color {
        switch task.status {
        case .completed: return task.fileExists ? Theme.success : Theme.danger
        case .failed: return Theme.danger
        case .downloading: return Theme.accentInk
        default: return .secondary
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch task.status {
        case .downloading, .queued:
            Image(systemName: "pause.fill")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Theme.ink)
                .frame(width: 34, height: 34)
                .background(Theme.fill, in: Circle())
        case .paused:
            Image(systemName: "play.fill")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Color(light: 0x1B1A22, dark: 0x1B1A22))
                .frame(width: 34, height: 34)
                .background(Theme.accent, in: Circle())
        case .completed:
            Image(systemName: task.kind == .audio ? "play.fill" : "doc.fill")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Theme.success)
                .frame(width: 34, height: 34)
                .background(Theme.success.opacity(0.14), in: Circle())
        case .failed, .cancelled:
            Image(systemName: "arrow.clockwise")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Theme.ink)
                .frame(width: 34, height: 34)
                .background(Theme.fill, in: Circle())
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
