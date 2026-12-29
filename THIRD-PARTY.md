# Third-party software

The [module registry](modules/registry.json) pins the package versions, file hashes and companion requirements. The offline build includes each package notice in the application under `Contents/Resources/Modules`.

| Module | Version | Original notices |
|---|---|---|
| `animejs` | 5.1.0 | [LICENSE.md](modules/animejs-5.1.0/LICENSE.md) |
| `three` | 0.188.0 | [LICENSE](modules/three-0.188.0/LICENSE) |
| `three.quarks` | 0.18.0 | [LICENSE](modules/three.quarks-0.18.0/LICENSE) |
| `quarks.core` | 0.18.0 | [LICENSE](modules/quarks.core-0.18.0/LICENSE) |
| `proton-engine` | 7.1.5 | [LICENSE](modules/proton-engine-7.1.5/LICENSE) |
| `tsparticles` | 4.6.0 | [LICENSE](modules/tsparticles-4.6.0/LICENSE) |
| `pixi.js` | 8.24.0 | [LICENSE](modules/pixi.js-8.24.0/LICENSE) |
| `matter-js` | 0.20.0 | [LICENSE](modules/matter-js-0.20.0/LICENSE) |
| `@dimforge/rapier3d-compat` | 0.21.0 | [LICENSE](modules/rapier3d-compat-0.21.0/LICENSE) |
| `@svgdotjs/svg.js` | 3.2.12 | [LICENSE.txt](modules/svg.js-3.2.12/LICENSE.txt) |
| `opentype.js` | 2.0.2 | [LICENSE](modules/opentype.js-2.0.2/LICENSE) · [tiny-inflate-1.0.3-LICENSE.txt](modules/opentype.js-2.0.2/tiny-inflate-1.0.3-LICENSE.txt) |
| `@dimforge/rapier2d-compat` | 0.21.0 | [LICENSE](modules/rapier2d-compat-0.21.0/LICENSE) |
| `simplex-noise` | 4.0.3 | [LICENSE](modules/simplex-noise-4.0.3/LICENSE) |
| `pixi-filters` | 6.1.5 | [LICENSE](modules/pixi-filters-6.1.5/LICENSE) |
| `harfbuzzjs` | 1.6.4 | [LICENSE](modules/harfbuzzjs-1.6.4/LICENSE) |
| `troika-three-text` | 0.54.0 | [LICENSE](modules/troika-three-text-0.54.0/LICENSE) |
| `troika-three-utils` | 0.54.0 | [LICENSE](modules/troika-three-utils-0.54.0/LICENSE) |
| `troika-worker-utils` | 0.54.0 | [LICENSE](modules/troika-worker-utils-0.54.0/LICENSE) |
| `webgl-sdf-generator` | 1.1.1 | [LICENSE.txt](modules/webgl-sdf-generator-1.1.1/LICENSE.txt) |
| `bidi-js` | 1.0.3 | [LICENSE.txt](modules/bidi-js-1.0.3/LICENSE.txt) |

## Native WebP encoder

IVGobo builds [libwebp 1.6.0](https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz) from the bundled C sources for Apple silicon. The upstream archive SHA-256 is `e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564`. The offline build checks [individual file digests](packaging/WebP.sha256) and links the encoder into the worker. See [COPYING](vendor/libwebp/COPYING), [PATENTS](vendor/libwebp/PATENTS), [AUTHORS](vendor/libwebp/AUTHORS) and [WebP-NOTICES.txt](packaging/WebP-NOTICES.txt) shipped in Resources.

## Additional notices

The application also includes these files in `Contents/Resources`.

- [Compressed model decoders](packaging/GLB-NOTICES.txt)
- [PixiJS browser bundle](packaging/PixiJS-8.24.0-NOTICES.txt)
- [SVG support](packaging/SVG-NOTICES.txt)
- [Text shaping and rendering](packaging/Text-NOTICES.txt)

See [module maintenance](GUIDE.md#package-registry) and the [source restoration utility](packaging/fetch.py) for the local adapters and changes applied to upstream sources. Third-party components retain their own terms.

## Optional macOS updater

Distribution builds include [Sparkle 2.11.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1). The SDK archive is `Sparkle-2.11.1.tar.xz` (SHA-256 `d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98`). Its license and bundled notices are copied to `Contents/Resources/Sparkle-LICENSE.txt`. Sparkle operates in the Mac app. It is separate from the scene module registry.
