import Foundation

/// 抖音解析器（移植自开源项目 CYQawa/YunX 2026-12 最新方案）
/// 主路线：隐藏 WKWebView 跑完 acrawler 挑战并截取 XHR 详情 / SSR #RENDER_DATA / DOM 图集；
/// 回退路线：iesdouyin 移动端 SSR 页面 window._ROUTER_DATA。
enum DouyinParser {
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
                if (!text) {
                  try {
                    var r = xhr.response;
                    if (r) text = (typeof r === 'string') ? r : JSON.stringify(r);
                  } catch (e) { text = ''; }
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
      var now = Date.now();
      var unique = [];
      var imgs = document.querySelectorAll('img');
      for (var i = 0; i < imgs.length; i++) {
        var src = imgs[i].src || '';
        if (!src || src.indexOf('douyinpic.com') < 0 || src.indexOf('WEBPC_RELATED') >= 0) continue;
        if (src.indexOf('biz_tag=aweme_images') < 0 && src.indexOf('tplv-dy-aweme-images') < 0) continue;
        if (unique.indexOf(src) < 0) unique.push(src);
      }
      if (unique.length > 0) {
        if (!window.__mxDomFirst) {
          window.__mxDomFirst = now;
          window.__mxDomCount = unique.length;
          window.__mxDomStable = now;
        } else if (unique.length !== window.__mxDomCount) {
          window.__mxDomCount = unique.length;
          window.__mxDomStable = now;
        }
        if (now - window.__mxDomStable >= 1500 || now - window.__mxDomFirst >= 8000) return 'true';
      }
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
        function hookDetail() {
          var raw = window.__mxAwemeDetail || '';
          if (!raw) return null;
          try {
            var root = JSON.parse(raw);
            return root.aweme_detail || root.awemeDetail || (root.data && root.data.aweme_detail) || null;
          } catch (e) { return null; }
        }
        function readSsrDetail() {
          var node = document.querySelector('#RENDER_DATA');
          if (node && node.textContent) {
            try {
              var app = JSON.parse(decodeURIComponent(node.textContent)).app;
              if (app && app.videoDetail) return app.videoDetail;
            } catch (e) {}
          }
          try {
            if (window.SSR_RENDER_DATA && window.SSR_RENDER_DATA.app && window.SSR_RENDER_DATA.app.videoDetail) {
              return window.SSR_RENDER_DATA.app.videoDetail;
            }
          } catch (e) {}
          return null;
        }
        function imagesFrom(node) {
          if (!node || !node.length) return [];
          var list = [];
          for (var i = 0; i < node.length; i++) {
            var item = node[i];
            var u = firstUrl(item) || firstUrl(item.display_image) || firstUrl(item.owner_watermark_image);
            if (u) list.push(u);
          }
          return list;
        }
        function domWorkImages() {
          var seen = [];
          var all = document.querySelectorAll('img');
          for (var i = 0; i < all.length; i++) {
            var src = all[i].src || '';
            if (src.indexOf('douyinpic') < 0 || src.indexOf('WEBPC_RELATED') >= 0) continue;
            var ok = src.indexOf('biz_tag=aweme_images') >= 0 || src.indexOf('tplv-dy-aweme-images') >= 0;
            if (ok && seen.indexOf(src) < 0) seen.push(src);
          }
          return seen;
        }
        var hooked = hookDetail();
        var ssr = readSsrDetail();
        var images = imagesFrom(ssr && ssr.images);
        if (!images.length) images = imagesFrom(hooked && hooked.images);
        if (!images.length) images = imagesFrom(hooked && hooked.image_post_info && hooked.image_post_info.images);
        if (!images.length) images = domWorkImages();

        var v = (hooked && hooked.video) || (ssr && ssr.video) || null;
        var video = '';
        if (v) {
          video = firstUrl(v.play_addr) || firstUrl(v.playAddr) || firstUrl(v.play_addr_h264);
          if (!video && v.bit_rate && v.bit_rate.length) {
            for (var i = 0; i < v.bit_rate.length; i++) {
              var cand = firstUrl(v.bit_rate[i].play_addr);
              if (cand) { video = cand; break; }
            }
          }
          video = video.replace('/playwm/', '/play/');
        }
        var d = hooked || ssr;
        var author = '';
        if (d && d.author) author = d.author.nickname || d.author.unique_id || '';
        if (!author && d && d.authorInfo) author = d.authorInfo.nickname || d.authorInfo.nickName || '';
        var uid = '';
        if (d && d.author && d.author.uid) uid = String(d.author.uid);
        if (!uid && d && d.authorInfo && d.authorInfo.uid) uid = String(d.authorInfo.uid);
        var title = (d && d.desc) || '';
        if (!title) {
          var pt = document.title || '';
          var tail = pt.lastIndexOf(' - 抖音');
          if (tail > 0) pt = pt.substring(0, tail);
          title = pt;
        }
        var musicUrl = '';
        if (d && d.music) {
          musicUrl = firstUrl(d.music.play_url) || firstUrl(d.music.playUrl) || '';
        }
        var duration = 0;
        if (v && typeof v.duration === 'number') {
          duration = v.duration > 10000 ? Math.round(v.duration / 1000) : Math.round(v.duration);
        }
        var cover = (v && (firstUrl(v.origin_cover) || firstUrl(v.cover))) || (images[0] || '');
        return JSON.stringify({
          title: title,
          desc: (d && d.desc) || '',
          author: author,
          uid: uid,
          video: video,
          music: musicUrl,
          images: images,
          cover: cover,
          duration: duration
        });
      } catch (e) {
        return JSON.stringify({ error: String(e) });
      }
    })();
    """

    static func parse(link: DetectedVideoLink, cookie: String) async throws -> VideoParseResult {
        guard !link.id.isEmpty else {
            throw ParseError.parseFailed("未能从抖音链接中提取到作品 ID，请重新复制完整分享链接")
        }

        let pageType = link.url.lowercased().contains("/note/") ? "note" : "video"
        let pageUrl = "https://www.douyin.com/\(pageType)/\(link.id)"

        if let jsonStr = await HeadlessWebViewRunner.shared.loadAndExtract(
            url: pageUrl,
            userAgent: HTTPClient.uaChrome,
            readyCheckJS: readyCheckJS,
            extractJS: extractJS,
            documentStartScripts: [xhrDetailHookJS],
            timeoutSeconds: 38
        ), let result = parseWebViewJSON(jsonStr, link: link) {
            return result
        }

        // 回退到移动端分享页 SSR
        return try await parseShareFallback(link: link, pageType: pageType, cookie: cookie)
    }

    private static func parseWebViewJSON(_ jsonStr: String, link: DetectedVideoLink) -> VideoParseResult? {
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let err = obj["error"] as? String, !err.isEmpty {
            return nil
        }

        let images = (obj["images"] as? [String] ?? []).filter { !$0.isEmpty }
        let videoUrl = (obj["video"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let musicUrl = (obj["music"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !images.isEmpty || !videoUrl.isEmpty else { return nil }

        let title = (obj["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = (obj["desc"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let author = obj["author"] as? String ?? ""
        let uid = obj["uid"] as? String ?? ""
        let cover = obj["cover"] as? String ?? (images.first ?? "")
        let duration = obj["duration"] as? Int

        let headers = [
            "User-Agent": HTTPClient.uaChrome,
            "Referer": "https://www.douyin.com/"
        ]

        var options: [MediaOption] = []
        if !images.isEmpty {
            for (idx, imgUrl) in images.enumerated() {
                let ext = imgUrl.contains(".png") ? "png" : (imgUrl.contains(".webp") ? "webp" : "jpg")
                options.append(MediaOption(
                    label: "图集原图 \(idx + 1)",
                    kind: .image,
                    fileExtension: ext,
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
            options.append(MediaOption(
                label: "无水印原画视频",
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

        if !musicUrl.isEmpty {
            options.append(MediaOption(
                label: "原声配乐 MP3",
                kind: .audio,
                fileExtension: "mp3",
                url: musicUrl,
                audioUrl: nil,
                quality: "音频",
                sizeBytes: nil,
                note: "独立音频",
                headers: headers,
                audioHeaders: [:]
            ))
        }

        return VideoParseResult(
            platform: .douyin,
            title: title.isEmpty ? "抖音作品 \(link.id)" : title,
            author: author,
            authorId: uid,
            coverUrl: cover,
            captionText: desc.isEmpty ? title : desc,
            durationSeconds: (duration ?? 0) > 0 ? duration : nil,
            sourceUrl: link.url,
            options: options,
            notice: ""
        )
    }

    private static func parseShareFallback(link: DetectedVideoLink, pageType: String, cookie: String) async throws -> VideoParseResult {
        let shareUrl = "https://www.iesdouyin.com/share/\(pageType)/\(link.id)/"
        var reqHeaders = [
            "User-Agent": HTTPClient.uaIPhone,
            "Referer": "https://www.iesdouyin.com/"
        ]
        if !cookie.isEmpty { reqHeaders["Cookie"] = cookie }

        let html = try await HTTPClient.getText(url: shareUrl, headers: reqHeaders)
        guard let rawJson = HTTPClient.extractInlineJSON(html: html, key: "window._ROUTER_DATA"),
              let data = rawJson.data(using: .utf8),
              let router = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loaderData = router["loaderData"] as? [String: Any],
              let page = (loaderData["video_(id)/page"] as? [String: Any])
                ?? (loaderData["note_(id)/page"] as? [String: Any]),
              let videoInfoRes = (page["videoInfoRes"] as? [String: Any])
                ?? (page["video_info_res"] as? [String: Any]),
              let itemList = (videoInfoRes["item_list"] as? [[String: Any]])
                ?? (videoInfoRes["itemList"] as? [[String: Any]]),
              let item = itemList.first else {
            throw ParseError.blocked("抖音当前触发安全验证，请稍等几秒再试一次（确认该作品为公开状态）")
        }

        let title = item["desc"] as? String ?? "抖音作品 \(link.id)"
        let authorObj = item["author"] as? [String: Any]
        let author = authorObj?["nickname"] as? String ?? ""
        let uid = "\(authorObj?["uid"] ?? "")"

        var options: [MediaOption] = []
        var cover = ""

        if let images = item["images"] as? [[String: Any]], !images.isEmpty {
            for (idx, img) in images.enumerated() {
                let urls = (img["url_list"] as? [String]) ?? (img["urlList"] as? [String]) ?? []
                guard let u = urls.first, !u.isEmpty else { continue }
                if cover.isEmpty { cover = u }
                options.append(MediaOption(
                    label: "图集原图 \(idx + 1)",
                    kind: .image,
                    fileExtension: "jpg",
                    url: u,
                    audioUrl: nil,
                    quality: "原图",
                    sizeBytes: nil,
                    note: "",
                    headers: reqHeaders,
                    audioHeaders: [:]
                ))
            }
        } else if let video = item["video"] as? [String: Any],
                  let playAddr = (video["play_addr"] as? [String: Any]) ?? (video["playAddr"] as? [String: Any]),
                  let urls = (playAddr["url_list"] as? [String]) ?? (playAddr["urlList"] as? [String]),
                  let first = urls.first {
            let cleanUrl = first.replacingOccurrences(of: "playwm", with: "play")
            if let coverObj = video["cover"] as? [String: Any],
               let coverList = coverObj["url_list"] as? [String] {
                cover = coverList.first ?? ""
            }
            options.append(MediaOption(
                label: "无水印视频",
                kind: .video,
                fileExtension: "mp4",
                url: cleanUrl,
                audioUrl: nil,
                quality: "高清",
                sizeBytes: nil,
                note: "",
                headers: reqHeaders,
                audioHeaders: [:]
            ))
        }

        guard !options.isEmpty else {
            throw ParseError.parseFailed("未能在抖音页面中找到可下载的媒体流")
        }

        return VideoParseResult(
            platform: .douyin,
            title: title,
            author: author,
            authorId: uid,
            coverUrl: cover,
            captionText: title,
            durationSeconds: nil,
            sourceUrl: link.url,
            options: options,
            notice: ""
        )
    }
}
