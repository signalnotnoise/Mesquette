import SwiftUI
import MLX3DRuntime

struct GenerateButtonView: View {
    @Bindable var appModel: AppModel
    let action: () -> Void

    private var title: String {
        switch appModel.generationModel {
        case .tripoSR: "Generate with TripoSR"
        case .trellis2: "Generate with TRELLIS.2"
        default: "Generate 3D Model"
        }
    }
    
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.title2)
                .fontWeight(.semibold)
                .padding(.horizontal, 40)
                .padding(.vertical, 15)
        }
        .buttonStyle(.borderedProminent)
        .tint(.mqAccent)
        .foregroundStyle(Color.mqOnAccent)
        .controlSize(.large)
#if os(visionOS)
        .hoverEffect(.highlight)
#endif
        .disabled(
            appModel.isDirectorBusy || appModel.isProcessingImage
                || (appModel.inputMode == .text
                    ? appModel.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    : appModel.inputImage == nil)
        )
    }
}
