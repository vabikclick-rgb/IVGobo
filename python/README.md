# IVGobo Python API and MCP batches

The client uses the Python 3.9+ standard library. Add the directory containing
`ivgobo.py` to `PYTHONPATH`. For a source build, use the repository's `python`
directory. For an installed app, use `IVGobo.app/Contents/Resources`.

The client finds the matching executable automatically. To select another
build, pass `engine="/path/to/IVGobo.app/Contents/Helpers/ivgobo"` to `Client`.

A batch runs the same tools as individual MCP requests. Use a dedicated
project folder and keep the connection open until rendering finishes.

## Read the workflow comparison

```python
from ivgobo import Client

with Client() as client:
    print(client.environment(guide="iveditor")["markdown"])
```

This optional `ivgobo_environment` request reads only the installed comparison. It works without creating or choosing a document. Calling `client.environment()` without arguments retains the automatic project behavior below.

## Automatic projects

Use `read(file)` for the whole source, `read_page` or `iter_source` for revision-pinned pages, and `read(file, line=1, count=20)` for a short excerpt.
A `wait(timeout=...)` deadline includes status replies. Check the same run ID again after a timeout. The optional `Client(rpc_timeout=120)` sets the limit per request in seconds.

Use `Client()` in the task directory or pass the absolute source folder to
`Client(folder)`. The client stays in that folder. Discovery and listing leave
the folder untouched. The first environment check, source edit, render or batch
start opens the only project there or creates a file named after the folder.
A preflight in an empty folder reserves a name in memory for this connection.
When several projects exist, select one by filename.

```python
from ivgobo import Client

with Client() as app:
    files = app.manage_project("list")["files"]
    info = app.manage_project() if len(files) < 2 else app.manage_project("open", file="Shot.ivgobo")
    print(info["project"]["file"], info["autosave"])
    # Create sources and render here. Wait for completion before switching.
    app.manage_project("save")
```

After binding, `client.manage_project("status")` reports the viewer separately. Document `state="open"` can coexist with `window="pending"`, `"other"` or `"unconfirmed"`. Only `window="opened"` confirms the viewer matches. Checking status never switches the viewer.

`manage_project()` defaults to `ensure` without a filename. For a specific filename use `manage_project("open", file="Shot.ivgobo")` or `manage_project("create", file="Shot.ivgobo")`. When launching directly with a document
path, call it to enable automatic saving. Use `status` to inspect the current
document, `create` with a new `file` to start another, or `close` to save and
release the current one. Closing the Python connection alone leaves the document
open for review. `save` accepts optional `source` and `clip` filenames in this
folder. If a user changed the selection concurrently, check `project_warning`
and the current document before continuing. A failed selection update leaves
the exported files available.

### Optional viewer updates

For work outside IVGobo, a client with an open project can call
`ivgobo_project` with `operation="activity"`. These messages are transient.
They do not edit the document, schedule work or confirm a render. The viewer
labels them as reported by the agent. Use one ID for the life of a task.

```python
note = client.activity("review", percent=0)
# Send an update when the corresponding work has been done.
client.activity("review", activity_id=note["activity_id"], percent=50)
client.activity("review", "done", activity_id=note["activity_id"])
```

Kinds are `assets`, `analysis`, `scene`, `review`, `timing`, `alpha`,
`validation`, `delivery` and `other`. Only `running` accepts a percentage
(0–99). End with `done`, `failed` or `cancelled`. If the viewer misses a
message, rendering and file operations continue independently.

## Native layers

Use the same scene code as the built-in assistant. The `graphics` entry from
`client.call("environment")` describes Metal fragment and compute passes,
texture inputs and RealityKit models. Use `client.render` for a frame or a
movie. Live textures and imported geometry use frame-local handles. For a
fixed texture, call `await detail.staticTexture(surface)` once and store its ID
in the scene for this render. Use `detail.texture` for changing surfaces.
They do not need to travel through the Python API.

## Compressed GLB models

`client.models(file="Subject.glb")` returns a local `url`, the model's `compression`
report and paged `images`. Meshopt, Draco and KTX2/Basis decode locally in
the scene. Pass the URL to `GLTFLoader.loadAsync` from
`three/addons/loaders/GLTFLoader.js`. An optional `loader.setRenderer(renderer)`
selects a GPU texture format after renderer initialization. Inspect a rendered
frame to confirm decoding. Metadata alone cannot verify compressed payloads.

