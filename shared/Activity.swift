import Foundation
import Darwin

/// Optional signals from a client doing work outside the renderer. Only a
/// public category and progress can cross the notification channel.
struct AgentUpdate: Codable, Equatable, Sendable {
    enum TaskKind:String,Codable,CaseIterable {
        case assets, analysis, scene, review, timing, alpha, validation, delivery, other
        var title:String {
            switch self {
            case .assets: return "Prepare assets"
            case .analysis: return "Analyze media"
            case .scene: return "Prepare scene"
            case .review: return "Review frames"
            case .timing: return "Check timing"
            case .alpha: return "Check transparency"
            case .validation: return "Verify output"
            case .delivery: return "Organize files"
            case .other: return "External work"
            }
        }
    }
    enum State:String,Codable,CaseIterable { case running, done, cancelled, failed }
    let id: UUID
    let kind: TaskKind
    let state: State
    let progress: Int?
    var valid: Bool { progress.map { state == .running && (0...99).contains($0) } ?? true }
}

/// One-way, login-local notifications (tag 1). Never put source, prompts,
/// arguments, results, absolute paths or error text in activity events.
struct ActivityEvent: Codable, Equatable, Sendable {
    static let enabled = ProcessInfo.processInfo.environment["IVGOBO_MONITOR"] != "0"
    static let channel: String = {
        let key = ProcessInfo.processInfo.environment["IVGOBO_MONITOR_CHANNEL"] ?? "studio"
        return "local.ivgobo.live.v1.\(getuid())." + ModuleCatalog.digest(Data(key.utf8)).prefix(16)
    }()
    static func scope(_ root:URL, _ project:UUID? = nil, _ name:String? = nil) -> String {
        let key = root.resolvingSymlinksInPath().standardizedFileURL.path + "\0" +
                  (project?.uuidString ?? "") + "\0" + (name ?? "")
        return ModuleCatalog.digest(Data(key.precomposedStringWithCanonicalMapping.utf8))
    }
    static func label(_ raw:String?) -> String {
        guard let raw, raw.utf8.count <= 256, !raw.contains("/"), !raw.contains("\\"),
              raw.rangeOfCharacter(from:.controlCharacters) == nil else { return "" }
        return raw
    }
    let session: UUID
    let scope: String
    let project: String
    var update: AgentUpdate?
    // Optional on the original v1 channel. A missing ID never implies a match.
    var serverVersion: String?
    var buildID: UUID?
    var client = "MCP"
    var connected = true
    var action = "Connected"
    var time = Date()
    var calls = 0
    var lastCall: String?
    var batch = ""
    var batching = false
    var step = ""
    var completed = 0, steps = 0
    var job = ""
    var source = "", output = "", format = ""
    // q queued, r running, d done, f failed, s skipped, c cancelled, p paused.
    var renderStates: String?
    var renderName: String?
    var renderTitle: String? {
        guard !job.isEmpty else { return nil }
        return renderName ?? (format=="png" ? "Frame" : "Video")
    }
    var width = 0, height = 0, fps = 0
    var started: Date?
    var elapsed = 0.0
    var stage = "idle"
    var done = 0, total = 0
    var preview = ""
    var libraries = [String]()
    var bitrate: Double?
    var running: Bool { !job.isEmpty && !["done","failed","cancelled","paused"].contains(stage) }
    var inProgress: Bool {
        connected && (running || batching)
    }
    var valid: Bool {
        (renderStates.map { $0.utf8.count <= 256 && $0.allSatisfy { "qrdfscp".contains($0) } } ?? true)
        && update?.valid != false && ClipOrigin.validDigest(scope)
        && (0...8192).contains(width) && (0...8192).contains(height) && (0...240).contains(fps)
        && (bitrate.map { $0.isFinite && $0 >= 0 && $0 <= 1_000_000 } ?? true)
        && time.timeIntervalSince1970.isFinite && (started?.timeIntervalSince1970.isFinite ?? true)
        && (0...1_000_000_000).contains(calls) && (0...1_000_000).contains(total) && (0...total).contains(done)
        && (0...256).contains(steps) && (0...steps).contains(completed)
        && elapsed.isFinite && (0...31536000).contains(elapsed) && libraries.count <= 32
        && [serverVersion ?? "",client,action,batch,step,project,job,source,output,format,preview,stage,lastCall ?? "",renderName ?? ""].allSatisfy { Self.label($0) == $0 }
        && libraries.allSatisfy { $0.utf8.count <= 180 && $0.rangeOfCharacter(from:.controlCharacters) == nil }
    }
}

