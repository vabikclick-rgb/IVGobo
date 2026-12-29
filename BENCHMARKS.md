# IVGobo 1.0.0 · Selected benchmarks

On a MacBook Air M2 with 8 GB of memory, IVGobo exported ten seconds of 4K Metal animation in 6.00 seconds. We ran the seven tests in this table with the app window open.

| Project and technology | Resolution | Playback | Format | Export time | Render fps |
| --- | ---: | ---: | ---: | ---: | ---: |
| Vertical map and charts · Canvas 2D, SVG, Anime.js | 1080 × 1920 | 10 s at 30 fps | H.264 | 3.42 s | 87.7 |
| Watch close-up · Three.js, WebGL 2 | 1920 × 1080 | 10 s at 30 fps | H.264 | 7.74 s | 38.7 |
| Reflections on folded metal · Apple Metal | 3840 × 2160 | 10 s at 30 fps | H.264 | 6.00 s | 50.0 |
| Gallery fly-through with depth of field · Three.js, Metal | 1920 × 1080 | 10 s at 30 fps | H.264 | 7.99 s | 37.5 |
| Map banner with a moving marker · Canvas 2D, SVG, Anime.js | 780 × 488 | 5 s at 24 fps | WebP | 0.98 s | 122.7 |
| Vertical video with six animated titles · Canvas 2D | 1080 × 1920 | 79.92 s at 25 fps | H.264 · 8-bit | 82.45 s | 24.2 |
| Vertical video with six animated titles · Metal | 1080 × 1920 | 79.92 s at 25 fps | HEVC Main 10 · 10-bit | 23.03 s | 86.8 |

Each time is the median of three exports, measured from the MCP request to the finished file.

## Ten seconds of animation

Each silent H.264 clip contains 300 frames at 1920 × 1080 and 30 fps. We set the target bitrate to 20 Mb/s.

| Workload | Time (s) | Range (s) | Render fps | ms/frame | MB | Worker RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Map and charts · Canvas 2D, SVG, Anime.js | 3.28 | 3.06–3.38 | 91.5 | 10.93 | 10.44 | 385 |
| Animated glyph outlines · project font | 3.29 | 3.24–3.49 | 91.1 | 10.98 | 25.14 | 387 |
| City skyline · PixiJS, 5,000 sprites | 6.78 | 6.54–7.03 | 44.2 | 22.61 | 25.06 | 361 |
| Watch · Three.js, WebGL 2 | 7.74 | 7.70–8.24 | 38.7 | 25.82 | 25.07 | 367 |
| 10,000 live particles · three.quarks | 12.70 | 12.25–13.10 | 23.6 | 42.32 | 17.11 | 358 |
| 112 falling dominoes · Rapier 3D | 6.80 | 6.77–6.85 | 44.1 | 22.66 | 24.95 | 364 |
| Metallic folds · Metal | 2.15 | 2.05–2.15 | 139.8 | 7.15 | 25.13 | 143 |
| Gallery fly-through · Three.js, Metal | 7.99 | 7.97–8.00 | 37.5 | 26.65 | 25.17 | 158 |

## Animated titles on a vertical video

We added six animated titles to a 79.92-second vertical video encoded in 10-bit H.264. We exported all 1,998 frames at 1080 × 1920 and 25 fps with stereo AAC and a target video bitrate of 20 Mb/s.

| Export | Compositing | Time (s) | Range (s) | Render fps | MB |
| --- | ---: | ---: | ---: | ---: | ---: |
| H.264 · 8-bit | Canvas 2D | 82.45 | 81.41–82.79 | 24.2 | 201.13 |
| HEVC Main 10 · 10-bit | Metal | 23.03 | 22.66–23.09 | 86.8 | 201.28 |

On this clip, the HEVC Main 10 export with Metal ran 3.58× as fast as the H.264 export with Canvas 2D.

## Resolution and frame rate

All clips run for ten seconds. The H.264 target is 20 Mb/s for 1080p and 1440p, and 50 Mb/s for 2160p.

