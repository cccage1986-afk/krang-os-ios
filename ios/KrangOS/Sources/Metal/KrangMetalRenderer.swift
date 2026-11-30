import Foundation
import Metal
import MetalKit
import SwiftUI
import simd

struct KrangUniforms {
    var mvpMatrix: simd_float4x4
    var modelMatrix: simd_float4x4
    var params: (
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>
    )
}

/// Нативный 60 FPS Metal-рендерер био-кабины и 3D-мозга Кренга (100% офлайн, ~20 МБ ОЗУ)
final class KrangMetalRenderer: NSObject, MTKViewDelegate, ObservableObject {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private var backdropPipeline: MTLRenderPipelineState!
    private var sculptPipeline: MTLRenderPipelineState!
    private var depthStencilState: MTLDepthStencilState!

    private var backdropVertexBuffer: MTLBuffer!
    private var backdropIndexBuffer: MTLBuffer!
    private var backdropIndexCount: Int = 0

    private var sculptVertexBuffer: MTLBuffer!
    private var sculptIndexBuffer: MTLBuffer!
    private var sculptIndexCount: Int = 0

    private var texBackdrop: MTLTexture?
    private var texAlbedo: MTLTexture?
    private var texLowerJaw: MTLTexture?
    private var texDepth: MTLTexture?
    private var texNormal: MTLTexture?
    private var texMasks: MTLTexture?

    // Живое состояние 3D-Кренга
    var headPos = SIMD3<Float>(0, 0.02, 1.0)
    var targetHeadPos = SIMD3<Float>(0, 0.02, 1.0)
    var parallaxStrength: Float = 1.0

    @Published var emotion: String = "scheming"
    @Published var visualStyle: String = "movie2016"
    @Published var fps: Int = 60

    var targetMouthOpen: Float = 0.0
    var targetMouthWide: Float = 0.35
    private var mouthOpen: Float = 0.0
    private var mouthWide: Float = 0.35

    var armSignalLeft: Float = 0.0
    var armSignalRight: Float = 0.0
    var handFollow = SIMD2<Float>(0, 0)
    var handFollowActive: Bool = false

    private var activeAction: String = "idle"
    private var actionUntil: TimeInterval = 0
    private var waveAmt: Float = 0
    private var threatAmt: Float = 0
    private var recoilAmt: Float = 0

    private var rotX: Float = 0
    private var rotY: Float = 0
    private var posX: Float = 0
    private var posY: Float = 0.02
    private var gaze = SIMD2<Float>(0, 0)
    private var emotionVec = SIMD4<Float>(0, 1, 0, 0)

    private var startTime: TimeInterval = CACurrentMediaTime()
    private var lastFrameTime: TimeInterval = CACurrentMediaTime()
    private var nextBlinkTime: Float = 2.4
    private var blinkProgress: Float = 0
    private var frameCounter: Int = 0
    private var fpsTimer: TimeInterval = CACurrentMediaTime()

