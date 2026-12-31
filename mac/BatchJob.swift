import Foundation

/// The connection owns execution. Only the worker mutates step results. The RPC
/// thread sends control requests and reads copy-on-write snapshots under lock.
final class BatchJob: @unchecked Sendable {
    let plan: BatchPlan
    private let tools: ProjectTools
    private let version: String
    private let store: BatchStore
    private let group = DispatchGroup()
    private let lock = NSLock()
    private var snapshot: JSON
    private var signal: String?
    private var live = true
    private var updateLease: UpdateLease?
    private let started = ProcessInfo.processInfo.systemUptime
    private let elapsedBeforeStart: Int
    private var intent: String? { lock.withLock { signal } }
    var running: Bool {
        let finishing = lock.withLock { live && snapshot["state"] as? String != "running" }
        if finishing { group.wait() }
        return lock.withLock { live }
    }

    init(plan: BatchPlan, previous: JSON?, store: BatchStore, tools: ProjectTools, version: String) throws {
        updateLease = try UpdateLease.work(tools.engine)
        self.plan = plan
        self.tools = tools
        self.version = version
        self.store = store
        elapsedBeforeStart = integer(previous?["elapsed_ms"]) ?? 0
        let old = previous?["rows"] as? [JSON]
        let rows = plan.steps.enumerated().map { i, step -> JSON in
            if let row = old?[i], ["done","publishing"].contains(row["state"] as? String ?? "") { return row }
            return step.pending
        }
        snapshot = ["identity": plan.identity, "request": plan.request, "fingerprint": plan.fingerprint,
                    "revision": plan.revision, "state": "running", "rows": rows,
                    "elapsed_ms": elapsedBeforeStart]
        #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
        // Publish a marker before any work, including the first checkpoint.
        // A failed resume must never clear an earlier unfinished publication.
        try store.markBatch()
        do { try store.save(snapshot) }
        catch {
            if previous == nil { store.clearMarker() }
            throw error
        }
        #else
        try store.save(snapshot)
        #endif
    }

    func start() {
        DispatchQueue.global(qos: .utility).async(group: group) { [self] in
            run()
            #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
            // The in-memory state may differ from the last durable checkpoint.
            store.reconcileMarker()
            #endif
            store.release()
            updateLease = nil
            lock.withLock { live = false }
        }
    }

    func wait(_ milliseconds: Int) {
        if milliseconds > 0 { _ = group.wait(timeout: .now() + .milliseconds(milliseconds)) }
    }

    func control(_ action: String) {
        lock.withLock {
            if signal != "cancel" { signal = action }
        }
    }

    func disconnect() {
        control("disconnect")
        group.wait()
    }

    func status() -> JSON {
        lock.withLock {
            var doc = snapshot
            if doc["state"] as? String == "running" {
                doc["elapsed_ms"] = elapsedBeforeStart + Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            }
            if doc["state"] as? String == "running", let signal {
                doc["state"] = signal == "cancel" ? "cancelling" : "pausing"
            }
            return doc
        }
    }

    private func execute(_ step: BatchStep) throws -> JSON {
        guard try BatchStore.identity(tools, version) == plan.identity else { throw Failure("Project changed") }
        try step.checkInput(tools)
        var row = step.pending
        let ticket = step.output == nil ? nil : UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        if step.name == "ivgobo_render" {
            let task = try RenderTask(engine: tools.engine, directory: tools.directory,
                                      args: step.args, outputName: step.output, batchStage: ticket,
                                      reporter:tools.reporter, scope:tools.scope)
            var nextCheck = ProcessInfo.processInfo.systemUptime + 1
            while task.running {
                if ProcessInfo.processInfo.systemUptime >= nextCheck {
                    do {
                        guard try BatchStore.identity(tools, version) == plan.identity else { throw Failure("Project changed") }
                    } catch DocumentError.locked {
                        // A brief exclusive lock during document autosave is expected.
                    } catch {
                        task.stopAndWait()
                        throw Failure("Project changed during rendering")
                    }
                    nextCheck += 1
                }
                if let intent, intent != "pause" { task.cancel() }
                let progress = task.progress
                lock.withLock {
                    snapshot["frame_progress"] = progress.position
                    snapshot.merge(progress.fields()) { _, new in new }
                }
                Thread.sleep(forTimeInterval: 0.04)
            }
            let fields = task.fields()
            guard fields["state"] as? String == "done" else {
                throw Failure(fields["detail"] as? String ?? "Render stopped")
            }
            row.merge(fields) { _, new in new }
            if fields["frame"] != nil { row["frames_written"] = 1 }
            row.removeValue(forKey: "job")
        } else {
            _ = try tools.call(step.name, step.args, batchStage: ticket)
            row.merge(step.fields.filter { $0.key != "html" }) { _, new in new }
        }
        if let output = step.output, let ticket {
            let staged = tools.directory.appendingPathComponent(try BatchPublication.name(ticket))
            row["publication_id"] = ticket
            let url = staged.appendingPathComponent(output)
            let stamp = try BatchFiles.stamp(url)
            if !step.additional.isEmpty {
                var stamps = [String:String]()
                for extra in step.additional {
                    stamps[extra]=try BatchFiles.stamp(staged.appendingPathComponent(extra)).key
                }
                row["additional_stamps"]=stamps
            }
            if let hash=step.outputHash { row["output_hash"]=hash }
            row["stamp"] = stamp.key
            row["bytes"] = stamp.bytes
            try step.verify(row, directory: staged)
        }
        row["state"] = ticket == nil ? "done" : "publishing"
        return row
    }

