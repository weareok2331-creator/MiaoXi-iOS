import SwiftUI
import WebKit

private struct LoginWebViewRepresentable: UIViewRepresentable {
    let url: URL
    let userAgent: String
    let webViewRef: (WKWebView) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = userAgent
        webViewRef(webView)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct WebLoginSheet: View {
    let platform: VideoPlatform
    let onSuccess: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var accountStore: AccountStore

    @State private var webView: WKWebView?
    @State private var isChecking = false
    @State private var feedback: String?

    private var domainFilter: String {
        switch platform {
        case .bilibili: return "bilibili.com"
        case .xiaohongshu: return "xiaohongshu.com"
        default: return ""
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let msg = feedback {
                    Text(msg)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Theme.accent)
                }

                if let url = platform.loginURL {
                    LoginWebViewRepresentable(
                        url: url,
                        userAgent: platform == .xiaohongshu ? HTTPClient.uaChrome : HTTPClient.uaIPhone
                    ) { wv in
                        DispatchQueue.main.async { self.webView = wv }
                    }
                } else {
                    Spacer()
                    Text("该平台无需登录")
                    Spacer()
                }
            }
            .navigationTitle("登录 \(platform.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        captureAndVerifyCookies()
                    } label: {
                        if isChecking {
                            ProgressView()
                        } else {
                            Text("完成登录").bold()
                        }
                    }
                    .disabled(isChecking)
                }
            }
        }
    }

    private func captureAndVerifyCookies() {
        guard let wv = webView else { return }
        isChecking = true
        feedback = nil

        wv.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let matched = cookies.filter { $0.domain.lowercased().contains(domainFilter) }
            let cookieHeader = matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")

            Task { @MainActor in
                if cookieHeader.isEmpty {
                    isChecking = false
                    feedback = "未读取到登录凭证，请先在下方网页完成登录后再点「完成登录」"
                    return
                }

                if let name = await ParserEngine.validateCookie(platform: platform, cookie: cookieHeader) {
                    accountStore.saveCookie(cookieHeader, displayName: name, for: platform)
                    isChecking = false
                    onSuccess()
                    dismiss()
                } else {
                    isChecking = false
                    feedback = "当前网页尚未登录成功，请完成登录/验证码后再点右上角「完成登录」"
                }
            }
        }
    }
}
