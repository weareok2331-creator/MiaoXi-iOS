import AVFoundation
import CoreMedia
import Foundation

struct VideoMetadataInfo {
    let resolutionText: String
    let fpsText: String
    let durationSeconds: Double
    let fileSizeText: String
    let bitrateText: String
    let codecText: String
    let hasAudio: Bool

    var formattedDuration: String {
        let total = max(0, Int(durationSeconds.rounded()))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

/// 100% 手机本地离线学习处理引擎（纯 Apple AVFoundation，绝不上传任何服务器）
enum LocalMediaTools {

    static func inspect(url: URL) async throws -> VideoMetadataInfo {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let durationSec = max(0, CMTimeGetSeconds(duration))
        let vTracks = try await asset.loadTracks(withMediaType: .video)
        let aTracks = try await asset.loadTracks(withMediaType: .audio)

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let sizeText = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)

        var resText = "未知"
        var fpsText = "未知"
        var bitrateText = "未知"
        var codecText = "未知"

        if let vTrack = vTracks.first {
            let natural = try await vTrack.load(.naturalSize)
            let transform = try await vTrack.load(.preferredTransform)
            let transformed = natural.applying(transform)
            let w = Int(abs(transformed.width).rounded())
            let h = Int(abs(transformed.height).rounded())
            resText = "\(w) × \(h)"

            let fps = try await vTrack.load(.nominalFrameRate)
            if fps > 0 {
                fpsText = String(format: "%.1f fps", fps)
            }

            let rate = try await vTrack.load(.estimatedDataRate)
            if rate > 0 {
                bitrateText = String(format: "%.2f Mbps", rate / 1_000_000.0)
            } else if durationSec > 0 && fileSize > 0 {
                let mbps = (Double(fileSize) * 8.0) / durationSec / 1_000_000.0
                bitrateText = String(format: "%.2f Mbps", mbps)
            }

            let descs = try await vTrack.load(.formatDescriptions)
            if let desc = descs.first {
                let subType = CMFormatDescriptionGetMediaSubType(desc)
                codecText = fourCCName(subType)
            }
        }

        return VideoMetadataInfo(
            resolutionText: resText,
            fpsText: fpsText,
            durationSeconds: durationSec,
            fileSizeText: sizeText,
            bitrateText: bitrateText,
            codecText: codecText,
            hasAudio: !aTracks.isEmpty
        )
    }

    /// 本地提取纯音频（M4A）
    static func extractAudioM4A(sourceURL: URL, outputURL: URL) async throws {
        let asset = AVURLAsset(url: sourceURL)
        let aTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let aTrack = aTracks.first else {
            throw ParseError.parseFailed("该视频不包含音轨，无法提取音频")
        }

        let duration = try await asset.load(.duration)
        let composition = AVMutableComposition()
        guard let compA = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ParseError.parseFailed("无法初始化音频轨")
        }
        try compA.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: aTrack, at: .zero)

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw ParseError.parseFailed("无法创建 M4A 音频导出器")
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .m4a

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { cont.resume() }
        }
        guard exporter.status == .completed else {
            throw exporter.error ?? ParseError.parseFailed("音频提取失败")
        }
    }

    /// 本地截取 + 变速 + 水平镜像（全部在本地完成；若仅截取则走零重编码无损导出）
    static func exportEditedVideo(
        sourceURL: URL,
        startSeconds: Double,
        endSeconds: Double,
        speed: Double,
        mirrorHorizontal: Bool,
        outputURL: URL
    ) async throws {
        let asset = AVURLAsset(url: sourceURL)
        let fullDuration = try await asset.load(.duration)
        let totalSec = max(0.1, CMTimeGetSeconds(fullDuration))

        let clampedStart = max(0, min(startSeconds, totalSec - 0.1))
        let clampedEnd = max(clampedStart + 0.1, min(endSeconds, totalSec))
        let timeRange = CMTimeRange(
            start: CMTime(seconds: clampedStart, preferredTimescale: 600),
            end: CMTime(seconds: clampedEnd, preferredTimescale: 600)
        )

        let isTrimOnly = abs(speed - 1.0) < 0.01 && !mirrorHorizontal
        if isTrimOnly {
            guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
                throw ParseError.parseFailed("无法创建无损截取导出器")
            }
            exporter.outputURL = outputURL
            exporter.outputFileType = .mp4
            exporter.timeRange = timeRange
            exporter.shouldOptimizeForNetworkUse = true

            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                exporter.exportAsynchronously { cont.resume() }
            }
            if exporter.status == .completed { return }
            try? FileManager.default.removeItem(at: outputURL)
        }

        let composition = AVMutableComposition()
        let vTracks = try await asset.loadTracks(withMediaType: .video)
        let aTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let vTrack = vTracks.first,
              let compV = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ParseError.parseFailed("视频轨读取失败")
        }

        try compV.insertTimeRange(timeRange, of: vTrack, at: .zero)
        let origTransform = try await vTrack.load(.preferredTransform)
        let naturalSize = try await vTrack.load(.naturalSize)

        var compA: AVMutableCompositionTrack?
        if let aTrack = aTracks.first,
           let trackA = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? trackA.insertTimeRange(timeRange, of: aTrack, at: .zero)
            compA = trackA
        }

        // 变速处理
        let insertedRange = CMTimeRange(start: .zero, duration: timeRange.duration)
        if abs(speed - 1.0) >= 0.01 {
            let scaledDuration = CMTime(seconds: CMTimeGetSeconds(timeRange.duration) / speed, preferredTimescale: 600)
            compV.scaleTimeRange(insertedRange, toDuration: scaledDuration)
            compA?.scaleTimeRange(insertedRange, toDuration: scaledDuration)
        }

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw ParseError.parseFailed("无法创建视频导出器")
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true

        if mirrorHorizontal {
            // 正确计算旋转后尺寸再做水平镜像，兼容竖屏与横屏视频
            let rect = CGRect(origin: .zero, size: naturalSize).applying(origTransform)
            let renderSize = CGSize(width: abs(rect.width), height: abs(rect.height))

            let normTransform = origTransform.concatenating(
                CGAffineTransform(translationX: -rect.origin.x, y: -rect.origin.y)
            )
            let flipTransform = normTransform.concatenating(
                CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -renderSize.width, y: 0)
            )

            let videoComp = AVMutableVideoComposition()
            videoComp.renderSize = renderSize
            let nominalFps = try await vTrack.load(.nominalFrameRate)
            let safeFps: Int32 = (nominalFps.isFinite && nominalFps > 0)
                ? max(24, min(60, Int32(nominalFps.rounded())))
                : 30
            videoComp.frameDuration = CMTime(value: 1, timescale: safeFps)

            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
            let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compV)
            layerInstruction.setTransform(flipTransform, at: .zero)
            instruction.layerInstructions = [layerInstruction]
            videoComp.instructions = [instruction]

            exporter.videoComposition = videoComp
        } else {
            compV.preferredTransform = origTransform
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { cont.resume() }
        }
        guard exporter.status == .completed else {
            throw exporter.error ?? ParseError.parseFailed("本地视频处理导出失败")
        }
    }

    private static func fourCCName(_ code: FourCharCode) -> String {
        switch code {
        case kCMVideoCodecType_H264: return "H.264 (AVC)"
        case kCMVideoCodecType_HEVC: return "H.265 (HEVC)"
        default:
            let chars: [CChar] = [
                CChar((code >> 24) & 0xFF),
                CChar((code >> 16) & 0xFF),
                CChar((code >> 8) & 0xFF),
                CChar(code & 0xFF),
                0
            ]
            let s = String(cString: chars).trimmingCharacters(in: .whitespacesAndNewlines)
            if s.lowercased().contains("av01") { return "AV1" }
            if s.lowercased().contains("vp09") { return "VP9" }
            return s.isEmpty ? "MP4" : s
        }
    }
}
