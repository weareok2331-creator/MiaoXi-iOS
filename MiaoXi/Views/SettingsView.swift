import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var accountStore: AccountStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager

    @State private var loginPlatform: VideoPlatform?
    @State private var manualCookiePlatform: VideoPlatform?
    @State private var manualCookieInput = ""
    @State private var confirmClearStorage = false
    @State private var statusBanner: String?

    var body: some View {
        NavigationStack {
            List {
                // 可选平台本地账号登录
                Section {
                    ForEach([VideoPlatform.bilibili, VideoPlatform.xiaohongshu]) { platform in
                        accountRow(for: platform)
                    }
                } header: {
                    Text("可选平台账号（仅存本机 iOS 钥匙串加密保存）")
                } footer: {
                    Text("抖音、快手、微博、TikTok、YouTube、X 均免登录直出。仅 B 站高清 1080P/4K 合轨与小红书需要可选登录；凭证绝不上传任何第三方服务器。")
                }

                // 行为设置
                Section("下载与偏好设置") {
                    Picker("多线程分片并发数", selection: $downloadManager.concurrencyLevel) {
                        Text("4 线程（省流）").tag(4)
                        Text("8 线程（推荐）").tag(8)
                        Text("12 线程（极速）").tag(12)
                    }
                    Toggle("下载完成后自动存入系统相册", isOn: $libraryStore.autoSaveToPhotos)
                        .tint(Theme.accent)
                    Toggle("存入相册后自动清理 App 副本（防双倍占空间）", isOn: $libraryStore.autoCleanAfterPhotosSave)
                        .tint(Theme.accent)
                    Toggle("回到 App 时自动检测剪贴板链接", isOn: $libraryStore.autoReadClipboard)
                        .tint(Theme.accent)
                }

                // 存储空间
                Section("本地存储") {
                    HStack {
                        Text("App 内部实际占用")
                        Spacer()
                        Text(libraryStore.formattedDiskUsage)
                            .foregroundStyle(libraryStore.diskUsageBytes == 0 ? Theme.brandGreen : Theme.inkMute)
                    }
                    Button(role: .destructive) {
                        confirmClearStorage = true
                    } label: {
                        Label("彻底清空 App 缓存与历史（不影响系统相册）", systemImage: "trash")
                    }
                }

                // 纯净与开源说明
                Section("关于 秒析 · MiaoXi") {
                    LabeledContent("版本", value: "v1.2.0（多线程极速版）")
                    LabeledContent("开源协议", value: "GNU AGPL-3.0")
                    LabeledContent("安全承诺", value: "零广告 · 零统计 · 零第三方 SDK")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("致谢与免责声明")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.ink)
                        Text("国内多平台解析逻辑移植自开源项目 CYQawa/YunX（AGPL-3.0），极简交互理念致敬秒取视频。本工具仅供个人学习研究与素材整理使用，请尊重原作者版权，勿用于商业侵权用途。")
                            .font(.caption)
                            .foregroundStyle(Theme.inkMute)
                    }
                    .padding(.vertical, 4)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .navigationTitle("账号与关于")
            .onAppear {
                libraryStore.recalculateDiskUsage()
            }
            .sheet(item: $loginPlatform) { platform in
                WebLoginSheet(platform: platform) {
                    statusBanner = "\(platform.displayName)登录状态已保存到本机钥匙串"
                }
            }
            .alert("手动粘贴 Cookie", isPresented: Binding(
                get: { manualCookiePlatform != nil },
                set: { if !$0 { manualCookiePlatform = nil } }
            )) {
                TextField("粘贴完整 Cookie 字符串", text: $manualCookieInput)
                Button("取消", role: .cancel) { manualCookieInput = "" }
                Button("校验并保存") {
                    guard let p = manualCookiePlatform else { return }
                    let raw = manualCookieInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    manualCookieInput = ""
                    Task {
                        let name = await ParserEngine.validateCookie(platform: p, cookie: raw)
                        accountStore.saveCookie(raw, displayName: name ?? "已手动保存", for: p)
                        statusBanner = name != nil ? "\(p.displayName)校验成功：\(name!)" : "Cookie 已保存（未能在线确认昵称）"
                    }
                }
            } message: {
                Text("Cookie 仅加密存于你的 iPhone 本地钥匙串，不会发送到任何外部服务器。")
            }
            .confirmationDialog("确认清空媒体库？", isPresented: $confirmClearStorage, titleVisibility: .visible) {
                Button("全部清空", role: .destructive) {
                    libraryStore.clearAllFiles()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("仅清除本 App 内部缓存副本，已写入 iPhone 系统相册的视频和图片不受影响。")
            }
            .alert("提示", isPresented: Binding(
                get: { statusBanner != nil },
                set: { if !$0 { statusBanner = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(statusBanner ?? "")
            }
        }
    }

    private func accountRow(for platform: VideoPlatform) -> some View {
        let loggedInName = accountStore.displayName(for: platform)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(platform.displayName)
                    .font(.headline)
                    .foregroundStyle(Theme.ink)
                Spacer()
                if let name = loggedInName {
                    Text(name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.brandGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Theme.brandGreen.opacity(0.14)))
                } else {
                    Text("未登录")
                        .font(.caption)
                        .foregroundStyle(Theme.inkMute)
                }
            }

            Text(platform.loginHint)
                .font(.caption)
                .foregroundStyle(Theme.inkMute)

            HStack(spacing: 10) {
                Button {
                    loginPlatform = platform
                } label: {
                    Text(loggedInName == nil ? "网页登录" : "重新登录")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.onInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Theme.ink))
                }
                .buttonStyle(.plain)

                Button {
                    manualCookiePlatform = platform
                } label: {
                    Text("手动贴 Cookie")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Theme.surfaceMuted))
                }
                .buttonStyle(.plain)

                if loggedInName != nil {
                    Spacer()
                    Button(role: .destructive) {
                        accountStore.removeCookie(for: platform)
                    } label: {
                        Text("退出")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
