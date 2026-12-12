import SwiftUI

enum Theme {
    /// 暖纸白主背景（灵感源自秒取视频 #F7F5EF，自动适配深色模式）
    static let paper = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.078, green: 0.075, blue: 0.067, alpha: 1)
            : UIColor(red: 0.969, green: 0.961, blue: 0.937, alpha: 1)
    })

    /// 卡片表面
    static let card = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.125, green: 0.122, blue: 0.114, alpha: 1)
            : UIColor(red: 1.0, green: 0.996, blue: 0.984, alpha: 1)
    })

    /// 次级浅表面
    static let surfaceMuted = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.17, green: 0.165, blue: 0.155, alpha: 1)
            : UIColor(red: 0.935, green: 0.925, blue: 0.895, alpha: 1)
    })

    /// 墨黑主文字 / 主按钮底色
    static let ink = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.955, green: 0.945, blue: 0.92, alpha: 1)
            : UIColor(red: 0.09, green: 0.086, blue: 0.078, alpha: 1)
    })

    /// 墨黑按钮上的反白文字
    static let onInk = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.08, green: 0.075, blue: 0.067, alpha: 1)
            : UIColor(red: 0.98, green: 0.976, blue: 0.965, alpha: 1)
    })

    /// 辅助墨灰文字
    static let inkMute = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.65, green: 0.635, blue: 0.60, alpha: 1)
            : UIColor(red: 0.42, green: 0.405, blue: 0.375, alpha: 1)
    })

    /// 细边框
    static let line = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.11)
            : UIColor(red: 0.09, green: 0.08, blue: 0.06, alpha: 0.10)
    })

    /// 朱红点缀色 (#F0511F)
    static let accent = Color(red: 0.941, green: 0.318, blue: 0.122)

    /// 碧绿成功色 (#1C7C54)
    static let brandGreen = Color(red: 0.110, green: 0.486, blue: 0.329)

    /// 暖琥珀提示色
    static let amber = Color(red: 0.82, green: 0.53, blue: 0.08)
}

struct PaperCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Theme.line, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.05), radius: 14, x: 0, y: 6)
    }
}

extension View {
    func paperCard(cornerRadius: CGFloat = 18) -> some View {
        modifier(PaperCardModifier(cornerRadius: cornerRadius))
    }
}
