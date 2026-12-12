import Foundation

enum LinkDetector {
    private static let trailingChars = CharacterSet(charactersIn: "。，,；;)]}\"'、！？…")

    private struct Rule {
        let platform: VideoPlatform
        let kind: String
        let regex: NSRegularExpression

        init(_ platform: VideoPlatform, _ kind: String, _ pattern: String) {
            self.platform = platform
            self.kind = kind
            self.regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
    }

    private static let urlRegex = try! NSRegularExpression(pattern: "https?://[^\\s]+", options: [.caseInsensitive])

    private static let rules: [Rule] = [
        // 抖音
        Rule(.douyin, "short", "v\\.douyin\\.com/[A-Za-z0-9_\\-]+"),
        Rule(.douyin, "short", "jx\\.douyin\\.com/[A-Za-z0-9_\\-]+"),
        Rule(.douyin, "video", "(?:www\\.)?douyin\\.com/(video|note)/(\\d{10,})"),
        Rule(.douyin, "video", "douyin\\.com/[^\\s]*[?&]modal_id=(\\d{10,})"),
        Rule(.douyin, "video", "iesdouyin\\.com/share/(?:slides|video|note)/(\\d{10,})"),
        Rule(.douyin, "video", "m\\.douyin\\.com/share/(?:slides|video|note)/(\\d{10,})"),
        Rule(.douyin, "video", "jingxuan\\.douyin\\.com/m/(?:slides|video|note)/(\\d{10,})"),

        // 小红书
        Rule(.xiaohongshu, "short", "xhslink\\.(?:com|cn)/[A-Za-z0-9._?%&+=/#@\\-]+"),
        Rule(.xiaohongshu, "note", "xiaohongshu\\.com/(?:explore|discovery/item|discovery)/([0-9a-zA-Z]{10,})"),

        // 快手
        Rule(.kuaishou, "short", "v\\.kuaishou\\.com/[A-Za-z\\d._?%&+\\-=/#]+"),
        Rule(.kuaishou, "photo", "(?:www\\.)?kuaishou\\.com/(?:short-video|fw/photo|fw/long-video)/([A-Za-z\\d]+)"),
        Rule(.kuaishou, "photo", "(?:www\\.)?kuaishou\\.com/f/([A-Za-z\\d]+)"),
        Rule(.kuaishou, "photo", "(?:v\\.m\\.)?chenzhongtech\\.com/fw/(?:photo|long-video)/([A-Za-z\\d]+)"),

        // 哔哩哔哩
        Rule(.bilibili, "short", "b23\\.tv/[A-Za-z\\d]+"),
        Rule(.bilibili, "short", "bili2233\\.cn/[A-Za-z\\d]+"),
        Rule(.bilibili, "video", "bilibili\\.com/video/(BV[0-9a-zA-Z]{10}|av\\d+)"),

        // 微博
        Rule(.weibo, "tv", "weibo\\.com/tv/show/\\d{4}:\\d+\\?mid=(\\d+)"),
        Rule(.weibo, "fid", "video\\.weibo\\.com/show\\?fid=(\\d+:\\d+)"),
        Rule(.weibo, "status", "weibo\\.cn/(?:status|statuses|detail)/([0-9a-zA-Z]+)"),
        Rule(.weibo, "status", "weibo\\.com/\\d+/([0-9a-zA-Z]{6,})"),

        // TikTok
        Rule(.tiktok, "video", "(?:vm|vt)\\.tiktok\\.com/[A-Za-z0-9_\\-]+"),
        Rule(.tiktok, "video", "(?:www\\.|m\\.)?tiktok\\.com/[^\\s]+"),

        // YouTube
        Rule(.youtube, "video", "youtu\\.be/([A-Za-z0-9_\\-]{11})"),
        Rule(.youtube, "video", "youtube\\.com/shorts/([A-Za-z0-9_\\-]{11})"),
        Rule(.youtube, "video", "youtube\\.com/live/([A-Za-z0-9_\\-]{11})"),
        Rule(.youtube, "video", "youtube\\.com/embed/([A-Za-z0-9_\\-]{11})"),
        Rule(.youtube, "video", "youtube\\.com/watch\\?[^\\s]*[?&]?v=([A-Za-z0-9_\\-]{11})"),

        // X / Twitter
        Rule(.twitter, "status", "(?:twitter\\.com|x\\.com)/([^/?#]+)/status(?:es)?/(\\d+)")
    ]

    static func extractFirstURL(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = urlRegex.firstMatch(in: trimmed, options: [], range: range),
              let r = Range(match.range, in: trimmed) else {
            return nil
        }
        return String(trimmed[r]).trimmingCharacters(in: trailingChars)
    }

    static func detect(in text: String) -> DetectedVideoLink? {
        guard let url = extractFirstURL(from: text) else { return nil }
        let range = NSRange(url.startIndex..<url.endIndex, in: url)
        for rule in rules {
            guard let match = rule.regex.firstMatch(in: url, options: [], range: range) else {
                continue
            }
            var capturedID = ""
            if match.numberOfRanges > 1 {
                for idx in stride(from: match.numberOfRanges - 1, through: 1, by: -1) {
                    let g = match.range(at: idx)
                    if g.location != NSNotFound, let r = Range(g, in: url) {
                        let s = String(url[r])
                        if !s.isEmpty {
                            capturedID = s
                            break
                        }
                    }
                }
            }
            let isShort = rule.kind == "short"
            return DetectedVideoLink(
                platform: rule.platform,
                kind: rule.kind,
                id: isShort ? "" : capturedID,
                url: url,
                isShortLink: isShort
            )
        }
        return nil
    }
}