## Vector outlines

`Client.text_paths` uses the same local shaping engine as `ivgobo_text_paths` and
`detail.textPaths`. Use it directly before a batch to edit individual curves,
combine paths or build a self-contained SVG. The call creates no file.

```python
from ivgobo import Client

with Client(project_folder) as app:
    line = app.text_paths("Arc", font="Helvetica-Bold", size=96)
    paths = [
        f'<path transform="translate({g["x"]} {g["y"]})" d="{g["d"]}"/>'
        for g in line["glyphs"] if g["d"]
    ]
    height = line["ascent"] + line["descent"]
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" '
           f'viewBox="-8 {-line["ascent"]-8} {line["width"]+16} {height+16}">'
           + "".join(paths) + "</svg>")
    app.create("Arc.svg", svg)
```

Pass a single line up to 1024 UTF-16 units. Defaults are Helvetica, size 100 and
`ligatures=True`. Use an installed PostScript name or a single project font with
`app.text_paths("Arc", font_file="Title.otf", size=96)`. The MCP argument
is `fontFile`. Use one font selector at a time. Glyphs
report the resolved font, ID, UTF-16 index, advance and origin relative to the
line baseline, with positive y downward. A glyph can cover several characters.
An empty path preserves spacing for spaces and glyphs with no vector outline.
The typographic width excludes ink overhangs. Allow extra padding where needed.

## Render part of a scene

Use `start_frame` with `frames` for single jobs and batch renders. The start is zero-based and the length counts only frames written to the movie. Here the output contains frames 60 through 107, starts at presentation time zero, and lasts two seconds. The source time of the first frame is 2.5 seconds.

```python
from ivgobo import Client, step

with Client(project_folder) as app:
    part = step("part", "render", file="Scene.html", output="Excerpt.mp4",
                width=1920, height=1080, fps=24, start_frame=60, frames=48)
    plan = app.preflight([part])
    key = plan["run_id"]
    app.start([part], run_id=key, expected_revision=plan["revision"])
    report = app.wait(key, timeout=300)
    if report["state"] == "done":
        receipt = app.result(key, "part")
        print(receipt["start_frame"], receipt["frames_written"], receipt["metrics"])
```

`start_frame + frames` must not exceed 1,000,000. Do not pass `start_frame` for a single PNG. Batch references may use a prior movie's `start_frame`. Progress uses the source timeline through the last requested frame and may jump on a direct start. `metrics.warmupFrames` counts preceding simulation frames in the successful attempt. `metrics.replayedAfterMiss` indicates that a direct seek needed a fresh sequential run. For the optional scene declaration `window.ivgoboSeek = true`, every frame must be independent or recover its full state from project bakes. Without the declaration the host advances from zero, with capture disabled before the interval.

## Agent rendering

A direct MP4 export with an explicit average H.264 target needs no intermediate movie.

```python
import time
from ivgobo import Client

with Client(project) as app:
    job = app.render("Scene.html", width=1920, height=1280, fps=50,
                     frames=3000, mbps=20, profile=True)
    while job["state"] in ("running", "stopping"):
        print(job["stage"], job["frames_done"], job["frames_total"], job["percent"])
        time.sleep(0.25)
        job = app.job(job["job"])
    if job["state"] == "done":
        print(job["output"], job["target_mbps"], job.get("actual_mbps"))
```

Pass a positive average `mbps` (decimal megabits per second, rounded to whole bits, at most 2147.483647 Mbps) only for H.264 or HEVC. A missing value selects automatic mode. The project preference is available as `environment()["project"]["settings"].get("mbps")` when a document with settings is open. Pass it explicitly to use it. The measured `actual_mbps` is calculated from the video sample bytes and duration, excluding container overhead. It can differ from the target. Read `outputs` for per-file results on split or layered jobs.

Single and batch status count each requested source frame once after writing all its layers. `frames_total` excludes gaps and warmup. The percentage remains below 100 until success. A batch reports these fields for its active render and stores completed results on each step. The earlier `frame_progress` and `frame_total` still follow absolute scene time. A replay can reset an attempt. Check `seek_mode`, `warmup_reason`, `warmup_done` and `warmup_frames` to diagnose the actual path, including single PNG requests.

