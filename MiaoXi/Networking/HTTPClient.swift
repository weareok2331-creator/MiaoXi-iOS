import Foundation

struct HTTPRawResponse {
    let statusCode: Int
    let data: Data
    let headers: [String: String]
    let finalURL: String
    let cookies: [HTTPCookie]

    var text: String {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    func cookieValue(named name: String) -> String? {
        cookies.first { $0.name == name }?.value
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum HTTPClient {
    static let uaChrome =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static let uaIPhone =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private static let sharedSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 120
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        return URLSession(configuration: cfg)
    }()

    private static let noRedirectDelegate = NoRedirectDelegate()

    private static let noRedirectSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        return URLSession(configuration: cfg, delegate: noRedirectDelegate, delegateQueue: nil)
    }()

    static func request(
        url urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        followRedirects: Bool = true,
        timeout: TimeInterval = 22
    ) async throws -> HTTPRawResponse {
        guard let url = URL(string: urlString) else {
            throw ParseError.parseFailed("无效的链接地址：\(urlString)")
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = method
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if let body {
            req.httpBody = body
        }

        let session = followRedirects ? sharedSession : noRedirectSession
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw ParseError.network("网络响应异常，请稍后重试")
            }
            var flatHeaders: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                flatHeaders[String(describing: k)] = String(describing: v)
            }
            let parsedCookies: [HTTPCookie]
            if let respURL = http.url {
                parsedCookies = HTTPCookie.cookies(withResponseHeaderFields: flatHeaders, for: respURL)
            } else {
                parsedCookies = []
            }
            return HTTPRawResponse(
                statusCode: http.statusCode,
                data: data,
                headers: flatHeaders,
                finalURL: http.url?.absoluteString ?? urlString,
                cookies: parsedCookies
            )
        } catch let err as ParseError {
            throw err
        } catch {
            throw ParseError.network("网络请求失败：\(error.localizedDescription)")
        }
    }

    static func getText(
        url: String,
        headers: [String: String] = [:],
        timeout: TimeInterval = 22
    ) async throws -> String {
        let resp = try await request(url: url, headers: headers, timeout: timeout)
        try requireSuccess(resp, what: "页面请求")
        return resp.text
    }

    static func getJSONObject(
        url: String,
        headers: [String: String] = [:],
        timeout: TimeInterval = 22
    ) async throws -> [String: Any] {
        let resp = try await request(url: url, headers: headers, timeout: timeout)
        try requireSuccess(resp, what: "接口请求")
        guard let obj = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any] else {
            throw ParseError.parseFailed("接口返回不是有效 JSON 数据")
        }
        return obj
    }

    static func postForm(
        url: String,
        form: [String: String],
        headers: [String: String] = [:],
        timeout: TimeInterval = 22
    ) async throws -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        let encoded = form.map { k, v -> String in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")

        var mergedHeaders = headers
        mergedHeaders["Content-Type"] = "application/x-www-form-urlencoded; charset=utf-8"

        let resp = try await request(
            url: url,
            method: "POST",
            headers: mergedHeaders,
            body: encoded.data(using: .utf8),
            timeout: timeout
        )
        try requireSuccess(resp, what: "提交请求")
        return resp.text
    }

    static func expandRedirect(url: String, headers: [String: String] = [:]) async -> String? {
        guard let resp = try? await request(url: url, headers: headers, followRedirects: false, timeout: 15) else {
            return nil
        }
        if (300...399).contains(resp.statusCode), let location = resp.header("Location"), !location.isEmpty {
            if let base = URL(string: url), let resolved = URL(string: location, relativeTo: base) {
                return resolved.absoluteString
            }
            return location
        }
        return resp.finalURL != url ? resp.finalURL : nil
    }

    static func requireSuccess(_ resp: HTTPRawResponse, what: String) throws {
        guard (200...299).contains(resp.statusCode) else {
            switch resp.statusCode {
            case 403, 418, 429:
                throw ParseError.blocked("\(what)触发平台风控（HTTP \(resp.statusCode)），请稍后再试或切换网络")
            case 404, 410:
                throw ParseError.notFound("目标内容不存在或已被删除（HTTP \(resp.statusCode)）")
            default:
                throw ParseError.network("\(what)失败（HTTP \(resp.statusCode)）")
            }
        }
    }

    static func secureURL(_ url: String) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("//") {
            return "https:\(trimmed)"
        }
        if trimmed.hasPrefix("http://") {
            return "https://" + trimmed.dropFirst("http://".count)
        }
        return trimmed
    }

    static func extractInlineJSON(html: String, key: String, stopAt: String = "</script>") -> String? {
        let escapedKey = NSRegularExpression.escapedPattern(for: key)
        let escapedStop = NSRegularExpression.escapedPattern(for: stopAt)
        let pattern = "\(escapedKey)\\s*=\\s*([\\s\\S]*?)\(escapedStop)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: range),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: html) else {
            return nil
        }
        var raw = String(html[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.hasSuffix(";") {
            raw.removeLast()
            raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw.isEmpty ? nil : raw
    }
}
