#if os(macOS)
import SceneKit
import MetalKit
import XCTest
@testable import Mesquette

@MainActor
final class ViewportStatsTests: XCTestCase {

    func testFrameRateTrackerNeedsAtLeastTwoFramesAndExpiresStaleSamples() {
        var tracker = FrameRateTracker()
        XCTAssertNil(tracker.fps(at: 10.0))

        tracker.recordFrame(at: 10.0)
        XCTAssertNil(tracker.fps(at: 10.05))

        for i in 1...30 {
            tracker.recordFrame(at: 10.0 + Double(i) / 60.0)
        }
        let sampled = tracker.fps(at: 10.5)
        XCTAssertNotNil(sampled)
        XCTAssertEqual(sampled ?? 0, 60.0, accuracy: 0.5)

        // Past staleAfter (0.75s) returns nil
        XCTAssertNil(tracker.fps(at: 11.3))
    }

    func testFrameRateTrackerTracks120HzAndResetsOnNonMonotonicTimestamp() {
        var tracker = FrameRateTracker()
        for i in 0...60 {
            tracker.recordFrame(at: 20.0 + Double(i) / 120.0)
        }
        XCTAssertEqual(tracker.fps(at: 20.5) ?? 0, 120.0, accuracy: 1.0)

        // Backward clock resets history cleanly instead of producing negative span
        tracker.recordFrame(at: 5.0)
        XCTAssertNil(tracker.fps(at: 5.01))
        tracker.recordFrame(at: 5.0 + 1.0 / 60.0)
        XCTAssertEqual(tracker.fps(at: 5.02) ?? 0, 60.0, accuracy: 0.5)
    }

    func testMetalHUDTracksPresentationsAndReturnsToOnDemand() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let canvas = GaussianViewport.Canvas(frame: .zero, device: device)
        let stats = ViewportStatsModel()
        canvas.probe = stats.probe
        XCTAssertFalse(canvas.isPaused)
        XCTAssertFalse(canvas.enableSetNeedsDisplay)
        let now = CACurrentMediaTime()
        stats.probe.recordFrame(at: now - 1.0 / 60)
        stats.probe.recordFrame(at: now)
        stats.setActive(true)
        XCTAssertEqual(try XCTUnwrap(stats.snapshot.fps), 60, accuracy: 0.1)
        XCTAssertNotNil(stats.snapshot.memoryBytes)
        canvas.probe = nil
        stats.setActive(false)
        XCTAssertTrue(canvas.isPaused)
        XCTAssertTrue(canvas.enableSetNeedsDisplay)
        XCTAssertNil(stats.probe.sampleFPS())
        canvas.animateWater = true
        XCTAssertFalse(canvas.isPaused)
        canvas.animateWater = false
        XCTAssertTrue(canvas.isPaused)
    }

    func testSnapshotFormatting() {
        XCTAssertEqual(ViewportStatsSnapshot.formattedFPS(nil), "Idle")
        XCTAssertEqual(ViewportStatsSnapshot.formattedFPS(59.6), "60 FPS")

        XCTAssertEqual(ViewportStatsSnapshot.formattedMemory(nil), "—")
        XCTAssertEqual(ViewportStatsSnapshot.formattedMemory(512 * 1_048_576), "512 MB")
        XCTAssertEqual(ViewportStatsSnapshot.formattedMemory(1_610_612_736), "1.50 GB")

        XCTAssertEqual(ViewportStatsSnapshot.formattedEntities(0), "0 meshes")
        XCTAssertEqual(ViewportStatsSnapshot.formattedEntities(1), "1 mesh")
        XCTAssertEqual(ViewportStatsSnapshot.formattedEntities(56), "56 meshes")

        XCTAssertEqual(ViewportStatsSnapshot.formattedTriangles(0), "0")
        XCTAssertEqual(ViewportStatsSnapshot.formattedTriangles(840), "840")
        XCTAssertEqual(ViewportStatsSnapshot.formattedTriangles(12_500), "12.5K")
        XCTAssertEqual(ViewportStatsSnapshot.formattedTriangles(1_250_000), "1.25M")
    }

    func testProcessMemoryReaderReturnsRealisticFootprint() {
        let footprint = ProcessMemoryReader.currentFootprintBytes()
        XCTAssertNotNil(footprint)
        XCTAssertGreaterThan(footprint ?? 0, 1_000_000)
    }

    func testGeometryCountsReadsSitMeshAndIgnoresNonTriangles() {
        let verts = [
            SCNVector3(0, 0, 0),
            SCNVector3(1, 0, 0),
            SCNVector3(0, 1, 0),
            SCNVector3(1, 1, 0),
        ]
        let posSource = SCNGeometrySource(vertices: verts)
        let triIndices: [UInt32] = [0, 1, 2, 1, 3, 2] // 2 triangles
        let triElement = SCNGeometryElement(
            data: triIndices.withUnsafeBytes { Data($0) },
            primitiveType: .triangles,
            primitiveCount: 2,
            bytesPerIndex: 4
        )
        let meshGeom = SCNGeometry(sources: [posSource], elements: [triElement])

        let wrapper1 = SCNNode()
        let child = SCNNode(geometry: meshGeom)
        child.name = "sit-mesh"
        wrapper1.addChildNode(child)

        let wrapper2 = wrapper1.clone()

        let lineIndices: [UInt32] = [0, 1]
        let lineElement = SCNGeometryElement(
            data: lineIndices.withUnsafeBytes { Data($0) },
            primitiveType: .line,
            primitiveCount: 1,
            bytesPerIndex: 4
        )
        let lineNode = SCNNode(geometry: SCNGeometry(sources: [posSource], elements: [lineElement]))
        let emptyNode = SCNNode()

        let counts = ViewportStatsModel.geometryCounts(of: [wrapper1, wrapper2, lineNode, emptyNode])
        XCTAssertEqual(counts.entities, 4)
        XCTAssertEqual(counts.triangles, 4)
    }

    func testViewportStatsModelActivationAndReset() {
        let model = ViewportStatsModel()
        model.setActive(true)
        XCTAssertNotNil(model.snapshot.memoryBytes)
        XCTAssertNil(model.snapshot.fps)

        model.setActive(false)
        XCTAssertEqual(model.snapshot, ViewportStatsSnapshot())
    }
}
#endif