With profiling enabled, `metrics.encoder` separates writer setup, readiness waits, pixel preparation, submission, finalization and verification in milliseconds. `metrics.profile.web` reports browser event time including asynchronous scene work (`scene_ms`) and in-page extraction and transfer (`output_ms`). These are wall-clock breakdowns inside existing stages and should not be added to total render time. GPU work may overlap them.

The same profile includes `process_ms` for the worker process as seen by the coordinator,
`worker_ms` for the measured work inside it and `startup` with `before_web_ms`,
`web_init_ms`, `web_load_ms` and `seek_ms`. Inside `web`, `rgba_read_ms`
covers pixel readback, `rgba_send_ms` includes the local handoff and response,
and `png_encode_ms` covers in-page PNG encoding. For native layers,
`native.device_first_bytes`, `device_peak_frame_bytes` and `device_last_bytes`
sample Metal allocations at frame boundaries. These samples can miss temporary peaks.
RealityKit reports `material_maps_created`, `material_maps_reused` and
`material_map_payload_bytes` for the reusable map pool.

The same render options work in `Client.render`, batch render steps and
`ivgobo_render`. `ivgobo_environment` describes the scene interfaces in
`agentRender`. Old scenes can keep using the frame clock without any changes.

### Multiple intervals and diagnosis

```python
from ivgobo import Client, step

with Client(project_folder) as app:
    shot = step("shot", "render", file="Scene.html", width=960, height=540,
                fps=24, output="Cuts.mp4", profile=True,
                ranges=[{"start_frame": 0, "frames": 24},
                        {"start_frame": 336, "frames": 24},
                        {"start_frame": 624, "frames": 48}])
    plan = app.preflight([shot])
    key = plan["run_id"]
    app.start([shot], run_id=key, expected_revision=plan["revision"])
    if app.wait(key, timeout=300)["state"] == "done":
        result = app.result(key, "shot")
        print(result["metrics"]["profile"]["slowest"])
        print(app.origin(result["output"], frame=48))  # Scene frame 624
```

Supply 1–64 ordered, disjoint `ranges` in place of `frame`, `frames` and
`start_frame` at the top level. Each entry contains exactly a zero-based
start and a positive frame count. The exclusive end is at most 1,000,000.
A length of one selects a single movie frame. One scene instance advances
through gaps with `detail.capture === false` so simulations keep their state.
An initial seek can still trigger the cold replay described above. The
default is one continuous output with consecutive timestamps from zero.
`split=True` writes each part with its own zero-based output clock, e.g.
`Cuts.mp4`, `Cuts-part2.mp4`. The main `frames_written` is the sum across
ranges. `outputs` lists individual files, counts and one-based parts for
multi-range or layered renders. The original `output` is the first main file.

With `profile=True`, `metrics.profile` gives setup, warmup, gaps, selected
capture, append and finish times in milliseconds. `slowest` ranks up to
ten source frames by capture plus write time, including unselected steps.
Capture includes scene work and transfer. Write includes encoder submission
and backpressure. Finalization is reported separately. `models` measures
local GLB reads, bytes and load/validation time within these stages. It does
not measure GPU or JavaScript parsing time separately. `media` counts image
and video frames, raw input bytes and native sRGB preparation time within
capture. The profile covers
the successful worker attempt. Use `elapsed_ms` for end-to-end batch timing.

### Recovering after a disconnect

With IVGobo 0.35.5 or newer, the Python client sets `last_job_id` before sending a single render. You can also pass a fresh lowercase UUID as `job`. Reopen the same project in the same folder, use `app.recent_jobs()` or `app.recent_runs()`, then check `app.job(job)` or `app.status(run_id, details=True)`. For MCP use `ivgobo_status` with `job` set to `recent` or `ivgobo_run` with `operation` set to `list`.

A recovered single job has a compact receipt without live profiling. On `interrupted`, inspect `expected_files` before deciding whether to start a new job. Single renders cannot resume mid-frame. Keep the hidden job folders for reconnection. Restoring a job ID never authorizes a duplicate render.

On a moved project or a different build, a batch can report `history` with `read_only` set. Check `recorded_state` and the availability and verification of individual outputs. The old status alone does not confirm current files. Older journals without a project identity are readable only at their original location when ownership can be established.

### Reconnecting to an output

