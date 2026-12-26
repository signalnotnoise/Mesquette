import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import RealityKit
import MLX3DRuntime
import ShapERuntime
import MLX
import os
#if canImport(UIKit)
import UIKit
#endif

/// Generation orchestrator: owns the single in-flight generation task and all
/// flow entry points (`generateMesh`, pins in `+Pins`, sets in `+Set`).
/// Reads/writes `AppModel`; ML work escapes via `withMLXError`.
@Observable
@MainActor
class ContentViewModel {

    var currentPhase: String = ""
    var currentPhaseStep: Int = -1
    var generationTask: Task<Void, Never>?

    /// Stop GPU work before iOS backgrounds the scene. IOGPU will kill the
    /// process if a Metal command buffer completes off-screen.
    func cancelInFlightGeneration() {
        generationTask?.cancel()
    }


    /// Bake EXIF rotation and mirroring into the pixels before storing either UIKit image.
    @concurrent static func uprightPhoto(_ data: Data) async -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @concurrent
    static func decodeSubmittedImage(_ encoded: String, removeBackground: Bool) async throws -> CGImage {
        try Task.checkCancellation()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        guard let bytes = Data(base64Encoded: encoded), bytes.count <= 6 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png.identifier, UTType.jpeg.identifier].contains(type),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width), (1...16384).contains(height), width * height <= 50000000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw NSError(domain: "Mesquette.ImagePreparation", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Expected a valid PNG or JPEG up to 6 MiB and 50 megapixels."
            ])
        }
        try Task.checkCancellation()
        if removeBackground {
            do {
                return try await ImageBackgroundRemoval.removeBackground(from: image) ?? image
            } catch {
                try Task.checkCancellation()
                Logger(subsystem: "Mesquette", category: "image").error("Using original image after background removal failed: \(error.localizedDescription)")
            }
        }
        return image
    }

    func generateMesh(appModel: AppModel, requestedRecords: [GenerationRecord]? = nil, imageBase64: String? = nil) {
        guard generationTask == nil, !appModel.isCompiling, !appModel.isInventing else { return }
        generationTask = Task { @MainActor in
            defer {
                generationTask = nil
#if os(iOS)
                UIApplication.shared.isIdleTimerDisabled = false
#endif
            }

#if os(iOS)
            // A long extract will lock the phone otherwise, then IOGPU
            // terminates on the next Metal completion callback.
            UIApplication.shared.isIdleTimerDisabled = true
            guard UIApplication.shared.applicationState == .active else {
                return
            }
#endif

            // Do not cap MLX cache at 32 MB or clearCache() on every run:
            // the transformer is multi-GB, so a tiny cache thrashes and
            // clearing it forces a cold Metal compile on the next Generate.

            // Add history records immediately so the chat panel shows them.
            // Each batch item gets a unique seed: base, base+1, … (matches KarrasSampler).
            let inputMode = requestedRecords == nil ? appModel.inputMode : (imageBase64 == nil ? .text : .image)
            let sourceImage = requestedRecords == nil ? appModel.selectedImage : nil
            let promptText = requestedRecords?.first?.prompt ?? (inputMode == .image ? "Image to 3D Generation" : appModel.prompt)
            let baseParams = requestedRecords?.first?.params ?? appModel.currentParamsSnapshot()
            let generationModel: AppGenerationModel = requestedRecords == nil ? appModel.generationModel
                : (baseParams.trellisSettings != nil ? .trellis2
                    : (baseParams.tripoSettings == nil ? .shapE : .tripoSR))
            let batchSize = baseParams.batchSize
            let stamp = DirectorSession.stamp(
                forPrompt: promptText,
                appModel: appModel,
                setID: nil,
                setIndex: nil,
                setTitle: nil
            )
            let records: [GenerationRecord] = requestedRecords ?? (0..<batchSize).map { i in
                let suffix = batchSize > 1 ? " (\(i + 1))" : ""
                var itemParams = baseParams
                itemParams.seed = baseParams.seed &+ i
                return GenerationRecord(
                    prompt: promptText + suffix,
                    params: itemParams,
                    userIntent: stamp.userIntent,
                    compiledPrompt: stamp.compiledPrompt,
                    directorRationale: stamp.directorRationale,
                    suggestedScale: stamp.suggestedScale,
                    suggestedMaterial: stamp.suggestedMaterial
                )
            }
            let recordIDs = records.map(\.id)
            for record in records {
                appModel.generationDict[record.id] = record
                appModel.generationOrder.append(record.id)
            }

            appModel.isGenerating = true
            appModel.progress = 0.02
            appModel.progressPhaseLabel = "Loading model…"

            self.currentPhase = ""
            self.currentPhaseStep = -1

            // Let SwiftUI paint the progress UI before we await model load / generate.
            await Task.yield()

            do {
                try Task.checkCancellation()
                let submittedImage: CGImage?
                if let imageBase64 {
                    appModel.progressPhaseLabel = "Preparing image…"
                    submittedImage = try await Self.decodeSubmittedImage(
                        imageBase64, removeBackground: baseParams.removeImageBackground == true
                    )
                    try Task.checkCancellation()
                    appModel.progressPhaseLabel = "Loading model…"
                } else {
                    submittedImage = nil
                }
                // `generate` is @concurrent (off the main actor). IOGPU requires the
                // Metal/MLX stream to be created while the app is in the foreground.
                await GenerationSessionStore.shared.prepareForGPUWork()
                try Task.checkCancellation()
                // Both backends run through the shared MLX3DSession; Shap-E
                // must be loaded before its first generate.
                if generationModel == .shapE {
                    try await GenerationSessionStore.shared.loadShapE()
                }
                try Task.checkCancellation()

                let prompt         = promptText
                let guidanceScale  = Float(baseParams.guidanceScale)
                let inferenceSteps = baseParams.numInferenceSteps
                let gridSize       = baseParams.gridSize
                let queryBatch     = baseParams.queryBatchSize
                let seed           = baseParams.seed
                let useMetalMarchingCubes = baseParams.usesGPU
                // Progress interval for partial mesh extracts. 0 = never extract partials
                // (still reports sampling step progress without unscaled latents).
                let progressInterval = baseParams.enableLivePartials ? 5 : 0
                let applyLivePartials = baseParams.enableLivePartials
                let meshResults: [MeshResult]
                var materialMesh: PreparedMaterialMesh?

                // @Sendable so this can cross into MLX `withError` (which is @concurrent).
                // UI updates hop back to the main actor inside the Task.
                let progressHandler: @Sendable (String, Int, Int, [MeshResult]?) -> Void = { [recordIDs] phase, currentStep, totalSteps, partialMeshes in
                    Task { @MainActor in
                        // Normalize empty phase (runtime used "" for non-partial ticks) to sampling.
                        let resolvedPhase = phase.isEmpty ? "sampling" : phase
                        let weight = self.phaseWeight(resolvedPhase)
                        let currentWeight = self.phaseWeight(self.currentPhase)

                        if weight < currentWeight { return }
                        // Allow step to advance within a phase; ignore stale/out-of-order steps.
                        if weight == currentWeight && currentStep < self.currentPhaseStep { return }
                        // Same step can still update the label on first sighting only once.
                        if weight == currentWeight
                            && currentStep == self.currentPhaseStep
                            && resolvedPhase == self.currentPhase {
                            return
                        }

                        self.currentPhase = resolvedPhase
                        self.currentPhaseStep = currentStep

                        let overall = self.overallProgress(
                            phase: resolvedPhase,
                            currentStep: currentStep,
                            totalSteps: totalSteps
                        )
                        // Never let the bar go backwards mid-run.
                        appModel.progress = max(appModel.progress, overall)
                        appModel.progressPhaseLabel = self.phaseLabel(
                            resolvedPhase,
                            step: currentStep,
                            total: totalSteps
                        )

                        if applyLivePartials,
                           let partials = partialMeshes,
                           !partials.isEmpty {
                            self.updateRecords(
                                in: appModel,
                                ids: recordIDs,
                                status: .generating,
                                meshResults: partials,
                                persistFinal: false
                            )
                        }
                    }
                }

                if inputMode == .image {
                    appModel.progressPhaseLabel = generationModel == .trellis2
                        ? "Loading TRELLIS.2 model…"
                        : (generationModel == .tripoSR
                            ? "Loading TripoSR model…" : "Downloading image model…")
                    if generationModel == .shapE {
                        try await GenerationSessionStore.shared.prepareImageWeights()
                    }
#if os(macOS)
                    let image = sourceImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
#else
                    let image = sourceImage?.cgImage
#endif
                    guard let cgImage = submittedImage ?? image else {
                        appModel.isGenerating = false
                        appModel.progressPhaseLabel = ""
                        updateRecords(in: appModel, ids: recordIDs, status: .failed("No valid image provided"))
                        return
                    }

                    if let trellis = baseParams.trellisSettings {
                        // TRELLIS.2 conditions on an alpha cutout; the
                        // runtime crops to the alpha bbox itself, so the
                        // fill ratio only needs the subject isolated.
                        appModel.progressPhaseLabel = "Preparing image…"
                        guard let imageForTrellis = try await ImageBackgroundRemoval.foregroundCutout(from: cgImage, ratio: 0.85) else {
                            throw NSError(domain: "Mesquette.ImagePreparation", code: 1, userInfo: [
                                NSLocalizedDescriptionKey: "Couldn’t isolate the object. Try a photo with a simpler background."
                            ])
                        }
                        let trellisMesh = try await withMLXError {
                            try await GenerationSessionStore.shared.trellisMesh(
                                cgImage: imageForTrellis,
                                settings: trellis,
                                seed: baseParams.seed,
                                progress: progressHandler
                            )
                        }
                        meshResults = [trellisMesh.preview]
                        materialMesh = trellisMesh.materialMesh
                    } else if let settings = baseParams.tripoSettings {
                        // TripoSR reconstructs density from the silhouette, so
                        // it needs the upstream contract: alpha cutout cropped
                        // to the foreground (the app's white composite for
                        // Shap-E would be meshed as a white slab).
                        appModel.progressPhaseLabel = "Preparing image…"
#if os(visionOS)
                        guard let imageForTripo = try await ImageBackgroundRemoval.foregroundCutout(from: cgImage, ratio: CGFloat(settings.foregroundPercent) / 100) else {
                            throw NSError(domain: "Mesquette.ImagePreparation", code: 1, userInfo: [
                                NSLocalizedDescriptionKey: "Couldn’t isolate the object. Try a photo with a simpler background."
                            ])
                        }
#else
                        let preparedImage: CGImage?
                        do {
                            preparedImage = try await ImageBackgroundRemoval.foregroundCutout(from: cgImage, ratio: CGFloat(settings.foregroundPercent) / 100)
                            if preparedImage == nil {
                                Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.visionarydevops.Mesquette", category: "image").error("Foreground cutout returned nil; TripoSR will use the unprepared image")
                            }
                        } catch {
                            Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.visionarydevops.Mesquette", category: "image").error("Foreground cutout failed, using unprepared image: \(error.localizedDescription, privacy: .private)")
                            preparedImage = nil
                        }
                        let imageForTripo = preparedImage ?? cgImage
#endif
                        let tripoMesh = try await withMLXError {
                            try await GenerationSessionStore.shared.tripoMesh(
                                cgImage: imageForTripo,
                                settings: settings,
                                progress: progressHandler
                            )
                        }
                        meshResults = [tripoMesh]
                    } else {
                        meshResults = try await withMLXError {
                            try await GenerationSessionStore.shared.shapEImageMeshes(
                                cgImage: cgImage,
                                batchSize: batchSize,
                                guidanceScale: guidanceScale,
                                numInferenceSteps: inferenceSteps,
                                gridSize: gridSize,
                                queryBatchSize: queryBatch,
                                seed: seed,
                                useMetalMarchingCubes: useMetalMarchingCubes,
                                progressInterval: progressInterval,
                                progress: progressHandler
                            )
                        }
                    }
                } else if generationModel == .shapE {
                    meshResults = try await withMLXError {
                        try await GenerationSessionStore.shared.textMeshes(
                            prompt: prompt,
                            batchSize: batchSize,
                            guidanceScale: guidanceScale,
                            numInferenceSteps: inferenceSteps,
                            gridSize: gridSize,
                            queryBatchSize: queryBatch,
                            seed: seed,
                            useMetalMarchingCubes: useMetalMarchingCubes,
                            progressInterval: progressInterval,
                            progress: progressHandler
                        )
                    }
                } else {
                    // Image-only models (TripoSR, TRELLIS.2) have no text
                    // path; the picker forces image mode, so this is
                    // unreachable unless state was restored oddly.
                    throw GenerationLoadError.bundleNotFound
                }

                try Task.checkCancellation()
                appModel.progress = 0.98
                appModel.progressPhaseLabel = "Finishing…"

                // Store final MeshResult (used by previews / export).
                updateRecords(
                    in: appModel,
                    ids: recordIDs,
                    status: .completed,
                    meshResults: meshResults,
                    materialMesh: materialMesh,
                    persistFinal: true
                )

                appModel.progress = 1.0
                appModel.progressPhaseLabel = "Done"
                appModel.isGenerating = false

            } catch is CancellationError {
                appModel.isGenerating = false
                appModel.progress = 0.0
                appModel.progressPhaseLabel = ""
                updateRecords(
                    in: appModel,
                    ids: recordIDs,
                    status: .failed(requestedRecords != nil ? "Cancelled" : "Stopped — keep Mesquette on screen while generating. iOS cannot run GPU work in the background.")
                )
            } catch ShapERuntimeError.gpuNotForeground {
                appModel.isGenerating = false
                appModel.progress = 0.0
                appModel.progressPhaseLabel = ""
                updateRecords(
                    in: appModel,
                    ids: recordIDs,
                    status: .failed(ShapERuntimeError.gpuNotForeground.localizedDescription)
                )
            } catch {
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.visionarydevops.Mesquette", category: "generate")
                    .error("Failed to generate: \(error.localizedDescription, privacy: .private)")
                appModel.isGenerating = false
                appModel.progress = 0.0
                appModel.progressPhaseLabel = ""
                updateRecords(in: appModel, ids: recordIDs, status: .failed(error.localizedDescription))
            }
        }
    }


    func updateRecords(
        in appModel: AppModel,
        ids: [UUID],
        status: GenerationRecord.Status,
        meshResults: [MeshResult]? = nil,
        materialMesh: PreparedMaterialMesh? = nil,
        persistFinal: Bool = false
    ) {
        for (i, id) in ids.enumerated() {
            guard var record = appModel.generationDict[id] else { continue }
            record.status = status

            // Partial ticks may drop unconvertible rows upstream; a short
            // partial list must never be zipped positionally onto records.
            let alignedResults = (meshResults?.count == ids.count || persistFinal) ? meshResults : nil
            if let results = alignedResults, i < results.count {
                let mesh = results[i]
                record.latestMesh = mesh
                record.materialMesh = persistFinal && ids.count == 1 ? materialMesh : nil
                // Partials have tiny AABBs and would over-scale; wait for the final mesh.
                if persistFinal {
                    if let raw = record.suggestedScale,
                       let scale = DirectorScale(rawValue: raw),
                       let fit = DirectorLayoutEngine.fit(
                        mesh: mesh,
                        scale: scale,
                        worldScale: DirectorLayoutEngine.pinWorldScale(appModel.placementPins)
                       ) {
                        PlacementDebug.log(
                            String(
                                format: "fit '%@' suggested=%@ → scale=%.3f radius=%.3f",
                                String(record.prompt.prefix(40)),
                                raw,
                                fit.scale,
                                fit.radius
                            )
                        )
                        record.placementScale = fit.scale
                        record.footprintRadius = fit.radius
                    } else {
                        PlacementDebug.log(
                            "fit FAILED '\(record.prompt.prefix(40))' suggested=\(record.suggestedScale ?? "nil") keepScale=\(record.placementScale ?? -1)"
                        )
                    }
                }

                // Only persist the **final** mesh to disk (not every partial).
                if persistFinal {
                    let fileName = "\(id.uuidString)_final.plist"
                    let fileURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent(fileName)
                    record.finalMeshURL = fileURL

                    Task.detached(priority: .utility) {
                        // Best-effort sidecar for reuse; the record itself is the source of truth.
                        if let data = try? PropertyListEncoder().encode(mesh) {
                            try? data.write(to: fileURL)
                        }
                    }
                }
            }

            appModel.generationDict[id] = record
            if case .failed = status, let pinID = record.pinID {
                appModel.unbindPin(pinID, belongingTo: id)
            }
        }

        if let setID = ids.compactMap({ appModel.generationDict[$0]?.setID }).first {
            refitSet(setID, in: appModel)
        }
    }

    private func refitSet(_ setID: UUID, in appModel: AppModel) {
        var members = appModel.generationOrder.compactMap { id -> GenerationRecord? in
            guard let rec = appModel.generationDict[id], rec.setID == setID else { return nil }
            return rec
        }
        guard members.count >= 2 else { return }
        let layout = appModel.lastCompilation?.layout ?? .cluster
        let pins = appModel.placementPins
        if !pins.isEmpty {
            // Pins are anchors. Do not expand fills — that is what ballooned the fir (0.17 → 2.3).
            DirectorLayoutEngine.packRecords(&members, layout: layout, pins: pins)
        } else if members.contains(where: \.fillsToNeighbors) {
            DirectorLayoutEngine.expandFills(&members)
        } else {
            DirectorLayoutEngine.packRecords(&members, layout: layout)
        }
        for rec in members {
            appModel.generationDict[rec.id] = rec
        }
    }

    /// MLX `withError` is a `@concurrent` global. A MainActor-isolated async
    /// closure is not Sendable, so generation must be passed as `@Sendable`.
    func withMLXError<R: Sendable>(
        _ body: @Sendable @escaping () async throws -> R
    ) async throws -> R {
        try await withError(body)
    }
}
