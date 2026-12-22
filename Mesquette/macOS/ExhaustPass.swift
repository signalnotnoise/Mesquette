#if os(macOS)
import Metal
import Foundation
import simd

/// Emissive viewport effect. The host supplies world-space nozzle and plume vectors.
@MainActor final class ExhaustPass {
    private let pipeline: MTLRenderPipelineState

    init(device: MTLDevice, library: MTLLibrary) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "exhaustVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "exhaustFragment")
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.writeMask = [.red, .green, .blue]
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func encode(_ command: MTLCommandBuffer, target: MTLTexture,
                bounds: (SIMD3<Float>, SIMD3<Float>), yaw: Float, pitch: Float, zoom: Float,
                time: Float, jets: [(SIMD3<Float>, SIMD3<Float>, Float)]) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw CocoaError(.coderInvalidValue)
        }
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(pipeline)
        // Match HybridMetal's Z-up orbit and pixel focal length.
        let center = (bounds.0 + bounds.1) * 0.5
        let distance = max(simd_length(bounds.1 - bounds.0) * 0.5, 0.01) * 2.6 / zoom
        let right = SIMD3<Float>(-sin(yaw), cos(yaw), 0)
        let back = SIMD3<Float>(cos(yaw)*cos(pitch), sin(yaw)*cos(pitch), sin(pitch))
        let up = simd_cross(back, right)
        let size = SIMD2<Float>(Float(target.width), Float(target.height))
        func project(_ point: SIMD3<Float>) -> SIMD2<Float>? {
            let delta = point - center
            let depth = distance - simd_dot(delta, back)
            guard depth > 0.001 else { return nil }
            let scale = min(size.x, size.y) * 1.1 / depth
            return size * 0.5 + SIMD2(simd_dot(delta, right), -simd_dot(delta, up)) * scale
        }
        for (index, jet) in jets.enumerated() {
            let (origin, plume, intensity) = jet
            let phase = Float(index) * 2.4
            let pulse = 1 + 0.08 * sin(time * 15 + phase) + 0.04 * sin(time * 27 + phase)
            guard let start = project(origin), let end = project(origin + plume * pulse),
                  let edge = project(origin + right * simd_length(plume) * 0.24) else { continue }
            let delta = end - start
            guard simd_length(delta) > 1 else { continue }
            let params = [SIMD4(start.x, start.y, delta.x, delta.y),
                          SIMD4(simd_length(edge-start), time, phase, intensity),
                          SIMD4(2/size.x, -2/size.y, 0, 0)]
            params.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { encoder.setVertexBytes(base, length: bytes.count, index: 0) }
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
    }
}
#endif
