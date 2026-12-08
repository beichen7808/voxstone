import SwiftUI
import AppKit
import Carbon.HIToolbox

extension Notification.Name {
    static let usageUpdated = Notification.Name("usageUpdated")
}

/// 快捷键录制器：支持单键与组合键，并实时显示正在按下的修饰键
final class HotkeyRecorder: ObservableObject {
    @Published var isRecording = false
    @Published var liveDisplay = ""
    var onCapture: ((UInt32, UInt32) -> Void)?
    private var monitor: Any?

    func start() {
        guard !isRecording else { return }
        isRecording = true
        liveDisplay = ""
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }

            if event.type == .flagsChanged {
                let mods = HotkeyRecorder.translate(event.modifierFlags)
                self.liveDisplay = mods == 0 ? "" : Settings.modifiersSymbol(mods)
                return event
            }

            let mods = HotkeyRecorder.translate(event.modifierFlags)
            if mods == 0 && event.keyCode == UInt32(kVK_Escape) {
                self.stop()
                return nil
            }
            self.stop()
            self.onCapture?(UInt32(event.keyCode), mods)
            return nil
        }
    }

    func stop() {
        isRecording = false
        liveDisplay = ""
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }

    static func translate(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        return mods
    }

    deinit {
        stop()
    }
}

struct SettingsView: View {
    @StateObject private var recorder = HotkeyRecorder()
    @State private var hotKeyDisplay = Settings.shared.hotKeyDisplay
    @State private var autoSend = Settings.shared.autoSend
    @State private var statusMessage = ""
    @State private var hasAccessibility = TextInjector.hasAccessibilityPermission
    @State private var isTestingPaste = false

    @State private var todayChars = 0
    @State private var todayCount = 0
    @State private var totalChars = 0
    @State private var totalCount = 0
    @State private var todaySeconds: Double = 0
    @State private var totalSeconds: Double = 0
    @State private var savedSeconds: Double = 0
    @State private var averageSpeed: Double = 0
    @State private var activityDays: [UsageStats.DayPoint] = []
    @State private var appRows: [UsageStats.AppRow] = []
    @State private var historyItems: [HistoryItem] = []
    @State private var newWord = ""
    @State private var words: [String] = Settings.shared.customWords
    @State private var learnEnabled = WordLearner.shared.enabled
    @State private var candidates: [String] = WordLearner.shared.candidates
    @State private var micDevices: [AudioInputDevice] = []
    @State private var muteSpeaker = Settings.shared.muteSpeakerDuringRecording
    @State private var recognitionEngine = Settings.shared.recognitionEngine
    @State private var whisperModel = Settings.shared.whisperModel
    @StateObject private var whisperManager = WhisperModelManager.shared
    @State private var aiEnabled = Settings.shared.aiEnabled
    @State private var aiBaseURL = Settings.shared.aiBaseURL
    @State private var aiAPIKey = Settings.shared.aiAPIKey
    @State private var aiModel = Settings.shared.aiModel
    @State private var aiStyle = Settings.shared.aiStyle
    @State private var aiUseProxy = Settings.shared.aiUseProxy
    @State private var aiProxyURL = Settings.shared.aiProxyURL
    @State private var aiProxyToken = Settings.shared.aiProxyToken.isEmpty ? ActivationManager.shared.currentCode : Settings.shared.aiProxyToken
    @State private var aiTestMessage = ""
    @State private var isTestingAI = false
    @State private var selectedTab = 0
    @State private var hoveredTab: Int?
    @State private var showKey = false
    @State private var isDark = false
    @State private var isThemeAnimating = false
    @State private var themeToggleCenter: NSPoint = .zero
    @State private var hoveredSetting: String?
    @State private var hoveredStatus = false
    @State private var hoveringPlan = false
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var silentLaunch = Settings.shared.silentLaunch
    @State private var showDockIcon = Settings.shared.showDockIcon

