#if os(macOS)
import XCTest
import HybridMetal
import FLiToRuntime
import MLX3DRuntime
import SceneKit
import Observation
import Network
@testable import Mesquette

@MainActor
final class StudioMCPTests: XCTestCase {
    typealias JSON = [String: Any]

    func testRendererQueriesAndGenerationControls() async throws {
        let server = StudioMCPServer()
        let model = AppModel()
        let initial = model.generationModel
        defer { model.generationModel = initial }
        let studio = FLiToStudio()
        server.appModel = model
        server.splats = studio
        let probe = ViewportRenderProbe()
        server.metalProbe = probe

        @discardableResult
        func call(_ name: String, _ args: JSON = [:], fails: Bool = false) async throws -> JSON {
            let params: JSON = ["name": name, "arguments": args]
            let request: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params]
            let (_, data) = await server.rpc(try JSONSerialization.data(withJSONObject: request))
            let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
            let result = try XCTUnwrap(reply["result"] as? JSON)
            XCTAssertEqual(result["isError"] as? Bool ?? false, fails, name)
            if fails { return [:] }
            let body = try XCTUnwrap((result["content"] as? [JSON])?.first?["text"] as? String)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? JSON)
        }

        let caps = try await call("getRendererCapabilities")
        XCTAssertEqual(caps["viewport"] as? String, "sceneKit")
        XCTAssertEqual((caps["permissions"] as? [String: Bool])?["image"], false)
        let idle = try await call("getRendererStats")
        XCTAssertTrue(idle["fps"] is NSNull)
        XCTAssertEqual(idle["meshCount"] as? Int, 0)
        try await call("selectGenerationModel", ["model": "shapE"], fails: true)
        server.allowGeneration = true
        try await call("selectGenerationModel", ["model": "shapE"])
        try await call("selectGenerationModel", ["model": "tripoSR"], fails: true)
        try await call("setGenerationSettings", ["removeBackground": true], fails: true)
        try await call("setGenerationSettings", ["steps": 48, "seed": 51, "guidanceScale": 7.5])
        XCTAssertEqual(model.numInferenceSteps, 48)
        XCTAssertEqual(model.guidanceScale, 7.5)
        for bad: JSON in [[:], ["steps": 7.5], ["steps": true], ["steps": 99, "seed": -1],
                          ["usesGPU": 1], ["queryBatchSize": 777], ["gridSize": 513], ["threshold": 20]] {
            try await call("setGenerationSettings", bad, fails: true)
        }
        XCTAssertEqual(model.numInferenceSteps, 48)
        XCTAssertEqual(model.seed, 51)
        server.allowImageGeneration = true
        try await call("setCombinedView", ["enabled": true])
        try await call("selectGenerationModel", ["model": "tripoSR"])
        XCTAssertEqual(model.inputMode, .image)
        try await call("setGenerationSettings", ["imageSide": 384, "threshold": 20, "gridSize": 128])
        XCTAssertEqual(model.tripoSettings.gridSize, 128)
        XCTAssertEqual(model.tripoSettings.imageSide, 384)
        studio.saving = true
        try await call("selectGenerationModel", ["model": "shapE"], fails: true)
        try await call("setGenerationSettings", ["threshold": 10], fails: true)
        studio.saving = false
        XCTAssertEqual(model.tripoSettings.threshold, 20)
        try await call("selectGenerationModel", ["model": "flito"], fails: !FLiToStudio.isAvailable)
        if FLiToStudio.isAvailable {
            try await call("setGenerationSettings", ["removeBackground": true])
            XCTAssertTrue(studio.cutout)
            try await call("setGenerationSettings", ["gridSize": 64], fails: true)
        }
        XCTAssertTrue(studio.combinedView)
        let aircraft = UUID()
        let cloud = try FLiToGaussianArrays(xyz: [0,0,0], scaling: [0.25,0.25,0.25],
            quaternion: [1,0,0,0], opacity: [1], rgbSH: [2,-2,-2], shDegree: 0)
        studio.result = SplatPreview(objects: [.init(id: aircraft, source: cloud)])
        try await call("setSceneEffects", ["rain":0.5])
        try await call("setSceneEffects", ["rain":0,"snow":1.1], fails:true)
        try await call("setSceneEffects", ["emitters":[["kind":"particles"]]], fails:true)
        XCTAssertEqual(studio.effects.rain, 0.5)
        try await call("setSceneEffects", ["rain":0])
        var effect: JSON = ["id": aircraft.uuidString, "nozzles": [[0,0,0]], "plume": [0,1,0]]
        try await call("setAfterburners", effect)
        XCTAssertEqual(studio.result?.objects.first?.plume, SIMD3<Float>(0,1,0))
        #if HYBRID_ANIMATION
        let move: JSON = ["entityId": aircraft.uuidString, "type":"translation",
                          "keyframes":[["time":0,"value":[0,0,0]],["time":2,"value":[2,0,0]]]]
        let fire: JSON = ["entityId": aircraft.uuidString, "type":"effect", "preset":"afterburner",
                          "keyframes":[["time":0,"value":[0]],["time":2,"value":[1]]]]
        var clip: JSON = ["name":"Flyover", "duration":2, "loop":true, "tracks":[move, fire]]
        try await call("applyAnimation", clip)
        try await call("seekAnimation", ["time":1])
        var clock = try XCTUnwrap(studio.animation)
        XCTAssertFalse(clock.playing)
        let pose = try XCTUnwrap(clock.sample(clock.time(at: 10))[aircraft])
        XCTAssertEqual(pose.offset, [1,0,0])
        XCTAssertEqual(pose.intensity, 0.5)
        clock.play(at: 10)
        clock.setSpeed(2, at: 10.5)
        XCTAssertEqual(clock.time(at: 11), 0.5)
        try await call("pauseAnimation")
        try await call("setPlaybackSpeed", ["speed":2])
        try await call("seekAnimation", ["time":3], fails:true)
        try await call("setPlaybackSpeed", ["speed":true], fails:true)
        clip["tracks"] = [move,move]
        try await call("applyAnimation", clip, fails:true)
        XCTAssertEqual(studio.animation?.time(at: 10), 1)
        XCTAssertEqual(studio.result?.objects.first?.position, .zero)
        let status = try await call("listAnimations")
        XCTAssertEqual((status["animations"] as? [JSON])?.count, 1)
        try await call("removeAnimation")
        XCTAssertNil(studio.animation)
        let wing = UUID()
        studio.result?.objects.append(.init(id: wing, source: cloud))
        let link = ["child":wing.uuidString,"parent":aircraft.uuidString]
        clip["parents"] = [link]
        clip["tracks"] = [move]
        clip["camera"] = [["time":0,"value":[0,0,1]],["time":2,"value":[180,20,3]]]
        try await call("applyAnimation", clip)
        try await call("seekAnimation", ["time":1])
        XCTAssertEqual(studio.animation?.sample(1)[wing]?.offset, [1,0,0])
        XCTAssertEqual(studio.animation?.camera(at: 1), [90,10,2])
        clip["parents"] = [link,["child":aircraft.uuidString,"parent":wing.uuidString]]
        try await call("applyAnimation", clip, fails:true)
        XCTAssertEqual(studio.animation?.targets.count, 2)
        studio.result?.objects.removeLast()
        XCTAssertNil(studio.animation)
        clip["tracks"] = []
        clip["parents"] = []
        try await call("applyAnimation", clip)
        try await call("removeAnimation")
        #endif
        effect["plume"] = [0,0,0]
        try await call("setAfterburners", effect, fails: true)
        XCTAssertEqual(studio.result?.objects.first?.plume, SIMD3<Float>(0,1,0))
        effect["nozzles"] = []
        try await call("setAfterburners", effect)
        XCTAssertEqual(studio.result?.objects.first?.nozzles, [])
        let now = CACurrentMediaTime()
        probe.recordFrame(at: now - 0.02)
        probe.recordFrame(at: now)
        let stats = try await call("getRendererStats")
        XCTAssertEqual(stats["viewport"] as? String, "combined")
        XCTAssertEqual(try XCTUnwrap(stats["fps"] as? Double), 50, accuracy: 0.1)
        XCTAssertTrue(model.generationOrder.isEmpty)
        XCTAssertFalse(server.allowScreenshots)
    }

    func testLocalTransport() async throws {
        // A test listener must never overwrite a running studio's bookmarked token file.
        let suite = "StudioMCPTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = StudioMCPServer(tokenFile: StudioMCPTokenFile(defaults: defaults))
        defer { server.stop() }
        let ready = expectation(description: "Listener bound")
        server.start(port: .any)
        withObservationTracking {
            _ = server.port
            _ = server.failure
        } onChange: { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(server.port, server.failure ?? "No local port")
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/mcp"))
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func send(_ method: String, status: Int, notification: Bool = false, params: JSON? = nil) async throws -> JSON {
            var body: JSON = ["jsonrpc": "2.0", "method": method, "params": ["protocolVersion": "2025-06-18"]]
            if method == "tools/call" { body["params"] = params ?? ["name": "getScene"] }
            if !notification { body["id"] = 1 }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
            guard !data.isEmpty else { return [:] }
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
            return try XCTUnwrap(json["result"] as? JSON)
        }
        _ = try await send("initialize", status: 401)
        request.setValue("Bearer \(server.token)", forHTTPHeaderField: "Authorization")
        request.setValue("https://example.org", forHTTPHeaderField: "Origin")
        _ = try await send("initialize", status: 403)
        request.setValue(nil, forHTTPHeaderField: "Origin")
        let result = try await send("initialize", status: 200)
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        _ = try await send("notifications/initialized", status: 202, notification: true)
        let list = try await send("tools/list", status: 200)
        let tools = try XCTUnwrap(list["tools"] as? [JSON])
        let guide = try XCTUnwrap(Bundle(for: StudioMCPTests.self).url(forResource: "MCP", withExtension: "md"))
        let rows = try String(contentsOf: guide, encoding: .utf8).components(separatedBy: .newlines)
        for tool in tools {
            let name = try XCTUnwrap(tool["name"] as? String)
            XCTAssertTrue(rows.contains { $0.hasPrefix("| `\(name)` |") }, "Missing tool in docs/MCP.md: \(name)")
        }
        let environment = try XCTUnwrap(tools.first { $0["name"] as? String == "setGaussianEnvironment" })
        let schema = try XCTUnwrap(environment["inputSchema"] as? JSON)
        let fields = try XCTUnwrap(schema["properties"] as? JSON)
        let settings = rows.drop { $0 != "### Environment presets" }.prefix { !$0.hasPrefix("**Example") }
        let names = settings.filter { $0.hasPrefix("| `") }.compactMap { $0.split(separator: "`").dropFirst().first }
        XCTAssertEqual(Set(names.map(String.init)), Set(fields.keys))
        let scene = SCNScene()
        let view = SCNView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
        view.scene = scene
        let coordinator = Mac3DPreviewView.Coordinator()
        coordinator.pending = Mac3DPreviewView(records: [], isLocked: false, dragVertical: false, resetTrigger: 0)
        coordinator.scnView = view
        server.coordinator = coordinator
        let resultScene = try await send("tools/call", status: 200)
        let content = try XCTUnwrap((resultScene["content"] as? [JSON])?.first)
        XCTAssertTrue((content["text"] as? String)?.contains("camera") == true)
        _ = try await send("tools/call", status: 400, notification: true)
        let app = AppModel()
        let vm = ContentViewModel()
        server.appModel = app
        server.viewModel = vm
        let upload: JSON = ["name": "generateFromImage", "arguments": [
            "model": "tripoSR", "imageBase64": String(repeating: "AAAA", count: 70000)
        ]]
        _ = try await send("tools/call", status: 400, params: upload)
        server.allowImageGeneration = true
        let submitted = try await send("tools/call", status: 200, params: upload)
        XCTAssertNil(submitted["isError"])
        await vm.generationTask?.value
        let id = try XCTUnwrap(app.generationOrder.last)
        guard case .failed(let reason) = app.generationDict[id]?.status else {
            return XCTFail("Invalid image must fail before model loading")
        }
        XCTAssertTrue(reason.contains("PNG"))
        server.allowScreenshots = true
        server.stop()
        XCTAssertFalse(server.allowImageGeneration)
        XCTAssertFalse(server.allowScreenshots)
        XCTAssertTrue(server.token.isEmpty)
        XCTAssertNil(server.port)
    }

    func testPlantedBoundsFollowScaleRotationAndReplacement() throws {
        let node = SCNNode(geometry: SCNBox(width: 2, height: 4, length: 6, chamferRadius: 0))
        SceneKitStudio.plant(node, x: 2, z: 1, scale: 0.5)
        func check(_ low: SIMD3<Float>, _ high: SIMD3<Float>) throws {
            let bounds = try XCTUnwrap(SceneKitStudio.worldExtents(of: [node]))
            XCTAssertLessThan(simd_distance(bounds.0, low), 0.0001)
            XCTAssertLessThan(simd_distance(bounds.1, high), 0.0001)
        }
        try check([1.5, 0, -0.5], [2.5, 2, 2.5])
        node.simdEulerAngles.x = -.pi / 2
        try check([1.5, -1.5, -1], [2.5, 1.5, 1])
        node.simdPosition.y = 1.5
        try check([1.5, 0, -1], [2.5, 3, 1])
        SceneKitStudio.replaceGeometry(node, with: SCNBox(width: 2, height: 2, length: 4, chamferRadius: 0))
        try check([1.5, 0.5, 0], [2.5, 2.5, 1])
        SceneKitStudio.applyTablePose(node, x: 0, y: 5, z: 0, scale: 2)
        try check([-2, 1, -2], [2, 9, 2])
    }

    func testNewSceneRequiresLocalConsent() async throws {
        let server = StudioMCPServer()
        let app = AppModel()
        let vm = ContentViewModel()
        let c = Mac3DPreviewView.Coordinator()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = SCNView(frame: window.contentLayoutRect)
        window.contentView = view
        view.scene = SCNScene()
        window.orderFront(nil)
        let record = GenerationRecord(prompt: "mountain")
        app.generationDict[record.id] = record
        app.generationOrder = [record.id]
        app.addPlacementPin(x: 1, z: 2)
        app.seed = 42
        c.scnView = view
        c.pending = Mac3DPreviewView(records: [record], isLocked: false, dragVertical: false, resetTrigger: 0)
        let node = SCNNode()
        view.scene?.rootNode.addChildNode(node)
        c.addedNodes[record.id] = node
        server.coordinator = c
        server.appModel = app
        server.viewModel = vm
        server.jobs[UUID()] = [record.id]
        let original = server.sceneID
        func request() async throws -> Bool {
            let body: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "createScene"]]
            let (_, data) = await server.rpc(try JSONSerialization.data(withJSONObject: body))
            let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
            return (reply["result"] as? JSON)?["isError"] as? Bool != true
        }
        app.isGenerating = true
        let busyAccepted = try await request()
        XCTAssertFalse(busyAccepted)
        app.isGenerating = false
        app.macStudios = [ObjectIdentifier(server), ObjectIdentifier(vm)]
        let multipleAccepted = try await request()
        XCTAssertFalse(multipleAccepted)
        app.macStudios.remove(ObjectIdentifier(vm))
        for response in [NSApplication.ModalResponse.alertSecondButtonReturn, .alertFirstButtonReturn, .alertThirdButtonReturn] {
            let accepted = try await request()
            XCTAssertTrue(accepted)
            let duplicateAccepted = try await request()
            XCTAssertFalse(duplicateAccepted)
            let deadline = ContinuousClock.now + .seconds(5)
            while window.attachedSheet == nil && ContinuousClock.now < deadline { await Task.yield() }
            let sheet = try XCTUnwrap(window.attachedSheet)
            window.endSheet(sheet, returnCode: response)
            while server.requestingScene && ContinuousClock.now < deadline { await Task.yield() }
            if response != .alertThirdButtonReturn {
                if response == .alertFirstButtonReturn {
                    // The synthetic node lacks mesh buffers, so saving must fail safely.
                    XCTAssertEqual(server.newSceneStatus, "failed")
                    let failure = try XCTUnwrap(window.attachedSheet)
                    window.endSheet(failure, returnCode: .OK)
                    while window.attachedSheet != nil && ContinuousClock.now < deadline { await Task.yield() }
                } else {
                    XCTAssertEqual(server.newSceneStatus, "cancelled")
                }
                XCTAssertEqual(server.sceneID, original)
                XCTAssertNotNil(node.parent)
                XCTAssertEqual(app.generationOrder, [record.id])
                XCTAssertEqual(app.placementPins.count, 1)
            }
        }
        XCTAssertEqual(server.newSceneStatus, "created")
        XCTAssertNotEqual(server.sceneID, original)
        XCTAssertNil(node.parent)
        XCTAssertNil(c.pending)
        XCTAssertTrue(c.addedNodes.isEmpty)
        XCTAssertTrue(app.generationDict.isEmpty)
        XCTAssertTrue(app.generationOrder.isEmpty)
        XCTAssertTrue(app.placementPins.isEmpty)
        XCTAssertTrue(server.jobs.isEmpty)
        XCTAssertEqual(app.seed, 42)
    }

    func testSceneCommands() async throws {
        let server = StudioMCPServer()
        let c = Mac3DPreviewView.Coordinator()
        let view = SCNView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
        let scene = SCNScene()
        SceneKitStudio.install(in: scene)
        view.scene = scene
        view.pointOfView = SceneKitStudio.cameraInScene(view)
        c.scnView = view
        server.coordinator = c
        let model = GenerationRecord(prompt: "private prompt")
        let pinned = GenerationRecord(prompt: "pinned", pinID: UUID())
        c.pending = Mac3DPreviewView(records: [model, pinned], isLocked: false, dragVertical: false, resetTrigger: 0)
        for record in [model, pinned] {
            let node = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
            SceneKitStudio.plant(node, x: 0, z: 0, scale: 1)
            scene.rootNode.addChildNode(node)
            c.addedNodes[record.id] = node
        }
        @discardableResult
        func call(_ name: String, _ args: JSON = [:], fails: Bool = false) async throws -> JSON {
            let params: JSON = ["name": name, "arguments": args]
            let body: JSON = ["jsonrpc": "2.0", "id": "test", "method": "tools/call", "params": params]
            let (_, data) = await server.rpc(try JSONSerialization.data(withJSONObject: body))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
            let result = try XCTUnwrap(json["result"] as? JSON)
            XCTAssertEqual(result["isError"] as? Bool ?? false, fails, name)
            return try XCTUnwrap((result["content"] as? [JSON])?.first)
        }
        XCTAssertTrue(c.acceptsViewportInput)
        view.isHidden = true
        XCTAssertFalse(c.acceptsViewportInput)
        view.isHidden = false
        let readResponse = try await call("getScene")
        let read = try XCTUnwrap(readResponse["text"] as? String)
        XCTAssertTrue(read.contains(model.id.uuidString))
        XCTAssertFalse(read.contains(model.prompt))
        let studio = FLiToStudio()
        server.splats = studio
        studio.meshCoordinator = c
        try await call("setCombinedView", ["enabled": true])
        try await call("setGaussianEnvironment", ["environment": "space"])
        XCTAssertEqual(studio.environment.world, .space)
        let liveStats = try await call("getRendererStats")
        let statsBody = try XCTUnwrap(liveStats["text"] as? String)
        let stats = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(statsBody.utf8)) as? JSON)
        XCTAssertEqual(stats["meshCount"] as? Int, 2)
        XCTAssertGreaterThan(try XCTUnwrap(stats["triangleCount"] as? Int), 0)
        let mixed = try await call("getScene")
        XCTAssertTrue((mixed["text"] as? String)?.contains(model.id.uuidString) == true)
        try await call("placeEntity", ["id": pinned.id.uuidString, "position": [1,2,3]], fails: true)
        try await call("placeEntity", ["id": model.id.uuidString, "position": [1,2,3]])
        XCTAssertEqual(c.addedNodes[model.id]?.simdPosition, SIMD3<Float>(2,3,1))
        try await call("placeEntity", ["id": model.id.uuidString, "position": [0,0,0]])
        try await call("setCombinedView", ["enabled": false])
        server.splats = nil
        let sizeResponse = try await call("getSceneSize")
        let size = try XCTUnwrap(sizeResponse["text"] as? String)
        XCTAssertTrue(size.contains("\"size\":[1,1,1]"))
        let id = model.id.uuidString
        try await call("placeEntity", ["id": pinned.id.uuidString, "position": [1,2,3]], fails: true)
        c.pending?.pins = [PlacementPin(x: 0, z: 0, recordID: model.id)]
        try await call("rotateOnXEntity", ["id": id, "degrees": 30], fails: true)
        c.pending?.pins = []
        try await call("placeEntity", ["id": id, "position": [true,2,3] as [Any]], fails: true)
        let node = try XCTUnwrap(c.addedNodes[model.id])
        XCTAssertEqual(node.simdPosition, .zero)
        try await call("placeEntity", ["id": id, "position": [1,2,3]])
        XCTAssertEqual(node.simdPosition, SIMD3(1,2,3))
        try await call("rotateOnXEntity", ["id": id, "degrees": 30])
        try await call("rotateOnYEntity", ["id": id, "degrees": 45])
        XCTAssertEqual(node.simdEulerAngles.x, .pi / 6, accuracy: 0.001)
        XCTAssertEqual(node.simdEulerAngles.y, .pi / 4, accuracy: 0.001)
        func payload(_ name: String, _ args: JSON = [:]) async throws -> JSON {
            let valueResponse = try await call(name, args)
            let value = try XCTUnwrap(valueResponse["text"] as? String)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(value.utf8)) as? JSON)
        }
        for tool in ["duplicateEntity", "removeEntity"] {
            try await call(tool, ["id": pinned.id.uuidString], fails: true)
        }
        try await call("scaleEntity", ["id": pinned.id.uuidString, "scale": 2], fails: true)
        try await call("scaleEntity", ["id": id, "scale": 0], fails: true)
        try await call("scaleEntity", ["id": id, "scale": 2])
        XCTAssertEqual(node.simdScale, SIMD3(repeating: 2))
        let copyResponse = try await payload("duplicateEntity", ["id": id])
        let copy = try XCTUnwrap(copyResponse["id"] as? String)
        XCTAssertNotEqual(copy, id)
        try await call("placeEntity", ["id": copy, "position": [5,0,0]])
        XCTAssertEqual(node.simdPosition, SIMD3(1,2,3))
        XCTAssertEqual(c.pending?.records.count, 2)
        let sceneResponse = try await payload("getScene")
        XCTAssertEqual((sceneResponse["entities"] as? [JSON])?.count, 3)
        try await call("removeEntity", ["id": copy])
        try await call("removeEntity", ["id": copy], fails: true)
        XCTAssertTrue(c.directorCopies.isEmpty)
        try await call("exportScene", ["format": "obj"], fails: true)
        server.allowExport = true
        try await call("exportEntity", ["format": "obj", "id": copy], fails: true)
        try await call("exportScene", ["format": "../bad"], fails: true)
        let vertices: [Float] = [0,0,0, 1,0,0, 0,1,0]
        let indices: [UInt32] = [0,1,2]
        let source = SCNGeometrySource(data: vertices.withUnsafeBytes { Data($0) }, semantic: .vertex,
                                       vectorCount: 3, usesFloatComponents: true, componentsPerVector: 3,
                                       bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let element = SCNGeometryElement(data: indices.withUnsafeBytes { Data($0) }, primitiveType: .triangles,
                                         primitiveCount: 1, bytesPerIndex: 4)
        for wrapper in c.addedNodes.values {
            SceneKitStudio.replaceGeometry(wrapper, with: SCNGeometry(sources: [source], elements: [element]))
        }
        // The same world transform must reach the MCP response and export.
        try await call("rotateOnYEntity", ["id": id, "degrees": 0])
        try await call("rotateOnXEntity", ["id": id, "degrees": -90])
        let reportedResponse = try await payload("placeEntity", ["id": id, "position": [1,2,3]])
        let reported = try XCTUnwrap(reportedResponse["bounds"] as? JSON)
        let low = try XCTUnwrap(reported["min"] as? [Double])
        let high = try XCTUnwrap(reported["max"] as? [Double])
        let part = try StudioMCPServer.ViewportPart(node)
        let exportedMesh = try StudioMCPServer.ViewportPart.merge([part])
        for axis in 0..<3 {
            let values = stride(from: axis, to: exportedMesh.positions.count, by: 3).map { Double(exportedMesh.positions[$0]) }
            XCTAssertEqual(low[axis], try XCTUnwrap(values.min()), accuracy: 0.0001)
            XCTAssertEqual(high[axis], try XCTUnwrap(values.max()), accuracy: 0.0001)
        }
        func exported(_ name: String, _ arguments: JSON) async throws -> URL {
            let output = try await payload(name, arguments)
            let query = ["jobId": try XCTUnwrap(output["jobId"] as? String)]
            await server.exportTask?.value
            let result = try await payload("getExportStatus", query)
            XCTAssertEqual(result["status"] as? String, "completed", String(describing: result))
            return URL(fileURLWithPath: try XCTUnwrap(result["path"] as? String))
        }
        let obj = try await exported("exportScene", ["format": "obj"])
        let lines = try String(contentsOf: obj, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.filter { $0.hasPrefix("v ") }.count, 6)
        XCTAssertEqual(lines.filter { $0.hasPrefix("f ") }.count, 2)
        XCTAssertTrue(lines.contains { $0.hasPrefix("f 4 5 6") })
        try FileManager.default.removeItem(at: obj)
        try FileManager.default.removeItem(at: MeshExporter.materialURL(forOBJ: obj))
        let usd = try await exported("exportEntity", ["format": "usdz", "id": id])
        XCTAssertTrue(try Data(contentsOf: usd).starts(with: [0x50, 0x4b]))
        try FileManager.default.removeItem(at: usd)
        let app = AppModel()
        let vm = ContentViewModel()
        server.appModel = app
        server.viewModel = vm
        app.prompt = "Keep this draft"
        app.seed = 42
        try await call("generateEntity", ["prompt": "tower"], fails: true)
        server.allowGeneration = true
        try await call("generateEntity", ["prompt": "  "], fails: true)
        try await call("generateBatch", ["prompt": "tower", "count": 3], fails: true)
        let batch = try await payload("generateBatch", ["prompt": "tower", "count": 2])
        let job = ["jobId": try XCTUnwrap(batch["jobId"] as? String)]
        XCTAssertEqual((batch["entityIds"] as? [String])?.count, 2)
        let queued = try await payload("getGenerationStatus", job)
        XCTAssertEqual(queued["status"] as? String, "queued")
        try await call("generateEntity", ["prompt": "second"], fails: true)
        try await call("cancelGeneration", ["jobId": UUID().uuidString], fails: true)
        try await call("cancelGeneration", job)
        await vm.generationTask?.value
        let cancelled = try await payload("getGenerationStatus", job)
        XCTAssertEqual(cancelled["status"] as? String, "cancelled")
        studio.select(.flito, appModel: app)
        XCTAssertTrue(studio.isSelected)
        server.splats = studio
        server.coordinator = nil
        let afterSwitch = try await payload("getGenerationStatus", job)
        XCTAssertEqual(afterSwitch["status"] as? String, "cancelled")
        server.allowGeneration = false
        try await call("getGenerationStatus", job, fails: true)
        server.allowGeneration = true
        server.coordinator = c
        server.splats = nil
        XCTAssertEqual(app.prompt, "Keep this draft")
        XCTAssertEqual(app.generationOrder.compactMap { app.generationDict[$0]?.params?.seed }, [42, 43])
        let single = try await payload("generateEntity", ["prompt": "shop"])
        XCTAssertEqual((single["entityIds"] as? [String])?.count, 1)
        try await call("cancelGeneration", job, fails: true)
        try await call("cancelGeneration", ["jobId": try XCTUnwrap(single["jobId"] as? String)])
        await vm.generationTask?.value
        let png = try XCTUnwrap(view.snapshot().tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
        for format in [NSBitmapImageRep.FileType.png, .jpeg] {
            let bytes = try XCTUnwrap(bitmap.representation(using: format, properties: [:]))
            let decoded = try await ContentViewModel.decodeSubmittedImage(bytes.base64EncodedString(), removeBackground: false)
            XCTAssertEqual(decoded.width, bitmap.pixelsWide)
        }
        let encoded = try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).base64EncodedString()
        let tripo: JSON = ["model": "tripoSR", "imageBase64": encoded]
        try await call("generateFromImage", tripo, fails: true)
        server.allowGeneration = false
        server.allowImageGeneration = true
        try await call("generateFromImage", ["model": "unknown", "imageBase64": encoded], fails: true)
        try await call("generateFromImage", ["model": "tripoSR", "imageBase64": encoded, "count": 2], fails: true)
        try await call("generateEntity", ["prompt": "tower"], fails: true)
        let originalModel = app.generationModel
        let originalMode = app.inputMode
        for args in [tripo, ["model": "shapE", "imageBase64": encoded, "count": 4] as JSON] {
            let result = try await payload("generateFromImage", args)
            let query = ["jobId": try XCTUnwrap(result["jobId"] as? String)]
            let ids = try XCTUnwrap(result["entityIds"] as? [String])
            let isTripo = args["model"] as? String == "tripoSR"
            XCTAssertEqual(ids.count, isTripo ? 1 : 4)
            try await call("cancelGeneration", query)
            await vm.generationTask?.value
            let imageStatus = try await payload("getGenerationStatus", query)
            XCTAssertEqual(imageStatus["status"] as? String, "cancelled")
            for raw in ids {
                let id = try XCTUnwrap(UUID(uuidString: raw))
                let params = try XCTUnwrap(app.generationDict[id]?.params)
                XCTAssertEqual(params.inputMode, "image")
                XCTAssertEqual(params.tripoSettings, isTripo ? app.tripoSettings : nil)
            }
        }
        XCTAssertEqual(app.generationModel, originalModel)
        XCTAssertEqual(app.inputMode, originalMode)
        XCTAssertEqual(app.prompt, "Keep this draft")
        XCTAssertNil(app.inputImage)
        try await call("createScene", fails: true) // No attached window for consent.
        server.stop()
        XCTAssertFalse(server.allowGeneration)
        XCTAssertTrue(server.jobs.isEmpty)
        let camera = ["eye": [1,2,3], "target": [0,0,0]]
        c.isLocked = true
        try await call("moveCamera", camera, fails: true)
        c.isLocked = false
        try await call("moveCamera", camera)
        XCTAssertLessThan(simd_distance(c.rig.position, SIMD3(1,2,3)), 0.001)
        try await call("frameScene")
        try await call("takeScreenshot", fails: true)
        server.allowScreenshots = true
        let image = try await call("takeScreenshot")
        XCTAssertEqual(image["mimeType"] as? String, "image/png")
        XCTAssertTrue((image["data"] as? String)?.hasPrefix("iVBOR") == true)
    }

    private func startAndWaitForPort(_ server: StudioMCPServer) async throws {
        let ready = expectation(description: "Listener bound")
        server.start(port: .any)
        withObservationTracking {
            _ = server.port
            _ = server.failure
        } onChange: { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        XCTAssertNotNil(server.port, server.failure ?? "No local port")
    }

    func testTokenFileWrites0600AndClearsOnStop() async throws {
        let suite = "StudioMCPTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudioMCPTokenTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tokenURL = dir.appendingPathComponent("token.txt")
        let tokenFile = StudioMCPTokenFile(defaults: defaults, directURL: tokenURL)
        let server = StudioMCPServer(tokenFile: tokenFile)
        defer { server.stop() }

        // Pre-seed permissive 0644 file to verify writeInPlace tightens permissions to 0600.
        FileManager.default.createFile(
            atPath: tokenURL.path,
            contents: Data("stale".utf8),
            attributes: [.posixPermissions: 0o644]
        )

        try await startAndWaitForPort(server)
        let firstToken = server.token
        XCTAssertFalse(firstToken.isEmpty)
        XCTAssertNil(server.tokenFileError)
        XCTAssertEqual(try String(contentsOf: tokenURL, encoding: .utf8), "\(firstToken)\n")
        let inactive = StudioMCPServer(tokenFile: tokenFile)
        inactive.stop()
        XCTAssertEqual(try String(contentsOf: tokenURL, encoding: .utf8), "\(firstToken)\n")
        let attrs = try FileManager.default.attributesOfItem(atPath: tokenURL.path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)

        server.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: tokenURL.path))
        XCTAssertEqual(try String(contentsOf: tokenURL, encoding: .utf8), "")

        try await startAndWaitForPort(server)
        let secondToken = server.token
        XCTAssertNotEqual(secondToken, firstToken)
        XCTAssertEqual(try String(contentsOf: tokenURL, encoding: .utf8), "\(secondToken)\n")

        server.forgetTokenFile()
        XCTAssertNil(server.tokenFileDisplayPath)
        XCTAssertEqual(try String(contentsOf: tokenURL, encoding: .utf8), "")
    }

    func testTokenFileFailureDoesNotBreakServer() async throws {
        let suite = "StudioMCPTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudioMCPMissingParent-\(UUID().uuidString)", isDirectory: true)
        let missingURL = dir.appendingPathComponent("token.txt")
        let tokenFile = StudioMCPTokenFile(defaults: defaults, directURL: missingURL)
        let server = StudioMCPServer(tokenFile: tokenFile)
        defer { server.stop() }

        try await startAndWaitForPort(server)
        XCTAssertTrue(server.enabled)
        XCTAssertNotNil(server.tokenFileError)
    }
}
#endif
