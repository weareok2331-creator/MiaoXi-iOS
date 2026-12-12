import Foundation
import Photos
import UIKit

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var records: [SavedMediaRecord] = []
    @Published var autoSaveToPhotos: Bool {
        didSet { UserDefaults.standard.set(autoSaveToPhotos, forKey: "miaoxi_auto_save_photos") }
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
        if UserDefaults.standard.object(forKey: "miaoxi_auto_clipboard") == nil {
            self.autoReadClipboard = true
        } else {
            self.autoReadClipboard = UserDefaults.standard.bool(forKey: "miaoxi_auto_clipboard")
        }

        load()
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
        return record
    }

    func deleteRecord(_ record: SavedMediaRecord) {
        let url = fileURL(for: record)
        try? FileManager.default.removeItem(at: url)
        records.removeAll { $0.id == record.id }
        persist()
    }

    func clearAllFiles() {
        for record in records {
            try? FileManager.default.removeItem(at: fileURL(for: record))
        }
        records.removeAll()
        persist()
        if let files = try? FileManager.default.contentsOfDirectory(at: mediaDirectory, includingPropertiesForKeys: nil) {
            for f in files {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    var totalStorageBytes: Int64 {
        records.reduce(0) { $0 + $1.fileSize }
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([SavedMediaRecord].self, from: data) else {
            return
        }
        records = decoded.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
    }

    private func persist() {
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
