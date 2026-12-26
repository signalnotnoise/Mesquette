#if os(macOS)
#if HYBRID_ANIMATION
import SpatialRig
#endif
import Foundation
import HybridMetal
import QuartzCore
import simd

/// One atomic viewport clip. Tracks are relative to the stored Gaussian placement.
struct StudioAnimation {
    enum Channel: String, Decodable, CaseIterable { case translation, rotation, scale, effect }
    enum Easing: String, Decodable { case linear, easeInOut }
    struct Key: Decodable {
        let time: Double
        let value: [Float]
        var vector: SIMD4<Float> {
            var v = SIMD4<Float>.zero
            for i in value.indices { v[i] = value[i] }
            return v
        }
    }
    struct Track: Decodable {
        let entityId: UUID
        let type: Channel
        let easing: Easing?
        let keyframes: [Key]
        let preset: String?

        func sample(_ t: Double) -> SIMD4<Float> {
            guard let i = keyframes.firstIndex(where: { $0.time >= t }) else { return keyframes[keyframes.count-1].vector }
            if i == 0 { return keyframes[0].vector }
            let a = keyframes[i-1], b = keyframes[i]
            var f = Float((t-a.time)/(b.time-a.time))
            if easing == .easeInOut { f = f*f*(3-2*f) }
            if type == .rotation {
                let q = simd_slerp(StudioAnimation.quaternion(a.vector), StudioAnimation.quaternion(b.vector), f)
                return SIMD4(q.real, q.imag.x, q.imag.y, q.imag.z)
            }
            return a.vector + (b.vector - a.vector) * f
        }
    }
    struct Link: Decodable {
        let child: UUID
        let parent: UUID
    }
    struct Clip: Decodable {
        let camera: [Key]?
        let parents: [Link]?
        let name: String
        let duration: Double
        let loop: Bool
        let tracks: [Track]
    }
    nonisolated struct Pose {
        var offset = SIMD3<Float>.zero
        var rotation = simd_quatf(real: 1, imag: .zero)
        var scale: Float = 1
        var intensity: Float = 1

        func vector(_ v: SIMD3<Float>) -> SIMD3<Float> { rotation.act(v * scale) }
    }

    private static func quaternion(_ v: SIMD4<Float>) -> simd_quatf {
        simd_quatf(real: v.x, imag: SIMD3(v.y,v.z,v.w)).normalized
    }

    #if HYBRID_ANIMATION
    var rig: StudioRig?
    init(rig: StudioRig, objects: [SplatPreview.Object]) {
        self.rig = rig
        clip = Clip(camera: nil, parents: nil, name: "SpatialRig", duration: rig.player?.duration ?? 0,
                    loop: rig.player?.clip.loop ?? false, tracks: [])
        targets = Set(rig.bindings.values)
        hierarchy = []
        anchors = Dictionary(uniqueKeysWithValues: objects.map { ($0.id, $0.position) })
    }
    #endif

    let clip: Clip
    let targets: Set<UUID>
    private let hierarchy: [Link]
    private let anchors: [UUID: SIMD3<Float>]
    private var anchor: Double?
    private var cursor: Double = 0
    private(set) var speed: Double = 1
    var playing: Bool { anchor != nil }

