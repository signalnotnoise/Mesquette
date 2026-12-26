// GenerationRecord.swift
// Mesquette — Shared across platforms

import Foundation
import MLX3DRuntime
import struct MLX3DRuntime.Mesh
import ShapERuntime
#if os(macOS) && MLX_PBR && HYBRID_LOD
import HybridMetal

private extension PreparedMaterialMesh {
    nonisolated static func material(_ source: PBRMaterial) -> TriangleMaterial {
        func map(_ input: PBRChannel?) -> TriangleMaterial.Channel? {
            guard let input else { return nil }
            let component: TriangleMaterial.Channel.Component
            switch input.component {
            case .r: component = .r
            case .g: component = .g
            case .b: component = .b
            case .a: component = .a
            }
            return .init(input.texture, component)
        }

        let alpha: TriangleMaterial.AlphaMode
        switch source.alphaMode {
        case .opaque: alpha = .opaque
        case .blend: alpha = .blend
        case .mask(let cutoff): alpha = .mask(cutoff: cutoff)
        }
        return TriangleMaterial(
            alphaMode: alpha, baseColorFactor: source.baseColorFactor,
            opacityFactor: source.opacityFactor, metallicFactor: source.metallicFactor,
            roughnessFactor: source.roughnessFactor, emissiveFactor: source.emissiveFactor,
            occlusionStrength: source.occlusionStrength, normalScale: source.normalScale,
            baseColorMap: source.baseColorMap, metallicMap: map(source.metallicMap),
            roughnessMap: map(source.roughnessMap), opacityMap: map(source.opacityMap),
            normalMap: source.normalMap, occlusionMap: map(source.occlusionMap),
            emissiveMap: source.emissiveMap
        )
    }
}
#endif

/// Keep export attributes and the validated Metal buffers with the same final mesh.
nonisolated struct PreparedMaterialMesh: Sendable {
    let source: Mesh
    #if os(macOS) && MLX_PBR && HYBRID_LOD
    let triangles: TriangleData
    #endif

    init(source: Mesh, preview: MeshResult) throws {
        self.source = source
        #if os(macOS) && MLX_PBR && HYBRID_LOD
        func packed<T>(_ values: [T]) -> Data { values.withUnsafeBytes { Data($0) } }
        let pbr = source.pbr
        let uv: TriangleData.UVs?
        switch pbr?.uvs {
        case .vertex(let pairs): uv = .vertex(packed(pairs))
        case .faceVarying(let pairs): uv = .faceVarying(packed(pairs))
        case nil: uv = nil
        }
        // SceneKit uses linearized vertex colors and synthetic ramp coordinates.
        // HybridMetal needs original sRGB and only authored UVs.
        var colors: Data?
        if let rgb = source.vertexColors {
            var rgba = [Float]()
            rgba.reserveCapacity(source.vertexCount * 4)
            for i in 0..<source.vertexCount {
                if i.isMultiple(of: 16384) { try Task.checkCancellation() }
                rgba.append(rgb[3 * i])
                rgba.append(rgb[3 * i + 1])
                rgba.append(rgb[3 * i + 2])
                rgba.append(pbr?.opacity?[i] ?? 1)
            }
            colors = packed(rgba)
        }
        triangles = try TriangleData(
            positions: preview.vertices.data, indices: preview.faces.data, colors: colors,
            normals: preview.vertexChannels?["normal"]?.data, uvs: uv,
            materialIDs: pbr?.faceMaterials.map(packed), opacity: pbr?.opacity.map(packed),
            metallic: pbr?.metallic.map(packed), roughness: pbr?.roughness.map(packed),
            occlusion: pbr?.occlusion.map(packed), emissive: pbr?.emissive.map(packed),
            materials: pbr?.materials.map(Self.material), textures: pbr?.textures ?? []
        )
        #endif
    }
}

/// TripoSR settings stay independent of Shap-E's diffusion presets.
nonisolated struct TripoSettings: Sendable, Codable, Equatable {
    var gridSize = 256
    var imageSide = 512
    var foregroundPercent = 85
    var backgroundPercent = 50
    var threshold = 25
    var queryBatchSize = 8192
    var usesGPU = true
}

/// TRELLIS.2 image-to-3D settings. `pipeline` is a
/// `TRELLIS2PipelineType` raw value; the seed comes from
/// `GenerationParams.seed`.
nonisolated struct TrellisSettings: Sendable, Codable, Equatable {
    var pipeline = "1024_cascade"
}

