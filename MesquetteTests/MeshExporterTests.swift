import XCTest
import ImageIO
import ShapERuntime
import ModelIO
import RealityKit
@testable import Mesquette

final class MeshExporterTests: XCTestCase {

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
