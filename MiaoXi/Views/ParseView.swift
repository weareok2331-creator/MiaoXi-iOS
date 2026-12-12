import SwiftUI
import UIKit

struct ParseView: View {
    let onOpenLoginTab: () -> Void

    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var libraryStore: LibraryStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var inputText = ""
    @State private var isParsing = false
    @State private var result: VideoParseResult?
    @State private var errorMessage: String?
    @State private var errorLoginPlatform: VideoPlatform?
    @State private var previewOption: MediaOption?
    @State private var toastText: String?
    @State private var batchSavingImages = false
    @State private var loginSheetPlatform: VideoPlatform?
    @State private var lastAutoCheckedPaste = ""

    private var detectedLink: DetectedVideoLink? {
        LinkDetector.detect(in: inputText)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Theme.paper.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        headerSection
                        inputCardSection
                        platformChipsSection

                        if let err = errorMessage {
                            errorBanner(message: err)
                        }

                        if let res = result {
                            resultCard(res)
                        } else if !isParsing && errorMessage == nil {
                            guideSection
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.interactively)

                if let toast = toastText {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Theme.brandGreen)
                        Text(toast)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.onInk)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Theme.ink))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $previewOption) { opt in
                PlayerSheet(
                    title: result?.title ?? opt.label,
                    urlString: opt.url,
                    headers: opt.headers
                )
            }
            .sheet(item: $loginSheetPlatform) { platform in
                WebLoginSheet(platform: platform) {
                    showToast("\(platform.displayName)登录态已加密保存至本机")
                    if !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        startParse()
                    }
                }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active && libraryStore.autoReadClipboard {
                    checkClipboardSilently()
                }
            }
        }
    }

    // MARK: - Header
    private var headerSection: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.ink)
                    .frame(width: 42, height: 42)
                VStack(spacing: 3) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.accent)
                    Capsule()
                        .fill(Theme.onInk)
                        .frame(width: 18, height: 2.5)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("秒析")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Theme.ink)
                    Text("纯净学习版")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.brandGreen)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Theme.brandGreen.opacity(0.12)))
                }
                Text("贴个链接，视频与原图直接进相册 · 零广告零追踪")
                    .font(.caption)
                    .foregroundStyle(Theme.inkMute)
            }

            Spacer()
        }
        .padding(.top, 4)
    }

    // MARK: - Input Card
    private var inputCardSection: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "link")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(detectedLink != nil ? Theme.accent : Theme.inkMute)
                    .padding(.top, 10)

                TextField(
                    "粘贴任意分享文案或视频链接（自动提取）",
                    text: $inputText,
                    axis: .vertical
                )
                .lineLimit(1...4)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body)
                .foregroundStyle(Theme.ink)
                .padding(.vertical, 8)
                .onSubmit { startParse() }

                if !inputText.isEmpty {
                    Button {
                        inputText = ""
                        result = nil
                        errorMessage = nil
                        errorLoginPlatform = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.inkMute.opacity(0.7))
                            .padding(.top, 9)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.surfaceMuted.opacity(0.55))
            )

            HStack(spacing: 10) {
                Button {
                    pasteFromClipboard()
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Theme.surfaceMuted)
                        )
                }

                if let detected = detectedLink {
                    Text(detected.platform.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(detected.platform.badgeColor))
                }

                Spacer()

                Button {
                    startParse()
                } label: {
                    HStack(spacing: 6) {
                        if isParsing {
                            ProgressView()
                                .tint(Theme.onInk)
                                .scaleEffect(0.85)
                            Text("解析中")
                        } else {
                            Image(systemName: "arrow.down.circle.fill")
                            Text("取视频")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.onInk)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.ink)
                    )
                }
                .disabled(isParsing || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
            }
        }
        .padding(14)
        .paperCard(cornerRadius: 20)
    }

    // MARK: - Supported Platform Pills
    private var platformChipsSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(VideoPlatform.allCases) { p in
                    let active = detectedLink?.platform == p
                    Text(p.shortTag)
                        .font(.caption.weight(active ? .bold : .medium))
                        .foregroundStyle(active ? .white : Theme.inkMute)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(active ? p.badgeColor : Theme.surfaceMuted.opacity(0.8))
                        )
                }
            }
        }
    }

    // MARK: - Error Banner
    private func errorBanner(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.accent)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
            }

            if let platform = errorLoginPlatform {
                Button {
                    loginSheetPlatform = platform
                } label: {
                    Label("前往内置网页登录\(platform.displayName)", systemImage: "person.badge.key.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.accent.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Theme.accent.opacity(0.28), lineWidth: 1)
                )
        )
    }

    // MARK: - Result Card
    private func resultCard(_ res: VideoParseResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                // 封面图
                ZStack(alignment: .bottomTrailing) {
                    if let coverURL = URL(string: res.coverUrl), !res.coverUrl.isEmpty {
                        AsyncImage(url: coverURL) { phase in
                            switch phase {
                            case .success(let img):
                                img.resizable().scaledToFill()
                            default:
                                Rectangle().fill(Theme.surfaceMuted)
                                    .overlay(Image(systemName: "film").foregroundStyle(Theme.inkMute))
                            }
                        }
                        .frame(width: 96, height: 124)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.surfaceMuted)
                            .frame(width: 96, height: 124)
                            .overlay(Image(systemName: "video.fill").foregroundStyle(Theme.inkMute))
                    }

                    if let dur = res.formattedDuration {
                        Text(dur)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.black.opacity(0.72)))
                            .padding(5)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(res.platform.displayName)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(res.platform.badgeColor))

                        Spacer()

                        if !res.captionText.isEmpty {
                            Button {
                                UIPasteboard.general.string = res.captionText
                                showToast("原视频文案已复制")
                            } label: {
                                Label("文案", systemImage: "doc.on.doc")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Theme.inkMute)
                            }
                        }
                    }

                    Text(res.title)
                        .font(.headline)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(3)

                    if !res.author.isEmpty {
                        Text(res.author)
                            .font(.caption)
                            .foregroundStyle(Theme.inkMute)
                            .lineLimit(1)
                    }

                    if let playable = res.videos.first(where: { !$0.requiresMux }) ?? res.videos.first {
                        Button {
                            previewOption = playable
                        } label: {
                            Label("在线预览", systemImage: "play.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Theme.accent.opacity(0.12)))
                        }
                        .padding(.top, 2)
                    }
                }
            }

            // 视频 & 音频下载项
            let nonImageOptions = res.options.filter { $0.kind != .image }
            if !nonImageOptions.isEmpty {
                VStack(spacing: 9) {
                    ForEach(nonImageOptions) { opt in
                        optionDownloadRow(opt, result: res)
                    }
                }
            }

            // 图集双列网格（继承云析体验）
            if !res.images.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("图集原图（共 \(res.images.count) 张）")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Button {
                            Task {
                                batchSavingImages = true
                                let summary = await downloadManager.downloadAllImages(from: res)
                                batchSavingImages = false
                                showToast("已保存 \(summary.success)/\(res.images.count) 张到相册与媒体库")
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if batchSavingImages {
                                    ProgressView().scaleEffect(0.75).tint(Theme.onInk)
                                } else {
                                    Image(systemName: "square.and.arrow.down.on.square")
                                }
                                Text(batchSavingImages ? "保存中…" : "全部存相册")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.onInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Theme.ink))
                        }
                        .disabled(batchSavingImages)
                    }

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(res.images) { imgOpt in
                            imageGridCell(imgOpt, result: res)
                        }
                    }
                }
            }

            if !res.notice.isEmpty {
                Text(res.notice)
                    .font(.caption)
                    .foregroundStyle(Theme.inkMute)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surfaceMuted.opacity(0.6)))
            }
        }
        .padding(16)
        .paperCard(cornerRadius: 20)
    }

    private func optionDownloadRow(_ opt: MediaOption, result: VideoParseResult) -> some View {
        let status = downloadManager.status(for: opt.id)
        return HStack(spacing: 8) {
            Button {
                Task {
                    await downloadManager.download(option: opt, from: result)
                    if case .completed(let saved) = downloadManager.status(for: opt.id) {
                        showToast(saved ? "已下载并写入系统相册" : "已下载到本地媒体库")
                    }
                }
            } label: {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.ink)

                    if case .downloading(let progress, _) = status {
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Theme.accent.opacity(0.72))
                                .frame(width: max(0, geo.size.width * progress))
                                .animation(.linear(duration: 0.2), value: progress)
                        }
                    } else if case .completed = status {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.brandGreen)
                    }

                    HStack(spacing: 8) {
                        Image(systemName: opt.kind == .audio ? "music.note" : "video.fill")
                            .font(.subheadline)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(opt.label)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if let subtitle = optionSubtitle(opt, status: status) {
                                Text(subtitle)
                                    .font(.caption2)
                                    .opacity(0.8)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        trailingStatusView(status)
                    }
                    .foregroundStyle(Theme.onInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
            }
            .disabled({
                if case .downloading = status { return true }
                return false
            }())

            Button {
                UIPasteboard.general.string = opt.url
                showToast("直链地址已复制")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
                    .frame(width: 42, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.surfaceMuted)
                    )
            }
        }
    }

    private func imageGridCell(_ opt: MediaOption, result: VideoParseResult) -> some View {
        let status = downloadManager.status(for: opt.id)
        return VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                if let u = URL(string: opt.url) {
                    AsyncImage(url: u) { phase in
                        switch phase {
                        case .success(let img):
                            img.resizable().scaledToFill()
                        default:
                            Rectangle().fill(Theme.surfaceMuted)
                                .overlay(ProgressView().scaleEffect(0.8))
                        }
                    }
                    .frame(height: 155)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button {
                    Task {
                        await downloadManager.download(option: opt, from: result)
                        if case .completed = downloadManager.status(for: opt.id) {
                            showToast("原图已保存至相册")
                        }
                    }
                } label: {
                    Group {
                        switch status {
                        case .downloading:
                            ProgressView().tint(.white).scaleEffect(0.75)
                        case .completed:
                            Image(systemName: "checkmark").font(.caption.bold())
                        default:
                            Image(systemName: "arrow.down").font(.caption.bold())
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(status == .completed(savedToPhotos: true) || status == .completed(savedToPhotos: false) ? Theme.brandGreen : .black.opacity(0.65)))
                }
                .padding(8)
            }
        }
    }

    private func optionSubtitle(_ opt: MediaOption, status: DownloadTaskStatus) -> String? {
        switch status {
        case .downloading(_, let stage):
            return stage
        case .completed(let saved):
            return saved ? "已完成 · 已存系统相册" : "已完成 · 已存媒体库"
        case .failed(let err):
            return "失败：\(err)"
        case .idle:
            let parts = [opt.formattedSize, opt.note].compactMap { $0?.isEmpty == false ? $0 : nil }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    @ViewBuilder
    private func trailingStatusView(_ status: DownloadTaskStatus) -> some View {
        switch status {
        case .downloading(let progress, _):
            Text("\(Int(progress * 100))%")
                .font(.caption.monospacedDigit().weight(.bold))
        case .completed:
            Image(systemName: "checkmark.circle.fill")
        case .failed:
            Image(systemName: "arrow.clockwise")
        case .idle:
            Image(systemName: "arrow.down.to.line")
        }
    }

    // MARK: - Minimal Guide Section
    private var guideSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("三步完成学习素材采集")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)

            guideRow(no: "01", title: "复制分享链接", desc: "抖音 / 快手 / B站 / 小红书 / 微博 / TikTok / YouTube / X 均支持整段分享文案直贴。")
            guideRow(no: "02", title: "一键解析直出", desc: "B站与 YouTube 1080P+ 自动在手机本地无损合轨，无需电脑也不依赖外部服务器。")
            guideRow(no: "03", title: "直存相册 & 本地工具箱", desc: "视频原图直接写入系统相册；可在「媒体库」离线提取音频、截取、变速或镜像学习。")
        }
        .padding(16)
        .paperCard(cornerRadius: 18)
    }

    private func guideRow(no: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(no)
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(Theme.accent)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.accent.opacity(0.12)))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(Theme.inkMute)
            }
        }
    }

    // MARK: - Actions
    private func pasteFromClipboard() {
        if let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            inputText = str
            if LinkDetector.detect(in: str) != nil {
                startParse()
            }
        } else {
            showToast("剪贴板里没有文字链接")
        }
    }

    private func checkClipboardSilently() {
        guard UIPasteboard.general.hasStrings,
              let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty,
              str != lastAutoCheckedPaste,
              str != inputText,
              LinkDetector.detect(in: str) != nil else {
            return
        }
        lastAutoCheckedPaste = str
        inputText = str
        showToast("已自动识别剪贴板链接")
    }

    private func startParse() {
        let query = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        isParsing = true
        errorMessage = nil
        errorLoginPlatform = nil
        result = nil
        downloadManager.resetStatuses()

        Task {
            do {
                let parsed = try await ParserEngine.parse(text: query)
                result = parsed
            } catch let err as ParseError {
                errorMessage = err.localizedDescription
                if case .loginRequired(let platform, _) = err {
                    errorLoginPlatform = platform
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            isParsing = false
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            toastText = text
        }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            withAnimation(.easeOut(duration: 0.2)) {
                if toastText == text { toastText = nil }
            }
        }
    }
}
