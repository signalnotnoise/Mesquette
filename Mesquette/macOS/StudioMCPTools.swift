#if os(macOS)
import SceneKit
import AppKit
import MLX3DRuntime
import FLiToRuntime

extension StudioMCPServer {
    typealias JSON = [String: Any]

    enum Tool: String, CaseIterable {
        case setGaussianEnvironment, orbitGaussianCamera, exportGaussianPLY, inspectGaussianScene
        case createScene, getScene, getSceneSize, moveCamera, frameScene, placeEntity
        case generateEntity, generateBatch, generateFromImage, getGenerationStatus, cancelGeneration
        case exportEntity, exportScene, getExportStatus
        case scaleEntity, removeEntity, duplicateEntity
        case rotateOnXEntity, rotateOnYEntity, takeScreenshot

        var specification: (description: String, properties: JSON) {
            let description: String
            let vector: JSON = ["type": "array", "items": ["type": "number", "minimum": -100, "maximum": 100],
                                "minItems": 3, "maxItems": 3]
            let id = ["type": "string", "format": "uuid"]
            var properties: JSON = [:]
            switch self {
            case .inspectGaussianScene:
                description = "Inspect the whole FLiTo scene from front, right, rear and elevated angles. Returns four labeled PNGs without moving the camera. Requires screenshot permission."
            case .setGaussianEnvironment:
                description = "FLiTo only. Set the environment without moving the camera, even before generation. Enables the sky unless skybox is false. Choose environment space with surface none for orbital scenes. Customize starDensity, nebulaColor (#RRGGBB), planet, planetRadius, sunIntensity and ambientLight. Studio and void are floorless. On Earth use ground (default), grass or sand for land, sky for no floor, water for reflections. timeOfDay uses decimal hours and pauses playback unless dayCycle is true. lightStrength controls directional lighting and shadows. waterLevel only affects water. Omitted surface and lighting settings persist."
                properties = ["environment": ["type": "string", "enum": GaussianEnvironment.World.allCases.map(\.rawValue)],
                              "surface": ["type": "string", "enum": FLiToStudio.Surface.allCases.map(\.name) + ["none"]],
                              "starDensity": ["type": "number", "minimum": 0, "maximum": 1],
                              "nebulaColor": ["type": "string", "pattern": "^#[a-fA-F0-9]{6}$"],
                              "planet": ["type": "boolean"],
                              "planetRadius": ["type": "number", "minimum": 0.05, "maximum": 0.6],
                              "sunIntensity": ["type": "number", "minimum": 0, "maximum": 2],
                              "ambientLight": ["type": "number", "minimum": 0, "maximum": 1],
                              "skybox": ["type": "boolean"],
                              "lightStrength": ["type": "number", "minimum": 0, "maximum": 1],
                              "waterLevel": ["type": "number", "minimum": 0, "maximum": 0.35],
                              "timeOfDay": ["type": "number", "minimum": 0, "exclusiveMaximum": 24],
                              "dayCycle": ["type": "boolean"]]
            case .orbitGaussianCamera:
                description = "FLiTo only. Set absolute camera yaw and pitch in degrees and zoom multiplier. Optional skybox toggles the environment. Use setGaussianEnvironment to choose a surface. timeOfDay sets a decimal hour and pauses cycling unless dayCycle is true. Z is up."
                properties = ["skybox": ["type": "boolean"],
                              "timeOfDay": ["type": "number", "minimum": 0, "exclusiveMaximum": 24],
                              "dayCycle": ["type": "boolean"],
                              "yaw": ["type": "number", "minimum": -360, "maximum": 360],
                              "pitch": ["type": "number", "minimum": -88.8, "maximum": 88.8],
                              "zoom": ["type": "number", "minimum": 0.3, "maximum": 6]]
            case .exportGaussianPLY:
                description = "Export the current FLiTo result as a local Gaussian PLY with export permission. Poll getExportStatus."
            case .generateFromImage:
                description = "Submit a base64 PNG or JPEG (up to 6 MiB, no data URL) for local image-to-3D. FLiTo appends one object per request while selected. Count defaults to 1. Only Shap-E supports 2 or 4. Poll getGenerationStatus."
                properties = [
                    "model": ["type": "string", "enum": ["shapE", "tripoSR", "flito"]],
                    "imageBase64": ["type": "string", "minLength": 4, "maxLength": 8388608],
                    "count": ["type": "integer", "enum": [1, 2, 4], "default": 1]
                ]
            case .generateEntity, .generateBatch:
                description = "Start a Shap-E text job with studio settings. Returns jobId and entityIds. Batch count is 2 or 4 variations of one prompt."
                properties = ["prompt": ["type": "string", "minLength": 1, "maxLength": 2048]]
                if self == .generateBatch { properties["count"] = ["type": "integer", "enum": [2, 4]] }
            case .getGenerationStatus, .cancelGeneration:
                description = self == .getGenerationStatus ? "Read this session's job status and progress." : "Request cancellation of this session's active job."
                properties = ["jobId": id]
            case .exportEntity, .exportScene:
                description = "Write a local viewport snapshot as USDZ or OBJ with MTL. Scene combines visible models in world space. Poll getExportStatus."
                properties = ["format": ["type": "string", "enum": ["usdz", "obj"]]]
                if self == .exportEntity { properties["id"] = id }
            case .getExportStatus:
                description = "Get export status and local output path when complete."
                properties = ["jobId": id]
            case .scaleEntity:
                description = "Set absolute uniform viewport scale for an unpinned model."
                properties = ["id": id, "scale": ["type": "number", "minimum": 0.01, "maximum": 100]]
            case .removeEntity, .duplicateEntity:
                description = self == .removeEntity ? "Remove from viewport only. History is retained." : "Clone an unpinned viewport model in place. Move the returned ID with placeEntity."
                properties = ["id": id]
            case .createScene: description = "Request a fresh scene in this window. User must approve clearing history, pins and models. Poll getScene.newSceneStatus for created, cancelled or failed."
            case .getScene: description = "Read the current viewport. Meshes use Y up. FLiTo reports Z-up entities, splat count, readiness and orbit camera."
            case .getSceneSize: description = "Bounds of visible meshes or FLiTo splat centers."
            case .moveCamera:
                description = "Aim from eye at target, both world [x,y,z]. Returns actual camera after rig limits."
                properties = ["eye": vector, "target": vector]
            case .frameScene: description = "Fit the studio camera to all models."
            case .placeEntity:
                description = "Set an unpinned model's viewport position to world [x,y,z]."
                properties = ["id": id, "position": vector]
            case .rotateOnXEntity, .rotateOnYEntity:
                description = "Set absolute \(self == .rotateOnXEntity ? "X" : "Y") Euler degrees on an unpinned display node."
                properties = ["id": id, "degrees": ["type": "number", "minimum": -360, "maximum": 360]]
            case .takeScreenshot: description = "Capture the active 3D viewport PNG only. Requires separate user permission."
            }
            return (description, properties)
        }

