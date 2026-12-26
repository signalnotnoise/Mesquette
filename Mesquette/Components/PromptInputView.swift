#if os(visionOS)
import SwiftUI
import os
import PhotosUI
import MLX3DRuntime

struct PromptInputView: View {
    @Bindable var appModel: AppModel
    @State private var selectedItem: PhotosPickerItem? = nil
    @State private var showPresets = false

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                Picker("Model", selection: $appModel.generationModel) {
                    Text("Shap-E").tag(AppGenerationModel.shapE)
                    Text("TripoSR").tag(AppGenerationModel.tripoSR)
                    Text("TRELLIS.2").tag(AppGenerationModel.trellis2)
                }
                .pickerStyle(.segmented)

                if appModel.generationModel == .shapE {
                    Picker("Input Mode", selection: $appModel.inputMode) {
                        Text("Text to 3D").tag(AppModel.InputMode.text)
                        Text("Image to 3D").tag(AppModel.InputMode.image)
                    }
                    .pickerStyle(.segmented)
                } else {
                    Label("Image to 3D", systemImage: "photo")
                }
            }
            .padding(.horizontal, 48)
            .disabled(appModel.isDirectorBusy || appModel.isProcessingImage)

            if appModel.inputMode == .text {
                textComposer
            } else {
                imageComposer
            }
        }
        .sheet(isPresented: $showPresets) {
            NavigationStack {
                PromptPresetPickerView(appModel: appModel, style: .expanded) {
                    showPresets = false
                }
                .padding(20)
                .navigationTitle("Ideas")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showPresets = false }
                            .fontWeight(.semibold)
                    }
                }
            }
            .frame(minWidth: 640, minHeight: 560)
        }
    }

    private var textComposer: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(
                "A blue sports car, a bakery at first light…",
                text: $appModel.prompt,
                axis: .vertical
            )
            .font(.title2)
            .lineLimit(3...8)
            .padding(18)
            .background(
                .ultraThinMaterial,
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.mqSeparator, lineWidth: 1)
            )
            .disabled(appModel.isDirectorBusy)
            .padding(.horizontal, 48)

            HStack(spacing: 12) {
                Button {
                    showPresets = true
                } label: {
                    Label("Browse ideas", systemImage: "square.grid.2x2")
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .frame(height: 48)
                }
                .buttonStyle(.bordered)
                .hoverEffect(.highlight)
                .disabled(appModel.isDirectorBusy)
                .help("Open the scene library, or invent one")

                if !appModel.prompt.isEmpty {
                    Button("Clear") {
                        appModel.prompt = ""
                    }
                    .buttonStyle(.borderless)
                    .disabled(appModel.isGenerating)
                }

                Spacer()

                Text("\(appModel.prompt.count) characters")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 48)
        }
    }

    private var imageComposer: some View {
        HStack(spacing: 16) {
            if let img = appModel.selectedImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onTapGesture(count: 2) {
                        appModel.showImagePreview = true
                    }
                    .popover(isPresented: $appModel.showImagePreview) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(minWidth: 400, minHeight: 400)
                            .padding()
                    }
            } else if appModel.isProcessingImage {
                ProgressView()
                    .frame(width: 88, height: 88)
            } else {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.largeTitle)
                    .foregroundStyle(.tertiary)
                    .frame(width: 88, height: 88)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(appModel.inputImage == nil
                     ? "Choose a photo of a single object on a simple background."
                     : appModel.imageSettingsSummary)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                PhotosPicker("Select Image", selection: $selectedItem, matching: .images)
                    .font(.title3)
                    .buttonStyle(.borderedProminent)
                    .tint(.mqAccent)
                    .foregroundStyle(Color.mqOnAccent)
                    .disabled(appModel.isGenerating || appModel.isProcessingImage)
            }

            Spacer()
        }
        .padding(.horizontal, 48)
        .onChange(of: selectedItem) { _, newItem in
            appModel.isProcessingImage = true
            Task {
                let pickedData: Data?
                do {
                    pickedData = try await newItem?.loadTransferable(type: Data.self)
                } catch {
                    Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.visionarydevops.Mesquette", category: "image").error("Image pick failed: \(error.localizedDescription, privacy: .private)")
                    pickedData = nil
                }
                if let data = pickedData,
                   let cgImage = await ContentViewModel.uprightPhoto(data) {
                    let uiImage = UIImage(cgImage: cgImage)
                    var finalImg = uiImage
                    do {
                        if let stripped = try await ImageBackgroundRemoval.removeBackground(from: cgImage) {
                            finalImg = UIImage(cgImage: stripped)
                        }
                    } catch {
                        Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.visionarydevops.Mesquette", category: "image").error("Background removal failed: \(error.localizedDescription, privacy: .private)")
                    }
                    await MainActor.run {
                        appModel.originalInputImage = uiImage
                        appModel.inputImage = finalImg
                        appModel.isProcessingImage = false
                    }
                } else {
                    await MainActor.run { appModel.isProcessingImage = false }
                }
            }
        }
    }
}
#endif
