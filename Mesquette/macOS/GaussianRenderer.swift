#if os(macOS)
import SwiftUI
import MetalKit
import CoreImage
import Accelerate
import FLiToRuntime

/// Immutable resources, with scratch buffers serialized by one Metal queue.
nonisolated final class GaussianRenderer {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let inputs: [MTLBuffer]
    private let bins, order, projected, arguments: MTLBuffer
    private let project, scan, sort: MTLComputePipelineState
    private let render, sky: MTLRenderPipelineState
    private let count: Int
    private let coefficients: Float
    let minimum, maximum: SIMD3<Float>
    private let center: SIMD3<Float>
    private let radius: Float

    @concurrent static func prepare(_ data: FLiToGaussianArrays) async throws -> sending GaussianRenderer {
        try Task.checkCancellation()
        return try GaussianRenderer(data)
    }

    private init(_ data: FLiToGaussianArrays) throws {
        guard data.count > 0, data.shDegree <= 3 else { throw Failure("Empty or unsupported Gaussian data.") }
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue() else {
            throw Failure("A Metal device is required to preview splats.")
        }
        self.device = gpu
        self.queue = queue
        count = data.count
        let coeffCount = (data.shDegree + 1) * (data.shDegree + 1)
        let memoryError = Failure("Insufficient GPU memory for this splat preview.")
        guard UInt64(data.count) * UInt64(coeffCount) <= UInt64(UInt32.max) else { throw memoryError }
        coefficients = Float(coeffCount)
        var low = SIMD3<Float>.zero, high = low
        data.xyz.withUnsafeBufferPointer { xyz in
            guard let start = xyz.baseAddress else { return }
            for i in 0..<3 {
                vDSP_minv(start + i, 3, &low[i], vDSP_Length(data.count))
                vDSP_maxv(start + i, 3, &high[i], vDSP_Length(data.count))
            }
        }
        minimum = low
        maximum = high
        center = (low + high) * 0.5
        radius = max(simd_length(high - low) * 0.5, 0.01)
        let library = try gpu.makeDefaultLibrary(bundle: .main)
        func function(_ name: String) throws -> MTLFunction {
            guard let fn = library.makeFunction(name: name) else { throw Failure("Missing Metal function \(name).") }
            return fn
        }
        project = try gpu.makeComputePipelineState(function: function("projectGaussians"))
        scan = try gpu.makeComputePipelineState(function: function("scanGaussians"))
        sort = try gpu.makeComputePipelineState(function: function("orderGaussians"))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try function("gaussianVertex")
        descriptor.fragmentFunction = try function("gaussianFragment")
        let target = descriptor.colorAttachments[0]!
        target.pixelFormat = .bgra8Unorm
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        render = try gpu.makeRenderPipelineState(descriptor: descriptor)
        descriptor.vertexFunction = try function("duskVertex")
        descriptor.fragmentFunction = try function("duskSky")
        target.isBlendingEnabled = false
        sky = try gpu.makeRenderPipelineState(descriptor: descriptor)
        let maxBuffer = gpu.maxBufferLength
        inputs = try [data.xyz, data.scaling, data.quaternion, data.opacity, data.rgbSH].map { values in
            try Task.checkCancellation()
            return try values.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress,
                      bytes.count <= maxBuffer,
                      let buffer = gpu.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
                else { throw memoryError }
                return buffer
            }
        }
        func scratch(_ bytes: Int) throws -> MTLBuffer {
            guard bytes > 0, bytes <= maxBuffer,
                  let buffer = gpu.makeBuffer(length: bytes, options: .storageModePrivate) else { throw memoryError }
            return buffer
        }
        bins = try scratch(65536 * 4)
        order = try scratch(data.count * 4)
        projected = try scratch(data.count * 48) // Projected in Gaussian.metal
        arguments = try scratch(MemoryLayout<MTLDrawPrimitivesIndirectArguments>.stride)
    }

    // The display commits in order on the main actor. Offscreen captures never
    // publish textures into this cache or displace the interactive camera.
    @MainActor private var layers: (camera: [SIMD4<Float>], city: MTLTexture, reflection: MTLTexture)?

    @MainActor func frame(texture: MTLTexture, yaw: Float = 0, pitch: Float = 0, zoom: Float = 1,
               skybox: Bool = false, waterLevel: Float = 0.12,
               surface requestedSurface: FLiToStudio.Surface = .ground, lightStrength: Float = 0.75,
               settings: GaussianEnvironment = .init(),
               time: Float = 0, hour: Float = 18, interactive: Bool = false,
               background: MTLClearColor = MTLClearColorMake(0, 0, 0, 1)) throws -> MTLCommandBuffer {
        let failure = Failure("Could not encode the Gaussian preview.")
        guard let cmd = queue.makeCommandBuffer() else { throw failure }
        // FLiTo uses Z up. Start on the positive X axis and orbit around Z.
        let right = SIMD3<Float>(-sin(yaw), cos(yaw), 0)
        let back = SIMD3<Float>(cos(yaw)*cos(pitch), sin(yaw)*cos(pitch), sin(pitch))
        let width = Float(texture.width), height = Float(texture.height)
        // Limit the waterline to the bottom of even a very shallow scene.
        let surface: FLiToStudio.Surface = settings.world == .earth ? requestedSurface : .sky
        let waterScale = skybox && surface == .water ? min(radius, maximum.z - minimum.z) : 0
        let waterZ = minimum.z - center.z + waterScale * waterLevel
        // Refresh splat shading and projected shadows every five simulated minutes
        // during playback. Sky and waves remain continuous between updates.
        let lightingHour = interactive && lightStrength > 0 ? (hour * 12).rounded() / 12 : hour
        let angle = (lightingHour - 6) * .pi / 12
        let sun = SIMD3<Float>(0.96, -0.28, 0) * cos(angle) + SIMD3<Float>(0.168, 0.576, 0.8) * sin(angle)
        let space = skybox && settings.world == .space
        let strength = skybox && settings.world == .earth ? lightStrength : 0
        var camera: [SIMD4<Float>] = [
            SIMD4(right, waterScale), SIMD4(simd_cross(back, right), waterZ), SIMD4(back, radius * 2.6 / zoom),
            SIMD4(center, radius), SIMD4(width, height, min(width, height) * 1.1, coefficients),
            SIMD4(strength > 0 ? sun : .zero, strength), SIMD4(Float(surface.rawValue), 0, 0, 0),
            space ? SIMD4(1, settings.sunIntensity, settings.ambientLight, 0) : .zero
        ]
        func drawSplats(into target: MTLTexture, clearColor: MTLClearColor) throws {
            guard let clear = cmd.makeBlitCommandEncoder() else { throw failure }
            clear.fill(buffer: bins, range: 0..<bins.length, value: 0)
            clear.endEncoding()
            func compute(_ pipeline: MTLComputePipelineState, _ buffers: [MTLBuffer], _ threads: Int) throws {
                guard let encoder = cmd.makeComputeCommandEncoder() else { throw failure }
                encoder.setComputePipelineState(pipeline)
                for (index, buffer) in buffers.enumerated() {
                    encoder.setBuffer(buffer, offset: 0, index: index)
                }
                if pipeline === project {
                    camera.withUnsafeBytes { raw in
                        encoder.setBytes(raw.baseAddress!, length: raw.count, index: 7)
                    }
                }
                encoder.dispatchThreads(MTLSize(width: threads, height: 1, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
                encoder.endEncoding()
            }
            try compute(project, inputs + [projected, bins], count)
            try compute(scan, [bins, arguments], 256)
            try compute(sort, [projected, bins, order], count)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].clearColor = clearColor
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else { throw failure }
            encoder.setRenderPipelineState(render)
            encoder.setVertexBuffer(projected, offset: 0, index: 0)
            encoder.setVertexBuffer(order, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, indirectBuffer: arguments, indirectBufferOffset: 0)
            encoder.endEncoding()
        }
        guard skybox else {
            if interactive { layers = nil }
            try drawSplats(into: texture, clearColor: background)
            return cmd
        }
        let city, reflection: MTLTexture
        if interactive, let layers, layers.camera == camera {
            (city, reflection) = (layers.city, layers.reflection)
        } else {
            func layer(_ divisor: Int) throws -> MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                    width: max(1, texture.width / divisor), height: max(1, texture.height / divisor), mipmapped: false)
                descriptor.storageMode = .private
                descriptor.usage = [.renderTarget, .shaderRead]
                guard let target = device.makeTexture(descriptor: descriptor) else { throw failure }
                return target
            }
            let transparent = MTLClearColorMake(0, 0, 0, 0)
            city = try layer(1)
            try drawSplats(into: city, clearColor: transparent)
            if surface == .sky || (surface != .water && strength == 0) {
                reflection = city // Unused texture slot.
            } else {
                reflection = try layer(2)
                let original = camera
                if surface == .water {
                    // Evaluate view-dependent SH from the reflected eye.
                    camera[1].z.negate()
                    camera[2].z.negate()
                    camera[3].z += 2 * waterZ
                    camera[1].w = -waterZ
                } else {
                    camera[6].y = 1 // Reuse the half-resolution pass for ground shadows.
                }
                camera[4] = SIMD4(Float(reflection.width), Float(reflection.height), camera[4].z / 2, coefficients)
                try drawSplats(into: reflection, clearColor: transparent)
                camera = original
            }
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else { throw failure }
        encoder.setRenderPipelineState(sky)
        encoder.setFragmentTexture(city, index: 0)
        encoder.setFragmentTexture(reflection, index: 1)
        camera.withUnsafeBytes { raw in
            encoder.setFragmentBytes(raw.baseAddress!, length: raw.count, index: 0)
        }
        // The solar direction follows a tilted path from east (+X) to west (−X).
        let phase = (hour - 6) * .pi / 12
        // Keep background-only settings outside the splat layer cache key.
        let backdrop: Float
        switch settings.world {
        case .earth: backdrop = 0
        case .space: backdrop = 1
        case .studio: backdrop = 2
        case .void: backdrop = 3
        }
        let uniforms = [SIMD4(time, cos(phase), sin(phase), backdrop),
                        SIMD4(settings.nebulaColor, settings.starDensity),
                        SIMD4<Float>(settings.planet ? settings.planetRadius : 0, 0, 0, 0)]
        uniforms.withUnsafeBytes { bytes in
            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 1)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if interactive { layers = (camera, city, reflection) }
        return cmd
    }
}

