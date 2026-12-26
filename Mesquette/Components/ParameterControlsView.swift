//
//  ParameterControlsView.swift
//  Mesquette
//
//  Created by Alexander Otero on 4/24/26.
//
//  Design principles applied (think.design visionOS guide):
//   • Glass / translucent material — lets the real world show through
//   • Bolder typography — readable against complex real-world backgrounds
//   • ≥44–60pt interactive targets — accommodates eye-tracking precision
//   • Hover-effect state indicators — system highlights on gaze
//   • Scrollable body + sticky chrome so controls never clip in a window
//   • Essentials first; advanced folded away until needed

import SwiftUI
import MLX3DRuntime

// MARK: - Presentation style

/// How the parameter panel is hosted.
enum ParameterControlsStyle: Sendable {
    /// Standalone glass panel (inline / ornament-style).
    case panel
    /// Hosted inside a system sheet — no double glass; fills available height.
    case sheet
}

// MARK: - Main panel

struct ParameterControlsView: View {
    @Bindable var appModel: AppModel
    var style: ParameterControlsStyle = .panel

    /// Query-batch options offered as discrete steps.
    private let batchOptions: [Int] = [512, 1024, 2048, 4096, 8192]
    /// Output batch size options offered as discrete steps.
    private let outputBatchOptions: [Int] = [1, 2, 4]
    /// Marching-cubes grid resolution (Preview 48 … High 128 … up to 512).
    private let gridSizeRange: ClosedRange<Double> = 32...512

    @State private var showAdvanced: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Sheet uses the navigation title; panel keeps its own chrome header.
            if style == .panel {
                header
                Divider().padding(.horizontal, 20)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if appModel.inputMode == .text {
                        essentialsSection

                        SpatialDivider()

                        advancedSection
                    } else {
                        ImageModelControls(appModel: appModel)
                    }

                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: style == .panel ? 420 : .infinity)

            Divider().padding(.horizontal, 20)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: style == .sheet ? .infinity : nil, alignment: .top)
#if os(visionOS)
        .modifier(ParameterPanelChrome(style: style))
