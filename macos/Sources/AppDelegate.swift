import AppKit
import SwiftUI
import Speech
import AVFoundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var window: NSWindow?
    private var activationWindow: NSWindow?
    private var overlay: OverlayWindow?
    private let systemEngine = SpeechRecognizer()
    private let whisperEngine = WhisperEngine()
    private var currentEngine: RecognitionEngine?

    private var isRecording = false
    private var isStartingRecording = false
    private var pendingPartial = ""
    private var finishTimer: Timer?
    private var didWarnPermission = false
    private var targetApp: NSRunningApplication?
    private var recordingStartedAt: Date?
    private var usingWhisper = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        vlog("App 启动 bundle=\(Bundle.main.bundleIdentifier ?? "nil") 辅助功能=\(TextInjector.hasAccessibilityPermission)")
        if CommandLine.arguments.contains("--paste-test") {
            vlog("进入粘贴测试模式")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                TextInjector.paste("PASTE_TEST_OK_123")
            }
            return
        }

        setupStatusItem()
        setupSpeechCallbacks()
        applyAppearance()
        applyDockIcon()
        NotificationCenter.default.addObserver(forName: .appearanceChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applyAppearance()
        }
        NotificationCenter.default.addObserver(forName: .dockIconChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applyDockIcon()
        }

        HotkeyManager.shared.onPressed = { [weak self] in
            self?.toggleRecording()
        }
        HotkeyManager.shared.applyFromSettings()

        if isPreview {
            // 预览胶囊样式：不弹设置窗口，直接显示示例文字
            vlog("进入预览模式")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                self.showOverlay()
                self.overlay?.updateText("这是实时识别的文字，居中显示")
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                    self.overlay?.hideAnimated()
                    self.overlay = nil
                }
            }
        } else if !ActivationManager.shared.isActivated {
            showActivationWindow()
        } else {
            // 不再每次启动都弹设置窗口，避免抢占输入框焦点；首次启动才显示（静默启动时也不显示）
            if !UserDefaults.standard.bool(forKey: "didLaunchBefore") {
                UserDefaults.standard.set(true, forKey: "didLaunchBefore")
                if !Settings.shared.silentLaunch {
                    showMainWindow()
                }
            }
            // 未授权时自动拉起系统授权引导
            if !TextInjector.hasAccessibilityPermission {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    TextInjector.requestAccessibilityPermission()
                }
            }
            // 提前在后台加载 Whisper 模型，保证第一次说话就能实时出字
            if Settings.shared.usesWhisper {
                Task { @MainActor in
                    WhisperModelManager.shared.prepareInBackground(model: Settings.shared.whisperModel)
                    WhisperModelManager.shared.preparePreviewInBackground()
                    PunctuationRestorer.shared.prewarm()
                }
            }
        }
    }

    private var isPreview: Bool {
        ProcessInfo.processInfo.environment["VOICEINPUT_PREVIEW"] == "1"
            || CommandLine.arguments.contains("--preview")
    }

    func applicationWillTerminate(_ notification: Notification) {
        PunctuationRestorer.shared.shutdown()
    }

    /// 再次点开 App（Finder/Dock）时直接打开设置窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    // MARK: - 外观 / Dock

    private func applyAppearance() {
        switch Settings.shared.appearanceTheme {
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            NSApp.appearance = nil
        }
    }

    private func applyDockIcon() {
        NSApp.setActivationPolicy(Settings.shared.showDockIcon ? .regular : .accessory)
    }

    // MARK: - 菜单栏

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "语砚")
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        let openItem = NSMenuItem(title: "打开设置…", action: #selector(openSettings), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)
        let restartItem = NSMenuItem(title: "重启应用", action: #selector(relaunch), keyEquivalent: "")
        restartItem.target = self
        menu.addItem(restartItem)
        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "退出语砚", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.menu = menu
    }

    @objc private func openSettings() {
        showMainWindow()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    @objc private func relaunch() {
        let url = Bundle.main.bundleURL
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", url.path]
        try? task.run()
        NSApp.terminate(nil)
    }

    private func showActivationWindow() {
        if activationWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
                             styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
            w.title = "激活语砚"
            w.isReleasedWhenClosed = false
            w.center()
            w.contentView = NSHostingView(rootView: ActivationView(onActivated: { [weak self] in
                self?.activationWindow?.close()
                self?.activationWindow = nil
                self?.showMainWindow()
            }))
            activationWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        activationWindow?.makeKeyAndOrderFront(nil)
    }

    private func showMainWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 692),
                             styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "语砚设置"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isOpaque = false
            w.backgroundColor = .clear
            w.isReleasedWhenClosed = false
            w.center()
            w.contentView = NSHostingView(rootView: SettingsView())
            w.contentView?.wantsLayer = true
            w.contentView?.layer?.cornerRadius = 12
            w.contentView?.layer?.masksToBounds = true
            w.standardWindowButton(.closeButton)?.isHidden = true
            w.standardWindowButton(.miniaturizeButton)?.isHidden = true
            w.standardWindowButton(.zoomButton)?.isHidden = true
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 录音流程

    private func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        guard !isRecording, !isStartingRecording else { return }
        isStartingRecording = true
        targetApp = NSWorkspace.shared.frontmostApplication
        vlog("开始录音，目标 App=\(targetApp?.bundleIdentifier ?? "nil")")
        let whisperAllowed = Settings.shared.usesWhisper && EntitlementManager.shared.canUseWhisper
        let fellBack = Settings.shared.usesWhisper && !whisperAllowed
        if fellBack { vlog("Whisper 体验次数已用完，本次回退系统识别") }
        ensurePermissions(whisper: whisperAllowed) { [weak self] granted in
            guard let self else { return }
            self.isStartingRecording = false
            guard granted else {
                let need = whisperAllowed ? "麦克风" : "麦克风」和「语音识别"
                self.showAlert("需要「\(need)」权限。请到 系统设置 → 隐私与安全性 里授权后重试。")
                return
            }
            do {
                self.pendingPartial = ""
                self.usingWhisper = whisperAllowed
                let engine: RecognitionEngine = whisperAllowed ? self.whisperEngine : self.systemEngine
                self.wireCallbacks(for: engine)
                try engine.start()
                self.currentEngine = engine
                self.isRecording = true
                self.recordingStartedAt = Date()
                self.playCue("Tink")
                self.showOverlay()
                if self.targetApp?.bundleIdentifier == Bundle.main.bundleIdentifier {
                    vlog("警告: 开始录音时焦点在设置窗口，粘贴将没有目标")
                    self.overlay?.updateText("请先把光标点到输入框再说话")
                } else if fellBack {
                    self.overlay?.updateText("本月 Whisper 体验次数已用完，本次使用系统识别")
                }
            } catch {
                self.showAlert("启动录音失败：\(error.localizedDescription)")
            }
        }
    }

    private func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        let engine = currentEngine
        currentEngine = nil
        engine?.stop()
        playCue("Pop")

        finishTimer?.invalidate()
        if usingWhisper {
            // Whisper 需要先把整段音频转写完，给足时间；正常 1~3 秒会收到 onFinal
            finishTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.overlay?.updateText("转写超时，请重试")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    self.overlay?.hideAnimated()
                    self.overlay = nil
                }
            }
        } else {
            finishTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.finish(self.pendingPartial)
            }
        }
    }

    private func ensurePermissions(whisper: Bool, _ completion: @escaping (Bool) -> Void) {
        // Whisper 模式只需要麦克风；系统识别模式还需要语音识别授权
        if whisper {
            AVCaptureDevice.requestAccess(for: .audio) { micOk in
                DispatchQueue.main.async { completion(micOk) }
            }
            return
        }
        SFSpeechRecognizer.requestAuthorization { speechStatus in
            AVCaptureDevice.requestAccess(for: .audio) { micOk in
                DispatchQueue.main.async {
                    completion(speechStatus == .authorized && micOk)
                }
            }
        }
    }

    private func setupSpeechCallbacks() {
        wireCallbacks(for: systemEngine)
        wireCallbacks(for: whisperEngine)
    }

    private func wireCallbacks(for engine: RecognitionEngine) {
        engine.onPartial = { [weak self] text in
            guard let self else { return }
            self.pendingPartial = text
            self.overlay?.updateText(text)
        }
        engine.onFinal = { [weak self] text in
            guard let self else { return }
            self.finishTimer?.invalidate()
            self.finishTimer = nil
            self.finish(text)
        }
        engine.onError = { [weak self] message in
            self?.handleEngineError(message)
        }
        engine.onStatus = { [weak self] status in
            self?.overlay?.updateText(status)
        }
    }

    private func handleEngineError(_ message: String) {
        finishTimer?.invalidate()
        finishTimer = nil
        if Settings.shared.usesWhisper {
            // Whisper 出错时自动回退系统识别，避免用户完全用不了
            Settings.shared.recognitionEngine = "system"
            NotificationCenter.default.post(name: .recognitionEngineChanged, object: nil)
            overlay?.hideAnimated()
            overlay = nil
            showAlert("Whisper 转写失败：\(message)\n\n已自动切回系统识别，可以继续用快捷键说话。")
        } else {
            overlay?.updateText("识别出错：\(message)")
        }
    }

    private func showOverlay() {
        if overlay == nil {
            let o = OverlayWindow()
            o.onStop = { [weak self] in self?.stopRecording() }
            overlay = o
        }
        overlay?.updateText("")
        overlay?.showOnMainScreen()
    }

    private func finish(_ text: String) {
        finishTimer?.invalidate()
        finishTimer = nil

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingPartial = ""

        guard !trimmed.isEmpty else {
            vlog("finish: 文字为空，跳过粘贴")
            usingWhisper = false
            overlay?.hideAnimated()
            overlay = nil
            return
        }

        if usingWhisper {
            EntitlementManager.shared.recordWhisperUsage()
            usingWhisper = false
            NotificationCenter.default.post(name: .usageUpdated, object: nil)
        }
        UsageStats.shared.record(chars: trimmed.count,
                                 seconds: Date().timeIntervalSince(recordingStartedAt ?? Date()),
                                 app: targetApp?.localizedName ?? targetApp?.bundleIdentifier)
        recordingStartedAt = nil
        HistoryStore.shared.add(trimmed)
        WordLearner.shared.observe(trimmed)
        NotificationCenter.default.post(name: .usageUpdated, object: nil)

        // 开启 AI 润色时，先润色再上屏；失败自动回退原文
        if Settings.shared.aiEnabled && !Settings.shared.aiAPIKey.isEmpty {
            guard EntitlementManager.shared.canUseAI(for: trimmed.count) else {
                vlog("finish: AI 额度不足或免费版，跳过润色")
                deliver(trimmed)
                return
            }
            EntitlementManager.shared.recordUsage(trimmed.count)
            overlay?.updateText("正在润色…")
            vlog("finish: 开始 AI 润色，原文=【\(trimmed)】")
            AIPolisher.polish(trimmed) { [weak self] result in
                guard let self else { return }
                let polished = (try? result.get()) ?? trimmed
                let final = polished.trimmingCharacters(in: .whitespacesAndNewlines)
                vlog("finish: 润色结束 字数=\(final.count)")
                self.deliver(final.isEmpty ? trimmed : final)
            }
        } else {
            deliver(trimmed)
        }
    }

    private func deliver(_ text: String) {
        overlay?.hideAnimated()
        overlay = nil

        let processed = TextProcessor.apply(text)
        let trimmed = processed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let trusted = TextInjector.hasAccessibilityPermission
        let front = NSWorkspace.shared.frontmostApplication
        vlog("deliver: 文字=【\(trimmed)】 辅助功能=\(trusted) 前台=\(front?.bundleIdentifier ?? "nil") 目标=\(targetApp?.bundleIdentifier ?? "nil")")

        if !trusted {
            TextInjector.copyToClipboard(trimmed)
            vlog("deliver: 无辅助功能权限，文字已进剪贴板")
            if !didWarnPermission {
                didWarnPermission = true
                TextInjector.requestAccessibilityPermission()
                showAlert("文字已复制到剪贴板。\n\n自动粘贴需要「辅助功能」权限：请在 系统设置 → 隐私与安全性 → 辅助功能 里勾选「语砚」，然后重启本 App 再试。")
            }
            return
        }

        // 把焦点切回录音开始时的目标 App，再粘贴
        if let target = targetApp,
           target.bundleIdentifier != Bundle.main.bundleIdentifier,
           !target.isTerminated {
            if front?.processIdentifier != target.processIdentifier {
                vlog("deliver: 焦点不在目标 App，切回去再粘贴")
                target.activate(options: [.activateIgnoringOtherApps])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    TextInjector.paste(trimmed)
                    self.autoSendIfNeeded()
                }
            } else {
                TextInjector.paste(trimmed)
                autoSendIfNeeded()
            }
        } else {
            TextInjector.copyToClipboard(trimmed)
            vlog("deliver: 没有可用目标 App（当时焦点在设置窗口），文字已进剪贴板")
            showAlert("文字已复制到剪贴板。\n\n请先在任意输入框里点一下光标，再按快捷键说话，文字才会自动进到那个框里。")
        }
    }

    private func autoSendIfNeeded() {
        guard Settings.shared.autoSend else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            TextInjector.pressEnter()
        }
    }

    private func playCue(_ name: String) {
        guard Settings.shared.recordingSoundEnabled else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    private func showAlert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "语砚"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