| Workload | Time (s) | Range (s) | Render fps | ms/frame | MB | Worker RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Map · 1920 × 1080 · 30 fps | 3.28 | 3.06–3.38 | 91.5 | 10.93 | 10.44 | 385 |
| Map · 2560 × 1440 · 30 fps | 5.22 | 5.13–5.84 | 57.5 | 17.39 | 12.01 | 586 |
| Map · 3840 × 2160 · 30 fps | 10.74 | 10.64–10.97 | 27.9 | 35.80 | 26.29 | 783 |
| Map · 1920 × 1080 · 60 fps | 6.74 | 6.35–6.97 | 89.0 | 11.24 | 16.53 | 385 |
| Map · 1080 × 1920 · 30 fps | 3.42 | 3.30–3.42 | 87.7 | 11.40 | 10.06 | 386 |
| Watch · 1920 × 1080 · 30 fps | 7.74 | 7.70–8.24 | 38.7 | 25.82 | 25.07 | 367 |
| Watch · 2560 × 1440 · 30 fps | 11.40 | 11.36–11.61 | 26.3 | 37.99 | 25.10 | 517 |
| Watch · 3840 × 2160 · 30 fps | 20.30 | 19.98–20.33 | 14.8 | 67.68 | 62.74 | 322 |
| Metal surface · 1920 × 1080 · 30 fps | 2.15 | 2.05–2.15 | 139.8 | 7.15 | 25.13 | 143 |
| Metal surface · 2560 × 1440 · 30 fps | 3.13 | 3.11–3.15 | 95.7 | 10.45 | 25.08 | 172 |
| Metal surface · 3840 × 2160 · 30 fps | 6.00 | 5.997–6.003 | 50.0 | 19.99 | 61.58 | 291 |

## WebGL 2 and WebGPU

Both renderers used the same 70,848-triangle watch, materials and camera for 300 frames at 1080p30. Lighting used a 1024 × 512 environment map and a 2048 × 2048 shadow map, with 4× MSAA.

| Workload | Time (s) | Range (s) | Render fps | ms/frame | MB | Worker RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Watch · WebGL 2 | 7.74 | 7.70–8.24 | 38.7 | 25.82 | 25.07 | 367 |
| Watch · WebGPU | 7.28 | 6.62–8.38 | 41.2 | 24.27 | 25.13 | 365 |

## Sprites and particles

We varied the sprite count over a city skyline and the number of live particles in a separate 3D scene. Both clips run for ten seconds at 1080p30.

| Workload | Time (s) | Range (s) | Render fps | ms/frame | MB | Worker RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PixiJS · 1,000 sprites | 6.07 | 5.81–6.13 | 49.4 | 20.23 | 22.54 | 385 |
| PixiJS · 5,000 sprites | 6.78 | 6.54–7.03 | 44.2 | 22.61 | 25.06 | 361 |
| PixiJS · 20,000 sprites | 8.18 | 7.99–8.28 | 36.7 | 27.27 | 25.22 | 358 |
| three.quarks · 1,000 particles | 6.25 | 6.24–6.34 | 48.0 | 20.82 | 25.10 | 385 |
| three.quarks · 10,000 particles | 12.70 | 12.25–13.10 | 23.6 | 42.32 | 17.11 | 358 |

## Exporting the same animation in four formats

The same route animation runs for five seconds at 30 fps. H.264 and HEVC share a target bitrate at each resolution.

| Format | Resolution | Target Mb/s | Time (s) | Range (s) | Render fps | MB | Track tag |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| H.264 | 1920 × 1080 | 20 | 1.82 | 1.82–3.57 | 82.6 | 4.34 | avc1 |
| HEVC Main 10 | 1920 × 1080 | 20 | 2.25 | 2.23–2.67 | 66.5 | 3.38 | hvc1 |
| ProRes 4444 | 1920 × 1080 | — | 2.41 | 2.25–2.45 | 62.3 | 280.79 | ap4h |
| DXV3 | 1920 × 1080 | — | 7.59 | 7.44–7.62 | 19.8 | 156.67 | DXD3 |
| H.264 | 3840 × 2160 | 50 | 5.93 | 5.58–6.19 | 25.3 | 10.65 | avc1 |
| HEVC Main 10 | 3840 × 2160 | 50 | 6.09 | 5.96–7.24 | 24.6 | 5.31 | hvc1 |
| ProRes 4444 | 3840 × 2160 | — | 6.93 | 6.57–11.53 | 21.6 | 1,107.02 | ap4h |

