import Foundation
import Darwin

func errorResponse(_ id: Any, _ code: Int, _ message: String, data: JSON? = nil) -> JSON {
    var error: JSON = ["code": code, "message": message]
    if let data { error["data"] = data }
    return ["jsonrpc": "2.0", "id": id, "error": error]
}

/// Only this adapter owns the MCP client's standard streams. Renderers are children
/// of the Rust executable with their own pipes, and never inherit the RPC streams.
final class ProtocolServer {
    private(set) var tools: ProjectTools
    let version: String
    private let serverInfo: [String: String]
    private lazy var batches = BatchCoordinator(tools: tools, version: version)
    private let catalog = Tool.catalog + BatchCoordinator.catalog + [ProtocolServer.projectTool]
    private let modern = "2026-07-28"
    private let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private let prefix = "io.modelcontextprotocol/"
    private var initialized = false
    private var ready = false
    private var announced = false

    init(engine: String, version: String, document: String? = nil) throws {
        let executable = URL(fileURLWithPath: engine).standardizedFileURL.resolvingSymlinksInPath()
        let identity = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/BuildID.txt")
        var info = ["name": "ivgobo", "version": version]
        if let value = try? String(contentsOf: identity, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), UUID(uuidString: value) != nil {
            info["build_id"] = value
        }
        self.serverInfo = info
        let startup = try UpdateLease.work(executable)
        defer { withExtendedLifetime(startup) {} }
        tools = try ProjectTools(engine: executable, document: document)
        self.version = version
        if document != nil { tools.monitor() }
    }

    private var client: String?
    private var closed = false
    private var embedded: Bool { client == "ivgobo-chat" }
    private static let projectTool = Tool("project", """
        Manage the IVGobo document in this workspace. ensure takes no file and resumes the single document or creates it. \
        list returns filenames. If ambiguous use open with file. create never overwrites. \
        status reports the document and window separately, without switching. window opened confirms the match. After unconfirmed, check status instead of recreating. save commits local source and movie selections (optional source and clip filenames). \
        Managed documents autosave. close releases this document without removing files. Finish active work before switching. \
        Optional activity reports external work in the viewer without editing the document. Use kind and state. \
        For updates reuse the returned activity_id, with optional percent (0–99) while running. \
        All names are plain filenames in this folder. In chat, a document switch is shown after the reply.
        """, ["operation":["type":"string","enum":["ensure","list","status","create","open","save","close","activity"]],
              "kind":["type":"string","enum":AgentUpdate.TaskKind.allCases.map(\.rawValue)],
              "state":["type":"string","enum":AgentUpdate.State.allCases.map(\.rawValue)],
              "activity_id":["type":"string"],"percent":["type":"integer","minimum":0,"maximum":99],
              "file":["type":"string"],"source":["type":"string"],"clip":["type":"string"]],
              optional:["file","source","clip","kind","state","activity_id","percent"])

    private func connect(_ label:String?) {
        client=label
        tools.reporter?.connect(label,version:version,buildID:serverInfo["build_id"].flatMap { UUID(uuidString:$0) })
    }

