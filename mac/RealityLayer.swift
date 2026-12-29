import AppKit
import Metal
import RealityKit
import simd

struct RealityInput: Decodable {
    typealias V = SIMD3<Float>
    struct Mesh: Decodable, Equatable {
        let positions: [V]
        let indices: [UInt32]
        let normals: [V]?
        let uv: [SIMD2<Float>]?

        func validate() throws {
            func valid(_ v: V) -> Bool {
                v.x.isFinite && v.y.isFinite && v.z.isFinite && simd_reduce_max(simd_abs(v)) <= 1e6
            }
            guard positions.count >= 3, positions.allSatisfy(valid),
                  indices.count >= 3, indices.count.isMultiple(of:3),
                  indices.allSatisfy({ $0 < positions.count }) else {
                throw Failure("Invalid RealityKit mesh positions or triangle indices")
            }
            if let normals {
                guard normals.count == positions.count,
                      normals.allSatisfy({ valid($0) && simd_length_squared($0) > 1e-10 })
                else { throw Failure("Invalid RealityKit normals") }
            }
            if let uv {
                guard uv.count == positions.count, uv.allSatisfy({ abs($0.x) <= 1e6 && abs($0.y) <= 1e6 })
                else { throw Failure("Invalid RealityKit UV coordinates") }
            }
        }
    }
    struct Model: Decodable {
        let mesh: String
        let position, scale, color: V?
        let rotation: SIMD4<Float>?
        let roughness, metallic: Float?
        let unlit, pbr, doubleSided: Bool?
        let texture, normalMap, roughnessMap, metallicMap, emissiveMap: String?
        let emissiveColor: V?
        let emissiveIntensity, clearcoat, clearcoatRoughness, specular, opacity, opacityThreshold: Float?
        let parent: Int?
    }
    struct Light: Decodable {
        let position: V
        let target, color: V?
        let intensity: Float
        let radius, innerAngle, outerAngle: Float?
    }
    struct Camera: Decodable {
        let position, target: V
        let fov, near, far, orthographicHeight: Float?
    }
    let camera: Camera
    let background: V?
    let lights: [Light]?
    let meshes: [String:Mesh]?
    let models: [Model]
}

@available(macOS 15.0, *)
@MainActor
final class RealityLayer {
    typealias V = RealityInput.V
    private let renderer: RealityRenderer
    private let target: MTLTexture
    private let output: RealityRenderer.CameraOutput
    private let camera = PerspectiveCamera()
    private let orthographic = Entity()
    private let scene = Entity()
    let mapPool = RealityMaps.Pool()
    private var definitions = [String:RealityInput.Mesh]()
    private var resources = [String:MeshResource]()
    private var objects = [ModelEntity]()
    private var lights = [Entity]()

