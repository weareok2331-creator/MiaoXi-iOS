import Foundation

/// 快手解析器（移植自 CYQawa/YunX）：iOS UA 跟随重定向 + 提取 window.INIT_STATE
enum KuaishouParser {
    private static let defaultReferer = "https://v.kuaishou.com/"

    static func parse(link: DetectedVideoLink, cookie: String) async throws -> VideoParseResult {
        var headers = [
            "User-Agent": HTTPClient.uaIPhone,
            "Referer": defaultReferer
        ]
        if !cookie.isEmpty { headers["Cookie"] = cookie }

        let redirected = await HTTPClient.expandRedirect(url: link.url, headers: headers) ?? link.url
        let pageUrl = redirected.replacingOccurrences(of: "/fw/long-video/", with: "/fw/photo/")

        let resp = try await HTTPClient.request(url: pageUrl, headers: headers)
        try HTTPClient.requireSuccess(resp, what: "快手作品页")

        guard let initJson = HTTPClient.extractInlineJSON(html: resp.text, key: "window.INIT_STATE"),
              let data = initJson.data(using: .utf8),
              let initState = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError.parseFailed("快手页面未返回作品数据（可能触发风控或作品已删除）")
        }

        var foundPhoto: [String: Any]?
        for (_, value) in initState {
            if let dict = value as? [String: Any],
               let photo = dict["photo"] as? [String: Any] {
                foundPhoto = photo
                break
            }
        }
        guard let photo = foundPhoto else {
            throw ParseError.notFound("未找到快手作品内容，可能已被作者删除或设为私密")
        }

        let title = (photo["caption"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let author = (photo["userName"] as? String ?? "")
            .replacingOccurrences(of: "\u{3164}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let authorId = "\(photo["userId"] ?? "")"

        let videoUrl = firstURL(from: photo["mainMvUrls"] as? [[String: Any]])
        let coverUrl = firstURL(from: photo["coverUrls"] as? [[String: Any]]) ?? ""
        let imageUrls = extractAtlasImages(from: photo)

        var options: [MediaOption] = []
        if let videoUrl, !videoUrl.isEmpty {
            options.append(MediaOption(
                label: "无水印视频",
                kind: .video,
                fileExtension: "mp4",
                url: videoUrl,
                audioUrl: nil,
                quality: "原画",
                sizeBytes: nil,
                note: "免登录直出",
                headers: headers,
                audioHeaders: [:]
            ))
        }

        for (idx, imgUrl) in imageUrls.enumerated() {
            options.append(MediaOption(
                label: "图集原图 \(idx + 1)",
                kind: .image,
                fileExtension: "jpg",
                url: imgUrl,
                audioUrl: nil,
                quality: "原图",
                sizeBytes: nil,
                note: "第 \(idx + 1)/\(imageUrls.count) 张",
                headers: headers,
                audioHeaders: [:]
            ))
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("快手作品中未发现可下载的视频或图片")
        }

        let durationMs = photo["duration"] as? Int
        return VideoParseResult(
            platform: .kuaishou,
            title: title.isEmpty ? "快手作品" : title,
            author: author,
            authorId: authorId,
            coverUrl: coverUrl,
            captionText: title,
            durationSeconds: durationMs.map { $0 / 1000 },
            sourceUrl: link.url,
            options: options,
            notice: ""
        )
    }

    private static func firstURL(from list: [[String: Any]]?) -> String? {
        guard let list else { return nil }
        for item in list {
            if let url = item["url"] as? String, !url.isEmpty {
                return url
            }
        }
        return nil
    }

    private static func extractAtlasImages(from photo: [String: Any]) -> [String] {
        guard let extParams = photo["ext_params"] as? [String: Any],
              let atlas = extParams["atlas"] as? [String: Any],
              let cdnList = atlas["cdnList"] as? [[String: Any]],
              let cdn = cdnList.first?["cdn"] as? String, !cdn.isEmpty,
              let routes = atlas["list"] as? [String] else {
            return []
        }
        return routes.filter { !$0.isEmpty }.map { route in
            let trimmed = route.hasPrefix("/") ? String(route.dropFirst()) : route
            return "https://\(cdn)/\(trimmed)"
        }
    }
}
