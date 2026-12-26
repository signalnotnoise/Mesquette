# Mesquette

On-device 3D ideation for Apple platforms. Describe a scene (or drop a
photo), Apple Foundation Models split it into named objects, and Shap-E
(`text300m`, running locally via MLX) sculpts one mesh per object — placed
where you dropped pins on a virtual table. No cloud, no API keys, no
per-generation cost.

Mac is the primary UI; iPhone, iPad, and visionOS shells share the same
generation core. Export results as USDZ or OBJ+MTL.

The Mac Create panel has two mesh backends,
**Shap-E** (text or image; powers pin scenes) and **TripoSR**
(image-to-3D only, cleaner geometry; weights download on first use
from `signalNotNoise/triposr-mlx`, checksum-verified).

> Set expectations: Shap-E produces soft, blobby drafts, not production
> assets. Mesquette is a private, offline sketchbook for 3D ideas — the
> pin-based scene staging is the point, not mesh fidelity.

## Gaussian splats on Mac

Select **Create → Model → FLiTo** to switch the main viewport to Metal. Select Shap-E or TripoSR to resume the mesh scene. Choose a photo or use the current original image. Enable **Remove background** for photos that need a foreground cutout. Keep it off for transparent PNGs.

[Apple’s FLiTo terms](https://huggingface.co/apple/FLiTo/blob/main/LICENSE) limit use to noncommercial scientific research and academic development and exclude product development.

Mac Debug downloads about 5 GB from [signalNotNoise/flito-mlx](https://huggingface.co/signalNotNoise/flito-mlx/tree/dc4841fca79dfea4784e8bdd593f6136f004be81) on first FLiTo generation through the inspector or MCP. Mesquette verifies the pinned checksum manifest and all ten files before caching them for offline reuse. No model folder is required in the project. Click **Generate splats** to render the Gaussian scene in Metal. Drag to orbit, scroll to zoom and double-click to reset the camera.

Use **Export PLY…** before clearing the preview or closing the window. The binary 3D Gaussian PLY includes opacity, scale, rotation and spherical harmonics for use in a splat viewer. Choose another photo and click **Add to scene** to keep multiple objects together. **Clear scene** removes the temporary Gaussian objects. Mesh history stays separate.

The Mac viewport uses the standalone [HybridMetal Swift package](https://github.com/signalnotnoise/hybrid-metal-swift) for triangle and Gaussian rendering. The project resolves the published package from GitHub. For renderer development, clone `hybrid-metal-swift` beside `Mesquette` and add the checkout to `Mesquette-Dev.xcworkspace` as a local package override. Opening `Mesquette.xcodeproj` directly uses the remote dependency.

Use the right sidebar icon beside the speedometer to hide or restore the Create panel in any Mac viewport.

For meshes or a mixed scene, enable **Combined viewport** under Model. Switch generators to add objects while keeping the same Metal view. Turn it off for SceneKit pin editing. See [combined viewport controls](docs/MCP.md#combined-viewport).

In combined mode or after generating a FLiTo scene, turn on **Environment** and choose a preset. **Space** surrounds the scene with stars, a nebula and an optional planet. Adjust the star density, nebula color, planet radius, sun and ambient light. **Studio** uses a neutral gradient. **Void** uses black. These three presets hide the floor and pause Earth playback. Switch back to Earth to recover the previous surface.

In **Earth**, choose Ground (default), Sand, Grass, Water or Sky only. Lighting adjusts the strength of directional light and projected ground shadows. Only Water uses reflections and a waterline. Scrub **Time of day** in 15-minute steps or enable **Day cycle** for a two-minute loop. Turn the cycle off to hold the current hour. Try 06:00 with yaw 180° for sunrise or 18:00 with yaw 0° for sunset. Reduce Motion pauses playback. Lighting is a viewport effect and leaves exported PLY colors unchanged.

## Requirements

- Apple Silicon Mac (building) / Apple Silicon device (running)
- macOS 26+, iOS 26.2+, or visionOS 26.2+
- Recent Xcode (developed against Xcode 27 beta; Foundation Models
  `.contentTagging` requires the latest SDKs)
- ~5 GB free disk for model weights

## Getting the code

Mesquette builds on three standalone Swift packages (all MIT):
[mlx-3d-runtime-swift](https://github.com/signalnotnoise/mlx-3d-runtime-swift)
(unified generation session + mesh values),
[shap-e-mlx-swift](https://github.com/signalnotnoise/shap-e-mlx-swift)
(`ShapERuntime` types used across the app), and
[triposr-mlx-swift](https://github.com/signalnotnoise/triposr-mlx-swift)
(transitively, via the unified runtime). There are no submodules.

```sh
git clone https://github.com/signalnotnoise/Mesquette.git
```

## TRELLIS.2 and the Metal viewport

The project uses TRELLIS.2 0.2.0, MLX3DRuntime 0.6.0 and HybridMetal 0.2.0 for image generation, material-aware USDZ export and mesh LOD. Clone the private SpatialRig package beside the project as described below. The gated DINOv3 checkpoint requires your own approved Hugging Face account. No weights are included. See [material handling](docs/wiki/3D-and-Export.md) and [MCP controls](docs/MCP.md).

For local viewport profiling, point `MQ_SESSION_FILE` at the active MCP token file and run `/usr/bin/python3 scripts/profile-viewport.py --help`. Keep tokens and profiler recordings private.

## Model weights (not in git, not in the app)

Weights are OpenAI's Shap-E + CLIP tensors converted for MLX (MIT, see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)), published at
[signalNotNoise/shap-e-mlx](https://huggingface.co/signalNotNoise/shap-e-mlx)
**v0.1.0** (revision `d71f70a09b9c03535188d006a719edda5c19a6eb`).
You don't fetch them manually. Resolution order at runtime
(`RuntimeAssetLocator`):

1. a `runtime_bundle` copied into the app (legacy engineering builds),
2. Apple-hosted Background Assets packs (Release; signed builds only),
3. the pinned Hugging Face bundle, snapshot-downloaded on first launch
   into `Caches/huggingface` by `HFBundleDownloader` and SHA-256
   verified against the published `checksums.sha256` (text weights
   first, image weights on first image generation; verified snapshots
   are reused offline).

So a fresh clone builds immediately (~88 MB app) and the first launch
downloads the model. `./scripts/fetch-weights.sh` still exists, but
only to stage `runtime_bundle/` when packaging Background Assets
(`scripts/package-asset-packs.sh`).

Debug builds read weights from `runtime_bundle/`; Release builds deliver
them through Apple-hosted Background Assets (`AssetPacks/` +
`AssetDownloader/`).

## Build

```sh
xcodebuild -scheme Mesquette -destination 'platform=macOS,arch=arm64' build
```

Or open `Mesquette.xcodeproj` in Xcode and run the `Mesquette` scheme.
You will need your own development team selected for signing (App Groups
and Background Assets require it).

## How it works

| Layer | Owns |
|---|---|
| Pins + code | Where meshes sit (x, y, z), empty vs filled |
| Foundation Models | Named objects, floor vs airborne, leftover extras |
| Shap-E (`ShapERuntime`) | Geometry + vertex colors |
| Viewport | Camera, drag, pin clicks |

The architecture, invariants, and generation flows are documented in
[docs/knowledge-graph.md](docs/knowledge-graph.md) (machine copy:
`docs/knowledge-graph.json`). If you change Swift code, update the graph
and run `scripts/check-knowledge-graph.sh` — see [AGENTS.md](AGENTS.md).

## Local MCP director on Mac

See the [MCP reference](docs/MCP.md) for all 51 tools in the animation-enabled dev workspace (35 in the standalone project), viewport compatibility, permissions, JSON examples, troubleshooting and Codex and Ollama workflows.

Click **MCP** in the lower right of the viewport, enable local control and choose **Copy session token**. Only one window can own port 8765. The server is off by default. Turning it off or closing the studio revokes the token and the separate screenshot, text generation, image generation and export permissions. Jobs already submitted may finish. Session job IDs expire when the listener stops. Switching viewports preserves access to existing jobs with their original permissions.

For Codex CLI, register the endpoint once.

```sh
codex mcp add mesquette --url http://127.0.0.1:8765/mcp --bearer-token-env-var MESQUETTE_MCP_TOKEN
```

Each time you enable the server, copy the new token and start a fresh client from that Mac.

```sh
MESQUETTE_MCP_TOKEN="$(pbpaste)" codex
```

Try “List the models, move the first unpinned one to [1, 0, 0], rotate it 30 degrees around Y, then frame the scene.” Unlock the camera for camera tools. Use ⌘Z for entity edits. Changes are local to the viewport and can reset when a model is rebuilt. They leave source meshes, history exports and pins unchanged. Explicit MCP exports capture the displayed transforms.

**New Scene** requires a single open studio because windows share history. It clears models, copies, pins, generation history and undo only after local approval. Save USDZ and Clear writes visible geometry with its transforms to Mesquette’s Exports folder and reveals it in Finder. The file excludes hidden models, history and pins. If nothing is visible, only Cancel and Clear Without Saving are offered. A failed save leaves the scene intact. The MCP connection and generation settings survive the reset.

**Image workflow** starts with a PNG or JPEG. A client with a text-to-image tool can create the reference first, then send its base64 bytes to `generateFromImage` for 3D reconstruction.

T3 project registration uses `http://127.0.0.1:8765/mcp` with the Authorization header set to `Bearer ` followed by the session token. Refresh the T3 secret after restarting the listener. Keep the token out of source control.

| Tool | Arguments and result |
|---|---|
| `getRendererCapabilities` | No arguments. Available models, selection, settings, permissions, camera tools and environments. |
| `getViewportSize` | No arguments. Read live viewport pixels, backing scale and mode. |
| `resizeViewport` | Set integer pixel `width` and `height` for this Mac window. Preserves camera settings and sidebar visibility. |
| `getRendererStats` | No arguments. Recent FPS, app memory, visible meshes, triangles, Gaussian objects and splats. |
| `selectGenerationModel` | `model` is `shapE`, `tripoSR` or `flito`. Requires the corresponding generation permission. |
| `setGenerationSettings` | Update the selected model with a [validated settings patch](docs/MCP.md#generator-and-renderer-controls). |
| `createScene` | No arguments. Requests local confirmation to clear the current window. Poll `getScene.newSceneStatus` for `created`, `cancelled` or `failed` after `pending` or `saving`. |
| `getScene` | `sceneId`, `newSceneStatus`, camera and visible entities with UUIDs, pin status, positions, Euler angles and bounds. Prompts are omitted. |
| `getSceneSize` | World min, max and size of model bounds, or `{"empty":true}`. |
| `placeEntity` | `id`, `position` as world [x,y,z], Y up for SceneKit and Z up for FLiTo or combined. |
| `rotateOnXEntity`, `rotateOnYEntity` | `id`, absolute `degrees` in −360…360. |
| `moveCamera` | `eye` and `target` as world [x,y,z]. Returns actual values after camera limits. |
| `frameScene` | Fit the camera to the models. |
| `generateEntity`, `generateBatch` | Enable **Allow Shap-E text generation**. Supply a text `prompt` and for a batch a `count` of 2 or 4. One job at a time. Returns `jobId` and ordered `entityIds`. The studio keeps its draft and picker state. |
| `generateFromImage` | Enable **Allow image-to-3D generation**. Supply `model` (`shapE`, `tripoSR` or `flito`) and `imageBase64` (raw base64 PNG or JPEG). Optional `count` defaults to 1. Shap-E also accepts 2 or 4. Returns the same job and entity IDs as text generation. |
| `getGenerationStatus`, `cancelGeneration` | Pass the current session's `jobId`. Cancellation is cooperative. Wait for completed, cancelled or failed before starting another job. |
| `scaleEntity` | `id` and absolute uniform `scale` from 0.01 to 100. |
| `duplicateEntity`, `removeEntity` | Unpinned `id` only. Duplicates start in place with a new ID. Removal detaches the display node and keeps history. |
| `exportEntity`, `exportScene` | Enable local exports. Supply `format` (`usdz` or `obj`) and for an entity its `id`. Exports one flattened world-space mesh including visible copies, excluding studio fixtures. USDZ supports baked color. OBJ uses one average material. |
| `getExportStatus` | Poll with `jobId`. Returns the unique local file path and optional MTL path in the app's Application Support/Mesquette/Exports directory. No caller-supplied paths. |
| `takeScreenshot` | PNG of the active viewport. Gaussian captures use the current camera and a maximum edge of 1,600 pixels. Enable **Allow viewport screenshots** separately. |
| `setCombinedView` | `enabled` boolean. Show meshes and splats in one Z-up Metal viewport. Disable to return to the selected model’s native view. |
| `setGaussianEnvironment` | FLiTo or combined. Choose `earth`, `space`, `studio` or `void` without moving the camera. See [all settings and the Space example](docs/MCP.md#environment-presets). |
| `orbitGaussianCamera` | FLiTo or combined. Absolute `yaw` (−360…360°), `pitch` (−88.8…88.8°) and `zoom` (0.3…6). Optional `skybox` and `dayCycle` booleans and decimal `timeOfDay` (0 ≤ hour < 24) control the environment. |
| `inspectGaussianScene` | FLiTo or combined. No arguments. Requires screenshot permission. Returns four labeled PNGs without moving the camera. |
| `exportGaussianPLY` | Splats only. No arguments. Enable local exports and poll `getExportStatus` for the combined world-space PLY. |

When FLiTo is selected, `getScene` reports readiness, splat count, preset, Space settings, surface, lighting strength, water level, skybox, time of day, cycle setting and camera. `getSceneSize` measures splat centers in Z-up coordinates. `frameScene` resets the camera. Mesh rotations, mesh exports and scene resets stay unavailable in this mode.

**Building a Gaussian scene through MCP**

1. Select FLiTo with `selectGenerationModel` or the picker. Enable image generation and viewport screenshots separately. Prepare one PNG or JPEG per object. The inspector’s background removal setting applies to each submission.
2. Call `generateFromImage` with `model` set to `flito` and the first image. Poll `getGenerationStatus` with its `jobId` until completed. Repeat sequentially. Each success appends a new object. Use `cancelGeneration` to cancel your own active job.
3. Use `getScene` to read entity IDs. Use `placeEntity` with absolute [x,y,z] coordinates and `scaleEntity` with a uniform multiplier. `duplicateEntity` copies an object in place. `removeEntity` removes it from the temporary scene.
4. Call `inspectGaussianScene` after arranging objects. Check front, right, rear and elevated PNGs for overlap and spacing. Adjust placement and inspect again before exporting. The four views leave the interactive camera unchanged.

The client chooses the model and may forward tool results to an outside provider. For an entirely local setup, use a local model with an MCP host that supports tool calls. Mesquette does not start an Ollama process or run an autonomous planning loop.

The endpoint accepts stateless MCP JSON requests over HTTP/1.1 POST with a bearer token, explicit Content-Length and a 64 KiB body limit (9 MiB while image generation is enabled). Images are limited to 6 MiB before encoding, 50 megapixels and 16,384 pixels per side. The app corrects orientation and downsamples to at most 2,048 pixels per side before model preparation. Invalid image data fails the queued job. No file paths or URLs are accepted. Use the numeric loopback URL. Browser Origin headers, chunked uploads and streaming GET are unsupported.

## Tests

Planner/layout tests live in `MesquetteTests/` and run on macOS:
`xcodebuild test -scheme Mesquette -destination 'platform=macOS,arch=arm64'`.

## License

MIT © signalnotnoise — see [LICENSE](LICENSE). Model weights and other
third-party components keep their original licenses — see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

This is a personal project shared as-is; issues and PRs are welcome but
support is best-effort.

### Local Gaussian animation development

Place the independent SpatialRig Swift package at `../spatial-rig-swift` before opening the project. Xcode resolves this local dependency for both builds. The development workspace exposes [nine rig tools](docs/MCP.md#spatialrig-articulation) for rigid Gaussian parts and visible unpinned meshes in Combined view, including mixed rigs.

HybridMetal 0.2.0 includes the range API. The optional `../Mesquette-Dev.xcworkspace/Animation.xcconfig` file enables the seven [timeline tools](docs/MCP.md#gaussian-timeline) for that workspace. Set `ANIMATION_signalnotnoise = HYBRID_ANIMATION` there, replacing `signalnotnoise` with the workspace parent directory's basename as a C identifier if different. The standalone project continues using the published renderer. Confirm the active build with MCP `tools/list`.