struct GaussianViewport: NSViewRepresentable {
    let renderer: GaussianRenderer
    let studio: FLiToStudio
    let probe: ViewportRenderProbe?
    @Binding var failure: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    final class Canvas: MTKView {
        weak var studio: FLiToStudio?
        var renderer: GaussianRenderer?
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
        var probe: ViewportRenderProbe? {
            didSet { if oldValue !== probe { updatePlayback() } }
        }
        var animateWater = false {
            didSet { if oldValue != animateWater { updatePlayback() } }
        }
        private let start = CACurrentMediaTime()
        private var seconds: Float { animateWater ? Float(CACurrentMediaTime() - start) : 0 }

        func applyEnvironment(_ studio: FLiToStudio) {
            self.studio = studio
            skybox = studio.skybox
            environment = studio.environment
            surface = studio.surface
            lightStrength = studio.lightStrength
            waterLevel = studio.waterLevel
            displayHour = studio.skyHour
        }

        private func updatePlayback() {
            let onDemand = probe == nil && !animateWater
            isPaused = onDemand
            enableSetNeedsDisplay = onDemand
            needsDisplay = true
        }
        var report: ((String) -> Void)?
        private var yaw: Float = 0, pitch: Float = 0, zoom: Float = 1

        var camera: [String: Float] {
            ["yaw": yaw * 180 / .pi, "pitch": pitch * 180 / .pi, "zoom": zoom]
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
            let command = try renderer.frame(texture: target, yaw: angle.map { $0.yaw * .pi / 180 } ?? yaw,
                                             pitch: angle.map { $0.pitch * .pi / 180 } ?? pitch,
                                             zoom: angle == nil ? zoom : 1, skybox: skybox,
                                             waterLevel: waterLevel, surface: surface, lightStrength: lightStrength, settings: environment, time: seconds,
                                             hour: hour ?? studio?.currentHour() ?? displayHour,
                                             background: clearColor)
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
            guard let renderer, let drawable = currentDrawable else { return }
            do {
                let command = try renderer.frame(texture: drawable.texture, yaw: yaw, pitch: pitch,
                                                 zoom: zoom, skybox: skybox,
                                                 waterLevel: waterLevel, surface: surface, lightStrength: lightStrength, settings: environment, time: seconds,
                                                 hour: studio?.currentHour() ?? displayHour, interactive: true,
                                                 background: clearColor)
                if let probe {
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
        view.animateWater = false
        view.probe = nil
        view.renderer = nil
    }

    func updateNSView(_ view: Canvas, context: Context) {
        studio.canvas = view
        let sceneChanged = view.renderer !== renderer
        view.renderer = renderer
        view.applyEnvironment(studio)
        view.animateWater = studio.skybox && studio.environment.world == .earth && (studio.surface == .water || studio.dayCycle)
            && !reduceMotion && studio.job == nil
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
