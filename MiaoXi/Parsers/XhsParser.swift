import Foundation

/// 小红书解析器（移植自 CYQawa/YunX）：
/// - explore / discovery 双路径解析，保留 xsec_token 查询串；
/// - 视频优先 H.265 无水印流；图集换算 sns-img-bd.xhscdn.com 原图并并发 HEAD 探测防 404。
enum XhsParser {
    private static let xhsHome = "https://www.xiaohongshu.com"
    private static let imageCDN = "https://sns-img-bd.xhscdn.com"
    private static let loginWallMarkers = ["/login", "website-login", "captcha"]
    private static let acceptHeader = "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8"

    static func validateCookie(_ cookie: String) async -> String? {
        guard !cookie.isEmpty else { return nil }
        guard let resp = try? await HTTPClient.request(
            url: "\(xhsHome)/explore",
            headers: exploreHeaders(cookie: cookie),
            timeout: 15
        ) else {
            return nil
        }
        if loginWallMarkers.contains(where: { resp.finalURL.contains($0) }) {
            return nil
        }
        return "小红书已登录"
    }

    static func parse(link: DetectedVideoLink, cookie: String) async throws -> VideoParseResult {
        do {
            return try await parseExplore(link: link, cookie: cookie)
        } catch let err as ParseError {
            if case .loginRequired = err { throw err }
            do {
                return try await parseDiscovery(link: link, cookie: cookie)
            } catch {
                throw error
            }
        } catch {
            return try await parseDiscovery(link: link, cookie: cookie)
        }
    }

    private static func parseExplore(link: DetectedVideoLink, cookie: String) async throws -> VideoParseResult {
        let query = queryString(from: link.url)
        let html = try await fetchPage(url: "\(xhsHome)/explore/\(link.id)\(query)", headers: exploreHeaders(cookie: cookie))
        let state = try extractInitialState(html: html)

        guard let noteRoot = state["note"] as? [String: Any],
              let detailMap = noteRoot["noteDetailMap"] as? [String: Any],
              let entry = detailMap[link.id] as? [String: Any],
              let note = entry["note"] as? [String: Any] else {
            throw ParseError.notFound("未能在小红书页面中找到该笔记内容")
        }

        let title = str(note, "title")
        let desc = str(note, "desc")
        let user = note["user"] as? [String: Any]
        let author = str(user, "nickname")
        let authorId = str(user, "userId")
        let rawImages = extractImageURLs(note["imageList"] as? [[String: Any]]) {
            let u = str($0, "urlDefault")
            return u.isEmpty ? str($0, "url") : u
        }

        return try await buildResult(
            note: note,
            link: link,
            title: title,
            desc: desc,
            author: author,
            authorId: authorId,
            rawImages: rawImages,
            preloadImages: [],
            cookie: cookie
        )
    }

    private static func parseDiscovery(link: DetectedVideoLink, cookie: String) async throws -> VideoParseResult {
        let query = queryString(from: link.url)
        let html = try await fetchPage(url: "\(xhsHome)/discovery/item/\(link.id)\(query)", headers: discoveryHeaders(cookie: cookie))
        let state = try extractInitialState(html: html)

        guard let noteDataRoot = state["noteData"] as? [String: Any],
              let innerData = noteDataRoot["data"] as? [String: Any],
              let note = innerData["noteData"] as? [String: Any] else {
            throw ParseError.notFound("小红书笔记可能已被删除或链接无效")
        }

        let title = str(note, "title")
        let desc = str(note, "desc")
        let user = note["user"] as? [String: Any]
        let author = str(user, "nickName").isEmpty ? str(user, "nickname") : str(user, "nickName")
        let authorId = str(user, "userId")

        let rawImages = extractImageURLs(note["imageList"] as? [[String: Any]]) {
            let u = str($0, "urlDefault")
            return u.isEmpty ? str($0, "url") : u
        }
        let preloadRoot = noteDataRoot["normalNotePreloadData"] as? [String: Any]
        let preloadImages = extractImageURLs(preloadRoot?["imagesList"] as? [[String: Any]]) {
            let u = str($0, "urlSizeLarge")
            return u.isEmpty ? str($0, "url") : u
        }

        return try await buildResult(
            note: note,
            link: link,
            title: title,
            desc: desc,
            author: author,
            authorId: authorId,
            rawImages: rawImages,
            preloadImages: preloadImages,
            cookie: cookie
        )
    }

