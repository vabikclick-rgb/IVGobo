import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin

final class RenderTask: @unchecked Sendable {
    let id: String
    private let gate = NSLock()
    private var updateLease: UpdateLease?
    private var terminal: JSON?
    private var journal: SingleJournal?
    private let outputFolder: URL
    private let names: [String]
    private var confirmedStamps: [String]?
    private let process = Process()
    private let control = Pipe()
    private let output: String
    private let format: ExportFormat
    private let directory: URL
    private let input: String
    private let width: Int
    private let height: Int
    private let rate: Int
    private let frame: Int?
    private let count: Int
    private let startFrame: Int
    private let log = RenderLog()
    private var requestedStop = false
    private var singleReporter: AgentReporter?
    private var movie: AgentMovie?
    private weak var document: AgentDocument?
    func finishMovie() {
        if !running && gate.withLock({ terminal == nil }) { _ = fields() }
    }
    private var summary: String?
    var running: Bool { process.isRunning }

    var progress: RenderProgress {
        if let last = log.snapshot, last.total == plan.total { return last }
        return .preparing(plan.total)
    }

    private let plan: RenderOptions

    init(engine: URL, directory: URL, args: JSON, outputName: String? = nil, batchStage: String? = nil, reporter:AgentReporter? = nil, scope:String? = nil, document:AgentDocument? = nil) throws {
        updateLease = try UpdateLease.work(engine)
        let job = args["job"] as? String ?? UUID().uuidString.lowercased()
        guard UUID(uuidString:job)?.uuidString.lowercased() == job else { throw Failure("Expected a fresh lowercase job UUID") }
        id = job
        self.directory = directory
        outputFolder = batchStage.map { directory.appendingPathComponent(".ivgobo-publish-" + $0) } ?? directory
        let single = integer(args["frame"])
        let optionsPlan = try RenderOptions(args)
        plan = optionsPlan
        let last = single ?? plan.total
        guard let file = args["file"] as? String, let w = integer(args["width"]),
              let h = integer(args["height"]), let fps = integer(args["fps"]),
              (1...8192).contains(w), (1...8192).contains(h), w*h <= 16_777_216,
              (1...240).contains(fps) else { throw Failure("Check dimensions, source and frame rate") }
        guard let selected = ExportFormat(rawValue:args["format"] as? String ?? (args["underlay"] == nil ? "h264" : "hevc10")),
              single == nil || args["format"] == nil else { throw Failure("Use format only with video frames") }
        if let error = selected.validationError(width:w) { throw Failure(error) }
        format = selected
        if single == nil && (w % 2 != 0 || h % 2 != 0) { throw Failure("Expected even video dimensions") }
        input = file
        width = w
        height = h
        rate = fps
        frame = single
        count = last
        startFrame = single == nil ? plan.start : 0
        output = outputName ?? (id + (single == nil ? "-"+format.rawValue+"."+format.ext : ".png"))
        var environment = childEnvironment()
        environment.removeValue(forKey:"OPENAI_API_KEY")
        names = try plan.names(output)
        _ = try LocalMedia.stamps(plan.media,in:directory)
        environment["IVGOBO_BATCH_STAGE"] = batchStage
        environment["IVGOBO_PROJECT_SCOPE"] = scope
        environment["IVGOBO_JOB_OPTIONS"] = plan.payload
        environment["IVGOBO_SUFFIXES"] = plan.suffixes.dropFirst().joined(separator:",")
        environment["IVGOBO_END_FRAME"] = String(plan.end)
        environment["IVGOBO_BAKE"] = args["cache"] as? String ?? "auto"
        environment["IVGOBO_PROGRESS"] = "1"
        process.environment = environment
        process.executableURL = engine
        process.currentDirectoryURL = directory
        var options = single == nil ? selected.cli : []
        if let target = plan.mbps { options += ["--mbps", String(target)] }
        if startFrame > 0 { options += ["--start-frame", String(startFrame)] }
        process.arguments = ["--project", single == nil ? "render" : "frame",
                             file, output, String(w), String(h), String(fps), String(last)] + options
        process.standardInput = control
        process.qualityOfService = .utility
        if batchStage == nil {
            singleReporter = reporter
            self.document = document
            if let document, single == nil { movie = AgentMovie(document,source:file,clip:output) }
            if let scope {
                journal = try SingleJournal(root:directory,scope:scope,job:job,file:file,names:names,
                    width:w,height:h,fps:fps,frame:single,total:plan.total)
            }
            process.terminationHandler = { [weak self] _ in self?.finishMovie() }
        }
        let renderName: String
        if let single { renderName="Frame \(single)" }
        else if plan.spans.count>1 { renderName="\(plan.spans.count) ranges" }
        else if args["ranges"] != nil || plan.start>0 { renderName="Range \(plan.start)–\(plan.end-1)" }
        else { renderName="Video" }
        gate.lock()
        defer { gate.unlock() }
        do { try log.run(process) }
        catch { try? journal?.finish("failed",stamps:nil); throw error }
        reporter?.track(id:id,log:log,source:file,format:single == nil ? selected.rawValue : "png",
                        width:w,height:h,fps:fps,total:plan.total,batch:batchStage != nil,renderName:renderName)
    }

