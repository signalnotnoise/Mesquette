# ML & Assets

Model loading, weights provenance, and image preparation for mesh and Gaussian generation.
Pipeline/stage topology: [`docs/knowledge-graph.md`](../knowledge-graph.md) §9;
upstream inference lives in the remote Swift packages.

## FLiTo on Mac

Selecting FLiTo in Create switches the main viewport to Metal. SceneKit keeps its coordinator but suspends display and disconnects viewport tools until a mesh model is selected. The Mac Debug app uses cached Hugging Face weights for `MLX3DSession.imageToGaussians`. The window can use the original selected photo or load a new image. Transparent input is preserved by default. Optional foreground removal uses the runtime’s strict cutout policy.

Mac Debug exposes FLiTo for research. The inspector and MCP resolve [signalNotNoise/flito-mlx](https://huggingface.co/signalNotNoise/flito-mlx/tree/dc4841fca79dfea4784e8bdd593f6136f004be81) before entering the GPU queue. On first use the downloader verifies the pinned SHA-256 manifest and all ten files in a staging directory before installing the cache under `Caches/huggingface/models/signalNotNoise/flito-mlx/<manifest digest>`. Subsequent requests check the manifest, file set, sizes and modification times against the verification stamp. Missing or changed files trigger a fresh download. All builds exclude the legacy local weights folder.

Shap-E resolves weights outside the GPU queue. On Mac only its model load shares a cancellable FIFO queue with FLiTo. Before BF16 generation, FLiTo evicts ready session models and clears reusable MLX buffers. After each job, including failure or cancellation, it evicts FLiTo and clears the buffer pool. Mesh models reload on demand. The window retains immutable object snapshots and UUIDs. Each selected image or permitted MCP image submission adds one object. A single combined array lets the existing Metal sorter order splats across object boundaries. Position and positive uniform scale apply to centers, and scale also applies to the Gaussian radii. The source quaternions, opacity and directional colors remain unchanged. Rendering and PLY export use the same transform path. Scene edits rebuild buffers off the main actor and publish only on success. Before merging arrays, estimate the peak for joined attributes plus either Metal inputs and sort buffers or the PLY encoder’s three buffers. The budget uses the smaller of Metal’s recommended working set and 75% of RAM, less the larger of app footprint and Metal allocations to account for overlap. It is an estimate and cannot reserve memory against concurrent allocations. Metal buffer checks remain in place. Failed or cancelled additions leave the previous scene intact. The Mac Metal preview projects rotated scales into screen-space ellipses and evaluates spherical harmonics through degree three as the camera moves. A GPU histogram orders visible splats into 65,536 depth bins for back-to-front alpha blending. Ordering within a bin is approximate. The viewport redraws on demand by default. The [environment presets](../MCP.md#environment-presets) share the same camera and splats. Space samples the world ray for a starfield, nebula and optional planet. Its sun also lights the splats. Studio and Void use neutral gradient and black backgrounds. All three bypass the surface pass and pause the Earth clock. Earth sky and waves animate independently of the HUD. Reduce Motion and generation pause playback. The day cycle uses a monotonic clock and takes 120 seconds. The projection kernel shades flattened splats using their shortest rotated axis. A half-resolution pass projects soft shadows on dry ground, grass or sand, or renders mirrored reflections for water. Sky only skips that pass. Cached layers refresh on camera, viewport, surface, water level or lighting changes. Interactive lighting uses five-minute simulated steps, while sky and waves animate continuously. No lighting or environment geometry enters PLY data. The two BGRA textures cost about five bytes per viewport pixel, excluding alignment. Camera changes require both passes again. Screenshots use separate temporary render targets. The speedometer enables continuous drawing outside generation and samples Metal presentation timestamps. Each viewport hosts the shared HUD. Its snapshot updates are observed inside the HUD so polling does not invalidate the renderer. It reports FPS, Mesquette’s process memory footprint and splat count. It stays outside MCP screenshots. Export writes the full binary Gaussian PLY, including scale, orientation, opacity and harmonics. Keeping both previews in a window preserves mesh edits and avoids rerunning inference on model switches. It retains the splat buffers until the preview is cleared, replaced or the window closes. The mesh and Gaussian cameras are independent. The MCP listener follows the selected viewport. Gaussian screenshots are permission-gated offscreen Metal renders with asynchronous GPU completion, cancellation checks and off-main pixel copying and PNG encoding. The MCP client can request four 768-pixel views in sequence for inspection with screenshot permission. The client decides how to arrange objects. PLY export uses the existing local export permission and job status flow.

## Mesh generation

- Owns: getting verified weights on disk, constructing runtimes exactly
  once, GPU-stream lifecycle, and turning user images into each backend's
  expected input (`GenerationSessionStore`, `HFBundleDownloader`,
  `RuntimeAssetLocator`, `ImageBackgroundRemoval`).
- Does not own: sampling math or mesh extraction (remote
  `ShapERuntime` and `TripoSRRuntime` packages), prompt planning (Director), or rendering (3D & Export).
- Two backends, two stores, one shared contract: callers get a ready
  runtime or a thrown error; loads are cached, failures are not.
- Platform split is only in *delivery*: Background Assets is the signed
  Release path on all platforms; HF download is the universal fallback
  (and the only path in unsigned/dev builds). iOS additionally refuses
  generation unless the app is active (enforced in `ContentViewModel`).

## Core Contracts & Invariants

- **Resolution order is fixed** (`RuntimeAssetLocator.resolve`):
  bundled `runtime_bundle` → Background Assets → HF cache. The bundled
  branch is legacy engineering builds only; products never ship it
  (Release sets `EXCLUDED_SOURCE_FILE_NAMES = runtime_bundle`).
- **Weights are pinned and verified, or they don't load.** Shap-E:
  `signalNotNoise/shap-e-mlx @ d71f70a…`; TripoSR:
  `signalNotNoise/triposr-mlx @ 17a0c52…`, file
  `triposr_swift_ready.safetensors` only (the `triposr_mlx.safetensors`
  intermediate is never loaded). Every payload file is SHA-256 checked
  against the published `checksums.sha256` (TripoSR also against a
  compiled-in digest) before a `.mesquette-verified-<revision>` stamp
  allows offline reuse. Fail closed: mismatch/missing throws.
- **Scopes are real downloads, not flags.** Shap-E text scope excludes
  `clip_vision`/`image300m` (~2.3 GB); `prepareImageWeights()` resolving
  `.full` is what makes image generation legal. A `.full` stamp satisfies
  `.text`, never the reverse (`scope(_:satisfies:)`).
- **Background Assets traps without a team ID.** `AssetPackManager`
  fatal-errors (does not throw) in ad-hoc builds, so the hosted attempt is
  gated by `hasTeamIdentifier` (SecCode signing info). A do/catch around
  BA is not sufficient protection — keep the gate in front of *every* BA
  touch. Pack layout: `shap-e-text` essential, `shap-e-image` prefetch;
  the extension (`AssetDownloader`) approves all packs.
- **BPE vocab is special**: `bpe_simple_vocab_16e6.txt.gz` ships as an app
  resource (committed, 1.3 MB) because the BA packs don't carry it; the
  HF snapshot root copy is only a fallback for resource-less builds.
- **Downloads are parallel per file** (12 workers over the ~1,100 small
  tensors, byte-accurate progress; cold first launch ≈1 min on a fast link,
  was ~7 min sequential). Any downloader change must keep pin + verify +
  stamp semantics, including skip-if-digest-matches resume behavior.

## Key Design Decisions

- **The session store is an actor with an epoch-guarded load task**
  (`GenerationSessionStore` over `MLX3DSession`): concurrent first
  calls share one load; a failed waiter clears `loadTask` only if its
  epoch is still current, so retry-after-failure always works and a stale
  failure can't cancel a newer attempt. Successful loads are cached for
  process lifetime (weights are GBs; there is no unload API by design).
- **Photo orientation.** iOS and visionOS importers bake EXIF rotation and mirroring into full-resolution pixels with ImageIO off the main actor before cutout or generation.
- **Shared image controls.** All shells snapshot the selected photo and
  generation settings before loading through `GenerationSessionStore`.
  Shap-E uses the white composite by default or the original when removal
  is off. CLIP resizes and center-crops to 224 px. TripoSR uses the
  original for an alpha cutout and configurable square padding (85% fill).
  Mac and iOS fall back to the source on segmentation failure. visionOS
  reports a failed cutout. The session composites over the selected gray
  level (50% default) at 256, 384 or 512 px. TripoSR defaults to grid 256³,
  threshold 25 and query batch 8192. Its reset leaves Shap-E settings intact.
- **Cache location is `Caches/huggingface`** (materialized snapshot under
  `models/<repoID>`), deliberately purgeable: the OS may evict it, and
  the next launch simply re-downloads. Do not move weights to Documents.

## Concurrency, Memory & Platform Constraints

- **Metal stream must be born in the foreground.** `MLXForegroundGPU`
  binds MLX on the main thread after the scene is active (plus 80 ms
  settle on iOS/visionOS); creating it during launch/background makes
  IOGPU reject later command buffers. `prepareForGPUWork()` precedes
  every generation for this reason — don't remove it as "redundant".
- `RuntimeLaunchContext.isXcodePreview` (env vars, XCTest config, bundle
  path) hard-disables all MLX work; PreviewShell otherwise SIGABRTs.
- MLX limits reusable buffers to 256 MiB on macOS and iOS and 512 MiB on visionOS. `cacheLimit` is *not* weights memory (~2.5 GB active
  for Shap-E text; TripoSR file alone is 1.67 GB) — shrinking it does not
  prevent jetsam, it forces per-layer reallocations.
- TripoSR's facade `generate` is synchronous CPU/GPU work inside an async
  wrapper; it must remain inside `withMLXError` (@concurrent) at call
  sites or the main actor freezes for the whole extraction.
- Vision masks are one-component **Float32** (`L00f`) on current OSes,
  UInt8 (`L008`) historically. Any new mask reader must switch on
  `CVPixelBufferGetPixelFormatType` (see `maskBounds`).

## Known Gotchas / Do Not Break

- `waitUntilLoadFinishes()` swallows load errors on purpose (splash must
  dismiss); Generate is the only place the real failure surfaces.
- Stamp trust is existence-only after first verification; a corrupted
  cache file post-stamp will not be re-hashed until the stamp/scope
  changes. Deleting the stamp forces a full re-verify.
- `prepareImageWeights()` resolving `.full` does not retro-load image
  weights into an already-created `ShapERuntime` — ordering vs first
  image generate matters; keep the call before image generation.
- `scripts/package-asset-packs.sh` refuses to package an unverified
  `runtime_bundle/`; stage it with `scripts/fetch-weights.sh`. Its
  `.env` sourcing is strict shell — multi-line pasted keys break it.
- `AssetPackManager.url(for:)` results must not be persisted across
  launches (system may relocate pack storage).

## Verification

- `HFBundleDownloaderTests` — pins/digests, scope globs, checksum
  parse/filter, fail-closed verify. `ImageBackgroundRemovalTests` —
  alpha bounds + 0.85 canvas math. `ModelSelectionTests` — picker gating.
- Runtime suites live upstream (`ShapERuntimeTests`, TripoSR parity in
  foundations); Mesquette-side evidence is build + through-app runs.
- Cannot verify here today: signed Background Assets download (needs
  team-signed build + uploaded packs or `ba-serve`), and the unit tests
  themselves (run on macOS, see AGENTS Verify).
