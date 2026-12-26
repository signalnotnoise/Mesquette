# 3D & Export

Viewport, camera, mesh presentation, and file export. Placement math that
*decides* positions lives in the Director (`DirectorLayoutEngine`); this
subsystem only realizes them. Topology: [`docs/knowledge-graph.md`](../knowledge-graph.md) §10.

## Purpose & Boundary

- Owns: turning `MeshResult` tensors into renderable geometry on three
  renderers, the table/camera rigs, pin interaction visuals, and OBJ/USDZ
  export (`MeshExporter`).
- Renderers: SceneKit on macOS+iOS (`SceneKitStudio` shared,
  `Mac3DPreviewView`/`IPad3DPreviewView` hosts), RealityKit on visionOS
  (`ShapEMeshAdapter` + `ImmersiveStudio`/`ImmersiveView`).
- Does not own: which mesh goes where (Director), record lifecycle
  (Architecture), or sit/scale decisions — it consumes
  `GenerationRecord.offset{X,Y,Z}`, `placementScale`, `footprintRadius`.
- `Packages/RealityKitContent` is static table scenery only; generated
  meshes never enter it.

## TRELLIS.2 materials

The project enables `MLX_PBR` and `HYBRID_LOD` through HybridMetal.xcconfig.
The released TRELLIS.2 0.2.0 provider uses MLX3DRuntime 0.6.0 and
HybridMetal 0.2.0 renders the resulting materials. No local overrides are
needed for these three dependencies.

`GenerationSessionStore.prepareTrellisMesh` converts native positions and
normals from (x, y, z) to (x, z, −y) in the preview tensors. Bounds use the
same table coordinates. Triangle winding and node transforms stay unchanged.
Combined Metal applies its usual table-to-world transform. The app validates
the material data and keeps
the original material mesh on the final in-memory record. SceneKit uses linear
RGBA and a pair of scalar coordinates sampling a two-texel grayscale ramp for
metallic and roughness. This covers TRELLIS.2's single vertex material. Texture
maps and material subsets are available in combined Metal and history USDZ. The temporary
preview plist, OBJ, immersive color atlas and MCP viewport
snapshot do not carry the full material. Export USDZ from history to retain it.
The runtime converts native Z-up coordinates to Y-up at export.

In the Mac combined view, the renderer selects detail per instance. The
generation actor prepares validated triangle buffers once, sharing positions
and indices with the preview. Raw sRGB, opacity, metallic, roughness, normals,
authored UVs, face material IDs, occlusion and emission survive the bridge
when provided. SceneKit ramp coordinates are excluded. The bridge maps each runtime material to a
`TriangleMaterial` in the same order, preserving face IDs and shared PNG indices.
Base color and emission textures use sRGB. Scalar maps select a linear R, G, B
or A channel. Normal scale, occlusion strength, factors, alpha mode and mask
cutoff travel with each material. TRELLIS.2 currently supplies vertex colors,
metallic, roughness and opacity under a single blend material. A mesh with
no PBR data stays on the legacy path. A completed LOD requests a redraw even when
paused. Captures bypass simplified levels and history export uses the source.

## Core Contracts & Invariants

- **Coordinate space, everywhere:** meters on a table, **+X right, +Z
  toward the user, Y up**. Pin/record offsets, `DirectorLayoutEngine`
  output, SceneKit placement, and visionOS staging all share it. The
  runtime's `MeshResult` vertices are consumed as-is — no axis swap at
  this layer; if a mesh looks rotated, that's Shap-E's rest pose.
- **Never pose the mesh.** `SceneKitStudio.applyTablePose` and
  `replaceGeometry` deliberately never write wrapper `eulerAngles`;
  the only rotation is the user's lock-drag on the wrapper. Compile-time
  `rotationY` from templates is data, not applied pose correction.
