import Foundation

final class BatchCoordinator {
    private let tools: ProjectTools
    private let version: String
    private var current: BatchJob?
    var running: Bool { current?.running == true }

    init(tools: ProjectTools, version: String) {
        self.tools = tools
        self.version = version
    }

    static let catalog: [Tool] = {
        let string: JSON = ["type": "string"]
        let bool: JSON = ["type": "boolean"]
        let pos: JSON = ["type": "integer", "minimum": 0, "maximum": 8191]
        let size: JSON = ["type": "integer", "minimum": 1, "maximum": 8192]
        let step: JSON = [
            "type": "object", "required": ["id","name","arguments"], "additionalProperties": false,
            "properties": ["id": string, "name": ["type": "string", "enum": [
                "ivgobo_create","ivgobo_patch","ivgobo_read","ivgobo_render"]],
                "arguments": ["type": "object"], "depends_on": ["type": "array", "items": string]]
        ]
        let common: [String: JSON] = [
            "steps": ["type": "array", "minItems": 1, "maxItems": 256, "items": step],
            "run_id": string, "expected_revision": string, "details": bool,
            "on_error": ["type": "string", "enum": ["stop","continue"]]
        ]
        var execute = common, run = common
        execute["preflight"] = bool
        execute["wait_ms"] = ["type": "integer", "minimum": 0, "maximum": 10000]
        run["operation"] = ["type": "string", "enum": ["list","start","status","pause","resume","cancel","result","image"]]
        run["step"] = string
        run["x"] = pos
        run["y"] = pos
        run["width"] = size
        run["height"] = size
        return [
            Tool("execute", """
                Run ordered steps in one project. Use the single tools' arguments, optionally output on render. \
                Reference an earlier field with {"$ref":"stepId.file"} or use depends_on. \
                Pass a stable run_id for safe retries. preflight=true validates without writing and returns run_id and revision. \
                Reuse both as run_id and expected_revision. Wait up to wait_ms (default 3000), then poll ivgobo_run. \
                on_error defaults to stop. Compact starts give expected_outputs (step ID to primary filename). \
                details=true gives step output and additional names. Wait for output_ready on render steps.
                """, execute, optional: execute.keys.filter { $0 != "steps" }),
            Tool("run", """
                list takes no arguments and returns up to 16 recorded states from the newest 64 journals. Check status before relying on outputs. \
                start takes the same steps as ivgobo_execute and returns immediately. Compact starts include expected_outputs. \
                Other operations take run_id. Wait for output_ready on render steps in details=true. \
                A history status is read-only. Check recorded_state and details for output verification. Do not resume it. \
                Poll status with optional details=true. Pause after this step, cancel now or resume unfinished work. After reconnecting, cancel a stopped run even if its inputs changed. \
                Closing the client pauses the run. After a crash, resume the same run to finish publishing prepared files. Use result with step for one receipt or read text. \
                Use image with step for a PNG, optionally cropped with x,y,width,height.
                """, run, optional: run.keys.filter { $0 != "operation" })
        ]
    }()

    func shutdown() { current?.disconnect() }