#else
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
#endif
        .disabled(appModel.isGenerating)
    }

    // MARK: - Header / footer

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "slider.horizontal.3")
                .font(.title2)
                .foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Generation Parameters")
                    .font(.title2)
                    .fontWeight(.semibold)
                Text(appModel.isGenerating ? "Locked while generating" : "Quality first · fine-tune below")
                    .font(.caption)
                    .foregroundStyle(Color.mqTextSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 16)
    }

    private var footer: some View {
        Button {
            appModel.resetGenerationParameters()
            showAdvanced = false
        } label: {
            Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
                .font(.subheadline)
                .fontWeight(.medium)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
        }
        .buttonStyle(.borderless)
        .disabled(appModel.isGenerating)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Essentials (always visible)

    private var essentialsSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionLabel("Essentials")

            SpatialPickerRow(
                icon: "speedometer",
                title: "Quality",
                subtitle: appModel.qualityPreset.subtitle,
                options: QualityPreset.allCases,
                selection: $appModel.qualityPreset,
                label: { $0.title },
                disabled: appModel.isGenerating
            )

            SpatialDivider()

            SpatialSliderRow(
                icon: "dial.high",
                title: "Guidance Scale",
                subtitle: "Prompt adherence strength",
                value: $appModel.guidanceScale,
                range: 1.0...30.0,
                displayValue: String(format: "%.1f", appModel.guidanceScale),
                disabled: appModel.isGenerating
            )

            SpatialDivider()

            SpatialSliderRow(
                icon: "waveform.path.ecg",
                title: "Inference Steps",
                subtitle: "Diffusion sampling iterations",
                value: Binding(
                    get: { Double(appModel.numInferenceSteps) },
                    set: { appModel.numInferenceSteps = max(4, Int($0.rounded())) }
                ),
                range: 4.0...256.0,
                displayValue: "\(appModel.numInferenceSteps)",
                disabled: appModel.isGenerating
            )
        }
    }

    // MARK: - Advanced (collapsed by default)

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 20) {
                SpatialPickerRow(
                    icon: "square.grid.2x2",
                    title: "Output Batch Size",
                    subtitle: "Number of variations to generate",
                    options: outputBatchOptions,
                    selection: $appModel.batchSize,
                    label: { "\($0)" },
                    disabled: appModel.isGenerating
                )

                SpatialDivider()

                SpatialSliderRow(
                    icon: "cube.transparent",
                    title: "Grid Resolution",
                    subtitle: "Marching-cubes voxel grid (32–512)",
                    value: Binding(
                        get: { Double(appModel.gridSize) },
                        set: {
                            appModel.gridSize = max(32, min(512, Int($0.rounded())))
                        }
                    ),
                    range: gridSizeRange,
                    displayValue: "\(appModel.gridSize)",
                    disabled: appModel.isGenerating
                )

                SpatialDivider()

                SpatialPickerRow(
                    icon: "memorychip",
                    title: "Query Batch",
                    subtitle: "GPU occupancy queries per pass",
                    options: batchOptions,
                    selection: $appModel.queryBatchSize,
                    label: { $0 >= 1024 ? "\($0 / 1024)K" : "\($0)" },
                    disabled: appModel.isGenerating
                )

                SpatialDivider()

                SpatialSeedRow(
                    seed: $appModel.seed,
                    disabled: appModel.isGenerating
                )

                SpatialDivider()

                SpatialToggleRow(
                    icon: "square.stack.3d.forward.dottedline",
                    title: "Live Partials",
                    subtitle: "Preview meshes during sampling (slower, higher GPU risk)",
                    isOn: $appModel.enableLivePartials,
                    disabled: appModel.isGenerating
                )

                SpatialToggleRow(
                    icon: "cpu",
                    title: "GPU Final Extract",
                    subtitle: "Metal marching cubes for the final mesh only",
                    isOn: $appModel.usesGPU,
                    disabled: appModel.isGenerating
                )
            }
            .padding(.top, 16)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.body)
                    .foregroundStyle(Color.mqTextSecondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Advanced")
                        .font(.headline)
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                    Text(showAdvanced
                         ? "Batch, grid, seed, and extract options"
                         : advancedSummary)
                        .font(.caption)
                        .foregroundStyle(Color.mqTextSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .frame(minHeight: 44)
        }
#if os(visionOS)
        .hoverEffect(.highlight)
#endif
    }

    private var advancedSummary: String {
        let partials = appModel.enableLivePartials ? "partials on" : "partials off"
        let gpu = appModel.usesGPU ? "GPU extract" : "CPU extract"
        return "Batch \(appModel.batchSize) · grid \(appModel.gridSize) · seed \(appModel.seed) · \(gpu) · \(partials)"
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption)
            .fontWeight(.semibold)
            .foregroundStyle(Color.mqTextSecondary)
            .tracking(0.6)
    }
}

// MARK: - Chrome (visionOS)

#if os(visionOS)
private struct ParameterPanelChrome: ViewModifier {
    let style: ParameterControlsStyle

    func body(content: Content) -> some View {
        switch style {
        case .panel:
            content
                .glassBackgroundEffect()
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        case .sheet:
            // System sheet already provides material; keep content plain.
            content
        }
    }
}
#endif

// MARK: - Spatial slider row

/// A single labelled slider row sized for eye-tracking comfort.
private struct SpatialSliderRow: View {
    let icon: String
    let title: String
    let subtitle: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let displayValue: String
    let disabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(Color.mqTextSecondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .fontWeight(.semibold)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.mqTextSecondary)
                }

                Spacer(minLength: 8)

                Text(displayValue)
                    .font(.title3)
                    .fontWeight(.bold)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }

            Slider(value: $value, in: range)
                .frame(minHeight: 32)
                .disabled(disabled)
                .tint(.mqAccent)
        }
    }
}

// MARK: - Spatial picker row

/// A segmented-style picker row for discrete options.
private struct SpatialPickerRow<Option: Hashable>: View {
    let icon: String
    let title: String
    let subtitle: String
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    let disabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(Color.mqTextSecondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .fontWeight(.semibold)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.mqTextSecondary)
                }

                Spacer(minLength: 8)

                Text(label(selection))
                    .font(.title3)
                    .fontWeight(.bold)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }

            HStack(spacing: 4) {
                ForEach(options, id: \.self) { option in
                    SpatialSegmentButton(
                        label: label(option),
                        isSelected: selection == option,
                        disabled: disabled
                    ) {
                        selection = option
                    }
                }
            }
            .frame(height: 52)
        }
    }
}

