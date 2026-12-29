![IVGobo — Motion graphics for AI agents on Mac](assets/ivgobo.svg)

# IVGobo

**Turn a description into an editable scene. Render it locally on your Mac.**

Ask your AI agent to animate a title, build a 3D product shot or create graphics that follow a soundtrack. The agent writes the scene in code. You can change the timing of a single letter, move the camera or render a series of variations from the same project.

[Build on Mac](#build-from-source) · [Connect an agent](GUIDE.md#connecting) · [Scene guide](GUIDE.md#local-es-modules) · [Python API](python/README.md) · [Report a bug](https://github.com/vabikclick-rgb/IVGobo/issues/new/choose)

> **Pre-release** · The source is ready to build on Apple silicon. The first downloadable release is in preparation.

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

The JavaScript and WebAssembly packages ship with the app. No npm install or CDN connection is needed to use the [bundled libraries](GUIDE.md#package-registry). Your agent can combine them freely and write custom shaders and effects.

## Choose a deliverable

- **PNG** for a still or a transparent frame.
- **H.264 MP4** for review and sharing.
- **HEVC Main 10 MP4** for 10-bit SDR delivery. Use the [native video underlay](python/README.md#precision-and-sound) to keep compatible 10-bit footage out of the 8-bit canvas path. Encoding is lossy.
- **ProRes 4444 MOV** for transparent graphics over footage in an editor.
- **DXV3 MOV** for playback in Resolume.

Agents can select or mix audio tracks for H.264, HEVC and ProRes.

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