    func cancel() {
        gate.lock()
        defer { gate.unlock() }
        guard running, !requestedStop else { return }
        requestedStop = true
        singleReporter?.stopRequested(id:id)
        try? control.fileHandleForWriting.close()
    }

    func stopAndWait() {
        guard running else { return }
        cancel()
        process.waitUntilExit()
    }

    func fields() -> JSON {
        gate.lock()
        defer { gate.unlock() }
        if var cached = terminal {
            if let stamps = confirmedStamps, !zip(names,stamps).allSatisfy({
                RenderLog.stamp(outputFolder.appendingPathComponent($0.0)) == $0.1
            }) {
                cached["state"] = "failed"
                cached["detail"] = "A completed file is missing or changed"
                cached["output"] = nil
                cached["percent"] = nil
                cached["stage"] = "failed"
            }
            return cached
        }
        var status = collect()
        guard let state = status["state"] as? String, !["running","stopping"].contains(state) else { return status }
        do { try journal?.finish(state,stamps:confirmedStamps, detail:status["detail"] as? String) }
        catch {
            status["state"] = "interrupted"
            status["detail"] = "Cannot confirm the job on disk. Check the output before retrying."
            status["percent"] = nil
            status["stage"] = "unconfirmed"
        }
        if status["state"] as? String == "done" {
            movie?.completed(fallback:(status["metrics"] as? JSON)?["fallback_origin"] as? JSON, expected:confirmedStamps?.first)
            status["project_warning"] = document?.warning
        }
        terminal = status
        updateLease = nil
        singleReporter?.finished(id:id,state:status["state"] as? String == "done" ? "done" :
            state == "cancelled" ? "cancelled" : "failed",output:output)
        return status
    }

    private func collect() -> JSON {
        var status: JSON = ["job": id, "file": input, "width": width, "height": height, "fps": rate]
        if let frame { status["frame"] = frame } else {
            status["frames"] = count
            status["start_frame"] = startFrame
            status["format"] = format.rawValue
            if format.supportsBitrate {
                status["target_mbps"] = plan.mbps ?? Double(H264Rate.automatic(width,height))/1_000_000
            }
        }
        if running {
            status.merge(progress.fields()) { _, new in new }
            status["state"] = requestedStop ? "stopping" : "running"
            return status
        }
        if summary == nil {
            try? control.fileHandleForWriting.close()
            summary = log.detail

        }
        status.merge(progress.fields()) { _, new in new }
        if process.terminationStatus != 0 {
            status["state"] = requestedStop ? "cancelled" : "failed"
            status["detail"] = summary?.isEmpty == false ? summary : "Renderer stopped (exit \(process.terminationStatus))"
            return status
        }
        let urls = names.map { outputFolder.appendingPathComponent($0) }
        guard log.confirmed(urls,format:frame == nil ? format : nil,frames:plan.total,width:width,height:height,fps:rate),
              let stamps = log.metrics?["fileStamps"] as? [String] else {
            status["state"] = "failed"
            status["detail"] = "The render receipt or output files do not match the request."
            return status
        }
        if frame != nil {
            for url in urls {
                let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { return ["state":"failed","job":id,"detail":"PNG file unavailable"] }
                defer { Darwin.close(fd) }
                var header = [UInt8](repeating:0,count:24)
                guard Darwin.read(fd,&header,24) == 24,
                      header.prefix(16).elementsEqual([137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]),
                      header[16..<20].reduce(0, { $0*256+Int($1) }) == width,
                      header[20..<24].reduce(0, { $0*256+Int($1) }) == height else {
                    return ["state":"failed","job":id,"detail":"Invalid PNG dimensions or header"]
                }
            }
        }
        if plan.custom {
            let rows = log.metrics?["outputs"] as? [JSON] ?? []
            let channels = plan.layers.count + 1
            guard rows.count == names.count, rows.indices.allSatisfy({ i in
                let g = i / channels, c = i % channels
                return rows[i]["file"] as? String == names[i] && integer(rows[i]["part"]) == g + 1 &&
                    integer(rows[i]["frames"]) == plan.ranges(group:g).reduce(0) { $0 + $1.length } &&
                    (rows[i]["layer"] as? String) == (c == 0 ? nil : plan.layers[c-1])
            }) else {
                status["state"] = "failed"
                status["detail"] = "Missing or incorrect part or layer receipt"
                return status
            }
        }
        confirmedStamps = stamps
        status["state"] = "done"
        status["output"] = output
        status["loadedModules"] = log.modules
        var metrics = log.metrics
        for key in ["fileStamps","dimensions","frameCount","still"] { metrics?.removeValue(forKey:key) }
        status["outputs"] = metrics?.removeValue(forKey:"outputs")
        status["origin_saved"] = metrics?.removeValue(forKey:"originSaved")
        status["source_sha256"] = metrics?.removeValue(forKey:"sourceHash")
        if plan.spans.count > 1 { status["ranges"] = plan.spans.map(\.json) }
        if plan.split { status["split"] = true }
        status["metrics"] = metrics
        if frame == nil {
            guard let receipt = log.movieReceipt(for:format, frames:count) else {
                status["state"] = "failed"
                status["detail"] = "The movie receipt is missing or does not match the request. Check the output file."
                return status
            }
            status["actual_mbps"] = metrics?["actual_mbps"]
            status["frames_written"] = receipt.frames
            status["codecTag"] = receipt.tag
            status["alpha"] = format.hasAlpha
            status["container"] = format.ext
            status["bytes"] = try? outputFolder.appendingPathComponent(output).resourceValues(forKeys:[.fileSizeKey]).fileSize
        }
        status.merge(progress.fields(completed:true)) { _, new in new }
        return status
    }

