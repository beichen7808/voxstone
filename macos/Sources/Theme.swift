import AppKit
import SwiftUI

/// 配色取自 UI 灵感：#263844 深蓝灰 / #A0A1A3 冷灰 / #F2743A 亮橙
enum Theme {
    // MARK: - 表面（深色为深蓝灰卡片，浅色为米白 + 白卡）

    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static let page = dynamic(light: NSColor(srgbRed: 0.945, green: 0.945, blue: 0.929, alpha: 0.42),
                              dark: NSColor(srgbRed: 0.102, green: 0.141, blue: 0.180, alpha: 0.62))
    static let card = dynamic(light: NSColor.white.withAlphaComponent(0.62),
                              dark: NSColor(srgbRed: 0.149, green: 0.220, blue: 0.267, alpha: 0.5))
    static let field = dynamic(light: NSColor(srgbRed: 0.984, green: 0.984, blue: 0.973, alpha: 1),
                               dark: NSColor(srgbRed: 0.184, green: 0.255, blue: 0.302, alpha: 1))
    static let inkFill = Color(nsColor: .darkGray)

    // MARK: - 文字

    static let ink = Color(nsColor: .labelColor)
    static let ink2 = Color(nsColor: .secondaryLabelColor)
    static let ink3 = dynamic(light: NSColor(srgbRed: 0.627, green: 0.631, blue: 0.639, alpha: 1),
                              dark: NSColor(srgbRed: 0.627, green: 0.631, blue: 0.639, alpha: 1))
    static let onInk = Color(nsColor: .white)

    // MARK: - 强调色：亮橙

    static let accent = dynamic(light: NSColor(srgbRed: 0.949, green: 0.455, blue: 0.227, alpha: 1),
                                dark: NSColor(srgbRed: 0.949, green: 0.455, blue: 0.227, alpha: 1))
    static let accentStrong = accent
    /// 强调色上的文字/图标色
    static let onAccent = dynamic(light: NSColor(srgbRed: 0.106, green: 0.141, blue: 0.176, alpha: 1),
                                  dark: NSColor(srgbRed: 0.106, green: 0.141, blue: 0.176, alpha: 1))
    static var accentSoft: Color { accent.opacity(0.14) }

    // MARK: - 功能色

    static let success = dynamic(light: NSColor(srgbRed: 0.616, green: 0.722, blue: 0.373, alpha: 1),
                                 dark: NSColor(srgbRed: 0.616, green: 0.722, blue: 0.373, alpha: 1))
    static let warning = accent
    static let danger = dynamic(light: NSColor(srgbRed: 0.878, green: 0.286, blue: 0.302, alpha: 1),
                                dark: NSColor(srgbRed: 0.898, green: 0.302, blue: 0.318, alpha: 1))

    // MARK: - 线条与阴影

    static let line = dynamic(light: NSColor(srgbRed: 0.862, green: 0.866, blue: 0.839, alpha: 1),
                              dark: NSColor(srgbRed: 0.255, green: 0.322, blue: 0.376, alpha: 1))

    static var cardBorder: LinearGradient {
        LinearGradient(colors: [line, line], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 卡片顶部玻璃高光
    static let glassSheen = dynamic(light: NSColor.white.withAlphaComponent(0.55),
                                    dark: NSColor.white.withAlphaComponent(0.09))

    static let shadow = dynamic(light: NSColor.black.withAlphaComponent(0.08),
                                dark: NSColor.black.withAlphaComponent(0.45))
}

/// 原生毛玻璃视图：用于侧边栏真实模糊
struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}
