import Foundation
import ImageIO

/// Check the compressed input ranges and declared expansion before serving
/// project bytes to WebKit. No allocation is based on a claimed decoded size.
struct GLBCompression {
    typealias Object = GLBModel.Object
    typealias Issue = GLBModel.Issue
    static let mesh = ["EXT_meshopt_compression","KHR_meshopt_compression"]
    static let draco = "KHR_draco_mesh_compression"
    static let basis = "KHR_texture_basisu"
    static let known = Set(mesh + [draco,basis])
    private static let budget = 384 << 20
    private var decoded = 0
    private var codecBytes = 0
    private var found = Set<String>()
    private var required = Set<String>()
    private var maps = [Int:Object]()
    var usesBasis: Bool { !maps.isEmpty }

    var metadata: Object {
        ["used":found.sorted(), "required":required.sorted(), "optional":found.subtracting(required).sorted(),
         "localDecoders":Self.known.sorted(), "estimatedDecodedBytes":codecBytes,
         "estimatedTotalDecodedBytes":decoded]
    }
    func image(_ index: Int) -> Object? { maps[index] }

    private mutating func charge(_ size: Int) throws {
        guard size >= 0, size <= Self.budget - decoded else {
            throw Issue("GLB exceeds the 384 MiB decoded data budget.")
        }
        decoded += size
    }

    static func span(_ o: Object, within limit: Int) throws -> Range<Int> {
        guard let offset = (o["byteOffset"] ?? 0) as? Int, let length = o["byteLength"] as? Int,
              offset >= 0, offset <= limit, length > 0, length <= limit-offset else {
            throw Issue("A GLB buffer view is outside its buffer.")
        }
        return offset..<(offset+length)
    }