    @State private var recordingSoundEnabled = Settings.shared.recordingSoundEnabled
    @State private var regexEnabled = Settings.shared.regexReplaceEnabled
    @State private var regexRules = Settings.shared.regexRules
    @State private var activationCode = ""
    @State private var activationMessage = ""
    @State private var checkingUpdate = false
    @State private var updateStatus = ""
    @State private var availableUpdate: UpdateInfo?
    @State private var updateFeed = Settings.shared.updateFeedURL
    @State private var betaEmail = Settings.shared.betaAppliedEmail
    @State private var betaFormOpen = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            VStack(spacing: 0) {
                if selectedTab == 0 {
                    overviewDashboard
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            switch selectedTab {
                            case 2:
                                recognitionCard
                                    .zIndex(1)
                                microphoneCard
                            case 3:
                                aiCard
                            case 4:
                                dictionaryCard
                            case 5:
                                statsPage
                            case 6:
                                historyCard
                            case 7:
                                subscriptionPage
                            case 8:
                                labPage
                            default:
                                aboutPage
                            }
                        }
                        .padding(20)
                    }
                    .defaultScrollAnchor(.top)
                    .id(selectedTab)
                }
                footer
            }
            .background(Theme.page)
        }
        .background {
            VisualEffectView(material: .underWindowBackground, blending: .behindWindow)
                .ignoresSafeArea()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .tint(Theme.accentStrong)
        .foregroundStyle(Theme.ink)
        .onAppear {
            refreshStats()
            launchAtLogin = LoginItem.isEnabled
            isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if Settings.shared.usesWhisper { ensureWhisperModel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .usageUpdated)) { _ in
            refreshStats()
        }
        .onReceive(NotificationCenter.default.publisher(for: .recognitionEngineChanged)) { _ in
            recognitionEngine = Settings.shared.recognitionEngine
        }
    }

    // MARK: - 顶部

    private struct SettingsTab: Identifiable {
        let id: Int
        let title: String
        let icon: String
    }

    private let tabs: [SettingsTab] = [
        SettingsTab(id: 0, title: "概览", icon: "chart.bar.fill"),
        SettingsTab(id: 2, title: "语音", icon: "waveform"),
        SettingsTab(id: 3, title: "AI 润色", icon: "sparkles"),
        SettingsTab(id: 4, title: "词典", icon: "character.book.closed"),
        SettingsTab(id: 5, title: "统计", icon: "calendar"),
        SettingsTab(id: 6, title: "历史", icon: "clock.arrow.circlepath"),
        SettingsTab(id: 7, title: "订阅", icon: "crown.fill"),
        SettingsTab(id: 8, title: "实验室", icon: "flask.fill"),
        SettingsTab(id: 9, title: "关于", icon: "info.circle")
    ]

    private var topBar: some View {
        HStack(spacing: 8) {
            windowControls
            brandMark
            navGroup
            HStack(spacing: 8) {
                settingDock
                statusPill
            }
        }
        .padding(.leading, 7)
        .padding(.trailing, 10)
        .padding(.top, 30)
        .padding(.bottom, 10)
        .background(FrostedBarBackground())
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.line).frame(height: 1)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: hoveredStatus)
    }

    /// 左上角自定义窗口按钮：关闭、最小化竖向排列
    private var windowControls: some View {
        VStack(spacing: 6) {
            WindowControlButton(color: Color(red: 1.0, green: 0.37, blue: 0.34),
                                symbol: "xmark",
                                help: "关闭") {
                (NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible })?.performClose(nil)
            }
            WindowControlButton(color: Color(red: 1.0, green: 0.74, blue: 0.18),
                                symbol: "minus",
                                help: "最小化") {
                (NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible })?.miniaturize(nil)
            }
        }
    }

    private struct WindowControlButton: View {
        let color: Color
        let symbol: String
        let help: String
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                ZStack {
                    Circle().fill(color)
                    Circle().stroke(Color.black.opacity(0.12), lineWidth: 0.5)
                    Image(systemName: symbol)
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Color.black.opacity(hovering ? 0.55 : 0))
                }
                .frame(width: 12, height: 12)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(help)
        }
    }

    private var brandMark: some View {
        HStack(spacing: 9) {
            Group {
                if let iconPath = Bundle.main.path(forResource: "AppIcon", ofType: "png"),
                   let icon = NSImage(contentsOfFile: iconPath) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LinearGradient(colors: [Theme.inkFill, Theme.inkFill.opacity(0.7)],
                                                 startPoint: .topLeading,
                                                 endPoint: .bottomTrailing))
                            .frame(width: 32, height: 32)
                        Image(systemName: "waveform")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.onInk)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("语砚")
                    .font(.system(size: 16, weight: .bold))
                Text("VoxStone")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Theme.ink3)
                    .tracking(0.5)
            }
            .fixedSize()
        }
        .fixedSize()
    }

    private var navGroup: some View {
        let leading = Array(tabs.prefix(6))
        let trailing = Array(tabs.suffix(3))
        return HStack(spacing: 0) {
            ForEach(Array(leading.enumerated()), id: \.element.id) { index, tab in
                navTopItem(tab)
                if index < leading.count - 1 {
                    Spacer(minLength: 2)
                }
            }
            Spacer(minLength: 2)
            Rectangle()
                .fill(Theme.line)
                .frame(width: 1, height: 18)
            Spacer(minLength: 2)
            ForEach(Array(trailing.enumerated()), id: \.element.id) { index, tab in
                navTopItem(tab)
                if index < trailing.count - 1 {
                    Spacer(minLength: 2)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.42, dampingFraction: 0.68), value: selectedTab)
        .animation(.spring(response: 0.34, dampingFraction: 0.8), value: hoveredTab)
    }

    private func navTopItem(_ tab: SettingsTab) -> some View {
        let selected = selectedTab == tab.id
        let hovered = hoveredTab == tab.id
        // 悬停项展开文字；悬停其他项时，当前选中项收起文字让位
        let expanded = hovered || (selected && hoveredTab == nil)
        return Button {
            selectedTab = tab.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: tab.icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected ? Theme.accent : Theme.ink2)
                    .frame(width: 18)
                Text(tab.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize()
                    .opacity(expanded ? 1 : 0)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(width: expanded ? 90 : 32, height: 30, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected
                          ? Theme.ink.opacity(0.07)
                          : (hovered ? Theme.ink.opacity(0.045) : Color.clear))
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredTab = hovering ? tab.id : nil
        }
        .help(tab.title)
        .accessibilityLabel(tab.title)
    }

    private var statusPill: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(hasAccessibility ? Theme.success : Theme.warning)
                .frame(width: 7, height: 7)
            if hoveredStatus {
                Text(hasAccessibility ? "就绪" : "待授权")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize()
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(Capsule().fill(hoveredStatus ? Theme.ink.opacity(0.06) : Color.clear))
        .contentShape(Capsule())
        .onHover { inside in
            hoveredStatus = inside
        }
        .help(hasAccessibility ? "就绪" : "待授权")
    }

    private var settingDock: some View {
        HStack(spacing: 0) {
            settingControl(id: "launch",
                           icon: "power",
                           title: "自动启动",
                           help: "开机自动启动",
                           isOn: Binding(
                               get: { launchAtLogin },
                               set: { value in
                                   do { try LoginItem.setEnabled(value) } catch { }
                                   launchAtLogin = LoginItem.isEnabled
                               }))
            Spacer(minLength: 4)
            settingControl(id: "silent",
                           icon: "moon.fill",
                           title: "静默启动",
                           help: "开机静默启动，不弹设置窗口",
                           isOn: Binding(
                               get: { silentLaunch },
                               set: { value in
                                   silentLaunch = value
                                   Settings.shared.silentLaunch = value
                               }))
            Spacer(minLength: 4)
            settingControl(id: "dock",
                           icon: "dock.rectangle",
                           title: "显示图标",
                           help: "在 Dock 中显示图标",
                           isOn: Binding(
                               get: { showDockIcon },
                               set: { value in
                                   showDockIcon = value
                                   Settings.shared.showDockIcon = value
                                   NotificationCenter.default.post(name: .dockIconChanged, object: nil)
                               }))
            Spacer(minLength: 4)
            settingControl(id: "theme",
                           icon: isDark ? "moon.fill" : "sun.max.fill",
                           title: "深色模式",
                           help: isDark ? "切换到浅色模式" : "切换到深色模式",
                           centerTracking: true,
                           isOn: Binding(
                               get: { isDark },
                               set: { value in
                                   guard value != isDark, !isThemeAnimating else { return }
                                   toggleAppearance()
                               }))
        }
        .frame(width: 334)
        .animation(.spring(response: 0.34, dampingFraction: 0.8), value: hoveredSetting)
    }

    private func settingControl(id: String,
                                icon: String,
                                title: String,
                                help: String,
                                centerTracking: Bool = false,
                                isOn: Binding<Bool>) -> some View {
        let hovered = hoveredSetting == id
        return HStack(spacing: 6) {
            if hovered {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize()
                    .transition(.opacity)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isOn.wrappedValue ? Theme.accent : Theme.ink2)
                    .frame(width: 14)
                    .transition(.opacity)
            }
            TiltSwitch(isOn: isOn, label: help)
                .background {
                    if centerTracking {
                        ThemeToggleCenterReader { center in
                            themeToggleCenter = center
                        }
                    }
                }
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 3)
        .background(Capsule().fill(hovered ? Theme.ink.opacity(0.06) : Color.clear))
        .contentShape(Capsule())
        .onHover { inside in
            hoveredSetting = inside ? id : nil
        }
        .help(help)
    }

    private func toggleAppearance() {
        guard !isThemeAnimating else { return }
        let targetDark = !isDark
        isThemeAnimating = true
        isDark = targetDark

        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }),
              let content = window.contentView else {
            Settings.shared.appearanceTheme = targetDark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: targetDark ? .darkAqua : .aqua)
            isThemeAnimating = false
            return
        }

        var center = themeToggleCenter
        if center == .zero {
            center = NSPoint(x: content.bounds.maxX - 44,
                             y: content.bounds.maxY - 45)
        }

        AppearanceTransition.shared.run(window: window, center: center, toDark: targetDark) {
            isThemeAnimating = false
        }
    }

    // MARK: - 概览

    private var overviewDashboard: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                heroCard

                VStack(spacing: 12) {
                    overviewMetricTile(icon: "mic.fill",
                                       value: "\(todayCount)",
                                       unit: "次",
                                       label: "今日使用次数",
                                       caption: "累计 \(totalCount) 次")
                    overviewMetricTile(icon: "chart.bar.fill",
                                       value: "\(totalChars)",
                                       unit: "字",
                                       label: "累计输出字数",
                                       caption: "平均每次 \(totalCount > 0 ? totalChars / totalCount : 0) 字")
                }
                .frame(width: 283)
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 12) {
                overviewMetricTile(icon: "calendar",
                                   value: "\(activityDays.filter { $0.chars > 0 }.count)",
                                   unit: "天",
                                   label: "累计使用天数",
                                   caption: "有输出记录的天数")
                overviewPlanTile
                overviewPermissionTile
            }
            .frame(height: 112)

            HStack(alignment: .top, spacing: 12) {
                hotkeyCard
                optionsCard
            }
            .frame(height: 164)
        }
    }

    // MARK: - 概览主模块

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("今日输出")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.ink2)
                Spacer()
                Text("今天")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accentSoft))
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(todayChars)")
                    .font(.system(size: 56, weight: .semibold))
                    .tracking(-1.8)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(Theme.ink)
                Text("字")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
                Spacer()
            }
            .padding(.top, 2)

            Text(todayCount > 0
                 ? "\(todayCount) 次语音输入 · 平均每次 \(todayChars / max(1, todayCount)) 字"
                 : "今天还没有语音输入")
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink2)

            Spacer(minLength: 10)

            HStack(spacing: 0) {
                Text("最近 7 天")
                Spacer()
                Text("共 \(weekTotalChars) 字")
            }
            .font(.system(size: 9))
            .foregroundStyle(Theme.ink3)
            .padding(.bottom, 5)

            weekChart
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cardSurface)
    }

    private var weekPoints: [UsageStats.DayPoint] {
        var points = Array(activityDays.suffix(7))
        guard let last = points.popLast(), Calendar.current.isDateInToday(last.date) else {
            return points
        }
        points.append(UsageStats.DayPoint(date: last.date,
                                          chars: todayChars,
                                          count: todayCount,
                                          seconds: todaySeconds))
        return points
    }

    private var weekTotalChars: Int {
        weekPoints.reduce(0) { $0 + $1.chars }
    }

    private var weekChart: some View {
        let points = weekPoints
        let maxValue = max(1, points.map(\.chars).max() ?? 1)
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(points) { point in
                let isToday = Calendar.current.isDateInToday(point.date)
                VStack(spacing: 5) {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(point.chars == 0
                              ? Theme.ink.opacity(0.07)
                              : (isToday ? Theme.accent : Theme.accent.opacity(0.42)))
                        .frame(width: 22,
                               height: point.chars == 0
                                   ? 3
                                   : max(6, 62 * CGFloat(point.chars) / CGFloat(maxValue)))
                    Text(weekdayLabel(point.date))
                        .font(.system(size: 9, weight: isToday ? .semibold : .regular))
                        .foregroundStyle(isToday ? Theme.accent : Theme.ink3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(height: 82)
    }

    private func weekdayLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今" }
        let names = ["日", "一", "二", "三", "四", "五", "六"]
        return names[Calendar.current.component(.weekday, from: date) - 1]
    }

    private func overviewMetricTile(icon: String,
                                    value: String,
                                    unit: String,
                                    label: String,
                                    caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.ink2)
                Spacer()
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
                Text(unit)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.ink3)
                Spacer()
            }
            Text(caption)
                .font(.system(size: 9.5))
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cardSurface)
    }

    private var overviewPlanTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("当前方案")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.ink2)
                Spacer()
            }
            Text(EntitlementManager.shared.planTitle)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.ink)
            Text(compactPlanSubtitle)
                .font(.system(size: 9.5))
                .foregroundStyle(Theme.ink3)
                .lineLimit(2)
            Spacer(minLength: 2)
            Button("查看订阅方案") { selectedTab = 7 }
                .font(.system(size: 10, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .homeButtonHover(background: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.card)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.glassSheen, .clear],
                                         startPoint: .top,
                                         endPoint: .bottom))
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.black.opacity(hoveringPlan ? 0.08 : 0))
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Theme.cardBorder, lineWidth: 1)
            }
            .shadow(color: .black.opacity(hoveringPlan ? 0.18 : 0.05),
                    radius: hoveringPlan ? 18 : 14,
                    y: hoveringPlan ? 8 : 6)
        }
        .offset(y: hoveringPlan ? -2 : 0)
        .animation(.easeOut(duration: 0.15), value: hoveringPlan)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onHover { inside in
            guard inside != hoveringPlan else { return }
            hoveringPlan = inside
            if inside {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
        .onTapGesture { selectedTab = 7 }
    }

    private var compactPlanSubtitle: String {
        switch EntitlementManager.shared.tier {
        case .free: return "Whisper 每月 20 次体验"
        case .pro: return "Whisper 不限次 · AI 已解锁"
        case .founder: return "Whisper 与 AI 均不限量"
        }
    }

    private var overviewPermissionTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.ink2)
                Text("自动粘贴权限")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.ink2)
                Spacer()
            }
            HStack(spacing: 5) {
                Circle()
                    .fill(hasAccessibility ? Theme.success : Theme.warning)
                    .frame(width: 6, height: 6)
                Text(hasAccessibility ? "已开启" : "待授权")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }
            Text(hasAccessibility ? "文字可直接打入当前输入框" : "未授权时仅复制到剪贴板")
                .font(.system(size: 9.5))
                .foregroundStyle(Theme.ink3)
                .lineLimit(2)
            Spacer(minLength: 2)
            if hasAccessibility {
                Button(isTestingPaste ? "3 秒后粘贴…" : "测试粘贴") {
                    guard !isTestingPaste else { return }
                    isTestingPaste = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        TextInjector.testPaste()
                        isTestingPaste = false
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTestingPaste)
                .homeButtonHover()
            } else {
                Button("去授权") {
                    TextInjector.requestAccessibilityPermission()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        hasAccessibility = TextInjector.hasAccessibilityPermission
                    }
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(Theme.onAccent)
                .controlSize(.small)
                .homeButtonHover()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cardSurface)
    }

    private var cardSurface: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Theme.card)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.glassSheen, .clear],
                                         startPoint: .top,
                                         endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Theme.cardBorder, lineWidth: 1)
            )
            .shadow(color: Theme.shadow, radius: 14, x: 0, y: 6)
    }

    private func statCard(icon: String, value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.accentSoft)
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(size: 26, weight: .semibold))
                    .tracking(-0.6)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(Theme.ink)
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
        .shadow(color: Theme.shadow, radius: 5, x: 0, y: 1)
    }

    // MARK: - 统计

    private var statsPage: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                statCard(icon: "clock.fill",
                         value: durationText(totalSeconds), label: "累计口述时长")
                statCard(icon: "text.word.spacing",
                         value: "\(totalChars)", label: "累计生成字数")
            }
            HStack(spacing: 12) {
                statCard(icon: "bolt.fill",
                         value: durationText(savedSeconds), label: "预计节省时间")
                statCard(icon: "speedometer",
                         value: String(format: "%.0f", averageSpeed), label: "平均速度 字/分")
            }
            Text("按普通打字 \(Int(UsageStats.typingCharsPerMinute)) 字/分钟估算；今日 \(todayChars) 字 · \(todayCount) 次 · \(durationText(todaySeconds))")
                .font(.caption2)
                .foregroundStyle(Theme.ink3)

            activityCard

            appUsageCard
        }
    }

    private var activityCard: some View {
        card {
            HStack {
                Image(systemName: "square.grid.3x3.fill").foregroundStyle(Theme.ink2)
                Text("使用活动").font(.headline)
                Spacer()
                Text("最近一年").font(.caption2).foregroundStyle(Theme.ink3)
            }

            HStack(alignment: .top, spacing: 4) {
                weekdayLabels
                HStack(alignment: .top, spacing: 3) {
                    ForEach(Array(activityWeeks.enumerated()), id: \.offset) { _, week in
                        VStack(spacing: 3) {
                            Text(monthLabel(for: week))
                                .font(.system(size: 7))
                                .foregroundStyle(Theme.ink3)
                                .fixedSize()
                                .frame(width: 6, height: 9, alignment: .leading)
                            ForEach(0..<7, id: \.self) { row in
                                if let point = week[row] {
                                    Circle()
                                        .fill(activityColor(point.chars))
                                        .frame(width: 6, height: 6)
                                        .help("\(tooltipDate(point.date)) · \(point.chars) 字")
                                } else {
                                    Color.clear.frame(width: 6, height: 6)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)

            HStack(spacing: 4) {
                Text("少").font(.system(size: 8)).foregroundStyle(Theme.ink3)
                ForEach(0..<5, id: \.self) { level in
                    Circle()
                        .fill(levelColor(level))
                        .frame(width: 7, height: 7)
                }
                Text("多").font(.system(size: 8)).foregroundStyle(Theme.ink3)
                Spacer()
                Text("\(activityDays.filter { $0.chars > 0 }.count) 天有输出")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
            }
        }
    }

    private var weekdayLabels: some View {
        VStack(spacing: 3) {
            Color.clear.frame(width: 10, height: 9)
            ForEach(0..<7, id: \.self) { row in
                Text(["一", "", "三", "", "五", "", ""][row])
                    .font(.system(size: 7))
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 10, height: 6)
            }
        }
    }

    /// 最近 52 周，每周 7 天，按 GitHub 贡献图的方式排列
    private var activityWeeks: [[UsageStats.DayPoint?]] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today) // 1=周日
        let daysSinceMonday = (weekday + 5) % 7
        guard let thisMonday = cal.date(byAdding: .day, value: -daysSinceMonday, to: today),
              let firstMonday = cal.date(byAdding: .day, value: -7 * 51, to: thisMonday) else {
            return []
        }

        var map: [Date: UsageStats.DayPoint] = [:]
        for point in activityDays {
            map[cal.startOfDay(for: point.date)] = point
        }

        var weeks: [[UsageStats.DayPoint?]] = []
        var cursor = firstMonday
        for _ in 0..<52 {
            var column: [UsageStats.DayPoint?] = []
            for _ in 0..<7 {
                if cursor > today {
                    column.append(nil)
                } else if let point = map[cal.startOfDay(for: cursor)] {
                    column.append(point)
                } else {
                    column.append(UsageStats.DayPoint(date: cursor, chars: 0, count: 0, seconds: 0))
                }
                cursor = cal.date(byAdding: .day, value: 1, to: cursor) ?? cursor
            }
            weeks.append(column)
        }
        return weeks
    }

    private var activityMax: Int {
        max(1, activityDays.map(\.chars).max() ?? 1)
    }

    private func activityColor(_ chars: Int) -> Color {
        guard chars > 0 else { return levelColor(0) }
        let ratio = Double(chars) / Double(activityMax)
        let level = max(1, min(4, Int(ceil(ratio * 4))))
        return levelColor(level)
    }

    private func levelColor(_ level: Int) -> Color {
        switch level {
        case 0: return Theme.ink.opacity(0.05)
        case 1: return Theme.accent.opacity(0.28)
        case 2: return Theme.accent.opacity(0.48)
        case 3: return Theme.accent.opacity(0.72)
        default: return Theme.accent.opacity(1.0)
        }
    }

    private func monthLabel(for week: [UsageStats.DayPoint?]) -> String {
        let cal = Calendar.current
        for point in week.compactMap({ $0 }) {
            if cal.component(.day, from: point.date) == 1 {
                return "\(cal.component(.month, from: point.date))月"
            }
        }
        return ""
    }

    private func tooltipDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "M月d日"
        return f.string(from: date)
    }

    private var appUsageCard: some View {
        card {
            HStack {
                Image(systemName: "macwindow").foregroundStyle(Theme.ink2)
                Text("在哪些应用里用过").font(.headline)
                Spacer()
                Text("\(appRows.count) 个应用")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
            }

            if appRows.isEmpty {
                Text("说几句话后，这里会按应用统计使用次数")
                    .font(.caption)
                    .foregroundStyle(Theme.ink2)
            } else {
                let maxCount = max(1, appRows.first?.count ?? 1)
                ForEach(appRows.prefix(8)) { row in
                    HStack(spacing: 10) {
                        Text(row.name)
                            .font(.callout)
                            .lineLimit(1)
                            .frame(width: 110, alignment: .leading)
                        Capsule()
                            .fill(Theme.accent.opacity(0.25))
                            .frame(width: max(6, 150 * CGFloat(row.count) / CGFloat(maxCount)), height: 6)
                        Spacer()
                        Text("\(row.count) 次 · \(row.chars) 字")
                            .font(.caption2)
                            .foregroundStyle(Theme.ink2)
                    }
                }
            }
        }
    }

    private func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) 秒" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) 分钟" }
        return "\(minutes / 60) 小时 \(minutes % 60) 分"
    }

    // MARK: - 历史记录

    private var historyCard: some View {
        card {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.ink2)
                Text("历史记录").font(.headline)
                Spacer()
                if !historyItems.isEmpty {
                    Button("清空") {
                        HistoryStore.shared.clear()
                        historyItems = HistoryStore.shared.items
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            if historyItems.isEmpty {
                Text("还没有记录，说一句话就会出现在这里")
                    .font(.caption)
                    .foregroundStyle(Theme.ink2)
            } else {
                VStack(spacing: 10) {
                    ForEach(historyItems.prefix(10)) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Text(item.date, format: .dateTime.hour().minute())
                                .font(.caption2)
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 40, alignment: .leading)
                            Text(item.text)
                                .font(.callout)
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(item.text, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .help("复制")
                        }
                        if item.id != historyItems.prefix(10).last?.id {
                            Divider()
                        }
                    }
                }
                Text("最多保留最近 500 条")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
            }
        }
    }

    // MARK: - 订阅

    private var whisperQuotaText: String {
        let m = EntitlementManager.shared
        if m.whisperRemaining < 0 { return "Whisper 本月不限次数" }
        return "Whisper 本月剩余 \(m.whisperRemaining) / \(m.whisperMonthlyLimit) 次"
    }

    private var subscriptionPage: some View {
        VStack(spacing: 14) {
            currentPlanCard
            HStack(alignment: .top, spacing: 10) {
                planCard(title: "免费版",
                         price: "¥0",
                         period: "永久免费",
                         features: ["系统识别不限次数",
                                    "Whisper 每月 20 次体验",
                                    "统计与历史记录",
                                    "自定义词典查看"],
                         isCurrent: EntitlementManager.shared.tier == .free,
                         tint: Theme.accent)
                planCard(title: "Pro 订阅",
                         price: "¥28",
                         period: "每月 · 年付 ¥198",
                         features: ["Whisper 不限次数",
                                    "AI 润色每月 20 万字",
                                    "自定义词典与自动学习",
                                    "优先获得新功能"],
                         isCurrent: EntitlementManager.shared.tier == .pro,
                         tint: Theme.accent,
                         badge: "推荐")
                planCard(title: "终身买断",
                         price: "¥299",
                         period: "一次买断",
                         features: ["包含 Pro 全部功能",
                                    "终身不限次数使用",
                                    "后续大版本免费更新",
                                    "邀请码即可激活"],
                         isCurrent: EntitlementManager.shared.tier == .founder,
                         tint: Theme.accent,
                         badge: "最超值")
            }
            Text("Pro 在线支付正在接入；现在可以用邀请码直接激活终身买断，激活后全部功能不限次数。")
                .font(.caption2)
                .foregroundStyle(Theme.ink3)
                .frame(maxWidth: .infinity, alignment: .leading)
            activationCard
        }
    }

    private var currentPlanCard: some View {
        card {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [Theme.inkFill, Theme.inkFill.opacity(0.7)],
                                             startPoint: .topLeading,
                                             endPoint: .bottomTrailing))
                        .frame(width: 44, height: 44)
                    Image(systemName: EntitlementManager.shared.tier == .free ? "person.fill" : "crown.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.onInk)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(EntitlementManager.shared.planTitle)
                        .font(.headline)
                    Text(planSubtitle)
                        .font(.caption)
                        .foregroundStyle(Theme.ink2)
                }
                Spacer()
            }

            Divider()

            HStack(spacing: 18) {
                quotaItem(title: "Whisper",
                          value: EntitlementManager.shared.whisperRemaining < 0
                              ? "不限次"
                              : "\(EntitlementManager.shared.whisperRemaining) / \(EntitlementManager.shared.whisperMonthlyLimit) 次")
                Divider().frame(height: 26)
                quotaItem(title: "AI 润色",
                          value: EntitlementManager.shared.remaining < 0
                              ? "不限量"
                              : "\(EntitlementManager.shared.remaining) 字")
                Spacer()
            }

            if EntitlementManager.shared.tier == .free {
                let limit = EntitlementManager.shared.whisperMonthlyLimit
                if limit > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: Double(EntitlementManager.shared.whisperUsedThisMonth),
                                     total: Double(limit))
                            .progressViewStyle(.linear)
                        Text("免费版每月可体验 \(limit) 次 Whisper，超出后自动使用系统识别")
                            .font(.caption2)
                            .foregroundStyle(Theme.ink3)
                    }
                }
            }
        }
    }

    private var planSubtitle: String {
        switch EntitlementManager.shared.tier {
        case .free: return "系统识别不限次数 · Whisper 每月 20 次体验"
        case .pro: return "Whisper 不限次数 · AI 润色额度已解锁"
        case .founder: return "终身买断 · 全部功能不限次数"
        }
    }

    private func quotaItem(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(Theme.ink2)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
        }
    }

    private func planCard(title: String,
                          price: String,
                          period: String,
                          features: [String],
                          isCurrent: Bool,
                          tint: Color,
                          badge: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                if isCurrent {
                    Text("当前")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(tint.opacity(0.16)))
                } else if let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(tint.opacity(0.14)))
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(price)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text(period)
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.ink2)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                ForEach(features, id: \.self) { feature in
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(tint)
                            .padding(.top, 1)
                        Text(feature)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 212, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isCurrent ? tint.opacity(0.55) : Theme.line, lineWidth: isCurrent ? 1.5 : 1)
        )
    }

    private var activationCard: some View {
        card {
            HStack(spacing: 6) {
                Image(systemName: "ticket.fill").foregroundStyle(Theme.accent)
                Text("兑换邀请码").font(.headline)
                Spacer()
                Text(ActivationManager.shared.isActivated ? "已激活" : "未激活")
                    .font(.caption2)
                    .foregroundStyle(ActivationManager.shared.isActivated ? Theme.success : Theme.ink2)
            }
            Text("输入终身买断邀请码，立即解锁全部功能；已激活的设备无需重复输入。")
                .font(.caption)
                .foregroundStyle(Theme.ink2)

            if ActivationManager.shared.isActivated {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.success)
                    Text("当前已是终身买断用户")
                        .font(.callout)
                    Spacer()
                    if !ActivationManager.shared.currentCode.isEmpty {
                        Text(ActivationManager.shared.currentCode)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.ink3)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    TextField("HZ0001-XXXXXXXX", text: $activationCode)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit { activate() }
                    Button("激活") { activate() }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(Theme.onAccent)
                        .disabled(activationCode.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !activationMessage.isEmpty {
                    Text(activationMessage)
                        .font(.caption)
                        .foregroundStyle(activationMessage.hasPrefix("激活成功") ? Theme.success : Theme.danger)
                }
            }
        }
    }

    private func activate() {
        if ActivationManager.shared.activate(code: activationCode) {
            activationMessage = "激活成功，已升级为终身买断"
            activationCode = ""
            NotificationCenter.default.post(name: .usageUpdated, object: nil)
        } else {
            activationMessage = "邀请码无效，请检查后重试"
        }
    }

    // MARK: - 实验室

    private var labPage: some View {
        VStack(spacing: 14) {
            card {
                HStack(spacing: 6) {
                    Image(systemName: "flask.fill").foregroundStyle(Theme.accent)
                    Text("实验室").font(.headline)
                    Spacer()
                    Text("试验性功能")
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.accentSoft))
                }
                Text("这些功能还在打磨中，默认关闭，可以随时打开试试。")
                    .font(.caption)
                    .foregroundStyle(Theme.ink2)

                Divider()

                Toggle("录音提示音", isOn: $recordingSoundEnabled)
                    .onChange(of: recordingSoundEnabled) { _, v in
                        Settings.shared.recordingSoundEnabled = v
                    }
                Text("开始录音响一声「叮」，结束响一声「啵」，不看屏幕也能确认状态。")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
                HStack {
                    Button("试听") {
                        NSSound(named: NSSound.Name("Tink"))?.play()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            NSSound(named: NSSound.Name("Pop"))?.play()
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    Spacer()
                }
            }

            card {
                HStack(spacing: 6) {
                    Image(systemName: "text.badge.checkmark").foregroundStyle(Theme.accent)
                    Text("文本正则替换").font(.headline)
                    Spacer()
                }
                Toggle("启用后转写文本将按正则表达式替换", isOn: $regexEnabled)
                    .onChange(of: regexEnabled) { _, v in
                        Settings.shared.regexReplaceEnabled = v
                    }
                Text("对系统识别和 Whisper 都生效；先识别再替换，然后才上屏或润色。")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)

                if regexEnabled {
                    ZStack(alignment: .topLeading) {
                        if regexRules.isEmpty {
                            Text("例如：\n嗯+ =>\n就是 => 是\n(?i)github => GitHub")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.ink3)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $regexRules)
                            .font(.system(size: 11, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .frame(height: 118)
                            .onChange(of: regexRules) { _, v in
                                Settings.shared.regexRules = v
                            }
                    }
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.field))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))

                    Text("每行一条：匹配内容 => 替换内容；替换内容留空表示删除；# 开头为注释。")
                        .font(.caption2)
                        .foregroundStyle(Theme.ink3)

                    let invalid = TextProcessor.parseRules(regexRules).invalidLines
                    if !invalid.isEmpty {
                        Text("第 \(invalid.map(String.init).joined(separator: "、")) 行格式或正则有问题，将被忽略")
                            .font(.caption2)
                            .foregroundStyle(Theme.warning)
                    }
                }
            }
        }
    }

    // MARK: - 关于

    private var aboutPage: some View {
        VStack(spacing: 14) {
            card {
                HStack(spacing: 14) {
                    Group {
                        if let iconPath = Bundle.main.path(forResource: "AppIcon", ofType: "png"),
                           let icon = NSImage(contentsOfFile: iconPath) {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 13))
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 13)
                                    .fill(LinearGradient(colors: [Theme.inkFill, Theme.inkFill.opacity(0.7)],
                                                         startPoint: .topLeading,
                                                         endPoint: .bottomTrailing))
                                    .frame(width: 56, height: 56)
                                Image(systemName: "waveform")
                                    .font(.system(size: 24, weight: .bold))
                                    .foregroundStyle(Theme.onInk)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("语砚 VoxStone")
                            .font(.system(size: 17, weight: .bold))
                        Text("版本 \(AppVersion.display)（Build \(AppVersion.build)）")
                            .font(.caption)
                            .foregroundStyle(Theme.ink2)
                        Text("更新于 \(aboutUpdateDate)")
                            .font(.caption2)
                            .foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                    Button(checkingUpdate ? "检查中…" : "检查更新") { checkForUpdates() }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(Theme.onAccent)
                        .disabled(checkingUpdate)
                }

                if let update = availableUpdate {
                    Divider()
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("发现新版本 \(update.version)")
                                .font(.callout.weight(.semibold))
                            if !update.notes.isEmpty {
                                Text(update.notes)
                                    .font(.caption2)
                                    .foregroundStyle(Theme.ink2)
                                    .lineLimit(3)
                            }
                        }
                        Spacer()
                        VStack(spacing: 6) {
                            Button("立即更新") {
                                NSWorkspace.shared.open(update.downloadURL)
                            }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(Theme.onAccent)
                            .controlSize(.small)
                            Button("稍后提醒") {
                                availableUpdate = nil
                                updateStatus = "已跳过本次更新，之后可以再点「检查更新」"
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                if !updateStatus.isEmpty {
                    Text(updateStatus)
                        .font(.caption)
                        .foregroundStyle(updateStatus.hasPrefix("发现") ? Theme.accent : Theme.ink2)
                }

                Divider()

                Text("更新源")
                    .font(.caption)
                    .foregroundStyle(Theme.ink2)
                TextField("https://api.github.com/repos/用户名/仓库名/releases/latest", text: $updateFeed)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10, design: .monospaced))
                    .onChange(of: updateFeed) { _, v in
                        Settings.shared.updateFeedURL = v
                    }
                Text("填入 GitHub Release API 地址后，检查更新会读取最新版本号和下载链接。")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
            }

            card {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2.fill").foregroundStyle(Theme.ink2)
                    Text("可以用在哪里").font(.headline)
                    Spacer()
                }
                Text("只要光标能落在输入框里，就能用语音代替打字：")
                    .font(.caption)
                    .foregroundStyle(Theme.ink2)

                scenarioRow(icon: "bubble.left.and.bubble.right.fill",
                            title: "聊天回复",
                            detail: "微信、飞书、Slack 的对话框")
                scenarioRow(icon: "doc.text.fill",
                            title: "文档笔记",
                            detail: "备忘录、Word、Notion 的正文")
                scenarioRow(icon: "envelope.fill",
                            title: "邮件协作",
                            detail: "邮件、评论、审批意见")
                scenarioRow(icon: "magnifyingglass",
                            title: "搜索与代码",
                            detail: "浏览器搜索框、代码编辑器、终端")
            }

            betaCard
        }
    }

    private func scenarioRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(Theme.accent)
                .frame(width: 20)
            Text(title)
                .font(.callout)
                .frame(width: 70, alignment: .leading)
            Text(detail)
                .font(.caption)
                .foregroundStyle(Theme.ink2)
            Spacer()
        }
    }

    private var betaCard: some View {
        card {
            HStack(spacing: 6) {
                Image(systemName: "person.badge.clock.fill").foregroundStyle(Theme.accent)
                Text("内测计划").font(.headline)
                Spacer()
                if Settings.shared.betaAppliedAt != nil {
                    Text("已申请")
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.accentSoft))
                }
            }

            if let appliedAt = Settings.shared.betaAppliedAt {
                Text("已提交申请 · \(dateText(appliedAt))")
                    .font(.callout)
                Text("申请邮箱：\(Settings.shared.betaAppliedEmail.isEmpty ? "未填写" : Settings.shared.betaAppliedEmail)")
                    .font(.caption)
                    .foregroundStyle(Theme.ink2)
                Text("内测版本开放时，会优先邀请你参与。")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
            } else if AppConfig.betaEmail.isEmpty {
                Toggle("申请参与内测", isOn: .constant(false))
                    .disabled(true)
                Text("内测报名通道暂未开放，开放后这里会变成可提交状态。")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
            } else {
                Toggle("申请参与内测（优先体验未发布功能）", isOn: $betaFormOpen)
                if betaFormOpen {
                    Text("填写接收邀请的邮箱，提交后会打开邮件 App 发送申请。")
                        .font(.caption2)
                        .foregroundStyle(Theme.ink3)
                    HStack(spacing: 8) {
                        TextField("your@email.com", text: $betaEmail)
                            .textFieldStyle(.roundedBorder)
                        Button("提交申请") { submitBeta() }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(Theme.onAccent)
                            .disabled(!isValidEmail(betaEmail))
                    }
                    if !betaEmail.isEmpty && !isValidEmail(betaEmail) {
                        Text("邮箱格式看起来不对")
                            .font(.caption2)
                            .foregroundStyle(Theme.warning)
                    }
                }
            }
        }
    }

    private var aboutUpdateDate: String {
        guard let date = AppVersion.updatedAt else { return "未知" }
        let f = DateFormatter()
        f.dateFormat = "yyyy年M月d日"
        return f.string(from: date)
    }

    private func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy年M月d日 HH:mm"
        return f.string(from: date)
    }

    private func checkForUpdates() {
        checkingUpdate = true
        availableUpdate = nil
        updateStatus = "正在检查更新…"
        UpdateChecker.check { result in
            checkingUpdate = false
            switch result {
            case .success(let info?):
                availableUpdate = info
                updateStatus = ""
            case .success(nil):
                updateStatus = "已是最新版本 \(AppVersion.display)"
            case .failure(let error):
                updateStatus = "检查更新失败：\(error.localizedDescription)"
            }
        }
    }

    private func isValidEmail(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.contains("@") && t.contains(".") && t.count >= 5
    }

    private func submitBeta() {
        let email = betaEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEmail(email), !AppConfig.betaEmail.isEmpty else { return }

        let subject = "\(AppConfig.betaSubject) · \(AppVersion.display)"
        let body = """
        我想参与语砚内测。

        联系邮箱：\(email)
        当前版本：\(AppVersion.display)（Build \(AppVersion.build)）
        系统：macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        """
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = AppConfig.betaEmail
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body)
        ]
        guard let url = components.url else { return }

        Settings.shared.betaAppliedEmail = email
        Settings.shared.betaAppliedAt = Date()
        betaFormOpen = false
        NSWorkspace.shared.open(url)
    }

    // MARK: - 快捷键

    private var displayText: String {
        if recorder.isRecording {
            if !recorder.liveDisplay.isEmpty {
                return recorder.liveDisplay + " + 一个普通键"
            }
            return "请按下按键…"
        }
        return hotKeyDisplay
    }

    private var hotkeyCard: some View {
        card(stretchHeight: true) {
            HStack(spacing: 6) {
                Image(systemName: "keyboard").foregroundStyle(Theme.ink2)
                Text("快捷键").font(.headline)
                Spacer()
            }
            HStack(spacing: 10) {
                Text(displayText)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(recorder.isRecording ? Theme.accent : Theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.field))
                Spacer()
            }
            HStack(spacing: 10) {
                Button(recorder.isRecording ? "取消" : "修改") {
                    if recorder.isRecording {
                        recorder.stop()
                    } else {
                        startRecording()
                    }
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(Theme.onAccent)
                .homeButtonHover()
                Button("恢复默认") {
                    Settings.shared.hotKeyCode = UInt32(kVK_ANSI_K)
                    Settings.shared.hotKeyModifiers = UInt32(controlKey | optionKey)
                    hotKeyDisplay = Settings.shared.hotKeyDisplay
                    _ = HotkeyManager.shared.applyFromSettings()
                    statusMessage = "已恢复默认快捷键 ⌃⌥K"
                }
                .buttonStyle(.bordered)
                .homeButtonHover()
                Spacer()
            }
            Text(statusMessage.isEmpty ? "按一下开始，再按一下结束 · 支持单键与组合键" : statusMessage)
                .font(.caption)
                .foregroundStyle(Theme.ink2)
        }
    }

    // MARK: - 选项

    private var optionsCard: some View {
        card(stretchHeight: true) {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3").foregroundStyle(Theme.ink2)
                Text("使用设置").font(.headline)
                Spacer()
            }
            Toggle("说完自动发送（模拟回车）", isOn: $autoSend)
                .onChange(of: autoSend) { _, newValue in
                    Settings.shared.autoSend = newValue
                }
            HStack {
                Text("识别语言")
                Spacer()
                Text("中文 · 系统识别").foregroundStyle(Theme.ink2)
            }
            HStack {
                Text("识别方式")
                Spacer()
                Text("本地优先 · 免费").foregroundStyle(Theme.ink2)
            }
        }
    }

    // MARK: - 自定义词典

    private var dictionaryCard: some View {
        card {
            HStack(spacing: 6) {
                Image(systemName: "character.book.closed").foregroundStyle(Theme.ink2)
                Text("自定义词典").font(.headline)
                Spacer()
                Label("VIP", systemImage: "crown.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.accentSoft))
            }
            Text("加入人名、产品名、专业术语，识别会更准")
                .font(.caption)
                .foregroundStyle(Theme.ink2)

            Toggle("自动学习新词（从你说过的话里发现）", isOn: $learnEnabled)
                .onChange(of: learnEnabled) { _, v in WordLearner.shared.enabled = v }

            if !candidates.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("发现的新词，点击 + 加入词典").font(.caption).foregroundStyle(Theme.ink2)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 8)],
                              alignment: .leading, spacing: 8) {
                        ForEach(candidates, id: \.self) { w in
                            HStack(spacing: 4) {
                                Button {
                                    WordLearner.shared.accept(w)
                                    refreshWords()
                                } label: {
                                    Text("+ \(w)").font(.caption)
                                }
                                .buttonStyle(.borderless)
                                Button {
                                    WordLearner.shared.ignore(w)
                                    refreshWords()
                                } label: {
                                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Theme.accentSoft))
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("例如：北辰、飞书、Type4me", text: $newWord)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addWord() }
                Button("添加") { addWord() }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(Theme.onAccent)
                    .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !words.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)],
                          alignment: .leading, spacing: 8) {
                    ForEach(words, id: \.self) { word in
                        HStack(spacing: 5) {
                            Text(word).font(.caption)
                            Button {
                                removeWord(word)
                            } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Theme.field))
                    }
                }
            }
        }
    }

    private func addWord() {
        let w = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, !words.contains(w) else {
            newWord = ""
            return
        }
        words.append(w)
        Settings.shared.customWords = words
        newWord = ""
    }

    private func removeWord(_ word: String) {
        words.removeAll { $0 == word }
        Settings.shared.customWords = words
    }

    private func refreshWords() {
        words = Settings.shared.customWords
        candidates = WordLearner.shared.candidates
    }

    // MARK: - 识别引擎

    private var recognitionCard: some View {
        card {
            HStack(spacing: 6) {
                Image(systemName: "waveform.badge.mic").foregroundStyle(Theme.ink2)
                Text("识别引擎").font(.headline)
                Spacer()
                Text(recognitionEngine == "whisper" ? "离线高精度" : "系统原生")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.field))
            }

            Picker("", selection: $recognitionEngine) {
                Text("系统识别").tag("system")
                Text("Whisper 高精度").tag("whisper")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: recognitionEngine) { _, value in
                Settings.shared.recognitionEngine = value
                if value == "whisper" { ensureWhisperModel() }
            }

            Text(recognitionEngine == "whisper"
                 ? "边说边显示识别结果，松开后再整段校准，中文准确率和断句更好，模型下载后可完全离线使用。"
                 : "使用 macOS 原生识别，边说边出字，无需下载，资源占用最小。")
                .font(.caption)
                .foregroundStyle(Theme.ink2)

            if recognitionEngine == "whisper" {
                Divider()

                HStack(spacing: 6) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                        .font(.caption)
                        .foregroundStyle(Theme.ink2)
                    Text(whisperQuotaText)
                        .font(.caption)
                        .foregroundStyle(Theme.ink2)
                    Spacer()
                    if EntitlementManager.shared.tier == .free {
                        Button("升级不限次") { selectedTab = 7 }
                            .buttonStyle(.link)
                            .font(.caption)
                            .homeButtonHover(background: true)
                    }
                }

                HoverDropdown(
                    options: WhisperModelManager.modelOptions.map {
                        .init(value: $0.id, title: "\($0.title) · \($0.size)")
                    },
                    selection: $whisperModel,
                    width: 268
                )
                .onChange(of: whisperModel) { _, value in
                    Settings.shared.whisperModel = value
                    WhisperModelManager.shared.resetForModelChange()
                    ensureWhisperModel()
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(whisperStatusColor)
                        .frame(width: 7, height: 7)
                    Text(whisperStatusText)
                        .font(.caption)
                        .foregroundStyle(Theme.ink2)
                    Spacer()
                    if whisperBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else if !whisperManager.isReady {
                        Button("立即下载") { ensureWhisperModel() }
                            .buttonStyle(.link)
                            .font(.caption)
                            .homeButtonHover(background: true)
                    }
                }

                if case .downloading = whisperManager.phase {
                    ProgressView(value: whisperManager.progress)
                        .progressViewStyle(.linear)
                }
                if !whisperManager.isReady {
                    Text("首次下载并加载需要几分钟（要为本机编译模型），之后启动只需几秒，完全离线可用")
                        .font(.caption2)
                        .foregroundStyle(Theme.ink3)
                }

                Divider()

                Toggle(isOn: Binding(
                    get: { Settings.shared.autoPunctuate },
                    set: { Settings.shared.autoPunctuate = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动补标点")
                            .font(.callout)
                        Text("连续说话时用本地模型补全逗号、句号，不联网")
                            .font(.caption)
                            .foregroundStyle(Theme.ink2)
                    }
                }
                .toggleStyle(.switch)
            }
        }
    }

    private var whisperBusy: Bool {
        switch whisperManager.phase {
        case .downloading, .loading: return true
        default: return false
        }
    }

    private var whisperStatusText: String {
        switch whisperManager.phase {
        case .idle:
            return "模型未下载，首次使用会自动下载"
        case .downloading:
            return "正在下载模型 \(Int(whisperManager.progress * 100))%"
        case .loading:
            return "正在加载模型（首次编译需要几分钟）"
        case .ready:
            return "已就绪，可离线使用"
        case .failed(let message):
            return "准备失败：\(message)"
        }
    }

    private var whisperStatusColor: Color {
        switch whisperManager.phase {
        case .ready: return Theme.success
        case .downloading, .loading: return Theme.warning
        case .failed: return Theme.danger
        case .idle: return .secondary.opacity(0.5)
        }
    }

    private func ensureWhisperModel() {
        guard Settings.shared.usesWhisper else { return }
        if whisperManager.isReady, whisperManager.loadedModel == Settings.shared.whisperModel {
            return
        }
        Task {
            _ = try? await WhisperModelManager.shared.load(model: Settings.shared.whisperModel)
        }
    }

    // MARK: - 麦克风

    private var microphoneCard: some View {
        card {
            HStack(spacing: 6) {
                Image(systemName: "mic").foregroundStyle(Theme.ink2)
                Text("麦克风").font(.headline)
                Spacer()
            }
            Text("选择录音使用的输入设备，内置、外接、iPhone 连续互通都可以选")
                .font(.caption)
                .foregroundStyle(Theme.ink2)

            HoverDropdown(
                options: [HoverDropdown<Int>.Option(value: -1, title: "系统默认")]
                    + micDevices.map { .init(value: Int($0.id), title: $0.name) },
                selection: Binding(
                    get: { Settings.shared.microphoneDeviceID },
                    set: { Settings.shared.microphoneDeviceID = $0 }
                ),
                width: 220
            )

            HStack {
                Button("刷新设备列表") { micDevices = AudioDeviceManager.inputDevices() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .homeButtonHover(background: true)
                Spacer()
                Text("\(micDevices.count) 个可用输入设备")
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
            }

            Divider()

            Toggle("录音时静音系统扬声器（避免录进系统声音）", isOn: $muteSpeaker)
                .onChange(of: muteSpeaker) { _, v in Settings.shared.muteSpeakerDuringRecording = v }
            Text("开启后开始录音会自动静音，结束自动恢复")
                .font(.caption2)
                .foregroundStyle(Theme.ink3)
        }
    }

    // MARK: - AI 润色

    private var aiCard: some View {
        card {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(Theme.ink2)
                Text("AI 润色").font(.headline)
                Spacer()
                Label("VIP", systemImage: "crown.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.accentSoft))
            }

            Toggle("开启 AI 润色（说完自动整理再上屏）", isOn: $aiEnabled)
                .onChange(of: aiEnabled) { _, v in Settings.shared.aiEnabled = v }
                .disabled(EntitlementManager.shared.tier == .free)

            HStack(spacing: 8) {
                Text(EntitlementManager.shared.tierName)
                    .font(.caption2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.field))
                Spacer()
                if EntitlementManager.shared.remaining < 0 {
                    Text("AI 额度：无限").font(.caption).foregroundStyle(Theme.success)
                } else {
                    Text("本月已用 \(EntitlementManager.shared.usedThisMonth) / \(EntitlementManager.shared.monthlyQuota) 字")
                        .font(.caption)
                        .foregroundStyle(Theme.ink2)
                }
            }

            if EntitlementManager.shared.tier == .free {
                Text("升级 Pro 后可开启 AI 润色")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
            }

            Picker("整理程度", selection: $aiStyle) {
                Text("轻度整理").tag("轻度整理")
                Text("深度整理").tag("深度整理")
            }
            .pickerStyle(.segmented)
            .onChange(of: aiStyle) { _, v in Settings.shared.aiStyle = v }

            Divider()

            Toggle("使用代理服务（推荐，无需自己填 Key）", isOn: $aiUseProxy)
                .onChange(of: aiUseProxy) { _, v in Settings.shared.aiUseProxy = v }

            if aiUseProxy {
                VStack(alignment: .leading, spacing: 6) {
                    Text("代理地址").font(.caption).foregroundStyle(Theme.ink2)
                    TextField("https://xxx.workers.dev/polish", text: $aiProxyURL)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: aiProxyURL) { _, v in Settings.shared.aiProxyURL = v }
                    Text("访问令牌（默认是你的邀请码）").font(.caption).foregroundStyle(Theme.ink2)
                    SecureField("HZ0001-XXXXXXXX", text: $aiProxyToken)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: aiProxyToken) { _, v in Settings.shared.aiProxyToken = v }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("接口地址").font(.caption).foregroundStyle(Theme.ink2)
                    TextField("https://api.deepseek.com/v1", text: $aiBaseURL)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: aiBaseURL) { _, v in Settings.shared.aiBaseURL = v }
                    Text("API Key").font(.caption).foregroundStyle(Theme.ink2)
                    HStack(spacing: 6) {
                        Group {
                            if showKey {
                                TextField("sk-...", text: aiKeyBinding)
                            } else {
                                SecureField("sk-...", text: aiKeyBinding)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        Button {
                            showKey.toggle()
                        } label: {
                            Image(systemName: showKey ? "eye.slash" : "eye")
                                .foregroundStyle(Theme.ink2)
                        }
                        .buttonStyle(.borderless)
                        .help(showKey ? "隐藏 Key" : "显示 Key")
                    }
                    Text("模型").font(.caption).foregroundStyle(Theme.ink2)
                    TextField("deepseek-chat", text: $aiModel)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: aiModel) { _, v in Settings.shared.aiModel = v }
                }
            }

            HStack(spacing: 10) {
                Button(isTestingAI ? "测试中…" : "测试润色") { testAI() }
                    .buttonStyle(.bordered)
                    .disabled(isTestingAI || aiAPIKey.isEmpty)
                Text(aiTestMessage)
                    .font(.caption)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(3)
                Spacer()
            }
        }
    }

    private var aiKeyBinding: Binding<String> {
        Binding(
            get: { Settings.shared.aiAPIKey },
            set: { Settings.shared.aiAPIKey = $0 }
        )
    }

    private func testAI() {
        isTestingAI = true
        aiTestMessage = "请求中…"
        AIPolisher.polish("呃那个我们今天下午把方案发给你啊就是先这样吧") { result in
            switch result {
            case .success(let text):
                aiTestMessage = "结果：" + text
            case .failure(let err):
                aiTestMessage = "失败：" + err.localizedDescription
            }
            isTestingAI = false
        }
    }

    // MARK: - 权限

    private var footer: some View {
        HStack {
            Text("累计使用 \(totalCount) 次")
                .font(.caption)
                .foregroundStyle(Theme.ink3)
            Spacer()
            if ActivationManager.shared.isFounderVIP {
                Label("创始用户 · 终身 VIP", systemImage: "crown.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
                    .padding(.trailing, 8)
            }
            Text(AppVersion.display)
                .font(.caption)
                .foregroundStyle(Theme.ink3)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(FrostedBarBackground())
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.line).frame(height: 1)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    // MARK: - 辅助

    /// 首页按钮悬停：上移 2px、阴影加深、底色加深 8%，150ms ease-out，光标变手型
    fileprivate struct HomeButtonHoverModifier: ViewModifier {
        var showsBackground = false
        @State private var hovering = false

        func body(content: Content) -> some View {
            content
                .padding(.horizontal, showsBackground ? 6 : 0)
                .padding(.vertical, showsBackground ? 2 : 0)
                .background(Capsule().fill(showsBackground && hovering
                                           ? Theme.ink.opacity(0.08)
                                           : Color.clear))
                .contentShape(Capsule())
                .offset(y: hovering ? -2 : 0)
                .shadow(color: .black.opacity(hovering ? 0.18 : 0.04),
                        radius: hovering ? 6 : 2,
                        y: hovering ? 3 : 1)
                .brightness(hovering ? -0.08 : 0)
                .animation(.easeOut(duration: 0.15), value: hovering)
                .onHover { inside in
                    guard inside != hovering else { return }
                    hovering = inside
                    if inside {
                        NSCursor.pointingHand.push()
                    } else {
                        NSCursor.pop()
                    }
                }
        }
    }

    private func card<Content: View>(stretchHeight: Bool = false,
                                     @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .padding(16)
            .frame(maxWidth: .infinity,
                   maxHeight: stretchHeight ? .infinity : nil,
                   alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
            .shadow(color: Theme.shadow, radius: 5, x: 0, y: 1)
    }

    private func refreshStats() {
        todayChars = UsageStats.shared.todayChars
        todayCount = UsageStats.shared.todayCount
        totalChars = UsageStats.shared.totalChars
        totalCount = UsageStats.shared.totalCount
        todaySeconds = UsageStats.shared.todaySeconds
        totalSeconds = UsageStats.shared.totalSeconds
        savedSeconds = UsageStats.shared.savedSeconds
        averageSpeed = UsageStats.shared.averageSpeed
        activityDays = UsageStats.shared.dailyPoints(days: 371)
        appRows = UsageStats.shared.appRows()
        historyItems = HistoryStore.shared.items
        candidates = WordLearner.shared.candidates
        micDevices = AudioDeviceManager.inputDevices()
        hasAccessibility = TextInjector.hasAccessibilityPermission
    }

    private func startRecording() {
        recorder.onCapture = { code, mods in
            Settings.shared.hotKeyCode = code
            Settings.shared.hotKeyModifiers = mods
            hotKeyDisplay = Settings.shared.hotKeyDisplay
            let status = HotkeyManager.shared.applyFromSettings()
            DispatchQueue.main.async {
                if status != noErr {
                    statusMessage = "这个组合键被系统占用，请换一个"
                } else if mods == 0 {
                    statusMessage = "已保存；单键会占用该键的正常输入"
                } else {
                    statusMessage = "已保存，按一下新快捷键确认能触发"
                }
            }
        }
        recorder.start()
    }
}

private extension View {
    func homeButtonHover(background: Bool = false) -> some View {
        modifier(SettingsView.HomeButtonHoverModifier(showsBackground: background))
    }
}

/// 导航栏 / 底部栏的磨砂玻璃背景
struct FrostedBarBackground: View {
    var body: some View {
        ZStack {
            VisualEffectView(material: .underWindowBackground, blending: .behindWindow)
            Theme.page.opacity(0.3)
            LinearGradient(colors: [Color.white.opacity(0.1), .clear],
                           startPoint: .top,
                           endPoint: .bottom)
        }
    }
}