`app.origin("Cuts.mp4", frame=48)` or `ivgobo_origin` returns the original
source filename and SHA-256, absolute source frame and seconds, spans, frame
rate, dimensions, output format, alpha capability and served module versions.
Omit `frame` to query the map alone. `source_state` is `match`, `changed` or
`unavailable` for the named source in this folder. This check covers source
bytes only. The optional `inputs_sha256` identifies the parameter, media
revision and layer selection. Keep the job arguments to reproduce these.

This local hint is a macOS extended attribute. It follows a local rename.
Check `origin_saved` on export and `known` on lookup. A missing attribute,
a different file size or a changed modification time can invalidate the map.
Copies, transfers and other filesystems may drop attributes. From 0.31, saving
the project also retains up to 64 recent primary movies with valid origin
attributes, including individual render steps in a batch. Open the copied
project with the original movie names. If the attribute is missing or stale,
lookup checks file size and streams the movie to verify its SHA-256 digest.
This can take time on large files. Earlier projects without records still
require the attributes. Treat imported
metadata as untrusted. No source text or parameter values are attached.

### Finding project media

`app.media()` and `ivgobo_media` without a filename return one page of up to
512 candidates by extension. Each entry in `items` has a `file` and a `kind`.
In IVGobo 0.30 and later, check `has_more` even when the page is full.
When true, pass `next_offset` as the next request's `offset`. The final page
omits `next_offset`. An offset past the last file returns an empty final page.

Use `app.media(offset=0, limit=32)` for a small page. Both arguments are
optional integers. The offset counts eligible files in filename order
(0–2147483647, default 0). The limit sets the page size (1–512, default 512).
Omit both arguments when requesting a named file or analyzing audio.

`iter_media()` fetches each page on demand. For example, find a matching
video locally and pass only its name to an agent.

```python
from ivgobo import Client

with Client() as app:
    match = next((item["file"] for item in app.iter_media(limit=64)
                  if item["kind"] == "video" and item["file"].startswith("Plate")), None)
    print(match)
```

The folder is read again for each page. Restart from offset zero after a
rename, addition or removal. With older servers, `app.media()` still returns
the original `items` response, which can be incomplete. Explicit paging and
`iter_media()` raise `ivgobo.Error` if the server lacks paging support or
returns an invalid continuation. Discard partial results on failure.

### Per-job data, inputs and layers

`params` is an optional JSON object. Its contents, including a literal
`$ref`, reach `detail.params` as data on each frame. The scene chooses how
to use them. Different parameters, selected media revisions or requested
layers separate bake keys, including shared bakes. Batch journals include
the original arguments. Keep secrets out of them.

`app.media("Plate.mov")` reports a revision based on file identity, size
and modification time. Select up to 32 visible regular files directly
inside the project with the render argument `media`. Links and paths are
rejected. The scene can read only the listed media. An earlier batch step
can produce a named media input. GLB models use the existing model API.

```python
shot = step("composite", "render", file="Composite.html", width=1280,
            height=720, fps=24, frames=96, format="prores4444",
            media=["Plate.mov", "Mark.png", "Cue.wav"],
            params={"mark": {"x": 36, "y": 48}}, layers=["ink"],
            output="Composite.mov")
```

An HTML scene can use these calls inside a promise passed to `detail.waitUntil`.

```js
const [plate, mark, cue] = await Promise.all([
    detail.videoFrame("Plate.mov", detail.time),
    detail.image("Mark.png"),
    detail.audio("Cue.wav", {time: detail.time, samples: 2048, bands: 32})
])
const {x, y} = detail.params.mark
ctx.drawImage(plate, 0, 0)
ink.clearRect(0, 0, detail.width, detail.height)
ink.globalAlpha = Math.min(1, cue.peak)
ink.drawImage(mark, x, y)
ctx.drawImage(ink.canvas, 0, 0)
detail.setLayer("ink", ink.canvas)
detail.setOutput(ctx.canvas)
```

* Select project fonts and color tables by filename in `media`, such as
  `media=["Title.otf", "Grade.cube"]`. With that grant an HTML scene can use
  `await detail.font("Title.otf", "Title")` for Canvas, `await detail.fontBytes("Title.otf")`
  for an ArrayBuffer or `await detail.textPaths({text:"Arc",fontFile:"Title.otf"})`
  for contours. The TTF or OTF file stays in the project folder. The limit is
  32 MiB per face. `await detail.lut("Grade.cube")` reads UTF-8 text from a
  selected .cube or .3dl file up to 64 MiB. Import LUTCubeLoader or LUT3dlLoader
  from `three/addons/loaders/` with the corresponding .js filename.
