import AVFoundation
import Foundation
import Speech

/// 100% офлайн-распознавание русской речи на процессоре iPhone 11 (SFSpeechRecognizer, requiresOnDeviceRecognition).
/// В нативном iOS-приложении работает параллельно с фронтальной камерой TrueDepth без конфликтов Safari.
final class OfflineSpeechController: NSObject, ObservableObject {
    @Published var isListening: Bool = false
    @Published var vadState: String = "off" // "off" | "listening" | "recording" | "thinking"
    @Published var partialTranscript: String = ""

    var onFinalQuestion: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    private var handsFreeEnabled: Bool = true
    private var pausedForKrangSpeech: Bool = false
    private var silenceCommitTimer: Timer?
    private var latestText: String = ""

    func requestAuthorizationAndStart() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if status == .authorized {
                    self.handsFreeEnabled = true
                    self.startListeningSession()
                } else {
                    self.vadState = "off"
                }
            }
        }
    }

    func setHandsFree(_ enabled: Bool) {
        handsFreeEnabled = enabled
        if enabled && !pausedForKrangSpeech {
            startListeningSession()
        } else {
            stopListeningSession()
            vadState = "off"
        }
    }

    func setPausedForKrangSpeech(_ speaking: Bool) {
        pausedForKrangSpeech = speaking
        if speaking {
            stopListeningSession()
        } else if handsFreeEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self = self, self.handsFreeEnabled, !self.pausedForKrangSpeech else { return }
                self.startListeningSession()
            }
        }
    }

    private func startListeningSession() {
        guard handsFreeEnabled, !pausedForKrangSpeech, !isListening else { return }
        guard let recognizer = recognizer, recognizer.isAvailable else { return }

        stopListeningSession()

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        self.request = req
        self.latestText = ""

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.request?.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isListening = true
            vadState = "listening"
        } catch {
            isListening = false
            vadState = "off"
            return
        }

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self else { return }
            if let res = result {
                let text = res.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    DispatchQueue.main.async {
                        self.latestText = text
                        self.partialTranscript = text
                        self.vadState = "recording"
                        self.scheduleSilenceCommit(isFinal: res.isFinal)
                    }
                }
            }
            if error != nil {
                DispatchQueue.main.async {
                    self.stopListeningSession()
                    if self.handsFreeEnabled && !self.pausedForKrangSpeech {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            self.startListeningSession()
                        }
                    }
                }
            }
        }
    }

    private func scheduleSilenceCommit(isFinal: Bool) {
        silenceCommitTimer?.invalidate()
        let delay: TimeInterval = isFinal ? 0.15 : 1.05
        silenceCommitTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            let question = self.latestText.trimmingCharacters(in: .whitespacesAndNewlines)
            self.latestText = ""
            guard question.count >= 2 else { return }

            self.stopListeningSession()
            self.vadState = "thinking"
            self.onFinalQuestion?(question)
        }
    }

    private func stopListeningSession() {
        silenceCommitTimer?.invalidate()
        silenceCommitTimer = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        isListening = false
    }
}
