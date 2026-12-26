#if os(macOS)
import Foundation
import Metal
import simd
import HybridMetal

struct SceneEffects: Codable, Equatable {
    struct Emitter: Codable, Equatable {
        enum Kind: String, Codable { case contrail, particles }
        let kind: Kind
        let entityId: UUID
        let origin: SIMD3<Float>
        let velocity: SIMD3<Float>
        let color: SIMD3<Float>
        let lifetime: Float
        let size: Float
        let spread: Float
        let rate: Int
    }

    var haze: Float = 0
    var fog: Float = 0
    var clouds: Float = 0
    var rain: Float = 0
    var snow: Float = 0
    var lightning: Float = 0
    var emitters: [Emitter] = []
    var atmosphere: Bool { haze + fog + clouds + lightning > 0 }
    var moving: Bool { fog + clouds + rain + snow + lightning > 0 || !emitters.isEmpty }

    func validate(ids: Set<UUID>) throws {
        guard [haze,fog,clouds,rain,snow,lightning].allSatisfy({ (0...1).contains($0) }),
              emitters.count <= 16 else { throw GaussianRenderer.Failure("Weather requires 0…1 and at most 16 emitters") }
        for e in emitters {
            guard ids.contains(e.entityId), (0.1...5).contains(e.lifetime), (1...256).contains(e.rate),
                  (0.001...2).contains(e.size), (0...2).contains(e.spread),
                  (0..<3).allSatisfy({ abs(e.origin[$0]) <= 100 && abs(e.velocity[$0]) <= 100 && (0...1).contains(e.color[$0]) })
            else { throw GaussianRenderer.Failure("Invalid emitter settings or unknown Gaussian object") }
        }
    }
}

/// Stateless Metal overlays. The history table contains prior world-space nozzle
/// positions so seeking, looping and dropped frames do not change particle paths.
@MainActor final class SceneEffectsPass {
    private let volume: MTLRenderPipelineState
    private let composite: MTLRenderPipelineState
    private var volumeTexture: MTLTexture?
    private let weather: MTLRenderPipelineState
    private let particles: MTLRenderPipelineState

