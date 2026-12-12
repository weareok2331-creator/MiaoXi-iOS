import AVFoundation
import Darwin
import Foundation

enum DownloadTaskStatus: Equatable {
    case idle
    case downloading(progress: Double, stage: String)
    case completed(savedToPhotos: Bool)
    case failed(String)
}

private actor ByteProgressTracker {
    private var completedBytes: Int64 = 0
    private var totalBytes: Int64
    private let startTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var lastEmitTime: CFAbsoluteTime = 0

    init(totalBytes: Int64) {
        self.totalBytes = max(1, totalBytes)
    }

    func setTotal(_ total: Int64) {
        if total > 0 { totalBytes = total }
    }

    func addBytes(_ delta: Int64, force: Bool = false) -> (progress: Double, speedText: String)? {
        completedBytes += delta
        return snapshot(force: force)
    }

    func setAbsoluteBytes(_ absolute: Int64, total: Int64, force: Bool = false) -> (progress: Double, speedText: String)? {
        completedBytes = absolute
        if total > 0 { totalBytes = total }
        return snapshot(force: force)
    }

    private func snapshot(force: Bool) -> (progress: Double, speedText: String)? {
        let now = CFAbsoluteTimeGetCurrent()
        if !force && (now - lastEmitTime) < 0.14 {
            return nil
        }
        lastEmitTime = now
        let elapsed = max(0.05, now - startTime)
        let bytesPerSec = Double(completedBytes) / elapsed
        let fraction = min(1.0, max(0.0, Double(completedBytes) / Double(totalBytes)))
        return (fraction, Self.formatSpeed(bytesPerSec))
    }

    static func formatSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_048_576 {
            return String(format: "%.1f MB/s", bytesPerSec / 1_048_576.0)
        } else if bytesPerSec >= 1024 {
            return String(format: "%.0f KB/s", bytesPerSec / 1024.0)
        } else {
            return "\(Int(max(0, bytesPerSec))) B/s"
        }
    }
}

private actor ChunkQueue {
    private var chunks: [(start: Int64, end: Int64)]
    private var index = 0

    init(totalSize: Int64, chunkSize: Int64) {
        var list: [(Int64, Int64)] = []
        var pos: Int64 = 0
        while pos < totalSize {
            let end = min(pos + chunkSize - 1, totalSize - 1)
            list.append((pos, end))
            pos = end + 1
        }
        self.chunks = list
    }

    func next() -> (start: Int64, end: Int64)? {
        guard index < chunks.count else { return nil }
        let item = chunks[index]
        index += 1
        return item
    }
}