/// State belongs to this utility queue. No UI work, acknowledgement, disk I/O
/// or network calls in the renderer, protocol loop or encoder callback.
final class AgentReporter: @unchecked Sendable {
    private let queue = DispatchQueue(label:"local.ivgobo.events",qos:.utility)
    private var port: CFMessagePort?
    private var timer: DispatchSourceTimer?
    private var event: ActivityEvent
    private var log: RenderLog?
    private var sent = 0.0
    private var stopping = false
    private var closed = false
    let scope: String

    init(root:URL, id:UUID?, name:String?) {
        scope = ActivityEvent.scope(root,id,name)
        event = .init(session:UUID(),scope:scope,project:ActivityEvent.label(name ?? root.lastPathComponent))
    }
    private func send(_ force:Bool = false) {
        guard !closed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !force && now - sent < (log == nil && !event.batching ? 1.35 : 0.3) { return }
        sent = now
        if port == nil || !CFMessagePortIsValid(port) {
            port = CFMessagePortCreateRemote(nil, ActivityEvent.channel as CFString)
        }
        guard let port else { return }
        var value = event
        if let log {
            if let p = log.snapshot {
                value.stage = stopping ? "stopping" : p.stage
                value.done = p.done
                value.total = p.total
                value.libraries = p.libraries ?? []
            }
            if let start = value.started { value.elapsed = max(0,Date().timeIntervalSince(start)) }
        }
        guard let bytes = try? JSONEncoder().encode(value), bytes.count <= 16384 else { return }
        if CFMessagePortSendRequest(port,1,bytes as CFData,0,0,nil,nil) != 0 { self.port = nil }
    }
    func connect(_ name:String?, version:String, buildID:UUID?) {
        queue.async { [self] in
            guard timer == nil else { return }
            event.serverVersion = ActivityEvent.label(version)
            event.buildID = buildID
            let client = ActivityEvent.label(name)
            event.client = client == "ivgobo-chat" ? "Assistant" :
                client == "ivgobo-python" ? "Python" : client.isEmpty ? "MCP" : String(client.prefix(48))
            let t = DispatchSource.makeTimerSource(queue:queue)
            t.schedule(deadline:.now()+0.35,repeating:0.35,leeway:.milliseconds(60))
            t.setEventHandler { [weak self] in self?.send() }
            timer = t
            t.resume()
            send(true)
        }
    }
    func report(_ note:AgentUpdate) {
        queue.async { [self] in
            guard timer != nil else { return }
            event.calls += 1
            event.lastCall = "Agent update"
            event.update = note
            send(true)
            event.update = nil
        }
    }

