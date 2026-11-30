/**
 * Автономная прошивка контроллера экзоскелета KRANG-OS (ESP32-S3 + PCA9685, 8× MICRO23).
 * Обеспечивает 100% изоляцию от ПК и домашнего роутера:
 * 1) Поднимает собственную Wi-Fi точку доступа "KRANG-EXO" (пароль: "dimensionx", IP: 192.168.4.1)
 * 2) Запускает WebSocket-сервер на порту 81 (ws://192.168.4.1:81)
 * 3) Поднимает BLE UART сервис ("KRANG-EXO") для управления вообще без Wi-Fi
 * 4) Управляет 8 микро-сервоприводами MICRO23 через I2C-драйвер PCA9685 (50 Гц)
 *    строго в безопасных границах CAD v7.2 (0.00 мм³ коллизий).
 */

#include <WiFi.h>
#include <WebSocketsServer.h>
#include <Wire.h>
#include <Adafruit_PWMServoDriver.h>
#include <ArduinoJson.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>

const char* AP_SSID = "KRANG-EXO";
const char* AP_PASS = "dimensionx";

WebSocketsServer webSocket = WebSocketsServer(81);
Adafruit_PWMServoDriver pca = Adafruit_PWMServoDriver(0x40);

// Калибровка импульсов MICRO23 на PCA9685 (50 Гц, 4096 тиков = 20000 мкс)
#define SERVO_MIN_TICKS  125  // ~610 мкс (-90°)
#define SERVO_MID_TICKS  307  // ~1500 мкс (0°)
#define SERVO_MAX_TICKS  490  // ~2390 мкс (+90°)

// Каналы PCA9685 для 8 сервоприводов рук (CAD v7.2):
// Правая рука (-X): 0=Pitch, 1=Roll, 2=Elbow, 3=Wrist
// Левая рука  (+X): 4=Pitch, 5=Roll, 6=Elbow, 7=Wrist
float clampF(float v, float lo, float hi) {
  return v < lo ? lo : (v > hi ? hi : v);
}

uint16_t degToTicks(float deg) {
  float norm = (clampF(deg, -90.0f, 90.0f) + 90.0f) / 180.0f;
  return (uint16_t)(SERVO_MIN_TICKS + norm * (SERVO_MAX_TICKS - SERVO_MIN_TICKS));
}

void applyJsonPacket(const char* payload) {
  StaticJsonDocument<256> doc;
  if (deserializeJson(doc, payload)) return;

  JsonArray ra = doc["ra"];
  JsonArray la = doc["la"];
  if (!ra.isNull() && ra.size() == 4) {
    float rPitch = clampF(ra[0], -90.0f, 45.0f);
    float rRoll  = clampF(ra[1], -3.0f,  25.0f);
    float rElbow = clampF(ra[2], -67.0f, 0.0f);
    float rWrist = clampF(ra[3], -90.0f, 90.0f);

    pca.setPWM(0, 0, degToTicks(rPitch));
    pca.setPWM(1, 0, degToTicks(rRoll));
    pca.setPWM(2, 0, degToTicks(rElbow));
    pca.setPWM(3, 0, degToTicks(rWrist));
  }

  if (!la.isNull() && la.size() == 4) {
    float lPitch = clampF(la[0], -90.0f, 45.0f);
    float lRoll  = clampF(la[1], -3.0f,  25.0f);
    float lElbow = clampF(la[2], -67.0f, 0.0f);
    float lWrist = clampF(la[3], -90.0f, 90.0f);

    pca.setPWM(4, 0, degToTicks(-lPitch));
    pca.setPWM(5, 0, degToTicks(-lRoll));
    pca.setPWM(6, 0, degToTicks(-lElbow));
    pca.setPWM(7, 0, degToTicks(lWrist));
  }
}

void onWebSocketEvent(uint8_t num, WStype_t type, uint8_t * payload, size_t length) {
  if (type == WStype_TEXT && length > 0) {
    applyJsonPacket((const char*)payload);
  }
}

class BleRxCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *pCharacteristic) override {
    String val = pCharacteristic->getValue();
    if (val.length() > 0) {
      applyJsonPacket(val.c_str());
    }
  }
};

void setupBLE() {
  BLEDevice::init("KRANG-EXO");
  BLEServer *pServer = BLEDevice::createServer();
  BLEService *pService = pServer->createService("6E400001-B5A3-F393-E0A9-E50E24DCCA9E");
  BLECharacteristic *pRx = pService->createCharacteristic(
    "6E400002-B5A3-F393-E0A9-E50E24DCCA9E",
    BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR
  );
  pRx->setCallbacks(new BleRxCallbacks());
  pService->start();
  BLEAdvertising *pAdv = BLEDevice::getAdvertising();
  pAdv->addServiceUUID("6E400001-B5A3-F393-E0A9-E50E24DCCA9E");
  pAdv->start();
}

void setup() {
  Serial.begin(115200);
  Wire.begin(8, 9); // SDA=GPIO8, SCL=GPIO9 на ESP32-S3
  pca.begin();
  pca.setPWMFreq(50);

  // Исходная нейтральная поза (CAD v7.2: 0.00 мм³ коллизий)
  applyJsonPacket("{\"ra\":[10,14,-42,0],\"la\":[10,14,-42,0]}");

  WiFi.mode(WIFI_AP);
  WiFi.softAP(AP_SSID, AP_PASS);
  webSocket.begin();
  webSocket.onEvent(onWebSocketEvent);

  setupBLE();
  Serial.println("KRANG-EXO Autonomous AP (192.168.4.1:81) + BLE Ready!");
}

void loop() {
  webSocket.loop();
}
