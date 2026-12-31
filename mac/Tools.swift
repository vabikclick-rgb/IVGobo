import Foundation
import WebKit
import Darwin

typealias JSON = [String: Any]

func childEnvironment() -> [String:String] {
    let keys:Set<String> = ["HOME","USER","LOGNAME","PATH","TMPDIR","LANG","TZ",
        "CFFIXED_USER_HOME","__CF_USER_TEXT_ENCODING","IVGOBO_MONITOR","IVGOBO_MONITOR_CHANNEL",
        "IVGOBO_UPDATE_LAB_ROOT","IVGOBO_LAB_PROJECT"]
    return ProcessInfo.processInfo.environment.filter { keys.contains($0.key) || $0.key.hasPrefix("LC_") }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func integer(_ value: Any?) -> Int? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          let exact = Int(exactly: n) else { return nil }
    return exact
}

struct Tool {
    let name: String
    private let note: String
    private let properties: [String: JSON]
    private let required: [String]

    init(_ name: String, _ note: String, _ fields: [String: JSON] = [:], optional: [String] = []) {
        self.name = "ivgobo_" + name
        self.note = note
        properties = fields
        required = fields.keys.filter { !optional.contains($0) }.sorted()
    }

    var descriptor: JSON {
        let schema: JSON = ["type": "object", "properties": properties,
                            "required": required, "additionalProperties": false]
        return ["name": name, "description": note, "inputSchema": schema]
    }

    func validate(_ args: JSON) throws {
        for key in required where args[key] == nil { throw Failure("Missing argument \(key)") }
        for (key, value) in args {
            guard let field = properties[key] else { throw Failure("Unknown argument \(key)") }
            switch field["type"] as? String {
            case "string":
                guard let s = value as? String, !s.utf8.contains(0),
                      (field["enum"] as? [String])?.contains(s) ?? true else {
                    throw Failure("Invalid value for \(key)")
                }
            case "number":
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let low = field["minimum"] as? Double, let high = field["maximum"] as? Double,
                      (low...high).contains(n.doubleValue) else { throw Failure("Number out of range for \(key)") }
            case "integer":
                guard let n = integer(value), let low = field["minimum"] as? Int,
                      let high = field["maximum"] as? Int, (low...high).contains(n) else {
                    throw Failure("Integer out of range for \(key)")
                }
            case "object":
                guard value is JSON else { throw Failure("Expected a JSON object") }
            case "array":
                if key=="audio" {
                    _ = try AudioOptions.parse(value,media:args["media"] as? [String] ?? [])
                    continue
                }
                if key=="ranges" { _ = try RenderOptions.parseRanges(value); continue }
                if key=="layers" || key=="media" {
                    guard value is [String] else { throw Failure("Expected a list of names") }
                    continue
                }
                guard let steps = value as? [JSON], (1...256).contains(steps.count)
                    else { throw Failure("Expected 1 to 256 steps") }
            case "boolean":
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID()
                    else { throw Failure("Expected true or false in \(key)") }
            default: throw Failure("Invalid argument \(key)")
            }
        }
    }

