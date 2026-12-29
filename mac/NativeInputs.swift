import Foundation
import Metal

/// Opaque resources owned by one WebScene. Only the exact one-use URL issued for a
/// declared size accepts an upload. No project paths or native addresses.
@MainActor
final class NativeInputs {
    struct Ticket {
        var url: URL
        let key: String
        let bytes: Int
        let shape: [Int]
        let persistent: Bool
        let striped: Bool
        var partial: MTLTexture?
        var row = 0
    }
    private(set) var textures = [String:MTLTexture]()
    private(set) var meshes = [String:RealityInput.Mesh]()
    private var ticket: Ticket?
    // A persistent ID always refers to a read-only snapshot, never to a
    // reusable render target. Retained inputs count against every frame.
    private var retained = [String:MTLTexture]()
    private(set) var retainedBytes = 0
    var retainedCount: Int { retained.count }
    private var allocated = 0
    private(set) var uploadedBytes = 0, importedMeshes = 0, snapshots = 0, uploads = 0, peak = 0
    private var queue: MTLCommandQueue?
    private var spare = [MTLTexture]()
    private(set) var reused = 0
    private(set) var uploadMS = 0.0

    func reset(completed:Bool = false) {
        if completed {
            // Metal draws and RealityKit input blits have completed by this
            // boundary. Keep at most two buffers, never their frame-local IDs.
            spare.removeAll()
            var bytes=0
            for (key,t) in textures where retained[key] == nil && t.pixelFormat == .rgba8Unorm && t.storageMode == .shared {
                let size=t.width*t.height*4
                guard size>=65536, bytes+size<=64<<20 else { continue }
                // Only the allocation is reusable. The OS may discard all
                // contents while the next WebGL frame is being prepared.
                t.setPurgeableState(.volatile)
                spare.append(t)
                bytes+=size
                if spare.count==2 { break }
            }
        }
        textures = retained
        meshes.removeAll()
        allocated = retainedBytes
        ticket = nil
    }

    private func register(_ texture: MTLTexture, key: String, bytes: Int, persistent: Bool) {
        textures[key] = texture
        if persistent {
            retained[key] = texture
            retainedBytes += bytes
        }
    }

    private func check(_ size: Int) throws {
        guard size > 0, size <= 64 << 20, allocated + size <= 256 << 20,
              textures.count + meshes.count < 512 else {
            throw Failure("Native input limit exceeded (64 MiB per input, 256 MiB and 512 inputs per frame)")
        }
    }

    func issue(_ kind: String, shape: [Int], persistent: Bool = false, striped: Bool = false) throws -> String {
        guard ticket == nil else { throw Failure("Await the previous native upload") }
        guard !persistent || kind == "texture" else { throw Failure("Only textures support static snapshots") }
        let bytes: Int
        if kind == "texture", shape.count == 2, shape.allSatisfy({ (1...8192).contains($0) }) {
            bytes = shape[0]*shape[1]*4
        } else if kind == "mesh", shape.count == 4, (3...2_000_000).contains(shape[0]),
                  (3...12_000_000).contains(shape[1]), shape[1].isMultiple(of:3),
                  shape.suffix(2).allSatisfy({ $0 == 0 || $0 == 1 }) {
            bytes = (shape[0]*(3+shape[2]*3+shape[3]*2)+shape[1])*4
        } else { throw Failure("Invalid native texture or mesh dimensions") }
        try check(bytes)
        let token = UUID().uuidString
        let url = URL(string:"ivsurface://local/input/"+token)!
        ticket = Ticket(url:url,key:kind+":"+token,bytes:bytes,shape:shape,persistent:persistent,striped:striped && kind=="texture")
        return url.absoluteString
    }

    func cancel(_ url: URL?) {
        if ticket?.url == url { ticket = nil }
    }