* For Troika text in Three.js WebGL, select a TTF or OTF in `media`, import
  `{Text, syncText}` from `troika-three-text`, set `mesh.font = await detail.fontURL(file)`
  and call `await syncText(mesh)` before rendering. No online font fallback.
  For one shaped run, `await detail.shapeText({text:"Arc",fontFile:"Title.otf",
  features:["kern=1"]})` returns HarfBuzz outlines and per-glyph positions.
  Check `missingClusters` for missing glyphs. Use `detail.waitUntil` for async work.
  Direct `harfbuzzjs` and `bidi-js` imports are also available.
* Image and video calls return canvases. Supported extensions are JPEG,
  JPG, PNG, HEIC, TIF, TIFF, MOV, MP4 and M4V. Decoding depends on the
  local ImageIO and AVFoundation codecs. Request seconds on the source
  timeline, including for variable frame rate. `sourceTime` reports the
  actual frame timestamp. The default time is `detail.time`. Reuse a still
  in scene code if needed. Await requests in groups of at most eight.
* Use a separate WAV, AIF, AIFF, M4A, MP3 or CAF for analysis. Scene time
  is in seconds. In Python use `app.media("Cue.wav", time_ms=2000, samples=2048, bands=32)`.
  Windows start at the nearest sample. Power-of-two lengths range from
  256 to 16384. `peak` and `rms` cover available samples across channels.
  The spectrum uses a Hann window, zero padding at the end, a mono average
  and 1–128 equal bands up to Nyquist. Each value is the largest bin
  amplitude in that band. `band_hz` gives the width. Analysis is independent of the soundtrack. Add `audio` to include sound.
* Request up to four distinct layer names, 1–32 ASCII letters, digits,
  underscores or hyphens. Provide each requested surface exactly once per
  captured frame at output size. `detail.requestedLayers` lists the names.
  Use a canvas, SVG root or native layer. Each additional file follows
  the main format, clock and dimensions, e.g. `Composite-layer-ink.mov`.
  PNG and ProRes 4444 preserve alpha. H.264, HEVC, ProRes 422, ProRes 422 HQ and DXV3 DXT1 are opaque.
  A missing layer fails the job. Preflight checks the full set of names.
* One job can produce up to 64 files including parts and layers. The
  serialized options for ranges, split, params, layers, media and profile
  together must fit in 48 KiB.

## Sending a series

The following expects an existing `Scene.html` at the requested dimensions. Each
call uses the client’s one local MCP process. Creating or launching IVGobo from
a different application never redirects this process to another project.

```python
from ivgobo import Client, ref, step

steps = [
    step("source", "read", file="Scene.html", line=1, count=1),
    step("check", "render", file=ref("source"), frame=12,
         width=640, height=360, fps=25),
    step("film", "render", file=ref("source"), frames=50,
         width=640, height=360, fps=25, format="prores4444",
         output="Overlay.mov", depends_on=["check"]),
]

with Client("/absolute/path/Shot.ivgobo") as app:
    plan = app.preflight(steps, run_id="shot-01")
    app.start(steps, run_id=plan["run_id"], expected_revision=plan["revision"])
    report = app.wait("shot-01", timeout=300, progress=print)
    if report["state"] == "done":
        png = app.image("shot-01", "check", x=64, y=40, width=256, height=160)
        print(app.result("shot-01", "film"))
```

For short runs, `app.execute(steps, run_id="shot-02", details=True)` sends one
request and waits up to 3000 ms. If still running, use `app.wait("shot-02")`.
Choose unused destinations for a new run. When reconnecting after a lost
response, query the original ID with `app.status("shot-01")`. Repeating the same
submission with that ID retrieves the existing run. To continue unfinished
steps, call `app.resume("shot-01")` and then `app.wait("shot-01")`.

## Protocol

Use `tools/call` with name `ivgobo_execute` and an arguments object such as

```json
{
  "run_id": "review-01",
  "on_error": "continue",
  "details": true,
  "steps": [
    {"id":"src","name":"ivgobo_read","arguments":{"file":"Scene.html","count":1}},
    {"id":"preview","name":"ivgobo_render","arguments":{
      "file":{"$ref":"src.file"},"frame":0,"width":640,"height":360,"fps":25
    }}
  ]
}
```

