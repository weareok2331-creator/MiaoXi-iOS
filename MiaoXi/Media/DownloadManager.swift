import AVFoundation
import Foundation

enum DownloadTaskStatus: Equatable {
    case idle
    case downloading(progress: Double, stage: String)
    case completed(savedToPhotos: Bool)
    case failed(String)
}

private final class ProgressDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var finished = false

    init(onProgress: @escaping (Double) -> Void) {
        self.onProgress = onProgress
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
        if totalBytesExpectedToWrite > 0 {
            let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            onProgress(fraction)
        }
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

    private init() {}

    func status(for optionId: UUID) -> DownloadTaskStatus {
        statuses[optionId] ?? .idle
    }

    func resetStatuses() {
        statuses.removeAll()
    }

    func download(option: MediaOption, from result: VideoParseResult) async {
        statuses[option.id] = .downloading(progress: 0.02, stage: "连接中…")
        do {
            let finalURL: URL
            if let audioUrl = option.audioUrl, !audioUrl.isEmpty {
                // 双轨 DASH 下载 + iOS 原生 AVFoundation 无损合轨
                let videoTemp = try await fetchFile(
                    urlString: option.url,
                    headers: option.headers
                ) { [weak self] p in
                    Task { @MainActor in
                        self?.statuses[option.id] = .downloading(progress: p * 0.65, stage: "下载画面 \(Int(p * 100))%")
                    }
                }
                let videoMP4 = videoTemp.deletingPathExtension().appendingPathExtension("mp4")
                try? FileManager.default.moveItem(at: videoTemp, to: videoMP4)

                let audioTemp = try await fetchFile(
                    urlString: audioUrl,
                    headers: option.audioHeaders
                ) { [weak self] p in
                    Task { @MainActor in
                        self?.statuses[option.id] = .downloading(progress: 0.65 + p * 0.22, stage: "下载音轨 \(Int(p * 100))%")
                    }
                }
                let audioM4A = audioTemp.deletingPathExtension().appendingPathExtension("m4a")
                try? FileManager.default.moveItem(at: audioTemp, to: audioM4A)

                defer {
                    try? FileManager.default.removeItem(at: videoMP4)
                    try? FileManager.default.removeItem(at: audioM4A)
                }

                statuses[option.id] = .downloading(progress: 0.90, stage: "原生无损合轨中…")
                let destURL = LibraryStore.shared.uniqueDestinationURL(
                    baseName: "\(result.title)_\(option.quality)",
                    ext: "mp4"
                )
                try await muxVideoAndAudio(videoURL: videoMP4, audioURL: audioM4A, outputURL: destURL)
                finalURL = destURL
            } else {
                // 单文件直下
                let tempURL = try await fetchFile(
                    urlString: option.url,
                    headers: option.headers
                ) { [weak self] p in
                    Task { @MainActor in
                        self?.statuses[option.id] = .downloading(progress: p * 0.95, stage: "下载中 \(Int(p * 100))%")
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

            _ = LibraryStore.shared.addRecord(
                platform: result.platform,
                title: result.title,
                author: result.author,
                kind: option.kind,
                fileURL: finalURL,
                quality: option.quality,
                sourceUrl: result.sourceUrl
            )

            var savedToPhotos = false
            if LibraryStore.shared.autoSaveToPhotos, option.kind == .video || option.kind == .image {
                statuses[option.id] = .downloading(progress: 0.98, stage: "写入相册…")
                try await LibraryStore.shared.saveToPhotos(fileURL: finalURL, kind: option.kind)
                savedToPhotos = true
            }

            statuses[option.id] = .completed(savedToPhotos: savedToPhotos)
        } catch {
            statuses[option.id] = .failed(error.localizedDescription)
        }
    }

    func downloadAllImages(from result: VideoParseResult) async -> (success: Int, failed: Int) {
        var okCount = 0
        var failCount = 0
        for img in result.images {
            await download(option: img, from: result)
            if case .completed = status(for: img.id) {
                okCount += 1
            } else {
                failCount += 1
            }
        }
        return (okCount, failCount)
    }

    private func fetchFile(
        urlString: String,
        headers: [String: String],
        onProgress: @escaping (Double) -> Void
    ) async throws -> URL {
        guard let url = URL(string: urlString) else {
            throw ParseError.parseFailed("下载地址无效")
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 180)
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        let delegate = ProgressDownloadDelegate(onProgress: onProgress)
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let task = session.downloadTask(with: req)
        return try await delegate.wait(for: task)
    }

    private func muxVideoAndAudio(videoURL: URL, audioURL: URL, outputURL: URL) async throws {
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

        // 先尝试零重编码直通无损合轨，若遇到特殊封装再自动回退最高画质导出
        do {
            try await exportComposition(composition, preset: AVAssetExportPresetPassthrough, outputURL: outputURL)
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            try await exportComposition(composition, preset: AVAssetExportPresetHighestQuality, outputURL: outputURL)
        }
    }

    private func exportComposition(_ asset: AVAsset, preset: String, outputURL: URL) async throws {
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