    func upload(device: MTLDevice, url: URL, data: Data?) throws -> String {
        guard var current = ticket, current.url == url else { throw Failure("Expired native upload") }
        ticket = nil
        let shape = current.shape
        let rows = current.striped ? min(shape[1]-current.row,NativeBridge.stripeBytes/(shape[0]*4)) : 0
        let expected = current.striped ? rows*shape[0]*4 : current.bytes
        guard let data, data.count == expected else { throw Failure("Incomplete native upload") }
        try check(current.bytes)
        if shape.count == 2 {
            let w = shape[0], h = shape[1]
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:w,height:h,mipmapped:false)
            descriptor.usage = [.shaderRead,.pixelFormatView]
            descriptor.storageMode = .shared
            let begin=ProcessInfo.processInfo.systemUptime
            defer { uploadMS += (ProcessInfo.processInfo.systemUptime-begin)*1000 }
            let texture: MTLTexture
            if let partial=current.partial {
                texture=partial
            } else if !current.persistent, let i=spare.firstIndex(where:{ $0.width==w && $0.height==h && $0.device.registryID==device.registryID }) {
                texture=spare.remove(at:i)
                // Even if purged, replace() below writes the complete region.
                texture.setPurgeableState(.nonVolatile)
                reused+=1
            } else {
                spare.removeAll()
                guard let fresh=device.makeTexture(descriptor:descriptor) else { throw Failure("Cannot allocate input texture") }
                texture=fresh
            }
            data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                texture.replace(region:MTLRegionMake2D(0,current.row,w,current.striped ? rows : h),mipmapLevel:0,withBytes:raw.baseAddress!,bytesPerRow:w*4)
            }
            // Each continuation consumes its own one-use URL. Never expose a
            // partial texture or count it as a second upload.
            if current.striped && current.row+rows<h {
                current.row+=rows
                current.partial=texture
                current.url=URL(string:"ivsurface://local/input/"+UUID().uuidString)!
                ticket=current
                return current.url.absoluteString
            }
            register(texture,key:current.key,bytes:current.bytes,persistent:current.persistent)
            uploads += 1
        } else {
            meshes[current.key] = try data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                var cursor = 0
                func next() -> Float {
                    defer { cursor += 4 }
                    return raw.loadUnaligned(fromByteOffset:cursor,as:Float.self)
                }
                func triples() -> [SIMD3<Float>] {
                    (0..<shape[0]).map { _ in SIMD3<Float>(next(),next(),next()) }
                }
                let positions = triples()
                let normals = shape[2] == 1 ? triples() : nil
                let uv = shape[3] == 1 ? (0..<shape[0]).map { _ in SIMD2<Float>(next(),next()) } : nil
                let indices = (0..<shape[1]).map { _ -> UInt32 in
                    defer { cursor += 4 }
                    return raw.loadUnaligned(fromByteOffset:cursor,as:UInt32.self)
                }
                let mesh = RealityInput.Mesh(positions:positions,indices:indices,normals:normals,uv:uv)
                try mesh.validate()
                return mesh
            }
            importedMeshes += 1
        }
        allocated += current.bytes
        uploadedBytes += current.bytes
        peak = max(peak,allocated)
        return current.key
    }

    func commands(_ device: MTLDevice) throws -> MTLCommandBuffer {
        if queue == nil { queue = device.makeCommandQueue() }
        guard let command = queue?.makeCommandBuffer() else { throw Failure("Cannot create texture commands") }
        return command
    }

    func copy(_ source: MTLTexture, to dest: MTLTexture, using command: MTLCommandBuffer) throws {
        guard source.width == dest.width, source.height == dest.height,
              source.device.registryID == dest.device.registryID else { throw Failure("Incompatible native textures") }
        // Preserve the original sRGB bytes, changing only their sampling view.
        let view = source.pixelFormat == dest.pixelFormat ? source : source.makeTextureView(pixelFormat:dest.pixelFormat)
        guard let view, let encoder = command.makeBlitCommandEncoder() else { throw Failure("Cannot copy native texture") }
        encoder.copy(from:view,sourceSlice:0,sourceLevel:0,sourceOrigin:.init(x:0,y:0,z:0),
                     sourceSize:.init(width:dest.width,height:dest.height,depth:1),
                     to:dest,destinationSlice:0,destinationLevel:0,destinationOrigin:.init(x:0,y:0,z:0))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw Failure("Native texture copy failed") }
    }

    func snapshot(_ source: MTLTexture, persistent: Bool = false) throws -> String {
        let size = source.width*source.height*4
        try check(size)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:source.width,
                                                            height:source.height,mipmapped:false)
        desc.usage = [.shaderRead,.pixelFormatView]
        desc.storageMode = .private
        guard let dest = source.device.makeTexture(descriptor:desc) else { throw Failure("Cannot allocate native texture") }
        try copy(source,to:dest,using:commands(source.device))
        let key = "texture:"+UUID().uuidString
        register(dest,key:key,bytes:size,persistent:persistent)
        allocated += size
        snapshots += 1
        peak = max(peak,allocated)
        return key
    }
}
