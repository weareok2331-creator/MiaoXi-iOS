import Foundation
import Photos
import UIKit

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var records: [SavedMediaRecord] = []
    @Published private(set) var diskUsageBytes: Int64 = 0

    @Published var autoSaveToPhotos: Bool {
        didSet { UserDefaults.standard.set(autoSaveToPhotos, forKey: "miaoxi_auto_save_photos") }
    }
    /// 写入系统相册后自动彻底清理 App 沙盒原文件（默认开启：绝不双份占存储，相册删了就彻底没了）
    @Published var autoCleanAfterPhotosSave: Bool {
        didSet { UserDefaults.standard.set(autoCleanAfterPhotosSave, forKey: "miaoxi_auto_clean_after_photos") }
    }
    @Published var autoReadClipboard: Bool {
        didSet { UserDefaults.standard.set(autoReadClipboard, forKey: "miaoxi_auto_clipboard") }
    }

    let mediaDirectory: URL
    private let indexURL: URL

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.mediaDirectory = docs.appendingPathComponent("MiaoXiMedia", isDirectory: true)
        self.indexURL = docs.appendingPathComponent("miaoxi_library_v1.json")
        try? FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)

        if UserDefaults.standard.object(forKey: "miaoxi_auto_save_photos") == nil {
            self.autoSaveToPhotos = true
        } else {
            self.autoSaveToPhotos = UserDefaults.standard.bool(forKey: "miaoxi_auto_save_photos")
        }
        if UserDefaults.standard.object(forKey: "miaoxi_auto_clean_after_photos") == nil {
            self.autoCleanAfterPhotosSave = true
        } else {
            self.autoCleanAfterPhotosSave = UserDefaults.standard.bool(forKey: "miaoxi_auto_clean_after_photos")
        }
        if UserDefaults.standard.object(forKey: "miaoxi_auto_clipboard") == nil {
            self.autoReadClipboard = true
        } else {
            self.autoReadClipboard = UserDefaults.standard.bool(forKey: "miaoxi_auto_clipboard")
        }

        // 启动时自动清理临时目录残留文件，防止中断任务偷偷占空间
        purgeTemporaryFiles()
        load()
        recalculateDiskUsage()
    }

    func fileURL(for record: SavedMediaRecord) -> URL {
        mediaDirectory.appendingPathComponent(record.fileName)
    }

    func uniqueDestinationURL(baseName: String, ext: String) -> URL {
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let safeBase = FileNameHelper.sanitize(baseName, fallback: "miaoxi_media")
        var candidate = mediaDirectory.appendingPathComponent("\(safeBase).\(cleanExt)")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = mediaDirectory.appendingPathComponent("\(safeBase)_\(counter).\(cleanExt)")
            counter += 1
        }
        return candidate
    }

    func addRecord(
        platform: VideoPlatform,
        title: String,
        author: String,
        kind: MediaKind,
        fileURL: URL,
        quality: String,
        sourceUrl: String
    ) -> SavedMediaRecord {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let record = SavedMediaRecord(
            id: UUID(),
            platform: platform,
            title: title.isEmpty ? fileURL.deletingPathExtension().lastPathComponent : title,
            author: author,
            kind: kind,
            fileName: fileURL.lastPathComponent,
            quality: quality,
            fileSize: size,
            createdAt: Date(),
            sourceUrl: sourceUrl
        )
        records.insert(record, at: 0)
        persist()
        recalculateDiskUsage()
        return record
    }

    /// 彻底删除单条记录及其底层物理文件，并顺带清理孤儿临时文件
    func deleteRecord(_ record: SavedMediaRecord) {
        let url = fileURL(for: record)
        try? FileManager.default.removeItem(at: url)
        records.removeAll { $0.id == record.id }
        persist()
        purgeTemporaryFiles()
        recalculateDiskUsage()
    }

    /// 彻底清空 App 内部所有缓存、媒体文件、历史索引与临时文件（绝不影响系统相册）
    func clearAllFiles() {
        for record in records {
            try? FileManager.default.removeItem(at: fileURL(for: record))
        }
        records.removeAll()
        try? FileManager.default.removeItem(at: indexURL)
        if let files = try? FileManager.default.contentsOfDirectory(at: mediaDirectory, includingPropertiesForKeys: nil) {
            for f in files {
                try? FileManager.default.removeItem(at: f)
            }
        }
        purgeTemporaryFiles()
        recalculateDiskUsage()
    }

    /// 清理 tmp 目录下所有下载/导入/合轨产生的临时文件
    func purgeTemporaryFiles() {
        let tmp = FileManager.default.temporaryDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for f in files {
                let name = f.lastPathComponent
                if name.hasPrefix("mx_") || name.hasPrefix("picked_") || name.hasSuffix(".tmp") || name.hasSuffix(".mp4") || name.hasSuffix(".m4a") {
                    try? FileManager.default.removeItem(at: f)
                }
            }
        }
    }

    func recalculateDiskUsage() {
        var total: Int64 = 0
        let dirs = [mediaDirectory, FileManager.default.temporaryDirectory]
        for dir in dirs {
            if let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for f in files {
                    if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        total += Int64(sz)
                    }
                }
            }
        }
        diskUsageBytes = total
    }

    var formattedDiskUsage: String {
        if diskUsageBytes == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: diskUsageBytes, countStyle: .file)
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([SavedMediaRecord].self, from: data) else {
            records = []
            return
        }
        let valid = decoded.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
        records = valid
        if valid.count != decoded.count {
            persist()
        }
    }

    private func persist() {
        if records.isEmpty {
            try? FileManager.default.removeItem(at: indexURL)
            return
        }
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    func saveToPhotos(fileURL: URL, kind: MediaKind) async throws {
        guard kind == .video || kind == .image else { return }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ParseError.blocked("未授予相册写入权限，请在系统「设置 → 秒析 → 照片」中允许添加照片。")
        }

        try await PHPhotoLibrary.shared().performChanges {
            switch kind {
            case .video:
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            case .image:
                if let data = try? Data(contentsOf: fileURL), let image = UIImage(data: data) {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
                }
            case .audio:
                break
            }
        }
    }
}
