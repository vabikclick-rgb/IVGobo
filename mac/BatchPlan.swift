import Foundation

struct BatchStep {
    let id: String
    let name: String
    let args: JSON
    let dependencies: [String]
    let inputHash: String?
    let output: String?
    let outputHash: String?
    let fields: JSON
    let additional: [String]
    let mediaStamps: [String:String]

    static func models(_ row:JSON) -> [String:String] {
        (row["metrics"] as? JSON)?["model_sha256"] as? [String:String] ?? [:]
    }

    static func checkModels(_ hashes:[String:String], in directory:URL) throws {
        for (file,hash) in hashes {
            guard GLBModel.validName(file),
                  try ModuleCatalog.digest(GLBModel(url:directory.appendingPathComponent(file)).data) == hash
            else { throw Failure("GLB changed: " + file) }
        }
    }

    var pending: JSON {
        var row: JSON = ["id": id, "name": name, "state": "pending"]
        row["output"] = output
        if !additional.isEmpty { row["additional"] = additional }
        return row
    }

    func checkInput(_ tools: ProjectTools) throws {
        for (name,expected) in mediaStamps {
            guard try LocalMedia.stamp(tools.directory.appendingPathComponent(name)) == expected else {
                throw Failure("Input media changed: \(name)")
            }
        }
        if let inputHash, let file = args["file"] as? String {
            let data = try BatchFiles.source(tools.directory.appendingPathComponent(file))
            guard batchDigest(data) == inputHash else { throw Failure("Source changed: \(file)") }
        }
    }

    static func verifyAdditional(_ row: JSON,directory:URL,expected:[String]?=nil) throws {
        guard let files = (row["additional"] ?? [String]()) as? [String],
              let stamps = (row["additional_stamps"] ?? [String:String]()) as? [String:String],
              files.count == stamps.count, Set(files) == Set(stamps.keys),
              expected == nil || expected == files else { throw Failure("Output set changed") }
        if !files.isEmpty || row["outputs"] != nil {
            guard let main = row["output"] as? String, let receipts = row["outputs"] as? [JSON],
                  receipts.count == files.count + 1,
                  receipts.compactMap({ $0["file"] as? String }) == [main] + files
            else { throw Failure("Render receipt does not match output files") }
        }
        for name in files {
            try BatchFiles.validate(name,extensions:["png","mp4","mov","webp"])
            guard try BatchFiles.stamp(directory.appendingPathComponent(name)).key == stamps[name] else {
                throw Failure("Secondary output changed: \(name)")
            }
        }
    }

    static func verifyPublished(_ row: JSON, directory: URL) throws {
        if let path = row["output"] as? String {
            try BatchFiles.validate(path, extensions: ["html","htm","svg","png","mp4","mov","webp"])
            guard try BatchFiles.stamp(directory.appendingPathComponent(path)).key == row["stamp"] as? String
            else { throw Failure("Saved file changed: \(path)") }
            if let hash = row["output_hash"] as? String,
               try batchDigest(BatchFiles.source(directory.appendingPathComponent(path))) != hash {
                throw Failure("Saved source changed: \(path)")
            }
        } else if row["name"] as? String != "ivgobo_read" {
            throw Failure("Missing output name")
        }
        try verifyAdditional(row, directory: directory)
    }

    func verify(_ row: JSON, directory: URL) throws {
        guard let output else { return }
        let url = directory.appendingPathComponent(output)
        guard row["output"] as? String == output, try BatchFiles.stamp(url).key == row["stamp"] as? String
        else { throw Failure("Saved output changed: \(output)") }
        try Self.verifyAdditional(row,directory:directory,expected:additional)
        if let outputHash, try batchDigest(BatchFiles.source(url)) != outputHash {
            throw Failure("Saved source changed: \(output)")
        }
    }
}

/// Resolve dataflow before making any project changes. Simulated edits operate on
/// UTF-8 bytes to match Rust's literal find/rfind, including overlapping matches.
struct BatchPlan {
    let steps: [BatchStep]
    let revision: String
    let request: JSON
    let fingerprint: String
    let identity: String
    let id: String
    var keepGoing: Bool { request["on_error"] as? String == "continue" }

