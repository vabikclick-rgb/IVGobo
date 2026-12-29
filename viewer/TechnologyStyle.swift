import AppKit

/// One label per reported name. A shared accent never implies another module was loaded.
struct TechnologyStyle {
    let title: String
    let color: NSColor

    init(_ name: String) {
        self = Self.styles[name] ?? Self(name, 0xC9CFD7)
    }

    private init(_ title: String, _ rgb: UInt32) {
        self.title = title
        color = NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                        green: CGFloat((rgb >> 8) & 255) / 255,
                        blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private static let styles: [String: TechnologyStyle] = [
        // Worker reports these independently of the module registry.
        "Canvas":                      .init("Canvas",       0x52DB9D),
        "SVG":                         .init("SVG",          0xB0DF82),
        "Metal":                       .init("Metal",        0xBE9BFF),
        "RealityKit":                  .init("RealityKit",   0xFFAE57),

        // ModuleServer reports package owners, including for subpath imports.
        "three":                       .init("Three.js",     0x69C3FF),
        "animejs":                     .init("Anime.js",     0xF6CD62),
        "pixi.js":                     .init("PixiJS",       0xFF93C9),
        "pixi-filters":                .init("Pixi Filters", 0xFAADD7),
        "@svgdotjs/svg.js":            .init("SVG.js",       0xB0DF82),
        "simplex-noise":               .init("Simplex Noise", 0xA4BEFF),

        "matter-js":                   .init("Matter.js",    0xF6A274),
        "@dimforge/rapier2d-compat":   .init("Rapier 2D",    0xF6A274),
        "@dimforge/rapier3d-compat":   .init("Rapier 3D",    0xF6A274),
        "three.quarks":                .init("three.quarks", 0x50DAD4),
        "quarks.core":                 .init("quarks.core",  0x50DAD4),
        "proton-engine":               .init("Proton",       0x50DAD4),
        "tsparticles":                 .init("tsParticles",  0x50DAD4),

        "opentype.js":                 .init("OpenType.js",  0xD9BAEF),
        "harfbuzzjs":                  .init("HarfBuzz",     0xD9BAEF),
        "bidi-js":                     .init("bidi-js",      0xD9BAEF),
        "troika-three-text":           .init("Troika Text",  0xE2ABFF),
        "troika-three-utils":          .init("Troika Utils", 0xE2ABFF),
        "troika-worker-utils":         .init("Troika Worker", 0xE2ABFF),
        "webgl-sdf-generator":         .init("WebGL SDF",    0xA1D8EC)
    ]
}
