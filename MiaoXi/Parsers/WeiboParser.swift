import Foundation

/// 微博解析器（移植自 CYQawa/YunX）：
/// - 支持 status / tv(mid2id) / fid 三种形态；
/// - 并行 HEAD 探测 orj1080 / mw2000 / large 取最大原图（过滤 HTML 假原图）。
enum WeiboParser {
    private static let referer = "https://weibo.com/"

    static func parse(link: DetectedVideoLink, cookie: String) async throws -> VideoParseResult {
        switch link.kind {
        case "status":
            return try await parseStatus(link: link, weiboId: link.id, cookie: cookie)
        case "tv":
            return try await parseStatus(link: link, weiboId: mid2id(link.id), cookie: cookie)
        case "fid":
            return try await parseVideoFid(link: link, cookie: cookie)
        default:
            throw ParseError.parseFailed("暂不支持该类型的微博链接")
        }
    }

    private static func parseStatus(link: DetectedVideoLink, weiboId: String, cookie: String) async throws -> VideoParseResult {
        var headers = [
            "Accept": "application/json, text/plain, */*",
            "Referer": "https://m.weibo.cn/detail/\(weiboId)",
            "Origin": "https://m.weibo.cn",
            "X-Requested-With": "XMLHttpRequest",
            "MWeibo-Pwa": "1",
            "User-Agent": HTTPClient.uaChrome
        ]
        if !cookie.isEmpty { headers["Cookie"] = cookie }

        let ts = Int(Date().timeIntervalSince1970 * 1000)
        let url = "https://m.weibo.cn/statuses/show?id=\(weiboId)&_=\(ts)"
        let resp = try await HTTPClient.request(url: url, headers: headers, followRedirects: false)
        try HTTPClient.requireSuccess(resp, what: "微博内容接口")

        let contentType = resp.header("Content-Type")?.lowercased() ?? ""
        guard contentType.contains("application/json"),
              let json = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let data = json["data"] as? [String: Any] else {
            throw ParseError.blocked("微博接口临时触发限流验证，请稍候几秒再试")
        }

        return try await buildWeiboResult(link: link, data: data, cookie: cookie, allowRetweet: true)
    }

    private static func parseVideoFid(link: DetectedVideoLink, cookie: String) async throws -> VideoParseResult {
        let reqUrl = "https://h5.video.weibo.com/api/component?page=/show/\(link.id)"
        var headers = [
            "Referer": "https://h5.video.weibo.com/show/\(link.id)",
            "User-Agent": HTTPClient.uaChrome
        ]
        if !cookie.isEmpty { headers["Cookie"] = cookie }

        let payload = "{\"Component_Play_Playinfo\":{\"oid\":\"\(link.id)\"}}"
        let text = try await HTTPClient.postForm(url: reqUrl, form: ["data": payload], headers: headers)

        guard let raw = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let data = (json["data"] as? [String: Any])?["Component_Play_Playinfo"] as? [String: Any] else {
            throw ParseError.notFound("未找到该微博视频内容")
        }

        let mHeaders = mediaHeaders(cookie: cookie)
        let title = str(data, "title")
        let cover = HTTPClient.secureURL(str(data, "cover_image"))
        var options: [MediaOption] = []

        if let urls = data["urls"] as? [String: Any] {
            for (qualityKey, val) in urls {
                if let u = val as? String, !u.isEmpty {
                    options.append(MediaOption(
                        label: "视频 · \(qualityKey)",
                        kind: .video,
                        fileExtension: "mp4",
                        url: HTTPClient.secureURL(u),
                        audioUrl: nil,
                        quality: qualityKey,
                        sizeBytes: nil,
                        note: "免登录直出",
                        headers: mHeaders,
                        audioHeaders: [:]
                    ))
                }
            }
        }
        if options.isEmpty {
            let streamUrl = str(data, "stream_url")
            if !streamUrl.isEmpty {
                options.append(MediaOption(
                    label: "视频 · 标准画质",
                    kind: .video,
                    fileExtension: "mp4",
                    url: HTTPClient.secureURL(streamUrl),
                    audioUrl: nil,
                    quality: "标清",
                    sizeBytes: nil,
                    note: "",
                    headers: mHeaders,
                    audioHeaders: [:]
                ))
            }
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("该微博视频未返回可下载直链")
        }

        let rewardUser = (data["reward"] as? [String: Any])?["user"] as? [String: Any]
        return VideoParseResult(
            platform: .weibo,
            title: title.isEmpty ? "微博视频" : title,
            author: str(rewardUser, "name"),
            authorId: (rewardUser?["id"] as? Int).map { String($0) } ?? "",
            coverUrl: cover,
            captionText: stripHTML(str(data, "text")),
            durationSeconds: nil,
            sourceUrl: link.url,
            options: options,
            notice: ""
        )
    }

