import Foundation

// MARK: - TikTok（沿用秒取视频极简无水印思路 + 支持图集与原声）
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

                // 若为图文滑块笔记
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

// MARK: - YouTube（沿用秒取视频 Piped 并发竞速 + iOS 原生 1080P+ 无损音视频合轨突破网页限制）
enum YouTubeParser {
    private static let instances = [
        "https://api.piped.private.coffee",
        "https://pipedapi.ducks.party",
        "https://pipedapi.kavin.rocks"
    ]

    static func parse(link: DetectedVideoLink) async throws -> VideoParseResult {
        guard !link.id.isEmpty else {
            throw ParseError.parseFailed("没认出 YouTube 视频 ID，请粘贴完整链接")
        }

        let payload = await fetchFirstValidInstance(videoId: link.id)
        guard let root = payload else {
            throw ParseError.blocked("YouTube 这条暂时未取到（平台近期在拦截匿名访问），请换一条视频或稍等一两分钟再试")
        }

        let videoStreams = root["videoStreams"] as? [[String: Any]] ?? []
        let audioStreams = root["audioStreams"] as? [[String: Any]] ?? []
        let headers = ["User-Agent": HTTPClient.uaChrome]

        // 选最佳 M4A 音频流（用于纯音频下载以及 1080P+ 原生合轨）
        let bestM4AAudio = audioStreams
            .filter { ($0["mimeType"] as? String ?? "").contains("audio/mp4") }
            .max { ($0["bitrate"] as? Int ?? 0) < ($1["bitrate"] as? Int ?? 0) }
        let bestAnyAudio = bestM4AAudio ?? audioStreams.max { ($0["bitrate"] as? Int ?? 0) < ($1["bitrate"] as? Int ?? 0) }
        let bestAudioUrl = bestAnyAudio?["url"] as? String

        var options: [MediaOption] = []

        // 1. 优先提供 1080P+ 高清原生自动合轨（突破网页版 720p 上限！）
        let videoOnlyMP4 = videoStreams
            .filter {
                let mime = $0["mimeType"] as? String ?? ""
                let vOnly = $0["videoOnly"] as? Bool ?? false
                let q = $0["quality"] as? String ?? ""
                return mime.contains("video/mp4") && vOnly && parseHeight(q) >= 720
            }
            .sorted { parseHeight($0["quality"] as? String ?? "") > parseHeight($1["quality"] as? String ?? "") }

        if let audioUrl = bestM4AAudio?["url"] as? String, !audioUrl.isEmpty {
            var addedHigh = Set<String>()
            for stream in videoOnlyMP4 {
                let q = stream["quality"] as? String ?? ""
                guard !q.isEmpty, addedHigh.insert(q).inserted, addedHigh.count <= 2,
                      let vUrl = stream["url"] as? String, !vUrl.isEmpty else { continue }
                let size = parseInt64(stream["contentLength"])
                options.append(MediaOption(
                    label: "\(q) · 高清合轨 MP4",
                    kind: .video,
                    fileExtension: "mp4",
                    url: vUrl,
                    audioUrl: audioUrl,
                    quality: q,
                    sizeBytes: size,
                    note: "手机本地无损合成声音",
                    headers: headers,
                    audioHeaders: headers
                ))
            }
        }

        // 2. 带声音单文件 MP4（最高 720p）
        let muxedMP4 = videoStreams
            .filter {
                let mime = $0["mimeType"] as? String ?? ""
                let vOnly = $0["videoOnly"] as? Bool ?? false
                let q = $0["quality"] as? String ?? ""
                return mime.contains("video/mp4") && !vOnly && parseHeight(q) > 0
            }
            .sorted { parseHeight($0["quality"] as? String ?? "") > parseHeight($1["quality"] as? String ?? "") }

        var addedMuxed = Set<String>()
        for stream in muxedMP4 {
            let q = stream["quality"] as? String ?? ""
            guard !q.isEmpty, addedMuxed.insert(q).inserted,
                  let vUrl = stream["url"] as? String, !vUrl.isEmpty else { continue }
            options.append(MediaOption(
                label: "\(q) · 带声音直出",
                kind: .video,
                fileExtension: "mp4",
                url: vUrl,
                audioUrl: nil,
                quality: q,
                sizeBytes: parseInt64(stream["contentLength"]),
                note: "单文件快速下载",
                headers: headers,
                audioHeaders: [:]
            ))
        }

        // 3. 纯音频
        if let aUrl = bestAudioUrl, !aUrl.isEmpty {
            let mime = bestAnyAudio?["mimeType"] as? String ?? ""
            let ext = mime.contains("mp4") ? "m4a" : (mime.contains("webm") ? "webm" : "mp3")
            let note = bestAnyAudio?["quality"] as? String ?? "只留声音"
            options.append(MediaOption(
                label: "纯音频 \(ext.uppercased())",
                kind: .audio,
                fileExtension: ext,
                url: aUrl,
                audioUrl: nil,
                quality: "音频",
                sizeBytes: parseInt64(bestAnyAudio?["contentLength"]),
                note: note,
                headers: headers,
                audioHeaders: [:]
            ))
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("该 YouTube 视频未获取到可下载清晰度")
        }

        return VideoParseResult(
            platform: .youtube,
            title: root["title"] as? String ?? "YouTube 视频",
            author: root["uploader"] as? String ?? "",
            authorId: "",
            coverUrl: root["thumbnailUrl"] as? String ?? "",
            captionText: root["title"] as? String ?? "",
            durationSeconds: root["duration"] as? Int,
            sourceUrl: link.url,
            options: options,
            notice: "1080P+ 选项会自动下载画面与音轨并在 iPhone 本地无损合轨后直存相册。"
        )
    }