    private func documents() throws -> [String] {
        let entries=try FileManager.default.contentsOfDirectory(atPath:tools.directory.path)
        let names=entries.filter { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".ivgobo") }.sorted()
        guard names.count <= 1024 else { throw Failure("Too many projects. Launch MCP with the intended .ivgobo file.") }
        return names
    }

    private func named(_ file:String) throws -> URL {
        guard !file.hasPrefix("."), !file.contains(":"), !file.contains("/"), !file.contains("\\"),
              file.utf8.count <= 255, file.rangeOfCharacter(from:.controlCharacters)==nil,
              file.count>7, file.lowercased().hasSuffix(".ivgobo") else { throw DocumentError.invalidPath }
        return tools.directory.appendingPathComponent(file)
    }

    private func planFile(_ file:String? = nil) throws -> (url:URL,file:ProjectFile) {
        let leaf=tools.directory.lastPathComponent
        let proposed=(try? named(leaf+".ivgobo"))?.lastPathComponent ?? "IVGobo.ivgobo"
        let url=try named(file ?? proposed)
        if let plan=tools.planned,plan.url==url { return plan }
        return (url,ProjectFile(settings:VideoSettings(),name:url.deletingPathExtension().lastPathComponent))
    }

    private func bind(_ target:URL?, expected:UUID? = nil) throws {
        let next=try ProjectTools(engine:tools.engine,document:target?.lastPathComponent,directory:tools.directory)
        if let expected, next.binding?.id != expected { throw DocumentError.wrongSession }
        tools.reporter?.disconnect()
        tools=next
        batches=BatchCoordinator(tools:next,version:version)
        closed = target == nil
        if !closed {
            next.monitor()
            connect(client)
        }
    }

    private func select(_ operation:String,file:String?,preflight:Bool = false) throws -> String {
        guard !tools.rendering && !batches.running else { throw Failure("A render or batch is active. Wait before changing projects.") }
        let previous=tools.binding == nil ? nil : tools.scope
        if operation=="ensure",let doc=tools.binding {
            _ = try tools.metadata()
            doc.manage(notifyViewer:!embedded)
            return embedded ? "chat" : doc.window(.open)
        }
        try tools.binding?.save()
        var name=file
        if operation=="ensure" {
            let choices=try documents()
            guard choices.count <= 1 else {
                throw Failure("Multiple projects. Use ivgobo_project list, then open the matching file.")
            }
            name=choices.first
        }
        if operation=="create" || (operation=="ensure" && name==nil) {
            let plan=try planFile(name)
            if preflight { tools.planned=plan; return "planned" }
            let session=ProjectSession()
            do { try session.createCopy(plan.url,value:plan.file) }
            catch DocumentError.exists where operation=="ensure" {
                // A concurrent initializer may have published the same leaf.
                try session.open(plan.url)
            }
            try bind(plan.url,expected:session.file?.id)
        } else {
            guard let name else { throw Failure("Pass the .ivgobo file to open.") }
            try bind(named(name))
        }
        guard let doc=tools.binding else { throw DocumentError.noProject }
        doc.manage(notifyViewer:!embedded)
        return embedded ? "chat" : doc.window(.open,previous:previous)
    }

    private func projectCall(_ args:JSON) throws -> JSON {
        let op=args["operation"] as? String ?? ""
        let file=args["file"] as? String
        if op=="activity" {
            guard !closed, try tools.metadata() != nil else { throw DocumentError.noProject }
            guard Set(["operation","kind","state","activity_id","percent"]).isSuperset(of:args.keys),
                  let kind=AgentUpdate.TaskKind(rawValue:args["kind"] as? String ?? ""),
                  let state=AgentUpdate.State(rawValue:args["state"] as? String ?? ""),
                  let id=UUID(uuidString:args["activity_id"] as? String ?? UUID().uuidString)
            else { throw Failure("Activity requires kind and state. Use the returned activity_id for updates.") }
            let update=AgentUpdate(id:id,kind:kind,state:state,progress:integer(args["percent"]))
            guard update.valid else { throw Failure("Send percent only while running.") }
            tools.reporter?.report(update)
            return try result(["activity_id":id.uuidString,"state":state.rawValue,"kind":kind.rawValue])
        }
        if op=="ensure", args["file"] != nil {
            throw Failure("Use ensure without file, or open with file for an existing project, or create with file for a new project.")
        }
        let allowed:Set<String> = op=="save" ? ["operation","source","clip"] :
            ["create","open"].contains(op) ? ["operation","file"] : ["operation"]
        guard allowed.isSuperset(of:args.keys) else { throw Failure("Unexpected arguments for project operation.") }
        if op=="list" { return try result(["files":try documents()]) }
        var window:String?
        if op=="close" || op=="save" {
            guard !tools.rendering && !batches.running else { throw Failure("Wait for the active job before saving or closing.") }
            guard let doc=tools.binding else { throw DocumentError.noProject }
            if op=="save" {
                try doc.save(source:args["source"] as? String,clip:args["clip"] as? String)
                if !embedded && !doc.automatic { _ = doc.window(.refresh) }
            } else {
                try doc.save()
                window=embedded ? "chat" : doc.window(.close)
                if window=="busy" { throw Failure("The viewer is busy or has unsaved edits. Try again after saving.") }
                try bind(nil)
            }
        } else if op == "status" {
            if let doc=tools.binding { window=embedded ? "chat" : doc.window(.status) }
        } else { window=try select(op,file:file) }
        var body:JSON=["state":tools.binding != nil ? "open" : closed ? "closed" : "unbound",
                       "autosave":tools.binding?.automatic ?? false]
        body["project"]=try tools.metadata()
        body["window"]=window
        if window=="unconfirmed" {
            body["window_warning"]="Project bound. Viewer not confirmed yet. Use project status to check the window. Do not recreate the project."
        }
        body["project_warning"]=tools.binding?.warning
        return try result(body)
    }

    private func prepare(_ name:String,_ args:JSON) throws {
        if closed {
            guard name=="ivgobo_environment" else { throw Failure("Project closed. Use ivgobo_project ensure, open or create.") }
            return
        }
        guard tools.binding==nil else { return }
        if ["ivgobo_environment","ivgobo_create","ivgobo_patch","ivgobo_render","ivgobo_execute","ivgobo_run"].contains(name) {
            if name=="ivgobo_run", let op=args["operation"] as? String, op != "start",
               try documents().isEmpty { throw Failure("No project here. Open the project that owns this run.") }
            let preflight=name=="ivgobo_execute" && args["preflight"] as? Bool == true
            _ = try select("ensure",file:nil,preflight:preflight)
        }
    }

    private func respond(_ line: Data) -> JSON? {
        let parsed: Any
        do { parsed = try JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) }
        catch { return errorResponse(NSNull(), -32700, "Invalid JSON") }
        guard let msg = parsed as? JSON, msg["jsonrpc"] as? String == "2.0",
              let method = msg["method"] as? String else {
            return errorResponse(NSNull(), -32600, "Expected a single JSON-RPC request")
        }
        if msg["id"] == nil {
            if method == "notifications/initialized" && initialized { ready = true }
            return nil
        }
        guard let id = msg["id"], id is String || integer(id) != nil else {
            return errorResponse(NSNull(), -32600, "Invalid request ID")
        }
        guard msg["params"] == nil || msg["params"] is JSON else {
            return errorResponse(id, -32602, "Expected an object for params")
        }
        let params = msg["params"] as? JSON ?? [:]
        let meta = params["_meta"] as? JSON
        let requested = meta?[prefix + "protocolVersion"] as? String
        let info = serverInfo
        let capabilities: JSON = ["tools": ["listChanged": false]]
        func complete(_ payload: JSON, cacheable: Bool = false) -> JSON {
            var result = payload
            if requested != nil {
                result["resultType"] = "complete"
                result["_meta"] = [prefix + "serverInfo": info]
                if cacheable {
                    result["ttlMs"] = 0
                    result["cacheScope"] = "private"
                }
            }
            return ["jsonrpc": "2.0", "id": id, "result": result]
        }

        if let requested {
            guard requested == modern else {
                return errorResponse(id, -32022, "Unsupported protocol version",
                    data: ["requested": requested, "supported": [modern] + legacy])
            }
            guard meta?[prefix + "clientCapabilities"] is JSON else {
                return errorResponse(id, -32602, "Missing clientCapabilities")
            }
            if !announced {
                connect((meta?[prefix + "clientInfo"] as? JSON)?["name"] as? String)
                announced = true
            }
            if method == "server/discover" {
                return complete(["supportedVersions": [modern] + legacy,
                                 "capabilities": capabilities], cacheable: true)
            }
        } else {
            if method == "initialize" {
                guard let v = params["protocolVersion"] as? String, params["capabilities"] is JSON,
                      params["clientInfo"] is JSON else {
                    return errorResponse(id, -32602, "Invalid initialize parameters")
                }
                connect((params["clientInfo"] as? JSON)?["name"] as? String)
                initialized = true
                ready = false
                return complete(["protocolVersion": legacy.contains(v) ? v : legacy[0],
                                 "serverInfo": info, "capabilities": capabilities])
            }
            if method == "ping" { return complete([:]) }
            guard ready else { return errorResponse(id, -32600, "Initialize first or send MCP request metadata") }
        }

        switch method {
        case "tools/list":
            return complete(["tools": catalog.map(\.descriptor)], cacheable: true)
        case "tools/call":
            guard let name = params["name"] as? String,
                  let tool = catalog.first(where: { $0.name == name }),
                  (params["arguments"] == nil || params["arguments"] is JSON) else {
                return errorResponse(id, -32602, "Unknown tool or invalid arguments")
            }
            do {
                let args = params["arguments"] as? JSON ?? [:]
                try tool.validate(args)
                let admission = try UpdateLease.work(tools.engine)
                defer { withExtendedLifetime(admission) {} }
                #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
                let buildFile = tools.engine.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("Resources/BuildID.txt")
                guard let started = serverInfo["build_id"],
                      (try? String(contentsOf:buildFile,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)) == started
                else { throw UpdateLease.Issue.stale }
                #endif
                // Help works even in an empty folder or with several documents.
                // No project preparation, render finalization or catalog loading.
                if name == "ivgobo_environment", args["guide"] as? String == ProductGuide.identifier {
                    let markdown = try ProductGuide.markdown(engine: tools.engine)
                    return complete(try result(["guide":ProductGuide.identifier, "markdown":markdown]))
                }
                tools.finishMovie()
                if name=="ivgobo_project" {
                    let packet=try projectCall(args)
                    if args["operation"] as? String != "activity" {
                        tools.reporter?.command(name,file:tools.binding?.url.lastPathComponent,operation:args["operation"] as? String)
                    }
                    return complete(packet)
                }
                // Looking up a receipt from a fresh connection must never request
                // a viewer handoff, start autosave or bind the next command.
                if !closed, tools.binding == nil,
                   name == "ivgobo_status" || (name == "ivgobo_run" &&
                    ["list","status","image","result"].contains(args["operation"] as? String ?? "")) {
                    let candidates = try documents()
                    guard candidates.count <= 1 else { throw Failure("Open the matching project before checking jobs.") }
                    guard let leaf = candidates.first else {
                        if name == "ivgobo_status" && args["job"] as? String == "recent" { return complete(try result(["jobs":[JSON]()])) }
                        if args["operation"] as? String == "list" { return complete(try result(["runs":[JSON]()])) }
                        throw Failure("Open the project that owns this job.")
                    }
                    let reader = try ProjectTools(engine:tools.engine,document:leaf,directory:tools.directory)
                    if name == "ivgobo_status" { return complete(try reader.call(name,args)) }
                    return complete(try BatchCoordinator(tools:reader,version:version).call(name,args))
                }
                try prepare(name,args)
                if name == "ivgobo_execute" || name == "ivgobo_run" {
                    let packet = try batches.call(name,args)
                    tools.reporter?.command(name,file:nil,operation:args["preflight"] as? Bool == true ? "preflight" : args["operation"] as? String)
                    return complete(packet)
                }
                if name == "ivgobo_render" && batches.running { throw Failure("A batch is running") }
                let packet = try tools.call(name,args)
                tools.reporter?.command(name,file:(args["to"] ?? args["file"]) as? String,operation:nil)
                return complete(packet)
            } catch {
                tools.reporter?.command(name,file:nil,operation:nil,failed:true)
                return complete(["isError": true, "content": [["type": "text", "text": (error as? DocumentError)?.errorDescription ?? "\(error)"]]])
            }
        default:
            return errorResponse(id, -32601, "Method not found")
        }
    }

    private func emit(_ response: JSON) throws {
        var output = try JSONSerialization.data(withJSONObject: response, options: [.withoutEscapingSlashes])
        output.append(10)
        try FileHandle.standardOutput.write(contentsOf: output)
    }

    func serve() throws {
        signal(SIGPIPE, SIG_IGN)
        defer { batches.shutdown(); tools.shutdown(); tools.reporter?.disconnect() }
        let input = FileHandle.standardInput
        var line = Data()
        var oversized = false
        let limit = 4 * 1024 * 1024
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            var position = chunk.startIndex
            while position < chunk.endIndex {
                let end = chunk[position...].firstIndex(of: 10) ?? chunk.endIndex
                if line.count + end - position > limit { oversized = true }
                if !oversized { line.append(chunk[position..<end]) }
                if end == chunk.endIndex { break }
                try autoreleasepool {
                    if oversized { try emit(errorResponse(NSNull(), -32600, "Request exceeds 4 MiB")) }
                    else if !line.isEmpty, let result = respond(line) { try emit(result) }
                }
                line.removeAll(keepingCapacity: false)
                oversized = false
                position = end + 1
            }
        }
    }
}