        var requiredKeys: Set<String> {
            if self == .setGaussianEnvironment { return [] }
            if self == .orbitGaussianCamera { return ["yaw", "pitch", "zoom"] }
            return self == .generateFromImage ? ["model", "imageBase64"] : Set(specification.properties.keys)
        }

        var definition: JSON {
            let (description, properties) = specification
            let schema: JSON = ["type": "object", "properties": properties, "required": requiredKeys.sorted(),
                                "additionalProperties": false]
            return ["name": rawValue, "description": description, "inputSchema": schema]
        }
    }

    func rpc(_ body: Data) async -> (String, Data) {
        var id: Any = NSNull()
        func reply(_ key: String, _ value: JSON) -> (String, Data) {
            do {
                let result: JSON = ["jsonrpc": "2.0", "id": id, key: value]
                return ("200 OK", try JSONSerialization.data(withJSONObject: result))
            } catch { return ("500 Internal Server Error", Data()) }
        }
        func error(_ code: Int, _ message: String) -> (String, Data) {
            reply("error", ["code": code, "message": message])
        }
        let input: Any
        do { input = try JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed) }
        catch { return reply("error", ["code": -32700, "message": "Parse error"]) }
        guard let request = input as? JSON, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return error(-32600, "Invalid request") }
        guard let requestID = request["id"] else {
            return method.hasPrefix("notifications/") ? ("202 Accepted", Data()) : ("400 Bad Request", Data())
        }
        guard requestID is String || number(requestID) != nil else { return error(-32600, "Invalid ID") }
        id = requestID
        guard let params = (request["params"] ?? JSON()) as? JSON else { return error(-32602, "Invalid params") }
        switch method {
        case "initialize":
            let versions = ["2025-11-25", "2025-06-18", "2025-03-26"]
            let version = params["protocolVersion"] as? String ?? ""
            return reply("result", ["protocolVersion": versions.contains(version) ? version : versions[0],
                                    "capabilities": ["tools": JSON()],
                                    "serverInfo": ["name": "Mesquette", "version": "0.4.0"]])
        case "ping": return reply("result", [:])
        case "tools/list": return reply("result", ["tools": Tool.allCases.map(\.definition)])
        case "tools/call":
            guard let name = params["name"] as? String, let tool = Tool(rawValue: name),
                  let args = (params["arguments"] ?? JSON()) as? JSON,
                  tool.requiredKeys.isSubset(of: args.keys),
                  Set(args.keys).isSubset(of: tool.specification.properties.keys) else { return error(-32602, "Invalid tool or arguments") }
            do {
                if tool == .inspectGaussianScene {
                    return reply("result", ["content": try await inspectGaussianScene()])
                }
                return reply("result", ["content": [try await execute(tool, args)]])
            } catch {
                return reply("result", ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]])
            }
        default: return error(-32601, "Method not found")
        }
    }

    private func number(_ value: Any?) -> Float? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.floatValue.isFinite else { return nil }
        return n.floatValue
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func xyz(_ v: SIMD3<Float>) -> [Float] { [v.x, v.y, v.z] }
    private func text(_ value: JSON) throws -> JSON {
        let data = try JSONSerialization.data(withJSONObject: value)
        return ["type": "text", "text": String(decoding: data, as: UTF8.self)]
    }

    private func inspectGaussianScene() async throws -> [JSON] {
        guard allowScreenshots, !capturingSplats, let studio = splats, studio.isSelected,
              !studio.busy, let renderer = studio.renderer, let canvas = studio.canvas,
              canvas.renderer === renderer else {
            throw Failure("Enable screenshots and wait for a ready FLiTo scene")
        }
        capturingSplats = true
        defer { capturingSplats = false }
        var content: [JSON] = []
        let angles: [(String, Float, Float)] = [("Front", 0, 0), ("Right", 90, 0),
                                               ("Rear", 180, 0), ("Elevated", 45, 40)]
        let hour = studio.currentHour()
        for (name, yaw, pitch) in angles {
            try Task.checkCancellation()
            let png = try await canvas.screenshot(angle: (yaw, pitch), hour: hour)
            guard allowScreenshots, studio.isSelected, studio.renderer === renderer,
                  studio.canvas === canvas, canvas.renderer === renderer else {
                throw Failure("Viewport or permission changed")
            }
            content.append(["type": "text", "text": "\(name) · yaw \(yaw)°, pitch \(pitch)°, Z up"])
            content.append(["type": "image", "mimeType": "image/png", "data": png])
        }
        return content
    }

    private func gaussianTool(_ tool: Tool, _ args: JSON, _ studio: FLiToStudio) async throws -> JSON {
        guard !requestingScene else { throw Failure("New Scene pending") }
        if tool == .generateFromImage {
            guard allowImageGeneration else { throw Failure("Enable image generation in the MCP panel") }
            guard let model = appModel, !model.isDirectorBusy, !studio.busy,
                  FLiToStudio.isAvailable else { throw Failure("FLiTo unavailable or busy") }
            guard args["model"] as? String == "flito", args["count"] == nil || number(args["count"]) == 1,
                  let encoded = args["imageBase64"] as? String, (4...8388608).contains(encoded.utf8.count),
                  encoded.utf8.count.isMultiple(of: 4) else { throw Failure("Expected one FLiTo PNG or JPEG") }
            let job = UUID(), entity = UUID()
            let initial: JSON = ["jobId": job.uuidString, "entityIds": [entity.uuidString], "status": "running"]
            splatJobs[job] = initial
            activeSplatJob = job
            studio.start(appModel: model, id: entity, encoded: encoded) { [weak self] status in
                guard let self, activeSplatJob == job else { return }
                splatJobs[job]?["status"] = status
                if status == "failed" { splatJobs[job]?["error"] = "FLiTo generation failed. Check the Mac inspector." }
                activeSplatJob = nil
            }
            return try text(initial)
        }
        if tool == .placeEntity || tool == .scaleEntity || tool == .removeEntity || tool == .duplicateEntity {
            guard let raw = args["id"] as? String, let id = UUID(uuidString: raw),
                  !studio.busy, var scene = studio.result,
                  let index = scene.objects.firstIndex(where: { $0.id == id }) else {
                throw Failure("Unknown Gaussian object or scene busy")
            }
            var object = scene.objects[index]
            switch tool {
            case .placeEntity:
                guard let values = args["position"] as? [Any], values.count == 3 else { throw Failure("Expected [x,y,z]") }
                let coordinates = values.compactMap { number($0) }
                guard coordinates.count == 3, coordinates.allSatisfy({ abs($0) <= 100 }) else {
                    throw Failure("Invalid Gaussian position")
                }
                object.position = SIMD3(coordinates[0], coordinates[1], coordinates[2])
                scene.objects[index] = object
            case .scaleEntity:
                guard let scale = number(args["scale"]), (0.01...100).contains(scale) else { throw Failure("Invalid scale") }
                object.scale = scale
                scene.objects[index] = object
            case .duplicateEntity:
                object = .init(id: UUID(), source: object.source, position: object.position, scale: object.scale)
                scene.objects.append(object)
            default:
                scene.objects.remove(at: index)
            }
            if scene.objects.isEmpty { studio.clearPreview() }
            else { try await studio.arrange(scene) }
            if tool == .removeEntity { return try text(["removed": object.id.uuidString]) }
            return try text(["id": object.id.uuidString, "position": xyz(object.position), "scale": object.scale])
        }
        func environment() -> JSON {
            let env = studio.environment
            return ["environment": env.world.rawValue, "surface": env.world == .earth ? studio.surface.name : "none",
             "starDensity": env.starDensity, "planet": env.planet, "planetRadius": env.planetRadius,
             "sunIntensity": env.sunIntensity, "ambientLight": env.ambientLight, "nebulaColor": env.hexColor,
             "skybox": studio.skybox, "lightStrength": studio.lightStrength,
             "waterLevel": studio.waterLevel, "timeOfDay": studio.currentHour(), "dayCycle": studio.dayCycle]
        }

        func applyEnvironment() throws {
            guard !capturingSplats else { throw Failure("Wait for Gaussian capture to finish") }
            func setting(_ key: String, range: ClosedRange<Float>) throws -> Float? {
                guard let value = args[key] else { return nil }
                guard let value = number(value), range.contains(value) else { throw Failure("Invalid \(key)") }
                return value
            }
            let strength = try setting("lightStrength", range: 0...1)
            let level = try setting("waterLevel", range: 0...0.35)
            // Validate the entire patch before mutating the live scene.
            var env = studio.environment
            if let raw = args["environment"] {
                guard let name = raw as? String, let world = GaussianEnvironment.World(rawValue: name)
                else { throw Failure("Unknown environment") }
                env.world = world
            }
            var surface = studio.surface
            if let raw = args["surface"] {
                guard let name = raw as? String else { throw Failure("Expected a surface name") }
                if name == "none" {
                    if env.world == .earth { surface = .sky }
                } else {
                    guard let choice = FLiToStudio.Surface.allCases.first(where: { $0.name == name }),
                          args["environment"] == nil || env.world == .earth
                    else { throw Failure("Choose an Earth surface or use none for a floorless environment") }
                    env.world = .earth
                    surface = choice
                }
            }
            if let color = args["nebulaColor"] {
                guard let hex = color as? String, hex.utf8.count == 7, hex.first == "#",
                      hex.dropFirst().allSatisfy(\.isHexDigit), let rgb = UInt32(hex.dropFirst(), radix: 16)
                else { throw Failure("Expected #RRGGBB") }
                env.nebulaColor = SIMD3(Float(rgb >> 16), Float((rgb >> 8) & 255), Float(rgb & 255)) / 255
            }
            if let v = try setting("starDensity", range: 0...1) { env.starDensity = v }
            if let v = try setting("planetRadius", range: 0.05...0.6) { env.planetRadius = v }
            if let v = try setting("sunIntensity", range: 0...2) { env.sunIntensity = v }
            if let v = try setting("ambientLight", range: 0...1) { env.ambientLight = v }
            func flag(_ key: String) throws -> Bool? {
                guard let value = args[key] else { return nil }
                guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                    throw Failure("Expected a boolean \(key) setting")
                }
                return value.boolValue
            }
            if let planet = try flag("planet") { env.planet = planet }
            let skybox = try flag("skybox")
            let cycle = try flag("dayCycle")
            if let value = args["timeOfDay"] {
                guard let hour = number(value), (0..<24).contains(hour) else {
                    throw Failure("Expected a time of day from 0 up to but excluding 24")
                }
                studio.setHour(hour)
            }
            if let strength { studio.lightStrength = strength }
            if let level { studio.waterLevel = level }
            studio.environment = env
            studio.surface = surface
            studio.skybox = skybox ?? (tool == .setGaussianEnvironment || studio.skybox)
            if let cycle { studio.dayCycle = cycle }
            if let canvas = studio.canvas {
                canvas.applyEnvironment(studio)
                studio.updateCycle(playing: canvas.animateWater)
            }
        }
        if tool == .setGaussianEnvironment {
            try applyEnvironment()
            return try text(environment())
        }
        if tool == .getScene {
            var state: JSON = ["viewport": "flito", "up": "Z", "busy": studio.busy,
                               "ready": studio.renderer != nil, "splatCount": studio.result?.count ?? 0]
            state["entities"] = studio.result?.objects.map { object -> JSON in
                ["id": object.id.uuidString, "position": xyz(object.position), "scale": object.scale,
                 "splatCount": object.source.count]
            } ?? []
            state.merge(environment()) { _, value in value }
            state["camera"] = studio.canvas?.camera
            return try text(state)
        }
        if tool == .exportGaussianPLY {
            guard allowExport, let result = studio.result, !studio.busy, exportTask == nil else {
                throw Failure("Enable local exports and wait for an available Gaussian result")
            }
            let id = UUID()
            let initial: JSON = ["jobId": id.uuidString, "status": "running"]
            exports[id] = initial
            exportTask = Task { [weak self] in
                defer { self?.exportTask = nil }
                do {
                    let url = try await result.exportPLY(id: id)
                    guard self?.exports[id] != nil else { return }
                    self?.exports[id] = ["jobId": id.uuidString, "status": "completed", "path": url.path]
                } catch {
                    guard self?.exports[id] != nil else { return }
                    self?.exports[id] = ["jobId": id.uuidString, "status": "failed", "error": error.localizedDescription]
                }
            }
            return try text(initial)
        }
        guard let renderer = studio.renderer, let canvas = studio.canvas, canvas.renderer === renderer else {
            throw Failure("Generate a Gaussian preview first")
        }
        switch tool {
        case .getSceneSize:
            return try text(["min": xyz(renderer.minimum), "max": xyz(renderer.maximum),
                             "size": xyz(renderer.maximum - renderer.minimum)])
        case .orbitGaussianCamera:
            guard let yaw = number(args["yaw"]), abs(yaw) <= 360,
                  let pitch = number(args["pitch"]), abs(pitch) <= 88.8,
                  let zoom = number(args["zoom"]), (0.3...6).contains(zoom) else {
                throw Failure("Invalid yaw, pitch or zoom")
            }
            try applyEnvironment()
            canvas.orbit(yaw: yaw, pitch: pitch, zoom: zoom)
            return try text(["camera": canvas.camera])
        case .frameScene:
            canvas.orbit(yaw: 0, pitch: 0, zoom: 1)
            return try text(["camera": canvas.camera])
        case .takeScreenshot:
            guard allowScreenshots, !capturingSplats else { throw Failure("Screenshots disabled or busy") }
            capturingSplats = true
            defer { capturingSplats = false }
            let png = try await canvas.screenshot()
            guard allowScreenshots, studio.isSelected, studio.renderer === renderer,
                  studio.canvas === canvas, canvas.renderer === renderer else {
                throw Failure("Viewport or permission changed")
            }
            return ["type": "image", "mimeType": "image/png", "data": png]
        default: throw Failure("Switch to a mesh model for this tool")
        }
    }

    private func execute(_ tool: Tool, _ args: JSON) async throws -> JSON {
        if tool == .getGenerationStatus || tool == .cancelGeneration,
           let raw = args["jobId"] as? String, let id = UUID(uuidString: raw), let status = splatJobs[id] {
            guard allowImageGeneration else { throw Failure("Image permission disabled") }
            if tool == .cancelGeneration {
                guard activeSplatJob == id, let task = splats?.job else { throw Failure("Job is no longer running") }
                task.cancel()
                splatJobs[id]?["status"] = "cancelling"
            }
            return try text(splatJobs[id] ?? status)
        }
        // Existing mesh jobs outlive their SceneKit coordinator.
        if tool == .getGenerationStatus || tool == .cancelGeneration {
            if requestingScene && tool == .cancelGeneration { throw Failure("Awaiting New Scene confirmation or save") }
            return try text(generation(tool, args))
        }
        if tool == .getExportStatus { return try text(export(tool, args, [:])) }
        if let studio = splats, studio.isSelected {
            return try await gaussianTool(tool, args, studio)
        }
        guard tool != .setGaussianEnvironment, tool != .orbitGaussianCamera, tool != .exportGaussianPLY else { throw Failure("Select FLiTo first") }
        guard let c = coordinator, let view = c.scnView, let root = view.scene?.rootNode,
              let owner = c.pending else { throw Failure("Studio unavailable") }
        if requestingScene && ![Tool.getScene, .getSceneSize, .getExportStatus, .getGenerationStatus].contains(tool) {
            throw Failure("Awaiting New Scene confirmation or save")
        }
        func vector(_ key: String) throws -> SIMD3<Float> {
            guard let values = args[key] as? [Any], values.count == 3 else { throw Failure("Expected [x,y,z]") }
            let floats = values.compactMap { number($0) }
            guard floats.count == 3, floats.allSatisfy({ abs($0) <= 100 }) else { throw Failure("Invalid coordinate") }
            return SIMD3(floats[0], floats[1], floats[2])
        }
        func camera() -> JSON {
            ["eye": xyz(c.rig.position), "target": xyz(c.rig.target), "mode": c.rig.view.rawValue]
        }
        func bounds(_ nodes: [SCNNode]) -> JSON {
            guard let (low, high) = SceneKitStudio.worldExtents(of: nodes) else { return ["empty": true] }
            return ["min": xyz(low), "max": xyz(high), "size": xyz(high - low)]
        }
        switch tool {
        case .generateEntity, .generateBatch, .generateFromImage:
            return try text(generation(tool, args))
        default: break
        }
        let visible = c.addedNodes.merging(c.directorCopies) { original, _ in original }
            .filter { $0.value.parent === root && !$0.value.isHidden }
        let boundIDs = Set(owner.pins.compactMap(\.recordID))
        let pinnedIDs = boundIDs.union(owner.records.filter { $0.pinID != nil }.map(\.id))
        func describe(_ id: UUID, _ node: SCNNode) -> JSON {
            ["id": id.uuidString, "pinned": pinnedIDs.contains(id), "position": xyz(node.simdPosition),
             "scale": node.simdScale.x, "duplicate": c.directorCopies[id] != nil,
             "rotationDegrees": xyz(node.simdEulerAngles * (180 / Float.pi)), "bounds": bounds([node])]
        }
        switch tool {
        case .exportEntity, .exportScene, .getExportStatus:
            return try text(export(tool, args, visible))
        case .createScene:
            guard let appModel, appModel.macStudios.count <= 1 else {
                throw Failure("Multiple studios share this history. Close the other studio windows before New Scene.")
            }
            guard canStartScene, let window = view.window, window.attachedSheet == nil else {
                throw Failure("Wait for the studio to finish its current operation")
            }
            requestNewScene(in: window, nodes: visible.keys.sorted().compactMap { visible[$0] })
            return try text(["status": newSceneStatus])
        case .getScene:
            return try text(["sceneId": sceneID.uuidString, "newSceneStatus": newSceneStatus, "camera": camera(), "entities": visible.keys.sorted().compactMap { id in visible[id].map { describe(id, $0) } }])
        case .getSceneSize: return try text(bounds(Array(visible.values)))
        case .takeScreenshot:
            guard allowScreenshots else { throw Failure("Enable viewport screenshots in the Mac MCP panel") }
            guard !view.bounds.isEmpty, let data = view.snapshot().tiffRepresentation,
                  let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else {
                throw Failure("Viewport capture failed")
            }
            return ["type": "image", "mimeType": "image/png", "data": png.base64EncodedString()]
        default: break
        }
        guard !c.isManipulatingScene else { throw Failure("Studio gesture in progress") }
        if tool == .frameScene || tool == .moveCamera {
            guard !c.isLocked else { throw Failure("Unlock the camera first") }
            if tool == .frameScene { c.frameCamera(in: view, duration: 0) }
            else {
                let eye = try vector("eye"), target = try vector("target")
                guard simd_distance(eye, target) >= StudioCameraRig.minDistance else { throw Failure("Eye too close to target") }
                c.rig.aim(at: target, from: eye)
                c.applyRig(to: view, duration: 0)
            }
            return try text(camera())
        }
        guard let raw = args["id"] as? String, let id = UUID(uuidString: raw),
              let node = visible[id] else { throw Failure("Unknown entity") }
        guard !pinnedIDs.contains(id) else { throw Failure("Pin controls this entity") }
        switch tool {
        case .scaleEntity:
            guard let scale = number(args["scale"]), (0.01...100).contains(scale) else { throw Failure("Invalid scale") }
            c.editFromDirector(node) { $0.simdScale = SIMD3(repeating: scale) }
        case .removeEntity:
            c.setDirectorVisibility(false, id: id, node: node, root: root, copy: c.directorCopies[id] != nil)
            return try text(["removed": id.uuidString])
        case .duplicateEntity:
            let copy = node.clone()
            let newID = UUID()
            c.setDirectorVisibility(true, id: newID, node: copy, root: root, copy: true)
            return try text(describe(newID, copy))
        case .placeEntity:
            let position = try vector("position")
            c.editFromDirector(node) { $0.simdPosition = position }
        case .rotateOnXEntity, .rotateOnYEntity:
            guard let degrees = number(args["degrees"]), abs(degrees) <= 360 else { throw Failure("Invalid degrees") }
            let axis = tool == .rotateOnXEntity ? 0 : 1
            c.editFromDirector(node) { $0.simdEulerAngles[axis] = degrees * .pi / 180 }
        default: throw Failure("Unsupported edit")
        }
        return try text(describe(id, node))
    }

    private var canStartScene: Bool {
        guard let model = appModel, let vm = viewModel, let c = coordinator else { return false }
        return model.macStudios.count <= 1 && !model.isDirectorBusy && !model.isProcessingImage && vm.generationTask == nil
            && exportTask == nil && !c.isManipulatingScene
    }

    private func requestNewScene(in window: NSWindow, nodes: [SCNNode]) {
        let alert = NSAlert()
        alert.messageText = "Start a new scene?"
        alert.informativeText = "A local MCP client wants to clear all models, pins, generation history and undo in this window. This cannot be undone."
        if !nodes.isEmpty {
            alert.informativeText += " Saving exports visible models only to Mesquette’s Exports folder and reveals the USDZ in Finder. History and pins are not saved."
            alert.addButton(withTitle: "Save USDZ and Clear")
        }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Clear Without Saving").hasDestructiveAction = true
        let session = token
        newSceneStatus = "pending"
        Task { [weak self, weak window] in
            guard self?.token == session else { return }
            guard let window else { self?.newSceneStatus = "cancelled"; return }
            let answer = await alert.beginSheetModal(for: window)
            guard let self, self.token == session, self.requestingScene else { return }
            let save = !nodes.isEmpty && answer == .alertFirstButtonReturn
            let clear = answer == (nodes.isEmpty ? .alertSecondButtonReturn : .alertThirdButtonReturn)
            guard (save || clear), self.canStartScene else {
                self.newSceneStatus = "cancelled"
                return
            }
            if save {
                self.newSceneStatus = "saving"
                do {
                    let parts = try nodes.map { try ViewportPart($0) }
                    let url = try await Task.detached(priority: .utility) {
                        let url = try MeshExporter.exportsDirectory()
                            .appendingPathComponent("Scene-\(UUID().uuidString).usdz")
                        try MeshExporter.exportUSDZ(ViewportPart.merge(parts), to: url)
                        return url
                    }.value
                    guard self.token == session else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch {
                    guard self.token == session else { return }
                    self.newSceneStatus = "failed"
                    let failure = NSAlert(error: error)
                    failure.messageText = "Couldn’t save USDZ. Your scene is unchanged."
                    failure.beginSheetModal(for: window, completionHandler: nil)
                    return
                }
            }
            self.finishNewScene()
        }
    }

    private func finishNewScene() {
        guard requestingScene, canStartScene, let model = appModel else {
            newSceneStatus = "cancelled"
            return
        }
        model.clearPlacementPins()
        model.generationDict.removeAll()
        model.generationOrder.removeAll()
        model.compileGeneration &+= 1
        model.lastCompilation = nil
        model.directorIntent = nil
        model.directorError = nil
        model.pinPlanNote = nil
        model.selectedPartID = nil
        model.pinExtrasBudget = 0
        jobs.removeAll()
        imageJobs.removeAll()
        activeJob = nil
        coordinator?.retireScene()
        coordinator = nil
        sceneID = UUID()
        newSceneStatus = "created"
    }

    private func generation(_ tool: Tool, _ args: JSON) throws -> JSON {
        guard let model = appModel, let vm = viewModel else { throw Failure("Generation unavailable") }
        if tool == .generateEntity || tool == .generateBatch || tool == .generateFromImage {
            let imageJob = tool == .generateFromImage
            guard imageJob ? allowImageGeneration : allowGeneration else {
                throw Failure(imageJob ? "Enable image-to-3D generation in the MCP panel" : "Enable Shap-E text generation in the MCP panel")
            }
            guard !model.isDirectorBusy, vm.generationTask == nil else { throw Failure("Studio busy") }
            let prompt: String
            var image: String?
            var params = model.currentParamsSnapshot(forText: true)
            params.batchSize = 1
            if imageJob {
                guard let backend = args["model"] as? String, ["shapE", "tripoSR"].contains(backend),
                      let encoded = args["imageBase64"] as? String,
                      (4...8388608).contains(encoded.utf8.count), encoded.utf8.count.isMultiple(of: 4)
                else { throw Failure("Expected shapE or tripoSR and a base64 PNG or JPEG") }
                image = encoded
                params.inputMode = "image"
                if backend == "tripoSR" {
                    prompt = "TripoSR image to 3D"
                    let settings = model.tripoSettings
                    params.tripoSettings = settings
                    params.gridSize = settings.gridSize
                    params.queryBatchSize = settings.queryBatchSize
                    params.usesGPU = settings.usesGPU
                    params.enableLivePartials = false
                } else {
                    prompt = "Shap-E image to 3D"
                    params.removeImageBackground = model.removeImageBackground
                    if model.inputMode == .text && params.guidanceScale == 15 { params.guidanceScale = 3 }
                }
            } else {
                guard let text = args["prompt"] as? String, text.count <= 2048,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure("Invalid prompt") }
                prompt = text
            }
            if let value = args["count"] {
                let allowed = params.tripoSettings != nil ? [1] : (imageJob ? [1, 2, 4] : [2, 4])
                guard number(value) != nil, let count = value as? Int, allowed.contains(count)
                else { throw Failure("Allowed counts: \(allowed)") }
                params.batchSize = count
            }
            let records = (0..<params.batchSize).map { index in
                var row = params
                row.seed = params.seed &+ index
                return GenerationRecord(prompt: prompt, params: row)
            }
            vm.generateMesh(appModel: model, requestedRecords: records, imageBase64: image)
            guard let task = vm.generationTask else { throw Failure("Studio busy") }
            let job = UUID()
            if imageJob { imageJobs.insert(job) }
            jobs[job] = records.map(\.id)
            activeJob = (job, task)
            return ["jobId": job.uuidString, "entityIds": records.map { $0.id.uuidString }, "status": "queued"]
        }
        guard let raw = args["jobId"] as? String, let job = UUID(uuidString: raw),
              let ids = jobs[job] else { throw Failure("Unknown job") }
        guard imageJobs.contains(job) ? allowImageGeneration : allowGeneration else { throw Failure("Generation permission disabled") }
        let running = activeJob?.id == job && activeJob?.task == vm.generationTask
        if tool == .cancelGeneration {
            guard running else { throw Failure("Job is no longer running") }
            vm.cancelInFlightGeneration()
        }
        var result: JSON = ["jobId": raw, "entityIds": ids.map(\.uuidString)]
        if running {
            result["status"] = activeJob?.task.isCancelled == true ? "cancelling" : (model.isGenerating ? "running" : "queued")
            result["progress"] = model.isGenerating ? model.progress : 0
        } else {
            result["status"] = "completed"
            for id in ids {
                guard let record = model.generationDict[id] else { throw Failure("Record unavailable") }
                if case .failed(let message) = record.status {
                    if imageJobs.contains(job) { result["error"] = message }
                    result["status"] = message == "Cancelled" ? "cancelled" : "failed"
                    break
                }
            }
            result["progress"] = result["status"] as? String == "completed" ? 1 : 0
        }
        return result
    }
}

