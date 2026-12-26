# Mesquette MCP reference

Use the Mac studio as a local 3D workspace from an MCP client. Start with [connection setup](#connect), then try a [mesh or Gaussian scene](#scene-workflows). The [tool reference](#tool-reference) covers all 51 tools in the animation-enabled dev workspace (35 in the standalone project).

## Connect

1. In the Mac viewport, open **MCP** and enable **Allow local MCP control**. One window can own the default endpoint `http://127.0.0.1:8765/mcp`. Use the address shown in that window.
2. Choose **Copy session token**. For a file-based client, choose **Write token.txt**, then **Copy path**. Mesquette stores the file under `Application Support/Mesquette/MCP/token.txt` inside its macOS container with mode `0600`. The listener refreshes it on start and empties it on normal stop. **Stop writing** clears the file and disables future writes. If you previously chose a project file, enable writing once and update your client to the copied path. Mesquette leaves the old file untouched.
3. Enable only the permissions needed for your task. Local control already allows scene queries, camera movement and unpinned viewport edits.

| Short name | Additional Mac toggle |
|---|---|
| Text | Allow Shap-E text generation |
| Image | Allow image-to-3D generation |
| Export | Allow local model and scene exports |
| Capture | Allow viewport screenshots |

Stopping the listener or closing its window revokes the token, clears the permissions and expires job IDs. Work already started may finish. Copy a fresh token after restarting. Closing one HTTP connection between requests is fine.

### Codex CLI

Register once on the same Mac.

```sh
codex mcp add mesquette --url http://127.0.0.1:8765/mcp --bearer-token-env-var MESQUETTE_MCP_TOKEN
```

With the current token on the clipboard, launch a new client from the project directory.

```sh
MESQUETTE_MCP_TOKEN="$(pbpaste)" codex
```

Try “Call getScene and tell me which viewport is active. List the visible objects without changing them.”

### Ollama with an MCP host

Choose a host that supports HTTP MCP servers, bearer authentication and an Ollama model capable of tool calling. Configure the host to use the loopback URL above and set its secret header to `Authorization: Bearer <session-token>`. Select the model in the host and refresh its tool list. The host handles MCP requests. Mesquette does not launch Ollama. For visual review, the host must pass image results to a vision-capable model. A remote provider may receive prompts, images or tool output.

## Tool reference

All arguments are required unless marked optional. Use `{}` for no arguments. Unknown keys are rejected. IDs are UUID strings. Vectors are three finite numbers in `[x,y,z]` order, each from −100 to 100. Send JSON numbers and booleans directly.

- **Mesh** means the SceneKit viewport with Shap-E, TripoSR or TRELLIS.2. Y is up.
- **Gaussian** means FLiTo in the Mac Debug research build. Z is up. Select FLiTo with `selectGenerationModel` or the picker before submitting a Gaussian image. See [research restrictions](../README.md#gaussian-splats-on-mac) and the [model license](https://huggingface.co/apple/FLiTo/blob/main/LICENSE).
- **Both** includes combined mode. The selected viewport determines the behavior. The server advertises the full list even when a viewport or permission is unavailable. Use `getScene` to identify the active viewport.

### Combined viewport

Enable **Combined viewport** under Model or call `setCombinedView` with `{"enabled":true}`. The selected generator stays unchanged. Mesh-only scenes can use the same sky, lighting, ground, water, orbit and inspection controls as splats. Use `selectGenerationModel` or the picker to add a different kind of object. Generation, export and capture permissions still apply.

Read `getScene` and wait for `ready` before capture. The `combined` viewport labels each entity with `kind` (`mesh` or `gaussian`). Use Z up for both, including `placeEntity`. A SceneKit position [x,y,z] appears as [z,x,y]. Bounds include visible triangles and splat centers. Use `orbitGaussianCamera` or `frameScene` for the shared camera. Placement, scaling, duplication and removal use entity IDs and respect pin locks. Disable combined mode and select a mesh model for pin editing, mesh rotation, `moveCamera` or `createScene`.

Screenshots include both layers. Mesh exports remain mesh-only and `exportGaussianPLY` includes only splats.

### Generator and renderer controls

| Tool | View | Arguments | Result and requirements |
|---|---|---|---|
| `getRendererCapabilities` | Both | `{}` | Returns `models`, selected `model`, `settings`, `busy`, `permissions` (text, image, screenshots, export), `viewport`, `up`, `combinedView`, `cameraTools` and `environments`. Presets apply in Metal views. Model availability does not imply downloaded weights. |
| `getViewportSize` | Both | `{}` | Returns `width`, `height`, `backingScale` and `viewport`. FLiTo and combined use Metal drawable pixels. SceneKit uses backing bounds. |
| `resizeViewport` | Both | `{"width":1254,"height":1600}` | Resizes the active studio window and returns the verified size. Each dimension must be an integer from 1 to 16384 pixels. |
| `getRendererStats` | Both | `{}` | Returns `viewport`, `fps`, `memoryBytes`, `meshCount`, `triangleCount`, `gaussianObjectCount` and `splatCount`. Counts include visible instances. |
| `selectGenerationModel` | Both | `model` string | Shap-E (`shapE`) requires Text or Image. TripoSR (`tripoSR`), TRELLIS.2 (`trellis2`) and FLiTo (`flito`) require Image. Returns `model` and `settings`. |
| `setGenerationSettings` | Both | One or more fields below | Same permissions as selection. Background removal always requires Image. Returns `model` and all resulting `settings`. |

**Repeatable viewport measurements.** Both tools use the existing local MCP permission. No macOS Accessibility helper or screenshot permission is needed. Save the original width and height from `getViewportSize`. Call `resizeViewport` outside full screen, then read the size again before sampling `getRendererStats` over several loops with a fixed camera. Restore the original dimensions using the same command. Metal PNG captures cap the long side at 1600 pixels and can differ from the live drawable.

The window must fit the display with its current sidebar and title bar. Use dimensions that align to whole points at the reported backing scale. If the layout cannot reach the exact target, the command rejects it or restores the previous frame. Hide the Create panel locally if space is tight. Changing window size does not alter scene geometry or camera settings.

For an automated comparison, set `MQ_SESSION_FILE` to the path of a readable session token file and run the following from the repository root. Use a visible, playing Earth scene with ground, skybox, fixed time of day and a stationary camera. Keep the sidebar and window unchanged during sampling.

```sh
scripts/profile-viewport.py /tmp/mesquette-profile --pixels 1254 1600 --compare-sky
```

The [profiling script](../scripts/profile-viewport.py) uses localhost port 8765 and creates a new output directory. Each condition gets three 30-second samples by default. The JSON files record the rolling FPS reported by MCP, process footprint in bytes, viewport and geometry counts. Null FPS readings are excluded. Comparing ground to sky includes terrain shading and shadow rendering. For a single condition omit `--compare-sky`. Omit `--pixels` to keep the current size. The script attempts to restore the original dimensions and surface on exit. Optional `--cpu-sample` collects a separate CPU stack sample and memory summary. Optional `--trace "Game Performance"` or `--trace "Metal System Trace"` records a separate Instruments trace and exports its table index. Both diagnostics run after FPS sampling at the tested size, with ground restored for comparisons. This needs a working Xcode tracing service and permission to profile the process.


Read tools need only local MCP access. The viewport is `sceneKit`, `flito` or `combined`. Memory is the app’s physical footprint in bytes, including unified GPU allocations. Unavailable measurements are JSON `null`. FPS uses recent SceneKit render or Metal presentation timestamps, even with the HUD hidden. An idle viewport can have no recent FPS. Polling does not force rendering.

For frame-rate comparisons, record the HUD state, camera motion and display refresh rate. SceneKit counts `willRenderScene` callbacks. Metal counts actual drawable presentations. With the performance HUD active or animations playing, the Metal canvas uses the MTKView timer with its default 60 FPS preference. Otherwise it draws on demand, including during MCP camera movement. A stable 60 FPS reading alone cannot establish GPU saturation. Compare GPU frame times separately.

Selection and settings follow the Mac picker and affect subsequent jobs. Both reject changes during generation, image processing, capture, a scene reset or active viewport gestures. They never start generation or grant permissions. Mesh selection persists across launches. Enable combined mode before switching to keep both layers visible. TripoSR, TRELLIS.2 and FLiTo accept images only. Keep the `generateFromImage.model` argument consistent with your selection. A settings patch is atomic. Unsupported fields, invalid values and empty patches fail.

| Model | Settings |
|---|---|
| Shap-E and TripoSR | Integer `gridSize` 32–512, integer `queryBatchSize` in 512, 1024, 2048, 4096, 8192 or 16384, boolean `usesGPU` |
| Shap-E | Integer `steps` 4–256, number `guidanceScale` 1–30, integer `seed` 0–2147483647, boolean `removeBackground` for images |
| TripoSR | Integer `imageSide` 256, 384 or 512, integer `foregroundPercent` 50–100, integer `backgroundPercent` 0–100, integer `threshold` 1–50 |
| TRELLIS.2 | `setGenerationSettings` accepts only integer `seed`. To override the pipeline for one image, use `generateFromImage`. |
| FLiTo | Boolean `removeBackground` only. Use true for opaque studio backgrounds and false for clean transparent cutouts. |

### TRELLIS.2 image generation

Enable Image access and select `trellis2`. The first run needs the TRELLIS.2 bundle and an approved Hugging Face account for DINOv3. Configure `HF_TOKEN` locally and keep it out of MCP arguments.

| Studio preset | `generateFromImage.pipeline` |
|---|---|
| Preview | `"512"` |
| Standard (fresh session) | `"1024"` |
| High | `"1024_cascade"` |

Omit `pipeline` to inherit the current studio selection, including any manual override. An explicit value applies to one job and is recorded in its history. Numbers, `"1536_cascade"` and pipeline overrides for other models are rejected. Poll `getGenerationStatus` for progress.

Replace the placeholder with raw base64 for a PNG or JPEG up to 6 MiB.

```json
{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"generateFromImage","arguments":{"model":"trellis2","pipeline":"512","imageBase64":"<base64>"}}}
```

### Example calls for a mixed scene with Image permission and FLiTo available

```json
{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"getRendererCapabilities","arguments":{}}}
```
```json
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"setCombinedView","arguments":{"enabled":true}}}
```
```json
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"selectGenerationModel","arguments":{"model":"flito"}}}
```
```json
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"setGenerationSettings","arguments":{"removeBackground":true}}}
```
```json
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"getRendererStats","arguments":{}}}
```

### Scene and camera

| Tool | View | Arguments | Result and requirements |
|---|---|---|---|
| `getScene` | Both | `{}` | Mesh returns `sceneId`, `newSceneStatus`, `camera` and visible `entities`. Gaussian returns `viewport: "flito"`, `up: "Z"`, `busy`, `ready`, `splatCount`, all [environment settings](#environment-presets), `entities` and camera when available. |
| `getSceneSize` | Both | `{}` | World vectors `min`, `max`, `size`. Empty mesh scenes return `{"empty":true}`. Gaussian bounds measure splat centers and require a preview. |
| `createScene` | Mesh | `{}` | Requests local approval in a single idle studio. Returns `status`. Poll `getScene.newSceneStatus` as described below. |
| `moveCamera` | Mesh | `eye`, `target` vectors | Unlock the camera first. Keep points at least 0.18 units apart. Returns the actual `eye`, `target`, `mode` after rig limits. |
| `frameScene` | Both | `{}` | Fits visible meshes with camera unlocked. In Gaussian and combined modes resets yaw and pitch to zero and zoom to 1. Returns `camera`. |
| `setCombinedView` | Both | `enabled` boolean | Show meshes and splats in one Z-up Metal viewport. Disable to return to the selected model’s native view. |
| `setGaussianEnvironment` | Gaussian or combined | All optional. `environment`, `surface`, `skybox`, `timeOfDay`, `dayCycle`, `lightStrength`, `waterLevel`, `starDensity`, `nebulaColor`, `planet`, `planetRadius`, `sunIntensity`, `ambientLight` | Returns the settings below. Works before generation and leaves the camera and objects in place. |
| `orbitGaussianCamera` | Gaussian or combined | `yaw` −360…360°, `pitch` −88.8…88.8°, `zoom` 0.3…6, optional booleans `skybox` and `dayCycle`, optional decimal `timeOfDay` (0 ≤ hour < 24) | Sets absolute orbit and returns `camera`. Read environment settings with `getScene`. |
| `takeScreenshot` | Both | `{}` | Capture permission. One viewport PNG. Gaussian uses the current camera with a maximum edge of 1,600 pixels. |
| `inspectGaussianScene` | Gaussian or combined | `{}` | Capture permission and an idle preview. Four alternating label/PNG pairs at 768 × 768. Front (0°, 0°), right (90°, 0°), rear (180°, 0°), elevated (45°, 40°) in yaw/pitch order. Leaves the camera unchanged. |

### Environment presets

Use `setGaussianEnvironment` before or after generating objects. Read the same fields in `getScene`. These are local viewport settings. They affect screenshots and four-view inspection and leave exported PLY data unchanged.

| Argument | Values | Default and behavior |
|---|---|---|
| `environment` | `earth`, `space`, `studio`, `void` | Earth. Space has an orbital sky. Studio uses a neutral gradient. Void is black. |
| `skybox` | Boolean | Off initially. Calling this tool enables the selected preset unless explicitly false. |
| `surface` | `ground`, `sand`, `grass`, `water`, `sky`, `none` | Ground. Floorless presets report none. On Earth none selects sky. |
| `timeOfDay` | Decimal hour, 0 ≤ hour < 24 | 18. Setting the hour stops the cycle unless explicitly restarted. |
| `dayCycle` | Boolean | False. The Earth clock pauses outside Earth and resumes on return if enabled. |
| `lightStrength` | 0…1 | 0.75, Earth directional lighting and shadows. |
| `waterLevel` | 0…0.35 | 0.12, water only. |
| `starDensity` | 0…1 | 0.85, Space star coverage. Zero hides stars. |
| `nebulaColor` | Six hex digits prefixed with # | #542B88. Use #000000 to hide the nebula. |
| `planet` | Boolean | True. Controls the Space planet and atmospheric glow. |
| `planetRadius` | 0.05…0.6 | 0.26 in units of the distance to the planet center. |
| `sunIntensity` | 0…2 | 1.4, Space sun and directional illumination. |
| `ambientLight` | 0…1 | 0.35, Space fill light. |

**Example — orbital scene.** Start at yaw 0°, pitch 0° and zoom 1 to see the planet to the right. Orbit to inspect the starfield. No floor, horizon or waterline cuts through the objects.

```json
{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"setGaussianEnvironment","arguments":{"environment":"space","surface":"none","starDensity":0.85,"nebulaColor":"#542B88","planet":true,"planetRadius":0.35,"sunIntensity":1.4,"ambientLight":0.15}}}
```

Send `{"environment":"earth"}` to restore the previous Earth surface. A named Earth surface by itself also selects Earth. Combining a floorless preset with any surface except `none` fails without applying changes. Omitted Space parameters persist.

**Choosing a surface.** Call `setGaussianEnvironment` with `ground` for neutral matte ground (default), `grass` for a meadow, `sand` for a desert, `sky` for a floating subject or `water` for a harbor. Only water fades low splats and reflects the scene. Its level defaults to 0.12 relative to the smaller of scene height and radius. Dry surfaces sit at the lowest splat center. The lighting slider defaults to 0.75. Zero disables directional shading and projected shadows. Lighting uses approximate normals and leaves exported data unchanged.

The tool enables the environment unless `skybox` is explicitly false. Omitted surface, water level and strength settings persist. Read `getScene` before modifying an existing composition. For example, use this call for a greenhouse on dry ground at 08:30.

```json
{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"setGaussianEnvironment","arguments":{"surface":"ground","lightStrength":0.8,"timeOfDay":8.5}}}
```

**Earth day cycle.** Enable `skybox` to see the environment. The default hour is 18. Set `timeOfDay` to 6.5 for 06:30. Setting an hour stops the clock unless you also pass `dayCycle: true`. A cycle lasts 120 seconds. Send `dayCycle: false` alone with the required orbit arguments to hold the current time. Other camera changes preserve the settings. Reduce Motion, active generation and hiding the sky or viewport pause the clock. The cycle flag reports the requested setting during a pause. Four-view inspection holds the same hour across all views.

**New Scene is destructive.** Wait while the status is `pending` or `saving`. Only `created` indicates a reset. Refresh the scene ID and discard prior mesh entity and generation job IDs. Approval clears mesh history, copies, pins and undo. The optional USDZ save includes visible transformed meshes only. Cancellation (`cancelled`) and save failure (`failed`) preserve the scene. No tool can approve the dialog.

### Objects

Use IDs from the current scene. Mesh edits require an unpinned model and no active gesture. They affect the viewport and its exports, leaving generation records and source meshes unchanged. Camera locking preserves edits. Replacing geometry or changing recorded placement can reset them. Use ⌘Z in the active mesh viewport. Gaussian objects live in a separate temporary scene. Wait until it is idle before editing.

| Tool | View | Arguments | Result |
|---|---|---|---|
| `setSceneEffects` | FLiTo or combined | Optional `haze`, `fog`, `clouds`, `rain`, `snow`, `lightning`, `emitters` | Patch weather levels from 0 to 1 and replace the emitter list. Read back via `getScene.effects`. |
| `setAfterburners` | FLiTo or combined | `id`, `nozzles`, `plume` | Attach 0–4 local XYZ nozzle points and one nonzero exhaust vector (direction and length) to a Gaussian object. Send empty nozzles and a zero vector to clear. |
| `applyRig` | Metal development build | `definition`, `bindings` | Replace the timeline with a validated SpatialRig scene. |
| `getRig` | Metal development build | `{}` | Read original definition, current parents, bindings, pose and world transforms. |
| `getPose` | Metal development build | `{}` | Sample joint coordinates and world transforms at the playback cursor. |
| `setJoint` | Metal development build | `node`, `values` | Set coordinates in axis order, preserving other joints. |
| `setPose` | Metal development build | `pose` | Replace joint state. Omitted joints reset. |
| `attachEntity` | Metal development build | `node`, `socket`, optional `offset` | Snap a free prop root to the named socket. |
| `detachEntity` | Metal development build | `node` | Release the prop at its sampled world transform. |
| `applyRigClip` | Metal development build | `clip` | Validate joint keyframes and play unless Reduce Motion is on. |
| `removeRig` | Metal development build | `{}` | Restore stored placements. |
| `applyAnimation` | Metal development build | `name`, `duration`, `loop`, `tracks`, optional `parents`, `camera` | Validate and replace the current clip atomically. Starts immediately unless Reduce Motion is enabled. |
| `listAnimations` | Metal development build | `{}` | Read the active clip, targets, track types, cursor, speed and playback state. |
| `playAnimation` | Metal development build | `{}` | Resume or restart a finished clip. Requires motion enabled. |
| `pauseAnimation` | Metal development build | `{}` | Hold the current pose and exhaust phase. |
| `seekAnimation` | Metal development build | `time` | Pause at an absolute second in the clip, endpoints included. |
| `setPlaybackSpeed` | Metal development build | `speed` | Change rate from 0.1 to 4 without jumping. |
| `removeAnimation` | Metal development build | `{}` | Restore stored placements and independent exhaust playback. |
| `placeEntity` | Both | `id`, `position` vector | Sets absolute world position. Returns the edited object. |
| `scaleEntity` | Both | `id`, `scale` 0.01…100 | Sets absolute uniform scale. Returns the edited object. |
| `rotateOnXEntity` | Mesh | `id`, `degrees` −360…360 | Sets the absolute display X Euler angle. Returns the edited object. |
| `rotateOnYEntity` | Mesh | `id`, `degrees` −360…360 | Sets the absolute display Y Euler angle. Returns the edited object. |
| `startEntityEdit` | FLiTo or combined | `id`, `operation` | Queue `duplicateEntity` or `removeEntity` for a Gaussian object. Returns `jobId`, `status` and the affected ID. |
| `getEditStatus` | Both | `jobId` | Latest edit in this session only. Wait for `completed` before using the new ID. On `failed`, inspect `error`. |
| `duplicateEntity` | Both | `id` | Returns a copy with a new ID at the same transform. Move the copy to see it separately. |
| `removeEntity` | Both | `id` | Returns `removed` with the ID. Mesh history survives. Removing the last Gaussian object clears the preview. |

Object responses include `id`, `position` and `scale`. Combined mesh descriptions include `kind` and `pinned`. SceneKit descriptions also include `pinned`, `duplicate`, `rotationDegrees` and `bounds`. Gaussian entries in `getScene` include per-object `splatCount`. Gaussian rotation is camera-only.

### Generation

| Tool | View | Arguments | Permission and behavior |
|---|---|---|---|
| `generateEntity` | Mesh | `prompt` string, 1…2,048 characters, nonblank | Text. One Shap-E model using studio settings. |
| `generateBatch` | Mesh | Same `prompt`, integer `count` 2 or 4 | Text. Variations of one prompt with consecutive seeds starting at the studio seed. |
| `generateFromImage` | Both | `model`, `imageBase64`, optional integer `count` default 1, optional string `pipeline` for `trellis2` only | Image. Mesh accepts `shapE` (1, 2 or 4), `tripoSR` (1) or `trellis2` (1). Gaussian accepts `flito` (1) and appends one object. |
| `getGenerationStatus` | Both | `jobId` | Original Text or Image permission. Returns job state even after switching viewports. |
| `cancelGeneration` | Both | `jobId` | Original permission. Requests cooperative cancellation of the active job. Poll until terminal. |

Submit one job at a time. The initial result contains `jobId`, ordered `entityIds` and `status` (`queued` for mesh, `running` for FLiTo). Poll with the **job ID**, then edit with **entity IDs**. During `queued`, `running` or `cancelling`, wait between polls. Terminal states are `completed`, `cancelled` and `failed`. Mesh status includes fractional `progress`. Image failures may include `error`. Check the inspector for FLiTo details.

Send raw base64 PNG or JPEG bytes without a data URL, path or line breaks. Maximum 6 MiB decoded, 8,388,608 base64 characters, 50 megapixels and 16,384 pixels per side. The app corrects orientation and downsamples to a maximum edge of 2,048 pixels. Invalid data can fail after submission. The FLiTo background removal switch applies to each request. Leave it off for transparent PNGs.

### Export

All four calls require Export permission. Use one export at a time. The client cannot choose a destination.

| Tool | View | Arguments | Result |
|---|---|---|---|
| `exportEntity` | Mesh | `id`, `format` string `usdz` or `obj` | Starts an export of one visible transformed model. |
| `exportScene` | Mesh | `format` string `usdz` or `obj` | Flattens all visible models and copies in world space, excluding studio fixtures. |
| `exportGaussianPLY` | Gaussian or combined | `{}` | Starts a binary PLY export of the idle combined scene with world transforms and splat attributes. Sky and water are rendering effects. |
| `getExportStatus` | Both | `jobId` | Returns `running`, `completed` with `path`, or `failed` with `error`. OBJ also returns `materialPath`. |

Export submissions return `jobId` and `status: "running"`. Files stay on the Mac. USDZ includes baked color when available. OBJ uses an average material. Keep its MTL alongside it.

## Requests and responses

For a direct client, send one JSON-RPC 2.0 object per HTTP/1.1 `POST /mcp`. Use numeric loopback, `Content-Type: application/json`, `Authorization: Bearer <session-token>` and an explicit byte `Content-Length`. The header limit is 8 KiB. The body limit is 64 KiB, raised to 9 MiB with Image permission. Browser Origin headers, chunked bodies, streaming GET and JSON-RPC batches are unsupported.

Initialize with protocol `2025-11-25`, `2025-06-18` or `2025-03-26`. Send `notifications/initialized` without an ID. Use `tools/list` for the exact input schemas and `ping` for liveness. This shell example reads the copied token once and supplies it through curl's standard input.

```sh
MESQUETTE_MCP_TOKEN="$(pbpaste)"
mesquette_rpc() {
  printf 'Authorization: Bearer %s\n' "$MESQUETTE_MCP_TOKEN" |
    curl --http1.1 --silent --show-error --fail-with-body \
      --header @- --header 'Content-Type: application/json' \
      --data-binary "$1" http://127.0.0.1:8765/mcp
}
mesquette_rpc '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"studio-check","version":"1"}}}'
mesquette_rpc '{"jsonrpc":"2.0","method":"notifications/initialized"}'
mesquette_rpc '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
mesquette_rpc '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"getScene","arguments":{}}}'
```

### Example exchanges

These examples use illustrative IDs. A request's JSON-RPC `id` correlates the reply. It is independent of the job and entity IDs. For ordinary successful tools, parse `result.content[0].text` as JSON a second time. Capture tools return base64 PNG image blocks with `type`, `mimeType` and `data`. Inspection labels are plain text.

**Start a mesh job**

```json
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"generateEntity","arguments":{"prompt":"a small oak reading chair"}}}
```

```json
{"jsonrpc":"2.0","id":4,"result":{"content":[{"type":"text","text":"{\"jobId\":\"E5E812EC-46CB-4F89-BA36-58F815EC867A\",\"entityIds\":[\"802B7DCE-0667-470B-BC2B-5B72232752F4\"],\"status\":\"queued\"}"}]}}
```

**Poll the same job**

```json
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"getGenerationStatus","arguments":{"jobId":"E5E812EC-46CB-4F89-BA36-58F815EC867A"}}}
```

```json
{"jsonrpc":"2.0","id":5,"result":{"content":[{"type":"text","text":"{\"jobId\":\"E5E812EC-46CB-4F89-BA36-58F815EC867A\",\"entityIds\":[\"802B7DCE-0667-470B-BC2B-5B72232752F4\"],\"status\":\"completed\",\"progress\":1}"}]}}
```

**Orbit a ready FLiTo scene and enable the dusk sky**

```json
{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"orbitGaussianCamera","arguments":{"yaw":35,"pitch":15,"zoom":1.2,"skybox":true,"timeOfDay":18,"dayCycle":false}}}
```

```json
{"jsonrpc":"2.0","id":6,"result":{"content":[{"type":"text","text":"{\"camera\":{\"yaw\":35,\"pitch\":15,\"zoom\":1.2}}"}]}}
```

### Errors and recovery

Check the HTTP status, JSON-RPC `error`, then `result.isError` before decoding any text. A successful submission still requires a terminal job check.

| Signal | Next step |
|---|---|
| HTTP 202 | A notification was accepted. There is no JSON body. |
| HTTP 400 / 405 | Check method, path, content length, size, duplicate headers and content type. |
| HTTP 401 / 403 | For 401 refresh the token. For 403 check numeric Host with port and use a native client without Origin. |
| JSON-RPC −32700 / −32600 | Correct the JSON syntax or request envelope. |
| JSON-RPC −32601 / −32602 | Check the method or refresh `tools/list` and verify the tool name and argument keys. |
| `result.isError: true` | Read the plain-text message. Check permissions, selected viewport, pin ownership, IDs and busy state. |
| Job `failed` or `cancelled` | Stop polling. Read any error and inspect the Mac studio before retrying. |

For example, attempting to edit a pinned mesh can return HTTP 200 with this tool error.

```json
{"jsonrpc":"2.0","id":7,"result":{"isError":true,"content":[{"type":"text","text":"Pin controls this entity"}]}}
```

If a connection drops after a write, check the scene and known jobs before resubmitting. Repeating a generation or duplication can create extra objects.

## Scene workflows

### Codex — arrange and export a mesh study

Select Shap-E, unlock the camera and enable Text, Capture and Export. Give Codex this task.

> Call getScene and leave existing models alone. Generate a small oak chair and a round side table with separate generateEntity calls. Poll getGenerationStatus until each completes before submitting the next. Read the new bounds with getScene. Place the chair at [0,0,0] and the table to its right using placeEntity. Use half the sum of their X widths plus 0.1 for the table's X coordinate. Call frameScene and takeScreenshot. Check the spacing and adjust only the new objects. If the scene already contained other models, ask before including them in exportScene. Export as usdz and poll getExportStatus. Return the path.

Use `generateBatch` for variations of a single object. To start from a photo, enable Image and substitute `generateFromImage` with `model` set to `shapE`, `tripoSR` or `trellis2`.

### Ollama host — build a Gaussian harbor

Select FLiTo and enable Image, Capture and Export. Supply the host with two isolated PNGs, such as a lighthouse and a boat. The host must be able to encode the file bytes or supply them through a tool adapter. Mesquette cannot fetch the files by name. Give the host this task.

> Read getScene and preserve existing objects. Call setGaussianEnvironment with surface water and waterLevel 0.12. Submit the lighthouse with generateFromImage using model flito and its base64 bytes. Poll getGenerationStatus until completed. Repeat for the boat. Stop on failure. Use the returned entity IDs to place the lighthouse at [0,0,0] and the boat at [0.4,0.8,0]. Set the boat's scale to 0.4. Call orbitGaussianCamera with yaw 35, pitch 15, zoom 1.2 and skybox true. Inspect all four views with inspectGaussianScene and adjust horizontal spacing with placeEntity. Keep Z for height. Show the final takeScreenshot, export the combined scene with exportGaussianPLY and poll getExportStatus for the path.

The four inspection views keep the chosen camera intact. If the client cannot interpret PNGs, show them to the operator before adjusting placement.

## Implementation

- [Tool definitions, argument dispatch and result fields](../Mesquette/macOS/StudioMCPTools.swift)
- [Transport, token handling and permissions](../Mesquette/macOS/StudioMCPServer.swift)
- [Mesh and transport tests](../MesquetteTests/StudioMCPTests.swift) and [Gaussian tests](../MesquetteTests/FLiToStudioTests.swift)

### Weather and particle emitters

Use the Mac Atmosphere and weather sliders or send `setSceneEffects` with the following arguments. Weather works independently of the sky preset. Omitted fields keep their values. Send zeros and `"emitters":[]` to reset all fields.

```json
{
  "haze":0.25, "fog":0.1, "clouds":0.65, "rain":0.15, "snow":0, "lightning":0.3,
  "emitters":[{"kind":"contrail","entityId":"<jet UUID>","origin":[0,-0.1,0],
    "velocity":[0,-0.05,0],"color":[0.9,0.95,1],"lifetime":3,"size":0.02,"spread":0.015,"rate":80}]
}
```

- Up to 16 Gaussian emitters. Choose expanding `contrail` or shrinking `particles`. Each needs a local origin and world velocity (XYZ components ±100), RGB 0–1, lifetime 0.1–5 seconds, local size 0.001–2, spread 0–2 world units per second, and integer rate 1–256 per second. Removing the entity removes its emitters.
- Metal composites horizon haze, ray-marched cloud and fog layers, precipitation and particles after geometry. Clouds and fog render at half width and height and use bilinear upsampling. Haze, lightning and particles retain full resolution. These overlays can cover nearer objects because the overlay has no scene depth. Lightning peaks at 3 seconds every 8 seconds. Reduce Motion suppresses flashes and automatic motion.
- A clip drives weather, nozzle history, and water time. Disable the separate day cycle for repeatable lighting. Without a clip the effects run on viewport time.

### Animated exhaust

Use `setAfterburners` once per Gaussian aircraft. For example, these local Z-up points fit the blue jet reconstruction. Calibrate other models with `inspectGaussianScene`.

```json
{"id":"<aircraft UUID>","nozzles":[[-0.345,0.644,0.31],[-0.491,0.449,0.415]],"plume":[-0.42,0.57,0.4]}
```

Coordinates are relative to the original object and scale with it. Copies inherit the effect. Read the settings with `getScene`. The emissive overlay appears in viewport captures and can shine through foreground objects. It does not change bounds, reflections or PLY data. Reduce Motion and active FLiTo generation hold it still.

### SpatialRig articulation

Use the Mac dev workspace with the local SpatialRig package and HybridMetal range API. Use FLiTo for Gaussian rigs. For mesh-only or mixed rigs, enable Combined view with `setCombinedView` and `{"enabled":true}`. Wait for `getScene.ready`, then choose distinct visible IDs. Mesh entries must have `pinned: false`. Each mesh is one rigid part. A single reconstructed character needs separate limb objects for independent motion. SceneKit transforms, pins, mesh exports and PLY stay unchanged.

For a single mesh, replace MESH_ID with its UUID and [0,0,0] in rest.translation with its Combined position. Call `applyRig` with

```json
{"definition":{"nodes":[{"id":"body","asset":"mesh","rest":{"translation":[0,0,0],"rotation":[0,0,0,1],"scale":1},"joint":{"pivot":[0,0,0],"axes":[{"motion":"rotation","axis":[0,0,1],"min":-1,"max":1}]}}]},"bindings":{"body":"MESH_ID"}}
```

Then call `applyRigClip` with

```json
{"clip":{"loop":true,"keys":[{"time":0,"pose":{"joints":{"body":[0]}}},{"time":1,"pose":{"joints":{"body":[0.6]}}},{"time":2,"pose":{"joints":{"body":[0]}}}]}}
```

Use `seekAnimation` with `{"time":1}` to inspect the turn, `playAnimation` to resume and `removeRig` to restore base placement. Mesh rotations use radians about the placement anchor. Hiding, removing or pinning a bound mesh invalidates the rig. Disabling Combined view clears rigs with mesh bindings.

Pass these arguments to `applyRig` after replacing the two UUIDs with distinct IDs from `getScene`. Each asset node needs one binding keyed by node ID. Socket nodes have no geometry. The rig supplies absolute Z-up positions, XYZW unit quaternions and uniform scale multipliers on top of each object's scale. Align source origins to the intended pivots. The viewport retains base framing.

```json
{"definition":{"nodes":[
  {"id":"arm","asset":"lever","joint":{"pivot":[0,0,0],"axes":[{"motion":"rotation","axis":[1,0,0],"min":-1.57,"max":1.57}]}},
  {"id":"tip","parent":"arm","socket":"grip","rest":{"translation":[0,0,-1],"rotation":[0,0,0,1],"scale":1}},
  {"id":"tool","asset":"prop"}
]},"bindings":{"arm":"00000000-0000-4000-8000-000000000001","tool":"00000000-0000-4000-8000-000000000002"}}
```

Call `attachEntity` with `{"node":"tool","socket":"grip"}`. Optional offset uses the same fields as rest. Use `setJoint` with `{"node":"arm","values":[0.5]}` or `setPose` with `{"pose":{"joints":{"arm":[0.5]}}}`. Each joint has one to three ordered unit axes, each with motion `rotation` in radians or `translation` in scene units. Limits include zero. Pivots are rest-local. To exercise playback, send these arguments to `applyRigClip`.

```json
{"clip":{"loop":true,"keys":[
  {"time":0,"pose":{"joints":{"arm":[0]}}},
  {"time":1,"pose":{"joints":{"arm":[1]}}},
  {"time":2,"pose":{"joints":{"arm":[0]}}}
]}}
```

Use the seven timeline controls below for playback and inspection. A new `applyAnimation` or `applyRig` replaces the whole active timeline. Manual joint and attachment edits freeze the sampled frame and discard the clip. Reapply it to animate again. Call `detachEntity` with `{"node":"tool"}` to release. Removing any bound source clears the rig. Limits are 128 nodes, 512 keys, 120 seconds and 512,000 bytes per decoded argument. Keys start at zero with increasing times and identical joint sets.

### Gaussian timeline

Check `tools/list` for `applyAnimation`. These seven controls require the development workspace animation flag and HybridMetal 0.2.0. Select FLiTo or combined view, read Gaussian IDs with `getScene`, and configure local nozzles with `setAfterburners` before adding an effect track. Use the same ID on multiple channels, or add tracks for different aircraft in a single call.

Example arguments for `applyAnimation` follow. Replace both placeholders with Gaussian IDs or omit `parents` for one aircraft.

```json
{
  "name": "Formation pass",
  "camera":[{"time":0,"value":[0,12,1]},{"time":8,"value":[360,12,1]}],
  "parents":[{"child":"<wing UUID>","parent":"<jet UUID>"}],
  "duration": 8,
  "loop": true,
  "tracks": [
    {"entityId":"<jet UUID>", "type":"translation", "easing":"easeInOut",
     "keyframes":[{"time":0,"value":[0,0,0]}, {"time":4,"value":[0.5,-0.6,0.25]}, {"time":8,"value":[0,0,0]}]},
    {"entityId":"<jet UUID>", "type":"effect", "preset":"afterburner",
     "keyframes":[{"time":0,"value":[0.3]}, {"time":4,"value":[1.5]}, {"time":8,"value":[0.3]}]}
  ]
}
```

- Camera keys use [unwrapped yaw degrees ±3600, pitch degrees ±88.8, zoom 0.3–6] with smooth easing between keys. Supply 1–64 keys. Camera-only clips accept `"tracks":[]`. The clip takes precedence over manual orbit until removed. Inspection shots still override the camera.
- Formation children inherit parent displacement, rotation and scale around the original placement. Child offsets are relative to that moving frame. Nested groups are allowed with one parent per child and no cycles. Removing a referenced entity clears the clip.
- One clip per studio, 128 UTF-8 bytes for the name, duration over zero through 120 seconds, 256 Gaussian targets, one track per channel per target. Up to 1 MB of serialized arguments. The existing 64 KiB HTTP limit still applies when image access is disabled.
- Supply 1–64 keys per track in strictly increasing seconds within the clip. Endpoints hold outside the keyed interval. Choose `linear` (default) or `easeInOut`. Match endpoints for seamless looping.
- `translation` uses relative world XYZ offsets (each −100…100), `rotation` uses unit quaternions [w,x,y,z] with shortest-path interpolation about the placement anchor, `scale` uses [positive uniform multiplier] from 0.01 to 100, and `effect` uses [intensity] from 0 to 2 with preset `afterburner`.
- The orbit center and water level stay fixed. Leave room for motion. Mesh nodes, pins, generation history, base transforms in `getScene`, and PLY exports stay unchanged. Removing a targeted object clears the clip. A paused clip can be inspected with `takeScreenshot`. Water follows the clip clock. The sky day cycle remains independent.

### Editing large Gaussian scenes

Prefer `startEntityEdit` for copies and removals because both change GPU buffer sizes. Only one edit runs at a time. Poll `getEditStatus` until the job leaves `running`. A failed rebuild leaves the existing scene intact. Stopping MCP cancels pending background edits and clears their status. The request read deadline is 10 seconds and the connection lifetime is 120 seconds. Check `getScene` before retrying a disconnected synchronous edit.

In the development workspace, `placeEntity` and `scaleEntity` reuse uploaded splats and update range transforms and framing. Animation offsets apply on top of these placements. PLY exports retain the base placements. Playback reuses stationary projection data and culls low-opacity subpixel splats. During stable-camera motion, quarter-resolution water reflections may trail objects by up to two frames while ripples update every frame. Paused frames and screenshot captures use full quality.

### Timed grasp and release

In the updated dev build, `applyRigClip` accepts up to 32 keyframes with an optional `attachment` each. Start with the prop as a free root. Place it at the socket's expected world transform for the pickup key. The attachment offset uses socket-local units. The following clip works with a free tool at the tip of the example arm above, positioned at [0,0,-1] with identity rotation and unit scale.

```json
{"clip":{"loop":false,"keys":[
  {"time":0,"pose":{"joints":{"arm":[-0.5]}}},
  {"time":1,"pose":{"joints":{"arm":[0]}},"attachment":{"action":"attach","node":"tool","socket":"grip"}},
  {"time":2,"pose":{"joints":{"arm":[0.8]}}},
  {"time":3,"pose":{"joints":{"arm":[0]}},"attachment":{"action":"detach","node":"tool"}},
  {"time":4,"pose":{"joints":{"arm":[-0.5]}}}
]}}
```

Check `getRig.parents` at seconds 1 and 3. Release preserves the prop at the key's world transform even when playback skips past that frame. A misaligned pickup rejects the whole clip. Rewind restores the initial hierarchy. To avoid a jump at loop wrap, return the prop to its initial position before releasing it. No collision solver or gravity is applied.
