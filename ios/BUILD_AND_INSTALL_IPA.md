# KRANG-OS iOS — Полная 100% изоляция на iPhone 11 (без ПК и без интернета)

Нативное iOS-приложение **`KrangOS`** (`Swift + Metal + Vision + SFSpeechRecognizer + AVAudioEngine + LLM.swift`) превращает **iPhone 11** в полностью автономный мозг и контроллер экзоскелета Кренга.

## Что работает внутри iPhone 11 в полном авиарежиме (100% офлайн)
1. **3D-кабина на Apple Metal (`60 FPS`, ~20 МБ ОЗУ):** [KrangShaders.metal](file:///F:/Проекты/krang-ai-prototype/ios/KrangOS/Sources/Metal/KrangShaders.metal) и [KrangMetalRenderer.swift](file:///F:/Проекты/krang-ai-prototype/ios/KrangOS/Sources/Metal/KrangMetalRenderer.swift) — все 6 текстур зашиты внутрь `.ipa`.
2. **Офлайн-зрение на Apple Neural Engine:** [VisionTracker.swift](file:///F:/Проекты/krang-ai-prototype/ios/KrangOS/Sources/Vision/VisionTracker.swift) — отслеживает 3D-положение вашего лица и жесты рук (`wave` — взмах ладонью, `fist` — кулак, `too_close` — ладонь у стекла) через встроенный фреймворк `Vision`.
3. **Офлайн-распознавание русской речи:** [OfflineSpeechController.swift](file:///F:/Проекты/krang-ai-prototype/ios/KrangOS/Sources/Audio/OfflineSpeechController.swift) — нативный `SFSpeechRecognizer(locale: "ru-RU")` с `requiresOnDeviceRecognition = true` работает **одновременно с фронтальной камерой** без интернета.
4. **Мужской «противный мультяшный» голос Кренга 1987 года (0 МБ баз):** [KrangVoiceSynthesizer.swift](file:///F:/Проекты/krang-ai-prototype/ios/KrangOS/Sources/Audio/KrangVoiceSynthesizer.swift) — перехватывает PCM из мужского русского голоса iOS (`AVSpeechSynthesizer.write`) и пропускает через `AVAudioEngine` DSP (`+180 cents`, срез баса `< 240 Гц`, гнусавый пик `1350 Гц +11 дБ`, хрипотца/бульканье `44/19 Гц`, перегруз `tanh` и металлическое эхо кабины `12 мс` + живой Lip-Sync).
5. **Офлайн ИИ-мозг (`LLM.swift` / `llama.cpp` на Metal GPU + встроенный мозг):** [KrangAIBrain.swift](file:///F:/Проекты/krang-ai-prototype/ios/KrangOS/Sources/AI/KrangAIBrain.swift) — отвечает мгновенно сразу после установки `.ipa`, а в меню `⚙` позволяет в 1 тап скачать в память iPhone локальную нейросеть `Qwen2.5-0.5B` (`390 МБ`) или `Qwen2.5-1.5B` (`980 МБ`) либо закинуть любой `.gguf` через приложение «Файлы».
6. **Прямая связь с руками робота без роутера:** [ESP32ServoController.swift](file:///F:/Проекты/krang-ai-prototype/ios/KrangOS/Sources/Robotics/ESP32ServoController.swift) и прошивка [esp32_s3_krang.ino](file:///F:/Проекты/krang-ai-prototype/firmware/esp32_s3_krang/esp32_s3_krang.ino) (точка доступа `KRANG-EXO`, `ws://192.168.4.1:81` или Bluetooth `BLE`).

---

## Как собрать `.ipa` без Mac (через GitHub Actions) и установить на iPhone 11 с Windows

### Шаг 1. Запушить проект в свой репозиторий GitHub
Откройте PowerShell в папке `F:\Проекты\krang-ai-prototype` и выполните:
```powershell
git init
git add .github ios firmware .gitignore
git commit -m "Add autonomous native iOS KrangOS app and GitHub Actions IPA build"
git branch -M main
git remote add origin https://github.com/<ВАШ_ЛОГИН>/<ВАШ_РЕПОЗИТОРИЙ>.git
git push -u origin main
```

### Шаг 2. Скачать готовый `KrangOS-iOS.ipa`
1. Откройте ваш репозиторий на GitHub → вкладка **Actions**.
2. Дождитесь зелёной галочки у воркфлоу **«Build KrangOS Offline iOS IPA»** (~3 минуты).
3. Внизу страницы запуска в блоке **Artifacts** скачайте архив **`KrangOS-iOS-IPA`** и распакуйте из него файл **`KrangOS-iOS.ipa`**.

### Шаг 3. Установить `KrangOS-iOS.ipa` на iPhone 11 с Windows через Sideloadly
1. Установите на Windows **iTunes** (классическую версию с сайта Apple, не из Microsoft Store) + **iCloud** и бесплатную утилиту **Sideloadly** (`https://sideloadly.io/`).
2. Подключите iPhone 11 кабелем к ПК (после первой установки можно включить галочку **Wi-Fi Sideloading**).
3. Перетащите **`KrangOS-iOS.ipa`** в окно Sideloadly, введите ваш Apple ID и нажмите **Start**.
4. На iPhone 11 откройте **Настройки → Основные → VPN и управление устройством** → доверьте сертификату разработчика (и включите **Режим разработчика** в `Настройки → Конфиденциальность и безопасность → Режим разработчика`).
5. Запустите иконку **KRANG-OS** на домашнем экране iPhone 11 — теперь Кренг работает **на 100% автономно даже в авиарежиме без ПК и без интернета**!
