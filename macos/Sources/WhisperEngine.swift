import Foundation
import AVFoundation
import WhisperKit

/// 语音识别引擎的统一接口，便于在系统识别与 Whisper 之间切换
protocol RecognitionEngine: AnyObject {
    var onPartial: ((String) -> Void)? { get set }
    var onFinal: ((String) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    var onStatus: ((String) -> Void)? { get set }
    var isRunning: Bool { get }
    func start() throws
    func stop()
}

// MARK: - Whisper 模型管理

/// 负责 WhisperKit 模型的下载、加载与缓存
@MainActor
final class WhisperModelManager: ObservableObject {
    static let shared = WhisperModelManager()

    enum Phase: Equatable {
        case idle          // 尚未下载
        case downloading   // 下载中
        case loading       // 加载模型
        case ready         // 已就绪
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0
    @Published private(set) var loadedModel: String?

    private var kit: WhisperKit?
    private var preparing: Task<WhisperKit, Error>?
    private var previewKit: WhisperKit?
    private var previewPreparing: Task<WhisperKit, Error>?

    /// 可用模型档位
    static let modelOptions: [(id: String, title: String, size: String)] = [
        ("openai_whisper-small",
         "标准 · small",
         "约 480MB"),
        ("openai_whisper-large-v3-v20240930_turbo_632MB",
         "高精度 · large-v3 turbo",
         "约 630MB")
    ]

    /// 国内镜像优先，失败再回退官方源
    private static let downloadHosts = ["https://hf-mirror.com", "https://huggingface.co"]

    var isReady: Bool {
        if case .ready = phase { return true }
        return false
    }

    /// 已加载好的模型实例；未就绪返回 nil，不会触发下载
    func readyKit() -> WhisperKit? {
        kit
    }

    // MARK: - 实时预览专用小模型（base，速度更快）

    /// 较小的预览模型，只用于录音中实时出字，最终结果仍用用户选的大模型
    static let previewModel = "openai_whisper-base"

    /// 已加载好的预览模型；未就绪返回 nil
    func readyPreviewKit() -> WhisperKit? {
        previewKit
    }

    /// 后台准备预览模型，不阻塞录音
    func preparePreviewInBackground() {
        guard previewKit == nil, previewPreparing == nil else { return }
        Task {
            _ = try? await loadPreview()
        }
    }

    func loadPreview() async throws -> WhisperKit {
        if let previewKit {
            return previewKit
        }
        if let previewPreparing {
            return try await previewPreparing.value
        }
        let task = Task.detached(priority: .userInitiated) { () throws -> WhisperKit in
            let folder = try await Self.downloadModel(variant: Self.previewModel) { _ in }
            let config = WhisperKitConfig(modelFolder: folder.path,
                                          verbose: false,
                                          prewarm: false,
                                          load: true)
            return try await WhisperKit(config)
        }
        previewPreparing = task
        do {
            let kit = try await task.value
            previewKit = kit
            previewPreparing = nil
            vlog("Whisper 预览模型已就绪")
            return kit
        } catch {
            previewPreparing = nil
            throw error
        }
    }

    /// 已下载就直接加载；未下载则返回任务供界面展示进度
    func load(model: String) async throws -> WhisperKit {
        if let kit, loadedModel == model {
            return kit
        }
        if let preparing {
            return try await preparing.value
        }

        phase = .downloading
        progress = 0

        let task = Task.detached(priority: .userInitiated) { [weak self] () throws -> WhisperKit in
            let folder = try await Self.downloadModel(variant: model) { value in
                Task { @MainActor in
                    self?.progress = value
                }
            }
            await MainActor.run {
                self?.phase = .loading
            }
            let config = WhisperKitConfig(modelFolder: folder.path,
                                          verbose: false,
                                          prewarm: false,
                                          load: true)
            return try await WhisperKit(config)
        }

        preparing = task
        do {
            let kit = try await task.value
            self.kit = kit
            self.loadedModel = model
            self.progress = 1
            self.phase = .ready
            preparing = nil
            vlog("Whisper 模型已就绪: \(model)")
            return kit
        } catch {
            preparing = nil
            phase = .failed(error.localizedDescription)
            vlog("Whisper 模型加载失败: \(error.localizedDescription)")
            throw error
        }
    }