    private static func buildWeiboResult(
        link: DetectedVideoLink,
        data: [String: Any],
        cookie: String,
        allowRetweet: Bool
    ) async throws -> VideoParseResult {
        let mHeaders = mediaHeaders(cookie: cookie)
        let pageInfo = data["page_info"] as? [String: Any]
        let pageTitle = str(pageInfo, "title")
        let cleanText = stripHTML(str(data, "text"))

        var options: [MediaOption] = []
        if let urls = pageInfo?["urls"] as? [String: Any] {
            let tiers: [(String, String)] = [
                ("mp4_720p_mp4", "720P 高清"),
                ("mp4_hd_mp4", "标清 MP4"),
                ("mp4_ld_mp4", "流畅 MP4")
            ]
            for (key, label) in tiers {
                let u = str(urls, key)
                if !u.isEmpty {
                    options.append(MediaOption(
                        label: label,
                        kind: .video,
                        fileExtension: "mp4",
                        url: HTTPClient.secureURL(u),
                        audioUrl: nil,
                        quality: label,
                        sizeBytes: nil,
                        note: "含声音直出",
                        headers: mHeaders,
                        audioHeaders: [:]
                    ))
                }
            }
        }

        if let pics = data["pics"] as? [[String: Any]], !pics.isEmpty {
            let resolved = await withTaskGroup(of: (Int, String, Int64).self) { group in
                for (idx, pic) in pics.enumerated() {
                    group.addTask {
                        let pick = await resolveBestPic(pic: pic, headers: mHeaders)
                        return (idx, pick.url, pick.size)
                    }
                }
                var list: [(Int, String, Int64)] = []
                for await item in group { list.append(item) }
                return list.sorted { $0.0 < $1.0 }
            }
            var imgIndex = 0
            for (_, picUrl, picSize) in resolved where !picUrl.isEmpty {
                imgIndex += 1
                options.append(MediaOption(
                    label: "原图 \(imgIndex)",
                    kind: .image,
                    fileExtension: "jpg",
                    url: picUrl,
                    audioUrl: nil,
                    quality: "原图",
                    sizeBytes: picSize > 0 ? picSize : nil,
                    note: "已择优最大分辨率",
                    headers: mHeaders,
                    audioHeaders: [:]
                ))
            }
        }

        if options.isEmpty, allowRetweet, let retweeted = data["retweeted_status"] as? [String: Any] {
            return try await buildWeiboResult(link: link, data: retweeted, cookie: cookie, allowRetweet: false)
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("这条微博中没有可下载的视频或图片")
        }

        let user = data["user"] as? [String: Any]
        let cover = HTTPClient.secureURL(str(pageInfo?["page_pic"] as? [String: Any], "url"))
            .isEmpty ? (options.first(where: { $0.kind == .image })?.url ?? "")
            : HTTPClient.secureURL(str(pageInfo?["page_pic"] as? [String: Any], "url"))

        let finalTitle = pageTitle.isEmpty ? String(cleanText.prefix(50)) : pageTitle
        return VideoParseResult(
            platform: .weibo,
            title: finalTitle.isEmpty ? "微博内容" : finalTitle,
            author: str(user, "screen_name"),
            authorId: (user?["id"] as? Int).map { String($0) } ?? "",
            coverUrl: cover,
            captionText: cleanText,
            durationSeconds: nil,
            sourceUrl: link.url,
            options: options,
            notice: ""
        )
    }