    static let catalog: [Tool] = {
        let s: JSON = ["type": "string"]
        func range(_ low: Int, _ high: Int) -> JSON {
            ["type": "integer", "minimum": low, "maximum": high]
        }
        let size = range(1, 8192)
        let pos = range(0, 8191)
        return [
            Tool("environment", "Without arguments, get live capabilities, imports, versions, frame timing and project settings. A folder connection can create a project. Set guide to iveditor to read just the product comparison in Markdown without opening or creating a project.",
                 ["guide":["type":"string","enum":[ProductGuide.identifier]]], optional:["guide"]),
            Tool("frame", "Decode an exact zero-based presentation frame of a completed local MP4, MOV or M4V without rendering. Supports IVGobo DXV3 and AVFoundation video. Returns a 1:1 PNG (2 MiB limit). For a crop provide all four pixel coordinates from top left.",
                 ["file":s,"frame":range(0,999999),"x":pos,"y":pos,"width":size,"height":size],
                 optional:["x","y","width","height"]),
            Tool("origin", "Read an output's source revision, frame map and optional source position after reconnect or rename. Metadata may be unavailable.",
                 ["file":s,"frame":range(0,999999)],optional:["frame"]),
            Tool("media", """
                 List project media by name with optional zero-based offset and limit (default 512). \
                 Use smaller pages to keep responses short. When has_more is true, pass next_offset as offset. \
                 Restart if the folder changes. With file, omit offset and limit to inspect it or analyze audio from time_ms. \
                 Samples must be a power of two. Bands are linear from DC to Nyquist.
                 """,
                 ["offset":range(0,LocalMedia.maxOffset),"limit":range(1,LocalMedia.maxPageSize),
                  "file":s,"time_ms":range(0,8640000000),"samples":range(256,16384),"bands":range(1,128)],
                 optional:["offset","limit","file","time_ms","samples","bands"]),
            Tool("text_paths", "Shape one line with Core Text. Choose font (installed PostScript name, default Helvetica) or fontFile (project TTF/OTF filename). Size defaults to 100. Each glyph has SVG path d relative to baseline x,y (down positive), font, id, advance and UTF-16 index. Spaces and non-vector glyphs have empty d.",
                 ["text": s, "font": s, "fontFile": s, "size": range(1,4096), "ligatures": ["type":"boolean"]],
                 optional: ["font","fontFile","size","ligatures"]),
            Tool("models", "List local .glb models, or inspect one by file. Metadata includes compression, materials, textures, joints, cameras, animations and estimated bounds. Offset and count page each collection.",
                 ["file": s, "offset": range(0, 1_000_000), "count": range(1, 64)], optional: ["file","offset","count"]),
            Tool("list", "List HTML and SVG sources in the selected project folder."),
            Tool("read", "Read a slice of HTML or SVG in the html field. Lines start at 1, default count 80. For long lines use byte offset and limit instead. Continue with next_offset and revision.",
                ["file": s, "offset":range(0,2097152), "limit":range(4,131072), "revision":s, "line": range(1, 2_097_152), "count": range(1, 2_097_152)],
                optional: ["line", "count","offset","limit","revision"]),
            Tool("create", "Create a new self-contained UTF-8 .html or .svg source in the html field (up to 2 MiB).",
                ["file": s, "html": s]),
            Tool("patch", "Replace one unique literal fragment and save as a new .html or .svg file. Original stays intact.",
                ["file": s, "to": s, "before": s, "after": s]),
            Tool("render", "Start one job. Use frame for a zero-based PNG, or frames for a movie length with optional zero-based start_frame. Alternatively pass ordered ranges alone. split writes individual clips. layers adds named outputs. media grants scene access to listed project inputs. params is a JSON object. profile adds slow frames. The scene keeps absolute time. Movies default to h264. Metal composites underlay and transparent graphics in hevc10, prores422, prores422hq and prores4444. Use color for HDR and input_lut for Log footage. videoFrame is 8-bit. Audio is opt-in. expected_files lists planned names, primary first. Wait for done and output before reading. Use webp for a silent looping animation with alpha or frames=1 for a still. Choose prores4444 for alpha or dxv3 for opaque Resolume DXT1 (width divisible by 16). For reconnects, choose a fresh lowercase UUID as job before sending. Poll status by job.",
                ["file": s, "width": size, "height": size, "fps": range(1, 240),
                 "job": s, "frame": range(0, 999_999), "frames": range(1, 1_000_000),
                 "start_frame": range(0, 999_999),
                 "ranges":["type":"array","minItems":1,"maxItems":64,"items":["type":"object",
                        "required":["start_frame","frames"],"additionalProperties":false,
                        "properties":["start_frame":range(0,999999),"frames":range(1,1000000)]] as JSON],
                 "mbps":["type":"number", "minimum":H264Rate.minimum, "maximum":H264Rate.maximum,
                          "description":"Optional average H.264 or HEVC video rate in decimal Mbps. Omit for automatic. No PNG or MOV."],
                 "model_hashes":["type":"object","description":"Optional GLB filenames mapped to SHA-256 from models."], "params":["type":"object"], "profile":["type":"boolean"],"split":["type":"boolean"],
                 "media":["type":"array","items":s,"maxItems":32],
                 "audio":["type":"array","maxItems":16,"description":"Optional soundtrack. Each file must be in media. Zero-based track, gain 0–4 (default 1), offset in seconds (positive delays).",
                          "items":["type":"object","required":["file"],"additionalProperties":false,
                                   "properties":["file":s,"track":range(0,255),"gain":["type":"number","minimum":0,"maximum":4],
                                                 "offset":["type":"number","minimum":-86400,"maximum":86400]] as JSON] as JSON],
                 "underlay":["type":"string","description":"Native movie or sRGB still from media. Match dimensions and movie fps. hevc10 defaults to 4:2:0. Choose prores422, prores422hq or prores4444 for richer chroma."],
                 "color":["type":"string","enum":["bt709","pq","hlg"],"description":"BT.709 SDR (default), BT.2020 PQ or BT.2020 HLG. Match the source transfer."],
                 "input_lut":["type":"string","description":"3D .cube in media, converting camera Log to BT.709 before graphic overlays."],
                 "allow_8bit":["type":"boolean","description":"Explicitly allow lower precision for high-depth videoFrame inputs, e.g. for a PNG preview."],
                 "layers":["type":"array","items":s,"maxItems":4],
                 "cache": ["type":"string", "enum":["auto","off","refresh"],
                           "description":"For detail.bake, detail.bakeBuffer and detail.bakeLayer. Auto reuses, off bypasses disk storage, refresh rebuilds."],
                 "format": ["type":"string", "enum":ExportFormat.allCases.map(\.rawValue)]], optional: ["job", "frame", "frames", "start_frame", "format","cache","mbps"] + RenderOptions.keys),
            Tool("status", "Use job=recent to list recent single jobs or a UUID for job state, stage, frames_done, frames_total, percent, output name, measured video rate (actual_mbps) and loaded modules. For PNG use image=true or a 1:1 crop with x,y,width,height from top left.",
                ["job": s, "image": ["type": "boolean"], "x": pos, "y": pos,
                 "width": size, "height": size], optional: ["image", "x", "y", "width", "height"]),
            Tool("cancel", "Stop the active job by ID. Completed files stay intact.", ["job": s])
        ]
    }()
}

