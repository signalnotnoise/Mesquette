#if os(macOS)
import SwiftUI
import MLX3DRuntime
import FLiToRuntime
import UniformTypeIdentifiers

nonisolated struct SplatPreview: Sendable {
    struct Object: Sendable {
        let id: UUID
        let source: FLiToGaussianArrays
        var position = SIMD3<Float>.zero
        var scale: Float = 1
    }

    var objects: [Object]
    var count: Int { objects.reduce(0) { $0 + $1.source.count } }

    // Use the same world-space snapshot for rendering and PLY. Never accumulate edits
    // on already transformed centers. Uniform scale leaves orientation and SH unchanged.
    @concurrent func combined() async throws -> FLiToGaussianArrays {
        guard let first = objects.first else { throw GaussianRenderer.Failure("Empty scene") }
        if objects.count == 1, first.position == .zero, first.scale == 1 { return first.source }
        let n = count
        // Bound peak CPU + GPU scratch allocation before joining large scenes.
        guard n <= 4_000_000 else { throw GaussianRenderer.Failure("Scene exceeds four million splats") }
        let degree = first.source.shDegree
        var xyz = [Float](), scales = [Float](), rotations = [Float](), alpha = [Float](), colors = [Float]()
        xyz.reserveCapacity(n * 3)
        scales.reserveCapacity(n * 3)
        rotations.reserveCapacity(n * 4)
        alpha.reserveCapacity(n)
        colors.reserveCapacity(n * 3 * (degree + 1) * (degree + 1))
        for object in objects {
            let data = object.source
            guard data.shDegree == degree else { throw GaussianRenderer.Failure("Incompatible splat colors") }
            for i in 0..<data.count {
                if i.isMultiple(of: 16384) { try Task.checkCancellation() }
                for axis in 0..<3 {
                    let k = 3 * i + axis
                    xyz.append(data.xyz[k] * object.scale + object.position[axis])
                    scales.append(data.scaling[k] * object.scale)
                }
            }
            rotations.append(contentsOf: data.quaternion)
            alpha.append(contentsOf: data.opacity)
            colors.append(contentsOf: data.rgbSH)
        }
        return try FLiToGaussianArrays(xyz: xyz, scaling: scales, quaternion: rotations,
                                       opacity: alpha, rgbSH: colors, shDegree: degree)
    }

    @concurrent func exportPLY(id: UUID) async throws -> URL {
        let url = try MeshExporter.exportsDirectory().appendingPathComponent(id.uuidString + ".ply")
        try await save(to: url)
        return url
    }

    @concurrent func save(to url: URL) async throws {
        try Task.checkCancellation()
        let arrays = try await combined()
        let data = try GaussianExport.encodePLYData(arrays)
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

}

@MainActor @Observable
final class FLiToStudio {
    private(set) var isSelected = false
    private var verified = false

    func select(_ backend: MLX3DBackend, appModel: AppModel) {
        guard !busy, !appModel.isDirectorBusy, !appModel.isProcessingImage else { return }
        isSelected = backend == .flito
        if !isSelected { appModel.generationModel = backend }
    }

    static let bundledModel = Bundle.main.url(forResource: "config", withExtension: "json",
                                              subdirectory: "flito-1step-mlx")?.deletingLastPathComponent()
    var photo: NSImage?
    var cutout = false
    var result: SplatPreview?
    @ObservationIgnored weak var canvas: GaussianViewport.Canvas?
    var renderer: GaussianRenderer?
    var job: Task<Void, Never>?
    var saving = false
    var phase = ""
    var failure: String?

    private var arranging = false
    var busy: Bool { job != nil || saving || arranging }

    func arrange(_ scene: SplatPreview) async throws {
        guard !busy else { throw GaussianRenderer.Failure("Gaussian scene busy") }
        arranging = true
        defer { arranging = false }
        let preview = try await GaussianRenderer.prepare(scene.combined())
        try Task.checkCancellation()
        result = scene
        renderer = preview
    }

    func clearPreview() {
        result = nil
        renderer = nil
        failure = nil
    }

    func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let image = NSImage(contentsOf: url) else { failure = "Couldn’t open this image."; return }
        photo = image
        failure = nil
    }

    func generate(appModel: AppModel) {
        guard isSelected, !busy, let local = Self.bundledModel, !appModel.isDirectorBusy else { return }
        guard let image = photo?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            failure = "Couldn’t read this image."
            return
        }
        start(appModel: appModel, local: local, id: UUID(), image: image)
    }

    func start(appModel: AppModel, local: URL, id: UUID, image: CGImage? = nil,
               encoded: String? = nil, completion: ((String) -> Void)? = nil) {
        failure = nil
        appModel.isGeneratingSplats = true
        phase = "Preparing model…"
        job = Task { [self] in
            var status = "failed"
            defer {
                appModel.isGeneratingSplats = false
                job = nil
                completion?(status)
            }
            do {
                try Task.checkCancellation()
                let input: CGImage
                if let encoded {
                    input = try await ContentViewModel.decodeSubmittedImage(encoded, removeBackground: false)
                } else if let image {
                    input = image
                } else { throw GaussianRenderer.Failure("Missing input image") }
                if !verified {
                    phase = "Verifying weights…"
                    try await HFBundleDownloader.verifyBundledFLiTo(at: local)
                    verified = true
                }
                try Task.checkCancellation()
                phase = "Loading model…"
                let splats = try await GenerationSessionStore.shared.gaussianSplats(
                    image: input, bundle: local, cutout: cutout
                ) { stage in
                    Task { @MainActor [self] in
                        guard job?.isCancelled == false else { return }
                        phase = stage.replacingOccurrences(of: "_", with: " ").capitalized + "…"
                    }
                }
                var scene = result ?? SplatPreview(objects: [])
                // FLiTo objects use normalized local coordinates. Start each new
                // object to camera-right, then allow absolute MCP placement.
                let offset = renderer.map { $0.maximum.y + 0.6 } ?? 0
                scene.objects.append(.init(id: id, source: splats.arrays, position: [0, offset, 0]))
                phase = "Preparing Gaussian preview…"
                let preview = try await GaussianRenderer.prepare(scene.combined())
                try Task.checkCancellation()
                result = scene
                renderer = preview
                status = "completed"
            } catch is CancellationError {
                status = "cancelled"
                return
            } catch { failure = error.localizedDescription }
        }
    }

    func export() {
        guard let result else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Mesquette.ply"
        panel.allowedContentTypes = [UTType(filenameExtension: "ply") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        saving = true
        failure = nil
        Task { [self] in
            defer { saving = false }
            do { try await result.save(to: url) }
            catch { failure = error.localizedDescription }
        }
    }
}