    /// 后台预热，不阻塞录音
    func prepareInBackground(model: String) {
        guard !isReady, preparing == nil else { return }
        Task {
            _ = try? await load(model: model)
        }
    }

    func resetFailure() {
        if case .failed = phase {
            phase = .idle
        }
    }

    /// 切换模型档位时清掉旧模型，重新下载/加载
    func resetForModelChange() {
        preparing?.cancel()
        preparing = nil
        kit = nil
        loadedModel = nil
        progress = 0
        phase = .idle
    }

    // MARK: - 模型下载

    /// 直接通过 HTTP 拉取模型文件。
    /// 不用 HubApi：它依赖 HEAD 响应的元数据头，部分网络环境（代理/CDN）会缺失这些头导致下载失败。
    nonisolated static func downloadModel(variant: String,
                                          progress: @escaping (Double) -> Void) async throws -> URL {
        var lastError: Error?
        for host in downloadHosts {
            do {
                return try await downloadModel(variant: variant, from: host, progress: progress)
            } catch {
                lastError = error
                vlog("从 \(host) 下载模型失败: \(error.localizedDescription)")
            }
        }
        throw lastError ?? NSError(domain: "VoiceInput", code: 20,
                                   userInfo: [NSLocalizedDescriptionKey: "模型下载失败"])
    }

    private nonisolated static func downloadModel(variant: String,
                                                  from host: String,
                                                  progress: @escaping (Double) -> Void) async throws -> URL {
        struct RemoteFile {
            let path: String
            let size: Int64
        }
        struct DownloadJob {
            let url: URL
            let destination: URL
            let size: Int64
        }

        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/huggingface/models/argmaxinc/whisperkit-coreml/\(variant)",
                                    isDirectory: true)

        // 1. 模型本体
        let modelFiles = try await fetchFileList(host: host, repo: "argmaxinc/whisperkit-coreml",
                                                 path: variant, recursive: true)
        guard !modelFiles.isEmpty else {
            throw NSError(domain: "VoiceInput", code: 24,
                          userInfo: [NSLocalizedDescriptionKey: "模型文件列表为空"])
        }
        var jobs: [DownloadJob] = []
        for file in modelFiles {
            let relative = file.path.hasPrefix(variant + "/")
                ? String(file.path.dropFirst(variant.count + 1))
                : file.path
            guard let url = URL(string: "\(host)/argmaxinc/whisperkit-coreml/resolve/main/\(file.path)") else { continue }
            jobs.append(DownloadJob(url: url, destination: root.appendingPathComponent(relative), size: file.size))
        }

        // 2. 词表文件：WhisperKit 默认会临时去 Hub 下载，这里一起下载好，保证之后完全离线
        let tokenizerRepo = tokenizerRepoName(for: variant)
        let tokenizerNames: Set<String> = ["tokenizer.json", "tokenizer_config.json", "vocab.json",
                                           "merges.txt", "added_tokens.json", "special_tokens_map.json",
                                           "normalizer.json"]
        if let tokenizerFiles = try? await fetchFileList(host: host, repo: tokenizerRepo,
                                                        path: "", recursive: false) {
            for file in tokenizerFiles {
                let name = (file.path as NSString).lastPathComponent
                guard tokenizerNames.contains(name) else { continue }
                guard let url = URL(string: "\(host)/\(tokenizerRepo)/resolve/main/\(file.path)") else { continue }
                jobs.append(DownloadJob(url: url, destination: root.appendingPathComponent(name), size: file.size))
            }
        }

        let total = max(1, jobs.reduce(Int64(0)) { $0 + $1.size })
        var done: Int64 = 0

        for job in jobs {
            // 已下载完整则跳过，实现断点续传
            if job.size > 0,
               let attrs = try? FileManager.default.attributesOfItem(atPath: job.destination.path),
               (attrs[.size] as? NSNumber)?.int64Value == job.size {
                done += job.size
                progress(Double(done) / Double(total))
                continue
            }

            let base = done
            let downloader = FileDownloader(destination: job.destination) { written in
                let current = base + min(written, job.size)
                progress(Double(current) / Double(total))
            }
            try await downloader.start(job.url)
            done += job.size
            progress(Double(done) / Double(total))
        }
        return root
    }