    private static func buildResult(
        note: [String: Any],
        link: DetectedVideoLink,
        title: String,
        desc: String,
        author: String,
        authorId: String,
        rawImages: [String],
        preloadImages: [String],
        cookie: String
    ) async throws -> VideoParseResult {
        let headers = mediaHeaders(cookie: cookie)
        var options: [MediaOption] = []
        var cover = ""
        var notice = ""

        if let picked = pickVideo(note) {
            cover = watermarkFreeOrRaw((preloadImages.isEmpty ? rawImages : preloadImages).first ?? "")
            options.append(MediaOption(
                label: "无水印视频 · \(picked.quality)",
                kind: .video,
                fileExtension: "mp4",
                url: picked.url,
                audioUrl: nil,
                quality: picked.quality,
                sizeBytes: nil,
                note: picked.quality == "H.265" ? "原画去水印" : "清晰流",
                headers: headers,
                audioHeaders: [:]
            ))
        } else if note["video"] != nil {
            throw ParseError.parseFailed("检测到视频笔记但未能提取到直链，请刷新登录态后重试")
        } else {
            let resolved = await resolveWatermarkFreeImages(rawImages, headers: headers)
            cover = resolved.urls.first ?? ""
            for (idx, imgUrl) in resolved.urls.enumerated() {
                options.append(MediaOption(
                    label: "图集原图 \(idx + 1)",
                    kind: .image,
                    fileExtension: "jpg",
                    url: imgUrl,
                    audioUrl: nil,
                    quality: "原图",
                    sizeBytes: nil,
                    note: "第 \(idx + 1)/\(resolved.urls.count) 张",
                    headers: headers,
                    audioHeaders: [:]
                ))
            }
            if resolved.fallbackCount > 0 {
                notice = "其中 \(resolved.fallbackCount) 张图片在原图 CDN 不可用，已自动回退到原始地址。"
            }
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("小红书笔记中没有找到可下载的视频或图片")
        }

        return VideoParseResult(
            platform: .xiaohongshu,
            title: title.isEmpty ? (desc.isEmpty ? "小红书笔记" : String(desc.prefix(40))) : title,
            author: author,
            authorId: authorId,
            coverUrl: cover,
            captionText: desc.isEmpty ? title : desc,
            durationSeconds: nil,
            sourceUrl: link.url,
            options: options,
            notice: notice
        )
    }

    private static func fetchPage(url: String, headers: [String: String]) async throws -> String {
        let resp = try await HTTPClient.request(url: url, headers: headers)
        try HTTPClient.requireSuccess(resp, what: "小红书笔记页")
        if loginWallMarkers.contains(where: { resp.finalURL.contains($0) }) {
            throw ParseError.loginRequired(.xiaohongshu, "小红书要求登录后才能读取笔记，请在「账号」页内置网页登录一次即可（凭证仅存本机钥匙串）")
        }
        return resp.text
    }

