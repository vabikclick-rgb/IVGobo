import Foundation
import Darwin
import simd

/// One self-contained glTF 2 binary. No resource named by the file is opened here.
struct GLBModel {
    typealias Object = [String: Any]
    struct Issue: Error, CustomStringConvertible {
        let description: String
        init(_ reason: String) { description = reason }
    }
    static let limit = 128 * 1024 * 1024
    let data: Data
    private let json: Object
    private let compression: GLBCompression
    var usesBasis: Bool { compression.usesBasis }
    static func validName(_ name: String) -> Bool {
        name.lowercased().hasSuffix(".glb") && !name.hasPrefix(".") &&
        name.utf8.count <= 255 && !name.contains("/") && !name.contains("\\") &&
        !name.contains(":") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func list(_ directory: URL) throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { name in
            guard validName(name) else { return false }
            var info = stat()
            return lstat(directory.appendingPathComponent(name).path, &info) == 0 &&
                info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
        }
        guard names.count <= 512 else { throw Issue("Over 512 models. Use a smaller project folder.") }
        return names.sorted()
    }

    static func url(for name: String) -> String {
        let valid = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")
        return "ivasset://project/" + (name.addingPercentEncoding(withAllowedCharacters: valid) ?? "")
    }

    init(url: URL) throws {
        guard url.isFileURL, Self.validName(url.lastPathComponent) else {
            throw Issue("Choose a visible .glb file.")
        }
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Issue("Cannot open the GLB file. Check its name and location.") }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              (20...Self.limit).contains(Int(info.st_size)),
              let bytes = try stream.read(upToCount: Int(info.st_size)), bytes.count == info.st_size else {
            throw Issue("Expected a regular GLB file up to 128 MiB without links.")
        }
        // An in-place write can change the contents even with the same
        // descriptor and length. Reject an unstable initial snapshot.
        var after = stat()
        guard fstat(fd, &after) == 0, info.st_size == after.st_size,
              info.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              info.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              info.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw Issue("GLB changed while reading: " + url.lastPathComponent)
        }
        try self.init(bytes: bytes)
    }

    init(bytes: Data) throws {
        func word(_ offset: Int) -> Int {
            bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        }
        guard (20...Self.limit).contains(bytes.count), word(0) == 0x46546c67, word(4) == 2,
              word(8) == bytes.count, word(16) == 0x4e4f534a else {
            throw Issue("Invalid GLB 2.0 header or file length.")
        }
        let end = 20 + word(12)
        guard end <= bytes.count, end % 4 == 0, end <= 16 * 1024 * 1024 + 20,
              let root = try? JSONSerialization.jsonObject(with: bytes.subdata(in: 20..<end)) as? Object,
              (root["asset"] as? Object)?["version"] as? String == "2.0" else {
            throw Issue("Expected glTF 2.0 metadata up to 16 MiB.")
        }
        var pos = end, binary: Int?
        while pos < bytes.count {
            guard pos + 8 <= bytes.count else { throw Issue("Incomplete GLB chunk.") }
            let length = word(pos), tag = word(pos + 4)
            guard length % 4 == 0, pos + 8 + length <= bytes.count, tag != 0x4e4f534a else {
                throw Issue("Invalid GLB chunk length or order.")
            }
            if tag == 0x004e4942 {
                guard pos == end else { throw Issue("Expected one binary chunk after JSON.") }
                binary = length
            }
            pos += length + 8
        }
        for key in ["buffers","bufferViews","images","nodes","scenes","accessors","materials",
                    "meshes","skins","animations","textures","cameras"] {
            if let raw = root[key], !(raw is [Object]) { throw Issue("Invalid GLB collection: " + key) }
        }
        let buffers = root["buffers"] as? [Object] ?? []
        let images = root["images"] as? [Object] ?? []
        guard buffers.allSatisfy({ $0["uri"] == nil }),
              images.allSatisfy({ image in
                  if let uri = image["uri"] as? String {
                      return image["bufferView"] == nil && [GLBCompression.prefix, "data:image/png;base64,", "data:image/jpeg;base64,", "data:image/webp;base64,"]
                          .contains(where: { uri.hasPrefix($0) })
                  }
                  return image["uri"] == nil && image["bufferView"] != nil
              }) else { throw Issue("Use a self-contained GLB with embedded buffers and textures. External files are disabled.") }
        let size = buffers.first?["byteLength"] as? Int ?? 0
        guard size >= 0, (binary ?? 0) >= size, (binary ?? 0) - size <= 3 else {
            throw Issue("The GLB binary buffer is missing or truncated.")
        }
        let views = root["bufferViews"] as? [Object] ?? []
        for image in images {
            if let value = image["bufferView"], (value as? Int).map({ views.indices.contains($0) }) != true {
                throw Issue("A GLB texture references a missing buffer view.")
            }
        }
        compression = try GLBCompression(root,bytes:bytes,start:end+8,size:size)
        data = bytes
        json = root
    }

    func copy(into directory: URL, name: String) throws {
        guard Self.validName(name) else { throw Issue("Invalid model filename.") }
        let dest = directory.appendingPathComponent(name)
        let temp = directory.appendingPathComponent(".\(UUID().uuidString).glb")
        try data.write(to: temp, options: .withoutOverwriting)
        guard Darwin.renamex_np(temp.path, dest.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temp)
            if code != EEXIST { throw POSIXError(POSIXErrorCode(rawValue:code) ?? .EIO) }
            throw Issue("Cannot add the model. Check permissions or choose a different filename.")
        }
    }

    /// Paged technical metadata. Never return arbitrary extras, URIs or embedded payloads.
    func report(name: String, offset: Int = 0, count: Int = 32) -> Object {
        func objects(_ key: String) -> [Object] { json[key] as? [Object] ?? [] }
        let nodes = objects("nodes"), meshes = objects("meshes"), materials = objects("materials")
        let accessors = objects("accessors"), skins = objects("skins"), animations = objects("animations")
        let cameras = objects("cameras"), textures = objects("textures"), images = objects("images")
        let scenes = objects("scenes")
        func accessor(_ value: Any?) -> Object? {
            guard let i = value as? Int, accessors.indices.contains(i) else { return nil }
            return accessors[i]
        }
        func page(_ list: [Object], fields: (Object) -> Object) -> [Object] {
            list.indices.dropFirst(offset).prefix(count).map { i in
                var record = fields(list[i])
                record["index"] = i
                record["name"] = String((list[i]["name"] as? String ?? "").prefix(160))
                return record
            }
        }
        var result: Object = ["file":name, "url":Self.url(for: name), "bytes": data.count,
            "format":"glTF 2.0 binary", "units":"meters", "up":"+Y", "handedness":"right",
            "offset":offset, "limit":count, "scene":json["scene"] as? Int ?? 0,
            "counts":["nodes":nodes.count, "meshes":meshes.count, "skins":skins.count,
                      "animations":animations.count, "materials":materials.count, "textures":textures.count,
                      "images":images.count, "cameras":cameras.count, "scenes":scenes.count]]
        result["compression"] = compression.metadata
        result["nodes"] = page(nodes) { node in
            var entry: Object = [:]
            for key in ["mesh","skin","camera"] { entry[key] = node[key] as? Int }
            let children = node["children"] as? [Int] ?? []
            entry["children"] = Array(children.prefix(64))
            entry["childCount"] = children.count
            return entry
        }
        result["meshes"] = page(meshes) { mesh in
            let parts = mesh["primitives"] as? [Object] ?? []
            let ids = parts.compactMap { $0["material"] as? Int }
            let vertices = parts.compactMap { accessor(($0["attributes"] as? Object)?["POSITION"])?["count"] as? Int }
            return ["primitives":parts.count, "materials":Array(Set(ids).sorted().prefix(64)),
                    "vertexCounts":Array(vertices.prefix(64))]
        }
        result["materials"] = page(materials) { m in
            let pbr = m["pbrMetallicRoughness"] as? Object ?? [:]
            var entry: Object = ["metallic":pbr["metallicFactor"] as? Double ?? 1,
                             "roughness":pbr["roughnessFactor"] as? Double ?? 1,
                             "baseColor":Array((pbr["baseColorFactor"] as? [Double] ?? [1,1,1,1]).prefix(4)),
                             "alphaMode":String((m["alphaMode"] as? String ?? "OPAQUE").prefix(12)),
                             "doubleSided":m["doubleSided"] as? Bool ?? false]
            for key in ["baseColorTexture","metallicRoughnessTexture","normalTexture","emissiveTexture","occlusionTexture"] {
                entry[key] = ((pbr[key] ?? m[key]) as? Object)?["index"] as? Int
            }
            return entry
        }
        result["textures"] = page(textures) { t in
            let basis = (t["extensions"] as? Object)?[GLBCompression.basis] as? Object
            return ["image":basis?["source"] as? Int ?? t["source"] as? Int ?? -1]
        }
        result["images"] = page(images) { i in ["type":String((i["mimeType"] as? String ?? "embedded").prefix(48))] }
        if var rows = result["images"] as? [Object] {
            for i in rows.indices {
                if let properties = compression.image(i+offset) {
                    rows[i].merge(properties) { _,new in new }
                    rows[i]["type"] = "image/ktx2"
                }
            }
            result["images"] = rows
        }
        result["cameras"] = page(cameras) { c in ["type":String((c["type"] as? String ?? "unknown").prefix(32))] }
        result["skins"] = page(skins) { s in
            let ids = s["joints"] as? [Int] ?? []
            return ["jointCount":ids.count,"joints":Array(ids.prefix(128))]
        }
        result["animations"] = page(animations) { a in
            let times = (a["samplers"] as? [Object] ?? []).compactMap {
                (accessor($0["input"])?["max"] as? [Double])?.first
            }
            let channels = a["channels"] as? [Object] ?? []
            var row: Object = ["channels":channels.count]
            row["durationSeconds"] = times.max()
            return row
        }
        let index = json["scene"] as? Int ?? 0
        if scenes.indices.contains(index), let starts = scenes[index]["nodes"] as? [Int] {
            result["restBounds"] = bounds(starts, nodes: nodes, meshes: meshes, accessor: accessor)
        }
        return result
    }

    /// Transform the eight corners of each POSITION range into scene space.
    /// This is an estimate before skinning, morphs and animation.
    private func bounds(_ roots: [Int], nodes: [Object], meshes: [Object],
                        accessor: (Any?) -> Object?) -> Object? {
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        var visited = Set<Int>()
        var pending = roots.map { ($0, matrix_identity_float4x4) }
        var boxes = 0
        while let (i,parent) = pending.popLast() {
            guard nodes.indices.contains(i), visited.insert(i).inserted else { return nil }
            let node = nodes[i]
            var local = matrix_identity_float4x4
            if let m = (node["matrix"] as? [Double])?.map(Float.init), m.count == 16 {
                for k in 0..<16 { local[k/4][k%4] = m[k] }
            } else {
                if let r = (node["rotation"] as? [Double])?.map(Float.init), r.count == 4 {
                    local = simd_float4x4(simd_quatf(ix:r[0],iy:r[1],iz:r[2],r:r[3]))
                }
                if let s = (node["scale"] as? [Double])?.map(Float.init), s.count == 3 {
                    for k in 0..<3 { local[k] *= s[k] }
                }
                if let t = (node["translation"] as? [Double])?.map(Float.init), t.count == 3 {
                    local[3] = SIMD4(t[0],t[1],t[2],1)
                }
            }
            let world = parent * local
            for child in node["children"] as? [Int] ?? [] { pending.append((child,world)) }
            guard let mesh = node["mesh"] as? Int, meshes.indices.contains(mesh) else { continue }
            for part in meshes[mesh]["primitives"] as? [Object] ?? [] {
                boxes += 1
                guard boxes <= 100_000, let p = accessor((part["attributes"] as? Object)?["POSITION"]),
                      let a = (p["min"] as? [Double])?.map(Float.init), let b = (p["max"] as? [Double])?.map(Float.init), a.count == 3, b.count == 3 else { return nil }
                for corner in 0..<8 {
                    let v = world * SIMD4(corner&1 == 0 ? a[0]:b[0],corner&2 == 0 ? a[1]:b[1],
                                          corner&4 == 0 ? a[2]:b[2],1)
                    let point = SIMD3(v.x,v.y,v.z)
                    low = simd_min(low,point)
                    high = simd_max(high,point)
                }
            }
        }
        let size = high - low
        guard boxes > 0, size.x.isFinite, size.y.isFinite, size.z.isFinite else { return nil }
        return ["estimate":"Node transforms and position ranges before skinning or morphs",
                "size":[size.x,size.y,size.z], "min":[low.x,low.y,low.z], "max":[high.x,high.y,high.z]]
    }
}