extension StudioMCPServer {
    private func export(_ tool: Tool, _ args: JSON, _ visible: [UUID: SCNNode]) throws -> JSON {
        guard allowExport else { throw Failure("Enable local exports in the MCP panel") }
        if tool == .getExportStatus {
            guard let raw = args["jobId"] as? String, let job = UUID(uuidString: raw),
                  let result = exports[job] else { throw Failure("Unknown export") }
            return result
        }
        guard exportTask == nil else { throw Failure("Export in progress") }
        guard let raw = args["format"] as? String, let format = MeshExportFormat(rawValue: raw) else {
            throw MeshExporterError.unsupportedFormat
        }
        let nodes: [SCNNode]
        if tool == .exportEntity {
            guard let raw = args["id"] as? String, let id = UUID(uuidString: raw),
                  let node = visible[id] else { throw Failure("Unknown entity") }
            nodes = [node]
        } else {
            nodes = visible.keys.sorted().compactMap { visible[$0] }
        }
        guard !nodes.isEmpty else { throw MeshExporterError.emptyMesh }
        let parts = try nodes.map { try ViewportPart($0) }
        let job = UUID()
        let initial: JSON = ["jobId": job.uuidString, "status": "running"]
        exports[job] = initial
        exportTask = Task { [weak self] in
            defer { self?.exportTask = nil }
            do {
                let url = try await Task.detached(priority: .utility) {
                    let geometry = try ViewportPart.merge(parts)
                    let url = try MeshExporter.exportsDirectory().appendingPathComponent(job.uuidString)
                        .appendingPathExtension(format.pathExtension)
                    switch format {
                    case .usdz: try MeshExporter.exportUSDZ(geometry, to: url)
                    case .obj: try MeshExporter.exportOBJ(geometry, to: url)
                    }
                    return url
                }.value
                guard self?.exports[job] != nil else { return }
                var result: JSON = ["jobId": job.uuidString, "status": "completed", "path": url.path]
                if format == .obj { result["materialPath"] = MeshExporter.materialURL(forOBJ: url).path }
                self?.exports[job] = result
            } catch {
                guard self?.exports[job] != nil else { return }
                self?.exports[job] = ["jobId": job.uuidString, "status": "failed", "error": error.localizedDescription]
            }
        }
        return initial
    }