- **Local mesh alignment.** `alignMesh` offsets the `sit-mesh` child using
  its geometry's XZ center and lowest Y for floor models or center Y for
  airborne pins. The wrapper keeps an identity pivot so scale and rotation
  apply to the offset as well as the vertices. Mesh replacement recomputes
  the offset from raw geometry and preserves the wrapper transform.
- **Legacy mesh colors.** Meshes carry an optional `RGBA`
  vertex channel (`Float` ×4/vertex). SceneKit shades it natively
  (`SCNGeometrySource` `.color`). RealityKit cannot, so
  `ShapEMeshAdapter` bakes per-triangle colors into a texture atlas
  (non-indexed expansion, 2×2 block per triangle) — vertex counts and
  texture memory explode accordingly; partial meshes skip colors.
- **All face indices pass `MeshExporter.validatedFaceIndices`** (shared by
  export and the visionOS adapter): exact `UInt32` conversion, rejects
  negatives/overflow/non-triples/out-of-range. Faces arrive as Int32 or
  Int64 tensors — any other dtype is an error, never a guess.
- **Export is format-by-extension, data-only** (`MeshExporter.export`):
  `.obj` → OBJ + companion MTL, `.usdz` → ModelIO `MDLAsset`. OBJ colors
  are lossy by design: only the average albedo lands in the MTL `Kd`;
  USDZ keeps per-vertex RGB via the MDL color attribute and uses
  `TriangleColorAtlas` to bind a PNG to the preview material for Quick Look. Export samples barycentric colors on an even grid with a one-texel gutter. Dense meshes use fewer intervals to limit memory. Share/save of OBJ
  must go through `packageWavefrontExport` (store-only ZIP of OBJ+MTL).
- **Exports use the raw mesh**, not table placement: no pin offset, scale,
  or sit is baked in. Placement lives on the record.

## Key Design Decisions

- **Custom camera rig instead of `allowsCameraControl`.**
  `StudioCameraRig` (orbit/top/walk) exists because SceneKit's turntable
  pins its target at the origin and loses pitch near the pole. The rig is
  a pure `nonisolated` value type; `SceneKitStudio.apply` is the only
  place it touches `SCNNode`s, which is what makes it unit-testable.
- **Signature-driven scene sync.** Preview hosts hash records+pins
  (`sceneSignature`) and rebuild/sync nodes only on change; pin markers
  are diffed by `pinID`. Rebuilding SceneKit geometry per SwiftUI update
  was the failure mode this avoids.
- **visionOS mirrors, doesn't re-plan.** `ImmersiveViewModel.sync` stages
  records onto the glass table with the same feet-vs-center rule
  (`plantedPosition`) and re-reads `AppModel` if a sync is requested
  mid-sync (`needsResync` loop) instead of dropping updates.
- **Shading modes are material-only**: flat = derivative-normal shader
  modifier, wireframe = `fillMode .lines`. Geometry is never rebuilt to
  change shading.

## Concurrency, Memory & Platform Constraints

- SceneKit/RealityKit work happens on the main actor via SwiftUI update
  cycles; `StudioCameraRig` math is `nonisolated` so tests/harnesses can
  call it anywhere.
- Geometry buffers are built once in `SceneKitStudio.makeGeometry`
  (shared macOS/iOS, tensor `Data` in place, no per-vertex copy); the visionOS bake allocates ~3× expanded verts
  plus texture — the memory ceiling for large meshes is visionOS.
- `MeshExporter` is a `nonisolated` pure-data path (safe off-main), but
  it still materializes full `[Float]`/`[UInt32]` arrays; don't call it
  per-frame or on partials.
- Camera specifics differ per shell only in input plumbing (drag, scroll,
  gestures in the preview hosts); framing math (`frame`, `worldBounds`
  over all 8 bbox corners) is shared. Floor sits at y = −0.01 to avoid
  z-fighting with grounded meshes.

## Known Gotchas / Do Not Break

- Removing the `sit-mesh` child or writing geometry onto the wrapper
  breaks lock-drag rotation and partial-mesh swaps simultaneously.