## Animated WebP for websites

Each loop runs for five seconds at 24 fps. We animated a marker on a fixed map, then added camera pans, rotation and zoom.

| Motion | Resolution | Time (s) | Range (s) | Render fps | MB | Partial updates |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Marker only | 780 × 488 | 0.98 | 0.92–1.02 | 122.7 | 0.19 | 119 / 120 |
| Marker only | 1280 × 720 | 1.42 | 1.41–1.92 | 84.4 | 0.30 | 119 / 120 |
| Moving map | 780 × 488 | 4.66 | 4.58–4.83 | 25.8 | 6.16 | 68 / 120 |

## Transparent lettering

All three formats preserved the translucent edges of the lettering. We checked frame 15 in PNG and ProRes, and all 120 frames in WebP.

| Format | Resolution | Frames | Time (s) | Range (s) | MB | Partial alpha |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PNG | 1920 × 1080 | 1 | 0.76 | 0.67–1.02 | 1.51 | Yes |
| ProRes 4444 | 1920 × 1080 | 150 | 2.95 | 2.84–3.06 | 356.22 | Yes |
| WebP | 780 × 488 | 120 | 8.85 | 8.63–9.80 | 13.28 | Yes |

## 10-bit gradient and sync test

Metal composited graphics over a 10-bit BT.709 gradient at 1920 × 1080. The source gradient spans 877 luma levels. We checked the first decoded frame and compared audio peaks with flashes at frames 10 and 35.

| Output | Playback | Time (s) | Range (s) | Luma codes | Mean absolute luma difference (codes) | Flash-to-audio timing (ms) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| HEVC Main 10 · SDR 4:2:0 | 2 s at 25 fps | 1.25 | 1.17–1.50 | 875 / 877 | 0.0023 | 0.0 / 0.0 |

## Transferring textures to Metal

The metal surface uses three fixed 512 × 512 textures. The gallery sends fresh color and depth textures at 1920 × 1080 for every frame. Each clip uses two Metal passes per frame for 300 frames at 1080p30.

| Textures | Time (s) | Range (s) | Uploads | Uploaded MB | Metal passes | Worker RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Static surface maps | 2.01 | 1.96–2.09 | 3 | 3.15 | 600 | 151 |
| Same maps uploaded per frame | 2.40 | 2.31–2.46 | 900 | 943.72 | 600 | 129 |
| Live gallery color and depth | 7.99 | 7.97–8.00 | 600 | 4,976.64 | 600 | 158 |

Keeping the textures on the GPU cut uploads from 900 to 3 and export time from 2.40 to 2.01 seconds. All 300 decoded frames matched across both modes and all three runs.

### Texture transfer times

We profiled each scene once to count uploads and time transfers. Web scene time includes reading and sending textures.

