import AppKit
import SwiftUI
import QuartzCore

/// 以开关为圆心，用圆形遮罩在 0.5 秒内完成整窗明暗主题切换。
final class AppearanceTransition {
    static let shared = AppearanceTransition()

    private var isRunning = false
    private let duration: TimeInterval = 0.5

    func run(window: NSWindow,
             center: NSPoint,
             toDark: Bool,
             completion: @escaping () -> Void) {
        guard !isRunning, let content = window.contentView else {
            apply(toDark)
            completion()
            return
        }
        isRunning = true

        let bounds = content.bounds
        let snapshot = capture(content: content, bounds: bounds)

        // 先切换主题，再盖上旧主题快照，由圆形裁剪负责揭示新主题
        apply(toDark)

        let overlay = RevealOverlayView(frame: bounds)
        overlay.image = snapshot
        overlay.center = center
        overlay.maxRadius = farthestDistance(from: center, in: bounds) + 8
        overlay.expanding = toDark
        overlay.autoresizingMask = [.width, .height]
        content.addSubview(overlay, positioned: .above, relativeTo: nil)

        let start = CACurrentMediaTime()
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let progress = min(1, (CACurrentMediaTime() - start) / self.duration)
            overlay.progress = progress
            if progress >= 1 {
                timer.invalidate()
                overlay.removeFromSuperview()
                self.isRunning = false
                completion()
            }
        }
    }

    private func capture(content: NSView, bounds: NSRect) -> NSImage? {
        guard let rep = content.bitmapImageRepForCachingDisplay(in: bounds) else {
            return nil
        }
        content.cacheDisplay(in: bounds, to: rep)
        rep.size = bounds.size
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    private func apply(_ toDark: Bool) {
        Settings.shared.appearanceTheme = toDark ? "dark" : "light"
        NSApp.appearance = NSAppearance(named: toDark ? .darkAqua : .aqua)
        NotificationCenter.default.post(name: .appearanceChanged, object: nil)
    }

    private func farthestDistance(from point: NSPoint, in rect: NSRect) -> CGFloat {
        let corners = [
            NSPoint(x: rect.minX, y: rect.minY),
            NSPoint(x: rect.maxX, y: rect.minY),
            NSPoint(x: rect.minX, y: rect.maxY),
            NSPoint(x: rect.maxX, y: rect.maxY)
        ]
        return corners.map { hypot($0.x - point.x, $0.y - point.y) }.max() ?? 0
    }
}

private final class RevealOverlayView: NSView {
    var image: NSImage?
    var center: NSPoint = .zero
    var maxRadius: CGFloat = 0
    /// true: 圆洞扩散（浅色 → 深色）；false: 圆形收缩（深色 → 浅色）
    var expanding = true
    var progress: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let t = min(max(progress, 0), 1)
        let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        let radius = maxRadius * (expanding ? eased : 1 - eased)
        let circle = CGRect(x: center.x - radius,
                            y: center.y - radius,
                            width: radius * 2,
                            height: radius * 2)

        ctx.saveGState()
        if expanding {
            // 只保留圆外的旧画面，圆内露出已经切换好的新主题
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addEllipse(in: circle)
            ctx.addPath(path)
            ctx.clip(using: .evenOdd)
        } else {
            // 只保留圆内的旧画面，圆收缩后露出新主题
            ctx.addEllipse(in: circle)
            ctx.clip()
        }
        image.draw(in: bounds)
        ctx.restoreGState()
    }
}

/// 报告开关在窗口内容坐标系里的中心点
struct ThemeToggleCenterReader: NSViewRepresentable {
    var onChange: (NSPoint) -> Void

    func makeNSView(context: Context) -> ReporterView {
        let view = ReporterView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReporterView, context: Context) {
        view.onChange = onChange
    }

    final class ReporterView: NSView {
        var onChange: ((NSPoint) -> Void)?
        private var lastCenter: NSPoint = .zero

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        override func layout() {
            super.layout()
            report()
        }

        private func report() {
            guard let window else { return }
            // 窗口基准坐标（左下原点），与遮罩覆盖层的绘制坐标系一致
            let rectInWindow = convert(bounds, to: nil)
            let center = NSPoint(x: rectInWindow.midX, y: rectInWindow.midY)
            guard center != lastCenter else { return }
            lastCenter = center
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(center)
            }
        }
    }
}
