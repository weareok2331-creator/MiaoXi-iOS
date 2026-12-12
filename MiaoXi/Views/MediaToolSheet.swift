import SwiftUI

struct MediaToolSheet: View {
    let title: String
    let sourceURL: URL

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var libraryStore: LibraryStore

    @State private var metadata: VideoMetadataInfo?
    @State private var startSec: Double = 0
    @State private var endSec: Double = 10
    @State private var speed: Double = 1.0
    @State private var mirrorHorizontal = false
    @State private var isProcessing = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private let speeds: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.paper.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // 参数体检卡片
                        VStack(alignment: .leading, spacing: 10) {
                            Label("视频参数体检（100% 本地读取）", systemImage: "info.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)

                            if let info = metadata {
                                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                                    metricTile("分辨率", info.resolutionText)
                                    metricTile("帧率", info.fpsText)
                                    metricTile("时长", info.formattedDuration)
                                    metricTile("文件大小", info.fileSizeText)
                                    metricTile("估算码率", info.bitrateText)
                                    metricTile("视频编码", info.codecText)
                                }
                            } else {
                                ProgressView("分析参数中…")
                            }
                        }
                        .padding(14)
                        .paperCard(cornerRadius: 16)

                        // 一键提取纯音频
                        VStack(alignment: .leading, spacing: 10) {
                            Label("音频提取（扒文案 / 配音学习）", systemImage: "waveform")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)

                            Button {
                                runExtractAudio()
                            } label: {
                                HStack {
                                    Image(systemName: "music.note")
                                    Text("一键提取纯音频（M4A 无损音轨）")
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    if isProcessing { ProgressView().tint(Theme.onInk) }
                                }
                                .foregroundStyle(Theme.onInk)
                                .padding(13)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.ink))
                            }
                            .disabled(isProcessing || metadata?.hasAudio == false)
                        }
                        .padding(14)
                        .paperCard(cornerRadius: 16)

                        // 本地截取 + 变速 + 镜像
                        if let info = metadata, info.durationSeconds > 0.2 {
                            VStack(alignment: .leading, spacing: 14) {
                                Label("学习片段处理（离线导出并存相册）", systemImage: "scissors")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.ink)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("开始时间：\(formatSec(startSec))")
                                        Spacer()
                                        Text("结束时间：\(formatSec(endSec))")
                                    }
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Theme.inkMute)

                                    Slider(value: $startSec, in: 0...max(0.1, info.durationSeconds - 0.1))
                                        .onChange(of: startSec) { val in
                                            if endSec <= val + 0.1 {
                                                endSec = min(info.durationSeconds, val + 0.5)
                                            }
                                        }
                                    Slider(value: $endSec, in: min(info.durationSeconds, startSec + 0.1)...info.durationSeconds)
                                }

                                VStack(alignment: .leading, spacing: 6) {
                                    Text("播放倍速（慢放逐帧学运镜 / 倍速复盘）")
                                        .font(.caption)
                                        .foregroundStyle(Theme.inkMute)

                                    HStack(spacing: 6) {
                                        ForEach(speeds, id: \.self) { s in
                                            Button {
                                                speed = s
                                            } label: {
                                                Text(s == 1.0 ? "原速" : "\(String(format: "%g", s))x")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(speed == s ? .white : Theme.ink)
                                                    .frame(maxWidth: .infinity)
                                                    .padding(.vertical, 7)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                            .fill(speed == s ? Theme.accent : Theme.surfaceMuted)
                                                    )
                                            }
                                        }
                                    }
                                }

                                Toggle(isOn: $mirrorHorizontal) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("水平镜像翻转")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(Theme.ink)
                                        Text("适合舞蹈、动作拆解或口播构图对照学习")
                                            .font(.caption)
                                            .foregroundStyle(Theme.inkMute)
                                    }
                                }
                                .tint(Theme.accent)

                                Button {
                                    runExportVideo()
                                } label: {
                                    HStack {
                                        if isProcessing {
                                            ProgressView().tint(.white)
                                            Text("正在本地渲染导出…")
                                        } else {
                                            Image(systemName: "square.and.arrow.down.fill")
                                            Text("导出处理后的视频到相册")
                                        }
                                    }
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(13)
                                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent))
                                }
                                .disabled(isProcessing)
                            }
                            .padding(14)
                            .paperCard(cornerRadius: 16)
                        }

                        if let msg = statusMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.brandGreen)
                                Text(msg).font(.subheadline).foregroundStyle(Theme.ink)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.brandGreen.opacity(0.12)))
                        }

                        if let err = errorMessage {
                            Text(err)
                                .font(.subheadline)
                                .foregroundStyle(Theme.accent)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.accent.opacity(0.10)))
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("本地学习工具箱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                if let info = try? await LocalMediaTools.inspect(url: sourceURL) {
                    metadata = info
                    startSec = 0
                    endSec = info.durationSeconds
                }
            }
            .onDisappear {
                if sourceURL.path.hasPrefix(FileManager.default.temporaryDirectory.path) {
                    try? FileManager.default.removeItem(at: sourceURL)
                    libraryStore.recalculateDiskUsage()
                }
            }
        }
    }

    private func metricTile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.inkMute)
            Text(value)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(Theme.ink)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surfaceMuted.opacity(0.65)))
    }

    private func runExtractAudio() {
        isProcessing = true
        statusMessage = nil
        errorMessage = nil
        Task {
            do {
                let outURL = libraryStore.uniqueDestinationURL(baseName: "\(title)_音频", ext: "m4a")
                try await LocalMediaTools.extractAudioM4A(sourceURL: sourceURL, outputURL: outURL)
                _ = libraryStore.addRecord(
                    platform: .douyin,
                    title: "\(title)（纯音频）",
                    author: "本地提取",
                    kind: .audio,
                    fileURL: outURL,
                    quality: "M4A",
                    sourceUrl: ""
                )
                statusMessage = "已提取 M4A 纯音频并存入「媒体库」，可在媒体库直接播放或分享！"
            } catch {
                errorMessage = error.localizedDescription
            }
            isProcessing = false
        }
    }

    private func runExportVideo() {
        isProcessing = true
        statusMessage = nil
        errorMessage = nil
        Task {
            do {
                var tags: [String] = []
                if abs(speed - 1.0) >= 0.01 { tags.append("\(String(format: "%g", speed))x") }
                if mirrorHorizontal { tags.append("镜像") }
                let suffix = tags.isEmpty ? "截取" : tags.joined(separator: "_")
                let outURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("mx_export_\(UUID().uuidString).mp4")
                defer {
                    try? FileManager.default.removeItem(at: outURL)
                    libraryStore.purgeTemporaryFiles()
                    libraryStore.recalculateDiskUsage()
                }

                try await LocalMediaTools.exportEditedVideo(
                    sourceURL: sourceURL,
                    startSeconds: startSec,
                    endSeconds: endSec,
                    speed: speed,
                    mirrorHorizontal: mirrorHorizontal,
                    outputURL: outURL
                )
                try await libraryStore.saveToPhotos(fileURL: outURL, kind: .video)
                statusMessage = "导出完成！已写入 iPhone 系统相册并自动清掉临时副本（0 冗余占用）。"
            } catch {
                errorMessage = error.localizedDescription
            }
            isProcessing = false
        }
    }

    private func formatSec(_ s: Double) -> String {
        let total = max(0, Int(s.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
