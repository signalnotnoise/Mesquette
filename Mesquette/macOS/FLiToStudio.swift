#if os(macOS)
import SwiftUI
import Metal
import simd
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

    // Estimate incremental peak usage before reserving any arrays. The current
    // footprint already includes the source snapshots and previous preview.
    static func checkCapacity(count: Int, degree: Int, copying: Bool, exporting: Bool,
                              available: UInt64, maxBuffer: Int) throws {
        let failure = GaussianRenderer.Failure("Scene too large for available memory. Remove an object and retry.")
        guard (0...3).contains(degree), count > 0 else { throw failure }
        let coefficients = (degree + 1) * (degree + 1)
        guard count <= Int(UInt32.max) / coefficients else { throw failure }
        // xyz, scale, quaternion, opacity, and RGB spherical harmonics.
        let attributes = (11 + 3 * coefficients) * 4
        let joined = copying ? attributes : 0
        let bytesPerPoint: Int
        if exporting {
            // GaussianExport holds floats, little-endian words and output Data
            // simultaneously. PLY adds three normal components per vertex.
            bytesPerPoint = joined + 3 * (attributes + 12)
        } else {
            // Largest buffer is either projected ellipses or SH coefficients.
            guard count <= maxBuffer / max(48, 12 * coefficients) else { throw failure }
            bytesPerPoint = joined + attributes + 48 + 4 // projected data and sort indices
        }
        let overhead: UInt64 = 1 << 20 // histogram, indirect arguments, header and alignment
        guard available >= overhead, UInt64(count) <= (available - overhead) / UInt64(bytesPerPoint)
        else { throw failure }
    }

    // Use the same world-space snapshot for rendering and PLY. Never accumulate edits
    // on already transformed centers. Uniform scale leaves orientation and SH unchanged.
    @concurrent func combined(exporting: Bool = false) async throws -> FLiToGaussianArrays {
        guard let first = objects.first else { throw GaussianRenderer.Failure("Empty scene") }
        try Task.checkCancellation()
        let reuse = objects.count == 1 && first.position == .zero && first.scale == 1
        guard let device = MTLCreateSystemDefaultDevice(),
              let footprint = ProcessMemoryReader.currentFootprintBytes() else {
            throw GaussianRenderer.Failure("Unable to check scene memory capacity.")
        }
        // Keep at least a quarter of physical RAM outside the app budget.
        // Metal allocations overlap the process footprint on unified memory.
        let ram = ProcessInfo.processInfo.physicalMemory
        let limit = min(ram - ram / 4, device.recommendedMaxWorkingSetSize)
        let used = max(footprint, UInt64(device.currentAllocatedSize))
        let n = count
        let degree = first.source.shDegree
        try Self.checkCapacity(count: n, degree: degree, copying: !reuse, exporting: exporting,
                               available: limit - min(limit, used), maxBuffer: device.maxBufferLength)
        if reuse { return first.source }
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
        let arrays = try await combined(exporting: true)
        let data = try GaussianExport.encodePLYData(arrays)
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

}

nonisolated struct GaussianEnvironment: Equatable, Sendable {
    enum World: String, CaseIterable, Sendable { case earth, space, studio, void }
    var world: World = .earth
    var starDensity: Float = 0.85
    var nebulaColor = SIMD3<Float>(84, 43, 136) / 255
    var planet = true
    var planetRadius: Float = 0.26
    var sunIntensity: Float = 1.4
    var ambientLight: Float = 0.35

    var hexColor: String {
        let rgb = nebulaColor * 255
        return String(format: "#%02X%02X%02X", Int(rgb.x.rounded()), Int(rgb.y.rounded()), Int(rgb.z.rounded()))
    }
}

@MainActor @Observable
final class FLiToStudio {
    private(set) var isSelected = false
    static var isAvailable: Bool { HFBundleDownloader.flitoRevision != nil }

    func select(_ backend: MLX3DBackend, appModel: AppModel) {
        guard !busy, !appModel.isDirectorBusy, !appModel.isProcessingImage else { return }
        isSelected = backend == .flito
        if !isSelected { appModel.generationModel = backend }
    }

    var photo: NSImage?
    var cutout = false
    // Raw values are the surface IDs shared with Gaussian.metal.
    enum Surface: Int, CaseIterable {
        case sky, water, ground, sand, grass
        var name: String {
            switch self {
            case .sky: "sky"
            case .water: "water"
            case .ground: "ground"
            case .sand: "sand"
            case .grass: "grass"
            }
        }
    }

    var environment = GaussianEnvironment()
    var surface: Surface = .ground
    var lightStrength: Float = 0.75
    var skybox = false
    var dayCycle = false
    // Anchor the clock on transitions only. Rendering never publishes a SwiftUI update.
    private(set) var skyHour: Float = 18
    @ObservationIgnored private var cycleStart: TimeInterval?

