import Foundation
import Speech
import AVFoundation

/// 基于系统 Speech 框架的离线实时识别（中文）
final class SpeechRecognizer: RecognitionEngine {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var hasTap = false
    private(set) var isRunning = false

    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onStatus: ((String) -> Void)?

    func start() throws {
        guard let recognizer, recognizer.isAvailable else {
            throw NSError(domain: "VoiceInput", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "系统语音识别当前不可用"])
        }
        cleanup()

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        // 让系统自动加标点、做断句，避免输出一整段没有停顿的文字
        req.addsPunctuation = true
        // 不强制离线：设备上中文语言包未就绪时，强制离线会导致完全识别不出字
        req.requiresOnDeviceRecognition = false
        // 注入自定义词典，提升人名、产品名的识别准确率
        let words = Settings.shared.customWords.filter { !$0.isEmpty }
        if !words.isEmpty {
            req.contextualStrings = words
        }
        request = req

        let inputNode = audioEngine.inputNode
        // 切换到用户选定的输入设备（-1 表示系统默认）
        let savedMic = Settings.shared.microphoneDeviceID
        if savedMic > 0 {
            AudioDeviceManager.setInputDevice(AudioDeviceID(savedMic), on: audioEngine)
        }
        let format = inputNode.outputFormat(forBus: 0)
        if hasTap {
            inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            req.append(buffer)
        }
        hasTap = true

        if Settings.shared.muteSpeakerDuringRecording {
            AudioDeviceManager.setOutputMuted(true)
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            if Settings.shared.muteSpeakerDuringRecording {
                AudioDeviceManager.setOutputMuted(false)
            }
            throw error
        }

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                DispatchQueue.main.async {
                    if result.isFinal {
                        vlog("识别最终结果: \(text)")
                        self.onFinal?(text)
                    } else {
                        self.onPartial?(text)
                    }
                }
            }
            if let error {
                vlog("识别错误: \(error.localizedDescription)")
                DispatchQueue.main.async { self.onError?(error.localizedDescription) }
            }
        }
        isRunning = true
    }

    /// 停止录音，让系统把最后一段识别完（最终结果通过 onFinal 返回）
    func stop() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if hasTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        request?.endAudio()
        isRunning = false
        if Settings.shared.muteSpeakerDuringRecording {
            AudioDeviceManager.setOutputMuted(false)
        }
    }

    private func cleanup() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if hasTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        request?.endAudio()
        request = nil
        task = nil
        isRunning = false
        if Settings.shared.muteSpeakerDuringRecording {
            AudioDeviceManager.setOutputMuted(false)
        }
    }
}