    init(_ root: Object, bytes: Data, start: Int, size: Int) throws {
        let buffers = root["buffers"] as? [Object] ?? []
        let views = root["bufferViews"] as? [Object] ?? []
        let images = root["images"] as? [Object] ?? []
        let accessors = root["accessors"] as? [Object] ?? []
        let used = Self.known.intersection(root["extensionsUsed"] as? [String] ?? [])
        required = Self.known.intersection(root["extensionsRequired"] as? [String] ?? [])
        guard required.isSubset(of:used) else { throw Issue("A required compression extension is not declared in extensionsUsed.") }
        var lengths = [size], virtual = Set<Int>(), packed = Set<Int>()
        for extra in buffers.dropFirst() {
            guard !required.isDisjoint(with:Self.mesh), let n = extra["byteLength"] as? Int,
                  (1...Self.budget).contains(n) else { throw Issue("Only Meshopt placeholders may follow the binary buffer.") }
            lengths.append(n)
        }
        for (index,view) in views.enumerated() {
            guard let buffer = view["buffer"] as? Int, lengths.indices.contains(buffer) else {
                throw Issue("Missing GLB buffer.")
            }
            let region = try Self.span(view,within:lengths[buffer])
            let ext = view["extensions"] as? Object ?? [:]
            let codecs = Self.mesh.filter { ext[$0] != nil }
            guard let codec = codecs.first else {
                guard buffer == 0 else { throw Issue("Only compressed views can use a Meshopt placeholder.") }
                continue
            }
            guard codecs.count == 1, let c = ext[codec] as? Object, c["buffer"] as? Int == 0,
                  let stride = c["byteStride"] as? Int, (1...256).contains(stride),
                  let count = c["count"] as? Int, count > 0, count <= Self.budget/stride,
                  count*stride == region.count, (view["byteStride"] ?? stride) as? Int == stride,
                  let mode = c["mode"] as? String, let filter = (c["filter"] ?? "NONE") as? String else {
                throw Issue("Invalid Meshopt size, stride or compressed buffer.")
            }
            let source = try Self.span(c,within:size)
            guard buffer == 0 ? !region.overlaps(source) : required.contains(codec) else {
                throw Issue("Missing or overlapping Meshopt fallback data.")
            }
            let header = bytes[start+source.lowerBound]
            switch mode {
            case "ATTRIBUTES":
                guard stride % 4 == 0, header == 0xa0 || header == 0xa1,
                      filter == "NONE" || filter == "EXPONENTIAL" ||
                      (filter == "QUATERNION" && stride == 8) ||
                      ((filter == "OCTAHEDRAL" || (filter == "COLOR" && codec == Self.mesh[1])) && [4,8].contains(stride))
                else { throw Issue("Invalid Meshopt attribute encoding.") }
            case "TRIANGLES","INDICES":
                guard [2,4].contains(stride), filter == "NONE", mode != "TRIANGLES" || count % 3 == 0,
                      header >> 4 == (mode == "TRIANGLES" ? 0xe : 0xd)
                else { throw Issue("Invalid Meshopt index encoding.") }
            default: throw Issue("Unknown Meshopt compression mode.")
            }
            try charge(region.count)
            if buffer != 0 { virtual.insert(buffer) }
            found.insert(codec)
            packed.insert(index)
        }
        guard virtual.count == lengths.count-1 else { throw Issue("Unused GLB placeholder buffer.") }

        func raw(_ value: Any?) throws -> Range<Int> {
            guard let i = value as? Int, views.indices.contains(i), !packed.contains(i) else {
                throw Issue("Expected an embedded binary view for compressed data.")
            }
            let span = try Self.span(views[i],within:size)
            return (start+span.lowerBound)..<(start+span.upperBound)
        }
        var dracoAccessors = Set<Int>()
        for mesh in root["meshes"] as? [Object] ?? [] {
            for prim in mesh["primitives"] as? [Object] ?? [] {
                guard let value = (prim["extensions"] as? Object)?[Self.draco] else { continue }
                guard let d = value as? Object, let fields = d["attributes"] as? [String:Int],
                      !fields.isEmpty, fields.values.allSatisfy({ (0...65535).contains($0) }),
                      let attrs = prim["attributes"] as? [String:Int], let pos = attrs["POSITION"],
                      accessors.indices.contains(pos), let n = accessors[pos]["count"] as? Int, n > 0,
                      n <= Self.budget/12 else { throw Issue("Invalid Draco attributes or vertex count.") }
                let block = try raw(d["bufferView"])
                guard block.count > 11, bytes[block].starts(with:"DRACO".utf8), bytes[block.lowerBound+7] == 1 else {
                    throw Issue("Invalid Draco mesh header.")
                }
                for key in fields.keys {
                    guard let i = attrs[key], accessors.indices.contains(i), accessors[i]["count"] as? Int == n,
                          let type = accessors[i]["type"] as? String,
                          let width = ["SCALAR":1,"VEC2":2,"VEC3":3,"VEC4":4][type],
                          required.contains(Self.draco) || accessors[i]["bufferView"] != nil
                    else { throw Issue("Invalid Draco accessor or missing fallback.") }
                    dracoAccessors.insert(i)
                    try charge(n*width*4)
                }
                if let index = prim["indices"] {
                    guard let i = index as? Int, accessors.indices.contains(i), let count = accessors[i]["count"] as? Int,
                          count > 0, count <= Self.budget/4, accessors[i]["type"] as? String == "SCALAR",
                          required.contains(Self.draco) || accessors[i]["bufferView"] != nil
                    else { throw Issue("Invalid Draco index accessor or missing fallback.") }
                    dracoAccessors.insert(i)
                    try charge(count*4)
                }
                found.insert(Self.draco)
            }
        }

        for texture in root["textures"] as? [Object] ?? [] {
            guard let value = (texture["extensions"] as? Object)?[Self.basis] else { continue }
            guard let ext = value as? Object, let i = ext["source"] as? Int, images.indices.contains(i),
                  required.contains(Self.basis) || ((texture["source"] as? Int).map { images.indices.contains($0) && $0 != i } ?? false)
            else { throw Issue("Invalid KTX2 source or missing fallback image.") }
            found.insert(Self.basis)
            if maps[i] != nil { continue }
            let image = images[i]
            if let uri = image["uri"] as? String, uri.hasPrefix(Self.prefix),
               let data = Data(base64Encoded:String(uri.dropFirst(Self.prefix.count))) {
                maps[i] = try inspectKTX(data)
            } else {
                guard image["mimeType"] as? String == "image/ktx2" else { throw Issue("Expected image/ktx2 for Basis.") }
                maps[i] = try inspectKTX(bytes[try raw(image["bufferView"])])
            }
        }
        guard found.isSubset(of:used), required.isSubset(of:found) else {
            throw Issue("GLB compression declarations do not match the stored data.")
        }
        // Preserve the codec-only estimate used by existing clients.
        codecBytes = decoded
        func fits(_ item: Object, count: Int, width: Int, sparse: Bool) -> Bool {
            guard let i = item["bufferView"] as? Int, views.indices.contains(i),
                  let offset = (item["byteOffset"] ?? 0) as? Int, offset >= 0,
                  let len = views[i]["byteLength"] as? Int, offset <= len,
                  let stride = (views[i]["byteStride"] ?? width) as? Int,
                  (width...256).contains(stride), !sparse || stride == width else { return false }
            return (count-1)*stride+width <= len-offset
        }
        for (index,a) in accessors.enumerated() {
            guard let count = a["count"] as? Int, (1...Self.budget).contains(count),
                  let type = a["type"] as? String,
                  let elements = ["SCALAR":1,"VEC2":2,"VEC3":3,"VEC4":4,"MAT2":4,"MAT3":9,"MAT4":16][type],
                  let component = a["componentType"] as? Int,
                  let unit = [5120:1,5121:1,5122:2,5123:2,5125:4,5126:4][component],
                  count <= Self.budget/(elements*unit) else { throw Issue("Invalid GLB accessor or decoded size.") }
            let width = elements*unit
            if a["bufferView"] != nil && !fits(a,count:count,width:width,sparse:false) {
                throw Issue("GLB accessor is outside its view.")
            }
            let packedView = (a["bufferView"] as? Int).map { packed.contains($0) } ?? false
            if !packedView && !dracoAccessors.contains(index) { try charge(count*width) }
            if let value = a["sparse"] {
                guard let sparse = value as? Object, let n = sparse["count"] as? Int, (1...count).contains(n),
                      let indices = sparse["indices"] as? Object, let values = sparse["values"] as? Object,
                      let type = indices["componentType"] as? Int,
                      let size = [5121:1,5123:2,5125:4][type],
                      fits(indices,count:n,width:size,sparse:true), fits(values,count:n,width:width,sparse:true)
                else { throw Issue("Invalid sparse GLB accessor.") }
                // Three clones the base array before applying sparse values.
                if a["bufferView"] != nil { try charge(count*width) }
                try charge(n*(size+width))
            }
        }
        // Read only metadata. An undecodable unused fallback must not block
        // the model. The adapter reports actual failures on assignment.
        var estimates = [Range<Int>:Int]()
        for (index,image) in images.enumerated() where maps[index] == nil {
            if let uri = image["uri"] as? String, let comma = uri.firstIndex(of:","),
               let data = Data(base64Encoded:String(uri[uri.index(after:comma)...])) {
                try charge(Self.rasterBytes(data))
            } else if let view = image["bufferView"] as? Int, !packed.contains(view) {
                let range = try raw(view)
                let estimate = estimates[range] ?? Self.rasterBytes(bytes[range])
                estimates[range] = estimate
                try charge(estimate)
            }
        }
    }

