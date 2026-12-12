import Foundation
import UIKit
import WebKit

/// 隐藏 WKWebView 执行器：对齐云析（YunX）的 HeadlessWebView 思路
/// - 挂载到当前窗口（1x1, alpha 0.01）以保证页面可见性判定与 JS 挑战脚本正常执行；
/// - 文档开始前注入 navigator.platform 对齐脚本与 XHR 详情钩子；
/// - 轮询 readyCheckJS，就绪后执行 extractJS 并销毁释放内存。
@MainActor
final class HeadlessWebViewRunner {
    static let shared = HeadlessWebViewRunner()
    private init() {}

    func loadAndExtract(
        url urlString: String,
        userAgent: String,
        readyCheckJS: String,
        extractJS: String,
        documentStartScripts: [String] = [],
        timeoutSeconds: Double = 36,
        pollIntervalMs: UInt64 = 350
    ) async -> String? {
        guard let url = URL(string: urlString) else { return nil }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all

        let controller = WKUserContentController()

        // 保持 navigator.platform 与桌面 Chrome UA 一致（避免抖音风控判定环境伪装）
        if userAgent.contains("Windows") {
            let platformScript = """
            (function(){
              try {
                Object.defineProperty(navigator, 'platform', {
                  get: function(){ return 'Win32'; },
                  configurable: true
                });
              } catch(e) {}
            })();
            """
            controller.addUserScript(
                WKUserScript(source: platformScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
        } else if userAgent.contains("Mac OS X") {
            let platformScript = """
            (function(){
              try {
                Object.defineProperty(navigator, 'platform', {
                  get: function(){ return 'MacIntel'; },
                  configurable: true
                });
              } catch(e) {}
            })();
            """
            controller.addUserScript(
                WKUserScript(source: platformScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
        }

        for script in documentStartScripts {
            controller.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
        }

        config.userContentController = controller

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        webView.customUserAgent = userAgent
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false

        let hostWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first

        hostWindow?.addSubview(webView)

        defer {
            webView.stopLoading()
            webView.configuration.userContentController.removeAllUserScripts()
            webView.removeFromSuperview()
        }

        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds))

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: pollIntervalMs * 1_000_000)
            if Task.isCancelled { return nil }

            let readyVal = await evalString(webView: webView, script: readyCheckJS)
            if readyVal == "true" {
                let extracted = await evalString(webView: webView, script: extractJS)
                return extracted
            }
        }

        return nil
    }

    private func evalString(webView: WKWebView, script: String) async -> String? {
        await withCheckedContinuation { cont in
            webView.evaluateJavaScript(script) { result, _ in
                if let str = result as? String {
                    cont.resume(returning: str)
                } else if let num = result as? NSNumber {
                    if CFGetTypeID(num) == CFBooleanGetTypeID() {
                        cont.resume(returning: num.boolValue ? "true" : "false")
                    } else {
                        cont.resume(returning: num.stringValue)
                    }
                } else if let obj = result,
                          JSONSerialization.isValidJSONObject(obj),
                          let data = try? JSONSerialization.data(withJSONObject: obj),
                          let json = String(data: data, encoding: .utf8) {
                    cont.resume(returning: json)
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }
}