// MARK: - Spatial segment button

/// Individual segment with visionOS hover-effect and nested corner radius.
private struct SpatialSegmentButton: View {
    let label: String
    let isSelected: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.headline)
                .fontWeight(isSelected ? .bold : .regular)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isSelected
                              ? AnyShapeStyle(.regularMaterial)
                              : AnyShapeStyle(.ultraThinMaterial))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? Color.mqSeparator
                                : Color.clear,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
#if os(visionOS)
        .hoverEffect(.highlight)
#endif
        .animation(.easeInOut(duration: 0.15), value: isSelected)
    }
}

// MARK: - Spatial seed row

/// Seed control: shows current value, a stepper, and a dice button to randomise.
private struct SpatialSeedRow: View {
    @Binding var seed: Int
    let disabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "dice")
                    .font(.body)
                    .foregroundStyle(Color.mqTextSecondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Noise Seed")
                        .font(.headline)
                        .fontWeight(.semibold)
                    Text("Base seed; batch uses seed, seed+1, …")
                        .font(.caption)
                        .foregroundStyle(Color.mqTextSecondary)
                }

                Spacer(minLength: 8)

                Text("\(seed)")
                    .font(.title3)
                    .fontWeight(.bold)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }

            HStack(spacing: 4) {
                SpatialSegmentButton(label: "−", isSelected: false, disabled: disabled) {
                    seed = max(0, seed - 1)
                }
                SpatialSegmentButton(label: "+", isSelected: false, disabled: disabled) {
                    seed += 1
                }
                SpatialSegmentButton(label: "+10", isSelected: false, disabled: disabled) {
                    seed += 10
                }
                Button {
                    seed = Int.random(in: 0...999_999)
                } label: {
                    Label("Random", systemImage: "shuffle")
                        .font(.headline)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AnyShapeStyle(.ultraThinMaterial))
                        )
                }
                .buttonStyle(.plain)
                .disabled(disabled)
#if os(visionOS)
                .hoverEffect(.highlight)
#endif
            }
            .frame(height: 52)
        }
    }
}

// MARK: - Spatial toggle row

private struct SpatialToggleRow: View {
    let icon: String
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    let disabled: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(Color.mqTextSecondary)
                    .frame(width: 22)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .fontWeight(.semibold)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.mqTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(disabled)
        .tint(.mqAccent)
        .frame(minHeight: 44)
    }
}

// MARK: - Subtle divider

private struct SpatialDivider: View {
    var body: some View {
        Divider()
            .opacity(0.4)
    }
}

// MARK: - Preview

#Preview {
    ParameterControlsView(appModel: AppModel(), style: .panel)
        .frame(width: 500)
        .padding(40)
        .environment(AppModel())
}


/// Common controls for photo generation in every shell.
struct ImageModelControls: View {
    @Bindable var appModel: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if appModel.generationModel == .trellis2 {
                trellisControls
            } else if appModel.generationModel == .tripoSR {
                tripoControls
            } else {
                shapEControls
            }

