import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var renderer = KrangMetalRenderer()
    @StateObject private var vision = VisionTracker()
    @StateObject private var voice = KrangVoiceSynthesizer()
    @StateObject private var speech = OfflineSpeechController()
    @StateObject private var aiBrain = KrangAIBrain()
    @StateObject private var servos = ESP32ServoController()

    // Калибровка активного окна 96×54 мм под жёлтый пояс экзоскелета (по умолчанию — ваши проверенные настройки с iPhone 11)
    @AppStorage("krang_cal_x_mm") private var calXMm: Double = 9.5
    @AppStorage("krang_cal_y_mm") private var calYMm: Double = -7.0
    @AppStorage("krang_cal_scale_pct") private var calScalePct: Double = 105.0
    @AppStorage("krang_cal_flip180") private var calFlip180: Bool = false
    @AppStorage("krang_esp_url") private var espUrl: String = "ws://192.168.4.1:81"

    @State private var showGrid: Bool = false
    @State private var showDrawer: Bool = false
    @State private var subtitleText: String = ""
    @State private var subtitleTask: Task<Void, Never>?
    @State private var manualQuestion: String = ""
    @State private var waveReplyIdx: Int = 0

    private let servoTimer = Timer.publish(every: 0.033, on: .main, in: .common).autoconnect()
    private let waveReplies = [
        "Вижу твой взмах рукой! Приветствую тебя из автономной био-кабины Измерения Икс!",
        "О, машешь мне ладонью? Машу щупальцами в ответ! Все сенсоры работают без компьютера!",
        "Привет-привет! Рука захвачена, восемь приводов экзоскелета готовы к бою!"
    ]

    var body: some View {
        GeometryReader { geo in
            let pxPerMm = max(4.5, geo.size.height / 65.2)
            let apertureH = geo.size.height * 0.828
            let apertureW = min(geo.size.width * 0.682, apertureH * (16.0 / 9.0))

            ZStack {
                Color.black.ignoresSafeArea()

                // Активное окно 96×54 мм (16:9), точно совпадающее с вырезом в жёлтом поясе
                ZStack {
                    KrangMetalViewRepresentable(renderer: renderer)

                    // Субтитры распознанной речи и ответа Кренга
                    if !subtitleText.isEmpty {
                        VStack {
                            Text(subtitleText)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.78))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.cyan.opacity(0.45), lineWidth: 1)
                                )
                                .cornerRadius(8)
                                .padding(.top, 8)
                                .padding(.horizontal, 10)
                            Spacer()
                        }
                    }

                    // Нижний мини-HUD
                    VStack {
                        Spacer()
                        HStack {
                            Text("OFFLINE 100%")
                            Spacer()
                            Text(vision.statusTag)
                            Spacer()
                            Text(vision.handDetected ? "HAND: \(vision.handGesture.uppercased())" : "HAND: SCAN")
                            Spacer()
                            Text("\(renderer.fps) FPS")
                        }
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.cyan.opacity(showGrid ? 0.88 : 0.22))
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                    }

                    // Калибровочная сетка 96×54 мм
                    if showGrid {
                        ZStack {
                            Rectangle()
                                .strokeBorder(style: StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                                .foregroundColor(.yellow)
                            Rectangle()
                                .fill(Color.cyan.opacity(0.6))
                                .frame(height: 1)
                            Rectangle()
                                .fill(Color.cyan.opacity(0.6))
                                .frame(width: 1)
                            VStack {
                                Text("ОКНО ПОЯСА 96 × 54 ММ (IPHONE 11 OFFLINE)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(.yellow)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.82))
                                    .cornerRadius(4)
                                    .padding(.top, 6)
                                Spacer()
                            }
                        }
                    }
                }
                .frame(width: apertureW, height: apertureH)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .rotationEffect(.degrees(calFlip180 ? 180 : 0))
                .scaleEffect(calScalePct / 100.0)
                .offset(x: calXMm * pxPerMm, y: calYMm * pxPerMm)
                .contentShape(Rectangle())
                .onTapGesture {
                    triggerPokeReaction()
                }

                // Верхние угловые кнопки: микрофон слева и настройки справа
                VStack {
                    HStack {
                        Button(action: toggleMic) {
                            Text("🎙")
                                .font(.system(size: 16))
                                .frame(width: 38, height: 38)
                                .background(micButtonColor)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 1))
                        }
                        Spacer()
                        Button(action: { withAnimation { showDrawer.toggle() } }) {
                            Text("⚙")
                                .font(.system(size: 16))
                                .foregroundColor(.white.opacity(0.8))
                                .frame(width: 38, height: 38)
                                .background(Color(white: 0.12).opacity(0.65))
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    Spacer()
                }

                // Боковая панель настроек, калибровки и управления GGUF / ESP32-S3
                if showDrawer {
                    HStack {
                        Spacer()
                        settingsDrawerView
                            .frame(width: min(370, geo.size.width * 0.88))
                            .padding(10)
                    }
                    .transition(.move(edge: .trailing))
                }
            }
        }
        .ignoresSafeArea()
        .onAppear(perform: setupAutonomousCabin)
        .onReceive(servoTimer) { _ in
            servos.step(dt: 0.033, mouthOpen: renderer.targetMouthOpen)
        }
    }

    private var micButtonColor: Color {
        switch speech.vadState {
        case "recording": return Color.green.opacity(0.9)
        case "thinking": return Color.yellow.opacity(0.9)
        case "listening": return Color.red.opacity(0.82)
        default: return Color(white: 0.15).opacity(0.6)
        }
    }

    private var settingsDrawerView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("⚙ KRANG-OS // 100% ОФЛАЙН")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.yellow)
                    Spacer()
                    Button("✕") { withAnimation { showDrawer = false } }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.gray.opacity(0.35))
                        .cornerRadius(6)
                }

                // 1. Калибровка окна 96×54 мм
                VStack(alignment: .leading, spacing: 6) {
                    Text("Калибровка окна 96×54 мм:")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.gray)
                    HStack {
                        Text(String(format: "Сдвиг X: %.1f мм", calXMm)).font(.system(size: 11))
                        Slider(value: $calXMm, in: -20...20, step: 0.5)
                    }
                    HStack {
                        Text(String(format: "Сдвиг Y: %.1f мм", calYMm)).font(.system(size: 11))
                        Slider(value: $calYMm, in: -15...15, step: 0.5)
                    }
                    HStack {
                        Text(String(format: "Масштаб: %.0f%%", calScalePct)).font(.system(size: 11))
                        Slider(value: $calScalePct, in: 70...130, step: 1)
                    }
                    HStack(spacing: 6) {
                        Button("📏 Сетка") { showGrid.toggle() }.buttonStyle(MiniBtnStyle())
                        Button("🔄 180°") {
                            calFlip180.toggle()
                            vision.flip180 = calFlip180
                        }.buttonStyle(MiniBtnStyle())
                        Button("↺ Сброс") {
                            calXMm = 9.5; calYMm = -7.0; calScalePct = 105.0; calFlip180 = false
                            vision.flip180 = false
                        }.buttonStyle(MiniBtnStyle())
                    }
                }
                .padding(8)
                .background(Color.black.opacity(0.45))
                .cornerRadius(10)

                // 2. Быстрый тест действий и голоса
                VStack(alignment: .leading, spacing: 6) {
                    Text("Действия, мужской голос и вопросы:")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.gray)
                    HStack(spacing: 6) {
                        Button("👋 Взмах") { triggerWaveAction() }.buttonStyle(MiniBtnStyle(accent: true))
                        Button("✊ Угроза") { triggerFistAction() }.buttonStyle(MiniBtnStyle())
                        Button("🔊 Тест голоса") {
                            voice.speak("Му-ха-ха! Мой мужской голос из Измерения Икс работает полностью без компьютера и интернета!")
                        }.buttonStyle(MiniBtnStyle())
                    }
                    HStack(spacing: 6) {
                        TextField("Спроси Кренга...", text: $manualQuestion)
                            .font(.system(size: 11))
                            .padding(6)
                            .background(Color.black.opacity(0.7))
                            .cornerRadius(6)
                        Button("➤") {
                            let q = manualQuestion
                            manualQuestion = ""
                            handleUserQuestion(q)
                        }.buttonStyle(MiniBtnStyle(accent: true))
                    }
                }
                .padding(8)
                .background(Color.black.opacity(0.45))
                .cornerRadius(10)

                // 3. Офлайн нейросеть GGUF (Metal GPU)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Автономный ИИ-мозг (iPhone 11 A13 Metal):")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.gray)
                    Text(aiBrain.engineStatus)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.cyan)
                    if aiBrain.isDownloadingModel {
                        ProgressView(value: aiBrain.downloadProgress)
                            .tint(.yellow)
                    } else {
                        HStack(spacing: 6) {
                            Button("⬇ Qwen 0.5B (390 МБ)") {
                                Task { await aiBrain.downloadOfflineQwenModel(compact05B: true) }
                            }.buttonStyle(MiniBtnStyle(accent: true))
                            Button("⬇ Qwen 1.5B (980 МБ)") {
                                Task { await aiBrain.downloadOfflineQwenModel(compact05B: false) }
                            }.buttonStyle(MiniBtnStyle())
                            Button("↻ Файлы") {
                                Task { await aiBrain.scanAndLoadLocalGGUF() }
                            }.buttonStyle(MiniBtnStyle())
                        }
                    }
                }
                .padding(8)
                .background(Color.black.opacity(0.45))
                .cornerRadius(10)

                // 4. Прямое подключение к ESP32-S3 (8× MICRO23)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Приводы рук ESP32-S3 + PCA9685:")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.gray)
                    HStack(spacing: 6) {
                        TextField("ws://192.168.4.1:81", text: $espUrl)
                            .font(.system(size: 11))
                            .padding(6)
                            .background(Color.black.opacity(0.7))
                            .cornerRadius(6)
                        Button("Wi-Fi") { servos.connectWebSocket(urlString: espUrl) }.buttonStyle(MiniBtnStyle(accent: true))
                        Button("BLE") { servos.startBLEScan() }.buttonStyle(MiniBtnStyle())
                    }
                    Text(servos.connectionStatus)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.green)
                }
                .padding(8)
                .background(Color.black.opacity(0.45))
                .cornerRadius(10)
            }
            .padding(10)
        }
        .background(Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.96))
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.2), lineWidth: 1))
    }

    // MARK: - Инициализация и обработчики событий
    private func setupAutonomousCabin() {
        UIApplication.shared.isIdleTimerDisabled = true
        vision.flip180 = calFlip180

        vision.onTargetUpdate = { x, y, z in
            renderer.setHeadTarget(x: x, y: y, z: z)
        }
        vision.onHandFollowUpdate = { hx, hy, active in
            renderer.setHandFollow(x: hx, y: hy, active: active)
        }
        vision.onHandGestureTriggered = { gesture in
            switch gesture {
            case "wave": triggerWaveAction()
            case "fist": triggerFistAction()
            case "too_close": triggerPokeReaction()
            default: break
            }
        }

        voice.onVisemeUpdate = { open, wide in
            renderer.setMouthViseme(open: open, wide: wide)
        }
        voice.onSpeechStateChanged = { speaking in
            speech.setPausedForKrangSpeech(speaking)
        }

        speech.onFinalQuestion = { question in
            handleUserQuestion(question)
        }

        vision.start()
        speech.requestAuthorizationAndStart()

        renderer.emotion = "scheming"
        renderer.triggerAction("wave", duration: 3.0)
        servos.setGesture("wave")
        let hello = "Автономная био-кабина Кренга запущена! Компьютер больше не нужен! Помаши мне рукой или задай вопрос вслух!"
        showSubtitle("Кренг: \(hello)", duration: 5.5)
        voice.speak(hello)
    }

    private func toggleMic() {
        let next = !speech.isListening && speech.vadState == "off"
        speech.setHandsFree(next)
        showSubtitle(next ? "🎙 Офлайн-микрофон включён — говорите!" : "🔇 Микрофон выключен", duration: 2.4)
    }

    private func triggerWaveAction() {
        renderer.emotion = "happy"
        renderer.triggerAction("wave", duration: 3.5)
        servos.setGesture("wave")
        let phrase = waveReplies[waveReplyIdx % waveReplies.count]
        waveReplyIdx += 1
        showSubtitle("👋 \(phrase)", duration: 4.0)
        if !voice.isSpeaking {
            voice.speak(phrase)
        }
    }

    private func triggerFistAction() {
        renderer.emotion = "angry"
        renderer.triggerAction("threaten", duration: 3.2)
        servos.setGesture("threaten")
        let phrase = "Кулаком мне грозишь?! Сейчас мои манипуляторы покажут тебе мощь Измерения Икс!"
        showSubtitle("✊ \(phrase)", duration: 4.0)
        if !voice.isSpeaking {
            voice.speak(phrase)
        }
    }

    private func triggerPokeReaction() {
        renderer.emotion = "surprised"
        renderer.triggerAction("poke", duration: 2.3)
        servos.setGesture("grab")
        let phrase = "Эй! Убери руки от стекла моей био-кабины!"
        showSubtitle("✋ \(phrase)", duration: 3.2)
        if !voice.isSpeaking {
            voice.speak(phrase)
        }
    }

    private func handleUserQuestion(_ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        showSubtitle("Вы: \(q)", duration: 4.0)
        Task {
            let reply = await aiBrain.answer(q)
            renderer.emotion = reply.emotion
            if reply.gesture != "idle" {
                renderer.triggerAction(reply.gesture, duration: 3.2)
            }
            servos.setGesture(reply.gesture)
            showSubtitle("Кренг: \(reply.text)", duration: 6.0)
            voice.speak(reply.text)
        }
    }

    private func showSubtitle(_ text: String, duration: TimeInterval = 4.5) {
        subtitleText = text
        subtitleTask?.cancel()
        subtitleTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            if !Task.isCancelled {
                await MainActor.run { subtitleText = "" }
            }
        }
    }
}

struct MiniBtnStyle: ButtonStyle {
    var accent: Bool = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(accent ? Color.blue : Color(white: 0.22))
            .cornerRadius(7)
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
    }
}
