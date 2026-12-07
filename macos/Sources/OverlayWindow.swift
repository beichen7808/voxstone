import AppKit

/// 屏幕底部的悬浮胶囊：深色半透明圆角背景 + 九宫格声波闪烁 + 居中实时文字 + 停止按钮
final class OverlayWindow: NSPanel {
    var onStop: (() -> Void)?

    private let textField = NSTextField(labelWithString: "")
    private let stopButton = NSButton()
    private var gridDots: [NSView] = []
    private var gridTimer: Timer?
    private let size = NSSize(width: 420, height: 64)

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        // 深色半透明圆角背景：比之前更透一点，但仍是深色
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 0.68).cgColor
        container.layer?.cornerRadius = size.height / 2
        container.layer?.masksToBounds = true
        contentView = container

        setupGrid(in: container)

        // 居中文字
        textField.frame = NSRect(x: 54, y: (size.height - 22) / 2, width: size.width - 108, height: 22)
        textField.textColor = .white
        textField.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        textField.alignment = .center
        textField.lineBreakMode = .byTruncatingHead
        textField.stringValue = "正在聆听…"
        container.addSubview(textField)

        // 右侧停止按钮
        stopButton.frame = NSRect(x: size.width - 50, y: (size.height - 26) / 2, width: 34, height: 26)
        stopButton.isBordered = false
        stopButton.wantsLayer = true
        stopButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.20).cgColor
        stopButton.layer?.cornerRadius = 13
        stopButton.attributedTitle = NSAttributedString(string: "停止", attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold)
        ])
        stopButton.target = self
        stopButton.action = #selector(stopTapped)
        container.addSubview(stopButton)
    }

    /// 3x3 小圆点，录音时错落闪烁，模拟声波跳动
    private func setupGrid(in container: NSView) {
        let dotSize: CGFloat = 4
        let gap: CGFloat = 2.5
        let total = dotSize * 3 + gap * 2
        let startX: CGFloat = 17
        let startY = (size.height - total) / 2

        for row in 0..<3 {
            for col in 0..<3 {
                let v = NSView(frame: NSRect(x: startX + CGFloat(col) * (dotSize + gap),
                                            y: startY + CGFloat(row) * (dotSize + gap),
                                            width: dotSize, height: dotSize))
                v.wantsLayer = true
                v.layer?.backgroundColor = NSColor.white.cgColor
                v.layer?.cornerRadius = dotSize / 2
                v.layer?.opacity = 0.3
                container.addSubview(v)
                gridDots.append(v)
            }
        }

        gridTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self else { return }
            for dot in self.gridDots {
                dot.layer?.opacity = Float.random(in: 0.15...1.0)
            }
        }
    }

    @objc private func stopTapped() {
        onStop?()
    }

    func updateText(_ text: String) {
        textField.stringValue = text.isEmpty ? "正在聆听…" : text
    }

    func showOnMainScreen() {
        // 跟随鼠标所在屏幕，保证胶囊出现在你正在操作的那块屏
        let mouse = NSEvent.mouseLocation
        let target = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen = target else {
            vlog("overlay: 没有可用屏幕，无法显示")
            return
        }
        let vf = screen.visibleFrame
        let origin = NSPoint(x: vf.midX - size.width / 2, y: vf.minY + 110)
        setFrameOrigin(origin)
        alphaValue = 0
        orderFrontRegardless()
        vlog("overlay: 已显示 frame=\(frame) screen=\(screen.frame)")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            animator().alphaValue = 1
        }
    }

    func hideAnimated() {
        gridTimer?.invalidate()
        gridTimer = nil
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            self?.orderOut(nil)
        }
    }
}