    init(data: Data, scene: SplatPreview) throws {
        guard data.count <= 1_000_000 else { throw GaussianRenderer.Failure("Animation exceeds 1 MB") }
        let input = try JSONDecoder().decode(Clip.self, from: data)
        guard (1...128).contains(input.name.utf8.count), input.duration > 0, input.duration <= 120,
              input.tracks.count <= 1024, !input.tracks.isEmpty || input.camera != nil else { throw GaussianRenderer.Failure("Invalid clip name, duration or track count") }
        let objects = Dictionary(uniqueKeysWithValues: scene.objects.map { ($0.id, !$0.nozzles.isEmpty) })
        var seen: [UUID: Set<Channel>] = [:]
        for track in input.tracks {
            guard let nozzles = objects[track.entityId], seen[track.entityId, default: []].insert(track.type).inserted,
                  seen.count <= 256, (1...64).contains(track.keyframes.count),
                  track.type == .effect ? (track.preset == "afterburner" && nozzles) : track.preset == nil
            else { throw GaussianRenderer.Failure("Unknown Gaussian, duplicate or invalid track, or missing afterburner nozzles") }
            var previous = -1.0
            for key in track.keyframes {
                guard key.time > previous, (0...input.duration).contains(key.time), key.value.allSatisfy(\.isFinite) else {
                    throw GaussianRenderer.Failure("Expected increasing key times within duration and finite values")
                }
                previous = key.time
                let valid: Bool
                switch track.type {
                case .translation: valid = key.value.count == 3 && key.value.allSatisfy { abs($0) <= 100 }
                case .rotation: valid = key.value.count == 4 && abs(simd_length(key.vector)-1) < 0.0001
                case .scale: valid = key.value.count == 1 && (0.01...100).contains(key.value[0])
                case .effect: valid = key.value.count == 1 && (0...2).contains(key.value[0])
                }
                guard valid else { throw GaussianRenderer.Failure("Invalid \(track.type.rawValue) key value") }
            }
        }
        if let keys = input.camera {
            guard (1...64).contains(keys.count) else { throw GaussianRenderer.Failure("Expected 1–64 camera keys") }
            var previous = -1.0
            for key in keys {
                let v = key.value
                guard key.time > previous, (0...input.duration).contains(key.time), v.count == 3,
                      abs(v[0]) <= 3600, abs(v[1]) <= 88.8, (0.3...6).contains(v[2]) else {
                    throw GaussianRenderer.Failure("Invalid camera time or [yaw, pitch, zoom]")
                }
                previous = key.time
            }
        }
        var ids = Set(seen.keys)
        var parents: [UUID: UUID] = [:]
        for link in input.parents ?? [] {
            guard objects[link.parent] != nil, objects[link.child] != nil,
                  parents.updateValue(link.parent, forKey: link.child) == nil else {
                throw GaussianRenderer.Failure("Expected known Gaussian IDs and one parent per child")
            }
            ids.formUnion([link.parent,link.child])
        }
        guard ids.count <= 256 else { throw GaussianRenderer.Failure("Too many formation members") }
        var order: [Link] = []
        while !parents.isEmpty {
            let roots = parents.filter { parents[$0.value] == nil }
            guard !roots.isEmpty else { throw GaussianRenderer.Failure("Formation cycle") }
            for (child,parent) in roots {
                order.append(Link(child: child, parent: parent))
                parents[child] = nil
            }
        }
        hierarchy = order
        anchors = Dictionary(uniqueKeysWithValues: scene.objects.map { ($0.id, $0.position) })
        targets = ids
        clip = input
    }

    func time(at now: Double) -> Double {
        guard let anchor else { return cursor }
        let t = cursor + max(0, now-anchor)*speed
        return clip.loop ? t.truncatingRemainder(dividingBy: clip.duration) : min(clip.duration, t)
    }

    mutating func pause(at now: Double) { cursor = time(at: now); anchor = nil }
    mutating func play(at now: Double) {
        if time(at: now) >= clip.duration { cursor = 0 }
        else if playing { return }
        anchor = now
    }
    mutating func seek(_ t: Double, at now: Double) {
        cursor = t
        if playing { anchor = now }
    }
    mutating func setSpeed(_ value: Double, at now: Double) {
        seek(time(at: now), at: now)
        speed = value
    }

    // Unwrapped degrees let directors specify a full revolution or multiple turns.
    func camera(at t: Double) -> SIMD3<Float>? {
        guard let keys = clip.camera, let last = keys.last else { return nil }
        let i = keys.firstIndex { $0.time >= t } ?? keys.count
        let b = i == keys.count ? last : keys[i]
        let a = i == 0 || i == keys.count ? b : keys[i-1]
        let u = a.time == b.time ? 0 : Float((t-a.time)/(b.time-a.time))
        let v = a.vector + (b.vector-a.vector) * (u*u*(3-2*u))
        return SIMD3(v.x,v.y,v.z)
    }

    func sample(_ t: Double, positions: [UUID: SIMD3<Float>]? = nil) throws -> [UUID: Pose] {
        #if HYBRID_ANIMATION
        if let rig { return try rig.sample(t, positions: positions ?? anchors) }
        #endif
        var poses: [UUID: Pose] = [:]
        for track in clip.tracks {
            let value = track.sample(t)
            var pose = poses[track.entityId] ?? Pose()
            switch track.type {
            case .translation: pose.offset = SIMD3(value.x,value.y,value.z)
            case .rotation: pose.rotation = Self.quaternion(value)
            case .scale: pose.scale = value.x
            case .effect: pose.intensity = value.x
            }
            poses[track.entityId] = pose
        }
        let base = positions ?? anchors
        for link in hierarchy {
            guard let parent = poses[link.parent], let childBase = base[link.child],
                  let parentBase = base[link.parent] else { continue }
            let delta = childBase - parentBase
            var child = poses[link.child] ?? Pose()
            child.offset = parent.offset + parent.vector(delta + child.offset) - delta
            child.rotation = (parent.rotation * child.rotation).normalized
            child.scale = min(100, max(0.01, parent.scale * child.scale))
            poses[link.child] = child
        }
        return poses
    }
}
#endif