    func command(_ name:String, file:String?, operation:String?, failed:Bool = false) {
        queue.async { [self] in
            guard timer != nil else { return }
            event.calls += 1
            let actions = ["ivgobo_environment":"Inspect environment","ivgobo_list":"List files",
                "ivgobo_models":"Inspect models","ivgobo_media":"Inspect media","ivgobo_read":"Read source",
                "ivgobo_create":"Create source","ivgobo_patch":"Edit source","ivgobo_text_paths":"Shape text",
                "ivgobo_origin":"Inspect output"]
            let projectActions = ["ensure":"Connect project","create":"Create project","open":"Open project",
                                  "save":"Save project","list":"List projects","status":"Check project","close":"Close project"]
            let projectAction = name == "ivgobo_project" ? projectActions[operation ?? ""] : nil
            let action = actions[name] ?? projectAction ?? (operation == "preflight" ? "Validate batch" : nil)
            let controls = ["status":"Check batch","result":"Get result","image":"Get frame","pause":"Pause batch",
                            "cancel":"Cancel batch","resume":"Resume batch","start":"Start batch"]
            let tools = ["ivgobo_status":"Check render","ivgobo_cancel":"Cancel render","ivgobo_render":"Start render",
                         "ivgobo_execute":"Run batch","ivgobo_run":controls[operation ?? ""] ?? "Batch request"]
            event.lastCall = failed ? "Request failed" : action ?? tools[name] ?? "Tool call"
            if failed && log == nil && !event.batching {
                event.job = ""
                event.total = 0
                event.done = 0
                event.format = ""
                event.elapsed = 0
                event.batch = ""; event.renderStates = nil
                event.step = ""
                event.steps = 0
                event.completed = 0
                event.source = ""
                event.libraries = []
                event.action = "Request failed"
                event.stage = "failed"
                event.time = Date()
                send(true)
                return
            }
            guard log == nil, !event.batching else { return }
            guard let action else { return }
            event.action = action
            event.time = Date()
            event.source = ActivityEvent.label(file)
            event.output = ""
            event.stage = "idle"
            event.batch = ""; event.renderStates = nil
            event.step = ""
            event.steps = 0
            event.completed = 0
            event.total = 0
            event.done = 0
            event.job = ""
            event.libraries = []
            event.format = ""
            event.bitrate = nil
            event.elapsed = 0
            send(true)
        }
    }
    func track(id:String, log:RenderLog, source:String, format:String, width:Int, height:Int, fps:Int,
               total:Int, batch:Bool, renderName:String) {
        queue.async { [self] in
            self.log = log
            stopping = false
            if !batch {
                event.batch = ""; event.renderStates = nil
                event.step = ""
                event.steps = 0
                event.completed = 0
                event.batching = false
            }
            event.job = id
            event.renderName = renderName
            event.source = ActivityEvent.label(source)
            event.action = format == "png" ? "Render frame" : "Render video"
            event.time = Date()
            event.started = event.time
            event.elapsed = 0
            event.stage = "preparing"
            event.width = width
            event.height = height
            event.fps = fps
            event.format = format
            event.total = total
            event.done = 0
            event.libraries = []
            event.bitrate = nil
            event.output = ""
            send(true)
        }
    }
    func stopRequested(id: String) {
        queue.async { [self] in
            guard event.job == id, log != nil else { return }
            stopping = true
            event.stage = "stopping"
            event.action = "Stopping render"
            event.time = Date()
            send(true)
        }
    }
    private func finalState(_ state:String, log:RenderLog) -> String {
        guard state == "done" else { return stopping && state == "failed" ? "cancelled" : state }
        // The child has exited. Wait here for the stderr reader to consume its
        // last progress line, even if the client never polls.
        _ = log.detail
        if event.format == "png" { return state }
        guard let format = ExportFormat(rawValue:event.format),
              log.movieReceipt(for:format, frames:event.total) != nil else { return "failed" }
        return state
    }
    private func captureProgress(_ log:RenderLog) {
        if let last = log.snapshot, last.total == event.total {
            event.libraries = last.libraries ?? []
            event.done = last.done
        }
        if let start = event.started { event.elapsed = max(0,Date().timeIntervalSince(start)) }
    }
    // A resumed publication may have no live render associated with its step.
    func finished(id:String, state:String, output:String) {
        queue.async { [self] in
            guard let log, !event.job.isEmpty, (id.isEmpty ? event.batching : event.job == id) else { return }
            let state = finalState(state,log:log)
            captureProgress(log)
            self.log = nil
            event.stage = state
            if event.batching, var codes=event.renderStates, let index=codes.firstIndex(of:"r") {
                codes.replaceSubrange(index...index,with:state=="done" ? "d" : state=="cancelled" ? "c" : "f")
                event.renderStates=codes
            }
            event.action = state == "done" ? "Render complete" : state == "cancelled" ? "Cancelled" : "Render failed"
            if state == "failed" && log.detail.contains("WebGL shader error:") {
                event.renderName = "WebGL shader error"
            }
            event.time = Date()
            if state == "done" {
                event.done = event.total
                if event.batching { event.completed = min(event.steps,event.completed+1) }
                event.output = ActivityEvent.label(output)
                event.bitrate = log.metrics?["actual_mbps"] as? Double
                if event.format != "png" { event.preview = event.output }
            }
            send(true)
        }
    }
    func completeStep(_ step:String,success:Bool) {
        queue.async { [self] in
            guard event.batching, event.step == step else { return }
            event.stage = success ? "done" : "failed"
            event.time = Date()
            if success { event.completed = min(event.steps,event.completed+1) }
            send(true)
        }
    }
    func batch(_ id:String, state:String, step:String?, tool:String?, file:String?, count:Int, total:Int, renders:String) {
        queue.async { [self] in
            let changed = event.batch != id
            event.batch = ActivityEvent.label(id)
            event.renderStates = renders.isEmpty ? nil : renders
            event.completed = count
            event.steps = total
            event.batching = state == "running"
            event.time = Date()
            if changed {
                event.preview = ""
                event.job = ""
                event.output = ""
                event.format = ""
                event.total = 0
                event.done = 0
                event.libraries = []
                event.bitrate = nil
                event.elapsed = 0
            }
            if let step {
                event.step = ActivityEvent.label(step)
                event.action = String((tool ?? "ivgobo_step").dropFirst(7)).capitalized
                event.source = ActivityEvent.label(file)
                event.job = ""
                event.output = ""
                event.total = 0
                event.done = 0
                event.format = ""
                event.elapsed = 0
                event.bitrate = nil
                event.libraries = []
            } else {
                event.action = state == "done" ? "Batch complete" : "Batch " + state
                // Cancellation or a publication failure can bypass finished().
                // Keep the last available sample without waiting on either pipe.
                if let log, !event.job.isEmpty { captureProgress(log) }
                self.log = nil
            }
            event.stage = state
            send(true)
        }
    }
    func disconnect() {
        queue.sync {
            guard !closed else { return }
            timer?.cancel()
            timer = nil
            event.connected = false
            send(true)
            closed = true
            port = nil
        }
    }
}
