import CoreBluetooth
import Foundation
import QuartzCore

/// Автономный контроллер 8 сервоприводов MICRO23 (2 руки × 4-DoF) для прямой связи iPhone 11 с ESP32-S3 + PCA9685
/// по локальному Wi-Fi WebSocket (точка доступа робота 192.168.4.1:81) или Bluetooth Low Energy (BLE) без ПК.
final class ESP32ServoController: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var connectionStatus: String = "Автономная эмуляция 8× MICRO23"
    @Published var isConnected: Bool = false

    // Безопасные углы 8 приводов рук по CAD v7.2 (0.00 мм³ коллизий):
    // Pitch [-90..+45°], Roll [-3..+25°], Elbow [-67..0°], Wrist [-90..+90°]
    var rShoulderPitch: Float = 10
    var rShoulderRoll: Float = 14
    var rElbow: Float = -42
    var rWristRoll: Float = 0

    var lShoulderPitch: Float = 10
    var lShoulderRoll: Float = 14
    var lElbow: Float = -42
    var lWristRoll: Float = 0

    private var gesture: String = "idle"
    private var gestureTime: Float = 0
    private var elapsed: Float = 0
    private var lastSendTime: TimeInterval = 0

    private var wsTask: URLSessionWebSocketTask?
    private var bleManager: CBCentralManager?
    private var blePeripheral: CBPeripheral?
    private var bleTxChar: CBCharacteristic?

    private let serviceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private let txCharUUID  = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")

    func setGesture(_ name: String) {
        gesture = name
        gestureTime = 0
    }

    func connectWebSocket(urlString: String = "ws://192.168.4.1:81") {
        wsTask?.cancel(with: .goingAway, reason: nil)
        guard let url = URL(string: urlString) else {
            connectionStatus = "Неверный URL: \(urlString)"
            return
        }
        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: url)
        self.wsTask = task
        task.resume()
        isConnected = true
        connectionStatus = "Wi-Fi подключён: \(urlString)"
    }

    func startBLEScan() {
        connectionStatus = "Поиск BLE робота KRANG-EXO..."
        bleManager = CBCentralManager(delegate: self, queue: .main)
    }

    func step(dt: Float, mouthOpen: Float) {
        elapsed += dt
        gestureTime += dt
        let smooth = min(1.0, dt * 6.0)

        let breathe = sin(elapsed * 2.1)
        let talkBounce = mouthOpen * 16.0 * sin(elapsed * 11.0)

        var rSP: Float = 10.0 + breathe * 4.0 + talkBounce
        var rSR: Float = 14.0 + breathe * 2.0
        var rEL: Float = -42.0 - mouthOpen * 18.0
        var rWR: Float = mouthOpen * 25.0 * sin(elapsed * 5.5)

        var lSP: Float = 10.0 - breathe * 4.0 - talkBounce * 0.8
        var lSR: Float = 14.0 - breathe * 2.0
        var lEL: Float = -42.0 - mouthOpen * 15.0
        var lWR: Float = -mouthOpen * 25.0 * cos(elapsed * 5.0)

        if gesture == "wave" {
            rSP = -64.0 + sin(elapsed * 6.0) * 8.0
            rSR = 21.0 + sin(elapsed * 7.0) * 4.0
            rEL = -44.0 + cos(elapsed * 7.0) * 18.0
            rWR = sin(elapsed * 9.0) * 65.0
            if gestureTime > 3.5 { gesture = "idle" }
        } else if gesture == "grab" {
            rSP = -56.0
            rSR = 10.0
            rEL = -32.0
            rWR = gestureTime < 1.5 ? 85.0 : -45.0
            if gestureTime > 3.2 { gesture = "idle" }
        } else if gesture == "threaten" {
            rSP = -52.0 + sin(elapsed * 9.0) * 12.0
            rSR = 20.0
            rEL = -58.0
            rWR = 75.0 * sin(elapsed * 8.0)
            lSP = -52.0 + cos(elapsed * 9.0) * 12.0
            lSR = 20.0
            lEL = -58.0
            lWR = -75.0 * sin(elapsed * 8.0)
            if gestureTime > 3.5 { gesture = "idle" }
        }

        // Жёсткое ограничение безопасными диапазонами CAD v7.2 (0.00 мм³ коллизий)
        rShoulderPitch += (min(max(rSP, -90), 45) - rShoulderPitch) * smooth
        rShoulderRoll  += (min(max(rSR, -3), 25) - rShoulderRoll) * smooth
        rElbow         += (min(max(rEL, -67), 0) - rElbow) * smooth
        rWristRoll     += (min(max(rWR, -90), 90) - rWristRoll) * smooth

        lShoulderPitch += (min(max(lSP, -90), 45) - lShoulderPitch) * smooth
        lShoulderRoll  += (min(max(lSR, -3), 25) - lShoulderRoll) * smooth
        lElbow         += (min(max(lEL, -67), 0) - lElbow) * smooth
        lWristRoll     += (min(max(lWR, -90), 90) - lWristRoll) * smooth

        let now = CACurrentMediaTime()
        if isConnected && (now - lastSendTime >= 0.05) {
            lastSendTime = now
            sendServoPacket()
        }
    }

    private func sendServoPacket() {
        let json = String(
            format: #"{"ra":[%.1f,%.1f,%.1f,%.1f],"la":[%.1f,%.1f,%.1f,%.1f]}"#,
            rShoulderPitch, rShoulderRoll, rElbow, rWristRoll,
            lShoulderPitch, lShoulderRoll, lElbow, lWristRoll
        )
        if let ws = wsTask {
            ws.send(.string(json)) { _ in }
        }
        if let p = blePeripheral, let c = bleTxChar, let data = (json + "\n").data(using: .utf8) {
            p.writeValue(data, for: c, type: .withoutResponse)
        }
    }

    // MARK: - BLE Делегаты
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: [serviceUUID], options: nil)
        } else {
            connectionStatus = "Bluetooth выключен"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        central.stopScan()
        blePeripheral = peripheral
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        isConnected = true
        connectionStatus = "BLE подключён: \(peripheral.name ?? "KRANG-EXO")"
        peripheral.discoverServices([serviceUUID])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svcs = peripheral.services else { return }
        for s in svcs where s.uuid == serviceUUID {
            peripheral.discoverCharacteristics([txCharUUID], for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let chars = service.characteristics else { return }
        for c in chars where c.uuid == txCharUUID {
            bleTxChar = c
        }
    }
}
