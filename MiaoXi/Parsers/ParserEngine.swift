import Foundation

enum ParserEngine {
    static func parse(text: String) async throws -> VideoParseResult {
        guard let detected = LinkDetector.detect(in: text) else {
            throw ParseError.unsupportedLink
        }

        let resolved: DetectedVideoLink
        if detected.isShortLink {
            resolved = await expandShortLink(detected)
        } else {
            resolved = detected
        }

        let cookie = await MainActor.run {
            AccountStore.shared.cookie(for: resolved.platform)
        }

        let rawResult: VideoParseResult
        switch resolved.platform {
        case .douyin:
            rawResult = try await DouyinParser.parse(link: resolved, cookie: cookie)
        case .kuaishou:
            rawResult = try await KuaishouParser.parse(link: resolved, cookie: cookie)
        case .bilibili:
            rawResult = try await BilibiliParser.parse(link: resolved, cookie: cookie)
        case .xiaohongshu:
            rawResult = try await XhsParser.parse(link: resolved, cookie: cookie)
        case .weibo:
            rawResult = try await WeiboParser.parse(link: resolved, cookie: cookie)
        case .tiktok:
            rawResult = try await TikTokParser.parse(link: resolved)
        case .youtube:
            rawResult = try await YouTubeParser.parse(link: resolved)
        case .twitter:
            rawResult = try await TwitterParser.parse(link: resolved)
        }

        return normalizeSecureURLs(rawResult)
    }

    static func validateCookie(platform: VideoPlatform, cookie: String) async -> String? {
        switch platform {
        case .bilibili:
            return await BilibiliParser.validateCookie(cookie)
        case .xiaohongshu:
            return await XhsParser.validateCookie(cookie)
        default:
            return nil
        }
    }

    private static func expandShortLink(_ link: DetectedVideoLink) async -> DetectedVideoLink {
        var current = link
        for _ in 0..<5 {
            let ua: String = (current.platform == .douyin || current.platform == .kuaishou)
                ? HTTPClient.uaIPhone
                : HTTPClient.uaChrome
            guard let next = await HTTPClient.expandRedirect(url: current.url, headers: ["User-Agent": ua]) else {
                return current
            }
            if let reidentified = LinkDetector.detect(in: next) {
                if !reidentified.isShortLink {
                    return reidentified
                }
                current = reidentified
            } else {
                return DetectedVideoLink(
                    platform: current.platform,
                    kind: current.kind,
                    id: current.id,
                    url: next,
                    isShortLink: false
                )
            }
        }
        return current
    }

    private static func normalizeSecureURLs(_ result: VideoParseResult) -> VideoParseResult {
        let fixedOptions = result.options.map { opt in
            MediaOption(
                label: opt.label,
                kind: opt.kind,
                fileExtension: opt.fileExtension,
                url: HTTPClient.secureURL(opt.url),
                audioUrl: opt.audioUrl.map { HTTPClient.secureURL($0) },
                quality: opt.quality,
                sizeBytes: opt.sizeBytes,
                note: opt.note,
                headers: opt.headers,
                audioHeaders: opt.audioHeaders
            )
        }
        return VideoParseResult(
            platform: result.platform,
            title: result.title,
            author: result.author,
            authorId: result.authorId,
            coverUrl: HTTPClient.secureURL(result.coverUrl),
            captionText: result.captionText,
            durationSeconds: result.durationSeconds,
            sourceUrl: result.sourceUrl,
            options: fixedOptions,
            notice: result.notice
        )
    }
}