    private func summary(_ doc: JSON, details: Bool, starting: Bool = false) throws -> JSON {
        guard var rows = doc["rows"] as? [JSON], let request = doc["request"] as? JSON else {
            throw Failure("Missing run data")
        }
        let keys = ["state","revision","elapsed_ms","current","frame_total","frame_progress","detail","project_warning"] + RenderProgress.keys
        var body = doc.filter { keys.contains($0.key) }
        let failedAtExecution = rows.first { $0["state"] as? String == "failed" }
        // Recheck terminal receipts without rewriting the recoverable checkpoint.
        if !["running","pausing","cancelling"].contains(doc["state"] as? String ?? "") {
            for i in rows.indices where rows[i]["state"] as? String == "done" &&
                                        ["ivgobo_render","ivgobo_create","ivgobo_patch"].contains(rows[i]["name"] as? String ?? "") {
                do {
                    try BatchStep.verifyPublished(rows[i], directory: tools.directory)
                    rows[i]["verified"] = true
                }
                catch {
                    rows[i]["verified"] = false
                    rows[i]["recorded_state"] = "done"
                    body["recorded_state"] = doc["state"]
                    rows[i]["state"] = "failed"
                    rows[i]["detail"] = String(describing: error)
                    if body["state"] as? String == "done" { body["state"] = "failed" }
                }
            }
        }
        body["run_id"] = request["run_id"]
        body["total"] = rows.count
        body["counts"] = Dictionary(grouping: rows, by: { $0["state"] as? String ?? "unknown" }).mapValues(\.count)
        body["completed"] = rows.filter { $0["state"] as? String == "done" }.count
        // A finalization failure can affect the entire batch without any
        // failed step. Keep that cause when a later file check also fails.
        let generalFailure = doc["state"] as? String == "failed" && doc["detail"] != nil
        let changed = rows.first { $0["verified"] as? Bool == false }
        if let changed {
            body["verification_detail"] = changed["detail"]
            body["verification_step"] = changed["id"]
        }
        if let error = failedAtExecution ?? (generalFailure ? nil : changed) {
            body["failed_step"] = error["id"]
            body["detail"] = error["detail"]
        }
        if details {
            body["steps"] = rows.map { row -> JSON in
                var step = row.filter { !["stamp","additional_stamps","publication_id"].contains($0.key) }
                if step["name"] as? String == "ivgobo_render" {
                    step["output_ready"] = step["state"] as? String == "done"
                }
                return step
            }
        } else if starting {
            // Do not repeat the list on every poll or duplicate all part/layer names.
            var primary = [String:String]()
            for row in rows where row["name"] as? String == "ivgobo_render" {
                if let key = row["id"] as? String { primary[key] = row["output"] as? String }
            }
            if !primary.isEmpty { body["expected_outputs"] = primary }
        }
        return try result(body)
    }

    // Never replay archived requests or return source, paths, diagnostics or a live success state.
    private func history(_ doc: JSON, id: String, details: Bool) throws -> JSON {
        guard let rows = doc["rows"] as? [JSON], (1...256).contains(rows.count),
              let state = doc["state"] as? String,
              ["running","done","paused","failed","cancelled"].contains(state)
        else { throw Failure("Invalid history record") }
        var steps = [JSON]()
        var counts = [String:Int]()
        for row in rows {
            guard let name = row["name"] as? String,
                  ["ivgobo_create","ivgobo_patch","ivgobo_read","ivgobo_render"].contains(name),
                  let status = row["state"] as? String,
                  ["pending","running","done","publishing","failed","cancelled","skipped"].contains(status)
            else { throw Failure("Invalid history step") }
            counts[status, default: 0] += 1
            var step: JSON = ["id": try batchID(row["id"]), "name": name, "state": status]
            if status == "done", name != "ivgobo_read" {
                if let file = row["output"] as? String {
                    try BatchFiles.validate(file, extensions: ["html","htm","svg","png","mp4","mov","webp"])
                    step["output"] = file
                    step["available"] = (try? BatchFiles.stamp(tools.directory.appendingPathComponent(file))) != nil
                }
                let canVerify = name == "ivgobo_render" || row["output_hash"] is String
                step["verified"] = canVerify && (try? BatchStep.verifyPublished(row, directory: tools.directory)) != nil
            }
            steps.append(step)
        }
        var body: JSON = ["run_id":id, "state":"history", "recorded_state":state,
                          "read_only":true, "resumable":false, "total":rows.count, "counts":counts]
        if details { body["steps"] = steps }
        return try result(body)
    }

