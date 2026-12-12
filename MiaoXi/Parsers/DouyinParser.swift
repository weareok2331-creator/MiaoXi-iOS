import Foundation

/// 抖音解析器 v1.1（零第三方服务器、免登录秒出）：
/// 1. 主路线（0.4s 极速直出）：访问 iesdouyin 移动端分享页捕获服务端下发的匿名 `ttwid` Cookie，
///    随即带 `Cookie: ttwid=...` + iPhone Safari UA 读取 `window._ROUTER_DATA` -> `videoInfoRes.item_list[0]`，
///    再通过 `aweme.snssdk.com/aweme/v1/play/` 探测 1080p/720p 无水印最高清直链（同时支持图集原图与原声 MP3）；
/// 2. 二线兜底：隐藏 WKWebView 注入 XHR 详情钩子 + SSR `#RENDER_DATA`。
enum DouyinParser {
    private actor TtwidCache {
        var value: String = ""
        func get() -> String { value }
        func set(_ newVal: String) { value = newVal }
        func clear() { value = "" }
    }

    private static let ttwidCache = TtwidCache()
    private static let iesReferer = "https://www.iesdouyin.com/"

    static func parse(link: DetectedVideoLink, cookie: String) async throws -> VideoParseResult {
        guard !link.id.isEmpty else {
            throw ParseError.parseFailed("未能从抖音链接中提取到作品 ID，请重新复制完整分享链接")
        }

        let pageType = link.url.lowercased().contains("/note/") ? "note" : "video"

        // 1. 极速主路线：iesdouyin 移动端 SSR + 自动捕获 ttwid Cookie（0.4s 直出，免登录）
        if let ssrResult = try? await parseIesDouyinSSR(link: link, pageType: pageType, userCookie: cookie) {
            return ssrResult
        }

        // 2. 二线兜底：隐藏 WKWebView
        let pageUrl = "https://www.douyin.com/\(pageType)/\(link.id)"
        if let jsonStr = await HeadlessWebViewRunner.shared.loadAndExtract(
            url: pageUrl,
            userAgent: HTTPClient.uaChrome,
            readyCheckJS: readyCheckJS,
            extractJS: extractJS,
            documentStartScripts: [xhrDetailHookJS],
            timeoutSeconds: 28
        ), let result = parseWebViewJSON(jsonStr, link: link) {
            return result
        }

        throw ParseError.blocked("抖音这条暂时未取到（可能为私密作品或临时风控），请确认是公开视频后再试一次")
    }

    // MARK: - 主路线：iesdouyin + ttwid 自动握手 SSR
    private static func parseIesDouyinSSR(
        link: DetectedVideoLink,
        pageType: String,
        userCookie: String
    ) async throws -> VideoParseResult {
        let shareUrl = "https://www.iesdouyin.com/share/\(pageType)/\(link.id)/"

        // 最多 2 轮：第 1 轮先尝试已有缓存 ttwid（若空则发一次握手拿 Set-Cookie: ttwid），
        // 若未出 videoInfoRes 则自动清空缓存重拿一枚新 ttwid 再试一次
        var lastHTML = ""
        for attempt in 0..<2 {
            var ttwid = await ttwidCache.get()
            if attempt == 1 || ttwid.isEmpty {
                let bootstrapResp = try await HTTPClient.request(
                    url: shareUrl,
                    headers: [
                        "User-Agent": HTTPClient.uaIPhone,
                        "Referer": iesReferer
                    ],
                    timeout: 15
                )
                if let fresh = extractTtwid(from: bootstrapResp), !fresh.isEmpty {
                    ttwid = fresh
                    await ttwidCache.set(fresh)
                }
                // 极少数情况首次响应就已含数据，直接复用
                if let item = extractRouterItem(from: bootstrapResp.text) {
                    return try await buildFromItem(item: item, link: link, shareUrl: shareUrl)
                }
            }

            var cookieParts: [String] = []
            if !ttwid.isEmpty { cookieParts.append("ttwid=\(ttwid)") }
            if !userCookie.isEmpty { cookieParts.append(userCookie) }

            var headers: [String: String] = [
                "User-Agent": HTTPClient.uaIPhone,
                "Referer": iesReferer
            ]
            if !cookieParts.isEmpty {
                headers["Cookie"] = cookieParts.joined(separator: "; ")
            }

            let resp = try await HTTPClient.request(url: shareUrl, headers: headers, timeout: 18)
            try HTTPClient.requireSuccess(resp, what: "抖音分享页")
            if let fresh = extractTtwid(from: resp), !fresh.isEmpty {
                await ttwidCache.set(fresh)
            }
            lastHTML = resp.text

            if let item = extractRouterItem(from: lastHTML) {
                return try await buildFromItem(item: item, link: link, shareUrl: shareUrl)
            }
            await ttwidCache.clear()
        }

        throw ParseError.parseFailed("抖音页面未返回作品详情（len=\(lastHTML.count)）")
    }