    func status(_ args: JSON) throws -> JSON {
        // Keep predicted names out of the publication receipt until confirmed.
        var status = fields()
        status["expected_files"] = names
        status["output_ready"] = status["state"] as? String == "done"
        guard status["state"] as? String == "done" else {
            status["output"] = nil
            return try result(status, failed: status["state"] as? String == "failed")
        }
        return try Self.inspect(status, directory: directory, args: args)
    }

    static func inspect(_ info: JSON, directory: URL, args: JSON) throws -> JSON {
        var status = info
        let fields = ["x", "y", "width", "height"]
        let crop = fields.compactMap { integer(args[$0]) }
        if crop.isEmpty && args["image"] as? Bool != true { return try result(status) }
        guard status["frame"] != nil, let width = integer(status["width"]),
              let height = integer(status["height"]), let output = status["output"] as? String else { throw Failure("Request a PNG frame to inspect pixels") }
        guard crop.isEmpty || (crop.count == 4 && crop[0] + crop[2] <= width && crop[1] + crop[3] <= height)
            else { throw Failure("Provide x, y, width and height within the frame") }
        let image = try preview(crop, directory, output, width, height)
        if !crop.isEmpty { status["crop"] = Dictionary(uniqueKeysWithValues: zip(fields, crop)) }
        return try result(status, image: image)
    }