| Scene | Web scene (s) | Read (s) | Send (s) | Write (s) | Worker elapsed (s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Static maps | 0.12 | 0.00 | 0.07 | 0.00 | 2.00 |
| Per-frame upload | 0.76 | 0.00 | 0.71 | 0.15 | 2.24 |
| Camera and depth | 5.77 | 2.71 | 2.77 | 0.86 | 8.21 |

## Requesting a frame or a two-second excerpt

We requested three individual PNGs and the last two seconds of each 1080p30 animation (frames 240–299) with the bake cache off.

| Scene | Frame 0 (s) | Frame 150 (s) | Frame 270 (s) | Last 2 s | Full 10 s | Seek mode |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Map | 0.51 | 0.51 | 0.51 | 1.08 | 3.28 | direct |
| Domino | 0.58 | 1.24 | 1.58 | 2.82 | 6.80 | replay |

Loading the 4.28 MB watch model and rendering its first frame took 0.58 s. Frames 150 and 270 took 1.16 s and 1.58 s respectively.

We compared the same frames at 160 × 90. The table shows mean absolute RGB differences on a 0–255 scale, including the largest frame average in each excerpt.

| Scene | PNG 0 | PNG 150 | PNG 270 | Excerpt mean | Excerpt max |
| --- | ---: | ---: | ---: | ---: | ---: |
| Map | 2.7722 | 3.0668 | 3.1724 | 0.3032 | 0.5874 |
| Domino | 3.3132 | 3.6884 | 3.0142 | 0.2311 | 0.3995 |

## Reusing saved simulation and layer data

We changed the color of 112 dominoes and edited a title. IVGobo reused the saved motion for the dominoes and the background layer for the title. Each export covers ten seconds at 1080p30.

| Change | First bake (s) | Edit from scratch (s) | Edit with cache (s) | Cached range (s) | Decoded frames match |
| --- | ---: | ---: | ---: | ---: | ---: |
| Domino color | 6.64 | 7.04 | 5.90 | 5.78–5.92 | Yes |
| Title text | 3.87 | 4.06 | 3.13 | 3.07–3.16 | Yes |

The final two seconds of the recolored domino scene took 1.76 s with cached motion.

## Single commands and batches over MCP

One MCP connection handled each set in sequence. The PNGs show every third map frame at 320 × 180. Each title shows a different name for one second at 640 × 360 and 30 fps. Call counts include status checks.

| Work | MCP | First (s) | All (s) | Calls | Sent kB | Received kB | Files/min |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 10 PNGs | single | 0.42 | 4.28 | 61 | 9.36 | 35.13 | 140.08 |
| 10 PNGs | batch | 0.52 | 4.79 | 58 | 11.72 | 32.71 | 125.39 |
| 100 PNGs | single | 0.40 | 41.32 | 614 | 95.56 | 354.25 | 145.20 |
| 100 PNGs | batch | 0.49 | 42.33 | 528 | 108.96 | 308.99 | 141.74 |
| 10 titles | single | 0.58 | 6.14 | 84 | 13.68 | 55.02 | 97.78 |
| 10 titles | batch | 0.68 | 6.38 | 78 | 16.20 | 44.57 | 94.00 |

Both methods produced identical pixels in all PNGs and title clips.

## One minute at 1440p50

The Metal animation spans 3,000 frames at 2560 × 1440. Each 20-second segment shows **ms per frame / median RSS in MiB** for the MCP process and its children. The last column shows the render worker’s peak RSS.

| Run | Total (s) | Render fps | First third | Middle third | Last third | Worker RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 25.38 | 118.21 | 8.19 / 184 | 8.34 / 179 | 8.23 / 181 | 197 |
| 2 | 25.58 | 117.30 | 8.31 / 185 | 8.21 / 186 | 8.32 / 184 | 170 |
| 3 | 25.46 | 117.82 | 8.32 / 192 | 8.19 / 193 | 8.27 / 197 | 199 |

## App window and command-line timing

We exported the same 600-frame Metal animation at 1080p30 with the activity window open and in headless mode with activity reporting off. We alternated which mode ran first.

| Pair | Window open (s) | Headless (s) | Time difference |
| --- | ---: | ---: | ---: |
| 1 | 3.54 | 3.43 | +3.39% |
| 2 | 3.58 | 3.43 | +4.26% |
| 3 | 3.43 | 3.42 | +0.49% |
| 4 | 3.50 | 3.42 | +2.50% |
| 5 | 3.45 | 3.49 | -1.18% |
| 6 | 3.51 | 3.50 | +0.31% |

The median time difference was +1.49%. All six pairs produced identical decoded frames.

## Test setup

MacBook Air M2, 8 GB of unified memory, macOS 26.5.1, AC power, Low Power Mode off.

The bundled Python client ran one job at a time over MCP and checked progress every 75 ms. After each timed export we checked the decoded frames and timing.

The time range covers all three exports. Render fps measures frames exported per second. Worker RSS tracks peak resident memory for the render process alone.
