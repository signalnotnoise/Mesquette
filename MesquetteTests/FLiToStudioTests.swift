#if os(macOS)
import XCTest
import AppKit
import Metal
import MetalKit
import MLX
import MLX3DRuntime
import FLiToRuntime
@testable import Mesquette

@MainActor
final class FLiToStudioTests: XCTestCase {
    #if DEBUG
    func testFLiToUsesPinnedHubWeightsWithoutAppResources() {
        XCTAssertTrue(FLiToStudio.isAvailable)
        XCTAssertEqual(HFBundleDownloader.flitoRepoID, "signalNotNoise/flito-mlx")
        XCTAssertEqual(HFBundleDownloader.flitoRevision, "dc4841fca79dfea4784e8bdd593f6136f004be81")
        XCTAssertEqual(HFBundleDownloader.flitoManifestSHA256,
                       "91553e596bf327fd487c9d2a8c7d152247e5a7a7620f6cf8bf69cbf4f1b3e51c")
        XCTAssertNil(Bundle.main.url(forResource: "config", withExtension: "json", subdirectory: "flito-1step-mlx"))
    }
    #endif

    func testUnpinnedBundleCannotAutoDownload() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await HFBundleDownloader.resolveFLiTo(from: nil, cache: cache, revision: nil) { _ in }
            XCTFail("Expected missing revision to block download")
        } catch HFBundleError.missingFile { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    func testUntrustedManifestCannotPopulateCache() async throws {
        let fm = FileManager.default
        let source = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = source.appendingPathComponent("cached")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("bad manifest".utf8).write(to: source.appendingPathComponent("checksums.sha256"))
        do {
            _ = try await HFBundleDownloader.resolveFLiTo(from: source, cache: cache) { _ in }
            XCTFail("Unverified manifest accepted")
        } catch HFBundleError.checksumMismatch(let name) {
            XCTAssertEqual(name, "checksums.sha256")
        }
        XCTAssertNil(HFBundleDownloader.verifiedFLiToCache(at: cache))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: source.path), ["checksums.sha256"])
        try fm.removeItem(at: source)
    }

    private func pixels(_ renderer: GaussianRenderer, yaw: Float = 0, skybox: Bool = false,
                        time: Float = 0, interactive: Bool = false) async throws -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: 129, height: 129, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
        let frame = try renderer.frame(texture: target, yaw: yaw, skybox: skybox, time: time, interactive: interactive)
        frame.commit()
        await frame.completed()
        if let error = frame.error { throw error }
        var result = [UInt8](repeating: 0, count: 129 * 129 * 4)
        target.getBytes(&result, bytesPerRow: 129 * 4, from: MTLRegionMake2D(0, 0, 129, 129), mipmapLevel: 0)
        return result
    }

    func testGaussianDepthBlendingAndOrbit() async throws {
        // Near red and far blue at half opacity. Looking from behind reverses the blend.
        let data = try FLiToGaussianArrays(xyz: [1,0,0, -1,0,0],
            scaling: [Float](repeating: 0.2, count: 6), quaternion: [1,0,0,0, 1,0,0,0],
            opacity: [0.5,0.5], rgbSH: [2,-2,-2, -2,-2,2], shDegree: 0)
        let renderer = try await GaussianRenderer.prepare(data)
        let front = try await pixels(renderer)
        let back = try await pixels(renderer, yaw: .pi)
        let dusk = try await pixels(renderer, skybox: true)
        let reverse = try await pixels(renderer, yaw: .pi, skybox: true)
        let wrap = try await pixels(renderer, yaw: 2 * .pi, skybox: true)
        XCTAssertGreaterThan(dusk[0], front[0])
        XCTAssertNotEqual(dusk[64 * 129 * 4 + 2], reverse[64 * 129 * 4 + 2])
        XCTAssertEqual(Int(dusk[0]), Int(wrap[0]), accuracy: 1)
        let i = (64 * 129 + 64) * 4
        XCTAssertEqual(Int(front[i+2]), 128, accuracy: 2)
        XCTAssertEqual(Int(front[i]), 64, accuracy: 2)
        XCTAssertEqual(Int(back[i]), 128, accuracy: 2)
        XCTAssertEqual(Int(back[i+2]), 64, accuracy: 2)
    }

    func testScreenshotPreservesTopAndBottomColors() async throws {
        let data = try FLiToGaussianArrays(xyz: [0,0,1, 0,0,-1],
            scaling: [Float](repeating: 0.1, count: 6), quaternion: [1,0,0,0, 1,0,0,0],
            opacity: [1,1], rgbSH: [2,-2,-2, -2,-2,2], shDegree: 0)
        let renderer = try await GaussianRenderer.prepare(data)
        let canvas = GaussianViewport.Canvas(frame: NSRect(x: 0, y: 0, width: 129, height: 129),
                                             device: renderer.device)
        canvas.isPaused = true
        canvas.renderer = renderer
        let encoded = try await canvas.screenshot()
        let png = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(Data(base64Encoded: encoded))))
        let x = png.pixelsWide / 2
        let y = png.pixelsHigh * 7 / 100
        let top = try XCTUnwrap(png.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        let bottom = try XCTUnwrap(png.colorAt(x: x, y: png.pixelsHigh - 1 - y)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(top.redComponent, 0.8)
        XCTAssertGreaterThan(bottom.blueComponent, 0.8)
    }

    func testAnimatedHarborReflectsSplatColor() async throws {
        // Invisible bounds keep the water plane fixed as the visible light changes.
        func scene(_ red: Float) async throws -> GaussianRenderer {
            let data = try FLiToGaussianArrays(xyz: [0,-1,-0.4, 0,1,0.4, 0,0,-0.1],
                scaling: [Float](repeating: 0.075, count: 9),
                quaternion: [1,0,0,0, 1,0,0,0, 1,0,0,0], opacity: [0,0,1],
                rgbSH: [0,0,0, 0,0,0, red,-2,-2], shDegree: 0)
            return try await GaussianRenderer.prepare(data)
        }
        let renderer = try await scene(2)
        let dark = try await scene(-2)
        let first = try await pixels(renderer, skybox: true, interactive: true)
        let second = try await pixels(renderer, skybox: true, time: 1, interactive: true)
        let unlit = try await pixels(dark, skybox: true)
        let reflectedRed = (86 * 129 + 64) * 4 + 2
        XCTAssertGreaterThan(Int(first[reflectedRed]) - Int(unlit[reflectedRed]), 40)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.prefix(64 * 129 * 4), second.prefix(64 * 129 * 4))
        let rotated = try await pixels(renderer, yaw: .pi, skybox: true, time: 1, interactive: true)
        XCTAssertNotEqual(rotated, second)
    }

    func testDuskWaterlineOnlyFadesLowSplats() async throws {
        let data = try FLiToGaussianArrays(xyz: [0,0,-1, 0,0,1],
            scaling: [Float](repeating: 0.08, count: 6), quaternion: [1,0,0,0, 1,0,0,0],
            opacity: [1,1], rgbSH: [2,-2,-2, 2,-2,-2], shDegree: 0)
        let renderer = try await GaussianRenderer.prepare(data)
        let plain = try await pixels(renderer)
        let dusk = try await pixels(renderer, skybox: true)
        // The two red centers project about 55 pixels either side of the horizon.
        let upperRed = (9 * 129 + 64) * 4 + 2
        let lowerRed = (119 * 129 + 64) * 4 + 2
        XCTAssertGreaterThan(plain[lowerRed], 230)
        XCTAssertLessThan(dusk[lowerRed], 80)
        XCTAssertGreaterThan(dusk[upperRed], 230)
        let restored = try await pixels(renderer)
        XCTAssertEqual(plain, restored)
    }

    func testRotatedEllipseAndDirectionalColor() async throws {
        let h = Float(0.5).squareRoot()
        let data = try FLiToGaussianArrays(xyz: [0,0,0], scaling: [0.001,0.004,0.0004],
            quaternion: [h,h,0,0], opacity: [1], rgbSH: [0,0,0, 0,0,0, 0,0,0, -1,0,0], shDegree: 1)
        let renderer = try await GaussianRenderer.prepare(data)
        let front = try await pixels(renderer)
        let back = try await pixels(renderer, yaw: .pi)
        let i = (64 * 129 + 64) * 4
        XCTAssertGreaterThan(front[i+129*4*10+1], 80)
        XCTAssertLessThan(front[i+4*10+1], 5)
        XCTAssertLessThan(front[i+2], 10)
        XCTAssertGreaterThan(back[i+2], 240)
    }

    func testSplatsDoNotSelectMeshBackend() throws {
        let defaults = UserDefaults.standard
        let key = UUID().uuidString
        defer { defaults.removeObject(forKey: key) }
        defaults.set("flito", forKey: key)
        XCTAssertEqual(AppModel.persistedGenerationModel(defaults: defaults, key: key), .shapE)
        let model = AppModel()
        let studio = FLiToStudio()
        let backend = model.generationModel
        studio.select(.flito, appModel: model)
        XCTAssertTrue(studio.isSelected)
        XCTAssertEqual(model.generationModel, backend)
        studio.select(backend, appModel: model)
        XCTAssertFalse(studio.isSelected)
        model.isGeneratingSplats = true
        XCTAssertTrue(model.isDirectorBusy)
    }

    func testGaussianViewportTools() async throws {
        let server = StudioMCPServer()
        let studio = FLiToStudio()
        server.splats = studio
        let model = AppModel()
        studio.select(.flito, appModel: model)
        typealias JSON = StudioMCPServer.JSON
        @discardableResult
        func call(_ name: String, _ args: JSON = [:], fails: Bool = false) async throws -> JSON {
            let params: JSON = ["name": name, "arguments": args]
            let body: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params]
            let (_, data) = await server.rpc(try JSONSerialization.data(withJSONObject: body))
            let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
            let result = try XCTUnwrap(reply["result"] as? JSON)
            XCTAssertEqual(result["isError"] as? Bool ?? false, fails, name)
            return try XCTUnwrap((result["content"] as? [JSON])?.first)
        }
        try await call("getScene")
        try await call("frameScene", fails: true)
        let data = try FLiToGaussianArrays(xyz: [0,0,0], scaling: [0.001,0.002,0.001],
            quaternion: [1,0,0,0], opacity: [1], rgbSH: [1,0,0], shDegree: 0)
        let renderer = try await GaussianRenderer.prepare(data)
        let canvas = GaussianViewport.Canvas(frame: NSRect(x: 0, y: 0, width: 128, height: 128), device: renderer.device)
        canvas.isPaused = true
        canvas.renderer = renderer
        studio.renderer = renderer
        studio.canvas = canvas
        let id = UUID()
        studio.result = SplatPreview(objects: [.init(id: id, source: data)])
        try await call("getSceneSize")
        try await call("inspectGaussianScene", fails: true)
        try await call("generateFromImage", ["model": "flito", "imageBase64": "AAAA"], fails: true)
        try await call("orbitGaussianCamera", ["yaw": true, "pitch": 0, "zoom": 1], fails: true)
        try await call("orbitGaussianCamera", ["yaw": 45, "pitch": 12, "zoom": 8], fails: true)
        try await call("orbitGaussianCamera", ["yaw": 45, "pitch": 12, "zoom": 2])
        XCTAssertEqual(canvas.camera["zoom"], 2)
        try await call("orbitGaussianCamera", ["yaw": 0, "pitch": 0, "zoom": 1, "skybox": 1], fails: true)
        try await call("orbitGaussianCamera", ["yaw": 0, "pitch": 0, "zoom": 1, "skybox": true])
        XCTAssertTrue(canvas.skybox)
        XCTAssertTrue(studio.skybox)
        try await call("frameScene")
        XCTAssertEqual(canvas.camera["zoom"], 1)
        try await call("createScene", fails: true)
        try await call("exportGaussianPLY", fails: true)
        try await call("takeScreenshot", fails: true)
        server.allowScreenshots = true
        let cancelled = Task { @MainActor in try await canvas.screenshot() }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled capture returned a PNG")
        } catch is CancellationError {
            XCTAssertTrue(cancelled.isCancelled)
        }
        let shot = try await call("takeScreenshot")
        let encoded = try XCTUnwrap(shot["data"] as? String)
        XCTAssertNotNil(NSImage(data: try XCTUnwrap(Data(base64Encoded: encoded))))
        canvas.orbit(yaw: 33, pitch: 11, zoom: 2)
        let camera = canvas.camera
        let request = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"inspectGaussianScene"}}"#.utf8)
        let (_, reply) = await server.rpc(request)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? JSON)
        let blocks = try XCTUnwrap((parsed["result"] as? JSON)?["content"] as? [JSON])
        XCTAssertEqual(blocks.count, 8)
        for i in stride(from: 1, to: 8, by: 2) {
            let png = try XCTUnwrap(blocks[i]["data"] as? String)
            XCTAssertNotNil(NSImage(data: try XCTUnwrap(Data(base64Encoded: png))))
        }
        XCTAssertEqual(canvas.camera, camera)
        try await call("duplicateEntity", ["id": id.uuidString])
        let copy = try XCTUnwrap(studio.result?.objects.last?.id)
        try await call("placeEntity", ["id": copy.uuidString, "position": [0,2,1]])
        try await call("scaleEntity", ["id": copy.uuidString, "scale": 2])
        let scene = try XCTUnwrap(studio.result)
        let arrays = try await scene.combined()
        XCTAssertEqual(arrays.xyz, [0,0,0, 0,2,1])
        XCTAssertEqual(arrays.scaling, data.scaling + data.scaling.map { $0 * 2 })
        XCTAssertEqual(arrays.rgbSH, data.rgbSH + data.rgbSH)
        XCTAssertEqual(arrays.quaternion, data.quaternion + data.quaternion)
        XCTAssertEqual(arrays.opacity, data.opacity + data.opacity)
        try await call("removeEntity", ["id": copy.uuidString])
        XCTAssertEqual(studio.result?.objects.map(\.id), [id])
        studio.select(model.generationModel, appModel: model)
        try await call("frameScene", fails: true)
    }

    func testSceneCapacityChecksPeakAndSingleBufferLimits() throws {
        func check(_ count: Int, copying: Bool = true, export: Bool = false,
                   available: UInt64 = 8 << 30, buffer: Int = 2 << 30) throws {
            try SplatPreview.checkCapacity(count: count, degree: 3, copying: copying,
                                           exporting: export, available: available, maxBuffer: buffer)
        }
        try check(5_000_000)
        XCTAssertThrowsError(try check(5_000_000, available: 2 << 30))
        try check(5_000_000, copying: false, available: 2 << 30)
        XCTAssertThrowsError(try check(5_000_000, buffer: 512 << 20))
        XCTAssertThrowsError(try check(5_000_000, export: true, available: 3 << 30))
        XCTAssertThrowsError(try check(Int.max))
    }

    func testCancelledGPUWaitDoesNotBlockNextLoad() async throws {
        let store = GenerationSessionStore()
        try await store.acquireModelGPU()
        let queued = Task { try await store.acquireModelGPU() }
        while await store.waitingForModelGPU == 0 { await Task.yield() }
        queued.cancel()
        do {
            try await queued.value
            XCTFail("Cancelled waiter acquired the GPU")
        } catch is CancellationError {
            XCTAssertTrue(queued.isCancelled)
        }
        let pending = await store.waitingForModelGPU
        XCTAssertEqual(pending, 0)
        let next = Task { try await store.acquireModelGPU() }
        while await store.waitingForModelGPU == 0 { await Task.yield() }
        await store.releaseModelGPU()
        try await next.value
        await store.releaseModelGPU()
    }

    func testMissingModelFolder() async throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8,
            bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        do {
            _ = try await GenerationSessionStore.shared.gaussianSplats(image: image,
                bundle: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                cutout: false) { _ in }
            XCTFail("Missing weights should fail before inference")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("config.json"))
        }
    }

    func testRealImageToPreviewAndPLY() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["FLITO_IMAGE"] else {
            throw XCTSkip("Set FLITO_IMAGE for local inference.")
        }
        let model = AppModel()
        let studio = FLiToStudio()
        studio.select(.flito, appModel: model)
        studio.photo = try XCTUnwrap(NSImage(contentsOfFile: source))
        studio.generate(appModel: model)
        let job = try XCTUnwrap(studio.job)
        await job.value
        XCTAssertNil(studio.failure)
        XCTAssertFalse(model.isDirectorBusy)
        XCTAssertEqual(MLX.Memory.cacheLimit, 256 * 1024 * 1024)
        XCTAssertEqual(MLX.Memory.cacheMemory, 0)
        // A nil revision prohibits network access, so this must reuse the verified files.
        let offline = try await HFBundleDownloader.resolveFLiTo(revision: nil) { _ in
            XCTFail("Cache hit started a download")
        }
        XCTAssertEqual(offline, HFBundleDownloader.flitoCache)
        let preview = try XCTUnwrap(studio.result)
        let splats = preview
        let renderer = try XCTUnwrap(studio.renderer)
        studio.select(model.generationModel, appModel: model)
        XCTAssertTrue(studio.renderer === renderer)
        let frame = try await pixels(renderer)
        XCTAssertTrue(stride(from: 0, to: frame.count, by: 4).contains { frame[$0] > 10 })
        XCTAssertGreaterThan(splats.count, 0)
        studio.select(.flito, appModel: model)
        let server = StudioMCPServer()
        server.splats = studio
        server.appModel = model
        server.allowImageGeneration = true
        let other = env["FLITO_SECOND_IMAGE"] ?? source
        let encoded = try Data(contentsOf: URL(fileURLWithPath: other)).base64EncodedString()
        let submission = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"generateFromImage","arguments":{"model":"flito","imageBase64":"\#(encoded)"}}}"#.utf8)
        _ = await server.rpc(submission)
        let jobID = try XCTUnwrap(server.activeSplatJob)
        await studio.job?.value
        XCTAssertEqual(server.splatJobs[jobID]?["status"] as? String, "completed")
        XCTAssertEqual(MLX.Memory.cacheMemory, 0)
        let scene = try XCTUnwrap(studio.result)
        XCTAssertEqual(scene.objects.count, 2)
        XCTAssertEqual(scene.objects.first?.source, preview.objects.first?.source)
        XCTAssertGreaterThan(scene.count, preview.count)
        let request = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"exportGaussianPLY"}}"#.utf8)
        _ = await server.rpc(request)
        XCTAssertTrue(server.exports.isEmpty)
        server.allowExport = true
        _ = await server.rpc(request)
        await server.exportTask?.value
        let path = try XCTUnwrap(server.exports.values.first?["path"] as? String)
        let url = URL(fileURLWithPath: path)
        let saved = try GaussianExport.readPLY(from: url)
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(saved.vertexCount, scene.count)
        XCTAssertTrue(saved.propertyNames.contains("scale_2"))
        XCTAssertTrue(saved.propertyNames.contains("rot_3"))
        XCTAssertTrue(saved.propertyNames.contains("opacity"))
    }
}
#endif