struct FLiToControls: View {
    let appModel: AppModel
    @Bindable var state: FLiToStudio

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                Text("Source image").font(.headline)
                ZStack {
                    Color.mqViewport
                    if let photo = state.photo {
                        Image(nsImage: photo).resizable().scaledToFit()
                    } else {
                        Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                    }
                }.frame(height: 144).clipShape(.rect(cornerRadius: 10))
                Button("Choose image…") { state.chooseImage() }
                Toggle("Remove background", isOn: $state.cutout)
                Text("Leave off for transparent images.").font(.caption).foregroundStyle(.secondary)
                Divider()
                Text("Research use only").font(.headline)
                Link("Apple model license", destination: URL(string: "https://huggingface.co/apple/FLiTo/blob/main/LICENSE")!)
                Text(FLiToStudio.bundledModel == nil ? "FLiTo weights are missing from this build." : "Model included in app")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(state.busy)
            if let failure = state.failure {
                Text(failure).foregroundStyle(Color.mqError).textSelection(.enabled)
            }
            if let job = state.job {
                Text(state.phase).font(.caption)
                Button("Cancel") { job.cancel(); state.phase = "Cancelling…" }
            } else {
                Button(state.result == nil ? "Generate splats" : "Add to scene") { state.generate(appModel: appModel) }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.photo == nil || FLiToStudio.bundledModel == nil || state.busy || appModel.isDirectorBusy)
                if let result = state.result {
                    Text("\(result.objects.count) objects · \(result.count.formatted()) splats · Drag to orbit").font(.callout)
                    Button(state.saving ? "Saving…" : "Export PLY…") { state.export() }.disabled(state.busy)
                    Button("Clear scene") { state.clearPreview() }.disabled(state.busy)
                }
            }
        }
        .onAppear {
            if state.photo == nil { state.photo = appModel.originalInputImage ?? appModel.inputImage }
        }
    }
}
#endif
