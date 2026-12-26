// GenerationSessionStore.swift
// Mesquette — Owns the shared MLX3DSession and where its weights come from.
//
// Replaces ShapERuntimeStore + TripoSRStore after the mlx-3d-runtime-swift
// migration: the package session caches loaded models per key; this actor
// resolves bundle/weights URLs (Background Assets or verified HF cache),
// preloads Shap-E at launch, and replays download progress to late waiters.

import CoreGraphics
import Foundation
import Metal
import MLX
import MLX3DRuntime
#if os(macOS)
import FLiToRuntime
#endif
import ShapERuntime
import TRELLIS2Provider
import TRELLIS2Runtime
// TRELLIS2Runtime also exports a `Mesh`; this file's `Mesh` is MLX3D's.
import struct MLX3DRuntime.Mesh
#if canImport(UIKit)
import UIKit
#endif

extension TripoSettings {
    nonisolated var meshOptions: ImageToMeshOptions {
        ImageToMeshOptions(
            gridSize: gridSize,
            threshold: Float(threshold),
            queryBatchSize: queryBatchSize,
            imageSide: imageSide,
            background: Float(backgroundPercent) / 100,
            useMetalMarchingCubes: usesGPU,
            resizeMode: .aspectFit,
            applyForegroundCutout: false,
            foregroundRatio: CGFloat(foregroundPercent) / 100
        )
    }
}

nonisolated enum GenerationLoadError: Error, LocalizedError, Sendable {
    case bundleNotFound
    case unavailableInPreviews

    var errorDescription: String? {
        switch self {
        case .bundleNotFound:
            return "Model weights were not found and could not be downloaded."
        case .unavailableInPreviews:
            return "Model loading is disabled in Xcode Previews."
        }
    }
}

nonisolated enum RuntimeLaunchContext {
    /// Canvas / PreviewShell often omit `XCODE_RUNNING_FOR_PREVIEWS` in the
    /// hosted app process. MLX then inits GPU on the preview sim and aborts
    /// (`basic_string` nullptr → SIGABRT).
    static var isXcodePreview: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return true }
        if env["ENABLE_PREVIEWS"] == "1" { return true }
        if env["XCTestConfigurationFilePath"] != nil { return true }
        let path = Bundle.main.bundlePath
        if path.contains("/Previews/") { return true }
        if path.contains("Preview.app") { return true }
        return false
    }
}

/// IOGPU rejects Metal command buffers whose queue was created while the app
/// was inactive (launch / background). Bind MLX's GPU stream on the main
/// thread after the scene is active, then concurrent generate can reuse it.
nonisolated enum MLXForegroundGPU {
    static func prepare() async {
        guard !RuntimeLaunchContext.isXcodePreview else { return }
#if os(iOS) || os(visionOS)
        await waitUntilActive()
        // Documented settle exception: let the foreground transition land
        // before the first Metal submit (see AGENTS.md). Not a race fix.
        try? await Task.sleep(for: .milliseconds(80))
#endif
        await MainActor.run {
            bindMetalOnMain()
        }
    }

    @MainActor
    private static func bindMetalOnMain() {
        _ = MTLCreateSystemDefaultDevice()
        let warmup = MLXArray(Float(0))
        MLX.eval(warmup)
    }

#if os(iOS) || os(visionOS)
    private static func waitUntilActive() async {
        let active = await MainActor.run {
            UIApplication.shared.applicationState == .active
        }
        if active { return }

        let notifications = NotificationCenter.default.notifications(
            named: UIApplication.didBecomeActiveNotification
        )
        let stillActive = await MainActor.run {
            UIApplication.shared.applicationState == .active
        }
        if stillActive { return }

        for await _ in notifications {
            return
        }
    }
#endif
}

