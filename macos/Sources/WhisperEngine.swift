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

    /// 已录到的 16kHz 采样，用于边说边出字
    private let samplesLock = NSLock()
    private var samples: [Float] = []
    private var partialTask: Task<Void, Never>?
    private var session = UUID()

    func start() throws {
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
        let savedMic = Settings.shared.microphoneDeviceID
        if savedMic > 0 {
            AudioDeviceManager.setInputDevice(AudioDeviceID(savedMic), on: engine)
        }
        let inFormat = input.outputFormat(forBus: 0)
        guard let conv = AVAudioConverter(from: inFormat, to: format) else {
            throw NSError(domain: "VoiceInput", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "音频格式转换初始化失败"])
        }
        converter = conv

        if hasTap {
            input.removeTap(onBus: 0)
            hasTap = false
        }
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
        startPartialLoop()
        // 模型没准备好时顺手预热，小文件下载/加载期间继续录音
        Task { @MainActor in
            WhisperModelManager.shared.prepareInBackground(model: Settings.shared.whisperModel)
            WhisperModelManager.shared.preparePreviewInBackground()
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        let loop = partialTask
        partialTask?.cancel()
        partialTask = nil
        session = UUID()
        if engine.isRunning {
            engine.stop()
        }
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        if Settings.shared.muteSpeakerDuringRecording {
            AudioDeviceManager.setOutputMuted(false)
        }
        converter = nil

        let duration = Date().timeIntervalSince(startedAt ?? Date())
        startedAt = nil

        samplesLock.lock()
        let raw = samples
        samplesLock.unlock()
        let audio = trimSilence(raw)

        // 太短视为误触，避免 Whisper 对空白音频产生幻听内容
        guard duration >= 0.35, audio.count > 8_000 else {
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
                let results = try await kit.transcribe(audioArray: audio, decodeOptions: Self.finalOptions)
                let text = cleanOutput(results.map(\.text).joined())
                await MainActor.run {
                    vlog("Whisper 转写完成: 【\(text)】")
                    self.onFinal?(text)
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

    /// 预览只看最近 15 秒，控制每次解码耗时
    private static let previewMaxSamples = 16_000 * 15

    private static let previewOptions = DecodingOptions(task: .transcribe,
                                                       language: "zh",
                                                       temperature: 0,
                                                       temperatureFallbackCount: 0,
                                                       detectLanguage: false,
                                                       skipSpecialTokens: true,
                                                       withoutTimestamps: true,
                                                       suppressBlank: true)

    private static let finalOptions = DecodingOptions(task: .transcribe,
                                                      language: "zh",
                                                      temperature: 0,
                                                      temperatureFallbackCount: 1,
                                                      detectLanguage: false,
                                                      skipSpecialTokens: true,
                                                      suppressBlank: true,
                                                      chunkingStrategy: .vad)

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

        // 不足 0.8 秒先不转，避免空白音频产生幻听
        guard snapshot.count > 12_800 else { return }

        guard let kit = await MainActor.run(body: {
            WhisperModelManager.shared.readyPreviewKit() ?? WhisperModelManager.shared.readyKit()
        }) else { return }

        guard let results = try? await kit.transcribe(audioArray: snapshot, decodeOptions: Self.previewOptions) else { return }
        let text = cleanOutput(results.map(\.text).joined())
        guard !text.isEmpty else { return }

        await MainActor.run {
            guard self.isRunning, self.session == sid else { return }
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
        let suffixes = ["Thank you for watching.", "Thank you for watching",
                        "Thanks for watching.", "Thanks for watching",
                        "Thank you.", "Thank you",
                        "谢谢观看。", "谢谢观看", "感谢观看", "谢谢大家观看",
                        "字幕由Amara.org社区提供", "字幕by索兰娅"]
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
        let pattern = #"(?i)[\s\p{P}]*(thank\s*you\s*for\s*watching|thanks\s*for\s*watching|thank\s*you|thanks|thank\s*god|谢谢观看|感谢观看|谢谢大家|谢谢收看|字幕由[^。！？]*提供)[\s\p{P}]*$"#
        while let range = text.range(of: pattern, options: .regularExpression), !range.isEmpty {
            text.removeSubrange(range)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// 去掉首尾静音，避免 Whisper 对着空白音频编出「Thank you」
    private func trimSilence(_ input: [Float]) -> [Float] {
        guard !input.isEmpty else { return [] }
        let window = 320 // 20ms
        var firstLoud = -1
        var lastLoud = -1
        var index = 0
        while index + window <= input.count {
            var sum: Float = 0
            for i in index..<(index + window) {
                sum += input[i] * input[i]
            }
            if sqrt(sum / Float(window)) > 0.003 {
                if firstLoud < 0 { firstLoud = index }
                lastLoud = index + window
            }
            index += window
        }
        guard firstLoud >= 0, lastLoud > firstLoud else { return [] }
        let start = max(0, firstLoud - 8_000)         // 留 0.5 秒
        let end = min(input.count, lastLoud + 12_800) // 留 0.8 秒
        return Array(input[start..<end])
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
