import Foundation
import Darwin
import CryptoKit

/// Ranges use the scene's absolute frame clock. Their concatenation is the
/// output clock, unless the caller explicitly requests separate files.
struct RenderOptions {
    struct Span {
        let start, length: Int
        var end: Int { start + length }
        var json: JSON { ["start_frame":start,"frames":length] }
    }
    let spans: [Span]
    let split: Bool
    let layers: [String]
    let media: [String]
    let audio: [AudioOptions.Track]
    let underlay: String?
    let color: String
    let inputLUT: String?
    let allow8Bit: Bool
    let modelHashes: [String:String]
    let params: JSON
    let mbps: Double?
    let profile: Bool
    let payload: String
    var total: Int { spans.reduce(0) { $0 + $1.length } }
    var start: Int { spans[0].start }
    var end: Int { spans.last!.end }
    var groups: Int { split ? spans.count : 1 }
    var outputs: Int { groups * (layers.count + 1) }
    var custom: Bool { spans.count > 1 || !layers.isEmpty }
    static let keys = ["underlay","color","input_lut","audio","allow_8bit","params","media","layers","split","profile","ranges","model_hashes"]
    static func parseRanges(_ raw: Any) throws -> [Span] {
        guard let rows = raw as? [JSON], (1...64).contains(rows.count) else {
            throw Failure("Use 1 to 64 ranges")
        }
        var spans = [Span]()
        for row in rows {
            guard row.count == 2, let start = integer(row["start_frame"]), let n = integer(row["frames"]),
                  (1...1_000_000).contains(n), start >= (spans.last?.end ?? 0), start <= 1_000_000 - n
            else { throw Failure("Use ordered, non-overlapping ranges with start_frame and frames within 1000000") }
            spans.append(Span(start:start,length:n))
        }
        return spans
    }
    init(_ args: JSON) throws {
        if let ranges = args["ranges"] {
            guard args["start_frame"] == nil && args["frames"] == nil && args["frame"] == nil else {
                throw Failure("Use ranges alone instead of frame, frames or start_frame")
            }
            spans = try Self.parseRanges(ranges)
        } else if let frame = integer(args["frame"]) {
            guard (0...999999).contains(frame), args["frames"] == nil, args["start_frame"] == nil,
                  args["format"] == nil else { throw Failure("Use frame alone for PNG") }
            spans = [Span(start:frame,length:1)]
        } else {
            guard let n = integer(args["frames"]), (1...1_000_000).contains(n),
                  let start = integer(args["start_frame"] ?? 0), (0...(1_000_000 - n)).contains(start)
            else { throw Failure("Choose frame, frames with optional start_frame, or ranges") }
            spans = [Span(start:start,length:n)]
        }
        let codec = args["format"] as? String ?? (args["underlay"] == nil ? "h264" : "hevc10")
        if let value = args["mbps"] {
            guard args["frame"] == nil, ["h264","hevc10"].contains(codec),
                  let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  H264Rate.valid(number.doubleValue) else {
                throw Failure("mbps requires H.264 or HEVC video and a positive target up to 2147.483647 Mbps")
            }
            mbps = number.doubleValue
        } else { mbps = nil }
        split = args["split"] as? Bool ?? false
        profile = args["profile"] as? Bool ?? false
        guard !split || args["ranges"] != nil else { throw Failure("split requires ranges") }
        guard let names = (args["layers"] ?? [String]()) as? [String], names.count <= 4,
              Set(names.map{$0.lowercased()}).count == names.count,
              names.allSatisfy({$0.range(of:"^[A-Za-z0-9_-]{1,32}\\z", options:.regularExpression) != nil}),
              let inputs = (args["media"] ?? [String]()) as? [String], inputs.count <= 32,
              Set(inputs).count == inputs.count, let params = (args["params"] ?? JSON()) as? JSON else {
            throw Failure("Expected a JSON params object, up to 32 media names and up to 4 unique layer IDs (1-32 ASCII letters, digits, _ or -)")
        }
        for file in inputs { try LocalMedia.validate(file) }
        guard let hashes = (args["model_hashes"] ?? [String:String]()) as? [String:String],
              hashes.count <= 32, hashes.allSatisfy({ GLBModel.validName($0.key) && ClipOrigin.validDigest($0.value) })
        else { throw Failure("Expected up to 32 GLB filenames with SHA-256 digests") }
        modelHashes = hashes
        layers = names
        media = inputs
        underlay = args["underlay"] as? String
        color = args["color"] as? String ?? "bt709"
        inputLUT = args["input_lut"] as? String
        if args["color"] != nil || args["underlay"] != nil || args["input_lut"] != nil {
            guard args["frame"] == nil, ExportFormat(rawValue:codec)?.precision == true,
                  ["bt709","pq","hlg"].contains(color), args["color"] == nil || args["color"] is String
            else { throw Failure("Use bt709, pq or hlg with HEVC Main 10 or ProRes") }
        }
        if args["underlay"] != nil {
            guard let name=underlay, inputs.contains(name),
                  ["video","image"].contains(LocalMedia.kind(name) ?? "") else {
                throw Failure("Select an underlay image or movie listed in media")
            }
        }
        if args["input_lut"] != nil {
            guard let name=inputLUT, inputs.contains(name), name.lowercased().hasSuffix(".cube"),
                  let plate=underlay, LocalMedia.kind(plate)=="video", color=="bt709" else {
                throw Failure("Select a 3D .cube file in media for a video underlay with BT.709 output")
            }
        }
        allow8Bit = args["allow_8bit"] as? Bool ?? false
        audio = try AudioOptions.parse(args["audio"], media:inputs)
        guard audio.isEmpty || (args["frame"] == nil && codec != "dxv3" && codec != "webp") else {
            throw Failure("Sound requires H.264, HEVC or ProRes video")
        }
        self.params = params
        let raw = try JSONSerialization.data(withJSONObject:args.filter{Self.keys.contains($0.key)},options:[.sortedKeys,.withoutEscapingSlashes])
        guard raw.count <= 48*1024 else { throw Failure("Render options exceed 48 KiB") }
        payload = String(decoding:raw,as:UTF8.self)
        guard outputs <= 64 else { throw Failure("Limit: 64 files per render including layers") }
    }
    func suffix(group: Int, channel: Int) -> String {
        (group == 0 ? "" : "-part\(group+1)") + (channel == 0 ? "" : "-layer-"+layers[channel-1])
    }
    var suffixes: [String] {
        (0..<groups).flatMap { g in (0...layers.count).map { suffix(group:g,channel:$0) } }
    }
    func names(_ main: String) throws -> [String] {
        let path = main as NSString
        return try suffixes.map { suffix in
            let name = suffix.isEmpty ? main : path.deletingPathExtension + suffix + "." + path.pathExtension
            guard name.utf8.count <= 220 || suffix.isEmpty else { throw Failure("Shorten the output name for additional files") }
            return name
        }
    }
    func ranges(group: Int) -> [Span] { split ? [spans[group]] : spans }
    func receiptKey(_ sceneKey: String, models: [String:String]) throws -> String {
        guard !models.isEmpty || !audio.isEmpty else { return sceneKey }
        let tracks: [JSON] = audio.map { ["file":$0.file,"track":$0.track,"gain":$0.gain,"offset":$0.offset] }
        let fields: JSON = ["scene":sceneKey, "models":models, "audio":tracks]
        return ModuleCatalog.digest(try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys,.withoutEscapingSlashes]))
    }

    func cacheKey(_ stamps:[String:String]) throws -> String {
        guard !params.isEmpty || !stamps.isEmpty || !layers.isEmpty else { return "" }
        var cache:JSON = ["params":params,"media":stamps,"layers":layers]
        cache["allow_8bit"]=allow8Bit
        cache["underlay"]=underlay
        cache["input_lut"]=inputLUT
        if color != "bt709" { cache["color"]=color }
        let bytes = try JSONSerialization.data(withJSONObject:cache,options:[.sortedKeys,.withoutEscapingSlashes])
        return ModuleCatalog.digest(bytes)
    }
}

