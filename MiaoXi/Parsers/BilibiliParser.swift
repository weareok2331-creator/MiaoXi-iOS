import Foundation

/// 哔哩哔哩解析器（移植自 CYQawa/YunX）：
/// - 未登录：走 fnval=1 单文件 MP4 直链；
/// - 已登录：优先提供多档 DASH 音视频分轨（4K / 1080P60 / 1080P / 720P），由 iOS 原生 AVFoundation 无损合轨！
enum BilibiliParser {
    private static let viewURL = "https://api.bilibili.com/x/web-interface/view"
    private static let playURL = "https://api.bilibili.com/x/player/playurl"
    private static let navURL = "https://api.bilibili.com/x/web-interface/nav"

    private static func apiHeaders(cookie: String) -> [String: String] {
        var h = [
            "User-Agent": HTTPClient.uaChrome,
            "Referer": "https://www.bilibili.com/"
        ]
        if !cookie.isEmpty { h["Cookie"] = cookie }
        return h
    }

    static func validateCookie(_ cookie: String) async -> String? {
        guard !cookie.isEmpty else { return nil }
        guard let json = try? await HTTPClient.getJSONObject(url: navURL, headers: apiHeaders(cookie: cookie)),
              let data = json["data"] as? [String: Any],
              let isLogin = data["isLogin"] as? Bool, isLogin else {
            return nil
        }
        return data["uname"] as? String ?? "B站用户"
    }

    static func parse(link: DetectedVideoLink, cookie: String) async throws -> VideoParseResult {
        let query: String
        if link.id.uppercased().hasPrefix("BV") {
            query = "bvid=\(link.id)"
        } else {
            let aid = link.id.lowercased().replacingOccurrences(of: "av", with: "")
            query = "aid=\(aid)"
        }

        let headers = apiHeaders(cookie: cookie)
        let view = try await HTTPClient.getJSONObject(url: "\(viewURL)?\(query)", headers: headers)
        if let code = view["code"] as? Int, code != 0 {
            let msg = view["message"] as? String ?? "视频不可访问"
            throw ParseError.notFound("B站接口返回错误（\(code)）：\(msg)")
        }
        guard let data = view["data"] as? [String: Any] else {
            throw ParseError.parseFailed("B站未返回视频详情数据")
        }

        let bvid = data["bvid"] as? String ?? link.id
        let pages = data["pages"] as? [[String: Any]]
        let cid = (pages?.first?["cid"] as? Int64)
            ?? (pages?.first?["cid"] as? Int).map { Int64($0) }
            ?? (data["cid"] as? Int64)
            ?? (data["cid"] as? Int).map { Int64($0) }
            ?? 0
        guard !bvid.isEmpty, cid > 0 else {
            throw ParseError.parseFailed("无法获取 B 站视频分 P 信息")
        }

        let title = data["title"] as? String ?? "B站视频 \(bvid)"
        let owner = data["owner"] as? [String: Any]
        let author = owner?["name"] as? String ?? ""
        let authorId = (owner?["mid"] as? Int).map { String($0) } ?? ""
        let cover = HTTPClient.secureURL(data["pic"] as? String ?? "")
        let desc = data["desc"] as? String ?? ""
        let duration = data["duration"] as? Int

        var options: [MediaOption] = []
        var notice = ""

        // 已登录尝试 DASH 高清分轨（由 iOS AVMutableComposition 无损合轨）
        if !cookie.isEmpty {
            let dashOptions = await fetchDashOptions(bvid: bvid, cid: cid, headers: headers)
            options.append(contentsOf: dashOptions)
        }

        // 单文件 durl 兜底（未登录必走，已登录也作为快速下载选项或回退）
        if options.isEmpty {
            if let durlOpt = try? await fetchDurlOption(bvid: bvid, cid: cid, headers: headers) {
                options.append(durlOpt)
            }
            if cookie.isEmpty {
                notice = "未登录状态仅支持常规单文件画质；在「账号」页本地登录 B 站即可解锁 1080P / 4K 原生无损合轨。"
            }
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("未获取到该 B 站视频的可播放流（番剧或付费课程暂不支持）")
        }

        return VideoParseResult(
            platform: .bilibili,
            title: title,
            author: author,
            authorId: authorId,
            coverUrl: cover,
            captionText: desc.isEmpty ? title : desc,
            durationSeconds: duration,
            sourceUrl: "https://www.bilibili.com/video/\(bvid)",
            options: options,
            notice: notice
        )
    }