    private nonisolated static func fetchFileList(host: String,
                                                  repo: String,
                                                  path: String,
                                                  recursive: Bool) async throws -> [(path: String, size: Int64)] {
        var address = "\(host)/api/models/\(repo)/tree/main"
        if !path.isEmpty {
            address += "/\(path)"
        }
        address += recursive ? "?recursive=true" : ""
        guard let url = URL(string: address) else {
            throw NSError(domain: "VoiceInput", code: 21,
                          userInfo: [NSLocalizedDescriptionKey: "模型地址无效"])
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard statusCode == 200 else {
            throw NSError(domain: "VoiceInput", code: 22,
                          userInfo: [NSLocalizedDescriptionKey: "获取文件列表失败（HTTP \(statusCode)）"])
        }
        guard let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw NSError(domain: "VoiceInput", code: 23,
                          userInfo: [NSLocalizedDescriptionKey: "文件列表格式异常"])
        }
        return items.compactMap { item in
            guard item["type"] as? String == "file", let path = item["path"] as? String else { return nil }
            return (path, (item["size"] as? NSNumber)?.int64Value ?? 0)
        }
    }

    /// 模型档位对应的 Whisper 词表仓库
    private nonisolated static func tokenizerRepoName(for variant: String) -> String {
        if variant.contains("large-v3") { return "openai/whisper-large-v3" }
        if variant.contains("large-v2") { return "openai/whisper-large-v2" }
        if variant.contains("medium") { return "openai/whisper-medium" }
        if variant.contains("small") { return "openai/whisper-small" }
        if variant.contains("base") { return "openai/whisper-base" }
        if variant.contains("tiny") { return "openai/whisper-tiny" }
        return "openai/whisper-large-v3"
    }
}

// MARK: - Whisper 引擎

/// 边录边做轻量转写显示实时文字，松开快捷键后再整段校准，追求更高准确率
final class WhisperEngine: RecognitionEngine {
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onStatus: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var hasTap = false
    private var startedAt: Date?
    private(set) var isRunning = false

    /// 串行化 start/stop，避免快捷键抖动时重复安装 tap
    private let stateLock = NSLock()
    private var configObserver: NSObjectProtocol?