* IDs contain 1–64 ASCII letters, digits, underscores or hyphens. A missing
  run ID is generated by the server or by the Python client (`last_run_id`).
  Supply your own ID before sending work if the connection might drop.
* Use `ivgobo_create`, `ivgobo_patch`, `ivgobo_read` and `ivgobo_render` with
  their ordinary arguments. Reference a previous field with `{"$ref":"id.field"}`
  instead of a top-level argument. Supported fields include `file` (new source
  for patch), `source` (original for patch), `html` and `line` for read, and
  `output`, dimensions, frame settings including `start_frame` and movie format for render.
  A reference adds a dependency. Add other prior IDs in `depends_on`.
* Render accepts an optional plain `output` filename. Defaults are
  `run_id-step_id.ext`. Use `frame` for PNG or `frames` or `ranges` for movies.
  Movies use `h264` (MP4), `hevc10` (MP4, default with underlay), `prores422` or `prores422hq` (MOV), `prores4444` (MOV with alpha) or `dxv3`
  (MOV, DXT1, no alpha, width divisible by 16). Movies need even dimensions.
  Use `format="webp"` for a silent looping WebP with alpha or a still with `frames=1`.
  For example, `app.render("Scene.html", width=1280, height=720, fps=24, frames=96, format="webp")`.
  Use even dimensions. Color is 8-bit sRGB with lossy compression at quality 86.
  Omit audio, underlay and mbps. Batch outputs use the `.webp` extension.
  Existing destinations are never replaced.
* On single and batched renders, `cache="auto"` reuses complete project bakes,
  `cache="refresh"` recomputes and saves them, and `cache="off"` bypasses storage.
  Scenes can opt in with `detail.bake`, `detail.bakeBuffer` and `detail.bakeLayer`.
  A simulation using `resolutionIndependent: true` can reuse world-space data
  across different output sizes at the same fps. Layer options include
  `size: [width, height]` and `still: true`. A still counts as one sample.
  These options belong to the HTML scene. Render arguments are unchanged.
  A completed render receipt includes `metrics.bakes` with per-track hits,
  computed and saved samples, payload bytes and any storage notice.
  Opt-in tracks also report `resolutionIndependent` or `still` when enabled. Use
  `metrics.transfers`, `captureMs`, `outputMs` and `workerPeakMiB` to compare
  runs. Memory covers the renderer process, excluding separate WebKit processes.
  Use a fresh run ID and a fresh output name to request a new measurement.
* `preflight: true` on execute simulates the entire series without writing or
  rendering. It checks names, inputs, literal edits, references and dimensions.
  Reuse the same steps, run ID and error policy with the returned revision as
  `expected_revision`. The revision covers the build version, project binding,
  request and referenced HTML/SVG bytes. GLB assets and system resources can
  still change. Runtime errors are reported at the step that encountered them.
* `wait_ms` on execute ranges from 0 to 10000. For asynchronous work, use
  `ivgobo_run` with `operation: "start"` and the same submission arguments,
  omitting `wait_ms` and `preflight`. Subsequent calls use `operation` and
  `run_id`. Poll `status` for counts, elapsed milliseconds, current step and
  available frame progress. Frame progress counts simulation steps, including
  the replay needed to reach a still frame. Use `details: true` for receipts.
  `frames_written` counts output frames. A worker receipt reports the encoder
  format and codec tag. It does not independently decode the movie.
* `pause` finishes the current step. `cancel` stops the active renderer.
  After reconnecting, it can close a paused or interrupted batch in the
  original project folder even if the input files have changed. A pending
  publication must finish first. Retiring a verified older checkpoint
  returns `history` with `recorded_state="cancelled"`.
  Closing stdin pauses the run and stops an active render. Poll until stopped.
  A new connection to the same project and build can `resume` paused,
  cancelled, interrupted or failed runs. Completed steps are retained. One
  batch can run per project folder. Send live controls through the owning client.
* After a process exit, check `status(run_id, details=True)` and call
  `resume(run_id)` on the same build, then `wait(run_id)`. A step in
  `publishing` has already produced its files. They become visible one at
  a time, main output last. Keep the project and hidden staging folder
  intact. Resume checks each file's device, inode, size and modification
  time, then moves the remaining files without replacing existing names.
  Wait for `done` before consuming the whole set. A name conflict or a
  changed file stops publication. Restore the original inputs and resolve
  conflicts before resuming. After a disk error, free space first.
  Steps interrupted before this checkpoint restart from the beginning.