    private static func fetchDashOptions(bvid: String, cid: Int64, headers: [String: String]) async -> [MediaOption] {
        let url = "\(playURL)?bvid=\(bvid)&cid=\(cid)&qn=120&fnval=4048&fnver=0&fourk=1"
        guard let json = try? await HTTPClient.getJSONObject(url: url, headers: headers),
              let data = json["data"] as? [String: Any],
              let dash = data["dash"] as? [String: Any],
              let videos = dash["video"] as? [[String: Any]],
              let audios = dash["audio"] as? [[String: Any]] else {
            return []
        }

        let bestAudio = audios.max { ($0["id"] as? Int ?? 0) < ($1["id"] as? Int ?? 0) }
        guard let audioUrl = bestAudio.flatMap(extractDashURL) else { return [] }

        // 按清晰度分组，优先选择 AVC (H.264) 或 HEVC (H.265)，保证苹果原生相册 100% 兼容播放
        var bestByQuality: [Int: [String: Any]] = [:]
        for item in videos {
            let qn = item["id"] as? Int ?? 0
            guard qn > 0, extractDashURL(item) != nil else { continue }
            if let existing = bestByQuality[qn] {
                if codecScore(item) > codecScore(existing) {
                    bestByQuality[qn] = item
                }
            } else {
                bestByQuality[qn] = item
            }
        }

        let sortedQualities = bestByQuality.keys.sorted(by: >).prefix(4)
        var results: [MediaOption] = []
        for qn in sortedQualities {
            guard let v = bestByQuality[qn], let vUrl = extractDashURL(v) else { continue }
            let label = qualityLabel(qn)
            let codecTag = shortCodecName(v["codecs"] as? String ?? "")
            results.append(MediaOption(
                label: "\(label) · 高清合轨",
                kind: .video,
                fileExtension: "mp4",
                url: vUrl,
                audioUrl: audioUrl,
                quality: label,
                sizeBytes: nil,
                note: codecTag.isEmpty ? "原生无损合轨" : "\(codecTag) · 自动合轨",
                headers: headers,
                audioHeaders: headers
            ))
        }

        results.append(MediaOption(
            label: "纯音频 M4A",
            kind: .audio,
            fileExtension: "m4a",
            url: audioUrl,
            audioUrl: nil,
            quality: "音频",
            sizeBytes: nil,
            note: "最高码率音轨",
            headers: headers,
            audioHeaders: [:]
        ))

        return results
    }

    private static func fetchDurlOption(bvid: String, cid: Int64, headers: [String: String]) async throws -> MediaOption? {
        let url = "\(playURL)?bvid=\(bvid)&cid=\(cid)&qn=80&fnval=1&fnver=0&fourk=1&platform=html5&high_quality=1"
        let json = try await HTTPClient.getJSONObject(url: url, headers: headers)
        guard let data = json["data"] as? [String: Any],
              let durl = data["durl"] as? [[String: Any]],
              let first = durl.first,
              let streamUrl = first["url"] as? String, !streamUrl.isEmpty else {
            return nil
        }

        let qn = data["quality"] as? Int ?? 0
        let size = (first["size"] as? Int64) ?? (first["size"] as? Int).map { Int64($0) }
        let label = qualityLabel(qn)
        return MediaOption(
            label: "\(label.isEmpty ? "标准画质" : label) · 单文件 MP4",
            kind: .video,
            fileExtension: "mp4",
            url: HTTPClient.secureURL(streamUrl),
            audioUrl: nil,
            quality: label.isEmpty ? "标准" : label,
            sizeBytes: size,
            note: "含声音直出",
            headers: headers,
            audioHeaders: [:]
        )
    }

    private static func extractDashURL(_ obj: [String: Any]) -> String? {
        let raw = (obj["baseUrl"] as? String) ?? (obj["base_url"] as? String) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "null" else { return nil }
        return HTTPClient.secureURL(trimmed)
    }

    private static func codecScore(_ obj: [String: Any]) -> Int {
        let codecs = (obj["codecs"] as? String ?? "").lowercased()
        let codecid = obj["codecid"] as? Int ?? 0
        if codecs.hasPrefix("avc") || codecid == 7 { return 30 }
        if codecs.hasPrefix("hev") || codecs.hasPrefix("hvc") || codecid == 12 { return 25 }
        return 10
    }

    private static func shortCodecName(_ codecs: String) -> String {
        let c = codecs.lowercased()
        if c.hasPrefix("avc") { return "H.264" }
        if c.hasPrefix("hev") || c.hasPrefix("hvc") { return "HEVC" }
        if c.hasPrefix("av01") { return "AV1" }
        return ""
    }

    private static func qualityLabel(_ qn: Int) -> String {
        switch qn {
        case 6, 7: return "240P"
        case 16: return "360P"
        case 32: return "480P"
        case 64: return "720P"
        case 74: return "720P60"
        case 80: return "1080P"
        case 112: return "1080P+"
        case 116: return "1080P60"
        case 120: return "4K"
        default: return qn > 0 ? "\(qn)P" : ""
        }
    }
}
