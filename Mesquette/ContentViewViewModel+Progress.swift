// ContentViewViewModel+Progress.swift
// Mesquette — Split from ContentViewViewModel.swift verbatim (pure code motion).

import SwiftUI
import RealityKit
import MLX3DRuntime
import ShapERuntime
import MLX
#if canImport(UIKit)
import UIKit
#endif

extension ContentViewModel {

    func phaseWeight(_ phase: String) -> Int {
        switch phase {
        case "embedding": return 0
        case "sampling": return 1
        case "projecting": return 2
        // Final extract sub-stages (in order)
        case "volume": return 3
        case "meshing": return 4
        case "colors": return 5
        case "resolving": return 6
        case "extracting": return 3 // legacy single-shot extract
        // TRELLIS.2 emits its own ordered stage names (TRELLIS2GenerationProgress).
        case "conditioning": return 10
        case "sparse-structure": return 11
        case "sparse-decode": return 12
        case "shape": return 13
        case "cascade-upsample": return 14
        case "cascade-shape": return 15
        case "texture": return 16
        case "shape-decode": return 17
        case "mesh-extraction": return 18
        case "texture-decode": return 19
        default: return -1
        }
    }

    func phaseLabel(_ phase: String, step: Int, total: Int) -> String {
        switch phase {
        case "embedding":
            return "Embedding"
        case "sampling":
            return total > 1 ? "Sampling \(step)/\(total)" : "Sampling"
        case "projecting":
            return "Projecting latent"
        case "volume":
            return total > 1 ? "Volume sample \(step)/\(total)" : "Sampling volume"
        case "meshing":
            return total > 1 ? "Meshing \(step)/\(total)" : "Building mesh"
        case "colors":
            return total > 1 ? "Vertex colors \(step)/\(total)" : "Vertex colors"
        case "resolving":
            return "Finalizing geometry"
        case "extracting":
            return "Extracting mesh"
        case "conditioning":
            return total > 1 ? "Conditioning \(step)/\(total)" : "Conditioning on image"
        case "sparse-structure":
            return total > 1 ? "Sparse structure \(step)/\(total)" : "Building sparse structure"
        case "sparse-decode":
            return "Decoding sparse structure"
        case "shape":
            return total > 1 ? "Shaping mesh \(step)/\(total)" : "Shaping mesh"
        case "cascade-upsample":
            return "Upsampling shape"
        case "cascade-shape":
            return total > 1 ? "Refining shape \(step)/\(total)" : "Refining shape"
        case "texture":
            return total > 1 ? "Sampling texture \(step)/\(total)" : "Sampling texture"
        case "shape-decode":
            return total > 1 ? "Decoding shape \(step)/\(total)" : "Decoding shape"
        case "mesh-extraction":
            return "Extracting mesh"
        case "texture-decode":
            return total > 1 ? "Decoding texture \(step)/\(total)" : "Decoding texture"
        default:
            return "Generating"
        }
    }

    /// Maps phase + step into a monotonic-ish 0…1 overall progress for the UI bar.
    ///
    /// Spans: embed 0–5%, sample 5–70%, project 70–75%,
    /// volume 75–90%, meshing 90–93%, colors 93–98%, resolve 98–100%.
    func overallProgress(phase: String, currentStep: Int, totalSteps: Int) -> Double {
        let safeTotal = max(totalSteps, 1)
        let local = min(1.0, max(0.0, Double(currentStep) / Double(safeTotal)))
        switch phase {
        case "embedding":
            return 0.05 * local
        case "sampling":
            return 0.05 + 0.65 * local
        case "projecting":
            return 0.70 + 0.05 * local
        case "volume":
            return 0.75 + 0.15 * local
        case "meshing":
            return 0.90 + 0.03 * local
        case "colors":
            return 0.93 + 0.05 * local
        case "resolving":
            return 0.98 + 0.02 * local
        case "extracting":
            return 0.75 + 0.25 * local
        case "conditioning":
            return 0.02 * local
        case "sparse-structure":
            return 0.02 + 0.06 * local
        case "sparse-decode":
            return 0.08 + 0.02 * local
        case "shape":
            return 0.10 + 0.22 * local
        case "cascade-upsample":
            return 0.32 + 0.04 * local
        case "cascade-shape":
            return 0.36 + 0.19 * local
        case "texture":
            return 0.55 + 0.20 * local
        case "shape-decode":
            return 0.75 + 0.08 * local
        case "mesh-extraction":
            return 0.83 + 0.07 * local
        case "texture-decode":
            return 0.90 + 0.08 * local
        default:
            return appProgressFloor(for: phase)
        }
    }

    func appProgressFloor(for phase: String) -> Double {
        switch phaseWeight(phase) {
        case 0: return 0.0
        case 1: return 0.05
        case 2: return 0.70
        case 3: return 0.75
        case 4: return 0.90
        case 5: return 0.93
        case 6: return 0.98
        case 10: return 0.0
        case 11: return 0.02
        case 12: return 0.08
        case 13: return 0.10
        case 14: return 0.32
        case 15: return 0.36
        case 16: return 0.55
        case 17: return 0.75
        case 18: return 0.83
        case 19: return 0.90
        default: return 0.0
        }
    }
}