    init() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            // 异步到下一轮主循环，避免在 engine.start() 持有锁时同步回调造成死锁
            DispatchQueue.main.async {
                self?.handleAudioConfigurationChange()
            }
        }
    }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
    }

    /// 已录到的 16kHz 采样，用于边说边出字
    private let samplesLock = NSLock()
    private var samples: [Float] = []
    private var partialTask: Task<Void, Never>?
    private var session = UUID()
    private var lastPartialText = ""

    func start() throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRunning else { return }

        samplesLock.lock()
        samples.removeAll(keepingCapacity: true)
        samplesLock.unlock()

        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: 16_000,
                                         channels: 1,
                                         interleaved: false) else {
            throw NSError(domain: "VoiceInput", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建 16kHz 音频格式"])
        }

        let input = engine.inputNode
        // 先彻底停掉上一轮会话，避免在已运行或已有 tap 的节点上重复安装导致原生异常
        if engine.isRunning {
            engine.stop()
        }
        input.removeTap(onBus: 0)
        hasTap = false

        let savedMic = Settings.shared.microphoneDeviceID
        if savedMic > 0 {
            let id = AudioDeviceID(savedMic)
            if AudioDeviceManager.isInputDeviceAvailable(id) {
                AudioDeviceManager.setInputDevice(id, on: engine)
            } else {
                vlog("麦克风不可用，回退系统默认：id=\(savedMic)")
            }
        }

        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate >= 8_000, inFormat.channelCount > 0 else {
            throw NSError(domain: "VoiceInput", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "麦克风不可用，请在系统设置中检查声音输入设备"])
        }
        guard let conv = AVAudioConverter(from: inFormat, to: format) else {
            throw NSError(domain: "VoiceInput", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "音频格式转换初始化失败"])
        }
        converter = conv

        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [weak self] buffer, _ in
            self?.append(buffer, to: format)
        }
        hasTap = true

        if Settings.shared.muteSpeakerDuringRecording {
            AudioDeviceManager.setOutputMuted(true)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            if Settings.shared.muteSpeakerDuringRecording {
                AudioDeviceManager.setOutputMuted(false)
            }
            throw error
        }

        startedAt = Date()
        isRunning = true
        session = UUID()
        lastPartialText = ""
        startPartialLoop()
        // 模型没准备好时顺手预热，小文件下载/加载期间继续录音
        Task { @MainActor in
            WhisperModelManager.shared.prepareInBackground(model: Settings.shared.whisperModel)
            WhisperModelManager.shared.preparePreviewInBackground()
        }
    }

    func stop() {
        stateLock.lock()
        let wasRunning = isRunning
        isRunning = false
        let loop = partialTask
        partialTask?.cancel()
        partialTask = nil
        session = UUID()
        lastPartialText = ""
        if engine.isRunning {
            engine.stop()
        }
        engine.inputNode.removeTap(onBus: 0)
        hasTap = false
        stateLock.unlock()

        if Settings.shared.muteSpeakerDuringRecording {
            AudioDeviceManager.setOutputMuted(false)
        }
        converter = nil

        guard wasRunning else { return }

        let duration = Date().timeIntervalSince(startedAt ?? Date())
        startedAt = nil

        samplesLock.lock()
        let raw = samples
        samplesLock.unlock()
        let speech = extractSpeech(raw,
                                   leadingPadding: 4_800,
                                   trailingPadding: 8_000,
                                   minSpeechSeconds: 0.2)
        let audio = speech.audio

        // 语音太短或几乎没有有效人声时直接跳过，避免 Whisper 对静音产生幻听
        guard duration >= 0.35, audio.count > 6_400, speech.speechSeconds >= 0.3 else {
            vlog("Whisper 跳过：语音不足 duration=\(String(format: "%.2f", duration))s speech=\(String(format: "%.2f", speech.speechSeconds))s run=\(String(format: "%.2f", speech.longestRunSeconds))s")
            onFinal?("")
            return
        }

        onStatus?("Whisper 正在校准整段…")
        let model = Settings.shared.whisperModel
        Task {
            // 等最后一次实时预览转写结束，避免两个解码任务抢模型
            _ = await loop?.value
            do {
                let kit = try await WhisperModelManager.shared.load(model: model)
                let options = finalOptions(for: kit, audioSeconds: Double(audio.count) / 16_000)
                let results = try await kit.transcribe(audioArray: audio, decodeOptions: options)
                let rawText = results.map(\.text).joined()
                let text = cleanOutput(rawText)
                let quality = quality(of: results)
                let rejected = shouldReject(text, results: results, speechSeconds: speech.speechSeconds)
                let output = rejected ? "" : NumberNormalizer.normalize(PunctuationRestorer.shared.restore(text))
                await MainActor.run {
                    vlog("Whisper 转写: raw=【\(rawText)】 clean=【\(text)】 out=【\(output)】 avg=\(quality.avg.map { String(format: "%.2f", $0) } ?? "-") comp=\(quality.compression.map { String(format: "%.2f", $0) } ?? "-") speech=\(String(format: "%.2f", speech.speechSeconds))s run=\(String(format: "%.2f", speech.longestRunSeconds))s")
                    if rejected {
                        vlog("Whisper 过滤幻听: 【\(text)】")
                        self.onFinal?("")
                    } else {
                        self.onFinal?(output)
                    }
                }
            } catch {
                await MainActor.run {
                    vlog("Whisper 转写失败: \(error.localizedDescription)")
                    self.onError?(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - 实时预览

    /// 录音中麦克风被拔掉或切换时安全停止，避免下一轮在无效格式上安装 tap 崩溃
    private func handleAudioConfigurationChange() {
        stateLock.lock()
        guard isRunning, let started = startedAt, Date().timeIntervalSince(started) > 0.5 else {
            stateLock.unlock()
            return
        }
        isRunning = false
        partialTask?.cancel()
        partialTask = nil
        session = UUID()
        lastPartialText = ""
        if engine.isRunning {
            engine.stop()
        }
        engine.inputNode.removeTap(onBus: 0)
        hasTap = false
        stateLock.unlock()

        if Settings.shared.muteSpeakerDuringRecording {
            AudioDeviceManager.setOutputMuted(false)
        }
        vlog("音频设备发生变化，已停止本次录音")
        onError?("麦克风连接发生变化，本次录音已停止，请重新按快捷键")
    }

    /// 预览只看最近 15 秒，控制每次解码耗时
    private static let previewMaxSamples = 16_000 * 15

    private static let previewOptions = DecodingOptions(task: .transcribe,
                                                       language: "zh",
                                                       temperature: 0,
                                                       temperatureFallbackCount: 0,
                                                       usePrefillCache: false,
                                                       detectLanguage: false,
                                                       skipSpecialTokens: true,
                                                       withoutTimestamps: true,
                                                       suppressBlank: true,
                                                       compressionRatioThreshold: 2.2,
                                                       logProbThreshold: -1.0,
                                                       firstTokenLogProbThreshold: -1.2)

    private static let finalOptions = DecodingOptions(task: .transcribe,
                                                      language: "zh",
                                                      temperature: 0,
                                                      temperatureFallbackCount: 0,
                                                      usePrefillCache: false,
                                                      detectLanguage: false,
                                                      skipSpecialTokens: true,
                                                      withoutTimestamps: true,
                                                      suppressBlank: true,
                                                      compressionRatioThreshold: 2.2,
                                                      logProbThreshold: -1.0,
                                                      firstTokenLogProbThreshold: -1.2,
                                                      chunkingStrategy: .vad)

    /// 按音频长度组装最终解码参数：
    /// - 30 秒以内不切块，避免 VAD 在句子中间切开后拼接导致断句混乱
    private func finalOptions(for kit: WhisperKit, audioSeconds: Double) -> DecodingOptions {
        var options = Self.finalOptions
        options.chunkingStrategy = audioSeconds > 28 ? .vad : nil
        return options
    }

    private func startPartialLoop() {
        let sid = session
        partialTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 700_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                await self.updatePartial(session: sid)
            }
        }
    }

    /// 用最近一段音频做一次转写，刷新胶囊里的文字
    private func updatePartial(session sid: UUID) async {
        guard isRunning, session == sid else { return }

        samplesLock.lock()
        let total = samples.count
        let snapshot = total > Self.previewMaxSamples
            ? Array(samples.suffix(Self.previewMaxSamples))
            : samples
        samplesLock.unlock()

        let speech = extractSpeech(snapshot,
                                   leadingPadding: 2_400,
                                   trailingPadding: 3_200,
                                   minSpeechSeconds: 0.5)
        // 只在用户还在说话时解码：静音或残留噪音反复喂给 base 模型正是实时预览幻听的主要来源
        guard speech.audio.count > 6_400, speech.tailSpeechSeconds >= 0.15 else { return }

        guard let kit = await MainActor.run(body: {
            WhisperModelManager.shared.readyPreviewKit() ?? WhisperModelManager.shared.readyKit()
        }) else { return }

        guard let results = try? await kit.transcribe(audioArray: speech.audio, decodeOptions: Self.previewOptions) else { return }
        let text = cleanOutput(results.map(\.text).joined())
        let rejected = shouldReject(text, results: results, speechSeconds: speech.speechSeconds)
        if rejected, !text.isEmpty {
            await MainActor.run { vlog("Whisper 预览过滤: 【\(text)】") }
        }
        let output = rejected ? "" : NumberNormalizer.normalize(PunctuationRestorer.shared.restore(text, log: false))
        await publishPartial(output, session: sid)
    }

    private func publishPartial(_ text: String, session sid: UUID) async {
        await MainActor.run {
            guard self.isRunning, self.session == sid else { return }
            guard text != self.lastPartialText else { return }
            self.lastPartialText = text
            self.onPartial?(text)
        }
    }

    // MARK: - 音频写入 / 文本清洗

    /// Whisper 对中文常输出繁体，统一转成简体
    private func simplifiedChinese(_ text: String) -> String {
        (text as NSString).applyingTransform(StringTransform("Hant-Hans"), reverse: false) as String? ?? text
    }

    /// 去掉 Whisper 在静音/结尾常见的幻听尾巴
    private func cleanOutput(_ raw: String) -> String {
        let normalized = simplifiedChinese(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        // 静音段常见的日文幻听，整段丢弃
        if isJapaneseHallucination(normalized) { return "" }
        var text = normalized
        // 特殊 token 泄漏兜底：模型遇到词表外内容时可能输出 <unk> 或 <|...|>
        text = text.replacingOccurrences(of: #"<unk>|<\|[^|]*\|>"#, with: "", options: .regularExpression)
        // Whisper 偶尔在汉字或中文标点后插入空格，影响断句观感，这里去掉
        text = text.replacingOccurrences(of: #"(?<=[\p{Han}，。！？、；：])\s+(?=\p{Han})"#,
                                         with: "",
                                         options: .regularExpression)
        // 模型偶尔输出半角逗号，中文语境统一成全角
        text = text.replacingOccurrences(of: #"(?<=\p{Han}),"#, with: "，", options: .regularExpression)
        text = text.replacingOccurrences(of: #",(?=\p{Han})"#, with: "，", options: .regularExpression)
        let suffixes = ["Thank you for watching.", "Thank you for watching",
                        "Thanks for watching.", "Thanks for watching",
                        "Thank you.", "Thank you",
                        "谢谢观看。", "谢谢观看", "感谢观看", "谢谢大家观看",
                        "谢谢收看", "感谢收看", "我们下期再见", "下期再见",
                        "请订阅", "请订阅我的频道", "订阅我的频道", "点赞订阅",
                        "请不吝点赞", "请不吝点赞订阅",
                        "字幕由Amara.org社区提供", "字幕by索兰娅",
                        "ご視聴ありがとうございました", "チャンネル登録お願いします"]
        var stripped = true
        while stripped && !text.isEmpty {
            stripped = false
            for suffix in suffixes where text.lowercased().hasSuffix(suffix.lowercased()) {
                text = String(text.dropLast(suffix.count))
                text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                stripped = true
                break
            }
        }
        // 处理 "Thank You!"、重复多次、Thank God 等变体结尾
        let pattern = #"(?i)[\s\p{P}]*(thank\s*you\s*for\s*watching|thanks\s*for\s*watching|thank\s*you|thanks|thank\s*god|谢谢观看|感谢观看|谢谢大家|谢谢收看|感谢收看|我们下期再见|下期再见|请订阅[^。！？]*|订阅我的频道|关注我的频道|请不吝点赞[^。！？]*|字幕由[^。！？]*提供|字幕by[^。！？]*|ご視聴[^。！？]*|チャンネル登録[^。！？]*|MBC\s*뉴스)[\s\p{P}]*$"#
        while let range = text.range(of: pattern, options: .regularExpression), !range.isEmpty {
            text.removeSubrange(range)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 去掉结尾一长串致谢/语气词，例如“谢谢大家谢谢好”“谢谢大家谢谢大家谢谢”
        // 要求至少 5 个填充单元，避免误删正常说的“谢谢大家”
        let fillerTail = #"(?i)(?:(?:谢谢|感谢|大家|各位|朋友们|观看|收看|收听|关注|点赞|订阅|转发|支持|再见|下期|拜拜|好|嗯|啊|哦|呃|thank\s*you|thanks|thank\s*god|[，,。.!！？?\s、])){5,}$"#
        while let range = text.range(of: fillerTail, options: .regularExpression), !range.isEmpty {
            text.removeSubrange(range)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 结尾同一个字重复两次以上（“直接用好好”“嗯嗯”），前面还有正文时视为幻听尾巴
        let compact = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        var chars = Array(compact)
        if chars.count >= 3, let last = chars.last {
            var repeats = 0
            while repeats < chars.count, chars[chars.count - 1 - repeats] == last {
                repeats += 1
            }
            if repeats >= 2 && repeats < chars.count {
                chars.removeLast(repeats)
                text = String(chars).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            }
        }
        // 去掉尾部残留的连续省略号/点号
        while let last = text.last, last == "." || last == "…" || last == "。" || last == "，" || last == "," {
            text.removeLast()
        }
        // 中文句号结尾补回来
        if !text.isEmpty, text.last != "!" && text.last != "?" && text.last != "！" && text.last != "？" {
            text += "。"
        }
        return text
    }

    /// 假名占比较高且汉字很少时，判定为 Whisper 的日文幻听
    private func isJapaneseHallucination(_ text: String) -> Bool {
        var kana = 0
        var han = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF:
                kana += 1
            case 0x4E00...0x9FFF:
                han += 1
            default:
                break
            }
        }
        guard kana > 0 else { return false }
        return kana * 2 >= han
    }

    /// 韩文幻听（例如 MBC 뉴스）
    private func isKoreanHallucination(_ text: String) -> Bool {
        var hangul = 0
        var han = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xAC00...0xD7AF:
                hangul += 1
            case 0x4E00...0x9FFF:
                han += 1
            default:
                break
            }
        }
        return hangul > 0 && han == 0
    }

    /// 识别结果的置信度：平均对数概率越低越不可信，压缩比越高越像复读
    private func quality(of results: [TranscriptionResult]) -> (avg: Float?, compression: Float?) {
        let segments = results.flatMap { $0.segments }
        guard !segments.isEmpty else { return (nil, nil) }
        return (segments.map { $0.avgLogprob }.min(),
                segments.map { $0.compressionRatio }.max())
    }

    private func shouldReject(_ text: String, results: [TranscriptionResult], speechSeconds: Double) -> Bool {
        guard !text.isEmpty else { return true }

        let q = quality(of: results)
        if let compression = q.compression, compression > 2.4 { return true }
        if let avg = q.avg {
            if avg < -2.0 { return true }
            if avg < -1.2 && text.count >= 6 { return true }
        }

        if isJapaneseHallucination(text) || isKoreanHallucination(text) { return true }
        if isKnownHallucination(text) { return true }
        if isRepetitive(text) { return true }

        // 语速上限：正常中文口述每秒约 4~6 字，远超这个密度基本是模型在编
        if text.count > Int(speechSeconds * 12) + 12 { return true }

        // 不到 1 秒的音频只识别出一个字，多半是环境噪音
        let compact = String(text.filter { $0.isLetter || $0.isNumber })
        if compact.count <= 1 && speechSeconds < 1.0 { return true }
        return false
    }

    /// Whisper 在静音段常输出的固定模板
    private func isKnownHallucination(_ text: String) -> Bool {
        let patterns = [
            #"(?i)(请不吝点赞|明镜与点点栏目|字幕由\s*amara|amara\.org|字幕by|thank you for watching|thanks for watching|subscribe to|ご視聴|チャンネル登録|ありがとうございました|mbc\s*뉴스)"#,
            #"^(点赞|关注|订阅|转发|打赏|谢谢观看|感谢观看|我们下期再见|下期再见)[。！!，,、\s]*$"#
        ]
        return patterns.contains {
            text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    /// 整段复读或字符种类过少，通常是解码循环
    private func isRepetitive(_ text: String) -> Bool {
        let compact = text.filter { $0.isLetter || $0.isNumber }
        guard compact.count >= 4 else { return false }
        let chars = Array(compact)
        if Set(chars).count == 1 { return true }

        // 同一个字连续出现 3 次以上（好好好、谢谢谢）
        var run = 1
        for index in 1..<chars.count {
            run = chars[index] == chars[index - 1] ? run + 1 : 1
            if run >= 3 { return true }
        }

        // 整段是同一个 3~6 字片段的重复（好好有好好有）
        if chars.count >= 6 {
            for length in 3...min(6, chars.count / 2) where chars.count % length == 0 {
                let pattern = Array(chars[0..<length])
                var repeated = true
                var index = length
                while index < chars.count {
                    if Array(chars[index..<index + length]) != pattern {
                        repeated = false
                        break
                    }
                    index += length
                }
                if repeated { return true }
            }
        }

        guard chars.count >= 8 else { return false }
        let maxPattern = min(6, chars.count / 3)
        if maxPattern >= 2 {
            for length in 2...maxPattern {
                let pattern = Array(chars[0..<length])
                var index = 0
                var repeats = 0
                while index + length <= chars.count,
                      Array(chars[index..<index + length]) == pattern {
                    repeats += 1
                    index += length
                }
                if repeats >= 3 && index >= chars.count - 2 { return true }
            }
        }

        return Double(Set(chars).count) / Double(chars.count) < 0.2
    }

    private struct SpeechExtraction {
        let audio: [Float]
        let speechSeconds: Double
        let totalSeconds: Double
        let longestRunSeconds: Double
        let tailSpeechSeconds: Double
    }

    /// 基于能量做轻量 VAD：去掉首尾静音，并在几乎没有有效人声时直接返回空音频
    private func extractSpeech(_ input: [Float],
                               leadingPadding: Int,
                               trailingPadding: Int,
                               minSpeechSeconds: Double) -> SpeechExtraction {
        let sampleRate = 16_000
        let frameLength = 320 // 20ms
        let frameSeconds = Double(frameLength) / Double(sampleRate)
        let totalSeconds = Double(input.count) / Double(sampleRate)
        guard input.count >= frameLength else {
            return SpeechExtraction(audio: [], speechSeconds: 0, totalSeconds: totalSeconds,
                                    longestRunSeconds: 0, tailSpeechSeconds: 0)
        }

        let frameCount = input.count / frameLength
        var levels = [Float](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            let start = frame * frameLength
            var sum: Float = 0
            for index in start..<(start + frameLength) {
                sum += input[index] * input[index]
            }
            levels[frame] = sqrt(sum / Float(frameLength))
        }

        // 用最安静的 10% 帧估计底噪。阈值上限不能压得太低，
        // 否则持续的环境噪音会整段被当成“人声”送进 Whisper。
        let sorted = levels.sorted()
        let noiseFloor = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.1))]
        let threshold = min(max(0.003, noiseFloor * 3.0), 0.04)

        var active = [Bool](repeating: false, count: frameCount)
        for frame in 0..<frameCount where levels[frame] > threshold {
            active[frame] = true
        }

        // 向两侧扩 2 帧，保留字头字尾的辅音
        var expanded = active
        for frame in 0..<frameCount where active[frame] {
            for offset in max(0, frame - 2)...min(frameCount - 1, frame + 2) {
                expanded[offset] = true
            }
        }

        guard let first = expanded.firstIndex(of: true),
              let last = expanded.lastIndex(of: true) else {
            return SpeechExtraction(audio: [], speechSeconds: 0, totalSeconds: totalSeconds,
                                    longestRunSeconds: 0, tailSpeechSeconds: 0)
        }

        // 敲键盘、碰到麦克风这类短促噪音通常只有一两帧，真人说话会形成连续的音节
        var longestRun = 0
        var currentRun = 0
        for flag in expanded {
            currentRun = flag ? currentRun + 1 : 0
            longestRun = max(longestRun, currentRun)
        }

        let speechSeconds = Double(expanded.filter { $0 }.count) * frameSeconds
        let tailFrames = min(frameCount, Int(0.8 / frameSeconds))
        let tailSpeechSeconds = Double(expanded.suffix(tailFrames).filter { $0 }.count) * frameSeconds
        let longestRunSeconds = Double(longestRun) * frameSeconds

        let empty = SpeechExtraction(audio: [], speechSeconds: speechSeconds,
                                     totalSeconds: totalSeconds,
                                     longestRunSeconds: longestRunSeconds,
                                     tailSpeechSeconds: tailSpeechSeconds)
        guard speechSeconds >= minSpeechSeconds, longestRunSeconds >= 0.12 else { return empty }
        // 超过 2 秒的录音里有效人声不足 8%，基本是静音或环境噪音
        if totalSeconds > 2.0 && speechSeconds / totalSeconds < 0.08 { return empty }

        let start = max(0, first * frameLength - leadingPadding)
        let end = min(input.count, (last + 1) * frameLength + trailingPadding)
        return SpeechExtraction(audio: Array(input[start..<end]),
                                speechSeconds: speechSeconds,
                                totalSeconds: totalSeconds,
                                longestRunSeconds: longestRunSeconds,
                                tailSpeechSeconds: tailSpeechSeconds)
    }

    private func append(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) {
        guard let converter else { return }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 2048
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if status == .error {
            vlog("Whisper 音频转换失败: \(error?.localizedDescription ?? "未知")")
            return
        }
        if out.frameLength > 0 {
            if let channel = out.floatChannelData?[0] {
                let chunk = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
                samplesLock.lock()
                samples.append(contentsOf: chunk)
                samplesLock.unlock()
            }
        }
    }
}

// MARK: - 单文件下载

/// 带进度回调的单文件下载，完成时把文件移动到目标位置
private final class FileDownloader: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let onProgress: (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var finished = false

    init(destination: URL, onProgress: @escaping (Int64) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
        super.init()
    }

    func start(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 3600
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.session = session
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(statusCode) else {
            finish(.failure(NSError(domain: "VoiceInput", code: 30,
                                    userInfo: [NSLocalizedDescriptionKey: "下载失败（HTTP \(statusCode)）"])))
            return
        }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(()))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        guard !finished else { return }
        finished = true
        session?.invalidateAndCancel()
        switch result {
        case .success:
            continuation?.resume()
        case .failure(let error):
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }
}
