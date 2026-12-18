#if os(macOS)
import SwiftUI
import MetalKit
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
    private let render: MTLRenderPipelineState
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
        coefficients = Float((data.shDegree + 1) * (data.shDegree + 1))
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
        let memoryError = Failure("Insufficient GPU memory for this splat preview.")
        inputs = try [data.xyz, data.scaling, data.quaternion, data.opacity, data.rgbSH].map { values in
            try Task.checkCancellation()
            return try values.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress,
                      let buffer = gpu.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
                else { throw memoryError }
                return buffer
            }
        }
        func scratch(_ bytes: Int) throws -> MTLBuffer {
            guard let buffer = gpu.makeBuffer(length: bytes, options: .storageModePrivate) else { throw memoryError }
            return buffer
        }
        bins = try scratch(65536 * 4)
        order = try scratch(data.count * 4)
        projected = try scratch(data.count * 48) // Projected in Gaussian.metal
        arguments = try scratch(MemoryLayout<MTLDrawPrimitivesIndirectArguments>.stride)
    }

    func frame(texture: MTLTexture, yaw: Float = 0, pitch: Float = 0, zoom: Float = 1,
               background: MTLClearColor = MTLClearColorMake(0, 0, 0, 1)) throws -> MTLCommandBuffer {
        let failure = Failure("Could not encode the Gaussian preview.")
        guard let cmd = queue.makeCommandBuffer(), let clear = cmd.makeBlitCommandEncoder() else { throw failure }
        clear.fill(buffer: bins, range: 0..<bins.length, value: 0)
        clear.endEncoding()
        // FLiTo uses Z up. Start on the positive X axis and orbit around Z.
        let right = SIMD3<Float>(-sin(yaw), cos(yaw), 0)
        let back = SIMD3<Float>(cos(yaw)*cos(pitch), sin(yaw)*cos(pitch), sin(pitch))
        let width = Float(texture.width), height = Float(texture.height)
        let camera: [SIMD4<Float>] = [
            SIMD4(right, 0), SIMD4(simd_cross(back, right), 0), SIMD4(back, radius * 2.6 / zoom),
            SIMD4(center, radius), SIMD4(width, height, min(width, height) * 1.1, coefficients)
        ]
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
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = background
        guard let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else { throw failure }
        encoder.setRenderPipelineState(render)
        encoder.setVertexBuffer(projected, offset: 0, index: 0)
        encoder.setVertexBuffer(order, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, indirectBuffer: arguments, indirectBufferOffset: 0)
        encoder.endEncoding()
        return cmd
    }
}

struct GaussianViewport: NSViewRepresentable {
    let renderer: GaussianRenderer
    let studio: FLiToStudio
    @Binding var failure: String?
    @Environment(\.colorScheme) private var scheme

    final class Canvas: MTKView {
        var renderer: GaussianRenderer?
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

        // Render only splats, never the surrounding window or controls.
        func screenshot(angle: (yaw: Float, pitch: Float)? = nil) async throws -> String {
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
            descriptor.usage = .renderTarget
            descriptor.storageMode = .shared
            guard let target = renderer.device.makeTexture(descriptor: descriptor) else {
                throw GaussianRenderer.Failure("Could not allocate screenshot")
            }
            let command = try renderer.frame(texture: target, yaw: angle.map { $0.yaw * .pi / 180 } ?? yaw,
                                             pitch: angle.map { $0.pitch * .pi / 180 } ?? pitch,
                                             zoom: angle == nil ? zoom : 1, background: clearColor)
            let error: Error? = await withCheckedContinuation { continuation in
                command.addCompletedHandler { continuation.resume(returning: $0.error) }
                command.commit()
            }
            if let error { throw error }
            var bytes = Data(count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                if let address = buffer.baseAddress {
                    target.getBytes(address, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                }
            }
            return try await Self.png(bytes, width: width, height: height)
        }

        @concurrent static func png(_ data: Data, width: Int, height: Int) async throws -> String {
            let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: flags), provider: provider,
                                      decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw GaussianRenderer.Failure("Could not encode screenshot") }
            return png.base64EncodedString()
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let renderer, let drawable = currentDrawable else { return }
            do {
                let command = try renderer.frame(texture: drawable.texture, yaw: yaw, pitch: pitch,
                                                 zoom: zoom, background: clearColor)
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

    func updateNSView(_ view: Canvas, context: Context) {
        studio.canvas = view
        view.renderer = renderer
        view.report = { failure = $0 }
        let color = scheme.studioColor(.mqViewport)
        view.clearColor = MTLClearColorMake(color.redComponent, color.greenComponent, color.blueComponent, 1)
        view.needsDisplay = true
    }
}
#endif
