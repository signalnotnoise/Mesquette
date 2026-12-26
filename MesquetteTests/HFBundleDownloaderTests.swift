import MLX3DRuntime
import XCTest
@testable import Mesquette

final class HFBundleDownloaderTests: XCTestCase {

    func testPinnedRevision() {
        XCTAssertEqual(HFBundleDownloader.repoID, "signalNotNoise/shap-e-mlx")
        XCTAssertEqual(HFBundleDownloader.revision, "d71f70a09b9c03535188d006a719edda5c19a6eb")
    }

    func testTextScopeExcludesImageFamilies() {
        let globs = HFBundleDownloader.globs(for: .text)
        XCTAssertTrue(globs.contains("manifest.json"))
        XCTAssertTrue(globs.contains("text300m/*.bin"))
        XCTAssertFalse(globs.contains("clip_vision/*.bin"))
        XCTAssertFalse(globs.contains("image300m/*.bin"))
    }

    func testFullScopeIncludesImageFamilies() {
        let globs = HFBundleDownloader.globs(for: .full)
        XCTAssertTrue(globs.contains("clip_vision/*.bin"))
        XCTAssertTrue(globs.contains("image300m/*.bin"))
    }

    func testChecksumParsingAndScopeFilter() throws {
        let d = String(repeating: "a", count: 64)
        let text = """
        \(d)  manifest.json
        \(d)  text300m/w.bin
        \(d)  clip_vision/w.bin
        \(d)  validation/l2.log
        """
        let all = try HFBundleDownloader.checksumEntries(in: text)
        XCTAssertEqual(all.count, 4)
        let scoped = HFBundleDownloader.entries(all, within: .text)
        XCTAssertEqual(scoped.map(\.path), ["manifest.json", "text300m/w.bin"])
    }

    func testChecksumParsingRejectsMalformedLine() {
        XCTAssertThrowsError(try HFBundleDownloader.checksumEntries(in: "not-a-checksum-line"))
    }

    func testStampSatisfiesWeakerScope() {
        XCTAssertTrue(HFBundleDownloader.scope(.full, satisfies: .text))
        XCTAssertTrue(HFBundleDownloader.scope(.text, satisfies: .text))
        XCTAssertFalse(HFBundleDownloader.scope(.text, satisfies: .full))
    }

    func testTripoSRPinnedArtifacts() {
        XCTAssertEqual(HFBundleDownloader.tripoRepoID, "signalNotNoise/triposr-mlx")
        XCTAssertEqual(HFBundleDownloader.tripoRevision, "17a0c5286e2b2bb6fc9e3654ca31cfc9dc4b2041")
        XCTAssertEqual(HFBundleDownloader.tripoWeightsFile, "triposr_swift_ready.safetensors")
        XCTAssertEqual(HFBundleDownloader.tripoWeightsSHA256,
                       "83563625f39180f505a3ccb855e67b59b65989f6545015672465d7487c4bc2cb")
    }

    func testValidateCoverageRejectsEmptyManifest() {
        XCTAssertThrowsError(try HFBundleDownloader.validateCoverage(entries: [], scope: .full))
    }

    func testValidateCoverageRejectsMissingImageFamilyForFullScope() {
        let d = String(repeating: "a", count: 64)
        let textOnly = [
            HFBundleDownloader.ChecksumEntry(path: "manifest.json", digest: d),
            HFBundleDownloader.ChecksumEntry(path: "clip_text/w.bin", digest: d),
            HFBundleDownloader.ChecksumEntry(path: "text300m/w.bin", digest: d),
            HFBundleDownloader.ChecksumEntry(path: "diffusion/w.bin", digest: d),
            HFBundleDownloader.ChecksumEntry(path: "decoder_params/w.bin", digest: d),
            HFBundleDownloader.ChecksumEntry(path: "renderer/w.bin", digest: d),
        ]
        XCTAssertNoThrow(try HFBundleDownloader.validateCoverage(entries: textOnly, scope: .text))
        // The text->full upgrade must never be stamped off a text-only manifest.
        XCTAssertThrowsError(try HFBundleDownloader.validateCoverage(entries: textOnly, scope: .full))
    }

    func testVerifyRejectsCorruptedFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hf-bundle-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("manifest".utf8).write(to: dir.appendingPathComponent("manifest.json"))
        // SHA-256 of "manifest" is not all-zero; verification must fail closed.
        let sums = String(repeating: "0", count: 64) + "  manifest.json\n"
        try sums.write(to: dir.appendingPathComponent("checksums.sha256"), atomically: true, encoding: .utf8)
        do {
            try await HFBundleDownloader.verify(bundleURL: dir, scope: .text)
            XCTFail("expected checksum mismatch")
        } catch {
            // expected
        }
    }
}

@MainActor
final class ModelSelectionTests: XCTestCase {
    func testDefaultModelIsShapEOrPersisted() {
        let app = AppModel()
        XCTAssertTrue([AppGenerationModel.shapE, .tripoSR, .trellis2].contains(app.generationModel))
    }

