import SwiftUI
import MLX3DRuntime

struct GenerateButtonView: View {
    @Bindable var appModel: AppModel
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Text(appModel.generationModel == .tripoSR ? "Generate with TripoSR" : "Generate 3D Model")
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