    private func retrieve(_ doc: JSON, _ args: JSON, image: Bool) throws -> JSON {
        let id = try batchID(args["step"])
        guard let rows = doc["rows"] as? [JSON], let request = doc["request"] as? JSON,
              let index = rows.firstIndex(where: { $0["id"] as? String == id }) else {
            throw Failure("Unknown step")
        }
        var row = rows[index]
        guard row["state"] as? String == "done" else { throw Failure("Step has not completed") }
        try BatchStep.verifyPublished(row, directory: tools.directory)
        if row["name"] as? String == "ivgobo_render" { row["output_ready"] = true }
        row.removeValue(forKey:"additional_stamps")
        row.removeValue(forKey: "stamp")
        if image {
            guard row["name"] as? String == "ivgobo_render", row["frame"] != nil,
                  let path = row["output"] as? String, path.lowercased().hasSuffix(".png")
            else { throw Failure("Choose a completed PNG step") }
            var crop = args
            crop["image"] = true
            return try RenderTask.inspect(row, directory: tools.directory, args: crop)
        }
        if row["name"] as? String == "ivgobo_read" {
            let plan = try BatchPlan(request, tools: tools, identity: BatchStore.identity(tools, version), readingResult: true)
            guard plan.revision == doc["revision"] as? String, plan.steps.indices.contains(index)
            else { throw Failure("Source revision changed") }
            row["html"] = plan.steps[index].fields["html"]
        }
        return try result(row)
    }

    func call(_ name: String, _ args: JSON) throws -> JSON {
        guard name=="ivgobo_run", args["operation"] as? String=="status" else {
            return try perform(name,args)
        }
        // A poll can meet the final document autosave. Retry the read only,
        // reopening and checking the complete project identity each time.
        for delay in [0.005,0.010,0.020,0.040] {
            do { return try perform(name,args) }
            catch DocumentError.locked { Thread.sleep(forTimeInterval:delay) }
        }
        return try perform(name,args)
    }