    private static func fetchFirstValidInstance(videoId: String) async -> [String: Any]? {
        await withTaskGroup(of: [String: Any]?.self) { group in
            for host in instances {
                group.addTask {
                    guard let obj = try? await HTTPClient.getJSONObject(
                        url: "\(host)/streams/\(videoId)",
                        headers: ["Accept": "application/json", "User-Agent": HTTPClient.uaChrome],
                        timeout: 18
                    ) else {
                        return nil
                    }
                    if obj["error"] != nil { return nil }
                    guard let streams = obj["videoStreams"] as? [[String: Any]], !streams.isEmpty else {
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

// MARK: - X / Twitter（vxtwitter + fxtwitter 双源兜底，视频 / GIF / 原图一次全出）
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
        let paths = (rawUser.lowercased() == "i" || rawUser.lowercased() == "web")
            ? ["i/status/\(tweetId)"]
            : ["\(rawUser)/status/\(tweetId)", "i/status/\(tweetId)"]

        var data: [String: Any]?
        for path in paths {
            if let obj = try? await HTTPClient.getJSONObject(
                url: "https://api.vxtwitter.com/\(path)",
                headers: ["Accept": "application/json", "User-Agent": HTTPClient.uaChrome],
                timeout: 18
            ), obj["error"] == nil, (obj["media_extended"] != nil || obj["hasMedia"] as? Bool == true) {
                data = obj
                break
            }
        }

        guard let obj = data else {
            throw ParseError.notFound("这条推文取不到，可能是受保护账号、敏感限制或已删除")
        }

        let headers = ["User-Agent": HTTPClient.uaChrome]
        var options: [MediaOption] = []
        let extended = obj["media_extended"] as? [[String: Any]] ?? []
        let videoCount = extended.filter {
            let t = $0["type"] as? String ?? ""
            return t == "video" || t == "gif"
        }.count

        var cover = ""
        var durationSec: Int?

        for (idx, item) in extended.enumerated() {
            let type = item["type"] as? String ?? ""
            let url = item["url"] as? String ?? ""
            guard !url.isEmpty else { continue }
            if cover.isEmpty {
                cover = (item["thumbnail_url"] as? String) ?? url
            }
            if durationSec == nil, let ms = item["duration_millis"] as? Int, ms > 0 {
                durationSec = Int(round(Double(ms) / 1000.0))
            }

            if type == "video" || type == "gif" {
                let label = videoCount > 1 ? "视频 \(idx + 1) · 原画" : (type == "gif" ? "动图 GIF · MP4" : "视频 · 原画")
                options.append(MediaOption(
                    label: label,
                    kind: .video,
                    fileExtension: "mp4",
                    url: url,
                    audioUrl: nil,
                    quality: type == "gif" ? "GIF" : "原画",
                    sizeBytes: (item["size"] as? Int64) ?? (item["size"] as? Int).map { Int64($0) },
                    note: "免登录直出",
                    headers: headers,
                    audioHeaders: [:]
                ))
            } else if type == "image" {
                options.append(MediaOption(
                    label: "原图 \(idx + 1)",
                    kind: .image,
                    fileExtension: "jpg",
                    url: url,
                    audioUrl: nil,
                    quality: "原图",
                    sizeBytes: nil,
                    note: "推文原图",
                    headers: headers,
                    audioHeaders: [:]
                ))
            }
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("这条推文里没有包含视频或图片")
        }

        let text = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let userName = obj["user_name"] as? String ?? ""
        let screenName = obj["user_screen_name"] as? String ?? ""
        let author = screenName.isEmpty ? userName : "\(userName) @\(screenName)"

        return VideoParseResult(
            platform: .twitter,
            title: text.isEmpty ? "X 推文内容" : String(text.prefix(120)),
            author: author,
            authorId: screenName,
            coverUrl: cover,
            captionText: text,
            durationSeconds: durationSec,
            sourceUrl: link.url,
            options: options,
            notice: "转推引文内的视频不包含在内，如需下载请直接粘贴原推链接。"
        )
    }
}