actor GenerationSessionStore {
    static let shared = GenerationSessionStore()

    private let session = MLX3DSession()
    /// TRELLIS.2 is an externally registered provider, not a session builtin.
    private var trellis2Registered = false
    #if os(iOS)
    private var cachedTripoURL: URL?
    #endif
    #if os(macOS)
    // Actor methods can interleave at every await. Serialize only the model
    // load and FLiTo residency windows, never network or disk resolution.
    private var modelGPUInUse = false
    private var gpuWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    var waitingForModelGPU: Int { gpuWaiters.count }

    func acquireModelGPU() async throws {
        try Task.checkCancellation()
        guard modelGPUInUse else {
            modelGPUInUse = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gpuWaiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelGPUWait(id) }
        }
        // Cancellation can race the transfer of ownership.
        if Task.isCancelled {
            releaseModelGPU()
            throw CancellationError()
        }
    }

    private func cancelGPUWait(_ id: UUID) {
        guard let index = gpuWaiters.firstIndex(where: { $0.id == id }) else { return }
        gpuWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    func releaseModelGPU() {
        if gpuWaiters.isEmpty { modelGPUInUse = false }
        else { gpuWaiters.removeFirst().continuation.resume() }
    }
    #endif

    private var shapELoadTask: Task<Void, Error>?
    private var shapELoadEpoch: UInt64 = 0
    private var shapEBundle: (bundle: URL, bpe: URL)?

    /// Latest weights-download fraction; observers are replayed the current
    /// value immediately (splash subscribes after `preload()` started).
    private var downloadProgress: Double = 0
    private var progressObservers: [UUID: @Sendable (Double) -> Void] = [:]

    private func publishProgress(_ fraction: Double) {
        // Ticks cross one Task hop per update and may reorder slightly;
        // observers must still see a monotonic sequence.
        downloadProgress = max(downloadProgress, fraction)
        for observer in progressObservers.values { observer(downloadProgress) }
    }

    private func makeDownloadProgressSink() -> @Sendable (Double) -> Void {
        { [weak self] fraction in
            Task { await self?.publishProgress(fraction) }
        }
    }

    // MARK: - Weights resolution

    private func resolveShapEBundle(progress: (@Sendable (Double) -> Void)?) async throws -> (bundle: URL, bpe: URL) {
        if let shapEBundle { return shapEBundle }
        let modelURL = try await RuntimeAssetLocator.resolvedModelBundleURL(progress: progress)
        // BPE vocab ships as an app resource; the Hugging Face snapshot
        // also carries it at the bundle root for builds without one.
        let bpeURL = Bundle.main.url(forResource: "bpe_simple_vocab_16e6", withExtension: "txt.gz")
            ?? modelURL.appendingPathComponent("bpe_simple_vocab_16e6.txt.gz")
        guard FileManager.default.fileExists(atPath: bpeURL.path) else {
            throw GenerationLoadError.bundleNotFound
        }
        let resolved = (bundle: modelURL, bpe: bpeURL)
        shapEBundle = resolved
        return resolved
    }

    // MARK: - Lifecycle

    /// Kick off the Shap-E download+load. Safe to call more than once.
    func preload() {
        guard !RuntimeLaunchContext.isXcodePreview else { return }
        _ = ensureShapELoadTask()
    }

    /// Bind Metal/MLX on the main thread while the app is in the foreground.
    /// Call before Generate so `@concurrent` MLX.eval is not the first GPU submit.
    func prepareForGPUWork() async {
        guard !RuntimeLaunchContext.isXcodePreview else { return }
        await MLXForegroundGPU.prepare()
    }

    /// Wait until the Shap-E load finishes. Errors are swallowed so
    /// launch UI can dismiss even if the bundle is missing.
    func waitUntilLoadFinishes(progress: (@Sendable (Double) -> Void)? = nil) async {
        guard !RuntimeLaunchContext.isXcodePreview else { return }
        do {
            try await loadShapE(progress: progress)
        } catch {
            // Splash still proceeds; Generate reports the real failure.
        }
    }

    /// Resolve + load Shap-E into the session cache. `progress` observers
    /// can register at any time; late ones replay the current fraction.
    func loadShapE(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        if RuntimeLaunchContext.isXcodePreview {
            throw GenerationLoadError.unavailableInPreviews
        }
        let observerID = progress.map { cb -> UUID in
            let id = UUID()
            progressObservers[id] = cb
            cb(downloadProgress)
            return id
        }
        defer { if let observerID { progressObservers[observerID] = nil } }
        try await ensureShapELoadTask().value
    }

    private func ensureShapELoadTask() -> Task<Void, Error> {
        if let shapELoadTask { return shapELoadTask }
        shapELoadEpoch &+= 1
        let epoch = shapELoadEpoch
        let task = Task.detached(priority: .userInitiated) { [self] in
            // Creating the MLX GPU stream during launch (app still inactive)
            // makes later Generate commit buffers that IOGPU rejects.
            await MLXForegroundGPU.prepare()
            do {
                try await self.performShapELoad()
                await self.shapELoadFinished(epoch: epoch, failed: false)
            } catch {
                await self.shapELoadFinished(epoch: epoch, failed: true)
                throw error
            }
        }
        shapELoadTask = task
        return task
    }

    private func performShapELoad() async throws {
        let sink = makeDownloadProgressSink()
        let resolved = try await resolveShapEBundle(progress: sink)
        #if os(macOS)
        try await acquireModelGPU()
        defer { releaseModelGPU() }
        #endif
        Self.applyDeviceCachePolicy()
        #if os(iOS)
        if let url = cachedTripoURL {
            cachedTripoURL = nil
            await session.evict(.tripoSR(weightsURL: url))
            MLX.Memory.clearCache()
        }
        #endif
        try await session.load(.shapE(modelBundleURL: resolved.bundle, bpeVocabularyURL: resolved.bpe))
    }

    private func shapELoadFinished(epoch: UInt64, failed: Bool) {
        guard shapELoadEpoch == epoch else { return }
        shapELoadTask = nil
        if failed {
            downloadProgress = 0
            // The resolved location may be why the load failed; never let a
            // retry reuse it without re-resolving first.
            shapEBundle = nil
        } else {
            publishProgress(1)
        }
    }

    /// Makes sure image-pipeline weight files are on disk (full bundle scope).
    func prepareImageWeights(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        _ = try await RuntimeAssetLocator.resolvedModelBundleURLIncludingImage(progress: progress)
    }

    // MARK: - Generation

    func textMeshes(
        prompt: String,
        batchSize: Int,
        guidanceScale: Float,
        numInferenceSteps: Int,
        gridSize: Int,
        queryBatchSize: Int,
        seed: Int,
        useMetalMarchingCubes: Bool,
        progressInterval: Int,
        progress: (@Sendable (String, Int, Int, [MeshResult]?) -> Void)?
    ) async throws -> [MeshResult] {
        try await loadShapE()
        let resolved = try await resolveShapEBundle(progress: nil)
        let options = TextToMeshOptions(
            guidanceScale: guidanceScale,
            numInferenceSteps: numInferenceSteps,
            gridSize: gridSize,
            queryBatchSize: queryBatchSize,
            seed: seed,
            useMetalMarchingCubes: useMetalMarchingCubes,
            progressInterval: progressInterval
        )
        let meshes = try await session.textToMeshBatch(
            prompt: prompt,
            modelBundleURL: resolved.bundle,
            bpeVocabularyURL: resolved.bpe,
            batchSize: batchSize,
            options: options,
            progress: progress.map { handler -> MLX3DProgressHandler in
                { event in handler(event.phase, event.step, event.totalSteps, event.partialMeshes?.map(Self.meshResult)) }
            }
        )
        return meshes.map(Self.meshResult)
    }

    func shapEImageMeshes(
        cgImage: CGImage,
        batchSize: Int,
        guidanceScale: Float,
        numInferenceSteps: Int,
        gridSize: Int,
        queryBatchSize: Int,
        seed: Int,
        useMetalMarchingCubes: Bool,
        progressInterval: Int,
        progress: (@Sendable (String, Int, Int, [MeshResult]?) -> Void)?
    ) async throws -> [MeshResult] {
        try await loadShapE()
        let resolved = try await resolveShapEBundle(progress: nil)
        var options = ShapEImageToMeshOptions()
        options.batchSize = batchSize
        options.guidanceScale = guidanceScale
        options.numInferenceSteps = numInferenceSteps
        options.gridSize = gridSize
        options.queryBatchSize = queryBatchSize
        options.seed = seed
        options.useMetalMarchingCubes = useMetalMarchingCubes
        options.progressInterval = progressInterval
        // The picker supplies the selected original or white composite.
        options.applyWhiteBackgroundRemoval = false
        let meshes = try await session.imageToMeshShapE(
            cgImage: cgImage,
            modelBundleURL: resolved.bundle,
            bpeVocabularyURL: resolved.bpe,
            options: options,
            progress: progress.map { handler -> MLX3DProgressHandler in
                { event in handler(event.phase, event.step, event.totalSteps, event.partialMeshes?.map(Self.meshResult)) }
            }
        )
        return meshes.map(Self.meshResult)
    }

    /// TripoSR single-image generation. The image must already be a
    /// foreground cutout (the caller owns that policy, as before).
    func tripoMesh(
        cgImage: CGImage,
        settings: TripoSettings,
        progress: (@Sendable (String, Int, Int, [MeshResult]?) -> Void)?
    ) async throws -> MeshResult {
        await MLXForegroundGPU.prepare()
        #if os(macOS)
        Self.applyDeviceCachePolicy()
        #endif
        let weightsURL = try await HFBundleDownloader.resolveTripoSRWeights()
        #if os(iOS)
        // Let a launch preload finish before evicting its ready entry. A failed
        // Shap-E preload does not prevent an independent TripoSR request.
        _ = await shapELoadTask?.result
        try Task.checkCancellation()
        if let resolved = shapEBundle, cachedTripoURL == nil {
            await session.evict(.shapE(modelBundleURL: resolved.bundle, bpeVocabularyURL: resolved.bpe))
            MLX.Memory.clearCache()
        }
        cachedTripoURL = weightsURL
        #endif
        let options = settings.meshOptions
        let mesh = try await session.imageToMesh(
            cgImage: cgImage,
            weightsURL: weightsURL,
            options: options,
            progress: progress.map { handler -> MLX3DProgressHandler in
                { event in handler(event.phase, event.step, event.totalSteps, nil) }
            }
        )
        return Self.meshResult(from: mesh)
    }

    /// TRELLIS.2 single-image generation via the externally registered
    /// `TRELLIS2Provider`. The image must already be a foreground cutout
    /// (the caller owns that policy, as with TripoSR). Weights come from
    /// the published Q8 bundle plus the user's own gated DINOv3 download;
    /// see `HFBundleDownloader.resolveTRELLIS2Bundle` and
    /// `resolveDINOv3Weights` for the access rules.
    func trellisMesh(
        cgImage: CGImage,
        settings: TrellisSettings,
        seed: Int,
        progress: (@Sendable (String, Int, Int, [MeshResult]?) -> Void)?
    ) async throws -> (preview: MeshResult, materialMesh: PreparedMaterialMesh?) {
        await MLXForegroundGPU.prepare()
        #if os(macOS)
        Self.applyDeviceCachePolicy()
        #endif
        if !trellis2Registered {
            try await session.register(TRELLIS2Provider.self)
            trellis2Registered = true
        }
        let bundle = try await HFBundleDownloader.resolveTRELLIS2Bundle()
        let dino = try await HFBundleDownloader.resolveDINOv3Weights()
        let key = MLX3DProviderKey(
            id: TRELLIS2Provider.descriptor.id, bundleURL: bundle, auxiliaryURLs: [dino])
        var trellisOptions = TRELLIS2GenerationOptions(seed: UInt64(clamping: seed))
        switch settings.pipeline {
        case "512": trellisOptions.pipelineType = .resolution512
        case "1024": trellisOptions.pipelineType = .resolution1024
        default: trellisOptions.pipelineType = .cascade1024
        }
        try await session.load(provider: key)
        let output: MLX3DOutput
        do {
            output = try await session.generate(
                .imageToMesh(.cgImage(cgImage), options: .custom(trellisOptions)),
                using: key,
                progress: progress.map { handler -> MLX3DProgressHandler in
                    { event in handler(event.phase, event.step, event.totalSteps, nil) }
                }
            )
        } catch {
            await session.unload(provider: key)
            throw error
        }
        await session.unload(provider: key)
        try Task.checkCancellation()
        guard case .meshes(let meshes) = output, let mesh = meshes.first else {
            throw GenerationLoadError.bundleNotFound
        }
        return try Self.prepareTrellisMesh(mesh)
    }

    #if os(macOS)
    func gaussianSplats(image: CGImage, bundle: URL, cutout: Bool,
                        progress: @escaping @Sendable (String) -> Void) async throws -> GaussianSplats {
        guard FileManager.default.fileExists(atPath: bundle.appendingPathComponent("config.json").path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "The FLiTo model is missing config.json."
            ])
        }
        await MLXForegroundGPU.prepare()
        try Task.checkCancellation()
        try await acquireModelGPU()
        defer { releaseModelGPU() }
        Self.applyDeviceCachePolicy()
        await session.evictAll()
        MLX.Memory.clearCache()
        try Task.checkCancellation()

        let key = MLX3DModelKey.flito(modelBundleURL: bundle, precision: .bfloat16)
        // The preview owns a CPU snapshot. Release the model before draining
        // its recycled Metal buffers, including on failure and cancellation.
        defer { MLX.Memory.clearCache() }
        do {
            let result = try await session.imageToGaussians(
                cgImage: image, modelBundleURL: bundle,
                options: .init(generation: .init(precision: .bfloat16), applyForegroundCutout: cutout)
            ) { progress($0.phase) }
            try Task.checkCancellation()
            await session.evict(key)
            return result
        } catch {
            await session.evict(key)
            throw error
        }
    }
    #endif

    // MARK: - Mesh conversion

    /// TRELLIS.2 supplies Z-up coordinates. Only the table preview uses Y up.
    /// History USDZ export independently converts the untouched native source.
    nonisolated static func prepareTrellisMesh(_ mesh: Mesh) throws -> (preview: MeshResult, materialMesh: PreparedMaterialMesh?) {
        #if MLX_PBR
        if let pbr = mesh.pbr {
            try mesh.validatePBR()
            var preview: [String: RuntimeTensor] = [:]
            if let normals = pbr.normals {
                preview["normal"] = try tableVectors(normals)
            }
            // SceneKit interpolates these two coordinates against independent linear ramps.
            // Only a single untextured material can be represented by one vertex stream.
            if pbr.materials.count == 1, pbr.textures.isEmpty {
                let material = pbr.materials[0]
                let base = material.baseColorFactor ?? SIMD3<Float>(repeating: 1)
                func linear(_ value: Float) -> Float {
                    value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                var colors = [Float]()
                var mr = [Float]()
                colors.reserveCapacity(mesh.vertexCount * 4)
                mr.reserveCapacity(mesh.vertexCount * 2)
                for i in 0..<mesh.vertexCount {
                    if i.isMultiple(of: 16384) { try Task.checkCancellation() }
                    for c in 0..<3 {
                        colors.append(linear(mesh.vertexColors?[3 * i + c] ?? 1) * base[c])
                    }
                    let alpha = (pbr.opacity?[i] ?? 1) * (material.opacityFactor ?? 1)
                    switch material.alphaMode {
                    case .opaque: colors.append(1)
                    case .blend: colors.append(alpha)
                    case .mask(let cutoff): colors.append(alpha < cutoff ? 0 : 1)
                    }
                    let metal = (pbr.metallic?[i] ?? (material.metallicFactor == nil ? 0 : 1)) * (material.metallicFactor ?? 1)
                    let rough = (pbr.roughness?[i] ?? (material.roughnessFactor == nil ? 0.5 : 1)) * (material.roughnessFactor ?? 1)
                    mr.append(metal)
                    mr.append(rough)
                }
                preview["RGBA"] = tensor(colors, .float32, shape: [mesh.vertexCount, 4])
                preview["metallicRoughness"] = tensor(mr, .float32, shape: [mesh.vertexCount, 2])
            }
            let result = meshResult(from: mesh, vertices: try tableVectors(mesh.positions), channels: preview)
            return (result, try PreparedMaterialMesh(source: mesh, preview: result))
        }
        #endif
        return (meshResult(from: mesh, vertices: try tableVectors(mesh.positions), channels: nil), nil)
    }

    /// Right-handed basis change (x, y, z) -> (x, z, -y) preserves winding.
    /// Transform the tensor copy directly to avoid another full-size vertex array.
    nonisolated private static func tableVectors(_ xyz: [Float]) throws -> RuntimeTensor {
        guard xyz.count.isMultiple(of: 3) else {
            throw MLX3DProviderError.invalidOutput(TRELLIS2Provider.descriptor.id)
        }
        var data = xyz.withUnsafeBytes { Data($0) }
        try data.withUnsafeMutableBytes { bytes in
            let values = bytes.bindMemory(to: Float.self)
            for i in stride(from: 0, to: values.count, by: 3) {
                if i.isMultiple(of: 49152) { try Task.checkCancellation() }
                let y = values[i + 1]
                values[i + 1] = values[i + 2]
                values[i + 2] = -y
            }
        }
        return try RuntimeTensor(name: "mlx3d", shape: [xyz.count / 3, 3], dataType: .float32, data: data)
    }

    // Shape and byte count are derived from the same validated arrays.
    nonisolated private static func tensor<T>(_ values: [T], _ type: TensorDataType, shape: [Int]) -> RuntimeTensor {
        let data = values.withUnsafeBytes { Data($0) }
        return try! RuntimeTensor(name: "mlx3d", shape: shape, dataType: type, data: data)
    }

    nonisolated static func meshResult(from mesh: Mesh) -> MeshResult {
        let vertices = tensor(mesh.positions, .float32, shape: [mesh.vertexCount, 3])
        return meshResult(from: mesh, vertices: vertices, channels: nil)
    }

    nonisolated private static func meshResult(
        from mesh: Mesh, vertices: RuntimeTensor, channels initial: [String: RuntimeTensor]?
    ) -> MeshResult {
        let faces = tensor(mesh.faces, .int32, shape: [mesh.faceCount, 3])
        var channels = initial
        if channels?["RGBA"] == nil, let rgb = mesh.vertexColors, rgb.count == mesh.vertexCount * 3 {
            var rgba: [Float] = []
            rgba.reserveCapacity(mesh.vertexCount * 4)
            for i in 0..<mesh.vertexCount {
                rgba.append(contentsOf: [rgb[i * 3], rgb[i * 3 + 1], rgb[i * 3 + 2], 1])
            }
            if channels == nil { channels = [:] }
            channels?["RGBA"] = tensor(rgba, .float32, shape: [mesh.vertexCount, 4])
        }
        var minC: [Float] = [0, 0, 0]
        var maxC: [Float] = [0, 0, 0]
        vertices.data.withUnsafeBytes { bytes in
            let positions = bytes.bindMemory(to: Float.self)
            guard positions.count >= 3 else { return }
            minC = [positions[0], positions[1], positions[2]]
            maxC = minC
            for i in stride(from: 0, to: positions.count, by: 3) {
                for a in 0..<3 {
                    minC[a] = min(minC[a], positions[i + a])
                    maxC[a] = max(maxC[a], positions[i + a])
                }
            }
        }
        return MeshResult(
            vertices: vertices,
            faces: faces,
            vertexChannels: channels,
            bbox: BoundingBox(minCorner: minC, maxCorner: maxC),
            timings: [:],
            artifactInfo: ArtifactVersionInfo(artifactVersion: 0, manifestPath: "mlx3d")
        )
    }

    /// `cacheLimit` is only the unused-buffer pool, not model weights.
    /// Apply before loading weights, including when the launch preload was skipped.
    nonisolated private static func applyDeviceCachePolicy() {
#if os(iOS) || os(macOS)
        MLX.Memory.cacheLimit = 256 * 1024 * 1024
#elseif os(visionOS)
        MLX.Memory.cacheLimit = 512 * 1024 * 1024
#endif
    }
}