    private static func extractTtwid(from resp: HTTPRawResponse) -> String? {
        if let val = resp.cookieValue(named: "ttwid"), !val.isEmpty {
            return val
        }
        if let setCookie = resp.header("Set-Cookie"),
           let regex = try? NSRegularExpression(pattern: "ttwid=([^;\\s,]+)"),
           let m = regex.firstMatch(in: setCookie, range: NSRange(setCookie.startIndex..<setCookie.endIndex, in: setCookie)),
           m.numberOfRanges >= 2,
           let r = Range(m.range(at: 1), in: setCookie) {
            return String(setCookie[r])
        }
        return nil
    }

    private static func extractRouterItem(from html: String) -> [String: Any]? {
        guard let rawJson = HTTPClient.extractInlineJSON(html: html, key: "window._ROUTER_DATA"),
              let data = rawJson.data(using: .utf8),
              let router = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loaderData = router["loaderData"] as? [String: Any] else {
            return nil
        }

        let candidateKeys = ["video_(id)/page", "note_(id)/page"]
        for key in candidateKeys {
            if let page = loaderData[key] as? [String: Any],
               let videoInfoRes = (page["videoInfoRes"] as? [String: Any])
                ?? (page["video_info_res"] as? [String: Any]),
               let itemList = (videoInfoRes["item_list"] as? [[String: Any]])
                ?? (videoInfoRes["itemList"] as? [[String: Any]]),
               let first = itemList.first {
                return first
            }
        }
        return nil
    }