    private static func extractInitialState(html: String) throws -> [String: Any] {
        guard let raw = HTTPClient.extractInlineJSON(html: html, key: "window.__INITIAL_STATE__") else {
            throw ParseError.parseFailed("小红书页面未包含笔记数据，可能需要登录或重新复制含 xsec_token 的完整链接")
        }
        let sanitized = raw.replacingOccurrences(of: "undefined", with: "null")
        guard let data = sanitized.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError.parseFailed("小红书页面数据解析失败")
        }
        return obj
    }

    private static func pickVideo(_ note: [String: Any]) -> (url: String, quality: String)? {
        guard let video = note["video"] as? [String: Any],
              let media = video["media"] as? [String: Any],
              let stream = media["stream"] as? [String: Any] else {
            return nil
        }
        let order: [(String, String)] = [
            ("h265", "H.265"),
            ("h264", "H.264"),
            ("av1", "AV1"),
            ("h266", "H.266")
        ]
        for (key, label) in order {
            guard let list = stream[key] as? [[String: Any]], let first = list.first else { continue }
            let url = str(first, "masterUrl").isEmpty ? str(first, "master_url") : str(first, "masterUrl")
            if !url.isEmpty {
                return (url, label)
            }
        }
        return nil
    }

    private static func resolveWatermarkFreeImages(
        _ rawItems: [String],
        headers: [String: String]
    ) async -> (urls: [String], fallbackCount: Int) {
        guard !rawItems.isEmpty else { return ([], 0) }
        return await withTaskGroup(of: (Int, String, Bool).self) { group in
            for (idx, raw) in rawItems.enumerated() {
                group.addTask {
                    let clean = watermarkFreeOrRaw(raw)
                    if clean == raw {
                        return (idx, raw, false)
                    }
                    let missing = await probeMissing(url: clean, headers: headers)
                    return missing ? (idx, raw, true) : (idx, clean, false)
                }
            }
            var pairs: [(Int, String, Bool)] = []
            for await item in group {
                pairs.append(item)
            }
            pairs.sort { $0.0 < $1.0 }
            let urls = pairs.map { $0.1 }
            let fallbacks = pairs.filter { $0.2 }.count
            return (urls, fallbacks)
        }
    }

    private static func probeMissing(url: String, headers: [String: String]) async -> Bool {
        guard let resp = try? await HTTPClient.request(url: url, method: "HEAD", headers: headers, timeout: 4) else {
            return false
        }
        return resp.statusCode == 404 || resp.statusCode == 410
    }

    private static func watermarkFreeOrRaw(_ raw: String) -> String {
        guard !raw.isEmpty,
              let schemeEnd = raw.range(of: "://")?.upperBound else { return raw }
        let afterScheme = raw[schemeEnd...]
        guard let slashIdx = afterScheme.firstIndex(of: "/") else { return raw }
        let path = String(afterScheme[afterScheme.index(after: slashIdx)...])
        let parts = path.split(separator: "/").dropFirst(2)
        let joined = parts.joined(separator: "/")
        let token = joined.split(separator: "!").first.map(String.init) ?? ""
        return token.isEmpty ? raw : "\(imageCDN)/\(token)"
    }

    private static func queryString(from url: String) -> String {
        guard let qIdx = url.firstIndex(of: "?") else { return "" }
        return String(url[qIdx...])
    }

    private static func exploreHeaders(cookie: String) -> [String: String] {
        var h = [
            "User-Agent": HTTPClient.uaChrome,
            "Accept": acceptHeader,
            "Referer": "\(xhsHome)/"
        ]
        if !cookie.isEmpty { h["Cookie"] = cookie }
        return h
    }

    private static func discoveryHeaders(cookie: String) -> [String: String] {
        var h = [
            "User-Agent": HTTPClient.uaIPhone,
            "Accept": acceptHeader,
            "Referer": "\(xhsHome)/",
            "Origin": xhsHome,
            "X-Requested-With": "XMLHttpRequest"
        ]
        if !cookie.isEmpty { h["Cookie"] = cookie }
        return h
    }

    private static func mediaHeaders(cookie: String) -> [String: String] {
        var h = [
            "User-Agent": HTTPClient.uaChrome,
            "Referer": "\(xhsHome)/"
        ]
        if !cookie.isEmpty { h["Cookie"] = cookie }
        return h
    }

    private static func extractImageURLs(_ list: [[String: Any]]?, pick: ([String: Any]) -> String) -> [String] {
        guard let list else { return [] }
        return list.map(pick).filter { !$0.isEmpty }
    }

    private static func str(_ dict: [String: Any]?, _ key: String) -> String {
        guard let val = dict?[key] as? String, val != "null" else { return "" }
        return val.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