    private static func rasterBytes(_ data: Data) -> Int {
        // An incomplete payload can still advertise large dimensions before ImageIO accepts the image.
        if data.count >= 24, data.starts(with:[137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]) {
            let dimensions = data.dropFirst(16).prefix(8)
            let w = dimensions.prefix(4).reduce(0) { $0 * 256 + Int($1) }
            let h = dimensions.suffix(4).reduce(0) { $0 * 256 + Int($1) }
            guard w > 0, h > 0, w <= budget/4/h else { return budget+1 }
            return w*h*4
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return 0 }
        guard width <= budget/4/height else { return budget+1 }
        return width*height*4
    }

    static let prefix = "data:image/ktx2;base64,"
    private mutating func inspectKTX(_ data: Data) throws -> Object {
        let start = data.startIndex
        func u32(_ i:Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:i,as:UInt32.self))) }
        }
        func u64(_ i:Int) -> Int { u32(i+4) == 0 ? u32(i) : -1 }
        func fits(_ offset:Int,_ length:Int) -> Bool { offset >= 0 && offset <= data.count && length >= 0 && length <= data.count-offset }
        guard data.count >= 104, data.starts(with:[0xab,0x4b,0x54,0x58,0x20,0x32,0x30,0xbb,0x0d,0x0a,0x1a,0x0a]),
              u32(12) == 0, u32(16) == 1, u32(28) == 0, u32(32) == 0, u32(36) == 1
        else { throw Issue("Expected a 2D KTX2/Basis image.") }
        let w = u32(20), h = u32(24), levels = u32(40), scheme = u32(44), dfd = u32(48)
        guard (1...8192).contains(w), (1...8192).contains(h), levels >= 1,
              levels <= Int.bitWidth-max(w,h).leadingZeroBitCount, 80+levels*24 <= data.count,
              dfd >= 80+levels*24, u32(52) >= 28, fits(dfd,u32(52)),
              fits(u32(56),u32(60)), fits(u64(64),u64(72)) else { throw Issue("Invalid KTX2 dimensions or metadata ranges.") }
        let model = data[start+dfd+12]
        guard (model == 163 && scheme == 1 && u64(72) > 0) || (model == 166 && [0,2].contains(scheme))
        else { throw Issue("Expected ETC1S or UASTC in the KTX2 texture.") }
        for i in 0..<levels {
            let p = 80+i*24, length = u64(p+8)
            let width = max(1,w>>i), height = max(1,h>>i)
            let blockBytes = ((width+3)/4)*((height+3)/4)*16
            guard u64(p) >= 80+levels*24, length > 0, fits(u64(p),length),
                  model == 163 ? u64(p+16) == 0 : u64(p+16) == blockBytes,
                  scheme != 0 || length == blockBytes else { throw Issue("Invalid KTX2 mip level.") }
            try charge(width*height*4)
        }
        return ["encoding":model == 163 ? "ETC1S" : "UASTC","width":w,"height":h,"levels":levels,
                "transfer":data[start+dfd+14] == 2 ? "sRGB" : "linear"]
    }
}