    private func perform(_ name: String, _ args: JSON) throws -> JSON {
        let execute = name == "ivgobo_execute"
        let op = execute ? "start" : args["operation"] as? String ?? ""
        if op == "list" {
            guard args.count == 1 else { throw Failure("list takes no arguments") }
            return try result(["runs": try BatchStore.recent(tools, version: version)])
        }
        let details = args["details"] as? Bool ?? false
        var allowed: Set<String> = ["operation","run_id","details"]
        if op == "start" { allowed.formUnion(["steps","expected_revision","on_error","preflight","wait_ms"]) }
        if op == "image" || op == "result" { allowed.insert("step") }
        if op == "image" { allowed.formUnion(["x","y","width","height"]) }
        guard allowed.isSuperset(of: args.keys) else { throw Failure("Unexpected arguments for \(op)") }
        let id = try batchID(args["run_id"] ?? (op == "start" ? UUID().uuidString.lowercased() : ""))
        let identity = try BatchStore.identity(tools, version)
        var request: JSON = ["run_id": id, "on_error": args["on_error"] ?? "stop"]
        request["steps"] = args["steps"]
        let expected = args["expected_revision"] as? String
        if args["preflight"] as? Bool == true {
            let plan = try BatchPlan(request, tools: tools, identity: identity)
            if let expected, expected != plan.revision { throw Failure("Source revision changed") }
            return try summary(["request": request, "revision": plan.revision, "state": "validated",
                                "rows": plan.steps.map(\.pending)], details: details, starting: true)
        }

        if let job = current, job.running, job.plan.id == id {
            guard job.plan.identity == identity else { throw Failure("Project changed") }
            switch op {
            case "start":
                guard try batchHash(request) == job.plan.fingerprint, expected == nil || expected == job.plan.revision
                else { throw Failure("Run request or revision differs") }
            case "cancel", "pause": job.control(op)
            case "result","image": return try retrieve(job.status(), args, image: op == "image")
            default: break
            }
            return try summary(job.status(), details: details, starting: op == "start")
        }
        let store = try BatchStore(tools: tools, version: version, id: id, create: op == "start")
        guard store.identity == identity else { throw Failure("Project changed") }
        var release = false
        defer { if release { store.release() } }
        if op == "start" || op == "resume" || op == "cancel" {
            try store.acquire()
            release = true
        }
        var previous = try op == "cancel" ? store.loadForCancellation() : store.load(allowHistory: op == "status")
        if op != "cancel", let doc = previous, doc["identity"] as? String != identity {
            return try history(doc, id: id, details: details)
        }
        if var doc = previous {
            if doc["state"] as? String == "running" {
                // With no active writer, a stale running record is safe to retry.
                if !release, (try? store.acquire()) != nil {
                    release = true
                    doc = try store.load() ?? doc
                }
                if release && doc["state"] as? String == "running" {
                    doc["state"] = "interrupted"
                    doc["current"] = nil
                    doc["frame_total"] = nil
                    doc["rows"] = (doc["rows"] as? [JSON] ?? []).map { row in
                        guard row["state"] as? String == "running" else { return row }
                        var pending = row
                        pending["state"] = "pending"
                        return pending
                    }
                    previous = doc
                }
            }
            switch op {
            case "status": return try summary(doc, details: details)
            case "image","result": return try retrieve(doc, args, image: op == "image")
            case "cancel":
                // The writer lock excludes every other publisher. Retire only a
                // checkpoint with no pending publication, even if its inputs changed.
                if release, doc["state"] as? String == "done" {
                    let lease = try UpdateLease.work(tools.engine)
                    defer { withExtendedLifetime(lease) {} }
                    guard try BatchStore.identity(tools,version) == identity else { throw Failure("Project changed") }
                    #if IVGOBO_SPARKLE || IVGOBO_UPDATE_LAB
                    store.reconcileMarker(retiring:doc["identity"] as? String)
                    #endif
                    if doc["identity"] as? String != identity { return try history(doc,id:id,details:details) }
                    return try summary(doc,details:details)
                }
                guard release, let state = doc["state"] as? String,
                      ["paused","interrupted","failed","cancelled"].contains(state),
                      var rows = doc["rows"] as? [JSON], !rows.isEmpty,
                      let request = doc["request"] as? JSON, let steps = request["steps"] as? [JSON],
                      steps.count == rows.count, doc["current"] == nil else {
                    throw Failure("Only stopped batches can be cancelled here")
                }
                for i in rows.indices {
                    guard let id = rows[i]["id"] as? String, id == steps[i]["id"] as? String,
                          let tool = rows[i]["name"] as? String, tool == steps[i]["name"] as? String,
                          rows[i]["publication_id"] == nil, let status = rows[i]["state"] as? String,
                          ["done","cancelled","failed","skipped","pending"].contains(status)
                    else { throw Failure("Resume to finish publication before cancelling") }
                    if status == "pending" { rows[i]["state"] = "cancelled" }
                }
                let lease = try UpdateLease.work(tools.engine)
                defer { withExtendedLifetime(lease) {} }
                guard try BatchStore.identity(tools, version) == identity else { throw Failure("Project changed") }
                if state != "cancelled" {
                    doc["rows"] = rows
                    doc["state"] = "cancelled"
                    try store.save(doc)
                }
                #if IVGOBO_SPARKLE || IVGOBO_UPDATE_LAB
                store.reconcileMarker(retiring:doc["identity"] as? String)
                #endif
                if doc["identity"] as? String != identity {
                    return try history(doc, id:id, details:details)
                }
                return try summary(doc, details: details)
            case "resume":
                guard let saved = doc["request"] as? JSON else { throw Failure("Invalid checkpoint") }
                request = saved
            case "start": break
            default: throw Failure("Use the active client to pause or cancel a running batch")
            }
        } else if op != "start" { throw Failure("Unknown run in this project") }

        let plan = try BatchPlan(request, tools: tools, identity: identity, saved: previous)
        if let expected, expected != plan.revision { throw Failure("Source revision changed") }
        if let previous, op == "start" || previous["state"] as? String == "done" {
            return try summary(previous, details: details, starting: op == "start")
        }
        guard !running, !tools.rendering else { throw Failure("A job is already running") }
        let job = try BatchJob(plan: plan, previous: previous, store: store, tools: tools, version: version)
        release = false
        current = job
        job.start()
        if execute { job.wait(integer(args["wait_ms"]) ?? 3000) }
        return try summary(job.status(), details: details, starting: op == "start")
    }
}
