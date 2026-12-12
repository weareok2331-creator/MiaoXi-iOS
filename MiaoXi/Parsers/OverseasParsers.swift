import Foundation

// MARK: - TikTok（无水印高清/标清 + 原声 MP3 + 图集）
enum TikTokParser {
    private static let mirrors = ["https://www.tikwm.com", "https://tikwm.com"]

    static func parse(link: DetectedVideoLink) async throws -> VideoParseResult {
        var lastError: Error?
        let encoded = link.url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? link.url

        for host in mirrors {
            let apiUrl = "\(host)/api/?url=\(encoded)&hd=1&count=12"
            do {
                let json = try await HTTPClient.getJSONObject(
                    url: apiUrl,
                    headers: ["Accept": "application/json", "User-Agent": HTTPClient.uaChrome],
                    timeout: 20
                )
                guard (json["code"] as? Int) == 0,
                      let data = json["data"] as? [String: Any] else {
                    throw ParseError.parseFailed(json["msg"] as? String ?? "TikTok 解析失败")
                }

                var options: [MediaOption] = []
                let headers = ["User-Agent": HTTPClient.uaChrome]

                if let images = data["images"] as? [String], !images.isEmpty {
                    for (idx, imgUrl) in images.enumerated() where !imgUrl.isEmpty {
                        options.append(MediaOption(
                            label: "图集原图 \(idx + 1)",
                            kind: .image,
                            fileExtension: "jpg",
                            url: imgUrl,
                            audioUrl: nil,
                            quality: "原图",
                            sizeBytes: nil,
                            note: "第 \(idx + 1)/\(images.count) 张",
                            headers: headers,
                            audioHeaders: [:]
                        ))
                    }
                } else {
                    let hd = (data["hdplay"] as? String) ?? (data["wmplay_hd"] as? String) ?? ""
                    let sd = (data["play"] as? String) ?? (data["wmplay"] as? String) ?? ""
                    let hdSize = (data["hd_size"] as? Int64) ?? (data["hd_size"] as? Int).map { Int64($0) }
                    let sdSize = (data["size"] as? Int64) ?? (data["size"] as? Int).map { Int64($0) }

                    if !hd.isEmpty {
                        options.append(MediaOption(
                            label: "高清 · 无水印",
                            kind: .video,
                            fileExtension: "mp4",
                            url: hd,
                            audioUrl: nil,
                            quality: "HD",
                            sizeBytes: hdSize ?? sdSize,
                            note: "原画去水印",
                            headers: headers,
                            audioHeaders: [:]
                        ))
                    }
                    if !sd.isEmpty, sd != hd {
                        options.append(MediaOption(
                            label: "标准画质 · 无水印",
                            kind: .video,
                            fileExtension: "mp4",
                            url: sd,
                            audioUrl: nil,
                            quality: "SD",
                            sizeBytes: sdSize,
                            note: "体积更小",
                            headers: headers,
                            audioHeaders: [:]
                        ))
                    }
                }

                if let music = data["music"] as? String, !music.isEmpty {
                    options.append(MediaOption(
                        label: "原声 MP3",
                        kind: .audio,
                        fileExtension: "mp3",
                        url: music,
                        audioUrl: nil,
                        quality: "MP3",
                        sizeBytes: nil,
                        note: "只要声音",
                        headers: headers,
                        audioHeaders: [:]
                    ))
                }

                guard !options.isEmpty else {
                    throw ParseError.parseFailed("这条 TikTok 视频没有可下载的文件")
                }

                let title = (data["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let authorObj = data["author"] as? [String: Any]
                let author = (authorObj?["nickname"] as? String) ?? (authorObj?["unique_id"] as? String) ?? ""
                let cover = (data["origin_cover"] as? String) ?? (data["cover"] as? String) ?? ""
                let duration = data["duration"] as? Int

                return VideoParseResult(
                    platform: .tiktok,
                    title: title.isEmpty ? "TikTok 视频" : title,
                    author: author,
                    authorId: authorObj?["unique_id"] as? String ?? "",
                    coverUrl: cover,
                    captionText: title,
                    durationSeconds: duration,
                    sourceUrl: link.url,
                    options: options,
                    notice: ""
                )
            } catch {
                lastError = error
            }
        }

        throw lastError ?? ParseError.network("TikTok 解析服务暂时繁忙，请稍等几秒重试")
    }
}

// MARK: - YouTube v1.1（官方 InnerTube IOS 直连，零第三方服务器，直出 1440P60/1080P60 + 手机本地原生无损合轨；Piped 作备用）
enum YouTubeParser {
    private static let iosUA = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    private static let pipedInstances = [
        "https://api.piped.private.coffee",
        "https://pipedapi.ducks.party",
        "https://pipedapi.kavin.rocks"
    ]

    static func parse(link: DetectedVideoLink) async throws -> VideoParseResult {
        guard !link.id.isEmpty else {
            throw ParseError.parseFailed("没认出 YouTube 视频 ID，请粘贴完整链接")
        }

        // 1. 主路线：YouTube 官方 InnerTube IOS 直连（无第三方中转，支持 Shorts 与常规长视频，直出 1440P/1080P！）
        if let directResult = try? await parseViaInnerTubeIOS(videoId: link.id, sourceUrl: link.url) {
            return directResult
        }

        // 2. 备用路线：Piped 公开节点并发竞速
        if let pipedResult = try? await parseViaPiped(videoId: link.id, sourceUrl: link.url) {
            return pipedResult
        }

        throw ParseError.blocked("YouTube 这条暂时无法解析（请检查代理网络可直连 YouTube，或确认该视频不是会员/私密视频）")
    }

    private static func parseViaInnerTubeIOS(videoId: String, sourceUrl: String) async throws -> VideoParseResult {
        let bodyObj: [String: Any] = [
            "videoId": videoId,
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "20.10.4",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.2.22D82",
                    "hl": "zh-CN",
                    "gl": "US"
                ]
            ],
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: bodyObj)
        let resp = try await HTTPClient.request(
            url: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false",
            method: "POST",
            headers: [
                "User-Agent": iosUA,
                "Content-Type": "application/json",
                "Accept": "application/json"
            ],
            body: bodyData,
            timeout: 20
        )
        try HTTPClient.requireSuccess(resp, what: "YouTube 播放接口")

        guard let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let playability = root["playabilityStatus"] as? [String: Any],
              (playability["status"] as? String) == "OK",
              let streamingData = root["streamingData"] as? [String: Any] else {
            throw ParseError.blocked("YouTube InnerTube 未返回可播放状态")
        }

        let videoDetails = root["videoDetails"] as? [String: Any] ?? [:]
        let title = videoDetails["title"] as? String ?? "YouTube 视频"
        let author = videoDetails["author"] as? String ?? ""
        let durationSec = Int(videoDetails["lengthSeconds"] as? String ?? "")
        let thumbs = (videoDetails["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]] ?? []
        let cover = (thumbs.last?["url"] as? String) ?? "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"

        let formats = streamingData["formats"] as? [[String: Any]] ?? []
        let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
        let dlHeaders = ["User-Agent": iosUA]

        // 最佳 M4A 音频流（优先高码率 mp4a）
        let audioMP4s = adaptive.filter {
            let mime = ($0["mimeType"] as? String ?? "").lowercased()
            let u = $0["url"] as? String ?? ""
            return mime.contains("audio/mp4") && !u.isEmpty
        }
        let bestAudio = audioMP4s.max {
            (($0["bitrate"] as? Int) ?? 0) < (($1["bitrate"] as? Int) ?? 0)
        }
        let bestAudioURL = bestAudio?["url"] as? String

        var options: [MediaOption] = []

        // 1. 高清分轨自动合轨（同清晰度优先选 H.264 avc1 以保证 iPhone 相册 100% 兼容，兼容 2160p/1440p/1080p/720p）
        if let audioUrl = bestAudioURL, !audioUrl.isEmpty {
            var bestByLabel: [String: [String: Any]] = [:]
            for item in adaptive {
                let mime = (item["mimeType"] as? String ?? "").lowercased()
                let u = item["url"] as? String ?? ""
                let label = item["qualityLabel"] as? String ?? ""
                guard mime.contains("video/mp4"), !u.isEmpty, !label.isEmpty else { continue }
                if let existing = bestByLabel[label] {
                    if ytCodecScore(item) > ytCodecScore(existing) {
                        bestByLabel[label] = item
                    }
                } else {
                    bestByLabel[label] = item
                }
            }

            let sortedLabels = bestByLabel.keys.sorted { parseHeight($0) > parseHeight($1) }.prefix(4)
            for label in sortedLabels {
                guard let v = bestByLabel[label], let vUrl = v["url"] as? String else { continue }
                let mime = (v["mimeType"] as? String ?? "").lowercased()
                let codecTag = mime.contains("avc1") ? "H.264" : (mime.contains("av01") ? "AV1" : "MP4")
                let totalSize: Int64? = {
                    let vs = parseInt64(v["contentLength"]) ?? 0
                    let aSize = parseInt64(bestAudio?["contentLength"]) ?? 0
                    return vs > 0 ? vs + aSize : nil
                }()
                options.append(MediaOption(
                    label: "\(label) · 高清原画合轨",
                    kind: .video,
                    fileExtension: "mp4",
                    url: vUrl,
                    audioUrl: audioUrl,
                    quality: label,
                    sizeBytes: totalSize,
                    note: "\(codecTag) · 手机本地无损合轨",
                    headers: dlHeaders,
                    audioHeaders: dlHeaders
                ))
            }
        }

        // 2. 自带声音的单文件 MP4（如有）
        for item in formats {
            let mime = (item["mimeType"] as? String ?? "").lowercased()
            let u = item["url"] as? String ?? ""
            let label = item["qualityLabel"] as? String ?? "标清"
            guard mime.contains("video/mp4"), !u.isEmpty else { continue }
            options.append(MediaOption(
                label: "\(label) · 单文件直出",
                kind: .video,
                fileExtension: "mp4",
                url: u,
                audioUrl: nil,
                quality: label,
                sizeBytes: parseInt64(item["contentLength"]),
                note: "含声音快速下载",
                headers: dlHeaders,
                audioHeaders: [:]
            ))
        }

        // 3. 纯音频 M4A
        if let aUrl = bestAudioURL, !aUrl.isEmpty {
            let kbps = ((bestAudio?["bitrate"] as? Int) ?? 0) / 1000
            options.append(MediaOption(
                label: "纯音频 M4A",
                kind: .audio,
                fileExtension: "m4a",
                url: aUrl,
                audioUrl: nil,
                quality: "M4A",
                sizeBytes: parseInt64(bestAudio?["contentLength"]),
                note: kbps > 0 ? "\(kbps) kbps · 只要声音" : "只要声音",
                headers: dlHeaders,
                audioHeaders: [:]
            ))
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("YouTube 未返回可用 MP4 流")
        }

        return VideoParseResult(
            platform: .youtube,
            title: title,
            author: author,
            authorId: videoDetails["channelId"] as? String ?? "",
            coverUrl: cover,
            captionText: title,
            durationSeconds: durationSec,
            sourceUrl: sourceUrl,
            options: options,
            notice: "已直连 YouTube 官方源；选高清画质会自动下载画面与音轨并在本地无损合轨后写入系统相册。"
        )
    }

    private static func ytCodecScore(_ item: [String: Any]) -> Int {
        let mime = (item["mimeType"] as? String ?? "").lowercased()
        let bitrate = item["bitrate"] as? Int ?? 0
        // 优先 H.264 (avc1)，其次 HEVC/MP4，再其次 AV1（iPhone 16 Pro Max 原生全支持，但 H.264 相册兼容性最佳）
        let codecBonus = mime.contains("avc1") ? 1_000_000_000 : (mime.contains("hev") || mime.contains("hvc") ? 500_000_000 : 0)
        return codecBonus + bitrate
    }

    private static func parseViaPiped(videoId: String, sourceUrl: String) async throws -> VideoParseResult {
        let payload: [String: Any]? = await withTaskGroup(of: [String: Any]?.self) { group in
            for host in pipedInstances {
                group.addTask {
                    guard let obj = try? await HTTPClient.getJSONObject(
                        url: "\(host)/streams/\(videoId)",
                        headers: ["Accept": "application/json", "User-Agent": HTTPClient.uaChrome],
                        timeout: 12
                    ), obj["error"] == nil,
                          let streams = obj["videoStreams"] as? [[String: Any]], !streams.isEmpty else {
                        return nil
                    }
                    return obj
                }
            }
            for await result in group {
                if let valid = result {
                    group.cancelAll()
                    return valid
                }
            }
            return nil
        }

        guard let root = payload else {
            throw ParseError.blocked("Piped 备用线路不可用")
        }

        let videoStreams = root["videoStreams"] as? [[String: Any]] ?? []
        let audioStreams = root["audioStreams"] as? [[String: Any]] ?? []
        let headers = ["User-Agent": HTTPClient.uaChrome]
        let bestM4AAudio = audioStreams
            .filter { ($0["mimeType"] as? String ?? "").contains("audio/mp4") }
            .max { ($0["bitrate"] as? Int ?? 0) < ($1["bitrate"] as? Int ?? 0) }
        let bestAudioUrl = bestM4AAudio?["url"] as? String

        var options: [MediaOption] = []
        let muxed = videoStreams.filter {
            ($0["mimeType"] as? String ?? "").contains("video/mp4") && !($0["videoOnly"] as? Bool ?? false)
        }
        for s in muxed {
            if let u = s["url"] as? String, !u.isEmpty {
                let q = s["quality"] as? String ?? "720p"
                options.append(MediaOption(
                    label: "\(q) · 带声音直出", kind: .video, fileExtension: "mp4",
                    url: u, audioUrl: nil, quality: q,
                    sizeBytes: parseInt64(s["contentLength"]), note: "备用线路",
                    headers: headers, audioHeaders: [:]
                ))
            }
        }
        if let aUrl = bestAudioUrl, !aUrl.isEmpty {
            options.append(MediaOption(
                label: "纯音频 M4A", kind: .audio, fileExtension: "m4a",
                url: aUrl, audioUrl: nil, quality: "M4A",
                sizeBytes: parseInt64(bestM4AAudio?["contentLength"]), note: "只要声音",
                headers: headers, audioHeaders: [:]
            ))
        }
        guard !options.isEmpty else { throw ParseError.parseFailed("备用线路无可用清晰度") }

        return VideoParseResult(
            platform: .youtube,
            title: root["title"] as? String ?? "YouTube 视频",
            author: root["uploader"] as? String ?? "",
            authorId: "",
            coverUrl: root["thumbnailUrl"] as? String ?? "",
            captionText: root["title"] as? String ?? "",
            durationSeconds: root["duration"] as? Int,
            sourceUrl: sourceUrl,
            options: options,
            notice: ""
        )
    }

    private static func parseHeight(_ quality: String) -> Int {
        let digits = quality.prefix { $0.isNumber }
        return Int(digits) ?? 0
    }

    private static func parseInt64(_ val: Any?) -> Int64? {
        if let n = val as? Int64 { return n }
        if let n = val as? Int { return Int64(n) }
        if let s = val as? String { return Int64(s) }
        return nil
    }
}

// MARK: - X / Twitter v1.1（三源容灾：fxtwitter 主源 + X 官方 cdn.syndication 直连 + vxtwitter 兜底）
enum TwitterParser {
    static func parse(link: DetectedVideoLink) async throws -> VideoParseResult {
        guard let regex = try? NSRegularExpression(
            pattern: "(?:twitter\\.com|x\\.com)/([^/?#]+)/status(?:es)?/(\\d+)",
            options: [.caseInsensitive]
        ) else {
            throw ParseError.parseFailed("推文链接格式异常")
        }
        let range = NSRange(link.url.startIndex..<link.url.endIndex, in: link.url)
        guard let m = regex.firstMatch(in: link.url, range: range),
              m.numberOfRanges == 3,
              let rUser = Range(m.range(at: 1), in: link.url),
              let rId = Range(m.range(at: 2), in: link.url) else {
            throw ParseError.parseFailed("没认出推文链接，请点击 X 分享 → 复制链接")
        }

        let rawUser = String(link.url[rUser])
        let tweetId = String(link.url[rId])

        // 1. 主源：api.fxtwitter.com（免验证，多画质 MP4 / GIF / 原图全返回）
        if let res = try? await parseViaFxTwitter(user: rawUser, tweetId: tweetId, sourceUrl: link.url) {
            return res
        }

        // 2. 二线官方源：X 官方公开嵌入接口 cdn.syndication.twimg.com（零第三方依赖！）
        if let res = try? await parseViaSyndication(tweetId: tweetId, sourceUrl: link.url) {
            return res
        }

        // 3. 三线兜底：api.vxtwitter.com
        if let res = try? await parseViaVxTwitter(user: rawUser, tweetId: tweetId, sourceUrl: link.url) {
            return res
        }

        throw ParseError.notFound("这条推文取不到，可能是受保护账号、年龄/敏感限制或已删除")
    }

    private static func parseViaFxTwitter(user: String, tweetId: String, sourceUrl: String) async throws -> VideoParseResult {
        let pathUser = (user.lowercased() == "i" || user.lowercased() == "web") ? "i" : user
        let json = try await HTTPClient.getJSONObject(
            url: "https://api.fxtwitter.com/\(pathUser)/status/\(tweetId)",
            headers: ["Accept": "application/json", "User-Agent": HTTPClient.uaChrome],
            timeout: 16
        )
        guard let tweet = json["tweet"] as? [String: Any] else {
            throw ParseError.notFound("fxtwitter 未返回推文数据")
        }

        let media = tweet["media"] as? [String: Any]
        let allItems = (media?["all"] as? [[String: Any]])
            ?? ((media?["videos"] as? [[String: Any]] ?? []) + (media?["photos"] as? [[String: Any]] ?? []))

        let headers = ["User-Agent": HTTPClient.uaChrome]
        var options: [MediaOption] = []
        var cover = ""
        var durationSec: Int?

        let videoItems = allItems.filter {
            let t = ($0["type"] as? String ?? "").lowercased()
            return t == "video" || t == "gif"
        }

        var vIdx = 0
        var pIdx = 0
        for item in allItems {
            let type = (item["type"] as? String ?? "").lowercased()
            if type == "video" || type == "gif" {
                vIdx += 1
                if cover.isEmpty { cover = item["thumbnail_url"] as? String ?? "" }
                if durationSec == nil, let d = item["duration"] as? Double, d > 0 {
                    durationSec = Int(round(d))
                }

                // 优先列举 fxtwitter 返回的高低码率 MP4（去重并按码率降序）
                let formats = (item["formats"] as? [[String: Any]] ?? []).filter {
                    ($0["container"] as? String ?? "").lowercased() == "mp4" && !($0["url"] as? String ?? "").isEmpty
                }.sorted {
                    ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0)
                }

                if !formats.isEmpty {
                    let topFormats = formats.prefix(videoItems.count > 1 ? 1 : 2)
                    for (fIdx, fmt) in topFormats.enumerated() {
                        guard let u = fmt["url"] as? String else { continue }
                        let prefix = videoItems.count > 1 ? "视频 \(vIdx) · " : (type == "gif" ? "动图 GIF · " : "视频 · ")
                        let tier = fIdx == 0 ? "最高原画" : "标准画质"
                        let kbps = (fmt["bitrate"] as? Int ?? 0) / 1000
                        let res = (item["width"] as? Int).flatMap { w in (item["height"] as? Int).map { "\(w)×\($0)" } } ?? ""
                        let note = fIdx == 0 && !res.isEmpty ? res : (kbps > 0 ? "\(kbps) kbps" : "MP4")
                        options.append(MediaOption(
                            label: "\(prefix)\(tier)",
                            kind: .video,
                            fileExtension: "mp4",
                            url: u,
                            audioUrl: nil,
                            quality: fIdx == 0 ? "原画" : "标清",
                            sizeBytes: nil,
                            note: note,
                            headers: headers,
                            audioHeaders: [:]
                        ))
                    }
                } else if let directUrl = item["url"] as? String, !directUrl.isEmpty {
                    options.append(MediaOption(
                        label: videoItems.count > 1 ? "视频 \(vIdx) · 原画" : "视频 · 原画",
                        kind: .video,
                        fileExtension: "mp4",
                        url: directUrl,
                        audioUrl: nil,
                        quality: "原画",
                        sizeBytes: nil,
                        note: "MP4",
                        headers: headers,
                        audioHeaders: [:]
                    ))
                }
            } else if type == "photo" || type == "image" {
                pIdx += 1
                guard let imgUrl = item["url"] as? String, !imgUrl.isEmpty else { continue }
                if cover.isEmpty { cover = imgUrl }
                options.append(MediaOption(
                    label: "原图 \(pIdx)",
                    kind: .image,
                    fileExtension: "jpg",
                    url: imgUrl,
                    audioUrl: nil,
                    quality: "原图",
                    sizeBytes: nil,
                    note: "推文原图",
                    headers: headers,
                    audioHeaders: [:]
                ))
            }
        }

        // 若外层推文无媒体但引用了带媒体的推文（quote），自动解析引用推文
        if options.isEmpty, let quote = tweet["quote"] as? [String: Any],
           let qId = quote["id"] as? String, !qId.isEmpty, qId != tweetId {
            let qUser = (quote["author"] as? [String: Any])?["screen_name"] as? String ?? "i"
            return try await parseViaFxTwitter(user: qUser, tweetId: qId, sourceUrl: sourceUrl)
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("这条推文里没有视频或图片")
        }

        let text = (tweet["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let authorObj = tweet["author"] as? [String: Any]
        let name = authorObj?["name"] as? String ?? ""
        let screen = authorObj?["screen_name"] as? String ?? ""
        let author = screen.isEmpty ? name : "\(name) @\(screen)"

        return VideoParseResult(
            platform: .twitter,
            title: text.isEmpty ? "X 推文内容" : String(text.prefix(120)),
            author: author,
            authorId: screen,
            coverUrl: cover,
            captionText: text,
            durationSeconds: durationSec,
            sourceUrl: sourceUrl,
            options: options,
            notice: ""
        )
    }

    private static func parseViaSyndication(tweetId: String, sourceUrl: String) async throws -> VideoParseResult {
        // X 官方 embed token 简单计算公式（公开匿名嵌入接口）
        let idDouble = Double(tweetId) ?? 1.0
        let tokenVal = Int64((idDouble / 1e15) * Double.pi * 1e6)
        let token = String(abs(tokenVal), radix: 36)
        let url = "https://cdn.syndication.twimg.com/tweet-result?id=\(tweetId)&lang=zh-cn&token=\(token)"

        let json = try await HTTPClient.getJSONObject(
            url: url,
            headers: ["Accept": "application/json", "User-Agent": HTTPClient.uaChrome],
            timeout: 15
        )
        let details = json["mediaDetails"] as? [[String: Any]] ?? []
        let headers = ["User-Agent": HTTPClient.uaChrome]
        var options: [MediaOption] = []
        var cover = ""
        var durationSec: Int?

        for (idx, item) in details.enumerated() {
            let type = (item["type"] as? String ?? "").lowercased()
            if cover.isEmpty { cover = item["media_url_https"] as? String ?? "" }

            if type == "video" || type == "animated_gif" {
                let videoInfo = item["video_info"] as? [String: Any]
                if durationSec == nil, let ms = videoInfo?["duration_millis"] as? Int, ms > 0 {
                    durationSec = Int(round(Double(ms) / 1000.0))
                }
                let variants = (videoInfo?["variants"] as? [[String: Any]] ?? [])
                    .filter { ($0["content_type"] as? String ?? "").contains("video/mp4") && !($0["url"] as? String ?? "").isEmpty }
                    .sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
                if let best = variants.first, let bestUrl = best["url"] as? String {
                    options.append(MediaOption(
                        label: details.count > 1 ? "视频 \(idx + 1) · 原画" : "视频 · 原画",
                        kind: .video,
                        fileExtension: "mp4",
                        url: bestUrl,
                        audioUrl: nil,
                        quality: "原画",
                        sizeBytes: nil,
                        note: "X 官方直链",
                        headers: headers,
                        audioHeaders: [:]
                    ))
                }
            } else if type == "photo", let imgUrl = item["media_url_https"] as? String, !imgUrl.isEmpty {
                options.append(MediaOption(
                    label: "原图 \(idx + 1)",
                    kind: .image,
                    fileExtension: "jpg",
                    url: "\(imgUrl)?format=jpg&name=orig",
                    audioUrl: nil,
                    quality: "原图",
                    sizeBytes: nil,
                    note: "X 官方原图",
                    headers: headers,
                    audioHeaders: [:]
                ))
            }
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("官方嵌入接口未返回媒体")
        }

        let text = (json["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let userObj = json["user"] as? [String: Any]
        let name = userObj?["name"] as? String ?? ""
        let screen = userObj?["screen_name"] as? String ?? ""
        return VideoParseResult(
            platform: .twitter,
            title: text.isEmpty ? "X 推文内容" : String(text.prefix(120)),
            author: screen.isEmpty ? name : "\(name) @\(screen)",
            authorId: screen,
            coverUrl: cover,
            captionText: text,
            durationSeconds: durationSec,
            sourceUrl: sourceUrl,
            options: options,
            notice: ""
        )
    }

    private static func parseViaVxTwitter(user: String, tweetId: String, sourceUrl: String) async throws -> VideoParseResult {
        let pathUser = (user.lowercased() == "i" || user.lowercased() == "web") ? "i" : user
        let obj = try await HTTPClient.getJSONObject(
            url: "https://api.vxtwitter.com/\(pathUser)/status/\(tweetId)",
            headers: ["Accept": "application/json", "User-Agent": HTTPClient.uaChrome],
            timeout: 14
        )
        let extended = obj["media_extended"] as? [[String: Any]] ?? []
        let headers = ["User-Agent": HTTPClient.uaChrome]
        var options: [MediaOption] = []
        var cover = ""
        for (idx, item) in extended.enumerated() {
            let type = item["type"] as? String ?? ""
            let url = item["url"] as? String ?? ""
            guard !url.isEmpty else { continue }
            if cover.isEmpty { cover = (item["thumbnail_url"] as? String) ?? url }
            if type == "video" || type == "gif" {
                options.append(MediaOption(
                    label: "视频 \(idx + 1) · 原画", kind: .video, fileExtension: "mp4",
                    url: url, audioUrl: nil, quality: "原画", sizeBytes: nil,
                    note: "备用线路", headers: headers, audioHeaders: [:]
                ))
            } else if type == "image" {
                options.append(MediaOption(
                    label: "原图 \(idx + 1)", kind: .image, fileExtension: "jpg",
                    url: url, audioUrl: nil, quality: "原图", sizeBytes: nil,
                    note: "原图", headers: headers, audioHeaders: [:]
                ))
            }
        }
        guard !options.isEmpty else { throw ParseError.parseFailed("vxtwitter 无媒体") }
        let text = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return VideoParseResult(
            platform: .twitter,
            title: text.isEmpty ? "X 推文内容" : String(text.prefix(120)),
            author: obj["user_name"] as? String ?? "",
            authorId: obj["user_screen_name"] as? String ?? "",
            coverUrl: cover,
            captionText: text,
            durationSeconds: nil,
            sourceUrl: sourceUrl,
            options: options,
            notice: ""
        )
    }
}
