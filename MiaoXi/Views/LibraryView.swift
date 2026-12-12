import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PickedVideoTransferable: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("picked_\(UUID().uuidString).mp4")
            if FileManager.default.fileExists(atPath: copy.path) {
                try? FileManager.default.removeItem(at: copy)
            }
            try FileManager.default.copyItem(at: received.file, to: copy)
            return Self(url: copy)
        }
    }
}

struct ToolTargetItem: Identifiable {
    let id = UUID()
    let title: String
    let fileURL: URL
}

struct LibraryView: View {
    @EnvironmentObject private var libraryStore: LibraryStore

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var activePlayerRecord: SavedMediaRecord?
    @State private var activeToolTarget: ToolTargetItem?
    @State private var toastText: String?
    @State private var filterKind: MediaKind? = nil
    @State private var confirmClearAll = false

    private var filteredRecords: [SavedMediaRecord] {
        guard let kind = filterKind else { return libraryStore.records }
        return libraryStore.records.filter { $0.kind == kind }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Theme.paper.ignoresSafeArea()

                VStack(spacing: 12) {
                    // 顶部：从系统相册直接导入视频进入离线工具箱
                    PhotosPicker(selection: $selectedPhotoItem, matching: .videos) {
                        HStack(spacing: 12) {
                            Image(systemName: "wand.and.stars")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.accent))

                            VStack(alignment: .leading, spacing: 2) {
                                Text("本地离线学习工具箱")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Theme.ink)
                                Text("点此从相册选视频，或点下方记录的「工具」：提取音频 / 截取 / 变速 / 镜像")
                                    .font(.caption)
                                    .foregroundStyle(Theme.inkMute)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(Theme.inkMute)
                        }
                        .padding(14)
                        .paperCard(cornerRadius: 16)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    // 分类过滤 + 实时空间透明度
                    HStack(spacing: 8) {
                        filterPill(title: "全部 (\(libraryStore.records.count))", kind: nil)
                        filterPill(title: "视频", kind: .video)
                        filterPill(title: "图集", kind: .image)
                        filterPill(title: "音频", kind: .audio)
                        Spacer()
                    }
                    .padding(.horizontal, 16)

                    // 沙盒存储透明度栏（随时一键清零，绝不暗中占空间）
                    HStack(spacing: 8) {
                        Image(systemName: libraryStore.diskUsageBytes == 0 ? "checkmark.shield.fill" : "internaldrive")
                            .font(.caption)
                            .foregroundStyle(libraryStore.diskUsageBytes == 0 ? Theme.brandGreen : Theme.inkMute)
                        Text("App 内部已用：\(libraryStore.formattedDiskUsage)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.inkMute)
                        Spacer()
                        if libraryStore.diskUsageBytes > 0 || !libraryStore.records.isEmpty {
                            Button("彻底清零") {
                                confirmClearAll = true
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                        } else {
                            Text("0 冗余缓存")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Theme.brandGreen)
                        }
                    }
                    .padding(.horizontal, 18)

                    if filteredRecords.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 38))
                                .foregroundStyle(Theme.brandGreen.opacity(0.75))
                            Text("App 内部干干净净（\(libraryStore.formattedDiskUsage)）")
                                .font(.headline)
                                .foregroundStyle(Theme.ink)
                            Text("视频和原图存入系统相册后已自动清除沙盒副本，绝不双倍占内存；\n纯音频或未存相册的文件才会收纳在这里。")
                                .font(.caption)
                                .foregroundStyle(Theme.inkMute)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                        }
                        Spacer()
                    } else {
                        List {
                            ForEach(filteredRecords) { record in
                                recordRow(record)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                    }
                }

                if let toast = toastText {
                    Text(toast)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.onInk)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Theme.ink))
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle("媒体库")
            .onChange(of: selectedPhotoItem) { newItem in
                guard let newItem else { return }
                Task {
                    if let transferred = try? await newItem.loadTransferable(type: PickedVideoTransferable.self) {
                        activeToolTarget = ToolTargetItem(title: "相册视频", fileURL: transferred.url)
                    } else {
                        showToast("读取相册视频失败，请重试")
                    }
                    selectedPhotoItem = nil
                }
            }
            .sheet(item: $activePlayerRecord) { rec in
                PlayerSheet(
                    title: rec.title,
                    urlString: libraryStore.fileURL(for: rec).path,
                    headers: [:],
                    isLocalFile: true
                )
            }
            .sheet(item: $activeToolTarget) { target in
                MediaToolSheet(title: target.title, sourceURL: target.fileURL)
            }
            .onAppear {
                libraryStore.recalculateDiskUsage()
            }
            .confirmationDialog("彻底清空 App 内部缓存与记录？", isPresented: $confirmClearAll, titleVisibility: .visible) {
                Button("全部彻底清零", role: .destructive) {
                    libraryStore.clearAllFiles()
                    showToast("已彻底清空，App 内部占用 0 KB")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会彻底删除 App 内部保存的所有副本、临时文件与历史记录，绝不影响你 iPhone 系统相册里的视频和图片。")
            }
        }
    }

    private func filterPill(title: String, kind: MediaKind?) -> some View {
        let active = filterKind == kind
        return Button {
            filterKind = kind
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? Theme.onInk : Theme.inkMute)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? Theme.ink : Theme.surfaceMuted))
        }
    }

    private func recordRow(_ record: SavedMediaRecord) -> some View {
        let fileURL = libraryStore.fileURL(for: record)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: iconName(for: record.kind))
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(record.platform.badgeColor))

                VStack(alignment: .leading, spacing: 3) {
                    Text(record.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text(record.platform.shortTag)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                        Text("·")
                        Text(record.quality.isEmpty ? "原画" : record.quality)
                        Text("·")
                        Text(record.formattedSize)
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.inkMute)
                }

                Spacer()
            }

            HStack(spacing: 8) {
                if record.kind == .video || record.kind == .audio {
                    actionChip("播放", icon: "play.fill") {
                        activePlayerRecord = record
                    }
                }

                if record.kind == .video {
                    actionChip("工具", icon: "slider.horizontal.3") {
                        activeToolTarget = ToolTargetItem(title: record.title, fileURL: fileURL)
                    }
                }

                if record.kind == .video || record.kind == .image {
                    actionChip("存相册", icon: "photo.on.rectangle.angled") {
                        Task {
                            do {
                                try await libraryStore.saveToPhotos(fileURL: fileURL, kind: record.kind)
                                if libraryStore.autoCleanAfterPhotosSave {
                                    libraryStore.deleteRecord(record)
                                    showToast("已存入系统相册并自动释放 App 副本")
                                } else {
                                    showToast("已写入系统相册")
                                }
                            } catch {
                                showToast(error.localizedDescription)
                            }
                        }
                    }
                }

                ShareLink(item: fileURL) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Theme.surfaceMuted))
                }

                Spacer()

                Button(role: .destructive) {
                    libraryStore.deleteRecord(record)
                    showToast("已删除")
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.8))
                        .padding(7)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .paperCard(cornerRadius: 16)
    }

    private func actionChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Theme.surfaceMuted))
        }
        .buttonStyle(.plain)
    }

    private func iconName(for kind: MediaKind) -> String {
        switch kind {
        case .video: return "video.fill"
        case .image: return "photo.fill"
        case .audio: return "waveform"
        }
    }

    private func showToast(_ text: String) {
        withAnimation { toastText = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation { if toastText == text { toastText = nil } }
        }
    }
}
