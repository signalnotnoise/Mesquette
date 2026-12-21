# Mesquette MCP reference

Use the Mac studio as a local 3D workspace from an MCP client. Start with [connection setup](#connect), then try a [mesh or Gaussian scene](#scene-workflows). The [tool reference](#tool-reference) covers all 24 tools.

## Connect

1. In the Mac viewport, open **MCP** and enable **Allow local MCP control**. One window can own the default endpoint `http://127.0.0.1:8765/mcp`. Use the address shown in that window.
2. Choose **Copy session token**. The optional **Write token.txt…** setting writes a private file with mode `0600`. The active listener clears it on normal stop. Keep it out of source control.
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

- **Mesh** means the SceneKit viewport with Shap-E or TripoSR. Y is up.
- **Gaussian** means FLiTo in the Mac Debug research build. Z is up. Select FLiTo locally before submitting a Gaussian image. See [research restrictions](../README.md#gaussian-splats-on-mac) and the [model license](https://huggingface.co/apple/FLiTo/blob/main/LICENSE).
- **Both** means the selected viewport determines the behavior. The server advertises the full list even when a viewport or permission is unavailable. Use `getScene` to identify the active viewport.

### Scene and camera

| Tool | View | Arguments | Result and requirements |
|---|---|---|---|
| `getScene` | Both | `{}` | Mesh returns `sceneId`, `newSceneStatus`, `camera` and visible `entities`. Gaussian returns `viewport: "flito"`, `up: "Z"`, `busy`, `ready`, `splatCount`, all [environment settings](#environment-presets), `entities` and camera when available. |
| `getSceneSize` | Both | `{}` | World vectors `min`, `max`, `size`. Empty mesh scenes return `{"empty":true}`. Gaussian bounds measure splat centers and require a preview. |
| `createScene` | Mesh | `{}` | Requests local approval in a single idle studio. Returns `status`. Poll `getScene.newSceneStatus` as described below. |
| `moveCamera` | Mesh | `eye`, `target` vectors | Unlock the camera first. Keep points at least 0.18 units apart. Returns the actual `eye`, `target`, `mode` after rig limits. |
| `frameScene` | Both | `{}` | Fits visible meshes with camera unlocked. In Gaussian mode resets yaw and pitch to zero and zoom to 1. Returns `camera`. |
| `setGaussianEnvironment` | Gaussian | All optional. `environment`, `surface`, `skybox`, `timeOfDay`, `dayCycle`, `lightStrength`, `waterLevel`, `starDensity`, `nebulaColor`, `planet`, `planetRadius`, `sunIntensity`, `ambientLight` | Returns the settings below. Works before generation and leaves the camera and objects in place. |
| `orbitGaussianCamera` | Gaussian | `yaw` −360…360°, `pitch` −88.8…88.8°, `zoom` 0.3…6, optional booleans `skybox` and `dayCycle`, optional decimal `timeOfDay` (0 ≤ hour < 24) | Sets absolute orbit and returns `camera`. Read environment settings with `getScene`. |
| `takeScreenshot` | Both | `{}` | Capture permission. One viewport PNG. Gaussian uses the current camera with a maximum edge of 1,600 pixels. |
| `inspectGaussianScene` | Gaussian | `{}` | Capture permission and an idle preview. Four alternating label/PNG pairs at 768 × 768. Front (0°, 0°), right (90°, 0°), rear (180°, 0°), elevated (45°, 40°) in yaw/pitch order. Leaves the camera unchanged. |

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
| `placeEntity` | Both | `id`, `position` vector | Sets absolute world position. Returns the edited object. |
| `scaleEntity` | Both | `id`, `scale` 0.01…100 | Sets absolute uniform scale. Returns the edited object. |
| `rotateOnXEntity` | Mesh | `id`, `degrees` −360…360 | Sets the absolute display X Euler angle. Returns the edited object. |
| `rotateOnYEntity` | Mesh | `id`, `degrees` −360…360 | Sets the absolute display Y Euler angle. Returns the edited object. |
| `duplicateEntity` | Both | `id` | Returns a copy with a new ID at the same transform. Move the copy to see it separately. |
| `removeEntity` | Both | `id` | Returns `removed` with the ID. Mesh history survives. Removing the last Gaussian object clears the preview. |

Object responses include `id`, `position` and `scale`. Mesh descriptions also include `pinned`, `duplicate`, `rotationDegrees` and `bounds`. Gaussian entries in `getScene` include per-object `splatCount`. Gaussian rotation is camera-only.

### Generation

| Tool | View | Arguments | Permission and behavior |
|---|---|---|---|
| `generateEntity` | Mesh | `prompt` string, 1…2,048 characters, nonblank | Text. One Shap-E model using studio settings. |
| `generateBatch` | Mesh | Same `prompt`, integer `count` 2 or 4 | Text. Variations of one prompt with consecutive seeds starting at the studio seed. |
| `generateFromImage` | Both | `model`, `imageBase64`, optional integer `count` default 1 | Image. Mesh accepts `shapE` (1, 2 or 4) or `tripoSR` (1). Gaussian accepts `flito` (1) and appends one object. |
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
| `exportGaussianPLY` | Gaussian | `{}` | Starts a binary PLY export of the idle combined scene with world transforms and splat attributes. Sky and water are rendering effects. |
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

Use `generateBatch` for variations of a single object. To start from a photo, enable Image and substitute `generateFromImage` with `model` set to `shapE` or `tripoSR`.

### Ollama host — build a Gaussian harbor

Select FLiTo and enable Image, Capture and Export. Supply the host with two isolated PNGs, such as a lighthouse and a boat. The host must be able to encode the file bytes or supply them through a tool adapter. Mesquette cannot fetch the files by name. Give the host this task.

> Read getScene and preserve existing objects. Call setGaussianEnvironment with surface water and waterLevel 0.12. Submit the lighthouse with generateFromImage using model flito and its base64 bytes. Poll getGenerationStatus until completed. Repeat for the boat. Stop on failure. Use the returned entity IDs to place the lighthouse at [0,0,0] and the boat at [0.4,0.8,0]. Set the boat's scale to 0.4. Call orbitGaussianCamera with yaw 35, pitch 15, zoom 1.2 and skybox true. Inspect all four views with inspectGaussianScene and adjust horizontal spacing with placeEntity. Keep Z for height. Show the final takeScreenshot, export the combined scene with exportGaussianPLY and poll getExportStatus for the path.

The four inspection views keep the chosen camera intact. If the client cannot interpret PNGs, show them to the operator before adjusting placement.

## Implementation

- [Tool definitions, argument dispatch and result fields](../Mesquette/macOS/StudioMCPTools.swift)
- [Transport, token handling and permissions](../Mesquette/macOS/StudioMCPServer.swift)
- [Mesh and transport tests](../MesquetteTests/StudioMCPTests.swift) and [Gaussian tests](../MesquetteTests/FLiToStudioTests.swift)