    override init() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            fatalError("Metal GPU не поддерживается на этом устройстве.")
        }
        self.device = dev
        self.commandQueue = queue
        super.init()
        buildPipelines()
        buildMeshes()
        loadTextures()
    }

    func setHeadTarget(x: Float, y: Float, z: Float) {
        targetHeadPos = SIMD3<Float>(
            min(max(x, -0.75), 0.75),
            min(max(y, -0.45), 0.45),
            min(max(z, 0.45), 1.80)
        )
    }

    func setHandFollow(x: Float, y: Float, active: Bool) {
        handFollow = SIMD2<Float>(x, y)
        handFollowActive = active
    }

    func triggerAction(_ name: String, duration: TimeInterval = 3.2) {
        activeAction = name
        actionUntil = CACurrentMediaTime() + duration
    }

    func setMouthViseme(open: Float, wide: Float = 0.42) {
        targetMouthOpen = min(max(open, 0), 1)
        targetMouthWide = min(max(wide, 0.1), 1)
    }

    private func buildPipelines() {
        guard let library = device.makeDefaultLibrary() else {
            fatalError("Не удалось загрузить библиотеку шейдеров KrangShaders.metal")
        }

        let vDesc = MTLVertexDescriptor()
        vDesc.attributes[0].format = .float3
        vDesc.attributes[0].offset = 0
        vDesc.attributes[0].bufferIndex = 0
        vDesc.attributes[1].format = .float2
        vDesc.attributes[1].offset = MemoryLayout<Float>.stride * 3
        vDesc.attributes[1].bufferIndex = 0
        vDesc.layouts[0].stride = MemoryLayout<Float>.stride * 5

        let bgPipeDesc = MTLRenderPipelineDescriptor()
        bgPipeDesc.vertexFunction = library.makeFunction(name: "krang_backdrop_vertex")
        bgPipeDesc.fragmentFunction = library.makeFunction(name: "krang_backdrop_fragment")
        bgPipeDesc.vertexDescriptor = vDesc
        bgPipeDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        bgPipeDesc.depthAttachmentPixelFormat = .depth32Float
        backdropPipeline = try! device.makeRenderPipelineState(descriptor: bgPipeDesc)

        let scPipeDesc = MTLRenderPipelineDescriptor()
        scPipeDesc.vertexFunction = library.makeFunction(name: "krang_sculpt_vertex")
        scPipeDesc.fragmentFunction = library.makeFunction(name: "krang_sculpt_fragment")
        scPipeDesc.vertexDescriptor = vDesc
        scPipeDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        scPipeDesc.colorAttachments[0].isBlendingEnabled = true
        scPipeDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        scPipeDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        scPipeDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        scPipeDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        scPipeDesc.depthAttachmentPixelFormat = .depth32Float
        sculptPipeline = try! device.makeRenderPipelineState(descriptor: scPipeDesc)

        let dDesc = MTLDepthStencilDescriptor()
        dDesc.depthCompareFunction = .lessEqual
        dDesc.isDepthWriteEnabled = true
        depthStencilState = device.makeDepthStencilState(descriptor: dDesc)
    }

    private func makeSubdividedPlane(width: Float, height: Float, segX: Int, segY: Int) -> (MTLBuffer, MTLBuffer, Int) {
        var verts: [Float] = []
        verts.reserveCapacity((segX + 1) * (segY + 1) * 5)
        for iy in 0...segY {
            let v = Float(iy) / Float(segY)
            let py = (v - 0.5) * height
            for ix in 0...segX {
                let u = Float(ix) / Float(segX)
                let px = (u - 0.5) * width
                verts.append(contentsOf: [px, py, 0.0, u, v])
            }
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(segX * segY * 6)
        let rowStride = UInt32(segX + 1)
        for iy in 0..<segY {
            for ix in 0..<segX {
                let a = UInt32(iy) * rowStride + UInt32(ix)
                let b = a + 1
                let c = a + rowStride
                let d = c + 1
                indices.append(contentsOf: [a, b, c, b, d, c])
            }
        }
        let vBuf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<Float>.stride, options: .storageModeShared)!
        let iBuf = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt32>.stride, options: .storageModeShared)!
        return (vBuf, iBuf, indices.count)
    }

    private func buildMeshes() {
        let bgW: Float = 1.98
        let bgH: Float = bgW * (650.0 / 1024.0)
        (backdropVertexBuffer, backdropIndexBuffer, backdropIndexCount) = makeSubdividedPlane(width: bgW, height: bgH, segX: 2, segY: 2)

        let scW: Float = 1.42
        let scH: Float = scW * (650.0 / 1024.0)
        (sculptVertexBuffer, sculptIndexBuffer, sculptIndexCount) = makeSubdividedPlane(width: scW, height: scH, segX: 200, segY: 140)
    }

    private func loadTexture(named name: String, srgb: Bool) -> MTLTexture? {
        let loader = MTKTextureLoader(device: device)
        let opts: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .origin: MTKTextureLoader.Origin.bottomLeft,
            .generateMipmaps: false
        ]
        if let url = Bundle.main.url(forResource: name, withExtension: "png")
            ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Textures") {
            return try? loader.newTexture(URL: url, options: opts)
        }
        return nil
    }

    private func loadTextures() {
        texBackdrop = loadTexture(named: "krang_cockpit_bg", srgb: false)
        texAlbedo   = loadTexture(named: "krang_albedo_clean", srgb: false)
        texLowerJaw = loadTexture(named: "krang_lower_jaw", srgb: false)
        texDepth    = loadTexture(named: "krang_depth", srgb: false)
        texNormal   = loadTexture(named: "krang_normal", srgb: false)
        texMasks    = loadTexture(named: "krang_masks", srgb: false)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let rpd = view.currentRenderPassDescriptor,
              let cmdBuf = commandQueue.makeCommandBuffer() else { return }

        let now = CACurrentMediaTime()
        let dt = Float(min(max(now - lastFrameTime, 0.001), 0.05))
        lastFrameTime = now
        let elapsed = Float(now - startTime)

        frameCounter += 1
        if now - fpsTimer >= 0.5 {
            let currentFps = Int(round(Double(frameCounter) / (now - fpsTimer)))
            frameCounter = 0
            fpsTimer = now
            DispatchQueue.main.async { self.fps = currentFps }
        }

        updateBehavior(dt: dt, elapsed: elapsed, now: now)

        let aspect = Float(max(view.drawableSize.width, 1) / max(view.drawableSize.height, 1))
        let fovRad: Float = 42.0 * (.pi / 180.0)
        let camZ: Float = 1.32
        let proj = Self.perspectiveMatrix(fovY: fovRad, aspect: aspect, nearZ: 0.1, farZ: 10.0)
        let viewMat = Self.translationMatrix(0, 0, -camZ)

        // Расчёт масштаба задней стенки кабины без полей
        let bgZ: Float = -0.32
        let dist = camZ - bgZ
        let visH = 2.0 * tan(fovRad * 0.5) * dist
        let visW = visH * aspect
        let baseW: Float = 1.98
        let baseH: Float = baseW * (650.0 / 1024.0)
        let bgScale = max(visW / baseW, visH / baseH) * 1.01

        let bgModel = Self.translationMatrix(0, 0, bgZ)
        let bgMvp = proj * viewMat * bgModel

        let scModel = Self.translationMatrix(posX, posY, -0.06)
            * Self.rotationYMatrix(rotY)
            * Self.rotationXMatrix(rotX)
        let scMvp = proj * viewMat * scModel

        let px = headPos.x * parallaxStrength
        let py = headPos.y * parallaxStrength
        let blinkVal = sin(blinkProgress)
        let baseSquint: Float = emotion == "angry" ? 0.14 : (emotion == "scheming" ? 0.20 : 0.0)
        let totalBlink = min(max(blinkVal + baseSquint, 0.0), 1.0)

        var tint = SIMD3<Float>(1.0, 1.0, 1.0)
        var contrast: Float = 1.03
        var wetSpec: Float = 0.36
        if visualStyle == "classic87" {
            tint = SIMD3<Float>(1.12, 1.02, 1.08)
            contrast = 0.94
            wetSpec = 0.22
        } else if visualStyle == "prime1" {
            tint = SIMD3<Float>(0.92, 0.84, 0.88)
            contrast = 1.18
            wetSpec = 0.56
        }

        let commonParams = (
            SIMD4<Float>(elapsed, 0.34, px, py),
            SIMD4<Float>(gaze.x, gaze.y, totalBlink, mouthOpen),
            SIMD4<Float>(mouthWide, armSignalLeft, armSignalRight, waveAmt),
            SIMD4<Float>(threatAmt, recoilAmt, contrast, wetSpec),
            emotionVec,
            SIMD4<Float>(0.32 + px * 0.55, 0.52 + py * 0.38, 1.05, 0.0),
            SIMD4<Float>(tint.x, tint.y, tint.z, bgScale),
            SIMD4<Float>(bgScale, 0.0, 0.0, camZ)
        )

        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0.086, green: 0.075, blue: 0.051, alpha: 1.0)
        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else { return }
        enc.setDepthStencilState(depthStencilState)

        // 1. Рендер статичной задней стенки кабины
        if let texBg = texBackdrop {
            var uBg = KrangUniforms(mvpMatrix: bgMvp, modelMatrix: bgModel, params: commonParams)
            enc.setRenderPipelineState(backdropPipeline)
            enc.setVertexBuffer(backdropVertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&uBg, length: MemoryLayout<KrangUniforms>.stride, index: 1)
            enc.setFragmentTexture(texBg, index: 0)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: backdropIndexCount, indexType: .uint32, indexBuffer: backdropIndexBuffer, indexBufferOffset: 0)
        }

        // 2. Рендер 3D-скульптуры мозга Кренга
        if let tAlb = texAlbedo, let tJaw = texLowerJaw, let tDep = texDepth, let tNor = texNormal, let tMsk = texMasks {
            var uSc = KrangUniforms(mvpMatrix: scMvp, modelMatrix: scModel, params: commonParams)
            enc.setRenderPipelineState(sculptPipeline)
            enc.setVertexBuffer(sculptVertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&uSc, length: MemoryLayout<KrangUniforms>.stride, index: 1)
            enc.setVertexTexture(tDep, index: 0)
            enc.setVertexTexture(tMsk, index: 1)
            enc.setFragmentBytes(&uSc, length: MemoryLayout<KrangUniforms>.stride, index: 1)
            enc.setFragmentTexture(tAlb, index: 0)
            enc.setFragmentTexture(tJaw, index: 1)
            enc.setFragmentTexture(tNor, index: 2)
            enc.setFragmentTexture(tMsk, index: 3)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: sculptIndexCount, indexType: .uint32, indexBuffer: sculptIndexBuffer, indexBufferOffset: 0)
        }

        enc.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    private func updateBehavior(dt: Float, elapsed: Float, now: TimeInterval) {
        let kHead = min(1.0, dt * 10.0)
        headPos += (targetHeadPos - headPos) * kHead

        let px = headPos.x * parallaxStrength
        let py = headPos.y * parallaxStrength

        let targetRotY = min(max(px * 0.36, -0.36), 0.36)
        let targetRotX = min(max(-py * 0.24, -0.24), 0.24)
        rotY += (targetRotY - rotY) * min(1.0, dt * 6.0)
        rotX += (targetRotX - rotX) * min(1.0, dt * 6.0)
        posX += (px * 0.08 - posX) * min(1.0, dt * 6.0)
        posY += (0.02 + py * 0.05 - posY) * min(1.0, dt * 6.0)

        let targetGaze = SIMD2<Float>(
            min(max(headPos.x * 1.45, -1.0), 1.0),
            min(max(headPos.y * 1.65, -1.0), 1.0)
        )
        gaze += (targetGaze - gaze) * min(1.0, dt * 14.0)

        if elapsed > nextBlinkTime {
            blinkProgress += dt * 8.5
            if blinkProgress >= .pi {
                blinkProgress = 0
                nextBlinkTime = elapsed + 2.4 + Float.random(in: 0...3.4)
            }
        }

        let targetEmo = SIMD4<Float>(
            emotion == "angry" ? 1 : 0,
            emotion == "scheming" ? 1 : 0,
            emotion == "happy" ? 1 : 0,
            emotion == "surprised" ? 1 : 0
        )
        emotionVec += (targetEmo - emotionVec) * min(1.0, dt * 8.0)

        let demoOpen: Float = emotion == "open_mouth" ? 0.92 : 0.0
        let demoWide: Float = emotion == "open_mouth" ? 0.75 : 0.0
        let desiredOpen = max(targetMouthOpen, demoOpen)
        let desiredWide = max(targetMouthWide, demoWide)
        mouthOpen += (desiredOpen - mouthOpen) * min(1.0, dt * 24.0)
        mouthWide += (desiredWide - mouthWide) * min(1.0, dt * 24.0)

        if activeAction != "idle" && now > actionUntil {
            activeAction = "idle"
        }

        let followL: Float = handFollowActive ? min(max(-handFollow.x * 0.9 + (handFollow.y + 0.15) * 0.7, 0), 1) : 0
        let followR: Float = handFollowActive ? min(max(handFollow.x * 0.9 + (handFollow.y + 0.15) * 0.7, 0), 1) : 0
        armSignalLeft += (max(followL, mouthOpen * 0.45) - armSignalLeft) * min(1.0, dt * 8.0)
        armSignalRight += (max(followR, mouthOpen * 0.45) - armSignalRight) * min(1.0, dt * 8.0)

        let wantWave: Float = activeAction == "wave" ? 1.0 : 0.0
        let wantThreat: Float = (activeAction == "threaten" || activeAction == "grab") ? 1.0 : 0.0
        let wantRecoil: Float = activeAction == "poke" ? 1.0 : 0.0
        waveAmt += (wantWave - waveAmt) * min(1.0, dt * 7.0)
        threatAmt += (wantThreat - threatAmt) * min(1.0, dt * 8.0)
        recoilAmt += (wantRecoil - recoilAmt) * min(1.0, dt * 11.0)
    }

    // MARK: - Матрицы 4x4
    static func perspectiveMatrix(fovY: Float, aspect: Float, nearZ: Float, farZ: Float) -> simd_float4x4 {
        let y = 1.0 / tan(fovY * 0.5)
        let x = y / aspect
        let z = farZ / (nearZ - farZ)
        return simd_float4x4(columns: (
            SIMD4<Float>(x, 0, 0, 0),
            SIMD4<Float>(0, y, 0, 0),
            SIMD4<Float>(0, 0, z, -1),
            SIMD4<Float>(0, 0, z * nearZ, 0)
        ))
    }

    static func translationMatrix(_ tx: Float, _ ty: Float, _ tz: Float) -> simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(tx, ty, tz, 1)
        ))
    }

    static func rotationXMatrix(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, c, s, 0),
            SIMD4<Float>(0, -s, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }

    static func rotationYMatrix(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(columns: (
            SIMD4<Float>(c, 0, -s, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(s, 0, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }
}

/// SwiftUI-обёртка над MTKView (60 FPS)
struct KrangMetalViewRepresentable: UIViewRepresentable {
    let renderer: KrangMetalRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.delegate = renderer
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}