/// A small file attribute follows local renames without relying on a job log.
/// Treat imported attributes as untrusted metadata, never as file access grants.
// Keep a bounded history in the project. Never trust a filename alone after transfer.
struct PortableMovie: Codable, Equatable {
    let file:String
    let size:Int64
    let digest:String
    let fields:Data

    func adding(to prior:[Self]?) -> [Self] {
        Array(((prior ?? []).filter { $0.file != file } + [self]).suffix(64))
    }
    static func capture(_ url:URL, fallback:JSON? = nil, expected:String? = nil) -> Self? {
        var movie:Self?
        _ = try? ClipOrigin.lookup(url.deletingLastPathComponent(),file:url.lastPathComponent,frame:nil,fallback:fallback,expected:expected) { fd, info, origin in
            var values=origin
            values.removeValue(forKey:"project_scope")
            guard let data=try? JSONSerialization.data(withJSONObject:values,options:[.sortedKeys]),
                  data.count<=32768, let hash=checksum(fd,info) else { return }
            movie=Self(file:url.lastPathComponent,size:info.st_size,digest:hash,fields:data)
        }
        return movie
    }
    static func checksum(_ fd:Int32,_ info:stat) -> String? {
        var hash=SHA256(), offset:Int64=0, after=stat()
        var buffer=[UInt8](repeating:0,count:1<<20)
        while offset<info.st_size {
            let n=buffer.withUnsafeMutableBytes { bytes -> Int in
                let count=pread(fd,bytes.baseAddress,min(bytes.count,Int(info.st_size-offset)),offset)
                if count>0 { hash.update(bufferPointer:UnsafeRawBufferPointer(rebasing:bytes[..<count])) }
                return count
            }
            if n<0 && errno==EINTR { continue }
            guard n>0 else { return nil }
            offset+=Int64(n)
        }
        guard fstat(fd,&after)==0, ClipOrigin.stamp(info)==ClipOrigin.stamp(after) else { return nil }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
}

enum ClipOrigin {
    static let key = "com.ivgobo.origin.v1"
    static func stamp(_ s: stat) -> String {
        "\(s.st_size):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec)"
    }
    static func attach(_ fields:JSON, to url:URL) -> Bool {
        var info = stat(), values = fields
        guard lstat(url.path,&info)==0, info.st_mode & S_IFMT == S_IFREG else { return false }
        values["contentStamp"] = stamp(info)
        guard let data = try? JSONSerialization.data(withJSONObject:values,options:[.sortedKeys]),
              data.count <= 16384 else { return false }
        return data.withUnsafeBytes { setxattr(url.path,key,$0.baseAddress,data.count,0,XATTR_NOFOLLOW)==0 }
    }
    static func validDigest(_ hash:String) -> Bool {
        hash.utf8.count==64 && hash.allSatisfy(\.isHexDigit)
    }
    static func lookup(_ directory:URL, file:String, frame:Int?, movies:[PortableMovie]? = nil, fallback:JSON? = nil, expected:String? = nil, capture:((Int32,stat,JSON)->Void)? = nil) throws -> JSON {
        guard !file.hasPrefix("."), file.utf8.count <= 255, !file.contains("/"), !file.contains("\\"),
              !file.utf8.contains(0), ["mp4","mov","webp","png"].contains((file as NSString).pathExtension.lowercased())
        else { throw Failure("Expected a local MP4, MOV or PNG name") }
        if let frame, frame<0 { throw Failure("Negative output frame") }
        let fd = open(directory.appendingPathComponent(file).path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        guard fd >= 0 else { throw Failure("Cannot open output") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info)==0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Failure("Expected a regular project output") }
        if let expected, expected != "\(info.st_dev):\(info.st_ino):" + stamp(info) {
            throw Failure("Movie changed before saving its origin")
        }
        var bytes=Data(count:16384)
        let size=bytes.withUnsafeMutableBytes { fgetxattr(fd,key,$0.baseAddress,$0.count,0,0) }
        var fields:JSON?
        if size>0, var local=try? JSONSerialization.jsonObject(with:bytes.prefix(size)) as? JSON,
           local.removeValue(forKey:"contentStamp") as? String == stamp(info) {
            fields=local
        } else if let fallback, expected != nil {
            fields = fallback
        } else if let saved=movies?.last(where: { $0.file==file }), saved.size==info.st_size,
                  saved.fields.count<=32768, saved.digest==PortableMovie.checksum(fd,info) {
            fields=try? JSONSerialization.jsonObject(with:saved.fields) as? JSON
            fields?.removeValue(forKey:"project_scope")
        }
        guard var result=fields, let raw=result["ranges"], let ranges=try? RenderOptions.parseRanges(raw),
              let fps=integer(result["fps"]), (1...240).contains(fps),
              let src=result["source"] as? String, !src.isEmpty, !src.hasPrefix("."),
              !src.contains("/"), !src.contains("\\"), !src.contains(":"), src.utf8.count<=220,
              src.rangeOfCharacter(from:.controlCharacters)==nil,
              ["html","htm","svg"].contains((src as NSString).pathExtension.lowercased()),
              let digest=result["source_sha256"] as? String, validDigest(digest),
              let modules=result["modules"] as? [String:String],modules.count<=128,
              modules.allSatisfy({ $0.key.range(of:"^[@a-zA-Z0-9./_-]{1,180}\\z",options:.regularExpression) != nil &&
                  $0.value.range(of:"^[a-zA-Z0-9.+_-]{1,64}\\z",options:.regularExpression) != nil }),
              let format=result["format"] as? String, ["png","h264","hevc10","prores422","prores422hq","prores4444","dxv3","webp"].contains(format),
              let width=integer(result["width"]),let height=integer(result["height"]),
              (1...8192).contains(width),(1...8192).contains(height),
              let part=integer(result["part"]),(1...64).contains(part),
              integer(result["frames"])==ranges.reduce(0,{ $0+$1.length })
        else { return ["known":false,"file":file] }
        // Never echo arbitrary fields from an imported extended attribute.
        var checked:JSON=["known":true,"source":src,"source_sha256":digest,"modules":modules,
            "format":format,"width":width,"height":height,"part":part,"frames":ranges.reduce(0){$0+$1.length},
            "alpha":format=="png" || format=="prores4444" || format=="webp","fps":fps,"ranges":ranges.map(\.json)]
        if let scope = result["project_scope"] as? String, validDigest(scope) { checked["project_scope"] = scope }
        if format != "png", let size = integer(result["video_bytes"]), size > 0, size <= info.st_size,
           let frames = integer(result["frames"]) {
            checked["video_bytes"] = size
            checked["actual_mbps"] = Double(size)*8*Double(fps)/Double(frames)/1_000_000
        }
        if ["h264","hevc10"].contains(format), let target = result["target_mbps"] as? Double, H264Rate.valid(target) {
            checked["target_mbps"] = target
        }
        if let color=result["color"] as? String, ["srgb","bt709","hlg","pq"].contains(color),
           let codec=ExportFormat(rawValue:format), codec.precision {
            checked["color"]=color
            checked["chroma"]=codec.chroma
            checked["bit_depth"]=codec == .prores4444 ? 12 : 10
        }
        if let input=result["inputs_sha256"] as? String, validDigest(input) { checked["inputs_sha256"]=input }
        if let layer=result["layer"] as? String,
           layer.range(of:"^[A-Za-z0-9_-]{1,32}\\z",options:.regularExpression) != nil { checked["layer"]=layer }
        capture?(fd,info,checked)
        result=checked
        result["file"]=file
        let sourceFD=open(directory.appendingPathComponent(src).path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        var state="unavailable"
        if sourceFD >= 0 {
            let handle=FileHandle(fileDescriptor:sourceFD,closeOnDealloc:true)
            defer { try? handle.close() }
            var s=stat()
            if fstat(sourceFD,&s)==0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_size <= 2<<20,
               let data=try? handle.read(upToCount:(2<<20)+1) {
                state=ModuleCatalog.digest(data)==digest ? "match" : "changed"
            }
        }
        result["source_state"]=state
        if let frame {
            var local=frame
            for span in ranges {
                if local < span.length {
                    result["clip_frame"]=frame
                    result["source_frame"]=span.start+local
                    result["source_seconds"]=Double(span.start+local)/Double(fps)
                    return result
                }
                local -= span.length
            }
            throw Failure("Frame outside this output")
        }
        return result
    }
}
