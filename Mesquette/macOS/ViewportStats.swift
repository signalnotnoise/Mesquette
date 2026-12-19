// macOS/ViewportStats.swift
// Mesquette — macOS only

#if os(macOS)
import Darwin
import os
import QuartzCore
import SceneKit
import SwiftUI

/// Immutable snapshot rendered by the macOS viewport performance HUD.
nonisolated struct ViewportStatsSnapshot: Equatable, Sendable {
    var fps: Double? = nil
    var memoryBytes: UInt64? = nil
    var entityCount: Int = 0
    var triangleCount: Int = 0

    static func formattedFPS(_ fps: Double?) -> String {
        guard let fps else { return "Idle" }
        return "\(Int(fps.rounded())) FPS"
    }

    static func formattedMemory(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        if bytes < 1_073_741_824 {
            return "\(Int((Double(bytes) / 1_048_576.0).rounded())) MB"
        }
        return String(format: "%.2f GB", Double(bytes) / 1_073_741_824.0)
    }

    static func formattedEntities(_ count: Int) -> String {
        count == 1 ? "1 mesh" : "\(count) meshes"
    }

    static func formattedTriangles(_ count: Int) -> String {
        if count < 1_000 { return "\(count)" }
        if count < 1_000_000 { return String(format: "%.1fK", Double(count) / 1_000.0) }
        return String(format: "%.2fM", Double(count) / 1_000_000.0)
    }
}

/// Sliding-window frame rate calculator over monotonic media timestamps.
nonisolated struct FrameRateTracker: Sendable {
    let windowDuration: CFTimeInterval
    let staleAfter: CFTimeInterval
    private var timestamps: [CFTimeInterval] = []

    init(windowDuration: CFTimeInterval = 0.5, staleAfter: CFTimeInterval = 0.75) {
        self.windowDuration = windowDuration
        self.staleAfter = staleAfter
    }

    mutating func recordFrame(at timestamp: CFTimeInterval) {
        if let last = timestamps.last, timestamp < last {
            timestamps.removeAll(keepingCapacity: true)
        }
        timestamps.append(timestamp)
        let cutoff = timestamp - windowDuration
        if let firstKeep = timestamps.firstIndex(where: { $0 >= cutoff }), firstKeep > 0 {
            timestamps.removeFirst(firstKeep)
        }
    }

    mutating func fps(at now: CFTimeInterval) -> Double? {
        let staleCutoff = now - staleAfter
        if let firstKeep = timestamps.firstIndex(where: { $0 >= staleCutoff }) {
            if firstKeep > 0 {
                timestamps.removeFirst(firstKeep)
            }
        } else {
            timestamps.removeAll(keepingCapacity: true)
        }
        guard let first = timestamps.first,
              let last = timestamps.last,
              timestamps.count >= 2,
              now - last <= staleAfter else {
            return nil
        }
        let span = last - first
        guard span > 0.0001 else { return nil }
        return Double(timestamps.count - 1) / span
    }

    mutating func reset() {
        timestamps.removeAll(keepingCapacity: true)
    }
}

/// Each viewport tracks its own SceneKit render events or Metal presentations.
// Thread-safe: all mutable state is guarded by OSAllocatedUnfairLock.
nonisolated final class ViewportRenderProbe: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    private let tracker = OSAllocatedUnfairLock(initialState: FrameRateTracker())

    nonisolated override init() {
        super.init()
    }

    nonisolated func renderer(_ renderer: any SCNSceneRenderer, willRenderScene scene: SCNScene, atTime time: TimeInterval) {
        recordFrame(at: CACurrentMediaTime())
    }

    nonisolated func recordFrame(at time: CFTimeInterval) {
        guard time > 0, time.isFinite else { return }
        tracker.withLock { $0.recordFrame(at: time) }
    }

    nonisolated func sampleFPS(at now: CFTimeInterval = CACurrentMediaTime()) -> Double? {
        tracker.withLock { $0.fps(at: now) }
    }

    nonisolated func reset() {
        tracker.withLock { $0.reset() }
    }
}

/// Reads the current process physical memory footprint (including unified GPU allocations).
nonisolated enum ProcessMemoryReader {
    nonisolated static func currentFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride
        )
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }
}

/// Polls FPS, process memory footprint, and visible scene mesh/triangle counts while active.
@MainActor @Observable
final class ViewportStatsModel {
    private(set) var snapshot = ViewportStatsSnapshot()
    let probe = ViewportRenderProbe()
    @ObservationIgnored weak var coordinator: Mac3DPreviewView.Coordinator?
    @ObservationIgnored private var pollTimer: Timer?

    func setActive(_ active: Bool) {
        if active {
            refresh()
            guard pollTimer == nil else { return }
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pollTimer = timer
        } else {
            pollTimer?.invalidate()
            pollTimer = nil
            probe.reset()
            let empty = ViewportStatsSnapshot()
            if snapshot != empty { snapshot = empty }
        }
    }

    func refresh() {
        let fps = probe.sampleFPS()
        let memory = ProcessMemoryReader.currentFootprintBytes()
        let counts = coordinator?.visibleMeshStats() ?? (entities: 0, triangles: 0)
        let next = ViewportStatsSnapshot(
            fps: fps,
            memoryBytes: memory,
            entityCount: counts.entities,
            triangleCount: counts.triangles
        )
        if next != snapshot { snapshot = next }
    }

    isolated deinit {
        pollTimer?.invalidate()
    }

    static func geometryCounts(of nodes: [SCNNode]) -> (entities: Int, triangles: Int) {
        var totalTriangles = 0
        for node in nodes {
            let geometry = node.childNode(withName: "sit-mesh", recursively: false)?.geometry ?? node.geometry
            guard let geometry else { continue }
            for element in geometry.elements {
                switch element.primitiveType {
                case .triangles:
                    totalTriangles += element.primitiveCount
                case .triangleStrip:
                    totalTriangles += max(0, element.primitiveCount)
                default:
                    break
                }
            }
        }
        return (nodes.count, totalTriangles)
    }
}

/// Translucent SwiftUI overlay pill showing live FPS, process RAM, and scene complexity.
struct ViewportStatsHUD: View {
    // Observe polling changes here so the window and renderers do not depend on them.
    let model: ViewportStatsModel
    private var snapshot: ViewportStatsSnapshot { model.snapshot }
    var splatCount: Int?

    private var fpsIndicatorColor: Color {
        guard let fps = snapshot.fps else { return Color.secondary.opacity(0.45) }
        if fps >= 50 { return Color.mqSuccess }
        if fps >= 30 { return Color.mqWarning }
        return Color.mqError
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.14))
            .frame(width: 1, height: 11)
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(fpsIndicatorColor)
                    .frame(width: 6, height: 6)
                Text(ViewportStatsSnapshot.formattedFPS(snapshot.fps))
                    .fontWeight(.medium)
            }

            divider

            HStack(spacing: 5) {
                Image(systemName: "memorychip")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(ViewportStatsSnapshot.formattedMemory(snapshot.memoryBytes))
            }

            divider

            if let splatCount {
                Label("\(ViewportStatsSnapshot.formattedTriangles(splatCount)) splats",
                      systemImage: "circle.hexagongrid.fill")
            } else {
                Image(systemName: "cube")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(ViewportStatsSnapshot.formattedEntities(snapshot.entityCount))
                Text("·")
                    .foregroundStyle(.secondary)
                Text("\(ViewportStatsSnapshot.formattedTriangles(snapshot.triangleCount)) tris")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                )
        )
        .allowsHitTesting(false)
    }
}
#endif