    private static func buildFromItem(
        item: [String: Any],
        link: DetectedVideoLink,
        shareUrl: String
    ) async throws -> VideoParseResult {
        let title = (item["desc"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let authorObj = item["author"] as? [String: Any]
        let author = (authorObj?["nickname"] as? String) ?? (authorObj?["unique_id"] as? String) ?? ""
        let uid = "\(authorObj?["uid"] ?? "")"
        let mediaHeaders = [
            "User-Agent": HTTPClient.uaIPhone,
            "Referer": shareUrl
        ]

        var options: [MediaOption] = []
        var cover = ""
        var durationSec: Int?

        if let images = item["images"] as? [[String: Any]], !images.isEmpty {
            for (idx, img) in images.enumerated() {
                let urls = (img["url_list"] as? [String]) ?? (img["urlList"] as? [String]) ?? []
                guard let u = urls.first, !u.isEmpty else { continue }
                if cover.isEmpty { cover = u }
                let ext = u.contains(".png") ? "png" : (u.contains(".webp") ? "webp" : "jpg")
                options.append(MediaOption(
                    label: "图集原图 \(idx + 1)",
                    kind: .image,
                    fileExtension: ext,
                    url: u,
                    audioUrl: nil,
                    quality: "原图",
                    sizeBytes: nil,
                    note: "第 \(idx + 1)/\(images.count) 张",
                    headers: mediaHeaders,
                    audioHeaders: [:]
                ))
            }
        } else if let video = item["video"] as? [String: Any] {
            if let coverObj = (video["origin_cover"] as? [String: Any]) ?? (video["cover"] as? [String: Any]),
               let coverList = (coverObj["url_list"] as? [String]) ?? (coverObj["urlList"] as? [String]) {
                cover = coverList.first ?? ""
            }
            if let dur = video["duration"] as? Int, dur > 0 {
                durationSec = dur > 10000 ? dur / 1000 : dur
            }

            let playAddr = (video["play_addr"] as? [String: Any]) ?? (video["playAddr"] as? [String: Any])
            let rawUrls = (playAddr?["url_list"] as? [String]) ?? (playAddr?["urlList"] as? [String]) ?? []
            let fallbackClean = rawUrls.first?.replacingOccurrences(of: "playwm", with: "play") ?? ""

            // 探测 1080p / 720p 无水印直链，取文件体积最大（最清晰）的一路
            if let videoId = extractVideoId(playAddr: playAddr, urls: rawUrls),
               let best = await probeBestWatermarkFreePlay(videoId: videoId, headers: mediaHeaders) {
                options.append(MediaOption(
                    label: "无水印原画 · \(best.ratio.uppercased())",
                    kind: .video,
                    fileExtension: "mp4",
                    url: best.url,
                    audioUrl: nil,
                    quality: best.ratio.uppercased(),
                    sizeBytes: best.size > 0 ? best.size : nil,
                    note: "免登录直出",
                    headers: mediaHeaders,
                    audioHeaders: [:]
                ))
            } else if !fallbackClean.isEmpty {
                options.append(MediaOption(
                    label: "无水印原画视频",
                    kind: .video,
                    fileExtension: "mp4",
                    url: fallbackClean,
                    audioUrl: nil,
                    quality: "原画",
                    sizeBytes: nil,
                    note: "免登录直出",
                    headers: mediaHeaders,
                    audioHeaders: [:]
                ))
            }
        }

        // 原声配乐 MP3
        if let music = item["music"] as? [String: Any],
           let playUrl = (music["play_url"] as? [String: Any]) ?? (music["playUrl"] as? [String: Any]),
           let mUrls = (playUrl["url_list"] as? [String]) ?? (playUrl["urlList"] as? [String]),
           let mUrl = mUrls.first, !mUrl.isEmpty {
            options.append(MediaOption(
                label: "原声配乐 MP3",
                kind: .audio,
                fileExtension: "mp3",
                url: mUrl,
                audioUrl: nil,
                quality: "MP3",
                sizeBytes: nil,
                note: "只要声音",
                headers: mediaHeaders,
                audioHeaders: [:]
            ))
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("抖音作品中没有可下载的媒体资源")
        }

        return VideoParseResult(
            platform: .douyin,
            title: title.isEmpty ? "抖音作品 \(link.id)" : title,
            author: author,
            authorId: uid,
            coverUrl: cover,
            captionText: title,
            durationSeconds: durationSec,
            sourceUrl: link.url,
            options: options,
            notice: ""
        )
    }

    private static func extractVideoId(playAddr: [String: Any]?, urls: [String]) -> String? {
        if let uri = playAddr?["uri"] as? String, !uri.isEmpty {
            return uri
        }
        guard let regex = try? NSRegularExpression(pattern: "[?&]video_id=([^&\\s]+)") else { return nil }
        for u in urls {
            let range = NSRange(u.startIndex..<u.endIndex, in: u)
            if let m = regex.firstMatch(in: u, range: range),
               m.numberOfRanges >= 2,
               let r = Range(m.range(at: 1), in: u) {
                return String(u[r])
            }
        }
        return nil
    }

    private static func probeBestWatermarkFreePlay(
        videoId: String,
        headers: [String: String]
    ) async -> (url: String, ratio: String, size: Int64)? {
        let ratios = ["1080p", "720p"]
        let probed = await withTaskGroup(of: (String, String, Int64)?.self) { group in
            for ratio in ratios {
                group.addTask {
                    let probeUrl = "https://aweme.snssdk.com/aweme/v1/play/?video_id=\(videoId)&ratio=\(ratio)&line=0"
                    var h = headers
                    h["Range"] = "bytes=0-1"
                    guard let resp = try? await HTTPClient.request(url: probeUrl, headers: h, timeout: 6),
                          (200...299).contains(resp.statusCode) else {
                        return nil
                    }
                    let ct = resp.header("Content-Type")?.lowercased() ?? ""
                    if !ct.isEmpty && !ct.contains("video") && !ct.contains("octet-stream") {
                        return nil
                    }
                    var totalSize: Int64 = -1
                    if let cr = resp.header("Content-Range"),
                       let slash = cr.lastIndex(of: "/") {
                        totalSize = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) ?? -1
                    } else if let cl = resp.header("Content-Length") {
                        totalSize = Int64(cl.trimmingCharacters(in: .whitespaces)) ?? -1
                    }
                    return (resp.finalURL.isEmpty ? probeUrl : resp.finalURL, ratio, totalSize)
                }
            }
            var res: [(String, String, Int64)] = []
            for await item in group {
                if let valid = item { res.append(valid) }
            }
            return res
        }
        return probed.max { $0.2 < $1.2 }
    }

    // MARK: - 二线兜底：隐藏 WKWebView
    private static let xhrDetailHookJS = """
    (function () {
      try {
        if (window.__mxDetailHookInstalled) return;
        window.__mxDetailHookInstalled = true;
        var rawOpen = XMLHttpRequest.prototype.open;
        var rawSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
          try { this.__mxUrl = String(url || ''); } catch (e) { this.__mxUrl = ''; }
          return rawOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function () {
          var xhr = this;
          try {
            xhr.addEventListener('load', function () {
              try {
                var url = xhr.__mxUrl || '';
                if (url.indexOf('aweme/v1/web/aweme/detail') < 0) return;
                if (xhr.status !== 200) return;
                var text = '';
                try { text = xhr.responseText || ''; } catch (e) { text = ''; }
                if (!text && xhr.response) {
                  text = (typeof xhr.response === 'string') ? xhr.response : JSON.stringify(xhr.response);
                }
                if (text) window.__mxAwemeDetail = text;
              } catch (e) {}
            });
          } catch (e) {}
          return rawSend.apply(this, arguments);
        };
      } catch (e) {}
    })();
    """

    private static let readyCheckJS = """
    (function () {
      var raw = window.__mxAwemeDetail;
      if (typeof raw === 'string' && raw.length > 0) return 'true';
      var rd = document.querySelector('#RENDER_DATA');
      if (rd && rd.textContent && rd.textContent.indexOf('videoDetail') >= 0) return 'true';
      return 'false';
    })();
    """

    private static let extractJS = """
    (function () {
      try {
        function firstUrl(node) {
          if (!node) return '';
          var list = node.url_list || node.urlList || null;
          if (list && list.length) return String(list[0] || '');
          return '';
        }
        var d = null;
        if (window.__mxAwemeDetail) {
          try {
            var root = JSON.parse(window.__mxAwemeDetail);
            d = root.aweme_detail || root.awemeDetail || (root.data && root.data.aweme_detail) || null;
          } catch (e) {}
        }
        if (!d) {
          var node = document.querySelector('#RENDER_DATA');
          if (node && node.textContent) {
            try { d = JSON.parse(decodeURIComponent(node.textContent)).app.videoDetail; } catch (e) {}
          }
        }
        if (!d) return JSON.stringify({ error: 'no_data' });
        var images = [];
        var rawImgs = d.images || (d.image_post_info && d.image_post_info.images) || [];
        for (var i = 0; i < rawImgs.length; i++) {
          var u = firstUrl(rawImgs[i]) || firstUrl(rawImgs[i].display_image);
          if (u) images.push(u);
        }
        var v = d.video || null;
        var video = '';
        if (v) {
          video = (firstUrl(v.play_addr) || firstUrl(v.playAddr) || '').replace('/playwm/', '/play/');
        }
        return JSON.stringify({
          title: d.desc || '',
          author: (d.author && (d.author.nickname || d.author.unique_id)) || '',
          uid: (d.author && d.author.uid) ? String(d.author.uid) : '',
          video: video,
          images: images,
          cover: (v && (firstUrl(v.origin_cover) || firstUrl(v.cover))) || (images[0] || '')
        });
      } catch (e) {
        return JSON.stringify({ error: String(e) });
      }
    })();
    """

    private static func parseWebViewJSON(_ jsonStr: String, link: DetectedVideoLink) -> VideoParseResult? {
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["error"] as? String ?? "").isEmpty else {
            return nil
        }
        let images = (obj["images"] as? [String] ?? []).filter { !$0.isEmpty }
        let videoUrl = (obj["video"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !images.isEmpty || !videoUrl.isEmpty else { return nil }

        let title = (obj["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let headers = ["User-Agent": HTTPClient.uaChrome, "Referer": "https://www.douyin.com/"]
        var options: [MediaOption] = []
        if !images.isEmpty {
            for (idx, u) in images.enumerated() {
                options.append(MediaOption(
                    label: "图集原图 \(idx + 1)", kind: .image, fileExtension: "jpg",
                    url: u, audioUrl: nil, quality: "原图", sizeBytes: nil,
                    note: "第 \(idx + 1)/\(images.count) 张", headers: headers, audioHeaders: [:]
                ))
            }
        } else {
            options.append(MediaOption(
                label: "无水印原画视频", kind: .video, fileExtension: "mp4",
                url: videoUrl, audioUrl: nil, quality: "原画", sizeBytes: nil,
                note: "WebView 直出", headers: headers, audioHeaders: [:]
            ))
        }
        return VideoParseResult(
            platform: .douyin,
            title: title.isEmpty ? "抖音作品 \(link.id)" : title,
            author: obj["author"] as? String ?? "",
            authorId: obj["uid"] as? String ?? "",
            coverUrl: obj["cover"] as? String ?? "",
            captionText: title,
            durationSeconds: nil,
            sourceUrl: link.url,
            options: options,
            notice: ""
        )
    }
}
