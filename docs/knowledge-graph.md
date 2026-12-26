# Mesquette knowledge graph

**For agents.** Read this before changing Director, pins, layout, Shap-E loading, or export.  
**Product name:** Mesquette (`AppIdentity.name`). Xcode project/folder is `Mesquette`.  
**Bundle id:** `com.visionarydevops.Mesquette`  
**Generated:** 2026-12-22<br>
**Machine copy:** [`knowledge-graph.json`](knowledge-graph.json)  
**Keep in sync:** any Swift change in this repo must update this file and the JSON in the same turn. `scripts/check-knowledge-graph.sh` enforces it.

This graph describes the **current working tree on `feature/mesh-gaussian-parity`**, including uncommitted Director/pin work.

---

## 1. What this repo is

Unified logs keep localized image, generation and immersive error details private because they can contain user paths or input.

On-device **3D ideation shell**: user describes a scene (or drops a photo) → Apple Foundation Models optionally split the scene → **Shap-E `text300m`** (MLX) sculpts one closed mesh per prompt → SceneKit / RealityKit shows it on a table.

| Layer | Owns | Does not own |
|---|---|---|
| Pins + code | Where meshes sit (x, y, z), empty vs filled | Mesh pose / Euler rest |
| Foundation Models | Named objects, floor vs air, leftover extras | Coordinates, Shap-E quality |
| Shap-E | Geometry + vertex colors | Scene layout |
| Viewport | Camera, drag, pin clicks | Generation |

Mac, iPhone, iPad and visionOS share image settings for Shap-E and image-only TripoSR. TripoSR uses the original photo for foreground preparation and produces one history record, regardless of the Shap-E batch preset.

**Mac is the primary UI.** iPad / iPhone / visionOS share `AppModel` + `ContentViewModel`.

---

## 2. Hard invariants (do not violate)

1. **Pins are a spatial queue.** Generate fills **empty** pins only. Retry = same prompt + new seed. Do not re-plan a retry.
2. **Do not pose meshes.** No LLM Euler, no lock-and-rotate, no `MeshSitter` (deleted). Plant at the pin; keep Shap-E rotation. Pin `y` is height (floor vs airborne).
3. **Do not rewrite the user's English.** Poison-only strip (`cad`, `8K`, `photorealistic`, `highly detailed`). No 24-word clip, no junk-phrase rewrite.
4. **Do not dump the whole scene into every Shap-E prompt.** Named objects get their own sentence. Never fall back to the full brief for a missing extra.
5. **Do not auto-fill leftover pins.** Extra props are a **slider 0…leftover**. Default 0. Invalid extras are skipped, not replaced with “complementary closed prop.”
6. **Placement is keyed by `pinID`.** `packRecords` must not map record *i* → pin *i* when `record.pinID` is set.
7. **Trust structured height.** Tagging `floor`/`airborne` wins over `looksAirborne` heuristics.
8. **Object identity is not the last word of the title.** Full normalized phrase + inventory UUID. “Red sports car” and “blue sports car” are two objects.
9. **Ground is never a mesh.** Sea/grass/road/sky/weather stay the studio floor. An explicitly named forest/meadow **patch** is one closed mound; pin refit **does not** expand `fillsToNeighbors`.
10. **Two Foundation Models, two jobs.** `.contentTagging` → named objects + height. `SystemLanguageModel.default` → leftover extras only. Compile (`DirectorSystemPrompt.text`) is a **separate** entry point (no pins).
11. **No agent loop until-complete.** No LLM vision-evaluate of meshes. One Shap-E run per job; skip or fail visibly.
12. **Failed Shap-E loads must retry.** Do not cache a thrown `loadTask`.
13. **Pin ownership is two-sided.** Unbind only if that pin still belongs to the record being removed.
14. **TripoSR is image-only.** The model picker forces image input; text prompts, Compile, and pin scenes always run on Shap-E. TripoSR single-image generation goes through `MLX3DSession` (mlx-3d-runtime-swift) and must be fed `ImageBackgroundRemoval.foregroundCutout` (alpha crop + adjustable square padding, 85% fill by default) — never the white Shap-E composite, which TripoSR meshes as a slab. Vision masks are Float32 (`L00f`) on current OSes.
15. **Mac MCP is opt-in.** Explicit entity edits affect only unpinned viewport nodes. Preserve source geometry, history exports and pin ownership. Require separate permissions for screenshots, Shap-E text generation, image generation and local viewport exports. Only a local New Scene confirmation can clear history and pins.
16. **FLiTo is image-only.** Its Mac window owns a temporary Gaussian result and exports PLY separately from mesh history, pins and mesh export.
17. **TRELLIS.2 is image-only, and DINOv3 is never redistributed.** TRELLIS.2 runs through the externally registered `TRELLIS2Provider` (trellis.2-mlx-swift 0.2.0) on `MLX3DSession`; text prompts, Compile, and pin scenes always run on Shap-E. The Q8 weights bundle downloads from `signalNotNoise/trellis2-mlx`; the DINOv3 conditioner is Meta-gated and downloads per user from `facebook/dinov3-vitl16-pretrain-lvd1689m` with their own approved account token (`HF_TOKEN`). Without access, generation fails with instructions, not a network error.

