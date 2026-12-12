import Foundation
import SwiftUI

enum VideoPlatform: String, CaseIterable, Codable, Identifiable {
    case douyin
    case kuaishou
    case bilibili
    case xiaohongshu
    case weibo
    case tiktok
    case youtube
    case twitter

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .douyin: return "抖音"
        case .kuaishou: return "快手"
        case .bilibili: return "哔哩哔哩"
        case .xiaohongshu: return "小红书"
        case .weibo: return "微博"
        case .tiktok: return "TikTok"
        case .youtube: return "YouTube"
        case .twitter: return "X / 推特"
        }
    }

    var shortTag: String {
        switch self {
        case .douyin: return "抖音"
        case .kuaishou: return "快手"
        case .bilibili: return "B站"
        case .xiaohongshu: return "小红书"
        case .weibo: return "微博"
        case .tiktok: return "TikTok"
        case .youtube: return "YouTube"
        case .twitter: return "X"
        }
    }

    var badgeColor: Color {
        switch self {
        case .douyin: return Color(red: 0.12, green: 0.12, blue: 0.14)
        case .kuaishou: return Color(red: 0.96, green: 0.36, blue: 0.12)
        case .bilibili: return Color(red: 0.98, green: 0.45, blue: 0.60)
        case .xiaohongshu: return Color(red: 0.95, green: 0.19, blue: 0.25)
        case .weibo: return Color(red: 0.87, green: 0.22, blue: 0.16)
        case .tiktok: return Color(red: 0.08, green: 0.08, blue: 0.10)
        case .youtube: return Color(red: 0.90, green: 0.13, blue: 0.10)
        case .twitter: return Color(red: 0.11, green: 0.48, blue: 0.33)
        }
    }

    var supportsOptionalLogin: Bool {
        self == .bilibili || self == .xiaohongshu
    }

    var loginURL: URL? {
        switch self {
        case .bilibili:
            return URL(string: "https://passport.bilibili.com/h5-app/passport/login")
        case .xiaohongshu:
            return URL(string: "https://www.xiaohongshu.com/explore")
        default:
            return nil
        }
    }

    var loginHint: String {
        switch self {
        case .bilibili:
            return "未登录可下常规清晰度；本地登录后自动解锁 1080P / 4K DASH 原生无损合轨。"
        case .xiaohongshu:
            return "小红书网页端要求登录态，请在本地内置网页登录一次，Cookie 仅加密存于本机钥匙串。"
        default:
            return "免登录直接解析。"
        }
    }
}

struct DetectedVideoLink {
    let platform: VideoPlatform
    let kind: String
    let id: String
    let url: String
    let isShortLink: Bool
}

enum MediaKind: String, Codable {
    case video
    case image
    case audio
}

struct MediaOption: Identifiable, Hashable {
    let id = UUID()
    let label: String
    let kind: MediaKind
    let fileExtension: String
    let url: String
    let audioUrl: String?
    let quality: String
    let sizeBytes: Int64?
    let note: String
    let headers: [String: String]
    let audioHeaders: [String: String]

    var requiresMux: Bool {
        if let audioUrl, !audioUrl.isEmpty { return true }
        return false
    }

    var formattedSize: String? {
        guard let sizeBytes, sizeBytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

struct VideoParseResult: Identifiable {
    let id = UUID()
    let platform: VideoPlatform
    let title: String
    let author: String
    let authorId: String
    let coverUrl: String
    let captionText: String
    let durationSeconds: Int?
    let sourceUrl: String
    let options: [MediaOption]
    let notice: String

    var videos: [MediaOption] { options.filter { $0.kind == .video } }
    var audios: [MediaOption] { options.filter { $0.kind == .audio } }
    var images: [MediaOption] { options.filter { $0.kind == .image } }

    var formattedDuration: String? {
        guard let durationSeconds, durationSeconds > 0 else { return nil }
        let h = durationSeconds / 3600
        let m = (durationSeconds % 3600) / 60
        let s = durationSeconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

enum ParseError: LocalizedError {
    case unsupportedLink
    case network(String)
    case blocked(String)
    case loginRequired(VideoPlatform, String)
    case notFound(String)
    case parseFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedLink:
            return "未识别到支持的视频/图集链接（支持抖音、快手、B站、小红书、微博、TikTok、YouTube、X）"
        case .network(let msg): return msg
        case .blocked(let msg): return msg
        case .loginRequired(_, let msg): return msg
        case .notFound(let msg): return msg
        case .parseFailed(let msg): return msg
        }
    }
}

struct SavedMediaRecord: Identifiable, Codable, Hashable {
    let id: UUID
    let platform: VideoPlatform
    let title: String
    let author: String
    let kind: MediaKind
    let fileName: String
    let quality: String
    let fileSize: Int64
    let createdAt: Date
    let sourceUrl: String

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

enum FileNameHelper {
    static func sanitize(_ raw: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "\\/:*?\"<>|#\n\r\t")
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(cleaned.prefix(64)).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? fallback : prefix
    }
}
