import AppKit
import Metal
import RealityKit

/// Material maps are shared by objects during this draw. A resource is
/// interpreted as sRGB for color and as linear data for scalar/normal maps.
@available(macOS 15.0, *)
@MainActor
final class RealityMaps {
    private let inputs: NativeInputs
    private var cache = [String:TextureResource]()
    /// Only the resource backing survives a draw. Names, content and the
    /// color/data cache belong to that draw alone. NativeLayers serializes
    /// draws and RealityRenderer completes before the next slot checkout.
    struct Shape: Hashable {
        let gpu: UInt64
        let width, height: Int
        let format: UInt
        var bytes: Int { width * height * 4 }
    }
    struct Slot {
        let low: LowLevelTexture
        let material: TextureResource
    }
    final class Pool {
        var available=[Shape:[Slot]]()
        var created=0, reused=0
        var retained=0
    }
    private let pool:Pool
    private var used=[Shape:[Slot]]()
    private var retained=0, count=0
    init(_ inputs: NativeInputs, pool:Pool) { self.inputs = inputs; self.pool=pool }

    func finish() {
        // Keep only maps used by the last draw. Bound the payload, not the
        // number or size of materials an author may use in a scene.
        pool.available=used
        pool.retained=retained
    }

    private func remember(_ slot:Slot, shape:Shape) {
        guard retained + shape.bytes <= 256<<20, count<512 else {return}
        used[shape,default:[]].append(slot)
        retained += shape.bytes
        count += 1
    }

    private func texture(_ name: String?, color: Bool = false) throws -> MaterialParameters.Texture? {
        guard let name else { return nil }
        let key = (color ? "color:" : "data:") + name
        if let texture = cache[key] { return .init(texture) }
        guard let source = inputs.textures[name] else { throw Failure("Missing or expired RealityKit texture") }
        let format: MTLPixelFormat = color ?
            (source.pixelFormat == .rgba8Unorm ? .rgba8Unorm_srgb : .bgra8Unorm_srgb) : source.pixelFormat
        let shape=Shape(gpu:source.device.registryID,width:source.width,height:source.height,format:format.rawValue)
        // Two same-sized maps used by the same draw must never alias.
        if let slot=pool.available[shape]?.popLast() {
            let command=try inputs.commands(source.device)
            try inputs.copy(source,to:slot.low.replace(using:command),using:command)
            pool.reused += 1
            remember(slot,shape:shape)
            cache[key]=slot.material
            return .init(slot.material)
        }
        let texture = try LowLevelTexture(descriptor:.init(pixelFormat:format,width:source.width,
                                                          height:source.height,textureUsage:[.shaderRead]))
        let command = try inputs.commands(source.device)
        let dest = texture.replace(using:command)
        try inputs.copy(source,to:dest,using:command)
        let resource = try TextureResource(from:texture)
        pool.created += 1
        remember(Slot(low:texture,material:resource),shape:shape)
        cache[key] = resource
        return .init(resource)
    }

    func material(_ spec: RealityInput.Model, tint: NSColor, emission: NSColor) throws -> RealityKit.Material {
        let opacity = spec.opacity ?? 1
        let scales = [spec.clearcoat,spec.clearcoatRoughness,spec.specular,spec.opacity,spec.opacityThreshold]
        guard scales.compactMap({$0}).allSatisfy({ (0...1).contains($0) }),
              (0...1e6).contains(spec.emissiveIntensity ?? 0) else {
            throw Failure("Invalid RealityKit coating, specular, opacity or emission")
        }
        let base = try PhysicallyBasedMaterial.BaseColor(tint:tint,texture:texture(spec.texture,color:true))
        let blend: PhysicallyBasedMaterial.Blending = spec.opacityThreshold != nil || spec.opacity != nil
            ? .transparent(opacity:.init(scale:opacity)) : .opaque
        let needsPBR = spec.pbr == true || spec.emissiveColor != nil || spec.emissiveMap != nil ||
            spec.emissiveIntensity != nil || spec.specular != nil || spec.clearcoat != nil ||
            spec.clearcoatRoughness != nil || spec.normalMap != nil || spec.metallicMap != nil || spec.roughnessMap != nil
        if spec.unlit == true {
            guard !needsPBR else { throw Failure("Lighting and PBR maps are unavailable on unlit materials") }
            var m = UnlitMaterial(color:tint)
            m.color = base
            m.blending = blend
            m.opacityThreshold = spec.opacityThreshold
            if spec.doubleSided == true { m.faceCulling = .none }
            return m
        }
        if !needsPBR && spec.texture == nil && spec.opacity == nil && spec.opacityThreshold == nil {
            var m = SimpleMaterial(color:tint,roughness:.float(spec.roughness ?? 0.5),isMetallic:false)
            m.metallic = .float(spec.metallic ?? 0)
            if spec.doubleSided == true { m.faceCulling = .none }
            return m
        }
        var m = PhysicallyBasedMaterial()
        m.baseColor = base
        m.metallic = .init(scale:spec.metallic ?? (spec.metallicMap == nil ? 0 : 1),texture:try texture(spec.metallicMap))
        m.roughness = .init(scale:spec.roughness ?? (spec.roughnessMap == nil ? 0.5 : 1),texture:try texture(spec.roughnessMap))
        if let specular = spec.specular { m.specular = .init(scale:specular) }
        if let coat = spec.clearcoat { m.clearcoat = .init(scale:coat) }
        if let roughness = spec.clearcoatRoughness { m.clearcoatRoughness = .init(scale:roughness) }
        if let normal = try texture(spec.normalMap) { m.normal = .init(texture:normal) }
        if spec.emissiveColor != nil || spec.emissiveMap != nil || spec.emissiveIntensity != nil {
            m.emissiveIntensity = spec.emissiveIntensity ?? 1
            m.emissiveColor = .init(color:emission)
            if let glow = try texture(spec.emissiveMap,color:true) {
                m.emissiveColor.texture = glow
            }
        }
        m.blending = blend
        m.opacityThreshold = spec.opacityThreshold
        if spec.doubleSided == true { m.faceCulling = .none }
        if spec.emissiveMap != nil && m.emissiveColor.texture == nil { throw Failure("Missing emission binding") }
        return m
    }
}