---

## 3. Repo map

```
Mesquette/                 Swift app (Mesquette)
  AppModel.swift               Shared state and Shap-E query defaults (Mac Debug 16,384, Mac Release 4,096, other platforms 1,024)
  ContentViewViewModel.swift   Generate / pin plan / Shap-E jobs
  Director/                    Foundation Models + pin assignment + layout
  macOS/                       Primary viewport (SceneKit + StudioCamera)
  iOS/  visionOS/              Other shells
  GenerationSessionStore.swift Actor: MLX3DSession + observable download progress
  RuntimeAssetLocator.swift    Resolution order: bundled → Background Assets → HF cache
  HFBundleDownloader.swift     Pinned HF snapshot download + SHA-256 verify (fallback)
  MeshExporter.swift           OBJ+MTL ZIP, USDZ, face-index validation
AssetDownloader/               StoreDownloaderExtension (hosted weights)
AssetPacks/                    shap-e-text (essential), shap-e-image (prefetch)
runtime_bundle/                NOT a build input anymore. Asset-pack packaging workspace only (scripts/fetch-weights.sh), gitignored
Packages/RealityKitContent     visionOS table scene
MesquetteTests/            unit tests (macOS + visionOS; run on macOS)
(no Vendor/ — runtimes are remote SwiftPM packages: mlx-3d-runtime-swift, shap-e-mlx-swift, triposr-mlx-swift, flito-mlx-swift)
```

The project resolves remote Swift packages HybridMetal 0.2.0, MLX3DRuntime 0.6.0, ShapERuntime 0.4.0, TripoSR 0.2.0, FLiToRuntime 0.1.1, TRELLIS2 0.2.0 and MLX Swift 0.33.1. Keep runtime fixes upstream.

---

## 4. Module graph

```mermaid
flowchart LR
  subgraph ui [Shell]
    Mac[MacContentView]
    iOS[IPad / iPhone]
    vis[visionOS ContentView + ImmersiveView]
  end

  subgraph state [State]
    AM[AppModel]
    VM[ContentViewModel]
  end

  subgraph director [Director]
    DC[DirectorClient]
    DS[DirectorStaging]
    DLE[DirectorLayoutEngine]
    Sess[DirectorSession]
    Tag["FM contentTagging"]
    Def["FM default"]
  end

  subgraph sculpt [Sculpt]
    Store[GenerationSessionStore]
    SE[ShapERuntime text300m]
    Rec[GenerationRecord]
  end

  subgraph view [Viewport]
    SCN[SceneKitStudio]
    Cam[StudioCameraRig]
    RK[ShapEMeshAdapter / ImmersiveStudio]
  end

  Mac --> AM
  iOS --> AM
  vis --> AM
  Mac --> VM
  VM --> AM
  VM --> DC
  VM --> DS
  VM --> Store
  PhotoModelPicker --> AM
  SinglePhotoPicker --> PhotoImportControls
  Files --> PhotoImportControls
  PhotoImportControls -->|decode upright pixels off-main| VM
  PhotoImportControls -->|upright original and preview| AM
  ImageModelControls --> AM
  AM -->|snapshot| TripoSettings
  TripoSettings --> Store
  Store --> TripoSR
  TripoSR --> Rec
  Store -->|photo only| TRELLIS2
  TRELLIS2 -->|Y-up table preview and bounds| Rec
  Store -->|validated source and optional Metal streams| PreparedMaterialMesh
  PreparedMaterialMesh --> Rec
  PreparedMaterialMesh -->|interactive LOD| GaussianViewport
  Rec -->|history USDZ| MeshExporter
  DC --> Tag
  DC --> Def
  DC --> DS
  DS --> DLE
  Sess --> AM
  Store --> SE
  VM --> Rec
  Rec --> SCN
  Rec --> RK
  SCN --> Cam
  AM -->|pins bind recordID| Rec
  Rec -->|pinID| AM
```

---

### Combined viewport on Mac

`FLiToStudioTests.testCombinedMaterialResponse` compares rendered pixels for metallic, roughness and emission changes through the app’s material bridge. It checks capture and interactive output using the development packages. `testTrellisOpaquePixelsInBlendMaterialKeepNearestSurface` verifies occlusion from both sides of a single blend mesh. See [MCP profiling guidance](MCP.md) for the distinct SceneKit render and Metal presentation counters.