    init(_ request: JSON, tools: ProjectTools, identity: String, saved: JSON? = nil, readingResult: Bool = false) throws {
        self.identity = identity
        self.request = request
        id = try batchID(request["run_id"])
        fingerprint = try batchHash(request)
        guard let items = request["steps"] as? [JSON], (1...256).contains(items.count),
              let policy = request["on_error"] as? String, ["stop", "continue"].contains(policy)
        else { throw Failure("Invalid batch request") }
        let previous = saved?["rows"] as? [JSON] ?? []
        if let saved {
            guard fingerprint == saved["fingerprint"] as? String, previous.count == items.count
            else { throw Failure("This run ID already has a different request") }
        }

        if !readingResult && saved?["state"] as? String != "done" {
            var used = [String:String]()
            for row in previous where ["done","publishing"].contains(row["state"] as? String ?? "") {
                used.merge(BatchStep.models(row)) { old,_ in old }
            }
            try BatchStep.checkModels(used,in:tools.directory)
        }
        var known = [String: JSON](), owners = [String: String]()
        var sources = [String: Data](), inputs = [String: String]()
        var plan = [BatchStep](), size = 0
        for (index, item) in items.enumerated() {
            let key = try batchID(item["id"])
            do {
                guard known[key] == nil, Set(item.keys).isSubset(of: ["id","name","arguments","depends_on"]),
                      let name = item["name"] as? String,
                      ["ivgobo_create", "ivgobo_patch", "ivgobo_read", "ivgobo_render"].contains(name),
                      let tool = Tool.catalog.first(where: { $0.name == name }),
                      var args = item["arguments"] as? JSON,
                      let explicit = (item["depends_on"] ?? [String]()) as? [String],
                      explicit.allSatisfy({ known[$0] != nil }) else {
                    throw Failure("Expected a unique step, supported tool and earlier dependencies")
                }
                var deps = Set(explicit)
                for (field, value) in args {
                    if field == "params" || field == "model_hashes" { continue }
                    guard let ref = value as? JSON else { continue }
                    let path = (ref["$ref"] as? String ?? "").components(separatedBy: ".")
                    guard ref.count == 1, path.count == 2, let resolved = known[path[0]]?[path[1]]
                    else { throw Failure("Invalid reference in \(field)") }
                    args[field] = resolved
                    deps.insert(path[0])
                }
                let render = name == "ivgobo_render"
                if render && args["job"] != nil { throw Failure("Use run_id and step id for batch renders") }
                let dest = render ? args.removeValue(forKey: "output") : nil
                if let dest, !(dest is String) { throw Failure("Invalid output name") }
                try tool.validate(args)
                let file = args["file"] as! String
                try BatchFiles.validate(file)
                var src = Data(), inputHash: String?
                if name != "ivgobo_create" {
                    if let owner = owners[file.lowercased()] { deps.insert(owner) }
                    if let buffered = sources[file] {
                        src = buffered
                    } else {
                        src = try BatchFiles.source(tools.directory.appendingPathComponent(file))
                        size += src.count
                        sources[file] = src
                        inputs[file] = batchDigest(src)
                    }
                    inputHash = batchDigest(src)
                }

                var output: String?, written: Data?
                var additional = [String](), mediaStamps = [String:String]()
                var fields: JSON = ["file": file]
                switch name {
                case "ivgobo_create":
                    output = file
                    written = Data((args["html"] as! String).utf8)
                case "ivgobo_patch":
                    let before = Data((args["before"] as! String).utf8)
                    let after = Data((args["after"] as! String).utf8)
                    guard before.count + after.count + 1 <= 2 << 20, !before.isEmpty, before != after,
                          let first = src.range(of: before), first == src.range(of: before, options: .backwards)
                    else { throw Failure("Expected a unique, distinct patch within the 2 MiB limit") }
                    src.replaceSubrange(first, with: after)
                    written = src
                    output = args["to"] as? String
                    fields["source"] = file
                    fields["file"] = output
                case "ivgobo_read":
                    if BatchFiles.paged(args) {
                        let page = try BatchFiles.page(src,args)
                        fields.merge(page) { _,v in v }
                        size += (page["html"] as? String)?.utf8.count ?? 0
                        break
                    }
                    let line = integer(args["line"]) ?? 1
                    let count = integer(args["count"]) ?? 80
                    var n = 1, start = 0, end = src.count
                    for i in src.indices where src[i] == 10 {
                        if n < line { start = i + 1 }
                        n += 1
                        if n == line + count { end = i + 1; break }
                    }
                    let part = n < line ? Data() : src[start..<end]
                    guard part.count <= 128 << 10 else { throw Failure("Select fewer lines (128 KiB per read)") }
                    fields["line"] = line
                    fields["html"] = String(decoding: part, as: UTF8.self)
                    size += part.count
                default:
                    let w = integer(args["width"])!, h = integer(args["height"])!
                    let options = try RenderOptions(args)
                    if !readingResult { try BatchStep.checkModels(options.modelHashes,in:tools.directory) }
                    let start = options.start
                    for media in options.media {
                        if let producer = owners[media.lowercased()] {
                            deps.insert(producer)
                        } else {
                            let stamp=try LocalMedia.stamp(tools.directory.appendingPathComponent(media))
                            mediaStamps[media]=stamp
                            inputs[media]=stamp
                        }
                    }
                    let still = args["frame"] != nil
                    guard !still || args["format"] == nil,
                          w * h <= 16_777_216, still || (w % 2 == 0 && h % 2 == 0)
                    else { throw Failure("Check dimensions and choose frame (PNG) or frames (movie)") }
                    guard let format = ExportFormat(rawValue: args["format"] as? String ?? (args["underlay"] == nil ? "h264" : "hevc10"))
                    else { throw Failure("Invalid render format") }
                    if let message = format.validationError(width: w) { throw Failure(message) }
                    let ext = still ? "png" : format.ext
                    let path = dest as? String ?? "\(id)-\(key).\(ext)"
                    try BatchFiles.validate(path, extensions: [ext])
                    additional=Array(try options.names(path).dropFirst())
                    for file in additional {
                        try BatchFiles.validate(file,extensions:[ext])
                        guard owners.updateValue(key, forKey:file.lowercased())==nil,
                              inputs[file]==nil else { throw Failure("Duplicate output: \(file)") }
                        if !readingResult, previous.isEmpty || !["done","publishing"].contains(previous[index]["state"] as? String ?? "") {
                            try BatchFiles.available(tools.directory.appendingPathComponent(file))
                        }
                    }
                    output = path
                    fields["output"] = path
                    for param in ["width", "height", "fps", "frame", "frames"] { fields[param] = args[param] }
                    if !still {
                        fields["format"] = format.rawValue
                        fields["start_frame"] = start
                        fields["mbps"] = options.mbps
                        fields["frames"] = options.total
                    }
                }

                if let output {
                    if let written {
                        try BatchFiles.validate(output)
                        try BatchFiles.validateSource(written)
                        sources[output] = written
                        size += written.count
                    }
                    guard owners.updateValue(key, forKey: output.lowercased()) == nil
                    else { throw Failure("Duplicate output: \(output)") }
                }
                guard size <= 64 << 20 else { throw Failure("Split this batch into smaller source groups (64 MiB)") }
                let step = BatchStep(id: key, name: name, args: args, dependencies: deps.sorted(),
                                     inputHash: inputHash, output: output, outputHash: written.map(batchDigest), fields: fields, additional: additional, mediaStamps: mediaStamps)
                if !previous.isEmpty {
                    let row = previous[index]
                    guard row["id"] as? String == key, row["name"] as? String == name else {
                        throw Failure("Unexpected journal step")
                    }
                    if row["state"] as? String == "done" { try step.verify(row, directory: tools.directory) }
                }
                if !readingResult, let output, previous.isEmpty || !["done","publishing"].contains(previous[index]["state"] as? String ?? "") {
                    try BatchFiles.available(tools.directory.appendingPathComponent(output))
                }
                known[key] = fields
                plan.append(step)
            } catch { throw Failure("\(key): \(error)") }
        }
        steps = plan
        revision = try batchHash(["identity": identity, "request": fingerprint, "inputs": inputs])
        if let saved, saved["revision"] as? String != revision { throw Failure("Source revision changed") }
    }
}
