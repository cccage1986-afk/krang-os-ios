import AVFoundation
import Foundation
import Vision
import UIKit

/// Офлайн-трекер лица и жестов рук на базе Apple Neural Engine (Vision Framework, 0 МБ внешних весов)
final class VisionTracker: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var camActive: Bool = false
    @Published var faceDetected: Bool = false
    @Published var handDetected: Bool = false
    @Published var handGesture: String = "none"
    @Published var statusTag: String = "CAM: WAIT"

    var flip180: Bool = false
    var onTargetUpdate: ((Float, Float, Float) -> Void)?
    var onHandFollowUpdate: ((Float, Float, Bool) -> Void)?
    var onHandGestureTriggered: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let videoQueue = DispatchQueue(label: "com.dimensionx.krang.vision", qos: .userInteractive)
    private let handPoseRequest: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()

    private var lastFaceRun: TimeInterval = 0
    private var lastHandRun: TimeInterval = 0
    private var handHistory: [(t: TimeInterval, x: Float, y: Float, open: Int)] = []
    private var fistSince: TimeInterval = 0
    private var lastGestureEmit: [String: TimeInterval] = [:]

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self = self, granted else {
                DispatchQueue.main.async { self?.statusTag = "CAM: NO AUTH" }
                return
            }
            self.videoQueue.async {
                self.configureSession()
            }
        }
    }

    func stop() {
        videoQueue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
            DispatchQueue.main.async {
                self.camActive = false
            }
        }
    }

    private func configureSession() {
        guard !session.isRunning else { return }
        session.beginConfiguration()
        session.sessionPreset = .vga640x480

        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }

        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: cam),
              session.canAddInput(input) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.statusTag = "CAM: ERR" }
            return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(output) {
            session.addOutput(output)
        }

        session.commitConfiguration()
        session.startRunning()
        DispatchQueue.main.async {
            self.camActive = true
            self.statusTag = "CAM: VISION"
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CACurrentMediaTime()

        // На iPhone 11 в ландшафте с чёлкой слева (-X, landscapeRight) фронтальная камера ориентирована .upMirrored / .downMirrored
        let orientation: CGImagePropertyOrientation = flip180 ? .downMirrored : .upMirrored
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])

        // Разводим детекцию лица (18 Гц) и рук (11 Гц) по разным кадрам ради 60 FPS Metal
        if now - lastFaceRun >= 0.055 {
            lastFaceRun = now
            processFace(handler: handler)
        } else if now - lastHandRun >= 0.090 {
            lastHandRun = now
            processHands(handler: handler, now: now)
        }
    }

    private func processFace(handler: VNImageRequestHandler) {
        let req = VNDetectFaceRectanglesRequest()
        try? handler.perform([req])
        guard let face = (req.results)?.first else {
            if !handDetected {
                DispatchQueue.main.async {
                    self.faceDetected = false
                    self.statusTag = "CAM: SCAN"
                }
            }
            return
        }

        let box = face.boundingBox
        let cx = Float(box.midX)
        let cy = Float(box.midY)
        let size = Float(max(box.width, box.height))

        let normX = (cx - 0.5) * 1.15
        let normY = (cy - 0.52) * 0.78
        let estZ = min(max(0.28 / max(size, 0.08), 0.55), 1.65)

        DispatchQueue.main.async {
            self.faceDetected = true
            self.statusTag = "CAM: LOCK"
            if !self.handDetected {
                self.onTargetUpdate?(normX, normY, estZ)
            }
        }
    }

    private func processHands(handler: VNImageRequestHandler, now: TimeInterval) {
        do {
            try handler.perform([handPoseRequest])
        } catch {
            return
        }

        guard let obs = handPoseRequest.results?.first,
              let points = try? obs.recognizedPoints(.all),
              let wrist = points[.wrist], wrist.confidence > 0.3,
              let middleMCP = points[.middleMCP], middleMCP.confidence > 0.3 else {
            fistSince = 0
            DispatchQueue.main.async {
                self.handDetected = false
                self.handGesture = "none"
                self.onHandFollowUpdate?(0, 0, false)
            }
            return
        }

        let px = Float((wrist.location.x + middleMCP.location.x) * 0.5)
        let py = Float((wrist.location.y + middleMCP.location.y) * 0.5)
        let palmScale = Float(hypot(middleMCP.location.x - wrist.location.x, middleMCP.location.y - wrist.location.y))

        // Считаем открытые пальцы по дистанции кончика до запястья относительно сустава PIP
        let fingerPairs: [(VNHumanHandPoseObservation.JointName, VNHumanHandPoseObservation.JointName)] = [
            (.indexTip, .indexPIP),
            (.middleTip, .middlePIP),
            (.ringTip, .ringPIP),
            (.littleTip, .littlePIP)
        ]
        var openFingers = 0
        for (tipKey, pipKey) in fingerPairs {
            if let tip = points[tipKey], let pip = points[pipKey], tip.confidence > 0.25, pip.confidence > 0.25 {
                let dTip = hypot(tip.location.x - wrist.location.x, tip.location.y - wrist.location.y)
                let dPip = hypot(pip.location.x - wrist.location.x, pip.location.y - wrist.location.y)
                if dTip > dPip * 1.15 {
                    openFingers += 1
                }
            }
        }

        handHistory.append((t: now, x: px, y: py, open: openFingers))
        handHistory.removeAll { now - $0.t > 1.1 }

        var gesture = openFingers >= 3 ? "open_palm" : (openFingers == 0 ? "fist" : "hand")
        if palmScale > 0.36 {
            gesture = "too_close"
        } else if handHistory.count >= 6 && openFingers >= 2 {
            var dirChanges = 0
            var lastDir = 0
            var minX: Float = 1.0
            var maxX: Float = 0.0
            for i in 1..<handHistory.count {
                let curX = handHistory[i].x
                minX = min(minX, curX)
                maxX = max(maxX, curX)
                let dx = curX - handHistory[i - 1].x
                if abs(dx) > 0.012 {
                    let d = dx > 0 ? 1 : -1
                    if lastDir != 0 && d != lastDir {
                        dirChanges += 1
                    }
                    lastDir = d
                }
            }
            if dirChanges >= 2 && (maxX - minX) >= 0.09 {
                gesture = "wave"
            }
        }

        if gesture == "fist" {
            if fistSince == 0 { fistSince = now }
        } else {
            fistSince = 0
        }

        let normX = (px - 0.5) * 1.25
        let normY = (py - 0.5) * 0.85
        let estZ = min(max(0.22 / max(palmScale, 0.08), 0.55), 1.50)

        var triggerName: String? = nil
        if gesture == "wave" {
            triggerName = "wave"
        } else if gesture == "too_close" {
            triggerName = "too_close"
        } else if gesture == "fist" && fistSince > 0 && (now - fistSince) > 0.42 {
            triggerName = "fist"
        }

        var shouldEmit = false
        if let tName = triggerName {
            let lastT = lastGestureEmit[tName] ?? 0
            if now - lastT > 4.2 {
                lastGestureEmit[tName] = now
                shouldEmit = true
            }
        }

        DispatchQueue.main.async {
            self.handDetected = true
            self.handGesture = gesture
            self.onHandFollowUpdate?(normX, normY, true)
            self.onTargetUpdate?(normX, normY, estZ)
            if shouldEmit, let tName = triggerName {
                self.onHandGestureTriggered?(tName)
            }
        }
    }
}