- `apply(_:to:SCNView)` silently no-ops if the camera node isn't in the
  scene yet (`cameraInScene`); install order (`install(in:)` before
  first frame) matters.
- RealityKit color bake's fourth texel (`c1+c2−c0`) is load-bearing for
  bilinear barycentric interpolation — "simplifying" it to an average
  visibly shifts colors. UV-atlas-by-vertex-index was the previous bug.
- `UTType.usdz` must not be redeclared (infinite recursion is documented
  in `MeshExportFormat.contentType`); OBJ has no system type and uses a
  filename-extension fallback.
- Model I/O can reject direct USDZ export even in the app. Write a
  temporary binary USD layer and package it uncompressed as `mesh.usdc`
  behind a Y-up USDA root declaring one meter per mesh unit. Align all payloads to 64 bytes. The final write is atomic.
- Walk mode keeps the eye when leaving orbit (`adoptView`); top view
  snaps pitch to 86° without moving the pivot. Both are tested —
  changing rig math without updating `StudioCameraTests` will drift.

## Verification

- `StudioCameraTests` — home/top/walk pitch clamps, no flip past zenith,
  frame-centers-pivot, eye-height walk framing (pure math, no GPU).
- `MeshExporterTests` — index validation matrix (negative/overflow/
  non-triple/past-end) and OBJ+MTL ZIP packaging incl. missing-MTL error.
  The USDZ test exports and reopens a textured colored triangle.
- No automated coverage for: SceneKit node sync, the RealityKit bake,
  immersive staging, or shading modes. Those are verified
  manually in-app; macOS build is the only gate that runs today, and the
  unit tests run on macOS (see AGENTS Verify).

### Rigid parts in the Mac development workspace

The original formation tracks inherit transforms but cannot enforce mechanical limits or release a prop. SpatialRig owns these constraints. StudioRig translates sampled world transforms into HybridMetal Gaussian ranges and per-instance mesh matrices. The mesh matrix rotates and scales around the placement anchor and preserves the inner floor offset. Framing and mesh exports use the base transforms. This keeps the package independent of the renderer and avoids a second playback clock or a CPU pass over splats. The renderer converts the package's XYZW quaternion through simd_quatf to WXYZ. Scale multiplies source scale. Translation overrides placement by subtracting the stored base position from the sampled position.

This first-party Swift 6 package lives at ../spatial-rig-swift relative to the checkout. Xcode resolves it locally even when the development tools are disabled. It uses Apple simd, has no external dependencies, and has no published license or version pin yet. Keep it local pending release review. Only the Mac development build uses the bridge. iOS and visionOS have no rig UI or MCP changes.

On Mac, **Write token.txt** opts into a private file in the app container. Use **Copy path** to configure the client as described in the [MCP guide](../MCP.md#connect).

The existing local MCP opt-in controls rig edits. Bindings accept loaded Gaussian IDs and visible unpinned mesh IDs in Combined view. Mesh-only rigs work without a Gaussian preview. Hiding or pinning a bound mesh or leaving Combined view clears the mesh rig. Node, key and data limits bound evaluation. The rig and ordinary animation occupy the same timeline slot. Manual edits freeze its sampled state. Per-frame effects can also sample prior poses for trails. Removing a rig or a bound object drops the timeline without baking transforms into source arrays, pins, mesh records or PLY. Disable HYBRID_ANIMATION to roll back the feature. See [MCP examples](../MCP.md#spatialrig-articulation).

### Timed prop handoffs

Manual socket edits discard the active timeline. For a grasp that survives seeking and looping, SpatialRig validates attachment changes at key times and caches the resulting hierarchies. The existing dev-only applyRigClip transport limits this to 32 changes per clip. The declared grip offset must align with the free prop before attachment. Release retains its world transform. These events require no new permission, mesh mutation, GPU pass or per-frame network round trip. Omit events for ordinary pose playback. The local package and app must be updated together.