    private func run() {
        var doc = lock.withLock { snapshot }
        var rows = doc["rows"] as! [JSON]
        let clock = { ProcessInfo.processInfo.systemUptime }
        let start = started
        let elapsed = elapsedBeforeStart
        var succeeded = Set<String>()
        var failed = false
        var invalidOutputs = Set<String>()
        // Preserve render order, including future jobs and resumed results.
        // Only state codes leave the worker, never arguments or scene contents.
        func renderStates(_ state:String) -> String {
            var result = ""
            for (i,item) in plan.steps.enumerated() where item.name == "ivgobo_render" {
                switch rows[i]["state"] as? String {
                case "done": result += invalidOutputs.contains(item.id) ? "f" : "d"
                case "failed": result += "f"
                case "skipped": result += "s"
                case "cancelled": result += "c"
                case "running","publishing": result += state == "failed" ? "f" : "r"
                default: result += state == "paused" ? "p" : state == "failed" ? "s" : "q"
                }
            }
            return result
        }
        func publish(_ state: String, active: BatchStep? = nil) throws {
            doc["state"] = state
            doc["rows"] = rows
            doc["elapsed_ms"] = elapsed + Int((clock() - start) * 1000)
            doc["current"] = active?.id
            doc["frame_total"] = nil
            if let active, active.name == "ivgobo_render" {
                doc["frame_total"] = try RenderOptions(active.args).end
            }
            if state != "running" {
                tools.binding?.finishBatch()
                doc["project_warning"] = tools.binding?.warning
            }
            try store.save(doc)
            lock.withLock { snapshot = doc }
            if state != "running" {
                tools.reporter?.batch(plan.id,state:state,step:nil,tool:nil,file:nil,count:succeeded.count,total:rows.count,renders:renderStates(state))
            }
        }
        func finish(_ i: Int, _ step: BatchStep) throws {
            guard try BatchStore.identity(tools, version) == plan.identity else { throw Failure("Project changed") }
            try step.checkInput(tools)
            try BatchPublication.finish(rows[i], step: step, in: tools.directory)
            rows[i].removeValue(forKey:"publication_id")
            rows[i]["state"] = "done"
            succeeded.insert(step.id)
            if let name=step.output {
                if step.name=="ivgobo_create" || step.name=="ivgobo_patch" {
                    tools.binding?.record(source:name,deferSave:true)
                } else if step.name=="ivgobo_render", step.args["frame"]==nil, let file=step.args["file"] as? String {
                    tools.binding?.record(source:file,clip:name,
                        fallback:(rows[i]["metrics"] as? JSON)?["fallback_origin"] as? JSON,
                        expected:rows[i]["stamp"] as? String,deferSave:true)
                }
            }
            if step.name == "ivgobo_render", let output = step.output {
                tools.reporter?.finished(id:"",state:"done",output:output)
            }
        }
        do {
            // Finish a durable publication before processing a pause or a later step.
            for (i, step) in plan.steps.enumerated() where rows[i]["state"] as? String == "publishing" {
                try finish(i, step)
                try publish("running")
            }
            for (i, step) in plan.steps.enumerated() {
                if rows[i]["state"] as? String == "done" {
                    succeeded.insert(step.id)
                    continue
                }
                if let intent {
                    if intent == "cancel" {
                        for j in i..<rows.count where rows[j]["state"] as? String != "done" {
                            rows[j]["state"] = "cancelled"
                        }
                    }
                    try publish(intent == "cancel" ? "cancelled" : "paused")
                    return
                }
                if (failed && !plan.keepGoing) || !succeeded.isSuperset(of: step.dependencies) {
                    rows[i]["state"] = "skipped"
                    rows[i]["detail"] = failed && !plan.keepGoing ? "Stopped after failure" : "Dependency did not complete"
                    continue
                }
                rows[i]["state"] = "running"
                try publish("running", active: step)
                tools.reporter?.batch(plan.id,state:"running",step:step.id,tool:step.name,
                                      file:(step.args["file"] as? String),count:succeeded.count,total:rows.count,renders:renderStates("running"))
                let began = clock()
                do {
                    var inputs = step.mediaStamps
                    var models = [String:String]()
                    let media = step.args["media"] as? [String] ?? []
                    for prior in rows where prior["state"] as? String == "done" {
                        models.merge(BatchStep.models(prior)) { old,_ in old }
                        guard !media.isEmpty else { continue }
                        var stamps = prior["additional_stamps"] as? [String:String] ?? [:]
                        if let out = prior["output"] as? String { stamps[out] = prior["stamp"] as? String }
                        for file in media {
                            if let match = stamps.first(where:{ $0.key.lowercased() == file.lowercased() }) {
                                inputs[file] = match.value
                            }
                        }
                    }
                    for (file,stamp) in inputs {
                        guard try LocalMedia.stamp(tools.directory.appendingPathComponent(file)) == stamp
                        else { throw Failure("Input changed: " + file) }
                    }
                    let next = try execute(step)
                    do {
                        let actual = (next["metrics"] as? JSON)?["input_stamps"] as? [String:String] ?? [:]
                        guard actual == inputs else { throw Failure("Media revision changed during batch") }
                        for (name,hash) in BatchStep.models(next) {
                            if let expected = models[name], expected != hash { throw Failure("GLB changed between steps: " + name) }
                        }
                    } catch {
                        BatchPublication.discardUncommitted(next,step:step,in:tools.directory)
                        throw error
                    }
                    rows[i] = next
                    if rows[i]["state"] as? String == "done" { succeeded.insert(step.id) }
                } catch {
                    if let intent, intent != "pause" {
                        rows[i] = step.pending
                        if intent == "cancel" {
                            for j in i..<rows.count where rows[j]["state"] as? String != "done" {
                                rows[j]["state"] = "cancelled"
                            }
                        }
                        try publish(intent == "cancel" ? "cancelled" : "paused")
                        return
                    }
                    if step.name == "ivgobo_render" {
                        tools.reporter?.finished(id:"",state:"failed",output:"")
                    }
                    failed = true
                    rows[i]["state"] = "failed"
                    rows[i]["detail"] = String(String(describing: error).prefix(2048))
                }
                rows[i]["elapsed_ms"] = Int((clock() - began) * 1000)
                if rows[i]["state"] as? String == "publishing" {
                    do { try publish("running", active: step) }
                    catch {
                        BatchPublication.discardUncommitted(rows[i], step:step, in:tools.directory)
                        rows[i] = step.pending
                        throw error
                    }
                    try finish(i, step)
                    rows[i]["elapsed_ms"] = Int((clock() - began) * 1000)
                }
                if step.name != "ivgobo_render" {
                    tools.reporter?.completeStep(step.id,success:rows[i]["state"] as? String == "done")
                }
                try publish("running")
            }
            // An earlier file can disappear while later steps are rendering.
            for (i, step) in plan.steps.enumerated() where step.name == "ivgobo_render" && succeeded.contains(step.id) {
                do { try step.verify(rows[i], directory: tools.directory) }
                catch {
                    // Preserve the original receipt so resume requires restoration,
                    // never a second export over a partially missing set.
                    succeeded.remove(step.id)
                    invalidOutputs.insert(step.id)
                    failed = true
                    doc["detail"] = String(describing: error)
                }
            }
            try publish(failed ? "failed" : "done")
        } catch {
            tools.reporter?.batch(plan.id,state:"failed",step:nil,tool:nil,file:nil,count:succeeded.count,total:rows.count,renders:renderStates("failed"))
            doc["state"] = "failed"
            doc["detail"] = "Cannot finish batch: \(error)"
            doc["rows"] = rows
            try? store.save(doc)
            lock.withLock { snapshot = doc }
        }
    }
}
