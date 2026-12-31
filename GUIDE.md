# IVGobo guide

[Overview](README.md)

[Download IVGobo 1.1.0](https://github.com/vabikclick-rgb/IVGobo/releases/download/v1.1.0/IVGobo-1.1.0-arm64.dmg) for Apple silicon Macs running macOS 26 or later. Open the disk image and drag IVGobo to Applications.

IVGobo renders HTML and SVG scenes on your Mac. Export PNG or WebP, H.264 or HEVC Main 10 MP4, ProRes 422 or 422 HQ MOV, ProRes 4444 MOV with alpha or Resolume DXV3 MOV. HTML scenes can use WebKit, bundled JavaScript modules, WebGPU and native Metal or RealityKit layers.

[Connect an agent](#connecting) · [Use the built-in chat](#built-in-chat) · [Python and batches](python/README.md) · [Choose a workflow](IVGOBO-VS-IVEDITOR.md) · [Third-party notices](THIRD-PARTY.md)

## License

IVGobo is source available under the [IVGobo Community License 1.0](LICENSE).
Individuals and companies can make and sell videos without revenue limits, royalties, credits or watermarks. Private changes can stay private. Independent tools, including paid clients, may connect to a separately installed copy via MCP or the Python API.

Free redistribution requires corresponding source, build instructions and notices. Clearly distinguish unofficial modifications. Selling copies or forks, bundling IVGobo code in paid products and selling hosted access require separate written permission. [Third-party components](THIRD-PARTY.md) and content you use have separate terms.

## About IVGobo

Choose **IVGobo → About IVGobo** for the installed version, developer credits, agency, GitHub profile, IVEDITOR and local license. Choose **Video Editor** in the toolbar or the IVGobo menu to learn about IVEDITOR. **Download** opens its download page in your browser. These links include fixed UTM campaign labels identifying IVGobo and the link location. No project or user identifiers are included.

## Start with an agent

Open IVGobo and click **Copy MCP Instructions**. Paste the message into your agent's chat and describe the result you want. If you already have source files, use their dedicated working folder. Your agent can create or reopen the project, save changes and leave the result ready to play.

For example, you might ask for a transparent animated title, then ask for a timing change and two export sizes. IVGobo accepts original scene code. The agent chooses the libraries, visual approach and verification steps. No specific agent or scene format beyond the supported runtime is required.

## Local build

Use a Mac with the Apple Swift compiler, macOS SDK, Rust and Cargo. Run `./build.sh` from this folder. It builds offline and places the application in `.build/<version>/IVGobo.app`. After local signing and validation, the build updates the version link and the stable development path `.build/current/IVGobo.app`. Each build has its own directory under `.build/releases/`. Keep previous directories while clients still use them. New MCP connections report an optional `build_id` in serverInfo. A missing ID means the build is unknown. Reconnect clients that still use an older path after their work finishes. The development build has been tested on Apple silicon with macOS 26.5.1.

## Software updates

Builds with Sparkle offer **IVGobo → Check for Updates…**. Use **Automatically Check for Updates** to enable or disable daily checks. Manual checks remain available either way. The app contacts GitHub for a signed release feed. It does not send your project, chat, API key or system profile with an update check.

Choose **Later** to keep working. **Update & Restart** downloads the complete app, including the rendering tools and bundled libraries. **Update When Idle** waits for work to finish. Resume or cancel unfinished batches before installing. Keep the app in a writable Applications folder. After an update, reconnect older MCP sessions using the current instructions.

Run the app once before starting a new MCP installation so it can initialize its local update state. Regular local builds omit Sparkle and have no update menu. The distribution build uses the verified Sparkle 2.11.1 SDK directory in `IVGOBO_SPARKLE_SDK` and a public Ed25519 key in `IVGOBO_PUBLIC_KEY`. The build checks the SHA-256 of Sparkle.tar.xz in that directory (or IVGOBO_SPARKLE_ARCHIVE) and uses a fresh extraction. Independent distributors must configure their own identity, key and feed before enabling updates.

## Projects

For an agent-led session, click **Copy MCP Instructions** and describe the task. Your agent can create, reopen, save and close the project. See [Connecting](#connecting).

For manual setup, choose **New** (⌘N) and save a .ivgobo file in a dedicated folder. Use **Open** (⌘O) or drop a single local file onto the preview. You can open projects, HTML or SVG sources, GLB models and MP4 or MOV clips. Sources and videos for the active project must be in its folder. Click the video or source name to reveal the file in Finder. The preview header shows the resolution and frame rate of the current clip.

One project is active in the window. The file contains the conversation, drafts, scene proposals, export settings and relative media names. Move the entire folder to preserve links. **Save As** includes the conversation. Use it in the same folder to recover edits after another writer has changed the file.

## Export and playback

For manual export, press ⌥⌘E and choose **Format**. The choice is saved in the project. Old documents without a format use H.264. Manual exports are silent. Agents can request sound with the audio option. All video dimensions must be even. The rate is an integer from 1 to 240 fps.

Set **Width**, **Height**, **FPS** and **Frames**. The preview keeps the current clip and its own timing until a new video opens. **Export** (⌘E) suggests an unused filename. The status bar shows the worker's frame count and elapsed time. Wait for the file to finish writing or use **Stop** (⌘E) to cancel. Click the status message after export to read the full report.

### Export a range

Press ⌥⌘E and click **Full clip**. Drag either handle or enter the first and last frame numbers. Both are included, starting at frame 0. **Use playhead** sets either endpoint when the loaded clip matches the scene's frame rate and length. Choose **Apply**, then **Export**. The suggested filename includes the endpoints. **Full clip** in the range panel clears the selection. It also clears when switching sources or reopening a project. An exported excerpt opens in the player and can be saved as the current project clip. The **Frames** field keeps the full scene length.

For a two-second excerpt at 24 fps, select 60–107. From the command line the arguments are the **length** and the **start**, so this is 48 frames starting at 60.

```sh
ivgobo render Scene.html Excerpt.mp4 1920 1080 24 48 --start-frame 60
ivgobo render Scene.html Excerpt.mov 1920 1080 24 48 --start-frame 60 --format prores4444
```

The optional MCP and Python field is `start_frame` with `frames`. It defaults to zero. Their sum may be at most 1,000,000. The single PNG argument `frame` is already absolute and cannot be combined with `start_frame`. Use `--project` in a dedicated project folder for CLI access to persistent bakes. Standalone exports do not save them.

The movie starts at presentation time zero. The scene's clock stays absolute. For this example, the first captured event has `detail.index === 60` and `detail.time === 2.5`. Ordinarily the host sends events 0–59 with `detail.capture === false`. Advance state, fixed time steps, random generators and any feedback buffers that affect later frames during this period. Skip drawing or readbacks only when they have no effect on the next frame. Nothing after frame 107 is calculated.

#### Optional direct start

Both a single PNG and a movie range use the first requested frame for seeking. A status receipt includes `seek_mode` (`from_zero`, `sequential`, `direct` or `replay`) and `warmup_reason` (`none`, `scene_requires_history`, `bake_unavailable`, `cache_disabled` or `cache_refresh`). They can be `pending` while the engine loads.

A scene that can draw its first requested frame from absolute time or complete baked samples may set `window.ivgoboSeek = true` during document initialization. Initialize output surfaces and other drawing resources on first use, even if the index is nonzero. For a stateful solver, keep all state updates inside its bake producer and draw from the returned sample. Unbaked state, native simulations and accumulating effects need sequential replay unless the scene can initialize that state itself. Existing HTML keeps sequential replay by default. Standalone SVG images can start directly.

A direct start reads dynamic baked tracks at the requested offset. If a required track is missing, starts late, is too short or cannot be read during initial validation, IVGobo discards the unpublished attempt and retries once from frame 0. This also handles disabled storage and refresh. Still layers can be built on demand. A cold retry costs an additional worker launch. The metrics report `startFrame`, `warmupFrames`, `steps` and `replayedAfterMiss` for the successful attempt. The total elapsed time includes retries.

| Action | Control |
|---|---|
| Play or pause | Click the video, click the play button or press Space |
| Step one frame | Left or Right Arrow |
| Repeat the preview | Click the loop button beside the frame number |
| Show or hide project chat | **Chat**, ⌥⌘S or **View → Toggle Project Chat** |
| Send a message or stop a reply | ⌘Return |

Playback keys leave text editing alone. Press Escape to leave a field. Looping affects playback only.

| Format | CLI and MCP value | Output |
|---|---|---|
| MP4 · H.264 | `h264` (default) | Opaque, black matte |
| MP4 · HEVC Main 10 | `hevc10` | 10-bit 4:2:0, opaque |
| MOV · ProRes 422 | `prores422` | 10-bit 4:2:2, tag `apcn` |
| MOV · ProRes 422 HQ | `prores422hq` | 10-bit 4:2:2, tag `apch` |
| MOV · ProRes 4444 + Alpha | `prores4444` | Apple ProRes 4444, premultiplied alpha, tag `ap4h` |
| WebP | `webp` | Silent looping animation with alpha. A one-frame export produces a still. |
| MOV · Resolume DXV3 | `dxv3` | Normal Quality DXT1 without alpha, black matte, tag `DXD3`. Width must be a multiple of 16. |

For WebP use even dimensions and `frames` or `ranges`. Use `frames=1` and `start_frame` for a specific still. The encoder uses lossy 8-bit sRGB color (quality 86), supports transparency and rounds absolute frame times to milliseconds. The animation repeats indefinitely. Browser playback at high frame rates varies. RIFF files must stay below 4 GiB. Omit audio, underlay and bitrate settings.

For HEVC Main 10 and ProRes, MCP and Python accept `color` with `bt709` (SDR), `pq` or `hlg` (BT.2020 HDR). Metal maps white graphics to 203 nits for PQ or 75% signal for HLG, following [ITU-R BT.2408](https://www.itu.int/dms_pub/itu-r/opb/rep/R-REP-BT.2408-6-2023-PDF-E.pdf#page=7). Match the color setting to HDR footage. To retain the precision of a movie or a high-depth sRGB still, pass it as a native `underlay` in `media`. The optional `input_lut` applies a 3D `.cube` file to the underlay before compositing for BT.709 output. See [precision and sound](python/README.md#precision-and-sound) for input requirements.

A standalone ProRes 4444 overlay defaults to sRGB. Pass `color="bt709"` for BT.709. When a native underlay is present, all output layers follow the chosen video color setting.

For transparent video, leave the desired areas transparent in the scene. A painted background stays opaque. Web graphics currently provide 8-bit color and alpha. IVGobo checks the decoded alpha of the first frame containing transparency before publishing the video. Pause a ProRes 4444 clip to switch between checkerboard, white and black with the background button beside the time display. The backdrop affects preview only.

DXV3 stores independent BC1 textures without secondary compression. Allow approximately 1.04 MB per frame at 1920×1080 or 4.15 MB at 3840×2160. One minute at 3840×2160 and 24 fps takes 5.97 GB. IVGobo checks available space against the fixed size of all requested DXV3 files, including split ranges and layers. ProRes and H.264 sizes vary by content. An encoder failure or cancellation during rendering leaves the destination unpublished. Existing files are never replaced. IVGobo can play its own DXV3 exports using its built-in reader. Other MOV files use the system player. Export works locally without installing [Resolume](https://resolume.com/support/rendering-to-dxv) or an external encoder. An independent decoder verified the DXV3 track, timestamps and frame order.

### Command line and MCP

The command is in `IVGobo.app/Contents/Helpers/ivgobo`. These examples assume the executable is on your path and the source draws at the requested size.

```sh
ivgobo render Scene.html Preview.mp4 1920 1080 25 100
ivgobo render Scene.html Delivery.mp4 1920 1280 50 3000 --mbps 20
ivgobo render Scene.html Overlay.mov 1920 1080 25 100 --format prores4444
ivgobo render Scene.html Banner.webp 1280 720 24 96 --format webp
ivgobo render Scene.html Stage.mov 1920 1080 25 100 --format dxv3
```

For H.264 and HEVC, the optional `mbps` argument requests an average rate in decimal megabits per second. Omit it for the existing automatic rate. CLI uses `--mbps`. In the app, open **Format**, choose H.264 or HEVC and use **Average video bitrate** → **Apply**. **Auto** restores automatic selection. The project saves the choice. Agents can read `project.settings.mbps` in the environment and supply it explicitly. PNG and MOV reject this argument.

Poll `ivgobo_status` for `stage`, `frames_done`, `frames_total`, `percent` and warmup details. Each requested frame counts once after all layers accept it. Warmup and gaps are excluded. Wait for `state=done` before opening a result. On success `target_mbps` gives the requested target and `actual_mbps` gives the encoded video sample rate when available, excluding container overhead. They describe the first main file. For split or layered jobs read each entry in `outputs`. Rates can differ from the target, especially for short or simple content. See the [Python metrics guide](python/README.md#agent-rendering).

For `ivgobo_render`, pass `format` with `frames`. Omission selects `hevc10` with `underlay` and otherwise `h264`, even if the project window has a different selection. Read the project's saved choice from `ivgobo_environment.project.settings.format` when present. `videoFormats` lists format values and restrictions. Use `frame` alone for a PNG. On successful video export, `ivgobo_status` includes the output filename, byte count, container, codec tag and alpha capability. For scheduled names, read `expected_files`. Wait for successful completion and `output_ready` before using them.

### GPU diagnostics

In the main scene document, using a WebGL or WebGL2 program that failed to link fails the render. The job detail includes the frame, available vertex or fragment compiler messages, SHADER_NAME when present, and the program log. Line numbers refer to GLSL after library preprocessing. Libraries may add a prefix or expand includes. Agent activity displays **WebGL shader error**. A shader compiled for a capability check and never used does not fail the render.

IVGobo also checks the canvas at output, layer, bake and native texture capture. A lost WebGL context on that canvas fails capture. For configured WebGPU canvases, the check reports device loss and uncaptured errors observed on the configured device. Use WebGPU error scopes for intentional validation probes. Explicit device destruction is ignored. Return a healthy fallback canvas if a context fails. For intermediate canvases you composite yourself, call `ivgoboCheckGPU(canvas)` before copying pixels.

For a Blob worker, prepend `window.ivgoboWorkerDiagnostics` to the worker source and call `self.ivgoboCheckGPU(canvas)` inside the worker before sending the result. Forward thrown errors to the frame's `detail.waitUntil` promise, for example by rejecting it from the worker's error handler. IVGobo does not rewrite arbitrary worker scripts or intercept their messages.

The checks leave custom callbacks in place and do not read pixel brightness or consume GL errors. Asynchronous GPU notifications arriving after capture may be missed. Unconfigured compute devices and uninstrumented workers require scene-side checks. Check the output for visual quality.

## Inspect and use GLB models

Press ⌘I or choose **Open** to inspect a binary glTF 2.0 model. Drag to orbit, scroll to zoom or use the camera menu. **Fit** returns to the orbit view. Use **Skeleton** and **Wireframe** to check rigging and geometry. For animated files, choose a clip or the rest pose, play, pause or scrub. The sidebar lists dimensions, materials, texture maps and the hierarchy of the default scene. The preview lighting and camera are local to the inspector.

With a project open, **Add to project** copies an external model alongside the document and selects the copy. A numbered filename avoids replacing existing files. **Use in project** selects a model already in that folder. Reopen project models via **Files** or the eye next to the model name in chat. Selecting another model keeps earlier files in the folder. The project stores the selected filename. Move all model files with the project.

A project scene can read any supported GLB in the top level of its project folder. The same applies to a client bound to a folder by MCP. Standalone HTML without a project has no model directory. Keep unrelated material outside the project. The `ivgobo_models` tool lists GLB filenames. With `file`, it returns a local URL, material properties, texture references, node indices, joints, cameras, clip names, durations when known and estimated bounds before skinning. Use `offset` and `count` to page the collections.

Import `GLTFLoader` from `three/addons/loaders/GLTFLoader.js`. The local adapter loads Meshopt (EXT and KHR), Draco and KTX2/Basis (ETC1S and UASTC, including Zstandard) on demand for binary GLB files. A file can combine codecs. Use the returned `ivasset://project/` URL with its percent-encoded filename. Wait for asynchronous work with `detail.waitUntil(promise)`.

```js
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
const loader = new GLTFLoader().setRenderer(renderer);
const model = await loader.loadAsync(url);
```

Pass an initialized WebGL or WebGPU renderer for GPU texture selection. Without `setRenderer`, the automatic Basis loader requests portable RGBA pixels, which may require more memory. For manually driven WebGPU animation, set `renderer.frameAutoUpdate = false`, await `renderer.init()` and call `renderer.updateFrame(deltaSeconds)` once per frame, including warmup. This advances per-frame resources such as skeletons even when exporting faster than the display refresh rate.

The adapter respects explicit decoder choices. The original loader is available as `three/addons/loaders/GLTFLoader.raw.js`. Direct imports of `three/addons/loaders/DRACOLoader.js`, `three/addons/loaders/KTX2Loader.js` and `three/addons/libs/meshopt_decoder.module.js` are also available. Dispose of custom loaders when finished. Bundled decoder files are local and versioned with Three.js. See the [decoder notices](packaging/GLB-NOTICES.txt).

The report's `compression` field lists used, required and optional compression extensions, the installed decoders and `estimatedDecodedBytes`. KTX2 image records include encoding, dimensions, mip count and transfer function. The estimate covers declared decoded Meshopt views, Draco geometry and RGBA texture levels. Worker, scene and GPU memory can exceed it. Metadata inspection checks structure and ranges. Render a frame to verify the payload and appearance.

Use self-contained GLB 2.0 files up to 128 MiB with at most 16 MiB of JSON. Embed textures and avoid external resources. This build accepts 2D Basis images up to 8192 pixels per side and limits the total estimated decoded data to 384 MiB per model. Separate .gltf resources and external buffers are unsupported.

## External agents

### Agent monitor

IVGobo starts with a full-width viewer and an activity panel. Open **Files** to browse the current project. Use **Chat** in the toolbar to show or hide the optional assistant. Chat stays hidden on launch even when the project contains a conversation. The **Agent activity** strip shows the client's local MCP connection, single or batch execution, scene, task, output frame progress, render throughput and loaded graphics modules. Open task history to inspect the latest 40 entries. Green checks mark completed work. Repeated status queries affect the request rate without creating new tasks. Each batch step has its own status. If completion is unknown, the entry stays unconfirmed. Optional external updates are labeled with their reporting client. CPU history and RAM estimates are for the whole Mac. The RAM estimate uses active, wired and compressed pages.

The bottom row shows tool calls reported by clients for this project. Each bar covers one second of the last 32 seconds. The latest tool name appears first. Status checks count as calls, and connection heartbeats do not. Several calls can arrive together, so the names are a sample, not a trace. No extra agent reports are required.

A batch with multiple render jobs shows one circle per render in execution order. Other steps are included only in the overall batch count. Numbers mark queued renders, a moving highlight marks the active render, and the inner arc shows reported progress. A check confirms completion. An exclamation mark indicates a failure, fast-forward a skipped render, pause a paused render, and a cross a cancellation. Scroll longer queues horizontally. Hover for the render number and state. Reduce Motion disables the rotating highlights.

With a bound document, MCP `ivgobo_project` operation `status` checks the window independently of document `state`. The check never switches projects. Window `opened` matches the document path and UUID. `pending` means a switch is deferred until work finishes, `other` means a different document, and `empty` means no viewer document. `headless` means no reachable viewer channel, `chat` indicates the embedded session. A slow viewer can return `unconfirmed`. Check status later if needed without creating another document. Rendering does not depend on this confirmation.

When an agent opens a project, an idle empty window can follow automatically. A switch within the same workspace checks the previous document. A busy window or pending edits can block a switch. A different project triggers a notice and stays isolated. A client from a previous build needs the current launch command for live reporting. A client that exits between commands will also disconnect between commands. Work outside the application is visible only when a client sends an optional [viewer update](python/README.md#optional-viewer-updates). Rendering works with the window closed.

The colored names under the frame count show technologies the renderer has reported for this job, including loaded dependencies. Hover over the row to see the full list when it ends in **+N**. Each newly reported name lights up once during rendering. The dots pulse with the render stage, turn amber while the file is finalized, and become green checks when the result is confirmed. These indicators describe the job as a whole. Individual device or library utilization is not measured. A batch step briefly highlights the step count when it completes. Motion stops when the window is hidden or macOS Reduce Motion is on. No extra client calls or prompts are needed.

**Agent activity** counts completed render jobs, including individual PNG frames, ranges, videos and each render step in a batch. A checkmark stays in recent history even if the job finishes too quickly to show live progress. Failed and cancelled jobs do not increase the count. Frames inside a movie update its progress instead of filling the history. A video starting at frame zero without explicit ranges appears as **Video**.

**Follow Output** (⌃⌘L) shows a paused, completed movie without changing saved project settings or interrupting playback. For a batch the viewer waits for the last published video. If a new export arrives while your current clip is playing or follow is off, **New video ready** appears above the player. Use **View → Latest Video** to select the result yourself. Reopening a project with no selected clip can recover an IVGobo export from its origin metadata. Older unscoped results are eligible only in a folder with one project. Files made by other encoders are available through **Files** or **Open**.

Activity events travel through a local macOS message port. A separate project request on the same port carries a local document path, its ID and, for a switch, the previous scope. It can return the window state. The optional stream carries project and file names, client labels, stages and counters. No frame images, prompts, scene source, API keys or tool arguments are sent. Set `IVGOBO_MONITOR=0` in a client process to turn off activity and window requests. The app can still detect published videos in the project folder.

### Connecting

Click **Copy MCP Instructions** and paste the message into your agent's chat with your request. In an empty window this copies a workspace command with no folder picker. With a source or movie open the command includes its folder. An open project supplies its own path and ID.

The message includes the local IVGobo command and the name of the live environment tool. It includes a project or folder path and a project ID when available. It excludes keys, project contents and chat history. A connected client can read sources, inspect models, render and create files in the selected folder.

Copying leaves client settings unchanged. If the agent needs help connecting, its MCP client can use the included `command` and `args` for the `ivgobo` stdio server. Run `ivgobo mcp` in the task folder. If your client starts servers elsewhere, supply the source folder as the next argument. A full path to a specific .ivgobo file works too. Client setup or permission may be required. Use a new connection for another folder.

### Comparing editing workflows

For a question about IVEDITOR, the [workflow comparison](IVGOBO-VS-IVEDITOR.md) is available from the installed application. An MCP client can request `ivgobo_environment` with `{"guide":"iveditor"}` and display the returned `markdown` in the user's language. This read-only lookup also works in an empty workspace. A normal environment call without arguments still returns live runtime information.

In the built-in chat, **Project tools** can retrieve the same reference. **Draft** can show the bundled table directly alongside a short answer, without enabling project tools or making an extra API request. A displayed comparison stays with that reply in the project. Later prompts omit the saved table.

### Agent-managed projects

The agent can call `ivgobo_project` with `operation: "ensure"`. A folder connection also does this on the first environment check, edit, render or batch start. Discovery and listing alone leave files unchanged. In an empty workspace IVGobo uses the folder name for a new .ivgobo file. One existing document reopens automatically. With several candidates, use `list` and `open` with the matching filename. Only plain filenames inside the launch folder are accepted. Use `create` for a separate project. Existing files are protected.

The current document tracks saved sources and published movies. A batch updates the selection at the end. `status` shows the current document and autosave mode. For compatibility a connection started with a specific .ivgobo path needs `ensure` to enable automatic selection updates. `save` accepts optional local `source` and `clip` filenames. A conflicting manual selection produces a warning. Check the document before continuing. `close` saves and releases it. Finish a running render or batch before switching. Ending a connection leaves the file available for review.

The `window` field on project operations reports the viewer separately. A delayed open request triggers one brief check of the active document. If the window reports `unconfirmed`, the project is already bound and the window may open later. The window title shows the running version and current document. With **Follow Output** (⌃⌘L) enabled, a free agent-opened window can follow another project after a batch of PNG proofs, even if no movie was saved and the first client is still connected. When work on the first project is the only blocker, IVGobo can return `busy` and retry the latest open request once that work ends. The window rechecks the document identity and user activity before switching. A background status check alone cannot request a switch. Playback, open chat, unsaved edits and manual projects prevent automatic handoff between folders. When another project requests the window, its name and live progress appear in **Agent activity**. Choose **Switch** to open that project directly when the current work is safe to leave. The current project's history and preview remain separate until switching. With the app closed the agent can work headlessly. In **Project tools**, the built-in assistant saves its reply to the original conversation before switching the window.

The environment tool reports the installed runtime, frame timing, current source and render settings. The server provides editable text outlines via `ivgobo_text_paths`, HTML and SVG editing, rendering, status, frame crops and cancellation. Choose **Files** above the player to see the newest sources and videos in your project folder. Select an item to open it. This mode requires no OpenAI key in IVGobo. The `html` field carries UTF-8 source for both formats. The filename extension determines the rendering mode. The `graphics` field describes the layer API.

### Agent rendering

For a single render, assign a fresh lowercase UUID in `job` before sending the request. After a lost response, use `ivgobo_status` with that ID in the original project. The special value `recent` lists up to 32 recent jobs. A recovered receipt is compact and omits profiling. An interrupted job has no confirmed final receipt. Check `expected_files` before starting over. Closing the original client still stops an active single render. Hidden `.ivgobo-jobs-*` folders hold local receipts with names and file identities. They do not contain the scene code. Keep them private.

Use `ivgobo_run` with `operation` set to `list` to find recent batch IDs. A `history` response is read-only. Check `recorded_state`, then inspect individual file availability and verification with `details` enabled. Moving a project or changing builds can prevent resumption. Legacy journals from before 0.35.5 require their original location.

Each WebScene keeps the first GLB revision it reads for a given name. The combined snapshot budget is 128 MiB. Beyond that budget, repeated reads are checked against the original digest. A changed model is rejected. A new render can pick up new bytes. This does not freeze all inputs across separate batch steps.

An agent can use `ivgobo_render` with `ranges` to export several intervals in one pass. Set `split` for separate clips and `profile` to identify slow frames, model reads and time spent at each stage. `ivgobo_origin` maps an output frame back to its source revision and time using local file metadata or a verified project record. Since 0.31 the project can retain up to 64 recent primary movie records. Keep the original filenames when moving the folder. A lookup without the local attribute reads the movie to verify its SHA-256 digest. `ivgobo_media` lists project inputs and measures audio windows. A list contains up to 512 entries. Choose a smaller `limit` for shorter replies. While `has_more` is true, send `next_offset` as the next zero-based `offset`. Restart at zero if the folder contents change. In Python, `client.iter_media()` follows the pages. Omit paging arguments when inspecting a named file.

An HTML scene receives optional JSON data in `detail.params`. Pass filenames in `media` to enable `detail.image`, `detail.videoFrame`, `detail.audio`, project fonts and LUTs. The scene can supply named surfaces via `detail.setLayer`. Request `layers` on the job to save them alongside the main output. PNG and ProRes 4444 preserve transparency. Audio analysis provides animation data. Pass `audio` to include sound. Use a transparent scene with `underlay` to composite directly over a [10-bit video](python/README.md#precision-and-sound). See the [Python and scene API](python/README.md#agent-rendering) for examples, limits and timing.

### Batches and Python

Submit linked source edits, PNGs and movie exports with `ivgobo_execute`. Use `ivgobo_run` for longer runs, progress, pause, resume, cancellation and retrieving individual results. A run works in one folder, one step at a time. Its private checkpoint in `.ivgobo-runs` includes the submitted steps and source text. Keep the connection open during rendering. Closing the client pauses unfinished work.

At batch completion and on terminal status or result requests, IVGobo checks the main render, parts and layers against recorded file identities, sizes and modification times. A missing or replaced file can change a reported success to a failure. Restoring the original file preserves its receipt. A new copy may have a different identity.

After an interruption, reconnect to the same project and build. Check the run ID and resume that run. The coordinator records completed files before moving them into place, one file at a time with the main output last. A crash during this step can leave some files visible. Leave these and the hidden staging folder in place. Resume checks their identities and finishes the set without encoding it again. If a file changed or a name was taken, resolve the conflict first. An interrupted render without that checkpoint needs to render the current step again.

The [Python client and batch reference](python/README.md) covers both MCP tools. The module is also installed as `IVGobo.app/Contents/Resources/ivgobo.py`. No extra packages or API key are required.

### Checking the MCP connection

Hover over the connection in Agent activity for the viewer and client builds of the current project. **Build mismatch** means a different build ID. **Unknown build** means an ID is missing. Let current jobs finish, copy MCP instructions from the intended app, update the launch command in your client and reconnect.

## Built-in chat

Click **Chat** or press ⌥⌘S to open the assistant. Hiding the panel preserves the conversation and draft in your project.

Choose a model and **Effort** below the message or in **Assistant settings**. GPT-6.3 Astra with Medium effort is the default. The effort menu lists the levels supported by the selected model. Switching models keeps the current level when possible and uses Medium otherwise. Each project remembers its own choices.

Enter your OpenAI API key in **Assistant settings**. Choose whether to save the key in the Mac's Keychain. Use **Load saved key** to retrieve it on a later launch. Available models depend on your account. IVGobo keeps your selected model until you change it.

Press ⌘Return to send or stop. IVGobo sends your export settings and up to eight recent messages with the request.

### Project tools

Choose **Project tools** above the conversation to work directly in the current project folder. IVGobo starts its own local MCP process and discovers the same tools and arguments that external clients receive. No separate MCP setup, Python installation or external agent is required. Access stays on for this open project until you choose **Draft**, replace or clear the key, close the project or open another one. A project file cannot enable this access.

The assistant can inspect project sources, models and media, run scene code, save new files, render individual frames and movies, and manage batches. It can request source text, model details, filenames, audio analysis, tool results and PNG images or crops. These results go to OpenAI along with the current file selections. Video, audio and GLB inputs are processed locally. Source code may include embedded assets. The API key stays out of the project and local tool calls.

The assistant can make up to 32 requests per message. Follow-ups include earlier tool results from the same turn. Status checks can wait locally for up to 60 seconds per call. Expand **Project actions** under a reply to inspect operation names, output files, job and run IDs and shared-image indicators. Brief receipts stay in the project and recent ones provide context in this mode. Raw tool messages and images are transient. Use the output link or **Files** to open a result.

**Stop** ends the reply and disconnects the local session. Disconnecting stops an active single render and pauses unfinished batches. Completed files remain. To continue a batch later, select **Project tools** and ask to resume the saved run ID in the same project and build. Single job IDs belong to the active connection.

### Draft

Newly opened projects start in **Draft**. The assistant can propose changes without direct project tools. The following attachments apply only to the next message and reset on send.

- **Source** sends the selected HTML or SVG. The assistant can propose a new scene or replace one unique piece of code on a copy. With frame checks off, a message uses one API request.
- **Model** sends technical metadata for the selected GLB, including its filename, names of components and up to twelve records per collection. The original model stays local. With frame checks enabled, a local copy is available to the draft and its appearance can be visible in shared frames. Code sent with **Source** may itself include filenames or embedded data.
- **Check frames** lets the assistant run attached or proposed HTML in the local WebKit renderer and send up to two PNG frames or crops to OpenAI. Enable this only for code you are comfortable running. The assistant can make up to five requests per message, including follow-ups with earlier context and images.

Project chat keeps the proposed scene and the frame numbers and regions used during review. Preview images and internal tool messages are transient. **Use source** saves a new file (an SVG edit keeps the SVG extension) and selects it. The original stays available. **Export** runs the selected file and writes a video.

### Chat history and recovery

Small projects retain the previous format. Starting at 14 MiB, IVGobo can compress chat history using LZFSE. **Saved · v3** requires IVGobo 0.35.3 or later, including the MCP server. The file limit is 16 MiB and the decoded chat limit is 96 MiB. Compression depends on content. Before upgrading an existing v1/v2 file, IVGobo verifies a hidden sibling copy named `.ivgobo-<project ID>-v<version>-<revision>.backup`. To restore it, copy it to a fresh name ending in `.ivgobo`. The backup contains private project history.

If the final reply cannot be saved, IVGobo attempts to write the latest exchange to a separate **Recovered Chat** project in the same folder. This does not save the full project or switch documents. Use **Recover…** after a save error to write the full unsaved state in another folder. Only close the project after the copy has been verified. Keep media with the recovered project. If the project exceeds the size limit, the fallback is readable JSON for manual extraction, not an openable project. If writing fails, keep the window open and choose another folder.

## Local ES modules

The renderer reads `Resources/Modules/registry.json` from its own build. This build includes [Three.js](https://github.com/mrdoob/three.js) for WebGL 2 or WebGPU and [Anime.js](https://github.com/juliangarnier/anime) for animation. Import `three` and `animejs` directly from a module script. Each exposes its own API. This bundle includes the Three.js WebGL entry, WebGPU modules, TSL and core, and the Anime.js ES bundle. The included Three.js add-ons are GLTFLoader, SVGLoader, OrbitControls, SkeletonUtils and BufferGeometryUtils. The runtime exposes module versions and import names through MCP and includes them in the assistant's environment. Local relative imports among registered JavaScript files are supported.

### SVG and frame output

Open a self-contained `.svg` as an image. Scripts in the file do not run. Use a viewBox for scaling. For frame-driven animation or editable layers, inline SVG in HTML. Default output serializes the SVG root with its own styles and definitions. Use the optional snapshot API for styles from the surrounding page.

The event's `detail.setOutput(surface)` selects a surface for one frame. Pass an SVG root, canvas, OffscreenCanvas or native layer. Without an explicit choice, capture uses the first canvas or SVG marked `data-ivgobo-output`, then the first canvas, then the first SVG. For composition, `await detail.svgCanvas(svgRoot)` returns a canvas at export size. Register asynchronous work with `detail.waitUntil(promise)` during the event.

### Vector composition and type

The layer API leaves the live SVG available for further editing. Keep gradient, clip, mask and filter definitions inside the root.

| Call or import | Result |
|---|---|
| `detail.svgSnapshot(root, options)` | Editable SVG clone. Use it directly as output, modify it, or serialize with XMLSerializer. |
| `await detail.svgCanvas(root, options)` | Draw the SVG to a transparent canvas. Layer width and height can differ from export size for composition. |
| `await detail.font(file, family, descriptors = {})` | Load a selected TTF or OTF into this document and return the loaded FontFace. Call once per face. |
| `await detail.fontBytes(file)` | Read a selected project font into an ArrayBuffer. |
| `await detail.fontURL(file)` | Get a local blob URL for the selected font, shared across frames of this job. |
| `await detail.shapeText({fontFile, text})` | Shape one text run with HarfBuzz. Includes glyph positions, clusters and SVG outlines. |
| `await detail.textPaths({text, font, size, ligatures})` | A shaped line of editable glyphs from local Core Text. Only text is required. |
| `import {SVG} from "@svgdotjs/svg.js"` | SVG.js DOM manipulation and path geometry. Pass the root's `.node` to the layer API. |
| `import {parse} from "opentype.js"` | Parse a supported font from an ArrayBuffer supplied by the scene. |
| `import {SVGLoader} from "three/addons/loaders/SVGLoader.js"` | Parse SVG markup. Use each path's `toShapes()` for geometry, including holes. Check winding when extruding. |

Both SVG calls accept optional `width` and `height` in pixels, defaulting to the export dimensions. Each axis can be 1–8192 pixels, with at most 16,777,216 pixels per layer. The final canvas must still match the requested output size.

Set `styles: true` on an attached root to resolve SVG paint, typography, transforms and presentation styles. Pass `time` in seconds to sample CSS animations on that subtree. This enables style sampling automatically. A separate JavaScript animation clock or SMIL timeline needs its own author-controlled timing. The snapshot covers SVG presentation properties. It does not embed page fonts, external resources or arbitrary HTML layout.

```js
window.addEventListener("ivgobo:frame", ({detail}) => {
    const root = document.querySelector("svg")
    const frame = detail.svgSnapshot(root, {time: detail.time})
    detail.setOutput(frame)
})
```

For a project font, place a single TTF or OTF (up to 32 MiB) next to the scene, then select its name in the render job's `media` list. Use `await detail.textPaths({text, fontFile: "Title.otf", size: 96})` to shape outlines with that file. Choose either `fontFile` or an installed `font`. With MCP, `ivgobo_text_paths` takes `fontFile` directly. In Python use `font_file`. Fonts belong to the project folder. They are neither installed system-wide nor embedded in the project document. Preserve them with the project if redistribution is permitted. Check the resolved font on each glyph because missing characters may use fallback fonts.

For editable 3D letters, the SVG paths can feed `SVGLoader` and `THREE.ExtrudeGeometry`. Preserve each glyph's baseline placement and account for the vertical axis when moving from SVG to 3D. The modules `three/addons/loaders/FontLoader.js` and `three/addons/geometries/TextGeometry.js` also accept the Three.js typeface workflow.

For precise letter edits, shape once and keep the result in your scene. Use up to 1024 UTF-16 units per line, an installed PostScript name (default Helvetica) or a project font, integer size 1–4096 (default 100) and optional boolean `ligatures` (default true). The same operation is available through MCP as `ivgobo_text_paths` and Python as `Client.text_paths`. The Python guide shows how to save outlines as SVG.

Each result includes width, ascent, descent, leading and glyphs. A glyph carries its ID, resolved font, UTF-16 index, advance, x and y relative to the line baseline, and SVG path data `d` relative to that origin. Positive y points down. Multiple characters can share one glyph. An empty path may represent spacing or a glyph without a vector outline. The renderer does not copy installed font files. Preserve the path data if the same font may be unavailable on another computer. Use fonts and outlines you have rights to use.

#### Troika text in Three.js

Use `troika-three-text` with Three.js WebGL. Text is drawn on a surface from a signed distance field. The mesh supports perspective, curvature, styling, outlines, wrapping, hit testing and changes to the text. For solid geometry with side faces, extrude outlines instead. Select each font in the job's `media`. Do asynchronous setup and updates within `detail.waitUntil`.

```js
import {Text, syncText} from 'troika-three-text'
const label = new Text()
scene.add(label)
async function updateLabel(detail, value) {
    label.font = await detail.fontURL('Display.ttf')
    label.text = value
    await syncText(label)
    renderer.render(scene, camera)
}
```

The IVGobo helper `syncText` also resolves when the mesh is already current. It rejects on a failed layout. The original `Text.sync(callback)` remains available. Font URLs are owned by the document and expire when the job ends. Keep them out of saved projects and let the renderer release them. Local blob and data URLs are supported. To use a second project font for missing characters, call `configureTextBuilder({defaultFontURL:await detail.fontURL('Fallback.ttf')})` before the first layout. Missing coverage reports a Unicode code point. Online fallback and external URLs are disabled. The layout engine inside Troika is independent of HarfBuzz.

#### HarfBuzz runs

Use `detail.shapeText` to obtain editable outlines from a specific project font. Each call shapes a single run in one direction and script. For a full line with automatic system fallback, use `detail.textPaths`. For custom paragraph layout, `bidi-js` can resolve embedding levels. Direct `import * as hb from 'harfbuzzjs'` exposes the bundled HarfBuzz WebAssembly bindings, including access to font metrics, axes and glyphs.

```js
const run = await detail.shapeText({
    text: 'Arc', fontFile: 'Title.otf', size: 96,
    script: 'Latn', language: 'en', features: ['kern=1', 'liga=1']
})
if (run.missingClusters.length) throw Error('Missing glyphs at ' + run.missingClusters.join(', '))
for (const glyph of run.glyphs) {
    ctx.save()
    ctx.translate(baselineX + glyph.x, baselineY + glyph.y)
    ctx.fill(new Path2D(glyph.d))
    ctx.restore()
}
```

Only `text` (1–1024 UTF-16 units, one line) and `fontFile` are required. Size defaults to 100, greater than zero and up to 4096. Optional `direction` is `auto`, `ltr`, `rtl`, `ttb` or `btt`. Supply a four-letter script tag, a language tag, OpenType `features` or `variations` such as `['wght=670']` on a variable font. Position and outline coordinates share the same scale, positive y down. Each glyph has `id`, `cluster` (UTF-16 source index), `x`, `y`, `xAdvance`, `yAdvance` and `d`. The run also reports total `xAdvance`, `yAdvance` and `missingClusters` for glyph ID zero. Multiple glyphs may share a cluster or appear in reverse source order. An empty outline can be a space or a glyph without monochrome contours.

### Physics and frame time

The renderer advances from frame zero for both movies and individual PNGs. Use `detail.fixedSteps(hz)` when a solver needs an update frequency independent of the output frame rate. Each call describes the interval with integer ticks. The helper has no mutable state. An engine can also use its own timing.

```js
const plan = detail.fixedSteps(120)
world.timestep = plan.dt
for (const {tick, dt, time} of plan) {
    world.step()
}
```

- `hz` is a positive integer up to 1,000,000. The iterator is lazy. Frame zero has no steps. A slow simulation can also have later frames with no steps.
- The completed tick count at frame `i` is `floor(i * hz / fps)`. The interval starts after `plan.start` and includes `plan.end`. The iterator visits `plan.count` ticks, giving a one-based tick number, fixed step duration `dt` and tick end time in seconds. Matter.js accepts `dt * 1000` in milliseconds.
- `plan.alpha` is the fraction of one tick between the last completed tick and the requested time. If the sample falls between ticks, the scene can interpolate using states on either side. Keep state updates running on frames where `detail.capture` is false.
- Matching times use the same tick count at different integer video rates. Keep initial conditions, seeds and inputs independent of the frame rate for reproducible motion. The helper does not guarantee identical results across solvers or devices.

### Optional simulation and layer bakes

Scenes can cache independent work across project exports. These methods are available on the same `ivgobo:frame` detail object as `setOutput`. Return their promises through `detail.waitUntil`, or await them inside an async function passed to it.

| Method | Producer output | Resolved value |
|---|---|---|
| `await detail.bake(id, options, producer)` | Finite numbers, strings, booleans, null, plain objects or arrays | A JSON copy for this frame |
| `await detail.bakeBuffer(id, options, producer)` | ArrayBuffer, typed array or DataView | An independent ArrayBuffer containing exactly the selected bytes |
| `await detail.bakeLayer(id, options, producer)` | Canvas, OffscreenCanvas, SVG root, Metal or RealityKit layer | A canvas with alpha, at output size by default |

A producer is a zero-argument function that can be asynchronous. On a hit IVGobo skips the producer. Keep essential effects outside it. Initialize any expensive simulation or renderer lazily inside the producer if you also want to skip startup. Give each track a unique stable string ID. Call per-frame tracks once per frame starting at zero. Use stable inputs for the entire run. Frame index and timing already come from the host.

Binary tracks can store packed positions, rotations, particle data, readbacks from WebGPU or snapshots created by a compatible physics engine. Use the original typed array constructor when reading the result. Store any format changes, solver settings and layout versions in the inputs of shared tracks. Only the visible byte range of a view is stored. Empty samples are supported and the length can vary between frames. The per-sample storage limit is 64 MiB. A larger sample disables storage for that track and the current computation remains available. Samples are lossless and use LZ4 when helpful.

```js
const snapshot = await detail.bakeBuffer("world", {inputs: {hz: 120}}, async () => {
    world ??= await initializeWorld()
    for (const step of detail.fixedSteps(120)) world.step()
    return world.takeSnapshot()
})
if (detail.capture) {
    const copy = RAPIER.World.restoreSnapshot(new Uint8Array(snapshot))
    try { draw(copy) } finally { copy.free() }
}
```

Here `initializeWorld` and `draw` belong to the scene. Initialize Rapier even on cache hits if using its snapshot reader. GPU data must be copied before unmapping a buffer. For mesh animation, a packed vertex array is enough to draw a new camera view without running the solver again.

#### Reusing motion across resolutions

Set `resolutionIndependent: true` on `bake` or `bakeBuffer` only when the result is independent of the output dimensions and aspect ratio. A simulation in world units can run at 960 × 540 and supply the same positions to a 3840 × 2160 export. The camera and rendering code can still use the actual output size. Keep the default for screen-space collisions, pixel-based layouts and resolution-dependent solvers. The frame rate, time samples and other dependencies must match. Cross-edit reuse requires the separate `shared` option.

#### Caching a layer at its own size

For `bakeLayer`, use `size: [width, height]` for a canvas or SVG at an explicit pixel size. Each dimension must be a positive integer up to 8192, with at most 16,777,216 pixels total. Supply a matching canvas or return an SVG root to rasterize at that size. Native Metal and RealityKit layers still use the output dimensions. Composite smaller layers into a full-size output yourself. Layer keys always include the output dimensions.

Use `still: true` for time-independent content. The first request computes or restores one canvas, even if it occurs after frame zero. Later calls in the job with the same ID and descriptor return that same canvas. Treat it as a read-only source and draw changes on another surface. A still occupies one sample on disk and keeps one canvas in memory for the job. With disk storage off, it is still computed just once per job.

```js
const points = new Float32Array(await detail.bakeBuffer(
    "positions", {resolutionIndependent: true, inputs: {seed, hz}}, simulate
))
const background = await detail.bakeLayer("background", {still: true}, paintBackground)
const meter = await detail.bakeLayer("meter", {size: [468, 78]}, paintMeter)
ctx.drawImage(background, 0, 0)
drawPoints(ctx, points, detail.width, detail.height)
ctx.drawImage(meter, 24, 24)
```

The producer functions, drawing context and settings in this fragment belong to the scene. Here `simulate` returns a Float32Array and `paintMeter` supplies a 468 × 78 canvas.

#### Cache identity and storage

* With `{}` or `{inputs: settings}`, editing the HTML invalidates the track. Use deterministic inputs, including random seeds when needed.
* With `{shared: true, inputs: settings}`, reuse extends across edits and source variants in the same project folder. The key includes the producer's function source. Declare every external dependency in `inputs`, including the settings and revisions of helpers called from the producer. The host cannot infer closed-over variables. Use plain JSON with stable property order.
* For a camera-independent simulation include the physics, solver version and seed. A background based on that simulation also depends on its motion inputs, camera, lighting, materials and rendering code. Keep a separately drawn title outside both producers. If a title casts shadows onto the background, changing it also changes that background's inputs.

Cache keys include the installed module registry, WebKit and system versions, frame rate, local GLB file stamps, per-job parameters, selected media revisions, requested layers and, unless explicitly excluded for data, output dimensions. A stamp covers file identity, size and modification time. Supply an explicit asset revision for sources that can change without a new stamp. A shorter export can reuse a prefix or a selected range of a complete longer bake. Extending past the stored duration recomputes from zero to preserve simulation state.

IVGobo stores private working data in `.ivgobo-bakes` inside the project folder. Up to 64 tracks can participate in a job. The folder has a 1 GiB budget with a 256 MiB free space reserve. A refresh counts only the growth of a replacement against the project budget. The old copy remains on disk until its replacement is ready, so the new file still needs temporary free disk space. Layer data uses lossless, 8-bit sRGB RGBA with LZ4 or literal storage. A failed or interrupted render does not publish its incomplete tracks. If storage is unavailable, rendering can continue without saving new samples. Keep private bakes out of published project sources. A standalone render outside project mode computes the values without persistent storage.

Use `cache: "auto"` (default), `"off"` or `"refresh"` on single or batched MCP render calls. The Python client accepts the same option. For the project CLI, run `ivgobo --project render Scene.html Output.mp4 960 540 24 72` in the dedicated project folder. The window uses automatic mode and reports saved or reused samples after export. The first bake costs extra time and space. Inspect `metrics.bakes` to see which tracks paid off.

For movies the worker passes native frames directly to the encoder and uses a local WebKit binary transfer for compatible canvas pixels. PNG remains available for still images and as a fallback. The frame clock keeps dispatching earlier steps when seeking a still. `detail.capture` indicates whether the host is capturing the current frame.

### 2D rendering, physics and WebGPU

| Import | Runtime |
|---|---|
| `import { Application, Graphics } from "pixi.js"` | [PixiJS](https://pixijs.com/8.x/guides/getting-started/intro) browser bundle. Wait for application initialization before capture. |
| `import Matter from "matter-js"` | [Matter.js](https://brm.io/matter-js/docs/classes/Engine.html) for 2D physics. Engine updates use milliseconds. |
| `import RAPIER from "@dimforge/rapier2d-compat"` | [Rapier 2D](https://rapier.rs/) for planar bodies, joints, collision detection and world snapshots. Await `RAPIER.init()` once. |
| `import RAPIER from "@dimforge/rapier3d-compat"` | [Rapier 3D](https://rapier.rs/docs/user_guides/javascript/getting_started_js/) with embedded WebAssembly. Await `RAPIER.init()` once before creating a world. The physics timestep uses seconds. |
| `import * as THREE from "three/webgpu"` and `import * as TSL from "three/tsl"` | [WebGPURenderer](https://threejs.org/docs/pages/WebGPURenderer.html) and node materials. After initialization, check `renderer.backend.isWebGPUBackend` if WebGL fallback is unsuitable. |

WebGPU depends on WebKit, the device and the available adapter. A scene can also use `navigator.gpu` and WGSL directly. Await any GPU readback the frame needs.

### Effects, procedural graphics and grading

Use the imports in `ivgobo_environment.moduleImports` directly. All modules are local. The scene controls order, parameters, custom shader code and frame history.

| Import path | Available modules |
|---|---|
| `three/addons/postprocessing/<name>.js` | EffectComposer, Pass, ShaderPass, RenderPass, MaskPass, OutputPass, UnrealBloomPass, BokehPass, AfterimagePass, LUTPass |
| `three/addons/tsl/display/<name>.js` | BloomNode, DepthOfFieldNode, MotionBlur, AfterImageNode, GaussianBlurNode, Lut3DNode |
| `three/addons/loaders/<name>.js` | LUTCubeLoader and LUT3dlLoader |
| `pixi-filters` | PixiJS filter bundle with named exports such as OutlineFilter and GlowFilter |
| `simplex-noise` | createNoise2D, createNoise3D, createNoise4D. Pass a seeded random function for repeatable motion. |

Select an adjacent UTF-8 `.cube` or `.3dl` file in `media` (up to 64 MiB). `await detail.lut(file)` returns text. For a compatible 3D cube, `new LUTCubeLoader().parse(await detail.lut("Grade.cube")).texture3D` provides a texture. For 3DL use `LUT3dlLoader`. Choose the input color space and output transform to match the table. The host never applies a grade automatically.

Advance history-dependent effects on warm-up frames as well as captured frames. For example, supply the frame interval to `composer.render(1 / detail.fps)` and avoid direct seeks when the current image depends on past frames. Inspect alpha after combining passes, since individual shaders can change transparency.

### Native layers on Mac

Use `detail.setOutput(layer)` for native output. For composition in WebKit, `await layer.canvas()` transfers straight RGBA pixels through a one-use local URL. Use `await layer.canvas({transfer:"png"})` for the PNG route. Await one native request at a time within a frame. Each request accepts up to 2 MiB of JSON. Run only trusted scenes and shaders.

#### Textures and geometry

`await detail.texture(surface)` takes a snapshot and returns an opaque ID. Pass the ID to any number of Metal passes or RealityKit materials **within this frame**. A native layer uses a Metal texture copy, so a later render can reuse its output target without changing the snapshot. Canvas, OffscreenCanvas, SVG, images and 8-bit sRGB ImageData use a local binary upload. Project images and video frames returned by the media API work the same way. Wait for each transfer and include all the work in `detail.waitUntil`.

For an unchanged input, `await detail.staticTexture(surface)` takes a read-only snapshot for the rest of the current render. Each call allocates a new ID. Store the ID outside the frame handler and initialize it on first use, since a range may begin at any frame. Changes to the original surface do not change the snapshot. Use `detail.texture` for live inputs.

```js
let logoID;
async function draw(detail, logo, animated, source) {
  logoID ??= await detail.staticTexture(logo);
  const liveID = await detail.texture(animated);
  detail.setOutput(detail.metal({source, textures:[logoID, liveID]}));
}
```

Dynamic canvas inputs reuse a cleared staging canvas and up to two completed Metal buffers (64 MiB total payload). Canvas snapshots of at least 8 MiB travel in whole-row strips of up to 4 MiB. The renderer writes each strip into its final location and publishes the texture only after the last row. Caller-owned ImageData and mesh uploads stay in one request. macOS can reclaim unused dynamic texture contents between frames. Each upload still replaces every pixel and returns a fresh frame-local ID. With `profile:true`, `metrics.profile.web.texture_read_ms` measures canvas capture and `texture_send_ms` measures the upload round trip. The latter includes the native texture write. See `metrics.profile.native.texture_write_ms` and `texture_reuses` for native allocation/write time and reuse count.

For the render worker, `metrics.workerPeakMiB` reports peak resident memory (RSS). The separate `metrics.workerPeakFootprintMiB` reports the peak physical footprint charged by macOS when available. The peaks may occur at different times. Neither value totals the viewer, WebKit subprocesses and the agent.

Static snapshots share the input count and byte limits with live inputs on every frame. Their IDs expire with the scene. Do not serialize them into a project or bake. With `profile:true`, `metrics.profile.native.static_textures` and `static_texture_bytes` report retained inputs and their payload. The existing upload and GPU snapshot counters include the initial transfer.

`await detail.realityMesh(meshOrGeometry, options)` transfers indexed or non-indexed Three.js triangle geometry outside the JSON layer request. The return value is a frame-local `mesh` ID. You can supply a BufferGeometry or a Mesh, including a mesh from a loaded GLB. For Mesh inputs update animation and scene matrices first. The snapshot includes current vertex positions after morphs and skinning. The default transform is world space. Use `{world:false}` for local coordinates. For maps with `flipY === false`, V is inverted automatically. Override with `{flipV:true}` or `{flipV:false}`. Static normals are transformed by the normal matrix. RealityKit generates normals for posed meshes.

The whole triangle buffer uses one material per submitted model. Select individual meshes and supply materials, textures and lights separately. Resolve instances and material groups into separate meshes when needed. For a compressed GPU texture, render it to a canvas first. This bridge transfers geometry and poses. It does not import a scene graph or execute Swift from scene code.

The input pool accepts 512 textures and meshes combined per frame, up to 64 MiB per upload or snapshot and 256 MiB total. Textures accept up to 8192 pixels per dimension, 16,777,216 pixels total. A mesh accepts up to 2 million vertices and 12 million indices within the byte limit. Use `profile:true` to inspect `metrics.profile.native`. It includes pass counts, RealityKit draws, texture and mesh uploads, bytes uploaded, GPU snapshots and peak input bytes. These are logical input sizes. They exclude intermediate textures, driver allocations and WebKit memory.

#### Metal

You can write your own Apple Metal shaders in Metal Shading Language (MSL) with `detail.metal`, combine them with Three.js, Canvas or other libraries, and chain GPU passes for custom lighting, reflections, depth of field, color grading or effects of your own. The `graphics` field in `ivgobo_environment` lists the bindings for the installed version.

`detail.metal({source, entry, stage, values, textures})` creates a [Metal](https://developer.apple.com/documentation/metal) layer. Supply self-contained MSL up to 256 KiB per source. The host supplies `metal_stdlib`, the metal namespace and full-screen vertex stage. Omit preprocessor directives. The default entry is `render`. The optional read-only `constant float *p [[buffer(0)]]` contains width, height, seconds, frame index, fps and up to 1019 finite values, padded with zeros. Use individual float or half 2D textures and inline `constexpr sampler` objects. Inputs use straight RGBA with sRGB color values. Apply any required linearization in the shader.

| Stage | Output | First read-only input |
|---|---|---|
| `fragment` (default) | Return straight RGBA. Pixel position is `float4 pos [[position]]`. | `[[texture(0)]]` |
| `compute` | Write `texture2d<float, access::write> dst [[texture(0)]]`. One `uint2 xy [[thread_position_in_grid]]` per output pixel. | `[[texture(1)]]` |

To combine operations, call `detail.metal({source, values, passes})`. Each pass has its own `stage`, `entry` and `textures`, with optional overrides for `source` and `values`. An input can be a snapshot ID or the zero-based number of any earlier pass. List inputs explicitly in shader binding order. Each pass clears its output to transparent black and runs at the export dimensions. The last pass becomes the layer. Intermediate results stay on the GPU and support `format:"rgba16float"` for values outside 0–1. The default and final format is `rgba8`.

```js
const map = await detail.texture(surface);
const layer = detail.metal({source, passes:[
  {stage:"compute", entry:"filter", textures:[map], format:"rgba16float"},
  {entry:"combine", textures:[map, 0], values:[0.75]}
]});
detail.setOutput(layer);
```

A layer accepts up to 32 passes with eight input textures each. Intermediate storage is limited to 384 MiB. Outputs become eligible for reuse after their last reader. Compile and binding errors report the pass number. Only run trusted shaders.

#### RealityKit

`detail.reality({camera, background, lights, models, meshes})` uses [RealityRenderer](https://developer.apple.com/documentation/realitykit/realityrenderer) on macOS 15 or later. Positions are XYZ triples in meters. Colors are sRGB triples in 0–1.

* Give the camera a `position` and `target`. Perspective uses `fov` in degrees (1–175). Set `orthographicHeight` to the full vertical span for orthographic projection. Optional clipping distances satisfy `0 < near < far`.
* Each model has a `mesh`, optional `position`, positive XYZ `scale`, XYZW quaternion `rotation` and `parent` pointing to an earlier model by zero-based index. Child transforms are relative to their parent. Built-in meshes are box, sphere, cylinder, cone and plane. Supply custom `meshes` keyed by name using XYZ `positions`, flat triangle `indices`, optional XYZ `normals` and `uv` pairs with V increasing upward. Omit the dictionary to reuse it in the current job. Supplying it replaces the entire dictionary.
* Models accept `color`, `metallic`, `roughness`, `doubleSided`, `opacity`, `opacityThreshold` and a base color texture ID in `texture`. `unlit:true` displays the base color independently of lighting. Specify `opacity:1` to enable blending with texture alpha at full strength.
* Physically based materials support `pbr:true`, `specular`, `clearcoat`, `clearcoatRoughness`, `emissiveColor` and `emissiveIntensity`. Supplying a PBR field selects that path automatically. Map IDs go in `normalMap`, `metallicMap`, `roughnessMap` and `emissiveMap`. Color and emission use sRGB. Normal and scalar maps use linear samples. For glow defined entirely by a texture, omit the emission color. The default intensity is 1 when emission is supplied. Other material factors range from 0 to 1.
* Lights take `position`, `intensity` and optional `color`. A `target` selects directional lighting, omission gives a point light. For a spotlight set `target`, `outerAngle` and optional `innerAngle` with `0 <= innerAngle < outerAngle < 90` degrees. Point and spot lights accept a positive `radius`. Each request supports up to 2048 models and 32 lights.

### Particle modules

| Import | Available in this build |
|---|---|
| `import * as Q from "three.quarks"` | [three.quarks](https://github.com/Alchemist0823/three.quarks) with the installed Three.js WebGL renderer. Its simulation core is also available as `quarks.core`. |
| `import Proton from "proton-engine"` | [Proton Engine](https://github.com/drawcall/Proton) browser distribution. `Proton` is also a named export. |
| `import { tsParticles, loadFull } from "tsparticles"` | [tsParticles Full](https://github.com/tsparticles/tsparticles) browser bundle. `tsParticles` is also the default export. `await loadFull(tsParticles)` registers the included plugins. |

The app supplies a frame clock. Libraries may also have their own playback clocks. For repeatable simulation, advance by the frame interval and control any random inputs in the scene. Asynchronous work can finish inside `detail.waitUntil(promise)`.

The optional `detail.setOutput(canvas)` selects a canvas for the current frame, including an OffscreenCanvas. Its dimensions must match the requested export. WebKit can display a transferred HTML canvas one frame late. For tsParticles, the current rendering surface is `container.canvas.renderCanvas`. It can be selected directly or composited into another canvas. An application using multiple layers decides which surface is captured.

### Package registry

The offline packer reads `modules/registry.json` (format 1). Each package declares a name, version, entry, a list of JS, MJS or WASM paths in `files`, optional import aliases in `aliases`, and optional license paths in `notices`. All paths are relative to the module directory. The build copies only listed files, replacing the file list in the packaged registry with a mapping of paths to SHA-256 digests. Verify publisher identity and package contents separately before building. The renderer verifies the files against the packaged registry and serves them from memory.

A package can declare exact local companion versions in `requires`. The packer and renderer reject a missing or mismatched companion. For standalone browser scripts, `browserExports` lists the global names to expose on import. The first is also the default export. The renderer wraps verified bytes in memory and leaves the original distribution intact. The MCP environment reports these names. Package dependency metadata in the source manifest is checked when restoring an archive. Modules inside the tsParticles browser bundle have no separate import paths.

On success, MCP status includes `loadedModules`, a mapping of package names to versions served to WebKit during the job, including dependencies and late imports. A request confirms delivery to WebKit. It does not identify individual JavaScript calls. Exports from the window retain the same data in the project's `clipModules`. Click the package icon next to the clip name to inspect versions. A warning indicates a missing or changed package. The source is left untouched. An empty map means no modules were served. Older documents and manually opened videos can have no record. A separate MCP export reports its own versions without changing the active clip.

### Offline builds and updates

The [package manifest](modules/registry.json) pins the npm archive integrity and individual script, WASM and license hashes. Source distributions with the listed files build offline. To restore missing packages from the public npm registry, run `python3 -B packaging/fetch.py` explicitly from this directory. The helper uses Python 3 standard library modules and runs no package scripts. It refuses changes to existing pinned files. Building and running the app do not invoke this helper.

Keep the local `modules/ivgobo/GLTFLoader.js` adapter with the application source. The restore helper verifies its digest. It cannot restore it from npm. Check the loader hooks, texture error reporting, worker configuration, default URLs and decoder notices at every Three.js update.

Keep the local `modules/ivgobo/Troika.js` and `modules/ivgobo/HarfBuzz.js` adapters with the source. Before checking file digests the restore helper applies the offline font resolver and adds a shared WASM readiness promise to the harfbuzzjs entry. For concurrent dynamic imports, use `const hb = await import("harfbuzzjs")` and `await hb.ready`. On upgrade, review the font resolver, worker serialization, sync behavior, outlines, first-frame WASM loading and notices. The distributed bidi-js browser module is self-contained and uses no Node modules.

When updating, review the new package, license, dependencies and import paths. Pin the reviewed archive SHA-512 and file SHA-256 values in the manifest, keeping each version in its own directory. Restore and build in a separate copy. Check actual imports, saved projects, playback, timed frames and export before replacing a working build. Keep the previous version available for rollback.

The original MIT notices for [pixi-filters](modules/pixi-filters-6.1.5/LICENSE), [simplex-noise](modules/simplex-noise-4.0.3/LICENSE), [SVG.js](modules/svg.js-3.2.12/LICENSE.txt), [OpenType.js](modules/opentype.js-2.0.2/LICENSE), [tiny-inflate](modules/opentype.js-2.0.2/tiny-inflate-1.0.3-LICENSE.txt), [Three.js](modules/three-0.188.0/LICENSE), [Anime.js](modules/animejs-5.1.0/LICENSE.md), [three.quarks](modules/three.quarks-0.18.0/LICENSE), [quarks.core](modules/quarks.core-0.18.0/LICENSE), [Proton Engine](modules/proton-engine-7.1.5/LICENSE), [tsParticles](modules/tsparticles-4.6.0/LICENSE), [PixiJS](modules/pixi.js-8.24.0/LICENSE) and [Matter.js](modules/matter-js-0.20.0/LICENSE) are included alongside the modules in the application resources. The build also includes the Apache-2.0 licenses for [Rapier 2D](modules/rapier2d-compat-0.21.0/LICENSE) and [Rapier 3D](modules/rapier3d-compat-0.21.0/LICENSE) and [additional PixiJS notices](packaging/PixiJS-8.24.0-NOTICES.txt). Review the notices when updating the bundle.

## Current limits

- Projects up to 16 MiB. HTML or SVG up to 2 MiB for project rendering and 128 KiB for chat attachments.
- Even video dimensions up to 8192 per axis and 16,777,216 pixels per frame. Integer rates of 1–240 fps.
- Use inline scripts, registered modules and embedded assets. The renderer blocks network resources. The selected canvas must match the requested pixel dimensions.
- The `ivgobo:frame` event on `window` supplies `detail.index`, `time` in seconds, `fps`, `width`, `height` and `waitUntil(promise)`. Frames advance in sequence, starting at zero.

### Input revisions and long sources

For a long single-line source, call ivgobo_read with byte offset 0 and a limit of 4–131072 bytes. Continue with next_offset and revision while has_more is true. A page ends on a UTF-8 scalar boundary. Line-based reads remain available separately. Python exposes read_page and iter_source.

ivgobo_models returns sha256 for a named model. Optional model_hashes on a render pins up to 32 GLB filenames to those digests, including during batch preflight. Without pins, preflight cannot predict dynamic loads. Check metrics.model_sha256 after rendering for the models actually loaded or verified. A batch refuses conflicting revisions of a given filename before publishing the conflicting output. Resume checks earlier completed steps. Bake files store model dependencies per render, so unrelated files in the directory do not invalidate a bake. Media checks use file identity, length and modification time.

Publication requires exclusive rename on the destination volume. Fixed-size DXV3 exports check the total byte requirement. Keep the project file beside the movies for origin lookup after copying without extended attributes.

### Checking a finished movie

Use ivgobo_frame with file and a zero-based presentation frame index for a local MP4, MOV or M4V. Python client.frame(file, frame) returns PNG bytes. Optional x, y, width and height select a native-pixel rectangle from the top left. The full response includes the presentation time and source dimensions. This reads the encoded movie directly. It does not run scene code. Use a smaller rectangle if the PNG exceeds 2 MiB. The built-in player decoder reads IVGobo DXV3 Normal movies. Other movies require a supported video track in AVFoundation. A container extension alone does not guarantee codec support.

Project tools can send requested frames to OpenAI. A tool image is included in its next request. Later requests retain its text metadata and omit the image. Reported tokens cover completed responses with API usage data. Cached input and reasoning are subsets of input and output. Changing the active key stops the current chat turn and revokes project mode.