    private static func preview(_ crop: [Int], _ directory: URL, _ output: String, _ width: Int, _ height: Int) throws -> Data {
        let fd = Darwin.open(directory.appendingPathComponent(output).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("Preview unavailable") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= 80 * 1024 * 1024,
              let bytes = try handle.read(upToCount: Int(info.st_size)),
              let src = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(src) as String? == UTType.png.identifier,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              props[kCGImagePropertyPixelWidth] as? Int == width,
              props[kCGImagePropertyPixelHeight] as? Int == height
            else { throw Failure("Invalid or replaced PNG file") }
        let limit = 2 * 1024 * 1024
        if crop.isEmpty {
            guard bytes.count <= limit else { throw Failure("PNG exceeds 2 MiB. Request a crop.") }
            return bytes
        }
        let area = CGRect(x: crop[0], y: crop[1], width: crop[2], height: crop[3])
        guard let frame = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let region = frame.cropping(to: area),
              let data = CFDataCreateMutable(nil, 0),
              let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { throw Failure("Cannot extract the requested region") }
        CGImageDestinationAddImage(dest, region, nil)
        guard CGImageDestinationFinalize(dest), CFDataGetLength(data) <= limit
            else { throw Failure("PNG encoding failed or crop exceeds 2 MiB") }
        return data as Data
    }
}

// Append only to the descriptor claimed before launch. A dead owner leaves
// an unlocked intent, never permission to rerun the request.
final class SingleJournal {
    private struct Entry: Codable {
        let job, scope, file: String
        let names: [String]
        let width, height, fps: Int
        let frame, frames: Int?
        var state: String
        var stamps: [String]?
        var detail: String?
    }
    private let handle: FileHandle
    private var entry: Entry
    private static func folder(_ root:URL, _ scope:String) -> URL {
        root.appendingPathComponent(".ivgobo-jobs-" + scope, isDirectory:true)
    }
    private static func valid(_ job:String) -> Bool {
        UUID(uuidString:job)?.uuidString.lowercased() == job
    }
    init(root:URL, scope:String, job:String, file:String, names:[String], width:Int, height:Int,
         fps:Int, frame:Int?, total:Int) throws {
        let dir = Self.folder(root,scope)
        guard Self.valid(job), mkdir(dir.path,0o700) == 0 || errno == EEXIST else { throw Failure("Cannot prepare job journal") }
        let parent = open(dir.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard parent >= 0 else { throw Failure("Invalid job folder") }
        defer { close(parent) }
        let fd = openat(parent,job,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_EXLOCK|O_CLOEXEC,0o600)
        guard fd >= 0 else { throw Failure(errno == EEXIST ? "Job ID already used. Check status before retrying." : "Cannot record job") }
        handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        entry = Entry(job:job,scope:scope,file:file,names:names,width:width,height:height,fps:fps,
                      frame:frame,frames:frame == nil ? total : nil,state:"running")
        try append()
    }
    private func append() throws {
        var line = try JSONEncoder().encode(entry)
        line.append(10)
        try handle.write(contentsOf:line)
        try handle.synchronize()
    }
    func finish(_ state:String, stamps:[String]?, detail:String? = nil) throws {
        if state == "failed" { entry.detail = detail.map { String(decoding:$0.utf8.prefix(4096),as:UTF8.self) } }
        defer { try? handle.close() }
        entry.state = state
        entry.stamps = stamps
        try append()
    }
    static func lookup(_ job:String, directory:URL, scope:String, args:JSON) throws -> JSON {
        let dir = folder(directory,scope)
        let parent = open(dir.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard parent >= 0 else {
            if job == "recent" && errno == ENOENT { return try result(["jobs":[JSON]()]) }
            throw Failure("Unknown job. Open its original project.")
        }
        defer { close(parent) }
        func read(_ key:String) throws -> JSON {
            guard valid(key) else { throw Failure("Expected a lowercase job UUID or recent") }
            let fd = openat(parent,key,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
            guard fd >= 0 else { throw Failure("Unknown job in this project") }
            let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            defer { try? file.close() }
            var s = stat()
            guard fstat(fd,&s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
                  s.st_size <= 131072 else { throw Failure("Invalid job record") }
            let live = flock(fd,LOCK_SH|LOCK_NB) != 0
            if live && errno != EWOULDBLOCK { throw Failure("Cannot check job owner") }
            guard let bytes = try file.read(upToCount:131073),
                  let last = bytes.lastIndex(of:10),
                  let line = bytes[..<last].split(separator:10).last,
                  let row = try? JSONDecoder().decode(Entry.self,from:Data(line)),
                  row.scope == scope, row.job == key, (1...64).contains(row.names.count),
                  row.names.allSatisfy({ $0.hasPrefix(key) && !$0.contains("/") && !$0.utf8.contains(0) }),
                  (1...8192).contains(row.width), (1...8192).contains(row.height)
            else { throw Failure("Missing or invalid job record") }
            var info:JSON = ["job":key,"file":row.file,"width":row.width,"height":row.height,
                "fps":row.fps,"recovered":true,"state":row.state,"expected_files":row.names]
            info["output_ready"] = row.state == "done"
            info["frame"] = row.frame
            info["frames"] = row.frames
            if row.state == "failed" { info["detail"] = row.detail ?? "The earlier job failed without a saved diagnostic." }
            if row.state == "done" {
                guard let stamps = row.stamps, stamps.count == row.names.count,
                      zip(row.names,stamps).allSatisfy({ RenderLog.stamp(directory.appendingPathComponent($0.0)) == $0.1 })
                else { throw Failure("A completed job file is missing or has changed") }
                info["output"] = row.names[0]
                info["percent"] = 100
            } else if row.state == "running" && !live {
                info["state"] = "interrupted"
                info["detail"] = "No final receipt. Inspect expected files before starting another job."
            }
            return info
        }
        if job == "recent" {
            let ids = try FileManager.default.contentsOfDirectory(atPath:dir.path).filter(valid)
            let dated = ids.compactMap { key -> (String, Int64)? in
                var s = stat()
                guard fstatat(parent,key,&s,AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
                return (key,Int64(s.st_mtimespec.tv_sec)&*1000000000 &+ Int64(s.st_mtimespec.tv_nsec))
            }
            let rows = dated.sorted { $0.1 > $1.1 }.prefix(32).compactMap { try? read($0.0) }
            return try result(["jobs":rows.map { $0.filter { ["job","state","file","output"].contains($0.key) } }])
        }
        let row = try read(job)
        if row["state"] as? String == "done" { return try RenderTask.inspect(row,directory:directory,args:args) }
        return try result(row, failed:row["state"] as? String == "failed")
    }
}
