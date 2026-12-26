import XCTest
import MLX3DRuntime
import struct MLX3DRuntime.Mesh
#if MLX_PBR
#if os(macOS) && HYBRID_LOD
import AppKit
import HybridMetal
#endif
#if os(macOS) || os(iOS)
import SceneKit
#endif
#endif
import ImageIO
import ShapERuntime
import ModelIO
import RealityKit
@testable import Mesquette

final class MeshExporterTests: XCTestCase {

    func testTrellisPreviewUsesTableBasisWithoutChangingOtherProviders() throws {
        let source = Mesh(positions: [1,2,3, -4,5,6, 7,-8,9], faces: [0,1,2])
        let table = try GenerationSessionStore.prepareTrellisMesh(source).preview
        XCTAssertEqual(try table.vertices.float32Values(), [1,3,-2, -4,6,-5, 7,9,8])
        XCTAssertEqual(table.bbox.minCorner, [-4,3,-5])
        XCTAssertEqual(table.bbox.maxCorner, [7,9,8])
        let legacy = GenerationSessionStore.meshResult(from: source)
        XCTAssertEqual(table.faces.data, legacy.faces.data)
        XCTAssertEqual(try legacy.vertices.float32Values(), source.positions)
    }

    #if MLX_PBR && os(macOS) && HYBRID_LOD
    func testMetalMaterialSubsetsAndTextureChannels() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32))
        for x in 0..<2 {
            for y in 0..<2 { bitmap.setColor(.init(red: 1, green: 0.5, blue: 0, alpha: 0.7), atX: x, y: y) }
        }
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let mapped = PBRMaterial(
            alphaMode: .mask(cutoff: 0.4), baseColorFactor: [1,0.8,0.6],
            opacityFactor: 0.7, metallicFactor: 0.8, roughnessFactor: 0.3,
            emissiveFactor: [1,2,3], occlusionStrength: 0.5, normalScale: 0.2,
            baseColorMap: 0, metallicMap: .init(0,.b), roughnessMap: .init(0,.g),
            opacityMap: .init(0,.a), normalMap: 0, occlusionMap: .init(0,.r), emissiveMap: 0)
        let source = Mesh(positions: [0,0,0, 1,0,0, 1,1,0, 0,1,0], faces: [0,1,2, 2,3,0],
            pbr: MeshPBR(materials: [.init(), mapped], uvs: .vertex([0,0, 1,0, 1,1, 0,1]),
                         textures: [png], faceMaterials: [1,0]))
        let result = try GenerationSessionStore.prepareTrellisMesh(source)
        let triangles = try XCTUnwrap(result.materialMesh?.triangles)
        XCTAssertTrue(triangles.isPBR)
        XCTAssertEqual(triangles.textures, [png])
        XCTAssertEqual(triangles.materials, [TriangleMaterial(), TriangleMaterial(
            alphaMode: .mask(cutoff: 0.4), baseColorFactor: [1,0.8,0.6],
            opacityFactor: 0.7, metallicFactor: 0.8, roughnessFactor: 0.3,
            emissiveFactor: [1,2,3], occlusionStrength: 0.5, normalScale: 0.2,
            baseColorMap: 0, metallicMap: .init(0,.b), roughnessMap: .init(0,.g),
            opacityMap: .init(0,.a), normalMap: 0, occlusionMap: .init(0,.r), emissiveMap: 0)])
        XCTAssertEqual(triangles.materialIDs, source.pbr?.faceMaterials?.withUnsafeBytes { Data($0) })
    }

    func testMetalLODReceivesAuthoredAttributesWithoutInventingColor() throws {
        let uv: [Float] = [0,0, 1,0, 0,1]
        let source = Mesh(positions: [0,0,0, 1,0,0, 0,1,0], faces: [0,1,2],
                          pbr: MeshPBR(occlusion: [0,0.5,1], emissive: [1,0,0, 0,1,0, 0,0,2],
                                       normals: [0,0,1, 0,0,1, 0,0,1], uvs: .faceVarying(uv),
                                       faceMaterials: [0]))
        let result = try GenerationSessionStore.prepareTrellisMesh(source)
        let triangles = try XCTUnwrap(result.materialMesh?.triangles)
        XCTAssertNil(triangles.colors)
        XCTAssertNil(triangles.opacity)
        XCTAssertNil(triangles.metallic)
        XCTAssertNil(triangles.roughness)
        XCTAssertEqual(triangles.uvs, .faceVarying(uv.withUnsafeBytes { Data($0) }))
        let tableNormals = try XCTUnwrap(triangles.normals).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(tableNormals, [0,1,0, 0,1,0, 0,1,0])
        XCTAssertEqual(triangles.positions, result.preview.vertices.data)
        XCTAssertEqual(result.materialMesh?.source, source)
        XCTAssertEqual(triangles.materialIDs, source.pbr?.faceMaterials?.withUnsafeBytes { Data($0) })
        XCTAssertEqual(triangles.occlusion, source.pbr?.occlusion?.withUnsafeBytes { Data($0) })
        XCTAssertEqual(triangles.emissive, source.pbr?.emissive?.withUnsafeBytes { Data($0) })
    }
    #endif

    #if MLX_PBR
    @MainActor
    func testTrellisMaterialPreviewAndUSDZ() async throws {
        var source = Mesh(positions: [0,0,0, 1,0,0, 0,1,0], faces: [0,1,2],
                          vertexColors: [0.5,0,0, 0,1,0, 0,0,1])
        let plain = try GenerationSessionStore.prepareTrellisMesh(source)
        XCTAssertNil(plain.materialMesh)
        XCTAssertEqual(try plain.preview.vertexChannels?["RGBA"]?.float32Values().first, 0.5)
        source.pbr = MeshPBR(materials: [.init(alphaMode: .blend)],
                             metallic: [1,0,0.25], roughness: [0,0.75,1], opacity: [0.4,1,1])
        let result = try GenerationSessionStore.prepareTrellisMesh(source)
        XCTAssertEqual(result.materialMesh?.source, source)
        let channels = try XCTUnwrap(result.preview.vertexChannels)
        let rgba = try XCTUnwrap(channels["RGBA"]).float32Values()
        XCTAssertEqual(rgba[0], 0.214041, accuracy: 0.00001)
        XCTAssertEqual(rgba[3], 0.4)
        XCTAssertEqual(try channels["metallicRoughness"]?.float32Values(), [1,0,0,0.75,0.25,1])
        #if os(macOS) || os(iOS)
        let geometry = try XCTUnwrap(SceneKitStudio.makeGeometry(from: result.preview, shadingMode: .flat))
        XCTAssertEqual(geometry.firstMaterial?.lightingModel, .physicallyBased)
        XCTAssertEqual(geometry.sources(for: .texcoord).first?.vectorCount, 3)
        #if os(macOS) && HYBRID_LOD
        geometry.preparedTriangles = result.materialMesh?.triangles
        let data = try geometry.triangleData()
        XCTAssertTrue(data === result.materialMesh?.triangles)
        XCTAssertEqual(data.materials?.first?.alphaMode, .blend)
        XCTAssertNil(data.uvs)
        XCTAssertEqual(data.metallic, source.pbr?.metallic?.withUnsafeBytes { Data($0) })
        XCTAssertEqual(data.roughness, source.pbr?.roughness?.withUnsafeBytes { Data($0) })
        XCTAssertEqual(data.opacity, source.pbr?.opacity?.withUnsafeBytes { Data($0) })
        XCTAssertEqual(data.colors?.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }, 0.5)
        #endif
        #endif
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".usdz")
        try await Task.detached {
            try MeshExporter.export(result.preview, materialMesh: result.materialMesh?.source, to: url)
        }.value
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        let archive = try Data(contentsOf: url)
        for name in [#"upAxis = "Y""#, "UsdPreviewSurface", "primvars:metallic", "primvars:roughness", "primvars:displayOpacity"] {
            XCTAssertNotNil(archive.range(of: Data(name.utf8)), name)
        }
        source.pbr?.roughness = [1]
        XCTAssertThrowsError(try GenerationSessionStore.prepareTrellisMesh(source))
    }
    #endif

    @MainActor
    func testUSDZExport() async throws {
        let positions: [Float] = [0,0,0, 1,0,0, 0,1,0]
        let faces: [Int32] = [0,1,2]
        let colors: [Float] = [1,0,0,1, 0,1,0,1, 0,0,1,1]
        let mesh = try MeshResult(
            vertices: RuntimeTensor(name: "v", shape: [3, 3], dataType: .float32,
                                    data: positions.withUnsafeBytes { Data($0) }),
            faces: RuntimeTensor(name: "f", shape: [1, 3], dataType: .int32,
                                 data: faces.withUnsafeBytes { Data($0) }),
            vertexChannels: ["RGBA": RuntimeTensor(name: "RGBA", shape: [3, 4], dataType: .float32,
                                                    data: colors.withUnsafeBytes { Data($0) })],
            bbox: BoundingBox(minCorner: [0,0,0], maxCorner: [1,1,0]),
            timings: [:],
            artifactInfo: ArtifactVersionInfo(artifactVersion: 0, manifestPath: "test")
        )
        let dir = try MeshExporter.exportsDirectory().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("triangle.usdz")
        try await Task.detached { try MeshExporter.export(mesh, to: url) }.value
        let data = try Data(contentsOf: url)
        XCTAssertTrue(data.starts(with: [0x50, 0x4b, 0x03, 0x04]))
        XCTAssertEqual(data.range(of: Data("#usda".utf8))?.lowerBound, 64)
        let layer = try XCTUnwrap(data.range(of: Data("PXR-USDC".utf8)))
        XCTAssertEqual(layer.lowerBound % 64, 0)
        let attachment = XCTAttachment(contentsOfFile: url)
        attachment.lifetime = .keepAlways
        add(attachment)
        let png = try XCTUnwrap(data.range(of: Data([137, 80, 78, 71, 13, 10, 26, 10])))
        XCTAssertEqual(png.lowerBound % 64, 0)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(Data(data[png.lowerBound...]) as CFData, nil))
        let texture = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(texture.width, 9)
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 9, height: 9, bitsPerComponent: 8,
            bytesPerRow: 36, space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.draw(texture, in: CGRect(x: 0, y: 0, width: 9, height: 9))
        let bytes = try XCTUnwrap(canvas.data).assumingMemoryBound(to: UInt8.self)
        // One gutter pixel, then six intervals across the RGB triangle.
        let middle = (3 * 9 + 3) * 4
        for channel in 0..<3 { XCTAssertEqual(Int(bytes[middle + channel]), 85, accuracy: 1) }
        let edge = (4 * 9 + 4) * 4
        XCTAssertEqual(bytes[edge], 0)
        XCTAssertEqual(Int(bytes[edge + 1]), 128, accuracy: 1)
        XCTAssertEqual(Int(bytes[edge + 2]), 128, accuracy: 1)
        let entity = try await Entity(contentsOf: url)
        func firstModel(in node: Entity) -> ModelComponent? {
            if let model = node.components[ModelComponent.self] { return model }
            for child in node.children {
                if let model = firstModel(in: child) { return model }
            }
            return nil
        }
        let material = try XCTUnwrap(firstModel(in: entity)?.materials.first as? PhysicallyBasedMaterial)
        XCTAssertNotNil(material.baseColor.texture)

        let asset = MDLAsset(url: url)
        let meshes = try XCTUnwrap(asset.childObjects(of: MDLMesh.self) as? [MDLMesh])
        let triangle = try XCTUnwrap(meshes.first)
        XCTAssertEqual(triangle.vertexCount, 3)
        XCTAssertEqual((triangle.submeshes?.firstObject as? MDLSubmesh)?.indexCount, 3)
        XCTAssertNotNil(triangle.vertexAttributeData(forAttributeNamed: MDLVertexAttributeColor))
        XCTAssertNotNil(triangle.vertexAttributeData(forAttributeNamed: MDLVertexAttributeTextureCoordinate))
    }

    func testValidatedFaceIndicesAcceptsInRangeTriangles() throws {
        let indices = try MeshExporter.validatedFaceIndices(
            [Int32(0), 1, 2, 2, 1, 0],
            vertexCount: 3
        )
        XCTAssertEqual(indices, [0, 1, 2, 2, 1, 0])
    }

    func testValidatedFaceIndicesRejectsNegative() {
        XCTAssertThrowsError(
            try MeshExporter.validatedFaceIndices([Int32(0), 1, -1], vertexCount: 3)
        ) { error in
            XCTAssertEqual(error as? MeshExporterError, .invalidFaceData)
        }
    }

    func testValidatedFaceIndicesRejectsPastVertexCount() {
        XCTAssertThrowsError(
            try MeshExporter.validatedFaceIndices([Int32(0), 1, 3], vertexCount: 3)
        ) { error in
            XCTAssertEqual(error as? MeshExporterError, .invalidFaceData)
        }
    }

    func testValidatedFaceIndicesRejectsInt64Overflow() {
        let tooBig = Int64(UInt32.max) + 1
        XCTAssertThrowsError(
            try MeshExporter.validatedFaceIndices([Int64(0), 1, tooBig], vertexCount: 4)
        ) { error in
            XCTAssertEqual(error as? MeshExporterError, .invalidFaceData)
        }
    }

    func testValidatedFaceIndicesRejectsNonTripleCount() {
        XCTAssertThrowsError(
            try MeshExporter.validatedFaceIndices([Int32(0), 1], vertexCount: 3)
        ) { error in
            XCTAssertEqual(error as? MeshExporterError, .invalidFaceData)
        }
    }

    func testPackageWavefrontExportIncludesOBJAndMTL() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let objURL = dir.appendingPathComponent("knight.obj")
        let mtlURL = MeshExporter.materialURL(forOBJ: objURL)
        try "mtllib knight.mtl\no knight\nv 0 0 0\n".write(to: objURL, atomically: true, encoding: .utf8)
        try "newmtl VertexColorAverage\nKd 0.2 0.2 0.2\n".write(to: mtlURL, atomically: true, encoding: .utf8)

        let zipURL = try MeshExporter.packageWavefrontExport(objURL: objURL)
        XCTAssertEqual(zipURL.pathExtension, "zip")
        let data = try Data(contentsOf: zipURL)
        XCTAssertEqual(Array(data.prefix(2)), [0x50, 0x4b])
        XCTAssertNotNil(data.range(of: Data("knight.obj".utf8)))
        XCTAssertNotNil(data.range(of: Data("knight.mtl".utf8)))
    }

    func testPackageWavefrontExportRequiresMTL() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let objURL = dir.appendingPathComponent("bare.obj")
        try "o bare\n".write(to: objURL, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try MeshExporter.packageWavefrontExport(objURL: objURL))
    }
}