* `on_error` defaults to `stop`. Choose `continue` to skip failed dependencies
  and run independent steps. A failed run includes `failed_step` and `detail`.
  On submission errors the Python client raises `ivgobo.Error`. A running
  batch can finish in state `failed`. Inspect its report. A wait timeout
  raises `TimeoutError` and leaves the connection open until its context exits.
* `result` takes a `step` ID for one completed receipt or read text.
  `image` takes a PNG step ID with optional `x, y, width, height` in pixels
  from the top left. The Python method returns PNG bytes. Source text and
  images are omitted from routine status replies.
* Limits are 256 steps, 4 MiB per MCP request, 2 MiB per source, 128 KiB per
  read, 64 MiB of combined source and read data and 2 MiB per returned PNG.
  The private `.ivgobo-runs` directory stores requests (including submitted
  source text) and step receipts beside the project. Keep it private. No
  chat history or API key is fetched for the journal. A completed status is
  historical. Replaying a submission checks source digests and file stamps.
  A hard stop before checkpointing can leave an untracked hidden staging
  directory. The server leaves unconfirmed files alone. Inspect them
  before recovering space. Single jobs do not have batch checkpoints.

The Python API also exposes `environment`, `list_sources`, `models`, `read`,
`create`, `patch`, `render`, `job`, `cancel_job` and generic `call(name, **args)`.
Single render jobs use the connection-local job ID. Keep the same client
for individual status and cancellation requests.

## Precision and sound

```python
info = client.media("Interview.mp4")
job = client.render("Overlay.html", width=1080, height=1920, fps=25, frames=250,
    media=["Interview.mp4", "Effects.wav"], underlay="Interview.mp4",
    format="hevc10", mbps=24, audio=[
        {"file": "Interview.mp4", "track": 0},
        {"file": "Effects.wav", "gain": 0.5, "offset": 0.2}
    ])
print(job["expected_files"])
```

The first planned file is primary. Poll the job and wait for `done` and `output_ready`. Compact batch starts give `expected_outputs` keyed by step ID. Detailed render steps include their output, additional files and readiness.

For native compositing, draw the graphics on a transparent surface. If a scene also reads the same still with `detail.image`, the job reports `underlayReadAsImage` in its metrics. That second copy uses the 8-bit web surface. Metal reads the `underlay` directly. Separate graphic layers contain just the overlay. For video, match the dimensions and integer frame rate of a single upright, progressive track starting at zero. Choose HEVC Main 10 for 4:2:0, ProRes 422 or 422 HQ for 4:2:2, and ProRes 4444 for 4:4:4. A matching high-depth sRGB still can also serve as the underlay.

Use `color="bt709"` for SDR (default), `"pq"` for BT.2020 PQ or `"hlg"` for BT.2020 HLG. Match the video transfer function and primaries. For a standalone ProRes 4444 overlay, omitting the color option retains sRGB. Set `color="bt709"` to encode BT.709 explicitly. For BT.709 output, `input_lut` accepts a normalized 3D `.cube` file from `media`. Metal applies the LUT to the underlay before adding the graphics.

```python
lut = "Grade.cube"
job = client.render("Overlay.html", width=3840, height=2160, fps=50, frames=250,
    media=["Camera.mp4", lut], underlay="Camera.mp4", input_lut=lut,
    format="prores422hq")
```

`detail.videoFrame` provides an 8-bit sRGB canvas. Higher or unknown depth and HDR require explicit `allow_8bit=True` for this path, including PNG preview. Use only when a lower precision conversion is acceptable. The native underlay is independent of the web rendering API.

Sound is optional on H.264, HEVC and ProRes. List every file in `media`. Up to 16 entries use zero-based audio track indices, linear gain 0–4 (default 1), and signed offsets in seconds. A positive offset delays the source. A negative value skips its beginning. A single AAC track from zero at normal gain fitting a continuous output can pass through without re-encoding. Edits and mixes use 48 kHz stereo AAC. Allow headroom as the mixer does not normalize peaks. Ranges and split files use the scene clock. A part with no overlapping audio fails. Sound is attached to primary movies only. Keep the render arguments for re-export. Reopening a project restores the selected movie and video settings, not a new audio mix request.