    // Capture only SceneKitStudio's packed buffers on the main actor. The child
    // world transform includes the local anchor offset and viewport edits.
    nonisolated struct ViewportPart: Sendable {
        let positions: Data
        let indices: Data
        let colors: Data?
        let world: simd_float4x4

        @MainActor init(_ node: SCNNode) throws {
            guard let mesh = node.childNode(withName: "sit-mesh", recursively: false),
                  let geometry = mesh.geometry,
                  let source = geometry.sources(for: .vertex).first,
                  source.usesFloatComponents, source.componentsPerVector == 3,
                  source.bytesPerComponent == 4, source.dataStride == 12, source.dataOffset == 0,
                  source.data.count == 12 * source.vectorCount else { throw MeshExporterError.invalidVertexData }
            guard geometry.elements.count == 1, let faces = geometry.elements.first,
                  faces.primitiveType == .triangles, faces.bytesPerIndex == 4,
                  faces.data.count == 12 * faces.primitiveCount else { throw MeshExporterError.invalidFaceData }
            positions = source.data
            indices = faces.data
            colors = geometry.sources(for: .color).first?.data
            world = mesh.simdWorldTransform
        }

        static func merge(_ parts: [Self]) throws -> MeshExporter.Geometry {
            var xyz: [Float] = [], triangles: [UInt32] = [], rgba: [Float] = []
            let colored = parts.contains { $0.colors != nil }
            for part in parts {
                let base = xyz.count / 3
                let count = part.positions.count / 12
                guard UInt32(exactly: base + count) != nil else { throw MeshExporterError.invalidFaceData }
                part.positions.withUnsafeBytes { bytes in
                    for i in stride(from: 0, to: bytes.count, by: 12) {
                        let v = part.world * SIMD4<Float>(bytes.loadUnaligned(fromByteOffset: i, as: Float.self),
                            bytes.loadUnaligned(fromByteOffset: i + 4, as: Float.self),
                            bytes.loadUnaligned(fromByteOffset: i + 8, as: Float.self), 1)
                        xyz.append(v.x)
                        xyz.append(v.y)
                        xyz.append(v.z)
                    }
                }
                try part.indices.withUnsafeBytes { bytes in
                    for i in stride(from: 0, to: bytes.count, by: 4) {
                        let index = bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)
                        guard index < count else { throw MeshExporterError.invalidFaceData }
                        triangles.append(UInt32(base) + index)
                    }
                }
                if let colors = part.colors {
                    guard colors.count == count * 16 else { throw MeshExporterError.invalidVertexData }
                    colors.withUnsafeBytes { rgba.append(contentsOf: $0.bindMemory(to: Float.self)) }
                } else if colored {
                    rgba.append(contentsOf: repeatElement(1, count: count * 4))
                }
            }
            return .init(positions: xyz, indices: triangles, colors: colored ? rgba : nil,
                         vertexCount: xyz.count / 3, faceCount: triangles.count / 3)
        }
    }
}
#endif