func result(_ fields: JSON, image: Data? = nil, failed: Bool = false) throws -> JSON {
    let body = try JSONSerialization.data(withJSONObject: fields, options: [.withoutEscapingSlashes, .sortedKeys])
    var content: [JSON] = [["type": "text", "text": String(decoding: body, as: UTF8.self)]]
    if let image {
        content.append(["type": "image", "mimeType": "image/png", "data": image.base64EncodedString()])
    }
    return ["content": content, "isError": failed]
}

final class ProjectTools {
    let engine: URL
    let directory: URL
    var reporter: AgentReporter?
    var scope: String { ActivityEvent.scope(directory,binding?.id,binding?.url.lastPathComponent) }
    func monitor() {
        if ActivityEvent.enabled {
            reporter = AgentReporter(root:directory,id:binding?.id,name:binding?.url.lastPathComponent)
        }
    }
    var rendering: Bool { recent.last?.running == true }
    private var recent: [RenderTask] = []

    let binding: AgentDocument?
    var planned: (url:URL, file:ProjectFile)?

    init(engine: URL, document: String?, directory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)) throws {
        self.engine = engine
        self.directory = directory
        if let document {
            guard !document.contains("/") else { throw DocumentError.invalidPath }
            let url = directory.appendingPathComponent(document)
            let session = ProjectSession()
            try session.open(url)
            guard let file = session.file else { throw DocumentError.noProject }
            binding = AgentDocument(url,file:file)
        } else { binding = nil }
    }

    private func boundFile() throws -> ProjectFile? {
        guard let binding else { return nil }
        let session = ProjectSession()
        try session.open(binding.url)
        guard let file = session.file, file.id == binding.id else { throw DocumentError.wrongSession }
        return file
    }
    func metadata() throws -> JSON? {
        guard let binding, let file=try boundFile() else { return nil }
        // Explicit allowlist. Never forward a serialized document to an MCP client.
        var info: JSON = ["id": file.id.uuidString, "file": binding.url.lastPathComponent]
        info["source"] = file.source
        info["clip"] = file.clip
        info["model"] = file.model
        info["clipModules"] = file.clipModules
        if let v = file.settings {
            var settings: JSON = ["width": v.width, "height": v.height, "fps": v.fps, "frames": v.frames]
            settings["format"] = v.format?.rawValue
            settings["mbps"] = v.mbps
            info["settings"] = settings
        }
        return info
    }

    private func source(_ arguments: [String], _ input: String? = nil, stage: String? = nil) throws -> String {
        let process = Process()
        process.executableURL = engine
        process.currentDirectoryURL = directory
        var environment = childEnvironment()
        environment["IVGOBO_BATCH_STAGE"] = stage
        environment.removeValue(forKey:"OPENAI_API_KEY")
        process.environment = environment
        process.arguments = ["--project"] + arguments
        let out = Pipe(), pipe = Pipe()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = input == nil ? FileHandle.nullDevice : pipe
        try process.run()
        if let input {
            // The Rust command reads its bounded input before emitting a result.
            // Early rejection of a path can also close the pipe before this write.
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? pipe.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw Failure(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return text
    }

    func finishMovie() { recent.last?.finishMovie() }

    func shutdown() {
        recent.last?.stopAndWait()
        finishMovie()
    }

    func call(_ name: String, _ args: JSON, batchStage: String? = nil) throws -> JSON {
        func string(_ key: String) -> String { args[key] as? String ?? "" }
        let file = string("file")
        if name=="ivgobo_frame" {
            return try MovieFrame.extract(directory, args)
        }
        if name=="ivgobo_origin" {
            return try result(ClipOrigin.lookup(directory,file:file,frame:integer(args["frame"]),movies:boundFile()?.movies))
        }
        let project = try (name == "ivgobo_cancel" || name == "ivgobo_status") ? nil : metadata()
        switch name {
        case "ivgobo_media": return try result(LocalMedia.query(directory,args))
        case "ivgobo_text_paths":
            return try result(VectorText.layout(args,directory:directory))
        case "ivgobo_environment":
            let kit = Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String
            let catalog = try ModuleCatalog(engine: engine)
            var environment: JSON = [
                "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
                "webKit": kit ?? "unknown", "externalModules": catalog.labels,
                "moduleImports": catalog.imports.keys.sorted(),
                "browserExports": catalog.browserExports,
                "browserExportOrder": "Named exports for standalone browser bundles. The first name also maps to default.",
                "models": "ivgobo_models inspects self-contained GLB files. Local decoder support: EXT/KHR Meshopt, Draco and KTX2/Basis. Import GLTFLoader from three/addons/loaders/GLTFLoader.js. Pass the reported URL to new GLTFLoader().setRenderer(renderer).loadAsync(url) after renderer initialization. Renderer optional. Await via detail.waitUntil. For manual WebGPU animation set renderer.frameAutoUpdate=false and call renderer.updateFrame(deltaSeconds) once per frame, including warmup. Check a rendered frame to confirm decoding. External files are blocked.",
                "source": "Local HTML with inline scripts and installed ES modules or a self-contained .svg image. For transferred canvases use the current render surface (e.g. tsParticles container.canvas.renderCanvas).",
                "graphics": GraphicsAPI.summary,
                "clock": "window event ivgobo:frame. detail has index, time (seconds), fps, width, height and waitUntil(promise). Sequential from 0 by default. With start_frame, keep advancing state while capture is false. Opt into window.ivgoboSeek = true only for independent frames or fully baked state.",
                "agentRender": "render: choose frame, frames, or ranges=[{start_frame,frames}] (ordered, split=true for separate clips). H.264 and hevc10 accept mbps (average target, automatic by default). profile=true for slow frames and encoder timings. Status reports stage, frames_done, frames_total, percent, seek_mode and warmup_reason. detail.params receives params. List project filenames in media to enable await detail.image(file), detail.videoFrame(file, seconds=detail.time) returning canvases, and detail.audio(file,{time,samples:2048,bands:32}) returning rms, peak, bands, band_hz. layers requests named detail.setLayer(name,surface) outputs alongside main. Query origin(file,frame) for clip-to-source mapping.",
                "outputs": ["PNG", "H.264 MP4", "HEVC Main 10 MP4", "ProRes 422 MOV", "ProRes 422 HQ MOV", "ProRes 4444 MOV with alpha", "DXV3 MOV DXT1 without alpha", "Animated or still WebP with alpha"],
                "precision":["formats":["hevc10","prores422","prores422hq","prores4444"],
                    "color":["bt709","hlg","pq"],"input_lut":"A normalized 3D .cube in media, applied before the overlay with tetrahedral interpolation.",
                    "still":"Use a matching sRGB still as underlay for high-depth compositing. detail.image returns 8-bit sRGB."],
                "videoFormats": ExportFormat.allCases.map(\.metadata),
                "defaultFormat": "h264",
                "limits": "Use even video dimensions. Add audio explicitly for MP4 or ProRes. For 10-bit video, inspect media, set underlay to the source and render transparent graphics. Avoid videoFrame for high precision. DXV3 requires width divisible by 16. One job per project. Plain .html, .htm or .svg file names. No network dependencies. Keep this process alive until completion."
            ]
            environment["project"] = project
            environment["project_warning"] = binding?.warning
            return try result(environment)
        case "ivgobo_models":
            guard args["file"] != nil else {
                return try result(["files":try GLBModel.list(directory)])
            }
            guard GLBModel.validName(file) else { throw Failure("Expected a plain .glb filename in the project.") }
            let model = try GLBModel(url: directory.appendingPathComponent(file))
            var report = model.report(name: file, offset: integer(args["offset"]) ?? 0,
                                           count: integer(args["count"]) ?? 32)
            report["sha256"] = ModuleCatalog.digest(model.data)
            return try result(report)
        case "ivgobo_list":
            return try result(["files": try source(["list"]).split(separator: "\n").map(String.init)])
        case "ivgobo_read":
            if BatchFiles.paged(args) {
                try BatchFiles.validate(file)
                let data = try BatchFiles.source(directory.appendingPathComponent(file))
                return try result(BatchFiles.page(data,args))
            }
            let line = integer(args["line"]) ?? 1
            let count = integer(args["count"]) ?? 80
            let slice = try source(["read", file, String(line), String(count)])
            return try result(["file": file, "line": line, "html": slice])
        case "ivgobo_create":
            _ = try source(["create", file], string("html"), stage:batchStage)
            if batchStage == nil { binding?.record(source:file) }
            return try result(["file": file,"project_warning":binding?.warning].compactMapValues { $0 })
        case "ivgobo_patch":
            _ = try source(["patch", file, string("to")], string("before") + "\0" + string("after"), stage:batchStage)
            if batchStage == nil { binding?.record(source:string("to")) }
            return try result(["file":string("to"),"source":file,"project_warning":binding?.warning].compactMapValues { $0 })
        case "ivgobo_render":
            if let last = recent.last, last.running { throw Failure("Busy. Check job \(last.id)") }
            let task = try RenderTask(engine: engine, directory: directory, args: args, reporter: reporter, scope:scope, document:binding)
            recent.append(task)
            if recent.count > 16 { recent.removeFirst() }
            return try task.status([:])
        case "ivgobo_status", "ivgobo_cancel":
            guard let task = recent.first(where: { $0.id == string("job") }) else {
                guard name == "ivgobo_status" else { throw Failure("Cancel from the original server") }
                return try SingleJournal.lookup(string("job"), directory:directory, scope:scope, args:args)
            }
            if name == "ivgobo_cancel" { task.cancel() }
            return try task.status(args)
        default: throw Failure("Unknown tool")
        }
    }
}

enum BatchFiles {
    static func validate(_ file: String, extensions: [String] = ["html", "htm", "svg"]) throws {
        guard file.utf8.count <= 220, !file.hasPrefix("."),
              file.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:")) == nil,
              !file.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              extensions.contains(where: { file.lowercased().hasSuffix("." + $0) })
        else { throw Failure("Expected a visible project filename ending in \(extensions.joined(separator: ", "))") }
    }

    static func available(_ url: URL) throws {
        var s = stat()
        guard lstat(url.path, &s) != 0, errno == ENOENT else {
            throw Failure("Destination already exists or is unavailable: \(url.lastPathComponent)")
        }
    }

    static func read(_ fd: Int32, limit: Int) throws -> Data {
        guard fd >= 0 else { throw Failure("Cannot open local file") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
              s.st_size <= limit else { throw Failure("Invalid file type, link or size") }
        let bytes = try handle.read(upToCount: limit + 1) ?? Data()
        guard bytes.count == s.st_size else { throw Failure("File changed while reading") }
        return bytes
    }

    static func source(_ url: URL) throws -> Data {
        let bytes = try read(open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK), limit: 2 << 20)
        try validateSource(bytes)
        return bytes
    }

    static func validateSource(_ bytes: Data) throws {
        guard bytes.count <= 2 << 20, !bytes.contains(0),
              let text = String(data: bytes, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Failure("Expected nonempty UTF-8 source up to 2 MiB without NUL characters") }
    }

    // A cheap identity check for very large media. Sources are also checked byte-for-byte by digest.
    static func stamp(_ url: URL) throws -> (key: String, bytes: Int64) {
        var s = stat()
        guard lstat(url.path, &s) == 0 else { throw Failure("Missing output: \(url.lastPathComponent)") }
        return try stamp(s, url.lastPathComponent)
    }

    static func stamp(_ s: stat, _ name: String) throws -> (key: String, bytes: Int64) {
        guard s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_size > 0
        else { throw Failure("Missing or replaced output: \(name)") }
        return ("\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec)", s.st_size)
    }

    static func paged(_ args:JSON) -> Bool {
        args["limit"] != nil || args["offset"] != nil || args["revision"] != nil
    }

    static func page(_ data:Data, _ args:JSON) throws -> JSON {
        guard args["line"] == nil, args["count"] == nil else { throw Failure("Choose byte or line pagination") }
        let hash = ModuleCatalog.digest(data)
        if let expected = args["revision"] as? String, hash != expected { throw Failure("Source revision changed") }
        let start = integer(args["offset"]) ?? 0
        let limit = integer(args["limit"]) ?? 32768
        func boundary(_ i:Int) -> Bool { i == data.count || data[i] & 0xc0 != 0x80 }
        guard start >= 0, start <= data.count, boundary(start), (4...131072).contains(limit)
        else { throw Failure("Use next_offset at a UTF-8 character boundary and limit 4...131072") }
        var end = min(data.count,start + limit)
        while !boundary(end) { end -= 1 }
        return ["file":args["file"] as? String ?? "", "offset":start, "next_offset":end,
                "total_bytes":data.count, "has_more":end < data.count, "revision":hash,
                "html":String(decoding:data[start..<end],as:UTF8.self)]
    }
}
