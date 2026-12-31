![IVGobo renders a mechanical eye that transitions into a smiling android as four batch tasks finish.](assets/ivgobo.webp)

# IVGobo

[![Download IVGobo for Mac](assets/download.svg)](https://github.com/vabikclick-rgb/IVGobo/releases/download/v1.1.1/IVGobo-1.1.1-arm64.dmg)

**1.1.1** · Apple silicon · macOS 26 or later · 13.92 MB DMG · 34.0 MB installed · [SHA-256](https://github.com/vabikclick-rgb/IVGobo/releases/download/v1.1.1/SHA256SUMS.txt)

**Turn a description into an editable scene. Render it locally on your Mac.**

IVGobo is a lightweight motion graphics app for Macs with Apple M-series chips. On a **MacBook Air with M2 and 8 GB of unified memory**, IVGobo 1.0.0 exported a minute of Metal animation at 2560 × 1440 and 50 fps in [**25.46 seconds**](BENCHMARKS.md#one-minute-at-1440p50).

Ask your AI agent to animate a title, build a 3D product shot or create graphics that follow a soundtrack. The agent writes the scene in code. You can change the timing of a single letter, move the camera or render a series of variations from the same project.

[Build on Mac](#build-from-source) · [Connect an agent](GUIDE.md#connecting) · [Scene guide](GUIDE.md#local-es-modules) · [Python API](python/README.md) · [Report a bug](https://github.com/vabikclick-rgb/IVGobo/issues/new/choose)

Open the disk image and drag IVGobo to Applications. Launch it, click **Copy MCP Instructions** and paste them into your agent’s chat.

## Works with your favorite AI agents

IVGobo has been tested with **OpenAI Codex, Claude Code, Google Antigravity, Grok Build, DeepSeek Harness, Qwen Code, Kimi Code, TRAE, ZCode, Cursor and OpenCode**. All connect through IVGobo’s built-in MCP server. Other MCP clients supporting local stdio connections can also work with IVGobo.

Your agent has complete creative freedom to write original code, combine graphics libraries, build complex 2D and 3D scenes, create custom effects and render finished videos directly on your Mac. Simply describe what you want to create.

## A small app with 20 packages built in

The installed app takes up **34.0 MB**, including 20 packages we selected and tested for 3D graphics, animation, physics, particles and typography.

## Why IVGobo

Suppose you like the camera move in a product shot, but the lettering gets lost in the reflections. Ask your agent to change the lettering and render three frames where it's hardest to read. You can check all three in one batch before rendering the whole shot.

The agent can inspect a model, choose an animation clip and work directly with the installed libraries. For example, a Three.js scene can use Rapier for physics, three.quarks for sparks and a Metal shader for the glow.

Need the same shot in several languages? [Bake the simulation or a layer](GUIDE.md#optional-simulation-and-layer-bakes) once and reuse it while the agent renders each title. The scene and project stay on your Mac, ready to reopen through MCP.

For a live show, export the shot as a DXV3 clip for Resolume. For the event page, turn it into a [looping WebP](#animated-webp-for-websites).

## Built for Mac with Rust, Swift and Apple Metal

Rust runs the command line, validates render requests and manages cancellation and final file delivery. Swift powers the Mac app, MCP server and native rendering engine.

Your agent can write [custom Apple Metal shaders](GUIDE.md#metal) in Metal Shading Language (MSL) and chain fragment and compute passes on the GPU. For example, it can render a scene in Three.js, pass color and depth textures to Metal, then apply depth of field, bloom and a final color grade. IVGobo can keep intermediate results on the GPU and reuse static textures across frames.

## Rendering on an M2 MacBook Air with 8 GB

We exported six projects in IVGobo 1.0.0 with the app window open. Each row shows the median of three exports, from the MCP request to the finished file.

| Project and technology | Resolution | Playback | Format | Export time | Render fps |
| --- | ---: | ---: | ---: | ---: | ---: |
| Vertical map and charts · Canvas 2D, SVG, Anime.js | 1080 × 1920 | 10 s at 30 fps | H.264 | 3.42 s | 87.7 |
| Watch close-up · Three.js, WebGL 2 | 1920 × 1080 | 10 s at 30 fps | H.264 | 7.74 s | 38.7 |
| Reflections on folded metal · Apple Metal | 3840 × 2160 | 10 s at 30 fps | H.264 | 6.00 s | 50.0 |
| Gallery fly-through with depth of field · Three.js, Metal | 1920 × 1080 | 10 s at 30 fps | H.264 | 7.99 s | 37.5 |
| Map banner with a moving marker · Canvas 2D, SVG, Anime.js | 780 × 488 | 5 s at 24 fps | WebP | 0.98 s | 122.7 |
| Vertical video with six animated titles · Canvas 2D | 1080 × 1920 | 79.92 s at 25 fps | H.264 · 8-bit | 82.45 s | 24.2 |
| Vertical video with six animated titles · Metal | 1080 × 1920 | 79.92 s at 25 fps | HEVC Main 10 · 10-bit | 23.03 s | 86.8 |

[More benchmarks and export settings](BENCHMARKS.md)

## Make your first shot

1. Open IVGobo and click **Copy MCP Instructions**.
2. Paste the instructions into your MCP agent's chat. Give it a dedicated working folder and describe what you want.
3. Watch the render in IVGobo. Ask for revisions in the same conversation. Your agent can create, save and reopen the project for you.

> Create a six-second title for “Night Shift”. Let passing light reveal the letters like a train moving past a window. Show me a frame halfway through, then export a transparent ProRes 4444 overlay.

> Keep the light moving at the same speed. Hold the title for one more second and give me a vertical version too.

## Work with your agent

| Workflow | How it works |
| --- | --- |
| [External AI agent](GUIDE.md#external-agents) | Connect Codex, Claude Code or another MCP client. MCP needs no API key in IVGobo. |
| [Built-in chat](GUIDE.md#built-in-chat) | Enter your OpenAI API key in **Assistant settings**. Reopen the project to pick up the conversation. |
| [Python and batches](python/README.md) | Inspect assets, render selected frames and export multiple versions from a script. |

## Inside a scene

| What you want to do | Tools you can use |
| --- | --- |
| Animate type, diagrams and interfaces | Canvas 2D, SVG, Anime.js, PixiJS, project fonts and vector paths |
| Light and animate a 3D shot | Three.js, [GLB inspection](GUIDE.md#inspect-and-use-glb-models), materials, cameras and skeletal animation |
| Simulate motion | Rapier, Matter.js, three.quarks, Proton and tsParticles |
| Combine rendering techniques | WebGL, WebGPU on supported systems and native [Metal and RealityKit layers](GUIDE.md#native-layers-on-mac) |
| Render variations | JSON parameters, reusable simulation data, frame ranges and [batch jobs](python/README.md) |

The [package registry](GUIDE.md#package-registry) pins each JavaScript and WebAssembly dependency to a specific version. IVGobo checks the files against their recorded hashes during the build. The bundled libraries work offline without npm or a CDN.

## Choose a deliverable

- **PNG** for a still or a transparent frame.
- **WebP** for looping animations with transparency, website banners and single images.
- **H.264 MP4** for review and sharing.
- **HEVC Main 10 MP4** for 10-bit SDR or HDR delivery in PQ or HLG. Use the [native video underlay](python/README.md#precision-and-sound) to keep compatible 10-bit footage out of the 8-bit canvas path.
- **ProRes 422 and 422 HQ MOV** for 10-bit 4:2:2 masters. Choose 422 HQ for a higher data rate.
- **ProRes 4444 MOV** for 4:4:4 footage or transparent graphics. All three ProRes options support SDR, PQ and HLG.
- **DXV3 MOV** for playback in Resolume.

For example, an agent can add animated titles to 10-bit 4:2:2 camera footage and export a ProRes 422 HQ master. Metal composites the titles over the original frames. If you supply a 3D `.cube` LUT for BT.709 output, it affects the footage and leaves the title colors intact.

For H.264, HEVC and ProRes, an agent can select individual audio tracks, adjust levels and timing, or mix several sources.

## Animated WebP for websites

Keep a headline still while a product rotates beside it, or show a short walkthrough of your app. IVGobo exports the entire animation as one silent `.webp` file. Transparent areas let your page background show through.

Ask your agent to export an animated WebP at the size you need. Upload the file to your site and use it like any other image. The animation loops automatically, with no JavaScript or video player required.

```html
<img src="/images/ivgobo.webp" width="780" height="488"
     alt="IVGobo renders a mechanical eye that transitions into a smiling android as four batch tasks finish.">
```

When only the product moves, IVGobo can leave the headline alone. It compares consecutive frames and encodes the rectangle around the changes.

The [banner above](assets/ivgobo.webp) is a **2.65 MB** WebP. We exported the five-second loop at 780 × 488 and 24 fps with a custom build.

In a four-second test with the standard exporter, **95 of 96 frames** used a smaller rectangle than the full canvas. The file was 3.77 MB at 1170 × 616 and 24 fps.

## From motion graphics to the final edit

Render an animated title with transparency in IVGobo, then place it over your footage in [IVEDITOR](https://iveditor.ivvideo.com/?utm_source=ivgobo&utm_medium=github&utm_campaign=readme&utm_content=timeline). Cut between cameras, grade shots and mix dialogue and music on the timeline. You can use an MCP agent in both apps.

[Compare IVGobo and IVEDITOR](IVGOBO-VS-IVEDITOR.md)

## Build from source

On a Mac with the Apple Swift compiler, macOS SDK, Rust and Cargo installed, run the following from the repository root.

```sh
./build.sh
open .build/current/IVGobo.app
```

The development build runs offline and uses a local signature. See the [build notes](GUIDE.md#local-build), [current limits](GUIDE.md#current-limits) and [contribution guide](CONTRIBUTING.md).

## Contribute

[Report a reproducible issue](https://github.com/vabikclick-rgb/IVGobo/issues/new/choose) or [propose a change](CONTRIBUTING.md). The maintainer reviews contributions before merging. Use the [security reporting instructions](SECURITY.md) for sensitive issues.

## License

IVGobo is source available under the [IVGobo Community License 1.0](LICENSE).
Individuals and companies can make and sell videos without revenue limits, royalties, credits or watermarks. Private changes can stay private. Independent tools, including paid clients, may connect to a separately installed copy via MCP or the Python API.

Free redistribution requires corresponding source, build instructions and notices. Clearly distinguish unofficial modifications. Selling copies or forks, bundling IVGobo code in paid products and selling hosted access require separate written permission. [Third-party components](THIRD-PARTY.md) and content you use have separate terms.

Developed by Uladzimir Vabishchevich · [Impactful Visuals](https://ivvideo.com/?utm_source=ivgobo&utm_medium=github&utm_campaign=readme) · [IVEDITOR](https://iveditor.ivvideo.com/?utm_source=ivgobo&utm_medium=github&utm_campaign=readme)