    func testImageSettingsSnapshotAndResetAreModelSpecific() throws {
        let app = AppModel()
        let previous = app.generationModel
        defer { app.generationModel = previous }
        app.generationModel = .shapE
        app.inputMode = .image
        app.gridSize = 128
        app.batchSize = 4
        app.removeImageBackground = false
        app.enableLivePartials = true
        app.generationModel = .tripoSR
        app.tripoSettings = TripoSettings(
            gridSize: 192, imageSide: 384, foregroundPercent: 70,
            backgroundPercent: 40, threshold: 18, queryBatchSize: 2048, usesGPU: false
        )
        let snapshot = app.currentParamsSnapshot()
        app.resetGenerationParameters()
        XCTAssertEqual(app.tripoSettings, TripoSettings())
        XCTAssertEqual(snapshot.gridSize, 192)
        XCTAssertEqual(snapshot.batchSize, 1)
        XCTAssertFalse(snapshot.enableLivePartials)
        XCTAssertNil(snapshot.removeImageBackground)
        let options = try XCTUnwrap(snapshot.tripoSettings).meshOptions
        XCTAssertEqual(options.gridSize, 192)
        XCTAssertEqual(options.imageSide, 384)
        XCTAssertEqual(options.foregroundRatio, 0.70, accuracy: 0.001)
        XCTAssertEqual(options.background, 0.40, accuracy: 0.001)
        XCTAssertEqual(options.threshold, 18)
        XCTAssertEqual(options.queryBatchSize, 2048)
        XCTAssertFalse(options.useMetalMarchingCubes)
        XCTAssertFalse(options.applyForegroundCutout)
        app.generationModel = .shapE
        let shapE = app.currentParamsSnapshot()
        XCTAssertNil(shapE.tripoSettings)
        XCTAssertEqual(shapE.gridSize, 128)
        XCTAssertEqual(shapE.batchSize, 4)
        XCTAssertEqual(shapE.removeImageBackground, false)
        XCTAssertTrue(shapE.enableLivePartials)
    }

    func testPhotoSelectionAndTextRouting() {
        let app = AppModel()
        let previous = app.generationModel
        defer { app.generationModel = previous }
        app.originalInputImage = AppModel.InputImage()
        app.inputImage = AppModel.InputImage()
        app.generationModel = .tripoSR
        XCTAssertTrue(app.selectedImage === app.originalInputImage)
        app.generationModel = .shapE
        XCTAssertTrue(app.selectedImage === app.inputImage)
        app.removeImageBackground = false
        XCTAssertTrue(app.selectedImage === app.originalInputImage)
        app.generationModel = .tripoSR
        app.inputMode = .text
        XCTAssertEqual(app.generationModel, .shapE)
        XCTAssertNil(app.currentParamsSnapshot().tripoSettings)
    }

    func testSelectingTripoSRForcesImageMode() {
        let app = AppModel()
        app.generationModel = .shapE
        app.inputMode = .text
        app.generationModel = .tripoSR
        XCTAssertEqual(app.inputMode, .image)
        app.generationModel = .shapE  // restore persisted default for other tests
    }

    func testSelectingTRELLIS2ForcesImageModeAndSnapshotsSettings() {
        let app = AppModel()
        app.generationModel = .shapE
        app.inputMode = .text
        app.generationModel = .trellis2
        XCTAssertEqual(app.inputMode, .image)
        app.trellisSettings.pipeline = "512"
        let params = app.currentParamsSnapshot()
        XCTAssertEqual(params.trellisSettings?.pipeline, "512")
        XCTAssertNil(params.tripoSettings)
        XCTAssertEqual(params.batchSize, 1)
        app.resetGenerationParameters()
        XCTAssertEqual(app.trellisSettings.pipeline, "1024")  // standard preset
        app.qualityPreset = .high
        XCTAssertEqual(app.trellisSettings.pipeline, "1024_cascade")
        app.qualityPreset = .preview
        XCTAssertEqual(app.trellisSettings.pipeline, "512")
        app.qualityPreset = .standard
        XCTAssertEqual(app.trellisSettings.pipeline, "1024")
        app.generationModel = .shapE  // restore persisted default for other tests
    }
}

@MainActor
final class GenerationModelPersistenceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "MesquetteTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testLegacyTripoSRRawValueRestores() {
        defaults.set("triposr", forKey: "Mesquette.generationModel")
        XCTAssertEqual(AppModel.persistedGenerationModel(defaults: defaults), .tripoSR)
    }

    func testLegacyShapERawValueRestores() {
        defaults.set("shap-e", forKey: "Mesquette.generationModel")
        XCTAssertEqual(AppModel.persistedGenerationModel(defaults: defaults), .shapE)
    }

    func testCurrentRawValuesStillRestore() {
        defaults.set("tripoSR", forKey: "Mesquette.generationModel")
        XCTAssertEqual(AppModel.persistedGenerationModel(defaults: defaults), .tripoSR)
        defaults.set("shapE", forKey: "Mesquette.generationModel")
        XCTAssertEqual(AppModel.persistedGenerationModel(defaults: defaults), .shapE)
    }

    func testUnknownRawValueDefaultsToShapE() {
        defaults.set("nonsense", forKey: "Mesquette.generationModel")
        XCTAssertEqual(AppModel.persistedGenerationModel(defaults: defaults), .shapE)
    }

    func testRestoredTripoSRForcesImageModeAtInit() {
        let key = "Mesquette.generationModel"
        let previous = UserDefaults.standard.string(forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.set("triposr", forKey: key)
        let app = AppModel()
        XCTAssertEqual(app.generationModel, .tripoSR)
        XCTAssertEqual(app.inputMode, .image)
    }
}
