#if os(macOS) && HYBRID_ANIMATION
import Foundation
import HybridMetal
import SpatialRig
import simd

/// Bind asset-bearing nodes to live Metal instances. Geometry stays in local space.
struct StudioRig {
    var scene: SpatialRig.Scene
    let bindings: [String: UUID]
    let meshAnchors: [UUID: SIMD3<Float>]
    var player: AnimationPlayer?

    init(definition: RigDefinition, bindings: [String: UUID], objects: [SplatPreview.Object],
         meshes: [GaussianRenderer.Mesh]) throws {
        let assets = Set(definition.nodes.filter { $0.asset != nil }.map(\.id))
        let ids = Set(bindings.values)
        let splats = Set(objects.map(\.id))
        let eligible = meshes.filter { ids.contains($0.id) }
        guard (1...128).contains(definition.nodes.count), !assets.isEmpty,
              assets == Set(bindings.keys), ids.count == bindings.count,
              splats.isDisjoint(with: eligible.map(\.id)),
              ids.isSubset(of: splats.union(eligible.map(\.id))) else {
            throw GaussianRenderer.Failure("Bind each asset node to a distinct loaded Gaussian or visible unpinned Combined mesh UUID (1–128 nodes).")
        }
        self.scene = try SpatialRig.Scene(definition)
        self.bindings = bindings
        meshAnchors = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0.anchor) })
    }

    func evaluated(at time: Double) throws -> SpatialRig.Scene {
        var result = scene
        if var player { try player.seek(to: time, scene: &result) }
        return result
    }

    func sample(_ time: Double, positions: [UUID: SIMD3<Float>]) throws -> [UUID: StudioAnimation.Pose] {
        let evaluated = try evaluated(at: time)
        var result: [UUID: StudioAnimation.Pose] = [:]
        for (node, id) in bindings {
            guard let transform = evaluated.world[node], let base = positions[id] ?? meshAnchors[id] else {
                throw GaussianRenderer.Failure("Missing rig target")
            }
            result[id] = StudioAnimation.Pose(offset: transform.translation - base,
                rotation: simd_quatf(vector: transform.rotation), scale: transform.scale)
        }
        return result
    }
}
#endif
