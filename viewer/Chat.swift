import Foundation

extension Studio {
    func setDraft(_ value: String) {
        guard document != nil else { return }
        if !apiKey.isEmpty && value.contains(apiKey) {
            chatError = ChatIssue.secret.rawValue
            return
        }
        document?.draft = value
        changed()
    }

    private func attachment() throws -> String? {
        guard includeSource else { return nil }
        guard let name = document?.source, let url = session.media(name) else { throw ChatIssue.source }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ChatIssue.source }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              let data = try? stream.read(upToCount: 131073), data.count <= 131072,
              let text = String(data: data, encoding: .utf8) else { throw ChatIssue.source }
        return text
    }

    func disconnectAgent() {
        guard let agent = projectAgent else { return }
        projectAgent = nil
        Task { await agent.close() }
    }

    func send() {
        #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
        let work: UpdateLease?
        do { work = try UpdateLease.work(engine) }
        catch { chatError = String(describing:error); return }
        #endif
        guard !replying, inspection == nil, let token = session.handle, let root, let documentURL = session.url,
              flush(), var file = document, let video else { return }
        let fullAccess = projectMode
        if fullAccess && busy { chatError = "Finish the current export before using project tools."; return }
        let text = file.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard !apiKey.isEmpty else { showSettings = true; return }
        guard !text.contains(apiKey) else { chatError = ChatIssue.secret.rawValue; return }
        guard text.count <= 32000 else { chatError = ChatIssue.input.rawValue; return }
        file.chat.append(.init(role: .user, text: text))
        file.draft = ""
        file.assistantChoice = assistantChoice
        var prompt: Prompt
        var previewModel: (String, Data)?
        do {
            let catalog = try ModuleCatalog(engine: engine)
            var modules = catalog.labels + catalog.imports.keys.sorted()
            for name in catalog.browserExports.keys.sorted() {
                if let exports = catalog.browserExports[name] {
                    modules.append("\(name) exports \(exports.joined(separator: " and ")) (first also default)")
                }
            }
            prompt = try Prompt(key: apiKey, choice: file.assistantChoice, conversation: file.chat, settings: video,
                                source: fullAccess ? nil : attachment(), allowFrames: !fullAccess && allowFrames, modules: modules)
            if fullAccess {
                var selected = [String:String]()
                selected["source"] = file.source
                selected["clip"] = file.clip
                selected["model"] = file.model
                prompt.projectContext = String(decoding:try JSONEncoder().encode(selected), as:UTF8.self)
            }
            prompt.sourceIsSVG = source?.pathExtension.lowercased() == "svg" && prompt.source != nil
            if !fullAccess && includeModel {
                guard let name = file.model, let url = session.media(name),
                      let model = try? GLBModel(url: url) else { throw ChatIssue.modelFile }
                let metadata = try JSONSerialization.data(withJSONObject: model.report(name: name, count: 12),
                                                          options: [.sortedKeys, .withoutEscapingSlashes])
                guard metadata.count <= 65536 else { throw ChatIssue.modelFile }
                prompt.modelInfo = String(decoding: metadata, as: UTF8.self)
                if allowFrames { previewModel = (name, model.data) }
            }
            _ = try prompt.request()
        } catch {
            chatError = (error as? ChatIssue)?.rawValue ?? (error as? ModuleCatalog.Issue)?.description ?? "Check the request settings."
            return
        }
        let previous = document
        document = file
        changed()
        guard flush() else { document = previous; return }
        includeSource = false
        includeModel = false
        allowFrames = false
        frameReceipts = []
        projectActions = []
        activity = fullAccess ? "Connecting to project…" : "Working…"
        let id = UUID()
        requestID = id
        chatError = ""
        streaming = ""
        requestTask = Task { [weak self] in
            #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
            defer { withExtendedLifetime(work) {} }
            #endif
            guard let self else { return }
            do {
                if fullAccess {
                    guard requestID == id, projectMode, session.handle == token else { throw ChatIssue.permission }
                    let agent = projectAgent ?? ProjectAgent(engine: engine, document: documentURL, handle: token)
                    guard agent.handle == token else { throw ChatIssue.connection }
                    projectAgent = agent
                    do {
                        let catalog = try await agent.discover()
                        guard let specs = try JSONSerialization.jsonObject(with:catalog) as? [JSON] else { throw ChatIssue.connection }
                        prompt.projectTools = specs
                    } catch { throw ChatIssue.connection }
                }
                let tools = DraftTools(engine: engine, project: root, model: previewModel)
                let result = try await respond(prompt, tools: tools, id: id, token: token)
                guard session.handle == token, requestID == id else { return }
                finish(result)
            } catch {
                guard session.handle == token, requestID == id else { return }
                if (error as? ChatIssue) == .connection { disconnectAgent() }
                chatError = (error as? ChatIssue)?.rawValue ?? ChatIssue.network.rawValue
                finish(Answer(text: streaming), interrupted: true)
            }
        }
    }

    // Persist a request before crossing the process boundary. The same chat
    // message is updated in place as receipts arrive and when the turn ends.
    func checkpointActions(_ id: UUID) throws {
        guard requestID == id, document != nil else { throw ChatIssue.interrupted }
        if let index = document?.chat.indices.last, document?.chat.last?.id == id {
            document?.chat[index].actions = projectActions
        } else {
            document?.chat.append(.init(id:id, role:.assistant, text:"", interrupted:true, actions:projectActions))
        }
        changed()
        guard flush() else { throw ChatIssue.receipt }
    }

    static func launchIntent(_ name: String, _ args: inout JSON) throws -> ProjectAction? {
        let operation = args["operation"] as? String
        if name == "ivgobo_create" || name == "ivgobo_patch" {
            guard let output = args[name == "ivgobo_create" ? "file" : "to"] as? String,
                  !output.isEmpty, ActivityEvent.label(output) == output else { throw ChatIssue.tool }
            return ProjectAction(tool:name,state:"unconfirmed",file:output)
        }
        let single = name == "ivgobo_render"
        let resume = name == "ivgobo_run" && operation == "resume"
        let start = name == "ivgobo_execute" || (name == "ivgobo_run" && operation == "start")
        guard single || resume || (start && args["preflight"] as? Bool != true) else { return nil }
        let field = single ? "job" : "run_id"
        if args[field] == nil && !resume { args[field] = UUID().uuidString.lowercased() }
        guard let value = args[field] as? String, (1...64).contains(value.utf8.count),
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                     (97...122).contains($0) || $0 == 95 || $0 == 45 })
        else { throw ChatIssue.tool }
        return ProjectAction(tool:name, state:"unconfirmed", runID:single ? nil : value, job:single ? value : nil)
    }

    private func sourceBytes(_ file: String) -> Data? {
        guard let url = session.media(file) else { return nil }
        let fd = Darwin.open(url.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let h = FileHandle(fileDescriptor: fd,closeOnDealloc:true)
        defer { try? h.close() }
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_size <= (2 << 20), let bytes = try? h.read(upToCount:(2 << 20)+1),
              bytes.count == st.st_size else { return nil }
        return bytes
    }

    private func expectedSource(_ name: String, _ args: JSON) -> Data? {
        if name == "ivgobo_create" { return (args["html"] as? String).map { Data($0.utf8) } }
        guard name == "ivgobo_patch", let file = args["file"] as? String,
              var bytes = sourceBytes(file), let before = args["before"] as? String,
              let after = args["after"] as? String, !before.isEmpty,
              let range = bytes.range(of:Data(before.utf8)) else { return nil }
        bytes.replaceSubrange(range,with:after.utf8)
        return bytes
    }

    private func respond(_ start: Prompt, tools: DraftTools, id: UUID, token: ProjectSession.Handle) async throws -> Answer {
        var prompt = start
        var pendingImage: Int?
        var pendingDraftFrame: Int?
        var owner = token.project
        var ownerFile = session.url?.lastPathComponent
        let source = start.source.map { SceneOffer(html: $0, settings: start.settings, svg:start.sourceIsSVG ? true : nil) }
        var draft: SceneOffer?
        var description = ""
        var comparison: String?
        func checkSession() throws {
            try Task.checkCancellation()
            guard session.handle == token, requestID == id, apiKey == start.key,
                  projectMode == (start.projectTools != nil) else { throw CancellationError() }
        }

        while true {
            try checkSession()
            if prompt.projectTools != nil {
                activity = "Project tools · request \(prompt.round) of \(prompt.limit)"
            } else if prompt.round > 1 { activity = "Reviewing · request \(prompt.round) of \(Prompt.maxRounds)" }
            streaming = ""
            let result = try await assistant.answer(prompt) { [weak self] chunk in
                guard let self, session.handle == token, requestID == id else { return }
                streaming = chunk.replacingOccurrences(of: start.key, with: "[redacted]")
            }
            try checkSession()
            if let index = pendingDraftFrame {
                frameReceipts[index].confirmed = true
                pendingDraftFrame = nil
            }
            if let index = pendingImage {
                projectActions[index].image = true
                pendingImage = nil
                try checkpointActions(id)
            }
            if let usage = result.usage {
                // One row per turn, shared with action checkpoints and Stop.
                if document?.chat.last?.id != id {
                    document?.chat.append(.init(id:id, role:.assistant, text:"", interrupted:true))
                }
                if let index = document?.chat.indices.last {
                    let previous = document?.chat[index].tokenUsage
                    document?.chat[index].tokenUsage = ResponseUsage.adding(usage.counters, to:previous)
                    changed()
                }
            }
            guard !result.text.contains(start.key), result.scene?.html.contains(start.key) != true else { throw ChatIssue.secret }
            guard let call = result.call else {
                return Answer(text: result.text.isEmpty ? description : result.text,
                              scene: result.scene ?? draft, comparison: comparison)
            }
            if let catalog = prompt.projectTools {
                guard case .project(let name, let data) = call.operation, !call.id.isEmpty,
                      prompt.round < prompt.limit, projectMode, let agent = projectAgent, agent.handle == token,
                      catalog.contains(where: { $0["name"] as? String == name }) else { throw ChatIssue.permission }
                guard var args = try JSONSerialization.jsonObject(with:data) as? JSON else { throw ChatIssue.tool }
                let intent = try Self.launchIntent(name, &args)
                let expected = expectedSource(name,args)
                let normalized = try JSONSerialization.data(withJSONObject:args,options:.withoutEscapingSlashes)
                guard normalized.range(of: Data(start.key.utf8)) == nil else { throw ChatIssue.secret }
                streaming = ""
                let operation = ["ivgobo_run","ivgobo_project"].contains(name) ? args["operation"] as? String : nil
                let label = String(name.dropFirst(7)).replacingOccurrences(of:"_",with:" ").capitalized
                activity = operation.map { "\(label) · \($0.prefix(24))" } ?? label
                if var intent {
                    intent.projectID = owner
                    intent.projectFile = ownerFile
                    projectActions.append(intent)
                    try checkpointActions(id)
                }
                let reply: ProjectAgent.Reply
                do {
                    reply = try await agent.call(name, arguments:normalized) { [weak self] info in
                        guard let self, self.session.handle == token, self.requestID == id else { return }
                        self.activity = info
                    }
                }
                catch let issue as ChatIssue { throw issue }
                catch { throw ChatIssue.connection }
                try checkSession()
                guard !reply.text.contains(start.key) else { throw ChatIssue.secret }
                let info = (try? JSONSerialization.jsonObject(with:Data(reply.text.utf8)) as? JSON) ?? [:]
                if name == "ivgobo_environment", !reply.failed,
                   info["guide"] as? String == ProductGuide.identifier, let markdown = info["markdown"] as? String {
                    comparison = markdown
                }
                if name=="ivgobo_project", !reply.failed, let root, let url=session.url {
                    if operation=="close" {
                        pendingDocument=ProjectWindowRequest(operation:.close,path:url.path,id:token.project,previous:nil)
                    } else if let op=operation, ["ensure","create","open"].contains(op),
                              let project=info["project"] as? JSON,let file=project["file"] as? String,
                              let raw=project["id"] as? String,let id=UUID(uuidString:raw),
                              let target=session.media(file), target.path != url.path || id != token.project || pendingDocument != nil {
                        owner = id
                        ownerFile = file
                        pendingDocument=ProjectWindowRequest(operation:.open,path:target.path,id:id,
                            previous:ActivityEvent.scope(root,token.project,url.lastPathComponent))
                    }
                }
                let output = info["output"] as? String ?? (["ivgobo_create","ivgobo_patch"].contains(name) ? info["file"] as? String : nil)
                var state = reply.failed ? "failed" : info["state"] as? String
                if !reply.failed, let target = intent?.file {
                    guard output == target, let expected, sourceBytes(target) == expected else { throw ChatIssue.receipt }
                    state = "done"
                }
                let runID = info["run_id"] as? String
                let job = info["job"] as? String
                if let intent {
                    guard reply.failed || (intent.runID == runID && intent.job == job && state != nil)
                    else { throw ChatIssue.connection }
                    projectActions.removeLast()
                }
                let action = ProjectAction(tool:name, state:state, runID:runID ?? intent?.runID,
                                           job:job ?? intent?.job, file:output ?? intent?.file, imagePrepared:reply.png == nil ? nil : true,
                                           projectID:owner, projectFile:ownerFile)
                projectActions.append(action)
                if reply.png != nil { pendingImage = projectActions.count - 1 }
                if intent != nil || runID != nil || job != nil || pendingImage != nil { try checkpointActions(id) }
                let text = reply.failed ? "Tool error: " + reply.text : reply.text
                if let png = reply.png {
                    let result: [JSON] = [["type":"input_text","text":text],
                                          ["type":"input_image","image_url":"data:image/png;base64,"+png,"detail":"high"]]
                    try prompt.respond(to:call, output:result)
                } else {
                    try prompt.respond(to:call, output:text)
                }
                continue
            }
            switch call.operation {
            case .project: throw ChatIssue.permission
            case .comparison:
                // Draft can show a single bundled resource without accessing a
                // project tool, uploading the table or paying for a follow-up.
                guard let markdown = try? ProductGuide.markdown(engine: engine) else {
                    return Answer(text: ProductGuide.Issue.missing.description, scene: draft)
                }
                return Answer(text: result.text, scene: draft, comparison: markdown)
            case .scene:
                guard let scene = result.scene else { throw ChatIssue.invalidScene }
                draft = scene
            case .patch(let patch):
                guard let current = draft ?? source else { throw ChatIssue.permission }
                guard !patch.before.contains(start.key), !patch.after.contains(start.key) else { throw ChatIssue.secret }
                activity = "Checking the edit…"
                do {
                    let next = try await tools.edit(current, using: patch)
                    try checkSession()
                    guard !next.html.contains(start.key) else { throw ChatIssue.secret }
                    draft = next
                } catch ChatIssue.patch where prompt.allowFrames && prompt.round < Prompt.maxRounds {
                    try prompt.respond(to: call, output: "No unique match. Draft unchanged. Include more surrounding text.")
                    continue
                }
            case .inspect(let area):
                guard prompt.canInspect, let current = draft ?? source, !call.id.isEmpty else { throw ChatIssue.permission }
                activity = "Rendering frame \(area.frame)…"
                do {
                    let receipt = try area.receipt(for: current.settings, draft: draft != nil)
                    let png = try await tools.inspect(current, area: area)
                    try checkSession()
                    let output: [JSON] = [["type":"input_image", "image_url":"data:image/png;base64," + png, "detail":"high"]]
                    try prompt.respond(to: call, output: output)
                    prompt.frameCount += 1
                    pendingDraftFrame = frameReceipts.count
                    frameReceipts.append(receipt)
                } catch ChatIssue.preview {
                    try checkSession()
                    try prompt.respond(to: call, output: "No image. Check frame index, bounds and canvas size. For large images use a smaller crop.")
                }
                continue
            }
            description = result.text
            if !prompt.allowFrames || prompt.round == Prompt.maxRounds {
                return Answer(text: description, scene: draft)
            }
            guard let draft else { throw ChatIssue.invalidScene }
            prompt.hasDraft = true
            let s = draft.settings
            try prompt.respond(to: call, output: "Draft ready. \(s.width) x \(s.height), \(s.fps) fps, \(s.frames) frames. No file applied or exported.")
        }
    }

    func stopReply() {
        guard replying else { return }
        requestTask?.cancel()
        disconnectAgent()
        finish(Answer(text: streaming), interrupted: true)
        chatError = "Reply stopped."
    }

    private func finish(_ answer: Answer, interrupted: Bool = false) {
        let turn = requestID
        requestID = nil
        requestTask = nil
        streaming = ""
        activity = ""
        let usage = document?.chat.last.flatMap { $0.id == turn ? $0.tokenUsage : nil }
        if usage != nil || !answer.text.isEmpty || answer.scene != nil || !frameReceipts.isEmpty || !projectActions.isEmpty || answer.comparison != nil {
            var message = ProjectFile.Message(id:turn ?? UUID(), role:.assistant, text:answer.text, interrupted:interrupted,
                                              scene:answer.scene, sharedFrames:frameReceipts.isEmpty ? nil : frameReceipts,
                                              actions:projectActions.isEmpty ? nil : projectActions, comparison:answer.comparison, tokenUsage:usage)
            if let index = document?.chat.indices.last, let last = document?.chat.last, last.id == turn {
                message.created = last.created
                document?.chat[index] = message
            } else {
                document?.chat.append(message)
            }
        } else if interrupted, let index = document?.chat.indices.last, document?.chat[index].role == .user {
            document?.chat[index].interrupted = true
        }
        frameReceipts = []
        projectActions = []
        changed()
        let saved=flush()
        if !saved, let document, let root, document.chat.last?.role == .assistant {
            do {
                let url = try session.recoverReply(document, in: root)
                status += " Latest exchange saved separately in " + url.lastPathComponent
            } catch {
                status += " Reply in memory only. Keep this window open and copy the reply."
            }
        }
        if let next=pendingDocument {
            pendingDocument=nil
            disconnectAgent()
            if saved && !interrupted {
                let state=handleDocument(next)
                if !["opened","closed"].contains(state) { status="Document saved. Finish the current action and open the requested file." }
            }
        }
    }

    func use(_ scene: SceneOffer) {
        guard canChange, let root, flush(), scene.settings.valid else { return }
        let url = root.appendingPathComponent("Scene-" + UUID().uuidString.prefix(8) + "." + scene.fileExtension)
        do {
            try Data(scene.html.utf8).write(to: url, options: .withoutOverwriting)
            var settings = scene.settings
            settings.format = format == .h264 ? nil : format
            settings.mbps = format.supportsBitrate ? mbps : nil
            updateSettings(settings)
            open(url)
        } catch { chatError = "Could not save the new source in the project folder." }
    }
}