    func currentHour(at now: TimeInterval = CACurrentMediaTime()) -> Float {
        guard let cycleStart else { return skyHour }
        let elapsed = max(0, now - cycleStart)
        let hour = Float((Double(skyHour) + elapsed / 5).truncatingRemainder(dividingBy: 24))
        return hour < 24 ? hour : 0
    }

    func setHour(_ hour: Float) {
        cycleStart = nil
        skyHour = hour
        dayCycle = false
    }

    func updateCycle(playing: Bool, at now: TimeInterval = CACurrentMediaTime()) {
        if playing && dayCycle && skybox && environment.world == .earth {
            if cycleStart == nil { cycleStart = now }
        } else if cycleStart != nil {
            skyHour = currentHour(at: now)
            cycleStart = nil
        }
    }
    var waterLevel: Float = 0.12
    var result: SplatPreview?
    @ObservationIgnored weak var canvas: GaussianViewport.Canvas?
    var renderer: GaussianRenderer?
    var job: Task<Void, Never>?
    var saving = false
    @ObservationIgnored private var resolvingWeightsFor: UUID?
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
        guard isSelected, !busy, Self.isAvailable, !appModel.isDirectorBusy else { return }
        guard let image = photo?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            failure = "Couldn’t read this image."
            return
        }
        start(appModel: appModel, id: UUID(), image: image)
    }

    func start(appModel: AppModel, id: UUID, image: CGImage? = nil,
               encoded: String? = nil, completion: ((String) -> Void)? = nil) {
        failure = nil
        appModel.isGeneratingSplats = true
        phase = "Preparing model…"
        job = Task { [self] in
            var status = "failed"
            defer {
                appModel.isGeneratingSplats = false
                resolvingWeightsFor = nil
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
                resolvingWeightsFor = id
                phase = "Checking FLiTo weights…"
                let local = try await HFBundleDownloader.resolveFLiTo { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.resolvingWeightsFor == id, self.job?.isCancelled == false else { return }
                        self.phase = "Downloading FLiTo… " + fraction.formatted(.percent.precision(.fractionLength(0)))
                    }
                }
                try Task.checkCancellation()
                resolvingWeightsFor = nil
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

    @ViewBuilder private var earthControls: some View {
        Picker("Surface", selection: $state.surface) {
            ForEach(FLiToStudio.Surface.allCases, id: \.self) { surface in
                Text(surface == .sky ? "Sky only" : surface.name.capitalized).tag(surface)
            }
        }
        Slider(value: $state.lightStrength, in: 0...1) { Text("Lighting") }
        Toggle("Day cycle", isOn: $state.dayCycle)
        if state.dayCycle {
            Text("One day every two minutes. Reduce Motion pauses playback.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            let minutes = Int((state.skyHour * 60).rounded()) % 1440
            Slider(value: Binding(get: { min(23.75, state.skyHour) }, set: { state.setHour($0) }),
                   in: 0...23.75, step: 0.25) {
                Text("Time of day")
            } currentValueLabel: {
                Text(String(format: "%02d:%02d", minutes / 60, minutes % 60)).monospacedDigit()
            }
        }
        if state.surface == .water {
            Slider(value: $state.waterLevel, in: 0...0.35) { Text("Water level") }
        }
    }

    @ViewBuilder private var spaceControls: some View {
        Slider(value: $state.environment.starDensity, in: 0...1) { Text("Stars") }
        ColorPicker("Nebula", selection: Binding<Color>(get: {
            let c = state.environment.nebulaColor
            return Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
        }, set: { color in
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
            state.environment.nebulaColor = simd_clamp(
                SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent)),
                .zero, SIMD3(repeating: 1))
        }), supportsOpacity: false)
        Toggle("Planet", isOn: $state.environment.planet)
        if state.environment.planet {
            Slider(value: $state.environment.planetRadius, in: 0.05...0.6) { Text("Radius") }
        }
        Slider(value: $state.environment.sunIntensity, in: 0...2) { Text("Sun") }
        Slider(value: $state.environment.ambientLight, in: 0...1) { Text("Ambient") }
    }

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
                Text("First use downloads about 5 GB from Hugging Face. Images stay on this Mac.")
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
                    .disabled(state.photo == nil || !FLiToStudio.isAvailable || state.busy || appModel.isDirectorBusy)
                if let result = state.result {
                    Text("\(result.objects.count) objects · \(result.count.formatted()) splats · Drag to orbit").font(.callout)
                    Toggle("Environment", isOn: $state.skybox)
                    if state.skybox {
                        Picker("Preset", selection: $state.environment.world) {
                            ForEach(GaussianEnvironment.World.allCases, id: \.self) { world in
                                Text(world.rawValue.capitalized).tag(world)
                            }
                        }
                        if state.environment.world == .earth {
                            earthControls
                        } else if state.environment.world == .space {
                            spaceControls
                        }
                    }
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
