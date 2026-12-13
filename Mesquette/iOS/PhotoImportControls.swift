#if os(iOS)
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import os

struct PhotoImportControls: View {
    let appModel: AppModel
    let title: String
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var importFailed = false

    var body: some View {
        HStack {
            Button { showPhotos = true } label: {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button { showFiles = true } label: {
                Label("Choose image from Files", systemImage: "folder")
                    .labelStyle(.iconOnly)
            }
        }
        .disabled(appModel.isGenerating || appModel.isProcessingImage)
        .sheet(isPresented: $showPhotos) {
            SinglePhotoPicker { provider in
                showPhotos = false
                guard let provider else { return }
                appModel.isProcessingImage = true
                // One representation request per selection, with no progress observers.
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                    Task { @MainActor in
                        await finishImport(data, error: error)
                    }
                }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image]) { result in
            if case .failure(let error) = result, (error as? CocoaError)?.code == .userCancelled { return }
            appModel.isProcessingImage = true
            Task {
                do {
                    let data = try await Self.readImage(result.get())
                    await finishImport(data, error: nil)
                } catch {
                    await finishImport(nil, error: error)
                }
            }
        }
        .alert("Couldn’t open image", isPresented: $importFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try another image or choose a saved copy from Files.")
        }
    }

    @concurrent private static func readImage(_ url: URL) async throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }

    private func finishImport(_ data: Data?, error: Error?) async {
        defer { appModel.isProcessingImage = false }
        let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Mesquette", category: "image")
        guard let data, let original = UIImage(data: data) else {
            if let error { logger.error("Image import failed: \(error.localizedDescription)") }
            importFailed = true
            return
        }
        var preview = original
        if let image = original.cgImage {
            do {
                if let stripped = try await ImageBackgroundRemoval.removeBackground(from: image) {
                    preview = UIImage(cgImage: stripped)
                }
            } catch {
                logger.error("Background removal failed: \(error.localizedDescription)")
            }
        }
        appModel.originalInputImage = original
        appModel.inputImage = preview
    }
}

private struct SinglePhotoPicker: UIViewControllerRepresentable {
    let onSelection: (NSItemProvider?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSelection) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onSelection: (NSItemProvider?) -> Void
        init(_ onSelection: @escaping (NSItemProvider?) -> Void) { self.onSelection = onSelection }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onSelection(results.first?.itemProvider)
        }
    }
}
#endif