    private static func resolveBestPic(pic: [String: Any], headers: [String: String]) async -> (url: String, size: Int64) {
        let directRaw = [
            str(pic["largest"] as? [String: Any], "url"),
            str(pic["large"] as? [String: Any], "url"),
            str(pic, "url")
        ].filter { !$0.isEmpty }.map(HTTPClient.secureURL)

        guard let fallback = directRaw.first else { return ("", -1) }

        var candidates: [String] = []
        var seen = Set<String>()
        for base in directRaw {
            for spec in ["orj1080", "mw2000", "large"] {
                let rewritten = rewriteSize(url: base, spec: spec)
                if seen.insert(rewritten).inserted { candidates.append(rewritten) }
            }
            if seen.insert(base).inserted { candidates.append(base) }
        }

        let probed = await withTaskGroup(of: (String, Int64).self) { group in
            for u in candidates {
                group.addTask {
                    let size = await probeImageSize(url: u, headers: headers)
                    return (u, size)
                }
            }
            var res: [(String, Int64)] = []
            for await item in group { res.append(item) }
            return res
        }

        if let best = probed.filter({ $0.1 > 0 }).max(by: { $0.1 < $1.1 }) {
            return best
        }
        return (fallback, -1)
    }

    private static func rewriteSize(url: String, spec: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "^(https?://[^/]+)/[^/]+/(.+)$") else { return url }
        let range = NSRange(url.startIndex..<url.endIndex, in: url)
        guard let m = regex.firstMatch(in: url, range: range),
              m.numberOfRanges == 3,
              let r1 = Range(m.range(at: 1), in: url),
              let r2 = Range(m.range(at: 2), in: url) else {
            return url
        }
        return "\(url[r1])/\(spec)/\(url[r2])"
    }

    private static func probeImageSize(url: String, headers: [String: String]) async -> Int64 {
        guard let resp = try? await HTTPClient.request(url: url, method: "HEAD", headers: headers, timeout: 3),
              (200...299).contains(resp.statusCode) else {
            return -1
        }
        if let ct = resp.header("Content-Type")?.lowercased(), !ct.hasPrefix("image/") {
            return -1
        }
        if let lenStr = resp.header("Content-Length"), let len = Int64(lenStr.trimmingCharacters(in: .whitespaces)) {
            return len
        }
        return -1
    }

    private static func mid2id(_ mid: String) -> String {
        let reversed = String(mid.reversed())
        guard !reversed.isEmpty else { return "" }
        let chars = Array(reversed)
        let chunkCount = (chars.count + 6) / 7
        var chunks: [String] = []
        for i in 0..<chunkCount {
            let start = i * 7
            let end = min(start + 7, chars.count)
            let piece = String(chars[start..<end].reversed())
            var encoded = base62Encode(Int64(piece) ?? 0)
            if i < chunkCount - 1 && encoded.count < 4 {
                encoded = String(repeating: "0", count: 4 - encoded.count) + encoded
            }
            chunks.append(encoded)
        }
        return chunks.reversed().joined()
    }

    private static func base62Encode(_ number: Int64) -> String {
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        if number <= 0 { return "0" }
        var val = number
        var out: [Character] = []
        while val > 0 {
            out.append(alphabet[Int(val % 62)])
            val /= 62
        }
        return String(out.reversed())
    }

    private static func stripHTML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<br />", with: "\n")
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mediaHeaders(cookie: String) -> [String: String] {
        var h = [
            "User-Agent": HTTPClient.uaChrome,
            "Referer": referer
        ]
        if !cookie.isEmpty { h["Cookie"] = cookie }
        return h
    }

    private static func str(_ dict: [String: Any]?, _ key: String) -> String {
        guard let v = dict?[key] as? String, v != "null" else { return "" }
        return v.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