[HybridMetal](https://github.com/signalnotnoise/hybrid-metal-swift) is an independent Swift package. It owns the shader bundle, Metal pipeline, camera math, surfaces and environment values. The app converts runtime arrays into GaussianCloud, implements TriangleGeometry on SceneKit geometry, and maps nodes into Z-up instances. UI, generation, permissions, MCP, capture encoding and export stay in the app. Run `swift test --package-path ../hybrid-metal-swift` for the standalone renderer tests.

With `HYBRID_LOD`, the Mac combined viewport uses HybridMetal's adaptive interactive LOD policy. Paused canvases redraw when background levels become available. Captures request full detail. `PreparedMaterialMesh` shares preview geometry bytes and preserves authored material streams for simplification. The development renderer also consumes material factors, alpha modes, texture channels and per-face assignments. Meshes without PBR keep their existing shader.

The Model section and MCP `setCombinedView` switch display independently of the generator. The hidden SceneKit coordinator keeps applying history and owns mesh placement. Visible originals and viewport copies become Metal triangles with their existing vertex colors and transforms. The basis maps SceneKit [x,y,z] to [z,x,y]. Pin bindings and source records stay intact.

Metal writes triangle depth first and depth-tests sorted translucent splats without writing their depth. Both share bounds, orbit, lighting, sky, dry shadows or water reflections, and screenshots. Geometry buffers are shared by copies. The foreground cache compares camera, lighting, geometry identity and transforms. Mesh-only mode skips Gaussian compute and drawing. Return to SceneKit for pins. PLY and mesh exports stay separate.

### Gaussian generation on Mac

Each viewport hosts the same HUD in its upper-left corner. Only the HUD observes the active stats snapshot. The Metal HUD samples presented FPS, app memory footprint and total splats every half second. Screenshot renders do not contribute to FPS. After Metal completes, pixel readback and PNG encoding run off the main actor. A cancelled request or changed viewport cannot return a stale capture.

The Mac FLiTo inspector and [setGaussianEnvironment](MCP.md#environment-presets) share four viewport presets. Space draws stars, a nebula and an optional planet with directional and ambient lighting. Studio and Void provide neutral gradient and black backgrounds. All three skip surface passes and pause the Earth clock. Switching presets preserves the camera, splats and Earth surface. Screenshots include the preset. PLY excludes it.

MCP rejects environment and orbit changes during Gaussian capture. Downward rays draw Earth surfaces only when the camera is above the plane.

Earth defaults to dry ground and 18:00. The inspector and `setGaussianEnvironment` select ground, sand, grass, water or sky alone, lighting strength, water level and time. `orbitGaussianCamera` retains sky and time controls. Four-view inspection samples one hour for all views. Reduce Motion and generation suspend animation. Hiding the viewport freezes the hour.

Metal estimates normals from the shortest rotated splat axis and reduces directional shading for ambiguous shapes. The half-resolution pass projects shadows onto dry surfaces or mirrors splats for water. Only water feathers low splats. Sky alone skips the second pass. Interactive lighting refreshes at five-minute simulated intervals during the two-minute cycle, reusing the cached layers between changes. These effects leave source arrays, scene bounds and PLY exports unchanged.

The preview camera starts on +X and orbits around FLiTo’s vertical Z axis. Each object keeps its original splats. The preview and combined PLY apply the same Z-up translations and uniform scales. Before merging, estimate the incremental preview or PLY peak against the remaining device budget. Both builds budget for secondary projection and sort buffers used by HybridMetal reflections. Rejection preserves the previous preview.

```mermaid
flowchart LR
  MacChatPanel --> StudioEnvironmentControls --> FLiToStudio
  Mac3DPreviewView -->|visible nodes| GaussianRendererMesh[GaussianRenderer.Mesh] --> GaussianRenderer
  MacChatPanel --> FLiToControls --> FLiToStudio
  MacContentView --> FLiToStudio
  MacContentView -->|suspend only in splat-only mode| Mac3DPreview
  MacContentView --> GaussianViewport
  FLiToStudio -->|resolve pinned Hugging Face cache| HFBundleDownloader
  FLiToStudio -->|photo and verified cache URL| GenerationSessionStore
  GenerationSessionStore -->|Evict ready models and clear MLX cache, then BF16 with optional cutout| FLiToRuntime
  FLiToRuntime -->|CPU snapshot| SplatPreview
  SplatPreview -->|current footprint for allocation budget| ViewportStats
  SplatPreview --> GaussianObject[Object snapshots and transforms]
  FLiToStudio --> GaussianEnvironment --> GaussianRenderer
  StudioMCPTools --> GaussianEnvironment
  GaussianObject --> GaussianCloud --> GaussianRenderer
  GaussianViewport --> HybridMetal --> GaussianRenderer
  StudioMCPTools -->|background Gaussian topology edits| FLiToStudio
  StudioMCPTools --> StudioAnimation --> GaussianViewport
  StudioMCPTools --> SceneEffects
  FLiToStudio --> SceneEffects
  GaussianViewport --> SceneEffectsPass --> SceneEffectsShaders
  SceneEffectsPass --> StudioAnimation
  SceneEffectsPass --> SceneEffects
  GaussianViewport --> ExhaustPass --> ExhaustShaders
  GaussianRenderer --> GaussianShaders[Gaussian.metal]
  StudioMCPTools --> StudioRig --> StudioAnimation --> GaussianViewport
  GaussianShaders --> GaussianViewport
  GaussianViewport -->|Metal presentation timestamps| ViewportStats
  SplatPreview --> GaussianPLY
```

Mac Debug exposes FLiTo for research. Both the picker and MCP use `signalNotNoise/flito-mlx` at `dc4841f` on first generation, verifying the manifest and all ten files before caching for offline use. Cancellation stops active transfers and discards staging files. Xcode excludes the legacy weights folder. Switching to Metal hides the mesh scene and detaches its MCP coordinator. Switching back restores it and preserves the Gaussian preview. The studio marks the director busy while generating. The session evicts FLiTo weights on completion or failure. Save the result before clearing the preview or closing the window.

### Image generation

`ImageModelControls` edits the selected backend. Shap-E uses the original or white composite and its fixed 224 px center crop. TripoSR starts from the original, applies foreground fill, then uses the selected input size, gray level and density threshold. Defaults are 85% fill, 512 px, 50% gray, threshold 25 and grid 256³. Both expose mesh grid, query batch and final GPU extraction. Generate snapshots the photo and settings before loading. Only Shap-E exposes diffusion, seed, variations and partials.

## 5. Generate-at-pins flow (live path)

This is **not** Compile. Compile uses `DirectorSystemPrompt.text` and template slots. Pins skip compile.

```mermaid
sequenceDiagram
  actor User
  participant UI as MacChatPanel
  participant VM as ContentViewModel
  participant Tag as contentTagging
  participant Code as DirectorStaging
  participant Ex as default extras
  participant SE as Shap-E

  User->>UI: drop pins, paste scene, Extra props 0…N
  User->>UI: Generate empty pins
  UI->>VM: generateAtPins
  VM->>Tag: tagSceneCast (25s)
  Tag-->>Code: TaggedSceneCast or nil
  Code->>Code: resolvedCast + namedPinJobs by height
  Note over Code: leftover extraPins
  alt extras budget > 0
    VM->>Ex: planPins mode extras, pinIndex map
    Ex-->>VM: valid named objects only
  else budget 0 or extras fail
    Note over VM: leftover pins stay empty
  end
  loop each PinAssignment
    VM->>SE: one prompt, seed, plant at pin xyz
    SE-->>VM: MeshResult
    VM->>VM: bindPin both sides, packRecords by pinID
  end
  VM-->>UI: pinPlanNote e.g. 6 generated; 15 empty
```

**Job routes** (`PinPlanRoute`, logged per job): `named` | `extra` | `fallback`.

**Slider max** = leftover empty pins after a **code** named cast (`AppModel.extraPropsCapacity`). Yorkshire + 21 empty pins → **0…15**.

---

## 6. Compile flow (no pins)

```
prompt → DirectorClient.compile (default FM + DirectorSystemPrompt.text)
      → CompiledPrompt.normalized() (cap 6 parts, drop ground-like)
      → DirectorLayoutEngine.applyTemplate / applyPins
      → generateMeshSet → sequential Shap-E
```

Do not silently treat this as the pin path. Rewriting only `DirectorSystemPrompt.text` misses Generate-at-pins.

---

## 7. Core types

| Type | File | Role |
|---|---|---|
| `AppModel` | `AppModel.swift` | Prompt, pins, history, extras budget, pinPlanNote |
| `PlacementPin` | `Director/PlacementPin.swift` | Clicked (x,y,z). `y ≥ 0.15` = airborne. Max 100. `recordID` |
| `PinAssignment` | `Director/PinAssignment.swift` | One Shap-E job: pinID, prompt, scale, `inventoryID`, `route` |
| `SceneObject` | `Director/DirectorStaging.swift` | Named cast entry: UUID, sourcePhrase, title, height |
| `GenerationRecord` | `GenerationRecord.swift` | History row: mesh, `pinID`, `inventoryID`, `planRoute`, offsets |
| `CompiledPrompt` | `Director/CompiledPrompt.swift` | Compile output (kind single/set, parts, layout) |
| `DirectorStamp` | `Director/DirectorSession.swift` | Metadata on a generation; **only if prompt matches compilation** |
| `StudioCameraRig` | `macOS/StudioCamera.swift` | Orbit / top / walk. Not SceneKit arcball |

**Pin fill:** empty | busy (in-flight while `isGenerating`) | filled (completed + mesh). Failed records do not fill a pin.

**Ownership:** `bindPin` / `unbindPin(belongingTo:)` update pin.recordID **and** record.pinID. `removeGeneration` unbinds only if the pin still points at that record.

---

## 8. Director file ownership

| File | Job |
|---|---|
| `DirectorClient.swift` | FM sessions. `tagSceneCast`, `planPins`, `compile`, `invent`. `assignmentsMatchingPinIndex` |
| `DirectorStaging.swift` | Code cast, identity, prompt validation, namedPinJobs, atmosphere/scale heuristics |
| `DirectorLayoutEngine.swift` | Slots → meters, fit AABB, `packRecords` by pinID |
| `DirectorGenerable.swift` | `@Generable` schemas + mapping into staging types |
| `DirectorSystemPrompt.swift` | `text` (compile), `inventText`, `contentTagText`, `pinPlanText`, `scenePinPlanText` |
| `DirectorSession.swift` | apply/revert/stamp onto AppModel |
| `PlacementDebug.swift` | `os.Logger` (category `place`, prompt fragments `.private`) for pin jobs |

---

## 9. Sculpt / assets / export

| Piece | Detail |
|---|---|
| Weights | Shap-E **text300m** + CLIP ViT-L/14 77 tokens. Image pipeline (`clip_vision`, `image300m`) on first image generate |
| Debug | No weights in the app (88 MB). First launch: `HFBundleDownloader` snapshot-downloads HF `signalNotNoise/shap-e-mlx` @ `d71f70a` (v0.1.0) into `Caches/huggingface`, SHA-256 verified + stamped for offline reuse. `scripts/fetch-weights.sh` remains only to stage `runtime_bundle/` for asset-pack packaging |
| Release | Background Assets: `shap-e-text` essential, `shap-e-image` prefetch; HF fallback if packs unavailable. Never touch Background Assets without a team ID — `AssetPackManager` traps (does not throw) in ad-hoc builds; `RuntimeAssetLocator.hasTeamIdentifier` gates it (macOS: SecCode signing info; iOS/visionOS: embedded provisioning profile). Runtime pins are listed in §3 |
| Load | `GenerationSessionStore` actor over `MLX3DSession`. macOS caps the MLX buffer cache at 256 MiB, serializes Shap-E GPU loading with FLiTo after independent weight resolution and evicts FLiTo before clearing the cache on every exit. iOS evicts the previous backend on Shap-E/TripoSR switches. Failed Shap-E load clears task and cached bundle (`shapELoadEpoch`) so retry re-resolves |
| GPU | `MLXForegroundGPU` binds Metal on main after the app is active |
| Preview | `RuntimeLaunchContext.isXcodePreview` skips MLX (PreviewShell abort) |
| TRELLIS.2 quality | Preview selects `512`, Standard (initial) selects `1024`, High selects `1024_cascade`. The studio picker can override the preset. MCP `generateFromImage` can override the pipeline for a single TRELLIS.2 record without changing studio settings. |
| TRELLIS.2 materials | The project enables `MLX_PBR` and `HYBRID_LOD` with released packages. Convert native TRELLIS.2 positions and normals from Z up to Y up for preview and compute bounds in table space. The source mesh remains native for export. SceneKit previews linear RGB, alpha, metallic and roughness for a single vertex material. History USDZ uses the original mesh through `MeshExport.writeUSDZ` with Y up. Combined Metal uses the same PBR materials for interactive LOD and full-detail captures. visionOS and viewport snapshots retain their color-only paths. |
| Export | Legacy USDZ packages a meter-based USDA root and binary USD mesh with 64-byte alignment. Colored meshes also bind a PNG diffuse texture via padded barycentric tiles in `TriangleColorAtlas`. OBJ writes `.obj`+`.mtl`, share/save a **ZIP** of both |
| Indices | `MeshExporter.validatedFaceIndices` shared with `ShapEMeshAdapter` (visionOS). No trapping `UInt32(v)` |
| Logging | `os.Logger` only (categories: `place`, `image`, `generate`, `mesh-adapter`, `immersive`); no `print` in app sources, prompt fragments `.private` |

Shap-E blobs are a **model prior** problem, not a Director bug, once prompts actually name the object.

---

## 10. Viewport

| Platform | Renderer | Notes |
|---|---|---|
| macOS | SceneKit (`Mac3DPreviewView`, `SceneKitStudio` incl. shared `makeGeometry`, `ViewportStats`) | Pin click/drag; tumble orbit (look down); walk first-person; shading modes; opt-in SwiftUI performance HUD (FPS, process `phys_footprint` RAM, visible meshes & triangles, excluded from `SCNView` snapshots) |
| iPad / iPhone | SceneKit | Phone: full-canvas + bottom sheet |
| visionOS | RealityKit (`ImmersiveStudio`, `ShapEMeshAdapter`) | Glass table ~1.25 m forward, 0.72 m high. Vertex colors baked per triangle |

Table axes: **+X right, +Z toward the user**, Y up. Pin Y is height above the table.

---

### Local MCP control on Mac

In Mesquette-Dev, applyAnimation replaces one validated clip with optional orbit keys and acyclic Gaussian formation links. Canvas samples transforms, camera, water and exhaust at the clip time. In either build, setSceneEffects configures atmospheric overlays and emitters. A shared 33-sample history reconstructs trails when seeking. SceneEffectsPass caches a half-width, half-height premultiplied texture for cloud and fog integration, rounding odd dimensions up. FLiToStudioTests covers resizing and returning to haze alone. The Metal pass bilinearly upsamples the layer and composites after geometry without a depth buffer. Contiguous ranges share a global sort. The dev renderer combines local splat arrays once on topology changes. Placement updates GPU transforms and base bounds without rebuilding. Animated interactive frames can reuse stationary projections and quarter-resolution water reflections for up to two extra frames. Captures retain full detail. Base bounds, water level, pin bindings and exports stay fixed. See [timeline controls](MCP.md#gaussian-timeline).

The 35 standard and sixteen development [MCP tools](MCP.md#generator-and-renderer-controls) include read-only `getRendererCapabilities` and `getRendererStats`. `getViewportSize` reads live Metal drawable or SceneKit backing pixels. `resizeViewport` sizes the owning Mac window around its current sidebar and verifies the result, restoring the frame on mismatch. `StudioMCPTests.testViewportPixelSizing` covers both views and invalid requests. Visible mesh and triangle totals come from the coordinator, Gaussian counts from the active Metal preview, and app memory from the process footprint. With the HUD hidden, the listener samples recent frames passively. Stale FPS is null. The sidebar button beside the speedometer hides and restores the Create panel in SceneKit, FLiTo and combined views.

`selectGenerationModel` follows the local picker. `setGenerationSettings` validates the full patch against the selected backend before applying it. Both require an idle studio and generation permission. Image access is required for image-only models and background removal. These commands preserve combined mode and leave the separate job, capture and export permission checks in place.

SceneKitStudio offsets the mesh child from its raw geometry bounds, keeping the wrapper origin at the floor or airborne anchor. Camera framing, MCP world bounds and viewport exports share that placement under scaling, rotation and mesh replacement.

With a single studio sharing AppModel history, the createScene tool asks the Mac user to save the visible scene as USDZ, discard it or cancel. Empty viewports omit Save. Only local approval and successful completion of any requested save retire the coordinator, undo history, pins and generation records. MacContentView rebuilds the viewport in place using sceneID. Poll getScene for newSceneStatus.

The popover wraps permission and error messages, displays a selectable loopback URL with an ungrouped port number, and lets the user opt into writing the active session token (`0600`, in-place) to the app container’s `Application Support/Mesquette/MCP/token.txt` (`StudioMCPTokenFile`). Copy path provides the absolute location. Only a ready listener clears it on stop. External bookmarks are ignored and require fresh opt-in to the new location. StudioMCPTests authenticates via the saved file in isolated Application Support and checks rotation, permissions, link refusal and cleanup.

Mesh job status and cancellation follow the job ID and original permissions across viewport switches. Suspended SceneKit views ignore undo, redo and pin scrolling. Camera lock changes preserve unpinned viewport edits until the mesh or recorded placement changes.

```mermaid
flowchart LR
  StudioMCPControl --> StudioMCPServer
  Client -->|Local authenticated POST| StudioMCPServer
  StudioMCPServer --> StudioMCPTools
  StudioMCPTools -->|Passive FPS and memory| ViewportStats
  StudioMCPTools -->|Permitted mesh selection and settings| AppModel
  StudioMCPTools -->|Environment, permitted sequential images and scene edits| FLiToStudio
  StudioMCPTools -->|Viewport sizing, orbit, reset, permitted single and four-view PNG| GaussianViewport
  StudioMCPTools -->|Permitted PLY| SplatPreview
  StudioMCPTools -->|Viewport sizing, camera and undoable edits| Mac3DPreviewCoordinator
  StudioMCPTools -->|Locally confirmed New Scene| AppModel
  StudioMCPTools -->|Bounds| SceneKitStudio
  StudioMCPTools -->|Opt-in text and image jobs| ContentViewModel
  StudioMCPTools -->|Opt-in world-space snapshot| MeshExporter
  StudioMCPTools -->|Permission required| ViewportPNG
```

MacContentView owns the listener. Mac3DPreviewView supplies its live coordinator. The server stops on disappearance. Generation tools use the existing single-flight generateMesh path with explicit Shap-E text or Shap-E/TripoSR image records and session-scoped status and cancellation. generateFromImage decodes a bounded inline PNG or JPEG off the main actor. Shap-E supports 1, 2 or 4 variations with optional background removal. TripoSR uses its own cutout settings and produces one mesh. The inspector draft, pins and Compile stay independent. Viewport copies and removals are undoable and do not change history. ViewportPart snapshots packed mesh buffers and transforms for off-main OBJ or USDZ export. Poll getExportStatus for local file paths. See [setup and tools](../README.md#local-mcp-director-on-mac).

## 11. Tests and how to verify

Run `xcodebuild test -scheme Mesquette -destination 'platform=macOS,arch=arm64' -only-testing:MesquetteTests/StudioMCPTests` for camera sampling, formation cycles, atomic effect updates and isolated listener settings, tool names, generation permissions, atomic settings, renderer measurements and environment arguments in the bundled MCP guide against tools/list, loopback, inactive listener isolation, job routing after viewport switches, New Scene consent, image upload limits and routing, viewport, transformed bounds and export checks.

Test target runs on macOS via the shared scheme (`SUPPORTED_PLATFORMS = macosx xros xrsimulator`): `xcodebuild test -scheme Mesquette -destination 'platform=macOS,arch=arm64'`. visionOS build-for-testing also compiles. **Verified compile path:**

```
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer \
  xcodebuild -scheme Mesquette -destination 'platform=macOS,arch=arm64' build
```

| Test file | Covers |
|---|---|
| `FLiToStudioTests` | Weather and particle screenshots, timeline replay, mesh-only pixels, combined screenshot, mixed depth reversal on orbit and transform cache invalidation, combined viewport switching, pinned Hub revision, absent app weights, offline reuse, unpinned and untrusted bundles, GPU wait cancellation, scene memory budgets, clock rollover, full Space orbit, planet visibility, Studio and Void pixels, dry surfaces, shadows, light direction, environment RPC, day and night water, MCP scene edits, four-view inspection, screenshot permissions, orientation, colors and cancellation, mesh isolation, Metal pixel checks for ellipse rotation, view-dependent color and depth blending, backend isolation, missing weights and optional real cache limit, cleanup and preview/PLY round trip with bundled weights and sandbox-readable FLITO_IMAGE and optional FLITO_SECOND_IMAGE |
| `PinFillTests` | Bind/unbind, Yorkshire cast, 6 vs 21 leftover, identity, lantern height, amber bottle, pinIndex extras, extras slider max 15 |
| `HFBundleDownloaderTests` | Pinned revisions (Shap-E + TripoSR), scope globs, checksum parse/filter, coverage gate, fail-closed verify, model switching, original photo selection, parameter snapshots, runtime options and independent resets |
| `UpdateRecordsTests` | Partial batch alignment and unpinned viewport edits across camera lock changes |
| `ImageBackgroundRemovalTests` | EXIF portrait orientation, TripoSR foreground prep: alpha bounds, square-canvas 0.85 ratio |
| `DirectorLayoutEngineTests` | `packRecords` by pinID, locked pins, fills expand (non-pin path only) |
| `DirectorSessionTests` | stamp does not leak scale/material onto unmatched prompts |
| `DirectorSplitPolicyTests` | prompts: no posing, height split, fills never grow on pins |
| `MeshExporterTests` | face index validation, OBJ+MTL ZIP, colored USDZ round trip with centroid and edge samples, `testTrellisPreviewUsesTableBasisWithoutChangingOtherProviders`, development-only `testTrellisMaterialPreviewAndUSDZ` for vertex materials and validation and `testMetalLODReceivesAuthoredAttributesWithoutInventingColor` for optional Metal streams, `testMetalMaterialSubsetsAndTextureChannels` for mapped materials |
| `StudioCameraTests` | orbit pitch, walk |
| `ViewportStatsTests` | Metal HUD activation and return to on-demand drawing, FPS sliding window, `phys_footprint` RAM reader, visible mesh/triangle counts, HUD formatting |
| `DirectorCompiledPromptTests` | normalize, drop cobbles, 6-cap |

Do **not** add mesh-quality CI. Planner fixtures (titles, pinIDs, prompts) only.

---

## 12. Product decisions other agents often reverse

| Temptation | Actual decision |
|---|---|
| Unify Compile and Pins into one service | Keep two entry points; share inventory types only |
| Hardcoded forge wardrobe as extras fallback | Skip the pin |
| Second FM “repair” of bad extras | Skip the pin; show `pinPlanNote` |
| LLM rest pose / sit | Deleted `MeshSitter` |
| Arcball camera | Custom tumble + walk |
| Hunyuan3D / swap CLIP embeddings | Stay on text300m; TripoSR supports photos only |
| Image Playground as silent Apple image gen | User sheet on OS 27; `ImageCreator` is dead |
| Phrase-existence tests as prompt quality | Fixtures for duplicate cars, grounded lantern, amber bottle, 21 pins |

---

## 13. Node index (files agents touch most)

```
AppModel.swift
Theme.swift (native appearance resolution), SplashView.swift (bounded point-cloud M, static for Reduce Motion; shared load or Skip dismisses immediately)
ContentViewViewModel.swift (+Planning/+Progress/+Pins/+Set extensions)
Director/DirectorStaging.swift
Director/DirectorClient.swift
Director/DirectorLayoutEngine.swift
Director/DirectorGenerable.swift
Director/DirectorSystemPrompt.swift
Director/DirectorSession.swift
Director/PinAssignment.swift
Director/PlacementPin.swift
GenerationRecord.swift
GenerationSessionStore.swift
MeshExporter.swift
ShapEMeshAdapter.swift (includes TriangleColorAtlas)
Components/ParameterControlsView.swift (ImageModelControls)
iOS/IPadContentView.swift (IPadContentView) — keyboard Done for prompts and seeds, canvas tap to dismiss
iOS/IPhoneContentView.swift (IPhoneContentView) — separate keyboard toolbar in Parameters, collapse clears prompt focus
iOS/IPadChatPanelView.swift (PhotoModelPicker)
iOS/PhotoImportControls.swift (PhotoImportControls, SinglePhotoPicker)
GenerationRecord.swift (TripoSettings, PreparedMaterialMesh)
macOS/MacContentView.swift
macOS/MacChatPanelView.swift
macOS/FLiToStudio.swift (FLiToStudio, StudioEnvironmentControls, FLiToControls, SplatPreview, SplatPreview.Object)
macOS/GaussianRenderer.swift (GaussianViewport, Canvas, SceneKit and runtime adapters)
macOS/StudioRig.swift (StudioRig)
macOS/StudioAnimation.swift (StudioAnimation, Clip, Track, Key, Channel, Easing, Pose, Link for formation parenting and camera timelines)
macOS/SceneEffects.swift (SceneEffects, Emitter, Kind, SceneEffectsPass for bounded weather and Gaussian emitters)
macOS/SceneEffects.metal (SceneEffectsShaders, FXCamera, FXVertex)
macOS/ExhaustPass.swift (ExhaustPass, emissive setAfterburners viewport and screenshot pass for local Gaussian nozzles)
macOS/Exhaust.metal (ExhaustShaders, time-varying exhaust)
hybrid-metal-swift@0.2.0/Package.swift (HybridMetal)
hybrid-metal-swift@0.2.0/Sources/HybridMetal/GaussianRenderer.swift (GaussianRenderer, GaussianRenderer.Mesh, GaussianRenderer.Buffers)
hybrid-metal-swift@0.2.0/Sources/HybridMetal/Scene.swift (GaussianCloud, TriangleGeometry, TriangleData, GaussianEnvironment, GaussianEnvironment.World, HybridMetal.Surface)
hybrid-metal-swift@0.2.0/Sources/HybridMetal/Gaussian.metal (GaussianShaders)
hybrid-metal-swift@0.2.0/Tests/HybridMetalTests/RenderingTests.swift (RenderingTests)
../MesquetteTests/FLiToStudioTests.swift
macOS/Mac3DPreviewView.swift
macOS/SceneKitStudio.swift
macOS/Mac3DPreviewCoordinator.swift
macOS/StudioCamera.swift
macOS/ViewportStats.swift (ViewportStatsModel, ViewportStatsHUD, ViewportStatsSnapshot, ViewportRenderProbe, FrameRateTracker, ProcessMemoryReader)
macOS/StudioMCPServer.swift (StudioMCPServer, StudioMCPControl, StudioMCPTokenFile)
macOS/StudioMCPTools.swift (StudioMCPServer.Tool, StudioMCPServer.ViewportPart)
../MesquetteTests/StudioMCPTests.swift
../MesquetteTests/ViewportStatsTests.swift
RuntimeAssetLocator.swift
```

## 14. Keep this graph current

If you change Swift, you change this graph. Same turn. Then:

```
scripts/check-knowledge-graph.sh
```

`scripts/install-git-hooks.sh` once per clone so `git commit` runs that check. Do not leave a TODO. The commit should not exist without the graph update.

### SpatialRig playback

The local sibling SpatialRig package evaluates a bounded joint hierarchy. Mac development MCP binds asset node IDs to distinct Gaussian UUIDs or visible unpinned mesh UUIDs in Combined view. A single rig can bind both. The Metal canvas composes each mesh instance matrix around its placement anchor while keeping base framing fixed. Losing visibility, becoming pinned or leaving Combined view invalidates a mesh rig. StudioMCPTests verifies timed attachment, release and backward seeking through getRig. SpatialRig validates the pickup alignment and preserves release transforms. StudioAnimation owns the clock and samples world transforms for HybridMetal ranges and emitter history. Rig and ordinary clips replace each other. Removal restores base placement. SceneKit node transforms, pins and source exports are unaffected. FLiToStudioTests.testCombinedMeshRigPlayback covers mesh-only seek and restore, pin rejection, mixed bindings and hidden targets. StudioMCPTests exercises attachment, limits and seeking. FLiToStudioTests compares rendered frames before and after removal.
