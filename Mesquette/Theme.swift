// Resolve catalog colors before assigning them to SceneKit materials.
#if os(macOS)
import AppKit
import SwiftUI

extension ColorScheme {
    func studioColor(_ color: NSColor) -> NSColor {
        var resolved = color
        NSAppearance(named: self == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }
}
#endif
