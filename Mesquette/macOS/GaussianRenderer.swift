#if os(macOS)
import SwiftUI
import MetalKit
import SceneKit
import CoreImage
import HybridMetal
import FLiToRuntime

extension GaussianRenderer {
    @concurrent static func prepare(_ data: FLiToGaussianArrays) async throws -> sending GaussianRenderer {
        try await prepare(GaussianCloud(xyz: data.xyz, scaling: data.scaling, quaternion: data.quaternion,
                                        opacity: data.opacity, rgbSH: data.rgbSH, shDegree: data.shDegree))
    }
}

extension SCNGeometry: @retroactive TriangleGeometry {
    #if MLX_PBR && HYBRID_LOD
    @MainActor private static var triangleKey: UInt8 = 0

    /// The same geometry is reused for director copies and animated instances.
    @MainActor var preparedTriangles: TriangleData? {
        get { objc_getAssociatedObject(self, &Self.triangleKey) as? TriangleData }
        set { objc_setAssociatedObject(self, &Self.triangleKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
    #endif

    public func triangleData() throws -> TriangleData {
        #if MLX_PBR && HYBRID_LOD
        if let preparedTriangles { return preparedTriangles }
        #endif
        let color = sources(for: .color).first
        guard let source = sources(for: .vertex).first, source.dataStride == 12,
              source.dataOffset == 0, source.data.count == source.vectorCount * 12,
              let faces = elements.first, faces.primitiveType == .triangles,
              faces.bytesPerIndex == 4, faces.data.count == faces.primitiveCount * 12,
              color == nil || (color?.dataStride == 16 && color?.dataOffset == 0)
        else { throw GaussianRenderer.Failure("Unsupported studio mesh layout.") }
        return try TriangleData(positions: source.data, indices: faces.data, colors: color?.data)
    }
}

extension GaussianRenderer.Mesh {
    #if HYBRID_ANIMATION
    /// Apply the rig around the placement anchor, retaining the inner floor offset and source basis.
    @MainActor func applying(_ pose: StudioAnimation.Pose) -> Self {
        guard let source = geometry as? SCNGeometry else { return self }
        var delta = simd_float4x4(pose.rotation)
        delta.columns.0 *= pose.scale
        delta.columns.1 *= pose.scale
        delta.columns.2 *= pose.scale
        let destination = anchor + pose.offset
        delta.columns.3 = SIMD4(destination - pose.vector(anchor), 1)
        let (a, b) = source.boundingBox
        return Self(id: id, geometry: source, minimum: SIMD3(Float(a.x), Float(a.y), Float(a.z)),
                    maximum: SIMD3(Float(b.x), Float(b.y), Float(b.z)), model: delta * model,
                    anchor: destination, scale: scale * pose.scale)
    }
    #endif

    @MainActor init?(id: UUID, node: SCNNode) {
        let inner = node.childNode(withName: "sit-mesh", recursively: false) ?? node
        guard let geometry = inner.geometry, !inner.isHidden else { return nil }
        let basis = simd_float4x4(columns: ([0,1,0,0], [0,0,1,0], [1,0,0,0], [0,0,0,1]))
        let p = node.simdWorldPosition
        let (a, b) = geometry.boundingBox
        self.init(id: id, geometry: geometry, minimum: SIMD3(Float(a.x), Float(a.y), Float(a.z)),
                  maximum: SIMD3(Float(b.x), Float(b.y), Float(b.z)), model: basis * inner.simdWorldTransform,
                  anchor: [p.z,p.x,p.y], scale: node.simdScale.x)
    }
}

struct GaussianViewport: NSViewRepresentable {
    let renderer: GaussianRenderer
    let studio: FLiToStudio
    let probe: ViewportRenderProbe?
    var passiveProbe: ViewportRenderProbe? = nil
    @Binding var failure: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    final class Canvas: MTKView {
        var combinedView = false {
            didSet { if oldValue != combinedView { needsDisplay = true } }
        }
        weak var studio: FLiToStudio?
        var renderer: GaussianRenderer? {
            didSet {
                #if HYBRID_LOD
                guard oldValue !== renderer else { return }
                oldValue?.onMeshLODReady = nil
                renderer?.onMeshLODReady = { [weak self] in self?.needsDisplay = true }
                #endif
            }
        }
        var skybox = false {
            didSet { if skybox != oldValue { needsDisplay = true } }
        }
        var surface: FLiToStudio.Surface = .ground {
            didSet { if surface != oldValue { needsDisplay = true } }
        }
        var lightStrength: Float = 0.75 {
            didSet { if lightStrength != oldValue { needsDisplay = true } }
        }
        var environment = GaussianEnvironment() {
            didSet { if environment != oldValue { needsDisplay = true } }
        }
        var displayHour: Float = 18 {
            didSet { if displayHour != oldValue { needsDisplay = true } }
        }
        var waterLevel: Float = 0.12 {
            didSet { if waterLevel != oldValue { needsDisplay = true } }
        }
        weak var passiveProbe: ViewportRenderProbe?
        var probe: ViewportRenderProbe? {
            didSet { if oldValue !== probe { updatePlayback() } }
        }
        var animateExhaust = false {
            didSet { if oldValue != animateExhaust { updatePlayback() } }
        }
        var animateWater = false {
            didSet { if oldValue != animateWater { updatePlayback() } }
        }
        var animateTracks = false {
            didSet { if oldValue != animateTracks { updatePlayback() } }
        }
        private var effectsPass: SceneEffectsPass?
        private var effects = SceneEffects()
        var reducedMotion = false
        var animateEffects = false {
            didSet { if oldValue != animateEffects { updatePlayback() } }
        }
        private var exhaust: ExhaustPass?

        private func render(_ target: MTLTexture, renderer: GaussianRenderer, interactive: Bool,
                            angle: (yaw: Float, pitch: Float)? = nil, hour: Float? = nil) throws -> MTLCommandBuffer {
            let now = CACurrentMediaTime()
            let meshes = studio?.visibleMeshes ?? []
            #if HYBRID_ANIMATION
            studio?.invalidateMissingRigMeshes(meshes)
            #endif
            let animation = studio?.animation
            let t = animation?.time(at: now) ?? 0
            var positions: [UUID: SIMD3<Float>] = [:]
            if animation != nil, let scene = studio?.result {
                positions = Dictionary(uniqueKeysWithValues: scene.objects.map { ($0.id, $0.position) })
            }
            #if HYBRID_ANIMATION
            if animation?.rig?.meshAnchors.isEmpty == false {
                for mesh in meshes { positions[mesh.id] = mesh.anchor }
            }
            #endif
            let poses = try animation?.sample(t, positions: positions) ?? [:]
            let key = animation?.camera(at: t)
            if interactive, let animation, animation.playing, t >= animation.clip.duration {
                studio?.animation?.pause(at: now)
                animateTracks = false
            }
            let y = angle.map { $0.yaw * .pi / 180 } ?? key.map { $0.x * .pi / 180 } ?? yaw
            let p = angle.map { $0.pitch * .pi / 180 } ?? key.map { $0.y * .pi / 180 } ?? pitch
            let z = angle == nil ? (key?.z ?? zoom) : 1
            let lightHour = hour ?? studio?.currentHour() ?? displayHour
            #if HYBRID_ANIMATION
            let transforms = studio?.result?.transforms(poses) ?? []
            let animatedMeshes = poses.isEmpty ? meshes : meshes.map { mesh in
                poses[mesh.id].map { mesh.applying($0) } ?? mesh
            }
            let command = try renderer.frame(texture: target, yaw: y, pitch: p, zoom: z, skybox: skybox,
                waterLevel: waterLevel, surface: surface, lightStrength: lightStrength, settings: environment,
                time: animation == nil ? seconds : Float(t), hour: lightHour, interactive: interactive, scene: animatedMeshes, background: clearColor,
                transforms: transforms, framingBounds: studio?.framing(renderer, meshes),
                animated: animation?.playing == true && t < (animation?.clip.duration ?? 0))
            #else
            let command = try renderer.frame(texture: target, yaw: y, pitch: p, zoom: z, skybox: skybox,
                waterLevel: waterLevel, surface: surface, lightStrength: lightStrength, settings: environment,
                time: animation == nil ? seconds : Float(t), hour: lightHour, interactive: interactive, scene: meshes, background: clearColor)
            #endif
            try drawExhaust(command, target: target, renderer: renderer, poses: poses,
                            clock: animation == nil ? nil : Float(t), orbit: SIMD3(y,p,z))
            if let studio, studio.effects.atmosphere || studio.effects.moving {
                if effectsPass == nil { effectsPass = try SceneEffectsPass(device: renderer.device) }
                let clock = animation == nil ? (animateEffects ? Float(now-start) : 0) : Float(t)
                try effectsPass?.encode(command, target: target, studio: studio,
                    bounds: studio.framing(renderer, meshes), orbit: SIMD3(y,p,z), time: clock,
                    positions: positions, reduced: reducedMotion, hour: lightHour)
            }
            return command
        }

        private func drawExhaust(_ command: MTLCommandBuffer, target: MTLTexture, renderer: GaussianRenderer,
                                 poses: [UUID: StudioAnimation.Pose], clock: Float?, orbit: SIMD3<Float>) throws {
            guard let studio, let scene = studio.result else { return }
            let jets = scene.objects.flatMap { object in
                let pose = poses[object.id] ?? StudioAnimation.Pose()
                return object.nozzles.map { (object.position + pose.offset + pose.vector($0 * object.scale),
                                             pose.vector(object.plume * object.scale), pose.intensity) }
            }
            guard !jets.isEmpty else { return }
            if exhaust == nil {
                guard let library = renderer.device.makeDefaultLibrary() else {
                    throw GaussianRenderer.Failure("Missing exhaust shaders")
                }
                exhaust = try ExhaustPass(device: renderer.device, library: library)
            }
            try exhaust?.encode(command, target: target, bounds: studio.framing(renderer, studio.visibleMeshes),
                                yaw: orbit.x, pitch: orbit.y, zoom: orbit.z, time: clock ?? (animateExhaust ? Float(CACurrentMediaTime() - start) : 0), jets: jets)
        }

        private let start = CACurrentMediaTime()
        private var seconds: Float { animateWater ? Float(CACurrentMediaTime() - start) : 0 }

        func applyEnvironment(_ studio: FLiToStudio) {
            self.studio = studio
            if effects != studio.effects {
                effects = studio.effects
                if !effects.atmosphere && !effects.moving { effectsPass = nil }
                needsDisplay = true
            }
            combinedView = studio.combinedView
            skybox = studio.skybox
            environment = studio.environment
            surface = studio.surface
            lightStrength = studio.lightStrength
            waterLevel = studio.waterLevel
            displayHour = studio.skyHour
        }

        private func updatePlayback() {
            let onDemand = probe == nil && !animateWater && !animateExhaust && !animateTracks && !animateEffects
            isPaused = onDemand
            enableSetNeedsDisplay = onDemand
            needsDisplay = true
        }
        var report: ((String) -> Void)?
        private var yaw: Float = 0, pitch: Float = 0, zoom: Float = 1

        var camera: [String: Float] {
            if let animation = studio?.animation, let key = animation.camera(at: animation.time(at: CACurrentMediaTime())) {
                return ["yaw": key.x, "pitch": key.y, "zoom": key.z]
            }
            return ["yaw": yaw * 180 / .pi, "pitch": pitch * 180 / .pi, "zoom": zoom]
        }

        func orbit(yaw: Float, pitch: Float, zoom: Float) {
            self.yaw = yaw * .pi / 180
            self.pitch = pitch * .pi / 180
            self.zoom = zoom
            needsDisplay = true
        }

        // Render only the viewport, never the surrounding window or controls.
        func screenshot(angle: (yaw: Float, pitch: Float)? = nil, hour: Float? = nil) async throws -> String {
            try Task.checkCancellation()
            guard let renderer, drawableSize.width > 0, drawableSize.height > 0 else {
                throw GaussianRenderer.Failure("Gaussian viewport unavailable")
            }
            let scale = min(1, 1600 / max(drawableSize.width, drawableSize.height))
            let w = max(1, Int(drawableSize.width * scale))
            let h = max(1, Int(drawableSize.height * scale))
            let width = angle == nil ? w : 768
            let height = angle == nil ? h : 768
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                       width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            guard let target = renderer.device.makeTexture(descriptor: descriptor) else {
                throw GaussianRenderer.Failure("Could not allocate screenshot")
            }
            let command = try render(target, renderer: renderer, interactive: false, angle: angle, hour: hour)
            let error: Error? = await withCheckedContinuation { continuation in
                command.addCompletedHandler { continuation.resume(returning: $0.error) }
                command.commit()
            }
            if let error { throw error }
            try Task.checkCancellation()
            // The render target is private to this capture and never written again.
            // CIImage retains it lazily so readback and encoding can run off-main.
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let image = CIImage(mtlTexture: target, options: [.colorSpace: colorSpace]) else {
                throw GaussianRenderer.Failure("Could not read screenshot")
            }
            return try await Self.png(image, colorSpace: colorSpace)
        }

        nonisolated private static let captureContext = CIContext(options: [.cacheIntermediates: false])

        @concurrent private static func png(_ image: CIImage, colorSpace: CGColorSpace) async throws -> String {
            try Task.checkCancellation()
            // Metal starts at the top left, Core Image at the bottom left.
            guard let png = captureContext.pngRepresentation(of: image.oriented(.downMirrored),
                                                              format: .RGBA8, colorSpace: colorSpace) else {
                throw GaussianRenderer.Failure("Could not encode screenshot")
            }
            try Task.checkCancellation()
            return png.base64EncodedString()
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let renderer, studio?.activeRenderer === renderer, let drawable = currentDrawable else { return }
            do {
                let command = try render(drawable.texture, renderer: renderer, interactive: true)
                if let probe = probe ?? passiveProbe {
                    drawable.addPresentedHandler { frame in
                        probe.recordFrame(at: frame.presentedTime)
                    }
                }
                command.present(drawable)
                command.addCompletedHandler { [weak self] buffer in
                    if let message = buffer.error?.localizedDescription {
                        Task { @MainActor in self?.report?(message) }
                    }
                }
                command.commit()
            } catch { report?(error.localizedDescription) }
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                orbit(yaw: 0, pitch: 0, zoom: 1)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            yaw -= Float(event.deltaX) * 0.01
            pitch = min(1.55, max(-1.55, pitch + Float(event.deltaY) * 0.01))
            needsDisplay = true
        }

        override func scrollWheel(with event: NSEvent) {
            zoom = min(6, max(0.3, zoom * exp(Float(event.scrollingDeltaY) * 0.015)))
            needsDisplay = true
        }
    }

    func makeNSView(context: Context) -> Canvas {
        let canvas = Canvas(frame: .zero, device: renderer.device)
        canvas.isPaused = true
        canvas.enableSetNeedsDisplay = true
        return canvas
    }

    static func dismantleNSView(_ view: Canvas, coordinator: ()) {
        view.studio?.animation?.pause(at: CACurrentMediaTime())
        view.animateTracks = false
        view.animateExhaust = false
        view.animateEffects = false
        view.animateWater = false
        view.probe = nil
        view.renderer?.discardViewportCache()
        view.renderer = nil
    }

    func updateNSView(_ view: Canvas, context: Context) {
        studio.canvas = view
        let sceneChanged = view.renderer !== renderer
        if sceneChanged { view.renderer?.discardViewportCache() }
        view.renderer = renderer
        view.applyEnvironment(studio)
        let hasExhaust = studio.result?.objects.contains { !$0.nozzles.isEmpty } == true
        let movingSky = studio.skybox && studio.environment.world == .earth && ((studio.surface == .water && studio.animation == nil) || studio.dayCycle)
        if studio.animation?.playing == true && (reduceMotion || studio.job != nil) {
            studio.animation?.pause(at: CACurrentMediaTime())
        }
        view.reducedMotion = reduceMotion
        view.animateEffects = studio.effects.moving && studio.animation == nil && !reduceMotion && studio.job == nil
        view.animateTracks = studio.animation?.playing == true
        view.animateExhaust = studio.animation == nil && hasExhaust && !reduceMotion && studio.job == nil
        view.animateWater = movingSky && !reduceMotion && studio.job == nil
        view.passiveProbe = passiveProbe
        view.probe = probe
        view.report = { failure = $0 }
        let color = scheme.studioColor(.mqViewport)
        let previous = view.clearColor
        let colorChanged = previous.red != color.redComponent || previous.green != color.greenComponent
            || previous.blue != color.blueComponent || previous.alpha != 1
        if colorChanged {
            view.clearColor = MTLClearColorMake(color.redComponent, color.greenComponent, color.blueComponent, 1)
        }
        if sceneChanged || colorChanged { view.needsDisplay = true }
    }
}
#endif