    init(device: MTLDevice) throws {
        guard let library = device.makeDefaultLibrary() else { throw GaussianRenderer.Failure("Missing effects library") }
        func pipeline(_ vertex: String, _ fragment: String, overlay: Bool = true) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            guard let color = d.colorAttachments[0] else { throw GaussianRenderer.Failure("Missing color attachment") }
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = overlay
            color.sourceRGBBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.writeMask = overlay ? [.red,.green,.blue] : .all
            return try device.makeRenderPipelineState(descriptor: d)
        }
        volume = try pipeline("atmosphereVertex", "volumeFragment", overlay: false)
        composite = try pipeline("atmosphereVertex", "compositeVolume")
        weather = try pipeline("atmosphereVertex","atmosphereFragment")
        particles = try pipeline("particleVertex","particleFragment")
    }

    // Render premultiplied scattering and opacity together for bilinear reconstruction.
    private func encodeVolume(_ command: MTLCommandBuffer, target: MTLTexture,
                              uniforms: [SIMD4<Float>]) throws -> MTLTexture {
        let width = (target.width + 1) / 2
        let height = (target.height + 1) / 2
        if volumeTexture?.width != width || volumeTexture?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget, .shaderRead]
            volumeTexture = target.device.makeTexture(descriptor: descriptor)
            volumeTexture?.label = "Half-resolution fog and clouds"
        }
        guard let texture = volumeTexture else { throw GaussianRenderer.Failure("Cannot allocate fog and cloud texture") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw GaussianRenderer.Failure("Cannot encode fog and clouds")
        }
        encoder.setRenderPipelineState(volume)
        uniforms.withUnsafeBytes { bytes in
            if let ptr = bytes.baseAddress { encoder.setFragmentBytes(ptr, length: bytes.count, index: 0) }
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return texture
    }

    func encode(_ command: MTLCommandBuffer, target: MTLTexture, studio: FLiToStudio,
                bounds: (SIMD3<Float>, SIMD3<Float>), orbit: SIMD3<Float>, time: Float,
                positions: [UUID: SIMD3<Float>], reduced: Bool, hour: Float) throws {
        let fx = studio.effects
        let center = (bounds.0+bounds.1)*0.5
        let radius = max(0.01, simd_length(bounds.1-bounds.0)*0.5)
        let right = SIMD3<Float>(-sin(orbit.x),cos(orbit.x),0)
        let back = SIMD3<Float>(cos(orbit.x)*cos(orbit.y),sin(orbit.x)*cos(orbit.y),sin(orbit.y))
        let w = Float(target.width), h = Float(target.height)
        let uniforms = [SIMD4(right, w), SIMD4(simd_cross(back,right), h), SIMD4(back, 2.6/orbit.z),
                        SIMD4(center, radius), SIMD4(fx.haze,fx.fog,fx.clouds,reduced ? 0 : fx.lightning),
                        SIMD4(time, min(w,h)*1.1, hour, 0)]
        let layer: MTLTexture?
        if fx.fog > 0 || fx.clouds > 0 {
            layer = try encodeVolume(command, target: target, uniforms: uniforms)
        } else {
            volumeTexture = nil
            layer = nil
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw GaussianRenderer.Failure("Could not encode scene effects")
        }
        defer { encoder.endEncoding() }
        uniforms.withUnsafeBytes { bytes in
            if let ptr = bytes.baseAddress {
                encoder.setVertexBytes(ptr,length: bytes.count,index: 0)
                encoder.setFragmentBytes(ptr,length: bytes.count,index: 0)
            }
        }
        if fx.atmosphere {
            if let layer {
                encoder.setRenderPipelineState(composite)
                encoder.setFragmentTexture(layer, index: 0)
            } else {
                encoder.setRenderPipelineState(weather)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.setRenderPipelineState(particles)
        func draw(_ count: Int, _ data: [SIMD4<Float>]) {
            guard count > 0 else { return }
            data.withUnsafeBytes { bytes in
                if let ptr = bytes.baseAddress { encoder.setVertexBytes(ptr,length: bytes.count,index: 1) }
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count)
        }
        draw(Int(fx.rain*12000), [SIMD4(0,0,0,0)])
        draw(Int(fx.snow*8000), [SIMD4(1,0,0,0)])
        guard !fx.emitters.isEmpty, let scene = studio.result else { return }
        let animation = studio.animation
        // All emitters share a bounded set of timeline evaluations.
        let lifetime = fx.emitters.map(\.lifetime).max() ?? 1
        let samples = try (0...32).map { i -> [UUID: StudioAnimation.Pose] in
            guard let animation else { return [:] }
            var t = Double(time) - Double(lifetime)*Double(i)/32
            if t < 0 && animation.clip.loop {
                t = t.truncatingRemainder(dividingBy: animation.clip.duration) + animation.clip.duration
            }
            return try animation.sample(max(0,t), positions: positions)
        }
        for (index,e) in fx.emitters.enumerated() {
            guard let object = scene.objects.first(where: { $0.id == e.entityId }) else { continue }
            var data: [SIMD4<Float>] = [SIMD4(e.kind == .contrail ? 2 : 3, e.size, e.spread, e.lifetime),
                                       SIMD4(e.color, Float(index)), SIMD4(e.velocity,lifetime)]
            for sample in samples {
                let pose = sample[e.entityId] ?? StudioAnimation.Pose()
                let origin = object.position + pose.offset + pose.vector(e.origin*object.scale)
                data.append(SIMD4((origin-center)/radius, object.scale*pose.scale))
            }
            draw(Int(ceil(Float(e.rate)*e.lifetime)),data)
        }
    }
}
#endif