/// Parameters used for a generation run (for library / iterate-from-this).
struct GenerationParams: Sendable, Codable, Equatable {
    var qualityPreset: String
    var batchSize: Int
    var guidanceScale: Double
    var numInferenceSteps: Int
    var gridSize: Int
    var queryBatchSize: Int
    var seed: Int
    var usesGPU: Bool
    var enableLivePartials: Bool
    var inputMode: String
    var tripoSettings: TripoSettings?
    var removeImageBackground: Bool?
    var trellisSettings: TrellisSettings? = nil

    var summary: String {
        if let trellisSettings {
            return "TRELLIS.2 · \(trellisSettings.pipeline) · seed \(seed)"
        }
        if let tripoSettings {
            return "TripoSR · \(tripoSettings.imageSide) px · grid \(gridSize) · threshold \(tripoSettings.threshold)"
        }
        return "seed \(seed) · grid \(gridSize) · \(numInferenceSteps) steps"
    }
}

/// A single entry in the generation history shown in the chat panel.
struct GenerationRecord: Identifiable, Sendable {
    let id: UUID
    let prompt: String
    let timestamp: Date
    var status: Status
    var latestMesh: MeshResult?
    /// Original material-bearing mesh for USDZ export. Preview tensors are lossy.
    var materialMesh: PreparedMaterialMesh?
    /// Optional on-disk export of the **final** mesh only (not progressive partials).
    var finalMeshURL: URL?
    /// Snapshot of generation parameters (set when the run starts / completes).
    var params: GenerationParams?

    var userIntent: String?
    var compiledPrompt: String?
    var directorRationale: String?
    var suggestedScale: String?
    var suggestedMaterial: String?
    var setID: UUID?
    var setIndex: Int?
    var setTitle: String?
    /// Table-plane placement from the layout engine (meters, +Z toward the user).
    var offsetX: Float?
    var offsetY: Float?
    var offsetZ: Float?
    /// Yaw in degrees. Unused for auto-pose; lock-drag writes the node directly.
    var rotationY: Float?
    /// Uniform entity scale after sit-to-height. Nil until a mesh exists.
    var placementScale: Float?
    var slot: DirectorSlot?
    /// XZ collision radius after sit + scale, meters.
    var footprintRadius: Float?
    /// Forest/sea/grass patch — scale out until it touches the nearest neighbor.
    var fillsToNeighbors: Bool = false
    /// Pin this mesh was generated for, if any.
    var pinID: UUID?
    /// Short director title for this pin job.
    var partTitle: String?
    /// Stable inventory entry this record was generated from, if any.
    var inventoryID: UUID?
    /// named / extra / fallback — how the planner produced this job.
    var planRoute: PinPlanRoute?

    enum Status: Sendable {
        case generating
        case completed
        case failed(String)
    }

    init(
        id: UUID = UUID(),
        prompt: String,
        timestamp: Date = Date(),
        status: Status = .generating,
        latestMesh: MeshResult? = nil,
        finalMeshURL: URL? = nil,
        params: GenerationParams? = nil,
        userIntent: String? = nil,
        compiledPrompt: String? = nil,
        directorRationale: String? = nil,
        suggestedScale: String? = nil,
        suggestedMaterial: String? = nil,
        setID: UUID? = nil,
        setIndex: Int? = nil,
        setTitle: String? = nil,
        offsetX: Float? = nil,
        offsetY: Float? = nil,
        offsetZ: Float? = nil,
        rotationY: Float? = nil,
        placementScale: Float? = nil,
        slot: DirectorSlot? = nil,
        footprintRadius: Float? = nil,
        fillsToNeighbors: Bool = false,
        pinID: UUID? = nil,
        partTitle: String? = nil,
        inventoryID: UUID? = nil,
        planRoute: PinPlanRoute? = nil
    ) {
        self.id = id
        self.prompt = prompt
        self.timestamp = timestamp
        self.status = status
        self.latestMesh = latestMesh
        self.finalMeshURL = finalMeshURL
        self.params = params
        self.userIntent = userIntent
        self.compiledPrompt = compiledPrompt
        self.directorRationale = directorRationale
        self.suggestedScale = suggestedScale
        self.suggestedMaterial = suggestedMaterial
        self.setID = setID
        self.setIndex = setIndex
        self.setTitle = setTitle
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.offsetZ = offsetZ
        self.rotationY = rotationY
        self.placementScale = placementScale
        self.slot = slot
        self.footprintRadius = footprintRadius
        self.fillsToNeighbors = fillsToNeighbors
        self.pinID = pinID
        self.partTitle = partTitle
        self.inventoryID = inventoryID
        self.planRoute = planRoute
    }
}