    init(device: MTLDevice, width: Int, height: Int) throws {
        target = try NativeLayers.surface(device,width,height,srgb:true)
        renderer = try RealityRenderer()
        output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture:target))
        renderer.entities.append(contentsOf:[camera,orthographic,scene])
        renderer.activeCamera = camera
    }

    private func valid(_ v: V) -> Bool { simd_reduce_max(simd_abs(v)) <= 1e6 }

    private func color(_ c: V) throws -> NSColor {
        guard simd_reduce_min(c) >= 0, simd_reduce_max(c) <= 1 else {
            throw Failure("Expected RGB components from zero to one")
        }
        return NSColor(srgbRed:CGFloat(c.x),green:CGFloat(c.y),blue:CGFloat(c.z),alpha:1)
    }

    private func aim(_ entity: Entity, from: V, at: V) throws {
        guard valid(from), valid(at), simd_length(from-at) > 1e-5 else {
            throw Failure("Expected distinct position and target")
        }
        let up: V = abs(simd_normalize(from-at).y) > 0.999 ? [0,0,1] : [0,1,0]
        entity.look(at:at,from:from,upVector:up,relativeTo:nil)
    }

    private func mesh(_ name: String, inputs: NativeInputs) throws -> MeshResource {
        if let resource = resources[name] { return resource }
        let resource: MeshResource
        let imported = inputs.meshes[name]
        if name.hasPrefix("mesh:") && imported == nil && definitions[name] == nil {
            throw Failure("Missing or expired RealityKit mesh handle")
        }
        if let m = imported ?? definitions[name] {
            if imported == nil { try m.validate() }
            var desc = MeshDescriptor()
            desc.positions = MeshBuffer(m.positions)
            desc.primitives = .triangles(m.indices)
            if let normals = m.normals { desc.normals = MeshBuffer(normals.map(simd_normalize)) }
            if let uv = m.uv { desc.textureCoordinates = MeshBuffer(uv) }
            resource = try MeshResource.generate(from:[desc])
        } else {
            switch name {
            case "box": resource = .generateBox(size:1)
            case "sphere": resource = .generateSphere(radius:0.5)
            case "plane": resource = .generatePlane(width:1,depth:1)
            case "cone": resource = .generateCone(height:1,radius:0.5)
            case "cylinder": resource = .generateCylinder(height:1,radius:0.5)
            default: throw Failure("Unknown RealityKit mesh: \(name.prefix(96))")
            }
        }
        resources[name] = resource
        return resource
    }

    private func configure(_ input: RealityInput, inputs: NativeInputs) throws {
        let maps = RealityMaps(inputs,pool:mapPool)
        defer { maps.finish() }
        defer { for key in inputs.meshes.keys { resources.removeValue(forKey:key) } }
        let fov = input.camera.fov ?? 50
        guard (1...175).contains(fov), input.models.count <= 2048, (input.lights?.count ?? 0) <= 32 else {
            throw Failure("Check RealityKit camera, model count or light count")
        }
        let near = input.camera.near ?? 0.01
        let far = input.camera.far ?? (input.camera.orthographicHeight == nil ? .infinity : 1000)
        guard near > 0, far > near else { throw Failure("Invalid RealityKit clipping distances") }
        if let height = input.camera.orthographicHeight {
            guard (0.0001...1e6).contains(height) else { throw Failure("Invalid orthographic height") }
            var lens = OrthographicCameraComponent()
            // RealityKit's scale is the distance from the centre to an edge.
            lens.scale = height * 0.5
            lens.scaleDirection = .vertical
            lens.near = near
            lens.far = far
            orthographic.components.set(lens)
            try aim(orthographic,from:input.camera.position,at:input.camera.target)
            renderer.activeCamera = orthographic
        } else {
            camera.camera = PerspectiveCameraComponent(near:near,far:far,fieldOfViewInDegrees:fov)
            try aim(camera,from:input.camera.position,at:input.camera.target)
            renderer.activeCamera = camera
        }
        renderer.cameraSettings.colorBackground = .color(try color(input.background ?? .zero).cgColor)
        if let definitions = input.meshes, self.definitions != definitions {
            self.definitions = definitions
            resources.removeAll()
        }
        while objects.count > input.models.count { objects.removeLast().removeFromParent() }
        for (i,spec) in input.models.enumerated() {
            let p = spec.position ?? .zero, s = spec.scale ?? V(repeating:1)
            let q = spec.rotation ?? [0,0,0,1], length = simd_length(q)
            let metallic = spec.metallic ?? 0, roughness = spec.roughness ?? 0.5
            guard valid(p), valid(s), simd_reduce_min(s) > 0, length.isFinite, length > 1e-6,
                  (0...1).contains(metallic), (0...1).contains(roughness)
            else { throw Failure("Invalid RealityKit transform or material at index \(i)") }
            if let parent = spec.parent, !(0..<i).contains(parent) {
                throw Failure("RealityKit parent must refer to an earlier model")
            }
            // An all-white emission term overwhelms a UV-mapped glow.
            let emission: V = spec.emissiveColor ?? (spec.emissiveMap == nil ? [1,1,1] : .zero)
            let material = try maps.material(spec,tint:color(spec.color ?? [1,1,1]),emission:color(emission))
            let model = ModelComponent(mesh:try mesh(spec.mesh,inputs:inputs),materials:[material])
            if objects.count == i {
                let object = ModelEntity()
                scene.addChild(object)
                objects.append(object)
            }
            let object = objects[i]
            let parent: Entity = spec.parent.map { objects[$0] } ?? scene
            if object.parent !== parent { parent.addChild(object) }
            object.model = model
            object.transform = Transform(scale:s, rotation:simd_quatf(vector:q/length), translation:p)
        }
        for light in lights { light.removeFromParent() }
        lights.removeAll(keepingCapacity:true)
        for spec in input.lights ?? [] {
            let tint = try color(spec.color ?? [1,1,1])
            guard valid(spec.position), (0...1e9).contains(spec.intensity) else { throw Failure("Invalid light") }
            let entity: Entity
            if spec.outerAngle != nil || spec.innerAngle != nil {
                let inner = spec.innerAngle ?? 0, radius = spec.radius ?? 10
                guard let target = spec.target, let outer = spec.outerAngle, inner >= 0,
                      outer > inner, outer < 90, (0.001...1e6).contains(radius) else {
                    throw Failure("Expected a spotlight target, radius and 0 <= innerAngle < outerAngle < 90")
                }
                let light = SpotLight()
                light.light.color = tint
                light.light.intensity = spec.intensity
                light.light.innerAngleInDegrees = inner
                light.light.outerAngleInDegrees = outer
                light.light.attenuationRadius = radius
                try aim(light,from:spec.position,at:target)
                entity = light
            } else if let target = spec.target {
                let light = DirectionalLight()
                light.light.color = tint
                light.light.intensity = spec.intensity
                try aim(light,from:spec.position,at:target)
                entity = light
            } else {
                let light = PointLight()
                let radius = spec.radius ?? 10
                guard (0.001...1e6).contains(radius) else { throw Failure("Invalid light radius") }
                light.position = spec.position
                light.light.color = tint
                light.light.intensity = spec.intensity
                light.light.attenuationRadius = radius
                entity = light
            }
            scene.addChild(entity)
            lights.append(entity)
        }
    }

    func draw(_ input: RealityInput, fps: Int, inputs: NativeInputs) async throws -> MTLTexture {
        try configure(input,inputs:inputs)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void,Error>) in
            do {
                try renderer.updateAndRender(deltaTime:1.0/Double(fps),cameraOutput:output,
                    onComplete:{ _ in continuation.resume() })
            } catch { continuation.resume(throwing:error) }
        }
        return target
    }
}
