![IVGobo renders a mechanical eye that transitions into a smiling android as four batch tasks finish.](assets/ivgobo.webp)

# IVGobo

**Turn a description into an editable scene. Render it locally on your Mac.**

IVGobo is a lightweight motion graphics app for Macs with Apple M-series chips. On a **MacBook Air with M2 and 8 GB of unified memory**, we rendered a full minute of animation in **89.4 seconds**.

Ask your AI agent to animate a title, build a 3D product shot or create graphics that follow a soundtrack. The agent writes the scene in code. You can change the timing of a single letter, move the camera or render a series of variations from the same project.

[Build on Mac](#build-from-source) · [Connect an agent](GUIDE.md#connecting) · [Scene guide](GUIDE.md#local-es-modules) · [Python API](python/README.md) · [Report a bug](https://github.com/vabikclick-rgb/IVGobo/issues/new/choose)

> **Pre-release** · The source is ready to build on Apple silicon. The first downloadable release is in preparation.

## A small app with 20 packages built in

The **13.72 MB disk image** contained a **33.63 MB app**, including all 20 graphics packages. Your agent can start working with 3D models, physics, particles and typography without downloading those libraries separately. These sizes come from our 0.36.4-dev test build and exclude your projects and renders.

## Why IVGobo

**Give your agent the whole shot.** Through MCP, your agent can open a project, inspect a 3D model, choose an animation clip, render a few frames and deliver the finished video. Come back later and ask for a different camera move. The scene code and project stay on your Mac.

**Start with a tested set of graphics libraries.** We selected and tested 20 bundled packages for motion design, 3D, physics, particles and typography. Your agent can discover the installed versions, use the libraries directly and combine them freely. A single shot can pair a Three.js model with a Rapier simulation, three.quarks particles and a custom Metal effect.

**Render only the parts you need.** Ask for three moments from a long shot in one batch. [Bake a simulation or a layer](GUIDE.md#optional-simulation-and-layer-bakes) to reuse the same motion across revisions. Change the titles, colors or data and export a whole series from one scene.

**Animate a website with a single image.** Export a product demo, animated logo or landing page banner as a [looping WebP](#animated-webp-for-websites). Embed it with a standard HTML image tag.

**Take the shot straight to production.** Export transparent ProRes 4444 layers for an edit, render DXV3 for a live show in Resolume or composite graphics over compatible 10-bit SDR footage in Metal.

## Built for Mac with Rust, Swift and Apple Metal

Rust runs the command line, validates render requests and manages cancellation and final file delivery. Swift powers the Mac app, MCP server and native rendering engine.

Your agent can write [Metal shaders](GUIDE.md#metal) and chain fragment and compute passes on the GPU. For example, it can render a scene in Three.js, pass color and depth textures to Metal, then apply depth of field, bloom and a final color grade. IVGobo can keep intermediate results on the GPU and reuse static textures across frames.

### Rendering on an M2 MacBook Air with 8 GB

We rendered the same 60-second animation twice on a MacBook Air. Each frame used three static textures and two Metal passes. Keeping the textures on the GPU more than doubled rendering speed in this scene.

| IVGobo 0.32.0-dev | Upload textures every frame | Reuse textures on the GPU |
| --- | ---: | ---: |
| Texture uploads | 9,000 | 3 |
| Time from MCP request to completion | 192.1 s | **89.4 s** |
| Frames rendered per second | 15.6 | **33.6** |

**All 3,000 decoded frames matched** across both exports. We ran each mode once with identical export settings. Performance varies with the scene, output settings and Mac.

## Make your first shot

1. Open IVGobo and click **Copy MCP Instructions**.
2. Paste the instructions into a trusted MCP agent's chat. Give it a dedicated working folder and describe what you want.
3. Watch the render in IVGobo. Ask for revisions in the same conversation. Your agent can create, save and reopen the project for you.

> Create a six-second title for “Night Shift”. Let passing light reveal the letters like a train moving past a window. Show me a frame halfway through, then export a transparent ProRes 4444 overlay.

> Keep the light moving at the same speed. Hold the title for one more second and give me a vertical version too.

An external agent uses its own connection. You don't need to enter an API key in IVGobo for MCP. For an in-app conversation, open [Chat](GUIDE.md#built-in-chat) and use your own OpenAI API key. Rendering runs locally. Your AI provider may process messages and files you share. Project files contain chat history.

## Work with your agent

| Workflow | How it works |
| --- | --- |
| [External AI agent](GUIDE.md#external-agents) | Connect an MCP client such as Codex or Claude Code. Follow tasks, active tools and render progress in the app. |
| [Built-in chat](GUIDE.md#built-in-chat) | Use an OpenAI API key. Reopen the project to continue the conversation. |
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
- **HEVC Main 10 MP4** for 10-bit SDR delivery. Use the [native video underlay](python/README.md#precision-and-sound) to keep compatible 10-bit footage out of the 8-bit canvas path. Encoding is lossy.
- **ProRes 4444 MOV** for transparent graphics over footage in an editor.
- **DXV3 MOV** for playback in Resolume.

Agents can select or mix audio tracks for H.264, HEVC and ProRes.

## Animated WebP for websites

Keep a headline still while a product rotates beside it, or show a short walkthrough of your app. IVGobo exports the entire animation as one silent `.webp` file. Transparent areas let your page background show through.

Ask your agent to export an animated WebP at the size you need. Upload the file to your site and use it like any other image. The animation loops automatically, with no JavaScript or video player required.

```html
<img src="/images/ivgobo.webp" width="780" height="488"
     alt="IVGobo renders a mechanical eye that transitions into a smiling android as four batch tasks finish.">
```

**How IVGobo keeps the file small.** After the first frame, IVGobo compares each frame with the previous one and encodes a rectangle around the changes. This works especially well when the motion stays in one part of a banner.

The [banner at the top of this page](assets/ivgobo.webp) loops for **5 seconds** at **780 × 488** and **24 fps**. The file is **2.69 MB**. For this banner, we used a custom export build that updates the video every frame and the activity panel every other frame.

In a separate four-second test with the standard exporter, **95 of 96 frames** used a smaller rectangle than the full canvas. The finished animation was **3.77 MB** at 1170 × 616 and 24 fps. File size varies with the scene, dimensions and frame rate.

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

[Report a reproducible issue](https://github.com/vabikclick-rgb/IVGobo/issues/new/choose) or [propose a change](CONTRIBUTING.md). The maintainer reviews contributions before merging. Keep project files and credentials private. Use the [security reporting instructions](SECURITY.md) for sensitive issues.

## License

IVGobo is source available under the [IVGobo Community License 1.0](LICENSE).
Individuals and companies can make and sell videos without revenue limits, royalties, credits or watermarks. Private changes can stay private. Independent tools, including paid clients, may connect to a separately installed copy via MCP or the Python API.

Free redistribution requires corresponding source, build instructions and notices. Clearly distinguish unofficial modifications. Selling copies or forks, bundling IVGobo code in paid products and selling hosted access require separate written permission. [Third-party components](THIRD-PARTY.md) and content you use have separate terms.

Developed by Uladzimir Vabishchevich · [Impactful Visuals](https://ivvideo.com/?utm_source=ivgobo&utm_medium=github&utm_campaign=readme) · [IVEDITOR](https://iveditor.ivvideo.com/?utm_source=ivgobo&utm_medium=github&utm_campaign=readme)