private final class SingleStreamDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let onBytes: (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var finished = false

    init(onBytes: @escaping (Int64, Int64) -> Void) {
        self.onBytes = onBytes
    }

    func wait(for task: URLSessionDownloadTask) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onBytes(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(ParseError.network("下载失败（HTTP \(http.statusCode)）")))
            return
        }
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("mx_\(UUID().uuidString).tmp")
        do {
            if FileManager.default.fileExists(atPath: tempCopy.path) {
                try FileManager.default.removeItem(at: tempCopy)
            }
            try FileManager.default.moveItem(at: location, to: tempCopy)
            finish(.success(tempCopy))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard !finished else { return }
        finished = true
        continuation?.resume(with: result)
        continuation = nil
    }
}

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var statuses: [UUID: DownloadTaskStatus] = [:]
    @Published var concurrencyLevel: Int {
        didSet {
            UserDefaults.standard.set(concurrencyLevel, forKey: "miaoxi_dl_concurrency")
        }
    }

    /// 复用长连接 + 高并发连接池（避免每次下载重建 TLS 握手）
    nonisolated private let fastSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 22
        cfg.timeoutIntervalForResource = 600
        cfg.httpMaximumConnectionsPerHost = 16
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.allowsExpensiveNetworkAccess = true
        cfg.allowsConstrainedNetworkAccess = true
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        return URLSession(configuration: cfg)
    }()

    private init() {
        let saved = UserDefaults.standard.integer(forKey: "miaoxi_dl_concurrency")
        self.concurrencyLevel = [4, 8, 12].contains(saved) ? saved : 8
    }

    func status(for optionId: UUID) -> DownloadTaskStatus {
        statuses[optionId] ?? .idle
    }

    func resetStatuses() {
        statuses.removeAll()
    }

    func download(option: MediaOption, from result: VideoParseResult) async {
        statuses[option.id] = .downloading(progress: 0.02, stage: "建立高速连接…")
        let workers = concurrencyLevel

        do {
            let finalURL: URL
            if let audioUrl = option.audioUrl, !audioUrl.isEmpty {
                // 双轨并发下载（视频多线程分片 + 音轨同时并行拉取，大幅缩短总耗时）
                let optionId = option.id

                async let videoTempTask = fetchFileFast(
                    urlString: option.url,
                    headers: option.headers,
                    workers: workers,
                    extHint: "mp4"
                ) { [weak self] frac, speedText in
                    Task { @MainActor in
                        let pct = Int((frac * 0.88) * 100)
                        self?.statuses[optionId] = .downloading(
                            progress: max(0.03, frac * 0.88),
                            stage: "多线程高速 \(speedText) · \(pct)%"
                        )
                    }
                }

                async let audioTempTask = fetchFileFast(
                    urlString: audioUrl,
                    headers: option.audioHeaders,
                    workers: min(4, workers),
                    extHint: "m4a"
                ) { _, _ in }

                let (videoMP4, audioM4A) = try await (videoTempTask, audioTempTask)

                defer {
                    try? FileManager.default.removeItem(at: videoMP4)
                    try? FileManager.default.removeItem(at: audioM4A)
                }

                statuses[option.id] = .downloading(progress: 0.92, stage: "原生无损合轨中…")
                let destURL = LibraryStore.shared.uniqueDestinationURL(
                    baseName: "\(result.title)_\(option.quality)",
                    ext: "mp4"
                )
                try await muxVideoAndAudio(videoURL: videoMP4, audioURL: audioM4A, outputURL: destURL)
                finalURL = destURL
            } else {
                // 单文件多线程 Range 分片并发下载
                let optionId = option.id
                let tempURL = try await fetchFileFast(
                    urlString: option.url,
                    headers: option.headers,
                    workers: option.kind == .image ? 2 : workers,
                    extHint: option.fileExtension
                ) { [weak self] frac, speedText in
                    Task { @MainActor in
                        let pct = Int((frac * 0.95) * 100)
                        self?.statuses[optionId] = .downloading(
                            progress: max(0.03, frac * 0.95),
                            stage: "高速下载 \(speedText) · \(pct)%"
                        )
                    }
                }
                let destURL = LibraryStore.shared.uniqueDestinationURL(
                    baseName: "\(result.title)_\(option.quality)",
                    ext: option.fileExtension
                )
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try? FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: destURL)
                finalURL = destURL
            }

            var savedToPhotos = false
            if LibraryStore.shared.autoSaveToPhotos, option.kind == .video || option.kind == .image {
                statuses[option.id] = .downloading(progress: 0.98, stage: "写入系统相册…")
                try await LibraryStore.shared.saveToPhotos(fileURL: finalURL, kind: option.kind)
                savedToPhotos = true
            }

            // 关键优化：已存入系统相册且开启了「自动释放 App 副本」时，立刻彻底删掉沙盒副本、绝不留幽灵历史占空间！
            if savedToPhotos && LibraryStore.shared.autoCleanAfterPhotosSave {
                try? FileManager.default.removeItem(at: finalURL)
                LibraryStore.shared.purgeTemporaryFiles()
                LibraryStore.shared.recalculateDiskUsage()
            } else {
                _ = LibraryStore.shared.addRecord(
                    platform: result.platform,
                    title: result.title,
                    author: result.author,
                    kind: option.kind,
                    fileURL: finalURL,
                    quality: option.quality,
                    sourceUrl: result.sourceUrl
                )
            }

            statuses[option.id] = .completed(savedToPhotos: savedToPhotos)
        } catch {
            statuses[option.id] = .failed(error.localizedDescription)
        }
    }

    /// 图集 4 路并发批量下载（比逐张串行快 3~4 倍）
    func downloadAllImages(from result: VideoParseResult) async -> (success: Int, failed: Int) {
        let images = result.images
        guard !images.isEmpty else { return (0, 0) }
        var okCount = 0
        var failCount = 0

        let batchSize = 4
        var idx = 0
        while idx < images.count {
            let slice = Array(images[idx..<min(idx + batchSize, images.count)])
            await withTaskGroup(of: Bool.self) { group in
                for img in slice {
                    group.addTask { [weak self] in
                        guard let self else { return false }
                        await self.download(option: img, from: result)
                        let st = await self.status(for: img.id)
                        if case .completed = st { return true }
                        return false
                    }
                }
                for await ok in group {
                    if ok { okCount += 1 } else { failCount += 1 }
                }
            }
            idx += batchSize
        }
        return (okCount, failCount)
    }

    // MARK: - 高速多线程 Range 分片引擎（全部 nonisolated 在后台线程并发执行，零阻塞主线程）
    nonisolated private func fetchFileFast(
        urlString: String,
        headers: [String: String],
        workers: Int,
        extHint: String,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> URL {
        guard let url = URL(string: urlString) else {
            throw ParseError.parseFailed("下载地址无效")
        }

        // 第 1 步：探测 Range 支持、总大小与重定向后的最终 CDN 直链
        if workers >= 2, let probe = await probeRangeSupport(url: url, headers: headers),
           probe.totalSize >= 1_048_576 {
            do {
                return try await downloadMultiRange(
                    finalURL: probe.finalURL,
                    headers: headers,
                    totalSize: probe.totalSize,
                    workers: workers,
                    extHint: extHint,
                    onProgress: onProgress
                )
            } catch {
                // 若个别 CDN 限制并发 Range，自动回退单流下载保证必成功
            }
        }

        return try await downloadSingleStream(
            url: url,
            headers: headers,
            extHint: extHint,
            onProgress: onProgress
        )
    }

    nonisolated private func probeRangeSupport(url: URL, headers: [String: String]) async -> (finalURL: URL, totalSize: Int64)? {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")

        guard let (_, resp) = try? await fastSession.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 206 else {
            return nil
        }

        // 解析 Content-Range: bytes 0-0/17575552
        var totalSize: Int64 = -1
        for (k, v) in http.allHeaderFields {
            if String(describing: k).caseInsensitiveCompare("Content-Range") == .orderedSame {
                let raw = String(describing: v)
                if let slash = raw.lastIndex(of: "/") {
                    let tail = raw[raw.index(after: slash)...].trimmingCharacters(in: .whitespaces)
                    totalSize = Int64(tail) ?? -1
                }
            }
        }
        guard totalSize > 0 else { return nil }
        return (http.url ?? url, totalSize)
    }

    nonisolated private func downloadMultiRange(
        finalURL: URL,
        headers: [String: String],
        totalSize: Int64,
        workers: Int,
        extHint: String,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> URL {
        let cleanExt = extHint.isEmpty ? "tmp" : extHint
        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mx_fast_\(UUID().uuidString).\(cleanExt)")
        if FileManager.default.fileExists(atPath: destURL.path) {
            try? FileManager.default.removeItem(at: destURL)
        }
        guard FileManager.default.createFile(atPath: destURL.path, contents: nil) else {
            throw ParseError.parseFailed("无法创建临时下载文件")
        }

        let fd = Darwin.open(destURL.path, O_RDWR)
        guard fd >= 0 else {
            throw ParseError.parseFailed("无法打开本地文件句柄")
        }
        defer { Darwin.close(fd) }

        // 小于 16MB 用 1MB 分片，大于 16MB 用 2MB 分片，兼顾速度、实时进度与低内存占用
        let chunkSize: Int64 = totalSize <= 16 * 1_048_576 ? 1_048_576 : 2_097_152
        let queue = ChunkQueue(totalSize: totalSize, chunkSize: chunkSize)
        let tracker = ByteProgressTracker(totalBytes: totalSize)
        let session = fastSession
        let workerCount = max(2, min(workers, Int((totalSize + chunkSize - 1) / chunkSize)))

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<workerCount {
                    group.addTask {
                        while let range = await queue.next() {
                            try Task.checkCancellation()
                            let data = try await Self.fetchChunkWithRetry(
                                session: session,
                                url: finalURL,
                                headers: headers,
                                start: range.start,
                                end: range.end
                            )
                            try Self.pwriteAll(fd: fd, data: data, offset: range.start)
                            if let snap = await tracker.addBytes(Int64(data.count)) {
                                onProgress(snap.progress, snap.speedText)
                            }
                        }
                    }
                }
                try await group.waitForAll()
            }
            if let finalSnap = await tracker.addBytes(0, force: true) {
                onProgress(1.0, finalSnap.speedText)
            }
            return destURL
        } catch {
            try? FileManager.default.removeItem(at: destURL)
            throw error
        }
    }

    nonisolated private static func fetchChunkWithRetry(
        session: URLSession,
        url: URL,
        headers: [String: String],
        start: Int64,
        end: Int64
    ) async throws -> Data {
        let expectedLen = Int(end - start + 1)
        var lastError: Error = ParseError.network("分片下载失败")

        for attempt in 0..<3 {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")

            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 206 || http.statusCode == 200 else {
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                    throw ParseError.network("分片响应异常（HTTP \(code)）")
                }
                if data.count == expectedLen {
                    return data
                }
                // 若某些服务器无视 Range 返回了完整文件且 start==0
                if http.statusCode == 200 && start == 0 && data.count >= expectedLen {
                    return data.prefix(expectedLen)
                }
                throw ParseError.network("分片字节长度不完整（\(data.count)/\(expectedLen)）")
            } catch {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64((attempt + 1) * 400_000_000))
                }
            }
        }
        throw lastError
    }

    nonisolated private static func pwriteAll(fd: Int32, data: Data, offset: Int64) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            let total = data.count
            while written < total {
                let n = Darwin.pwrite(
                    fd,
                    base.advanced(by: written),
                    total - written,
                    off_t(offset + Int64(written))
                )
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ParseError.parseFailed("本地写入失败（errno=\(errno)）")
                }
                written += n
            }
        }
    }

    nonisolated private func downloadSingleStream(
        url: URL,
        headers: [String: String],
        extHint: String,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> URL {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 180)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

        let tracker = ByteProgressTracker(totalBytes: 1)
        let delegate = SingleStreamDownloadDelegate { written, expected in
            Task {
                if let snap = await tracker.setAbsoluteBytes(written, total: expected) {
                    onProgress(snap.progress, snap.speedText)
                }
            }
        }
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 600
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let tmp = try await delegate.wait(for: session.downloadTask(with: req))
        let cleanExt = extHint.isEmpty ? "tmp" : extHint
        let renamed = tmp.deletingPathExtension().appendingPathExtension(cleanExt)
        if FileManager.default.fileExists(atPath: renamed.path) {
            try? FileManager.default.removeItem(at: renamed)
        }
        try FileManager.default.moveItem(at: tmp, to: renamed)
        return renamed
    }

    // MARK: - 原生 AVFoundation 无损音视频合轨
    nonisolated private func muxVideoAndAudio(videoURL: URL, audioURL: URL, outputURL: URL) async throws {
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)

        let composition = AVMutableComposition()
        let vTracks = try await videoAsset.loadTracks(withMediaType: .video)
        let aTracks = try await audioAsset.loadTracks(withMediaType: .audio)

        guard let vTrack = vTracks.first else {
            throw ParseError.parseFailed("视频轨读取失败，无法合轨")
        }

        let vDuration = try await videoAsset.load(.duration)
        if let compV = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try compV.insertTimeRange(CMTimeRange(start: .zero, duration: vDuration), of: vTrack, at: .zero)
            compV.preferredTransform = try await vTrack.load(.preferredTransform)
        }

        if let aTrack = aTracks.first,
           let compA = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let aDuration = try await audioAsset.load(.duration)
            let useDuration = CMTimeMinimum(vDuration, aDuration)
            try compA.insertTimeRange(CMTimeRange(start: .zero, duration: useDuration), of: aTrack, at: .zero)
        }

        do {
            try await exportComposition(composition, preset: AVAssetExportPresetPassthrough, outputURL: outputURL)
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            try await exportComposition(composition, preset: AVAssetExportPresetHighestQuality, outputURL: outputURL)
        }
    }

    nonisolated private func exportComposition(_ asset: AVAsset, preset: String, outputURL: URL) async throws {
        guard let exporter = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ParseError.parseFailed("无法创建原生合轨导出器")
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously {
                cont.resume()
            }
        }

        guard exporter.status == .completed else {
            throw exporter.error ?? ParseError.parseFailed("合轨导出失败")
        }
    }
}