            if appModel.generationModel != .trellis2 {
            Divider()
            let tripo = appModel.generationModel == .tripoSR
            let grid = tripo ? $appModel.tripoSettings.gridSize : $appModel.gridSize
            integerSlider("Mesh grid", grid, range: 32...512, suffix: "³")
            HStack {
                ForEach([64, 128, 256, 512], id: \.self) { size in
                    Button("\(size)³") { grid.wrappedValue = size }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Set mesh grid to \(size) cubed")
                }
            }
            if grid.wrappedValue > 256 {
                Text("Large grids use much more memory. Try 128³ or 256³ if generation stops.")
                    .font(.caption).foregroundStyle(Color.mqWarning)
            }
            Picker("Query batch", selection: tripo ? $appModel.tripoSettings.queryBatchSize : $appModel.queryBatchSize) {
                ForEach([512, 1024, 2048, 4096, 8192], id: \.self) { size in
                    Text("\(size)").tag(size)
                }
#if os(macOS) && DEBUG
                if !tripo { Text("16,384").tag(16_384) }
#endif
            }
            .pickerStyle(.menu)
            Toggle("GPU final extract", isOn: tripo ? $appModel.tripoSettings.usesGPU : $appModel.usesGPU)
#if !os(visionOS)
            Button("Reset \(tripo ? "TripoSR" : "Shap-E") settings") {
                appModel.resetGenerationParameters()
            }
#endif
            }
        }
        .toggleStyle(.switch)
        .disabled(appModel.isGenerating || appModel.isProcessingImage)
    }

    private var trellisControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("TRELLIS.2 PBR generation", systemImage: "cube")
                .font(.headline)
            Picker("Pipeline", selection: $appModel.trellisSettings.pipeline) {
                Text("512").tag("512")
                Text("1024").tag("1024")
                Text("1024 cascade").tag("1024_cascade")
            }
            .pickerStyle(.segmented)
            Text("The Quality preset picks the pipeline (Preview 512 · Standard 1024 · High 1024 cascade); this picker overrides it. Higher pipelines are sharper but slower and use much more memory (cascade peaked near 32 GB in validation). 512 is the safe choice on smaller machines.")
                .font(.caption).foregroundStyle(.secondary)
            Text("First use downloads the 8 GB Q8 bundle. The DINOv3 conditioner is Meta-gated: your own Hugging Face token must be in the HF_TOKEN environment variable, and your account needs Meta's approval.")
                .font(.caption).foregroundStyle(.secondary)
#if !os(visionOS)
            Button("Reset TRELLIS.2 settings") {
                appModel.resetGenerationParameters()
            }
#endif
        }
    }

    private var tripoControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("TripoSR reconstruction", systemImage: "cube")
                .font(.headline)
            Picker("Image size", selection: $appModel.tripoSettings.imageSide) {
                ForEach([256, 384, 512], id: \.self) { size in
                    Text("\(size) px").tag(size)
                }
            }
            .pickerStyle(.segmented)
            integerSlider("Subject fill", $appModel.tripoSettings.foregroundPercent, range: 50...100, suffix: "%")
            integerSlider("Background gray", $appModel.tripoSettings.backgroundPercent, range: 0...100, suffix: "%")
            Text("The subject is centered on a square background. 0% is black and 100% is white.")
                .font(.caption).foregroundStyle(.secondary)
            integerSlider("Surface threshold", $appModel.tripoSettings.threshold, range: 1...50)
            Text("Lower values retain more geometry. Higher values trim faint surfaces.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var shapEControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Shap-E · 224 px input", systemImage: "photo")
                .font(.headline)
            Toggle("Remove background", isOn: $appModel.removeImageBackground)
            Text("Shap-E center-crops the photo. Keep the subject near the middle.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("Guidance")
                Spacer()
                Text(appModel.guidanceScale, format: .number.precision(.fractionLength(1)))
                    .monospacedDigit()
            }
            Slider(value: $appModel.guidanceScale, in: 1...30, step: 0.1) { Text("Guidance") }
            integerSlider("Inference steps", $appModel.numInferenceSteps, range: 4...256)
            Picker("Variations", selection: $appModel.batchSize) {
                ForEach([1, 2, 4], id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.menu)
            HStack {
                Text("Seed")
                TextField("Seed", value: $appModel.seed, format: .number)
                    .textFieldStyle(.roundedBorder)
                Button("Random") { appModel.seed = Int.random(in: 0...999_999) }
            }
            Toggle("Live partials", isOn: $appModel.enableLivePartials)
        }
    }

    private func integerSlider(_ title: String, _ value: Binding<Int>,
                               range: ClosedRange<Double>, suffix: String = "") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value.wrappedValue)\(suffix)").monospacedDigit()
            }
            Slider(value: Binding(get: { Double(value.wrappedValue) },
                                  set: { value.wrappedValue = Int($0.rounded()) }),
                   in: range, step: 1) { Text(title) }
                .accessibilityValue("\(value.wrappedValue)\(suffix)")
        }
    }
}
