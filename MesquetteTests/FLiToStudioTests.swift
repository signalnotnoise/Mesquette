#if os(macOS)
import HybridMetal
import XCTest
import AppKit
import CoreImage
import SceneKit
import Metal
import MetalKit
import MLX
import MLX3DRuntime
import struct MLX3DRuntime.Mesh
import FLiToRuntime
@testable import Mesquette

@MainActor
final class FLiToStudioTests: XCTestCase {
    #if HYBRID_ANIMATION
    func testFlightBenchmark() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let jet = env["FLITO_IMAGE"], let city = env["FLITO_CITY"] else {
            throw XCTSkip("Set FLITO_IMAGE and FLITO_CITY to run the optional flight benchmark.")
        }
        let model = AppModel()
        let studio = FLiToStudio()
        studio.select(.flito, appModel: model)
        for path in [jet, city] {
            studio.photo = try XCTUnwrap(NSImage(contentsOfFile: path))
            studio.generate(appModel: model)
            let job = try XCTUnwrap(studio.job)
            await job.value
            XCTAssertNil(studio.failure)
            if studio.failure != nil { return }
        }
        var scene = try XCTUnwrap(studio.result)
        scene.objects[0].position = [2,-0.93,0.93]
        scene.objects[1].position = [-2,0,-1.9]
        scene.objects[1].scale = 3.5
        for p: SIMD3<Float> in [[1,-2.12,2.12],[2.65,1.42,1.2],[0.3,0.98,2.55]] {
            scene.objects.append(.init(id: UUID(), source: scene.objects[0].source, position: p))
        }
        // Optional original Aether districts and interceptor. Reuse the central city twice.
        if let folder = env["FLITO_DISTRICTS"] {
            let extras: [(String, Float, SIMD3<Float>)] = [
                ("r33",1.45,[-1.7,2.65,2.95]), ("r2",2.4,[-2.9,5.2,-2.75]),
                ("r24",2.45,[-3,-5.35,-2.73]), ("r13",2.1,[0.85,-5.2,-3.1]), ("r1",2.25,[1,5.25,-2.96])
            ]
            for (name, scale, position) in extras {
                studio.clearPreview()
                studio.photo = try XCTUnwrap(NSImage(contentsOfFile: "\(folder)/\(name).png"))
                studio.generate(appModel: model)
                let job = try XCTUnwrap(studio.job)
                await job.value
                let object = try XCTUnwrap(studio.result?.objects.first)
                scene.objects.append(.init(id: object.id, source: object.source, position: position, scale: scale))
            }
            for y: Float in [-3.5,3.5] {
                scene.objects.append(.init(id: UUID(), source: scene.objects[1].source, position: [-7.9,y,-1.9], scale: 3.5))
            }
        }
        let startTime = CACurrentMediaTime()
        try await studio.arrange(scene)
        print("FLIGHT prepare seconds=\(CACurrentMediaTime()-startTime)")
        scene = try XCTUnwrap(studio.result)
        let renderer = try XCTUnwrap(studio.renderer)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: 1600, height: 1377, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
        let server = StudioMCPServer()
        server.splats = studio
        let aircraft = scene.objects[0]
        let request = try JSONSerialization.data(withJSONObject: [
            "jsonrpc":"2.0", "id":1, "method":"tools/call",
            "params":["name":"placeEntity","arguments":["id":aircraft.id.uuidString, "position":[3.25,-0.93,0.93]]]
        ] as [String:Any])
        let editStart = CACurrentMediaTime()
        let (_, reply) = await server.rpc(request)
        print("FLIGHT placement ms=\((CACurrentMediaTime()-editStart)*1000)")
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? StudioMCPServer.JSON)
        let result = try XCTUnwrap(response["result"] as? StudioMCPServer.JSON)
        XCTAssertNil(result["isError"])
        scene = try XCTUnwrap(studio.result)
        XCTAssertEqual(scene.objects[0].position, [3.25,-0.93,0.93])
        XCTAssertTrue(renderer === studio.renderer)
        let framing = studio.framing(renderer, [])
        for (moving, optimized) in [(false,false),(true,false),(true,true)] {
            var times: [Double] = []
            for frame in 0..<33 {
                var poses: [UUID: StudioAnimation.Pose] = [:]
                if moving {
                    for i in [0,2,3,4,5] where i < scene.objects.count {
                        let phase = Float(frame)*0.04 - Float(i)*0.52
                        var pose = StudioAnimation.Pose()
                        pose.offset = SIMD3(0.45,-0.7,0.22)*sin(phase)
                        pose.rotation = simd_quatf(angle: 0.34*sin(phase), axis: simd_normalize([1,-1.36,-0.96]))
                        poses[scene.objects[i].id] = pose
                    }
                }
                let command = try renderer.frame(texture: target, yaw: -.pi/30, pitch: 8 * .pi/180, zoom: 1.55,
                    skybox: true, waterLevel: 0.03, surface: .water, lightStrength: 0.46,
                    time: Float(frame)/30, hour: 17.3, interactive: true, transforms: scene.transforms(poses),
                    framingBounds: framing, animated: optimized)
                let elapsed: Double = try await withCheckedThrowingContinuation { continuation in
                    command.addCompletedHandler { buffer in
                        if let error = buffer.error { continuation.resume(throwing: error) }
                        else { continuation.resume(returning: (buffer.gpuEndTime-buffer.gpuStartTime)*1000) }
                    }
                    command.commit()
                }
                if frame >= 3 { times.append(elapsed) }
            }
            if moving {
                let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
                let image = try XCTUnwrap(CIImage(mtlTexture: target, options: [.colorSpace:color]))
                let png = try XCTUnwrap(CIContext().pngRepresentation(of: image.oriented(.downMirrored), format: .RGBA8, colorSpace: color))
                let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
                attachment.name = optimized ? "playback.png" : "full.png"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            times.sort()
            print("FLIGHT \(scene.count) moving=\(moving) optimized=\(optimized) GPU ms mean=\(times.reduce(0, +) / Double(times.count)) median=\(times[15]) p95=\(times[28])")
        }
    }
    #endif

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

    private func pixels(_ renderer: GaussianRenderer, yaw: Float = 0, pitch: Float = 0, skybox: Bool = false,
                        surface: FLiToStudio.Surface = .water, strength: Float = 0.75,
                        settings: GaussianEnvironment = .init(),
                        time: Float = 0, hour: Float = 18, interactive: Bool = false,
                        scene: [GaussianRenderer.Mesh] = []) async throws -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: 129, height: 129, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
        let frame = try renderer.frame(texture: target, yaw: yaw, pitch: pitch, skybox: skybox,
                                       surface: surface, lightStrength: strength, settings: settings,
                                       time: time, hour: hour, interactive: interactive, scene: scene)
        frame.commit()
        await frame.completed()
        if let error = frame.error { throw error }
        var result = [UInt8](repeating: 0, count: 129 * 129 * 4)
        target.getBytes(&result, bytesPerRow: 129 * 4, from: MTLRegionMake2D(0, 0, 129, 129), mipmapLevel: 0)
        return result
    }

    #if MLX_PBR && HYBRID_LOD
    func testTrellisOpaquePixelsInBlendMaterialKeepNearestSurface() async throws {
        let renderer = try await GaussianRenderer.empty()
        // Front red triangle is submitted first. The rear green triangle must stay hidden.
        let source = Mesh(
            positions: [-1,-0.2,-1, 1,-0.2,-1, 0,-0.2,1, -1,0.2,-1, 1,0.2,-1, 0,0.2,1],
            faces: [0,1,2, 3,4,5], vertexColors: [1,0,0, 1,0,0, 1,0,0, 0,1,0, 0,1,0, 0,1,0],
            pbr: MeshPBR(materials: [.init(alphaMode: .blend)], opacity: Array(repeating: 1, count: 6)))
        let result = try GenerationSessionStore.prepareTrellisMesh(source)
        let triangles = try XCTUnwrap(result.materialMesh?.triangles)
        let geometry = try XCTUnwrap(SceneKitStudio.makeGeometry(from: result.preview, shadingMode: .flat))
        geometry.preparedTriangles = triangles
        let mesh = try XCTUnwrap(GaussianRenderer.Mesh(id: UUID(), node: SCNNode(geometry: geometry)))
        let front = try await pixels(renderer, scene: [mesh])
        let rear = try await pixels(renderer, yaw: .pi, scene: [mesh])
        let i = (64 * 129 + 64) * 4
        XCTAssertGreaterThan(front[i+2], front[i+1])
        XCTAssertGreaterThan(rear[i+1], rear[i+2])
    }

    func testCombinedMaterialResponse() async throws {
        let renderer = try await GaussianRenderer.empty()
        func render(_ material: PBRMaterial, interactive: Bool = false) async throws -> [UInt8] {
            let source = Mesh(
                positions: [-1,0,-1, 1,0,-1, 0,0,1], faces: [0,1,2],
                vertexColors: Array(repeating: 0.6, count: 9),
                pbr: MeshPBR(materials: [material], metallic: [1,1,1], roughness: [1,1,1])
            )
            let result = try GenerationSessionStore.prepareTrellisMesh(source)
            let geometry = try XCTUnwrap(SceneKitStudio.makeGeometry(from: result.preview, shadingMode: .flat))
            geometry.preparedTriangles = try XCTUnwrap(result.materialMesh?.triangles)
            let mesh = try XCTUnwrap(GaussianRenderer.Mesh(id: UUID(), node: SCNNode(geometry: geometry)))
            let bgra = try await pixels(renderer, interactive: interactive, scene: [mesh])
            let center = (64 * 129 + 64) * 4
            return Array(bgra[center..<(center + 3)])
        }
        let matte = try await render(.init(metallicFactor: 0, roughnessFactor: 0.85))
        let metal = try await render(.init(metallicFactor: 1, roughnessFactor: 0.85))
        let polished = try await render(.init(metallicFactor: 1, roughnessFactor: 0.1))
        XCTAssertNotEqual(matte, metal)
        XCTAssertNotEqual(metal, polished)
        let glow = PBRMaterial(baseColorFactor: .zero, emissiveFactor: [1,0,0])
        let capture = try await render(glow)
        let viewport = try await render(glow, interactive: true)
        XCTAssertGreaterThan(capture[2], capture[0])
        XCTAssertEqual(capture, viewport)
    }
    #endif

    func testMeshAndSplatOcclusionReversesOnOrbit() async throws {
        let positions: [Float] = [-1,-1,0, 1,-1,0, 0,1,0]
        let vertices = SCNGeometrySource(data: positions.withUnsafeBytes { Data($0) },
            semantic: .vertex, vectorCount: 3, usesFloatComponents: true, componentsPerVector: 3,
            bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let face = SCNGeometryElement(indices: [Int32(0),1,2], primitiveType: .triangles)
        let node = SCNNode(geometry: SCNGeometry(sources: [vertices], elements: [face]))
        node.simdPosition = [0,0,0.5]
        let mesh = try XCTUnwrap(GaussianRenderer.Mesh(id: UUID(), node: node))
        XCTAssertEqual(mesh.anchor, [0.5,0,0])
        let empty = try await GaussianRenderer.empty()
        let plain = try await pixels(empty, scene: [mesh])
        let i = (64 * 129 + 64) * 4
        XCTAssertGreaterThan(plain[i], 30)
        let data = try FLiToGaussianArrays(xyz: [0,0,0], scaling: [0.25,0.25,0.25],
            quaternion: [1,0,0,0], opacity: [1], rgbSH: [2,-2,-2], shDegree: 0)
        let renderer = try await GaussianRenderer.prepare(data)
        let front = try await pixels(renderer, scene: [mesh])
        let back = try await pixels(renderer, yaw: .pi, scene: [mesh])
        XCTAssertEqual(front[i], plain[i])
        XCTAssertLessThan(back[i], 10)
        XCTAssertGreaterThan(back[i+2], 240)
        let sky = try await pixels(renderer, skybox: true, interactive: true, scene: [mesh])
        XCTAssertNotEqual(sky[0], front[0])
        // Symmetric bounds stay fixed as the mesh crosses the splat. Only the transform changes.
        let fixed = try FLiToGaussianArrays(xyz: [0,0,0, -1,0,0, 1,0,0],
            scaling: [Float](repeating: 0.25, count: 9), quaternion: [1,0,0,0, 1,0,0,0, 1,0,0,0],
            opacity: [1,0,0], rgbSH: [2,-2,-2, 0,0,0, 0,0,0], shDegree: 0)
        let cached = try await GaussianRenderer.prepare(fixed)
        let before = try await pixels(cached, skybox: true, interactive: true, scene: [mesh])
        node.simdPosition.z = -0.5
        let moved = try XCTUnwrap(GaussianRenderer.Mesh(id: mesh.id, node: node))
        let after = try await pixels(cached, skybox: true, interactive: true, scene: [moved])
        XCTAssertGreaterThan(Int(before[i]), Int(after[i]) + 20)

        // Exercise the live coordinator-to-canvas path with a partially occluded splat.
        let coordinator = Mac3DPreviewView.Coordinator()
        let view = SCNView()
        let scene = SCNScene()
        view.scene = scene
        coordinator.scnView = view
        node.simdPosition = [0.55,0,0.5]
        scene.rootNode.addChildNode(node)
        coordinator.addedNodes[mesh.id] = node
        let studio = FLiToStudio()
        studio.combinedView = true
        studio.meshCoordinator = coordinator
        studio.skybox = true
        studio.environment.world = .space
        let canvas = GaussianViewport.Canvas(frame: NSRect(x: 0, y: 0, width: 320, height: 320),
                                              device: renderer.device)
        canvas.isPaused = true
        canvas.renderer = renderer
        canvas.applyEnvironment(studio)
        let encoded = try await canvas.screenshot(angle: (0, 0))
        let png = try XCTUnwrap(Data(base64Encoded: encoded))
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        let center = try XCTUnwrap(image.colorAt(x: 384, y: 384)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(center.greenComponent, 0.1)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "Combined Metal viewport"
        attachment.lifetime = .keepAlways
        add(attachment)
        withExtendedLifetime(view) {}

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

    func testHarborClockPausesAndWrapsAtMidnight() {
        let studio = FLiToStudio()
        studio.skybox = true
        studio.dayCycle = true
        studio.updateCycle(playing: true, at: 10)
        XCTAssertEqual(studio.currentHour(at: 40), 0)
        studio.updateCycle(playing: false, at: 45)
        XCTAssertEqual(studio.currentHour(at: 99), 1)
        studio.updateCycle(playing: true, at: 100)
        XCTAssertEqual(studio.currentHour(at: 105), 2)
        studio.setHour(6.5)
        XCTAssertFalse(studio.dayCycle)
        XCTAssertEqual(studio.currentHour(at: 200), 6.5)
    }

    func testHarborLightingChangesSkyAndWaterWithoutRebuildingSplats() async throws {
        let data = try FLiToGaussianArrays(xyz: [0,0,-1, 0,0,1],
            scaling: [Float](repeating: 0.02, count: 6), quaternion: [1,0,0,0, 1,0,0,0],
            opacity: [0,0], rgbSH: [Float](repeating: 0, count: 6), shDegree: 0)
        let renderer = try await GaussianRenderer.prepare(data)
        let night = try await pixels(renderer, skybox: true, hour: 0, interactive: true)
        let noon = try await pixels(renderer, skybox: true, hour: 12, interactive: true)
        let dawn = try await pixels(renderer, skybox: true, hour: 6, interactive: true)
        let sunset = try await pixels(renderer, skybox: true, hour: 18, interactive: true)
        let east = try await pixels(renderer, yaw: .pi, skybox: true, hour: 6, interactive: true)
        let west = (62 * 129 + 105) * 4 + 1
        XCTAssertGreaterThan(sunset[west], dawn[west])
        XCTAssertGreaterThan(east[west], dawn[west])
        XCTAssertGreaterThan(noon[0], night[0])
        XCTAssertGreaterThan(noon[124 * 129 * 4], night[124 * 129 * 4])
        let plain = try await pixels(renderer)
        let plainNight = try await pixels(renderer, hour: 0)
        XCTAssertEqual(plain, plainNight)
    }

    func testFloorlessEnvironmentsAndOrbit() async throws {
        let data = try FLiToGaussianArrays(xyz: [0,0,-1, 0,0,1],
            scaling: [Float](repeating: 0.02, count: 6), quaternion: [1,0,0,0, 1,0,0,0],
            opacity: [0,0], rgbSH: [Float](repeating: 0, count: 6), shDegree: 0)
        let renderer = try await GaussianRenderer.prepare(data)
        // At this pitch the eye is below both planes, but bottom rays still point down.
        let sky = try await pixels(renderer, pitch: -0.41, skybox: true, surface: .sky)
        for surface in [FLiToStudio.Surface.ground, .water] {
            let below = try await pixels(renderer, pitch: -0.41, skybox: true, surface: surface)
            XCTAssertTrue(below == sky, "A plane behind the eye should leave the sky visible")
        }
        var env = GaussianEnvironment()
        env.world = .space
        let front = try await pixels(renderer, skybox: true, settings: env, interactive: true)
        let later = try await pixels(renderer, skybox: true, settings: env, time: 1, interactive: true)
        XCTAssertTrue(front == later, "Space should have no animated water")
        let back = try await pixels(renderer, yaw: .pi, skybox: true, settings: env, interactive: true)
        XCTAssertTrue(front != back)
        let wrap = try await pixels(renderer, yaw: 2 * .pi, skybox: true, settings: env, interactive: true)
        let difference = zip(front, wrap).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        XCTAssertLessThan(difference, front.count)
        env.planet = false
        let stars = try await pixels(renderer, skybox: true, settings: env, interactive: true)
        XCTAssertTrue(front != stars)
        env.world = .void
        let black = try await pixels(renderer, skybox: true, settings: env)
        XCTAssertTrue(black.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 })
        env.world = .studio
        let studio = try await pixels(renderer, skybox: true, settings: env)
        XCTAssertNotEqual(studio[0], studio[(64 * 129 + 64) * 4])
    }

    func testDrySurfaceLightingAndProjectedShadow() async throws {
        let data = try FLiToGaussianArrays(xyz: [0,0,-1, 0,0,1, 0,0,0],
            scaling: [0.01,0.01,0.01, 0.01,0.01,0.01, 0.01,0.16,0.16],
            quaternion: [1,0,0,0, 1,0,0,0, 1,0,0,0],
            opacity: [0,0,1], rgbSH: [Float](repeating: 0, count: 9), shDegree: 0)
        let renderer = try await GaussianRenderer.prepare(data)
        let dawn = try await pixels(renderer, skybox: true, surface: .ground, hour: 6, interactive: true)
        let dusk = try await pixels(renderer, skybox: true, surface: .ground, hour: 18, interactive: true)
        let center = (64 * 129 + 64) * 4 + 2
        XCTAssertGreaterThan(Int(dawn[center]) - Int(dusk[center]), 50)
        let lit = try await pixels(renderer, skybox: true, surface: .ground, hour: 12, interactive: true)
        let unlit = try await pixels(renderer, skybox: true, surface: .ground, strength: 0, hour: 12, interactive: true)
        // Noon projects the center to (-0.21, -0.72, -1) in the Z-up scene.
        let shadow = (115 * 129 + 28) * 4 + 2
        // The half-resolution shadow center can land between pixels.
        let attenuation = (112...118).map { y -> Int in
            let index = (y * 129 + 28) * 4 + 2
            return Int(unlit[index]) - Int(lit[index])
        }
        XCTAssertGreaterThan(attenuation.max() ?? 0, 10)
        for surface in [FLiToStudio.Surface.grass, .sand, .sky] {
            let first = try await pixels(renderer, skybox: true, surface: surface, interactive: true)
            let next = try await pixels(renderer, skybox: true, surface: surface, time: 1, interactive: true)
            XCTAssertEqual(first, next)
            XCTAssertNotEqual(first[shadow], dusk[shadow])
        }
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

    #if HYBRID_ANIMATION
    func testCombinedMeshRigPlayback() async throws {
        let server = StudioMCPServer()
        let studio = FLiToStudio()
        let coordinator = Mac3DPreviewView.Coordinator()
        let view = SCNView()
        let scene = SCNScene()
        view.scene = scene
        coordinator.scnView = view
        server.coordinator = coordinator
        studio.meshCoordinator = coordinator
        server.splats = studio
        server.allowScreenshots = true
        let renderer = try await GaussianRenderer.empty()
        studio.emptyRenderer = renderer
        let canvas = GaussianViewport.Canvas(frame: NSRect(x: 0, y: 0, width: 320, height: 320), device: renderer.device)
        canvas.isPaused = true
        canvas.renderer = renderer
        studio.canvas = canvas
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
        try await call("setCombinedView", ["enabled": true])
        canvas.applyEnvironment(studio)
        let free = GenerationRecord(prompt: "arm")
        let pinned = GenerationRecord(prompt: "fixture", pinID: UUID())
        coordinator.pending = Mac3DPreviewView(records: [free, pinned], isLocked: false, dragVertical: false, resetTrigger: 0)
        let positions: [Float] = [-1,-1,0, 1,-1,0, 0,1,0]
        let vertices = SCNGeometrySource(data: positions.withUnsafeBytes { Data($0) },
            semantic: .vertex, vectorCount: 3, usesFloatComponents: true, componentsPerVector: 3,
            bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let face = SCNGeometryElement(indices: [Int32(0),1,2], primitiveType: .triangles)
        let geometry = SCNGeometry(sources: [vertices], elements: [face])
        for record in [free, pinned] {
            let node = SCNNode(geometry: geometry)
            node.simdPosition.x = record.id == free.id ? 1 : -1
            scene.rootNode.addChildNode(node)
            coordinator.addedNodes[record.id] = node
        }
        let axis: JSON = ["motion":"rotation","axis":[1,0,0],"min":0,"max":1.6]
        let arm: JSON = ["id":"arm","asset":"part","joint":["pivot":[0,0,0],"axes":[axis]],
                         "rest":["translation":[0,1,0],"rotation":[0,0,0,1],"scale":1]]
        let definition = ["nodes":[arm]]
        let initial = try await call("takeScreenshot")
        try await call("applyRig", ["definition":definition,"bindings":["arm":free.id.uuidString]])
        let keys: [JSON] = [["time":0,"pose":["joints":["arm":[0]]]],
                            ["time":1,"pose":["joints":["arm":[1.5]]]]]
        try await call("applyRigClip", ["clip":["keys":keys,"loop":true]])
        try await call("seekAnimation", ["time":0.8])
        let moved = try await call("takeScreenshot")
        XCTAssertNotEqual(initial["data"] as? String, moved["data"] as? String)
        XCTAssertEqual(coordinator.addedNodes[free.id]?.simdPosition, SIMD3<Float>(1,0,0))
        try await call("applyRig", ["definition":definition,"bindings":["arm":pinned.id.uuidString]], fails: true)
        XCTAssertNotNil(studio.animation?.rig?.player)
        try await call("removeRig")
        let restored = try await call("takeScreenshot")
        XCTAssertEqual(initial["data"] as? String, restored["data"] as? String)
        let source = try FLiToGaussianArrays(xyz: [0,0,0], scaling: [1,1,1],
            quaternion: [1,0,0,0], opacity: [1], rgbSH: [0,0,0], shDegree: 0)
        let id = UUID()
        studio.result = SplatPreview(objects: [.init(id: id, source: source)])
        let child: JSON = ["id":"tip","asset":"splat","parent":"arm"]
        try await call("applyRig", ["definition":["nodes":[arm,child]],
                                    "bindings":["arm":free.id.uuidString,"tip":id.uuidString]])
        try await call("setJoint", ["node":"arm","values":[0.6]])
        XCTAssertEqual(try studio.animation?.sample(0).count, 2)
        coordinator.addedNodes[free.id]?.isHidden = true
        try await call("getRig")
        XCTAssertNil(studio.animation)
    }
    #endif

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
        try await call("setCombinedView", ["enabled": 1], fails: true)
        try await call("setCombinedView", ["enabled": true])
        XCTAssertTrue(studio.combinedView)
        let combined = try await call("getScene")
        XCTAssertTrue((combined["text"] as? String)?.contains("combined") == true)
        try await call("setCombinedView", ["enabled": false])
        XCTAssertTrue(studio.isSelected)
        try await call("getScene")
        try await call("frameScene", fails: true)
        XCTAssertEqual(studio.surface, .ground)
        try await call("setGaussianEnvironment", ["surface": "sand", "timeOfDay": 10, "lightStrength": 0.5])
        XCTAssertTrue(studio.skybox)
        XCTAssertEqual(studio.surface, .sand)
        XCTAssertEqual(studio.lightStrength, 0.5)
        try await call("setGaussianEnvironment", ["surface": "bogus"], fails: true)
        try await call("setGaussianEnvironment", ["surface": "grass", "lightStrength": true], fails: true)
        try await call("setGaussianEnvironment", ["surface": "grass", "waterLevel": 1], fails: true)
        XCTAssertEqual(studio.surface, .sand)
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
        let orbit: JSON = ["yaw": 0, "pitch": 0, "zoom": 1]
        for invalid in [true, -1, 24, "noon"] as [Any] {
            var args = orbit
            args["timeOfDay"] = invalid
            args["skybox"] = false
            try await call("orbitGaussianCamera", args, fails: true)
            XCTAssertTrue(studio.skybox)
        }
        try await call("orbitGaussianCamera", ["yaw": 0, "pitch": 0, "zoom": 1, "dayCycle": 1], fails: true)
        try await call("orbitGaussianCamera", ["yaw": 0, "pitch": 0, "zoom": 1, "dayCycle": true])
        XCTAssertTrue(studio.dayCycle)
        try await call("orbitGaussianCamera", ["yaw": 0, "pitch": 0, "zoom": 1, "timeOfDay": 6.5])
        let read = try await call("getScene")
        let state = try XCTUnwrap(read["text"] as? String)
        let values = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(state.utf8)) as? JSON)
        XCTAssertEqual(values["timeOfDay"] as? Double, 6.5)
        XCTAssertEqual(values["dayCycle"] as? Bool, false)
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
        let originalSize = canvas.drawableSize
        canvas.drawableSize = CGSize(width: 321, height: 199)
        try await call("setSceneEffects", ["haze":0.2])
        let haze = try await call("takeScreenshot")
        try await call("setSceneEffects", ["clouds":0.8,"fog":0.5])
        let volume = try await call("takeScreenshot")
        XCTAssertNotEqual(haze["data"] as? String, volume["data"] as? String)
        canvas.drawableSize = originalSize
        _ = try await call("takeScreenshot")
        canvas.drawableSize = CGSize(width: 321, height: 199)
        try await call("setSceneEffects", ["clouds":0,"fog":0])
        let restored = try await call("takeScreenshot")
        XCTAssertEqual(haze["data"] as? String, restored["data"] as? String)
        canvas.drawableSize = originalSize
        let trail: JSON = ["kind":"contrail","entityId":id.uuidString,"origin":[0,0,0],
                           "color":[1,1,1],"velocity":[0,0.002,0],"size":0.001,"lifetime":1,"spread":0.001,"rate":32]
        var sparks = trail
        sparks["kind"] = "particles"
        try await call("setSceneEffects", ["fog":0.4,"haze":0.3,"clouds":0.6,"rain":0.1,
                                           "snow":0.1,"lightning":0.5,"emitters":[trail,sparks]])
        let storm = try await call("takeScreenshot")
        XCTAssertNotEqual(storm["data"] as? String, encoded)
        #if HYBRID_ANIMATION
        try await call("setAfterburners", ["id":id.uuidString, "nozzles":[[0,0,0]], "plume":[0,0.006,0]])
        let translation: JSON = ["entityId":id.uuidString, "type":"translation",
            "keyframes":[["time":0,"value":[0,0,0]],["time":1,"value":[0,0.004,0]]]]
        try await call("applyAnimation", ["name":"Motion", "duration":1, "loop":false, "tracks":[translation],
            "camera":[["time":0,"value":[0,0,1]],["time":1,"value":[60,10,2]]]])
        try await call("seekAnimation", ["time":0])
        let first = try await call("takeScreenshot")
        try await call("seekAnimation", ["time":1])
        let second = try await call("takeScreenshot")
        XCTAssertNotEqual(first["data"] as? String, second["data"] as? String)
        try await call("seekAnimation", ["time":0])
        let repeatFrame = try await call("takeScreenshot")
        XCTAssertEqual(first["data"] as? String, repeatFrame["data"] as? String)
        try await call("removeAnimation")
        try await call("setAfterburners", ["id":id.uuidString, "nozzles":[], "plume":[0,0,0]])
        try await call("setSceneEffects", ["fog":0,"haze":0,"clouds":0,"rain":0,"snow":0,"lightning":0,"emitters":[]])
        let slide: JSON = ["motion":"translation","axis":[0,1,0],"min":0,"max":0.01]
        let node: JSON = ["id":"part","asset":"source","joint":["pivot":[0,0,0],"axes":[slide]]]
        try await call("applyRig", ["definition":["nodes":[node]],"bindings":["part":id.uuidString]])
        let restShot = try await call("takeScreenshot")
        try await call("setJoint", ["node":"part","values":[0.004]])
        let movedShot = try await call("takeScreenshot")
        XCTAssertNotEqual(restShot["data"] as? String, movedShot["data"] as? String)
        try await call("removeRig")
        let releasedShot = try await call("takeScreenshot")
        XCTAssertEqual(restShot["data"] as? String, releasedShot["data"] as? String)
        #endif
        try await call("setSceneEffects", ["fog":0,"haze":0,"clouds":0,"rain":0,"snow":0,"lightning":0,"emitters":[]])
        XCTAssertNotNil(NSImage(data: try XCTUnwrap(Data(base64Encoded: encoded))))
        canvas.orbit(yaw: 33, pitch: 11, zoom: 2)
        let camera = canvas.camera
        let space = try await call("setGaussianEnvironment", [
            "environment": "space", "surface": "none", "starDensity": 0.85, "nebulaColor": "#542B88",
            "planet": true, "planetRadius": 0.35, "sunIntensity": 1.4, "ambientLight": 0.15
        ])
        let text = try XCTUnwrap(space["text"] as? String)
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON)
        XCTAssertEqual(output["surface"] as? String, "none")
        XCTAssertEqual(output["nebulaColor"] as? String, "#542B88")
        XCTAssertEqual(canvas.environment.world, .space)
        XCTAssertEqual(canvas.environment.planetRadius, 0.35)
        let previous = studio.environment
        for invalid in [["environment": "space", "surface": "water"], ["nebulaColor": "#123"],
                        ["environment": "studio", "planetRadius": 1], ["planet": 1]] as [JSON] {
            try await call("setGaussianEnvironment", invalid, fails: true)
            XCTAssertEqual(studio.environment, previous)
        }
        try await call("setGaussianEnvironment", ["environment": "earth"])
        XCTAssertEqual(canvas.surface, .sand)
        XCTAssertEqual(canvas.camera, camera)
        try await call("setGaussianEnvironment", ["surface": "water", "waterLevel": 0.25])
        XCTAssertEqual(canvas.camera, camera)
        XCTAssertEqual(canvas.waterLevel, 0.25)
        XCTAssertEqual(canvas.surface, .water)
        try await call("setGaussianEnvironment", ["surface": "grass"])
        XCTAssertEqual(canvas.surface, .grass)
        XCTAssertEqual(studio.result?.objects.first?.source, data)
        XCTAssertEqual(canvas.camera, camera)
        server.capturingSplats = true
        try await call("setGaussianEnvironment", ["surface": "sand"], fails: true)
        try await call("orbitGaussianCamera", ["yaw": 0, "pitch": 0, "zoom": 1, "skybox": false], fails: true)
        XCTAssertEqual(canvas.surface, .grass)
        XCTAssertTrue(studio.skybox)
        XCTAssertEqual(canvas.camera, camera)
        server.capturingSplats = false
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
        #if HYBRID_ANIMATION
        let uploaded = try XCTUnwrap(studio.renderer)
        #endif
        try await call("placeEntity", ["id": copy.uuidString, "position": [0,2,1]])
        try await call("scaleEntity", ["id": copy.uuidString, "scale": 2])
        let scene = try XCTUnwrap(studio.result)
        #if HYBRID_ANIMATION
        XCTAssertTrue(studio.renderer === uploaded)
        let bounds = studio.framing(uploaded, [])
        XCTAssertEqual(bounds.0, .zero)
        XCTAssertEqual(bounds.1, [0,2,1])
        let transforms = scene.transforms([:])
        XCTAssertEqual(transforms[1].translation, [0,2,1])
        XCTAssertEqual(transforms[1].scale, 2)
        let local = try await scene.combined(local: true)
        XCTAssertEqual(local.xyz, [0,0,0,0,0,0])
        #endif
        let arrays = try await scene.combined()
        XCTAssertEqual(arrays.xyz, [0,0,0, 0,2,1])
        XCTAssertEqual(arrays.scaling, data.scaling + data.scaling.map { $0 * 2 })
        XCTAssertEqual(arrays.rgbSH, data.rgbSH + data.rgbSH)
        XCTAssertEqual(arrays.quaternion, data.quaternion + data.quaternion)
        XCTAssertEqual(arrays.opacity, data.opacity + data.opacity)
        try await call("removeEntity", ["id": copy.uuidString])
        XCTAssertEqual(studio.result?.objects.map(\.id), [id])
        try await call("startEntityEdit", ["operation":"scaleEntity","id":id.uuidString], fails:true)
        try await call("startEntityEdit", ["operation":"duplicateEntity","id":id.uuidString])
        let edit = try XCTUnwrap(server.editJob)
        await edit.task.value
        let status = try await call("getEditStatus", ["jobId":edit.id.uuidString])
        XCTAssertTrue((status["text"] as? String)?.contains("completed") == true)
        XCTAssertEqual(studio.result?.objects.count, 2)
        try await call("getEditStatus", ["jobId":UUID().uuidString], fails:true)
        try await call("startEntityEdit", ["operation":"removeEntity","id":id.uuidString])
        let remove = try XCTUnwrap(server.editJob)
        await remove.task.value
        XCTAssertEqual(studio.result?.objects.count, 1)
        XCTAssertNotEqual(studio.result?.objects.first?.id, id)
        studio.select(model.generationModel, appModel: model)
        try await call("frameScene", fails: true)
        try await call("setGaussianEnvironment", ["surface": "sand"], fails: true)
        XCTAssertEqual(studio.surface, .grass)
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
        // GPU rgbSH uses Float16 (96 B/splat at degree 3 -> 480 MB for 5M splats),
        // so cap maxBuffer at 256 MiB to trigger the single-buffer limit.
        XCTAssertThrowsError(try check(5_000_000, buffer: 256 << 20))
        XCTAssertThrowsError(try check(5_000_000, export: true, available: 3 << 30))
        XCTAssertThrowsError(try check(Int.max))
    }

    #if HYBRID_ANIMATION
    func testPreparedCloudsMatchesCombinedRendering() async throws {
        let partA = try FLiToGaussianArrays(
            xyz: [0.2, -0.15, 0], scaling: [0.18, 0.2, 0.18], quaternion: [1, 0, 0, 0],
            opacity: [0.9], rgbSH: [2, -2, -2, 0.1, 0, 0, 0, 0.2, 0, -0.2, 0, 0], shDegree: 1
        )
        let partB = try FLiToGaussianArrays(
            xyz: [-0.2, 0.15, 0.05], scaling: [0.2, 0.18, 0.2], quaternion: [1, 0, 0, 0],
            opacity: [0.85], rgbSH: [-2, -2, 2, -0.1, 0.2, 0, 0, 0, 0.1, 0.15, 0, 0], shDegree: 1
        )
        let scene = SplatPreview(objects: [
            .init(id: UUID(), source: partA),
            .init(id: UUID(), source: partB),
        ])
        let (prepared, clouds) = try await scene.preparedClouds()
        XCTAssertEqual(clouds.count, 2)
        XCTAssertNotNil(prepared.objects[0].cloud)
        XCTAssertNotNil(prepared.objects[1].cloud)
        let multi = try await GaussianRenderer.prepare(clouds)
        let combinedArrays = try await scene.combined(local: true)
        let single = try await GaussianRenderer.prepare(combinedArrays)
        XCTAssertEqual(multi.minimum, single.minimum)
        XCTAssertEqual(multi.maximum, single.maximum)
        let multiPixels = try await pixels(multi)
        let singlePixels = try await pixels(single)
        XCTAssertEqual(multiPixels, singlePixels)
    }
    #endif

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
