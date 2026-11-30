import AVFoundation
import Foundation

/// 100% офлайн синтезатор каноничного МУЖСКОГО «противного мультяшного» голоса Кренга 1987 года:
/// перехватывает PCM из AVSpeechSynthesizer.write(), накладывает мужской гнусавый DSP + хрипотцу 44/19 Гц + эхо кабины
/// и выдаёт покадровую амплитуду для точного 3D Lip-Sync.
final class KrangVoiceSynthesizer: NSObject, ObservableObject {
    @Published var isSpeaking: Bool = false

    var onVisemeUpdate: ((Float, Float) -> Void)?
    var onSpeechStateChanged: ((Bool) -> Void)?

    private let synth = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let eqNode = AVAudioUnitEQ(numberOfBands: 2)

    private var dspPhase44: Float = 0
    private var dspPhase19: Float = 0
    private var pendingBuffers: Int = 0
    private var synthesisDone: Bool = false
    private var speakGen: Int = 0
    private let audioFormat = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!

    override init() {
        super.init()
        configureAudioEngine()
    }

    private func configureAudioEngine() {
        configureAudioSession()

        // 1. Умеренный сдвиг тона вверх (+180 центов ≈ +11%): голос остаётся строго МУЖСКИМ, но противно-мультяшным
        timePitch.pitch = 180.0
        timePitch.rate = 1.08

        // 2. Срез тёплого баса (< 240 Гц) + резкий гнусавый мультяшный пик 1350 Гц (+11 дБ)
        let hpBand = eqNode.bands[0]
        hpBand.filterType = .highPass
        hpBand.frequency = 240.0
        hpBand.bypass = false

        let nasalBand = eqNode.bands[1]
        nasalBand.filterType = .parametric
        nasalBand.frequency = 1350.0
        nasalBand.bandwidth = 1.1
        nasalBand.gain = 11.0
        nasalBand.bypass = false

        engine.attach(playerNode)
        engine.attach(timePitch)
        engine.attach(eqNode)

        engine.connect(playerNode, to: timePitch, format: audioFormat)
        engine.connect(timePitch, to: eqNode, format: audioFormat)
        engine.connect(eqNode, to: engine.mainMixerNode, format: audioFormat)

        // Tap на выход для реального Lip-Sync челюсти по звуковой волне
        eqNode.installTap(onBus: 0, bufferSize: 1024, format: audioFormat) { [weak self] buf, _ in
            guard let self = self, self.isSpeaking, let ch = buf.floatChannelData?[0] else { return }
            let n = Int(buf.frameLength)
            if n == 0 { return }
            var sumSq: Float = 0
            for i in stride(from: 0, to: n, by: 2) {
                let s = ch[i]
                sumSq += s * s
            }
            let rms = sqrt(sumSq / Float(max(1, n / 2)))
            let open = min(max((rms - 0.015) * 3.8, 0.0), 1.0)
            let wide = 0.34 + open * 0.35
            DispatchQueue.main.async {
                self.onVisemeUpdate?(open, wide)
            }
        }

        try? engine.start()
    }

    func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
        try? session.setActive(true)
    }

    private func selectMaleRussianVoice() -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.lowercased().hasPrefix("ru") }
        if let male = voices.first(where: { $0.gender == .male || $0.name.lowercased().contains("yuri") || $0.name.lowercased().contains("pavel") }) {
            return male
        }
        return AVSpeechSynthesisVoice(language: "ru-RU")
    }

    func speak(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        speakGen += 1
        let currentGen = speakGen

        synth.stopSpeaking(at: .immediate)
        playerNode.stop()
        if !engine.isRunning {
            try? engine.start()
        }
        playerNode.play()

        pendingBuffers = 0
        synthesisDone = false
        DispatchQueue.main.async {
            self.isSpeaking = true
            self.onSpeechStateChanged?(true)
        }

        let utter = AVSpeechUtterance(string: clean)
        utter.voice = selectMaleRussianVoice()
        utter.pitchMultiplier = 0.92 // базовый мужской баритон до формантного сдвига +180 центов
        utter.rate = 0.52
        utter.volume = 1.0

        synth.write(utter) { [weak self] pcmBuf in
            guard let self = self, currentGen == self.speakGen else { return }
            guard let audioBuf = pcmBuf as? AVAudioPCMBuffer, audioBuf.frameLength > 0 else {
                self.synthesisDone = true
                self.checkFinished(gen: currentGen)
                return
            }

            if let processed = self.applyKrangSlimyRaspDSP(to: audioBuf) {
                self.pendingBuffers += 1
                self.playerNode.scheduleBuffer(processed) { [weak self] in
                    guard let self = self, currentGen == self.speakGen else { return }
                    self.pendingBuffers = max(0, self.pendingBuffers - 1)
                    self.checkFinished(gen: currentGen)
                }
            }
        }
    }

    private func checkFinished(gen: Int) {
        if synthesisDone && pendingBuffers <= 0 {
            DispatchQueue.main.async {
                guard gen == self.speakGen else { return }
                self.isSpeaking = false
                self.onVisemeUpdate?(0.0, 0.35)
                self.onSpeechStateChanged?(false)
            }
        }
    }

    /// Побитовая обработка буфера: влажная хрипотца мозга Кренга (AM 44 Гц + 19 Гц), перегруз tanh и эхо био-кабины 12 мс
    private func applyKrangSlimyRaspDSP(to inputBuf: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frameCount = Int(inputBuf.frameLength)
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(frameCount)),
              let outCh = outBuf.floatChannelData?[0] else { return nil }
        outBuf.frameLength = AVAudioFrameCount(frameCount)

        let sr = Float(audioFormat.sampleRate)
        var temp = [Float](repeating: 0, count: frameCount)

        if let fCh = inputBuf.floatChannelData?[0] {
            for i in 0..<frameCount { temp[i] = fCh[i] }
        } else if let i16Ch = inputBuf.int16ChannelData?[0] {
            for i in 0..<frameCount { temp[i] = Float(i16Ch[i]) / 32768.0 }
        } else {
            return nil
        }

        let dPhase44 = 2.0 * Float.pi * 44.0 / sr
        let dPhase19 = 2.0 * Float.pi * 19.0 / sr
        let echoDelay = max(1, Int(0.012 * sr))

        for i in 0..<frameCount {
            dspPhase44 += dPhase44
            dspPhase19 += dPhase19
            if dspPhase44 > 2.0 * .pi { dspPhase44 -= 2.0 * .pi }
            if dspPhase19 > 2.0 * .pi { dspPhase19 -= 2.0 * .pi }

            let mod = (1.0 - 0.38 * sin(dspPhase44)) * (1.0 + 0.15 * sin(dspPhase19))
            let distorted = tanh(temp[i] * mod * 2.65)
            outCh[i] = distorted * 0.88
        }

        // Короткий металлический резонанс био-кабины (12 мс)
        if frameCount > echoDelay {
            for i in echoDelay..<frameCount {
                outCh[i] = min(max(outCh[i] + outCh[i - echoDelay] * 0.16, -0.96), 0.96)
            }
        }
        return outBuf
    }
}
