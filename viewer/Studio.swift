import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class StudioWindow: NSWindow {
    weak var studio: Studio?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let studio, studio.handlePlaybackKey(event) { return }
        super.sendEvent(event)
    }
}

@MainActor
final class Studio: NSObject, NSWindowDelegate, ObservableObject {
    private static let appTitle = "IVGobo " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "Dev")
    private var videoEditorPanel: VideoEditorPanel?
    @objc func showVideoEditor() {
        if videoEditorPanel == nil { videoEditorPanel = VideoEditorPanel() }
        videoEditorPanel?.makeKeyAndOrderFront(nil)
    }
    private var agentOpened = false
    let window: StudioWindow
    let playback = Playback()
    let monitor = StudioMonitor()
    let session = ProjectSession()
    let engine: URL
    let assistant: any AssistantClient
    private var process: Process?
    private var control: Pipe?
    private var pendingSave: Task<Void, Never>?
    private let agentPasteboard: NSPasteboard?
    private var copyFeedback: Task<Void, Never>?
    @Published private(set) var copiedInstructions = false
    private var progressTask: Task<Void, Never>?
    @Published private(set) var exportFrames = 0
    @Published private(set) var exportProgress = RenderProgress.preparing(1)
    private(set) var manualJob = ""
    private(set) var lastManualRender: ActivityEvent?
    let monitorMotion: Bool
    @Published private(set) var elapsedSeconds = 0
    var editingSettings = false
    var composingMessage = false
    @Published private(set) var cancelled = false
    @Published var document: ProjectFile?
    @Published var source: URL?
    @Published var clip: URL? {
        didSet {
            if oldValue != clip { lastManualRender = nil }
            if let unviewedVideo, clip == unviewedVideo { self.unviewedVideo = nil }
        }
    }
    // Transient window state. The current document selection stays untouched.
    @Published var unviewedVideo: URL?
    @Published var inspection: ModelSelection?
    @Published var includeModel = false
    @Published private(set) var moduleChanges = [String]()
    private(set) var clipModules: [String: String]?

    private func inspectClipModules(_ modules: [String: String]?) {
        clipModules = modules
        moduleChanges = []
        guard let modules, !modules.isEmpty else { return }
        guard let current = try? ModuleCatalog(engine: engine) else {
            moduleChanges = ["Could not verify installed modules."]
            return
        }
        for name in modules.keys.sorted() {
            guard let old = modules[name], current.versions[name] != old else { continue }
            moduleChanges.append("\(name) \(old) → \(current.versions[name] ?? "missing")")
        }
    }
    @Published var format: ExportFormat = .h264
    @Published var mbps: Double?
    var formatLabel: String {
        guard format.supportsBitrate, let mbps else { return format.shortTitle }
        return (format == .h264 ? "MP4 · " : "HEVC · ") + mbps.formatted(.number.precision(.fractionLength(0...6)).locale(Locale(identifier:"en_US"))) + " Mbps"
    }
    @Published var fields = ["1920", "1080", "25", "100"]
    // A temporary export selection never changes the project's full length.
    @Published private(set) var exportRange: ClosedRange<Int>?
    var writtenFrames: Int { exportRange?.count ?? video?.frames ?? 0 }

    @discardableResult
    func setExportRange(_ requested: ClosedRange<Int>?) -> Bool {
        guard canChange else { return false }
        if let requested {
            guard let video, requested.lowerBound >= 0, requested.upperBound < video.frames else { return false }
            exportRange = requested.count == video.frames ? nil : requested
        } else {
            exportRange = nil
        }
        return true
    }
    @Published var status = "Copy MCP Instructions to start with your agent, or open a local file."
    @Published var dirty = false
    @Published var saveError = false
    @Published var busy = false
    @Published var showChat = false
    @Published var showExportSettings = false
    var exportAfterDismiss = false
    @objc func exportSettings() {
        guard window.attachedSheet == nil else { return }
        showExportSettings = true
    }
    @Published var showSettings = false
    @Published var includeSource = false
    @Published var allowFrames = false
    @Published var projectMode = false {
        didSet {
            guard projectMode != oldValue else { return }
            includeSource = false
            includeModel = false
            allowFrames = false
            if !projectMode { disconnectAgent() }
        }
    }
    var projectAgent: ProjectAgent?
    var pendingDocument: ProjectWindowRequest?
    var projectActions = [ProjectAction]()
    @Published var activity = ""
    var frameReceipts: [FrameReceipt] = []
    @Published private var initialChoice = AssistantChoice()
    var assistantChoice: AssistantChoice {
        get {
            guard let document, document.assistantModelID != nil else { return initialChoice }
            return document.assistantChoice
        }
        set {
            guard !replying, newValue != assistantChoice else { return }
            if document == nil {
                initialChoice = newValue
            } else {
                document?.assistantChoice = newValue
                changed()
            }
            if [ChatIssue.model, .parameters, .access].contains(where: { $0.rawValue == chatError }) { chatError = "" }
        }
    }
    @Published var apiKey = "" {
        didSet {
            if !oldValue.isEmpty && oldValue != apiKey {
                if replying { stopReply() }
                projectMode = false
            }
        }
    }
    @Published var streaming = ""
    @Published var chatError = ""
    @Published var requestID: UUID?
    var requestTask: Task<Void, Never>?
    var replying: Bool { requestID != nil }
    var canChange: Bool { !busy && !replying && inspection == nil }
    var exportProblem: String? {
        for (i, name) in ["Width", "Height"].enumerated() {
            guard let side = Int(fields[i]), (2...8192).contains(side), side.isMultiple(of: 2) else {
                return "\(name) must be an even number from 2 to 8192."
            }
        }
        guard let fps = Int(fields[2]), (1...240).contains(fps) else { return "Choose a frame rate from 1 to 240 fps." }
        guard let count = Int(fields[3]), (1...1_000_000).contains(count) else { return "Use 1 to 1,000,000 frames." }
        guard let video else { return "Reduce the dimensions to 16,777,216 pixels or fewer." }
        if let exportRange, exportRange.upperBound >= video.frames {
            return "The range exceeds the scene length. Adjust the range or choose Full clip."
        }
        if format.validationError(width: video.width) != nil {
            return "DXV3 width must be a multiple of 16. Try \(max(16,video.width / 16 * 16)) px."
        }
        return nil
    }
    var canExport: Bool { busy || (canChange && source != nil && video != nil && exportProblem == nil) }
    var root: URL? { session.url?.deletingLastPathComponent() }
    var video: VideoSettings? {
        guard let width = Int(fields[0]), let height = Int(fields[1]),
              let fps = Int(fields[2]), let frames = Int(fields[3]) else { return nil }
        let settings = VideoSettings(width: width, height: height, fps: fps, frames: frames,
                                     format: format == .h264 ? nil : format,
                                     mbps: format.supportsBitrate ? mbps : nil)
        return settings.valid ? settings : nil
    }

    init(engine: URL, assistant: any AssistantClient = OpenAIClient(), agentPasteboard: NSPasteboard? = nil, monitorMotion: Bool = true) {
        self.monitorMotion = monitorMotion
        self.engine = engine
        self.assistant = assistant
        self.agentPasteboard = agentPasteboard
        window = StudioWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.studio = self
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.title = Self.appTitle
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = NSColor(srgbRed: 0.095, green: 0.104, blue: 0.123, alpha: 1)
        let host = NSHostingView(rootView: Workspace(studio: self)
            .environment(\.locale, Locale(identifier: "en_US")).frame(minWidth:640,minHeight:476))
        host.sizingOptions = [.minSize]
        window.contentView = host
        window.contentMinSize = NSSize(width: 640, height: 476)
        window.center()
        monitor.start(self)
    }

    func handlePlaybackKey(_ event: NSEvent) -> Bool {
        guard clip != nil, playback.duration > 0, !playback.failed, !composingMessage,
              !editingSettings, !showSettings, inspection == nil, window.attachedSheet == nil,
              !(window.firstResponder is NSText), !(window.firstResponder is NSControl),
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 49:
            if !event.isARepeat { playback.togglePlay() }
        case 123: playback.step(-1)
        case 124: playback.step(1)
        default: return false
        }
        return true
    }

    @objc func toggleFollow(_ sender:NSMenuItem) {
        monitor.follow.toggle()
        sender.state = monitor.follow ? .on : .off
    }

    @objc func latestVideo() {
        guard canChange else { return }
        guard let result = monitor.latestResult,
              session.media(result.url.lastPathComponent) == result.url else {
            if unviewedVideo != nil { unviewedVideo = nil }
            status = "No completed agent video available."
            return
        }
        previewOutput(result)
    }

    var showNotice: Bool {
        if busy || saveError || exportProblem != nil { return true }
        let reflected = ["Project opened.", "Project closed.", "Project saved.", "Video ready.", "Project created."]
        return !reflected.contains(status) &&
            !["Copy MCP", "Output ready", "Instructions copied", "Source ready."].contains(where: status.hasPrefix)
    }

    @objc func toggleChat() {
        if showChat && composingMessage { window.makeFirstResponder(nil) }
        showChat.toggle()
    }

    @discardableResult
    func acceptDrop(_ urls: [URL]) -> Bool {
        guard canChange, !showSettings, window.attachedSheet == nil else { return false }
        guard urls.count == 1, let url = urls.first, url.isFileURL,
              ["ivgobo","html","htm","svg","glb","mp4","mov","webp"].contains(url.pathExtension.lowercased()),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            status = "Drop one project, HTML, SVG, GLB, MP4 or MOV file."
            return false
        }
        open(url)
        return true
    }

    func updateSettings(_ settings: VideoSettings) {
        format = settings.exportFormat
        mbps = settings.mbps
        fields = [settings.width, settings.height, settings.fps, settings.frames].map(String.init)
    }

    #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
    // Synchronous by design: never yield the main actor between saving the
    // draft, checking the revision and committing the handoff intent.
    func withUpdateReservation(_ commit: () throws -> Void) throws -> Bool {
        guard canChange, !showSettings, window.attachedSheet == nil,
              pendingDocument == nil else { return false }
        let reservation = try UpdateLease.acquire(engine,exclusive:true)
        defer { withExtendedLifetime(reservation) {} }
        guard window.makeFirstResponder(nil), canChange, flush(), !saveError else { return false }
        try session.verifyForUpdate()
        try commit()
        return true
    }
    #endif

    func changed() {
        guard document != nil else { return }
        dirty = true
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            self?.flush()
        }
    }

    private func prepare() throws -> ProjectFile {
        guard var value = document else { throw DocumentError.noProject }
        guard let video else { throw DocumentError.badFormat }
        value.settings = video
        if value.assistantModelID == nil { value.assistantChoice = initialChoice }
        value.formatVersion = session.isCompact ? 3 : 2
        return value
    }

    @discardableResult
    func flush() -> Bool {
        pendingSave?.cancel()
        guard document != nil && dirty else { return true }
        guard let token = session.handle, video != nil else {
            status = "Use even dimensions up to 8192 and 16 MP, 1–240 fps and 1–1,000,000 frames."
            saveError = true
            return false
        }
        do {
            var value = try prepare()
            do { try session.edit(token) { $0 = value } }
            catch DocumentError.changed {
                guard refreshSelection() else { throw DocumentError.changed }
                value = try prepare()
                try session.edit(token) { $0 = value }
            }
            document = session.file
            dirty = false
            if saveError { status = "Project saved." }
            saveError = false
            return true
        } catch {
            status = (error as? DocumentError)?.errorDescription ?? "Could not save. Check folder permissions or use Save As."
            saveError = true
            return false
        }
    }

    @objc func save() {
        if document == nil { newProject() }
        else if flush() { status = "Project saved." }
    }

    private func activate(fromAgent:Bool = false) {
        followAfterWork = false
        agentOpened = fromAgent
        lastManualRender = nil
        resetCopyFeedback()
        exportRange = nil
        pendingSave?.cancel()
        window.makeFirstResponder(nil)
        window.undoManager?.removeAllActions()
        document = session.file
        dirty = false
        saveError = false
        chatError = ""
        projectMode = false
        disconnectAgent()
        projectActions = []
        pendingDocument = nil
        includeSource = false
        allowFrames = false
        includeModel = false
        frameReceipts = []
        streaming = ""
        updateSettings(document?.settings ?? VideoSettings())
        source = session.media(document?.source)
        clip = session.media(document?.clip)
        inspectClipModules(document?.clipModules)
        playback.open(clip)
        monitor.bind(self)
        window.title = Self.appTitle + (session.url.map { "   ·   " + $0.lastPathComponent } ?? "")
        if (document?.clip != nil && clip == nil) || (document?.source != nil && source == nil) ||
            (document?.model != nil && session.media(document?.model) == nil) {
            status = "Media missing. Open a replacement from the project folder."
        } else if let change = moduleChanges.first {
            status = "Export modules changed. " + change + ". Check a copy before exporting again."
        } else {
            status = document == nil ? "Project closed." : "Project opened."
        }
    }

    @objc func closeProject() {
        guard canChange, flush() else { return }
        session.close()
        activate()
    }

    func recoverySnapshot() throws -> (file: ProjectFile, validSettings: Bool) {
        guard let document else { throw DocumentError.noProject }
        guard video != nil else { return (document, false) }
        return (try prepare(), true)
    }

    func recoveryStillCurrent(_ snapshot:(file:ProjectFile,validSettings:Bool), originalFields:[String]) -> Bool {
        guard fields == originalFields, let latest = try? recoverySnapshot() else { return false }
        return latest.validSettings == snapshot.validSettings && latest.file == snapshot.file
    }

    func recoverProject() {
        guard saveError, canChange, let token = session.handle, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Recovery Copy"
        panel.message = "Choose a folder with free space. Includes chat and draft. Media files stay in the original folder. Oversized projects are saved as readable JSON."
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self, result == .OK, let folder = panel.url, self.session.handle == token,
                  self.canChange, self.saveError else { return }
            do {
                let snapshot = try self.recoverySnapshot()
                let originalFields = self.fields
                let file = try self.session.exportRecovery(snapshot.file, to: folder)
                let alert = NSAlert()
                alert.messageText = "Recovery copy verified"
                alert.informativeText = file.path + (file.pathExtension == "json" ?
                    "\nThis JSON is for manual recovery. It cannot be opened as a project." : "\nKeep the project near its media to restore links.")
                if !snapshot.validSettings {
                    alert.informativeText += "\nInvalid video settings were skipped. The copy uses the last valid settings."
                }
                alert.addButton(withTitle: "Keep Editing")
                alert.addButton(withTitle: "Close Project")
                self.status = "Recovery copy saved: " + file.lastPathComponent
                alert.beginSheetModal(for: self.window) { [weak self] choice in
                    guard choice == .alertSecondButtonReturn, let self, self.session.handle == token,
                          self.canChange else { return }
                    guard self.recoveryStillCurrent(snapshot,originalFields:originalFields) else {
                        self.status = "Project changed since the recovery copy was saved. Keep editing or save a new copy."
                        return
                    }
                    self.session.close()
                    self.activate()
                }
            } catch { self.status = "Recovery failed. Choose another folder with free space." }
        }
    }

    @objc func newProject() { pickDestination(copy: false) }
    @objc func saveAs() { pickDestination(copy: document != nil) }

    private static let projectType = UTType(exportedAs: "local.ivgobo.project", conformingTo: .json)

    private func pickDestination(copy: Bool) {
        guard canChange else { return }
        let panel = NSSavePanel()
        panel.title = copy ? "Save Project As" : "New Project"
        panel.message = copy ? "The copy includes chat history. Keep it in this folder to retain media links." :
                               "Use a dedicated folder for the project, sources and exports."
        panel.allowedContentTypes = [Self.projectType]
        panel.directoryURL = root ?? source?.deletingLastPathComponent()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = (copy ? (document?.name ?? "Project") + " Copy" : "Untitled") + ".ivgobo"
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = panel.url { self?.create(url, copy: copy) }
        }
    }

    func create(_ url: URL, copy: Bool = false) {
        guard canChange, copy || flush() else { return }
        let name = url.deletingPathExtension().lastPathComponent
        do {
            if copy {
                var value = try prepare()
                value.id = UUID()
                value.name = name
                if !adjacent(url) && (value.clip != nil || value.source != nil || value.model != nil) {
                    status = "Save in the project folder to keep links to local media."
                    return
                }
                try session.createCopy(url, value: value)
            } else {
                var value = ProjectFile(settings: VideoSettings(), name: name)
                value.assistantChoice = initialChoice
                if document == nil {
                    let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
                    func local(_ file: URL?) -> String? {
                        file?.deletingLastPathComponent().resolvingSymlinksInPath().path == parent ? file?.lastPathComponent : nil
                    }
                    value.source = local(source)
                    value.clip = local(clip)
                    if value.clip != nil { value.clipModules = clipModules }
                    value.settings = video ?? VideoSettings()
                }
                try session.createCopy(url, value: value)
            }
            activate()
            status = "Project created."
        } catch { status = (error as? DocumentError)?.errorDescription ?? "Could not create project." }
    }

    @objc func openFile() {
        guard canChange else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.projectType, .html, .svg, .mpeg4Movie, .quickTimeMovie, .webP, Self.modelType]
        panel.directoryURL = root
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = panel.url { self?.open(url) }
        }
    }

    private func adjacent(_ url: URL) -> Bool {
        url.deletingLastPathComponent().resolvingSymlinksInPath().path == root?.resolvingSymlinksInPath().path
    }

    func open(_ url: URL) {
        guard canChange, url.isFileURL else { status = "Finish or stop the current task first."; return }
        guard flush() else { return }
        let ext = url.pathExtension.lowercased()
        if ext == "glb" {
            inspection = ModelSelection(url: url)
            return
        }
        if ext == "ivgobo" {
            do { try session.open(url); activate() }
            catch { status = (error as? DocumentError)?.errorDescription ?? "Could not open project." }
            return
        }
        if document != nil && (!adjacent(url) || session.media(url.lastPathComponent) == nil) {
            status = "Choose a regular file in this project’s folder, or close the project first."
            return
        }
        switch ext {
        case "html", "htm", "svg":
            if source != url { exportRange = nil }
            source = url
            includeSource = false
            allowFrames = false
            document?.source = url.lastPathComponent
            status = "Source ready. Export to render the latest version."
        case "mp4", "mov","webp":
            selectClip(url, modules: url == clip ? clipModules : nil)
            status = "Video ready."
        default: status = "Choose an IVGobo project, HTML, SVG, GLB, MP4 or MOV file."; return
        }
        changed()
        flush()
    }

    private func selectClip(_ url: URL, modules: [String: String]?) {
        clip = url
        inspectClipModules(modules)
        playback.open(url)
        if adjacent(url) {
            document?.clip = url.lastPathComponent
            document?.clipModules = modules
        }
    }

    /// Monitoring is read-only. Selecting an agent result does not edit the
    /// source, chat, export settings or the user's saved project selection.
    func previewOutput(_ result:StudioMonitor.Result) {
        guard session.media(result.url.lastPathComponent) == result.url else { return }
        clip = result.url
        inspectClipModules(result.modules)
        playback.open(result.url)
        if !saveError { status = "Output ready  •  \(result.source)  •  \(result.url.lastPathComponent)" }
    }

    private var followAfterWork = false
    private var windowFree: Bool {
        canChange && !editingSettings && !composingMessage && !showSettings &&
        window.attachedSheet == nil && !saveError
    }
    var canSwitchAgent:Bool { windowFree && !monitor.localWork }

    // A PNG proof session has no movie selection. A user's different preview,
    // active playback or editing must still keep ownership of the window.
    private var mayFollowAgent: Bool {
        agentOpened && monitor.follow && windowFree && !dirty && !playback.watching &&
        !showChat && clip?.lastPathComponent == document?.clip && unviewedVideo == nil
    }

    // Only an explicit open blocked by work in the current project is deferred.
    // Revalidate the target and the user's state once when that work ends.
    func finishDeferredOpen() {
        guard followAfterWork else { return }
        guard let request=monitor.nextRequest, mayFollowAgent else {
            followAfterWork=false
            return
        }
        guard !monitor.localWork else { return }
        followAfterWork=false
        _ = handleDocument(request)
    }

    func switchAgent() {
        guard canSwitchAgent, let request=monitor.nextRequest, flush() else { return }
        let url=URL(fileURLWithPath:request.path).standardizedFileURL
        do {
            guard url.path == url.resolvingSymlinksInPath().path else { throw DocumentError.invalidPath }
            try session.open(url,expectedID:request.id)
            activate(fromAgent:true)
        } catch {
            status = "Could not switch. Check that the requested project is still available."
        }
    }

    func handleDocument(_ request:ProjectWindowRequest) -> String {
        guard request.path.hasPrefix("/"), !request.path.utf8.contains(0),
              request.previous.map(ClipOrigin.validDigest) ?? true else { return "unavailable" }
        let url=URL(fileURLWithPath:request.path).standardizedFileURL
        guard url.pathExtension.lowercased()=="ivgobo", !url.lastPathComponent.hasPrefix("."),
              url.path==url.resolvingSymlinksInPath().path else { return "unavailable" }
        let same = session.url?.standardizedFileURL.path == url.path && document?.id == request.id
        // Observe only. Even a mismatched probe must not change the pending switch.
        if request.operation == .status {
            if same { return "opened" }
            if followAfterWork, monitor.nextRequest?.id == request.id,
               monitor.nextRequest?.path == request.path { return "pending" }
            return session.url == nil ? "empty" : "other"
        }
        if request.operation == .refresh {
            guard same else { return "other" }
            if !busy && !replying { _ = refreshSelection() }
            return "unchanged"
        }
        if request.operation == .open { followAfterWork=false }
        if same && request.operation == .open {
            if !busy && !replying { _ = refreshSelection() }
            return "opened"
        }
        if !same { monitor.noteRequest(request, url:url) }
        guard canSwitchAgent, !dirty else {
            if request.operation == .open && monitor.localWork && mayFollowAgent {
                followAfterWork=true
            }
            return "busy"
        }
        if request.operation == .close {
            guard same else { return "other" }
            closeProject()
            return "closed"
        }
        if let current=session.url {
            guard let root else { return "other" }
            let sameClient = root.standardizedFileURL.path==url.deletingLastPathComponent().path &&
                request.previous==ActivityEvent.scope(root,document?.id,current.lastPathComponent)
            let finished = mayFollowAgent && (monitor.connections == 0 ||
                monitor.ledger.lastRender?.stage == "done" ||
                (document?.clip == nil && monitor.ledger.lastRender != nil))
            guard sameClient || finished else { return "other" }
        } else if [source,clip].compactMap({$0}).contains(where:{
            $0.deletingLastPathComponent().resolvingSymlinksInPath().path != url.deletingLastPathComponent().path
        }) { return "other" }
        let looseSource=document == nil ? source : nil
        let looseClip=document == nil ? clip : nil
        do {
            try session.open(url,expectedID:request.id)
            activate(fromAgent:true)
            if document?.source == nil { source=looseSource }
            if document?.clip == nil, let looseClip { clip=looseClip; playback.open(clip) }
            return "opened"
        } catch { return "unavailable" }
    }

    // Merge only media changes into an unchanged media selection. Chat,
    // draft and settings edits in another writer still use conflict handling.
    @discardableResult
    func refreshSelection() -> Bool {
        guard let before=session.persistedFile, var current=document, let url=session.url,
              ProjectSelection(before)==ProjectSelection(current),
              video == (before.settings ?? VideoSettings()) else { return false }
        let incoming=ProjectSession()
        guard (try? incoming.open(url,expectedID:before.id)) != nil,
              let saved=incoming.file, saved != before else { return false }
        let selection=ProjectSelection(saved)
        var expected=before
        selection.apply(to:&expected)
        expected.formatVersion=saved.formatVersion
        guard expected==saved, session.adopt(incoming) else { return false }
        selection.apply(to:&current)
        document=current
        if before.settings != saved.settings {
            exportRange=nil
            updateSettings(saved.settings ?? VideoSettings())
        }
        if before.source != saved.source {
            includeSource=false
            source=session.media(saved.source)
        }
        if before.clip != saved.clip, monitor.follow, !playback.playing, !busy,
           let output=session.media(saved.clip), output != clip {
            previewOutput(.init(url:output,modules:saved.clipModules ?? [:],source:saved.source ?? "Project"))
        }
        return true
    }

    func copyAgentInstructions() {
        resetCopyFeedback()
        guard flush() else { return }
        copyConnection(root ?? source?.deletingLastPathComponent() ?? clip?.deletingLastPathComponent())
    }

    func connection(_ folder: URL?) throws -> Connection {
        if let url = session.url {
            let current = ProjectSession()
            try current.open(url)
            guard current.file?.id == session.file?.id else { throw DocumentError.changed }
        }
        return try Connection(engine: engine, folder: folder, document: session.url, projectID: session.file?.id)
    }

    private func resetCopyFeedback() {
        copyFeedback?.cancel()
        copiedInstructions = false
    }

    private func copyConnection(_ folder: URL?) {
        do {
            let text = try connection(folder).instructions
            let board = agentPasteboard ?? .general
            board.clearContents()
            guard board.setString(text, forType: .string) else {
                status = "Could not copy MCP instructions."
                return
            }
            copiedInstructions = true
            status = "Instructions copied. Paste into your agent’s chat and add your request."
            copyFeedback = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.copiedInstructions = false
            }
        } catch {
            status = (error as? DocumentError)?.errorDescription ?? "Check the project folder and IVGobo installation."
        }
    }

    @objc func renderOrStop() {
        if busy { cancel(); return }
        guard canChange, let source, flush() else { return }
        if let exportProblem { status = exportProblem; return }
        guard let video else { status = "Check dimensions, frame rate and frame count."; return }
        if let error = format.validationError(width:video.width) { status = error; return }
        let save = NSSavePanel()
        save.allowedContentTypes = [format == .webp ? .webP : format.ext == "mp4" ? .mpeg4Movie : .quickTimeMovie]
        save.message = format.note + (exportRange.map { " • Frames \($0.lowerBound)–\($0.upperBound)" } ?? "")
        save.directoryURL = source.deletingLastPathComponent()
        save.nameFieldStringValue = suggestedExportName(for: source)
        save.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = save.url { self?.start(to: url) }
        }
    }

    func suggestedExportName(for source: URL) -> String {
        let folder = source.deletingLastPathComponent()
        let suffix = exportRange.map { "-f\($0.lowerBound)-\($0.upperBound)" } ?? ""
        let stem = source.deletingPathExtension().lastPathComponent + suffix + (format == .h264 ? "" : "-" + format.rawValue)
        for index in 1...100 {
            let name = stem + (index == 1 ? "" : "-\(index)") + "." + format.ext
            if !FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) { return name }
        }
        return "\(stem)-\(UUID().uuidString.prefix(8)).\(format.ext)"
    }

    func cancel() {
        guard busy, !cancelled else { return }
        cancelled = true
        try? control?.fileHandleForWriting.close()
        status = "Stopping export…"
    }

    func start(to url: URL) {
        guard canChange, let source, url.isFileURL, flush() else { return }
        if let exportProblem { status = exportProblem; return }
        guard let video else { status = "Check dimensions, frame rate and frame count."; return }
        if let error = format.validationError(width:video.width) { status = error; return }
        guard url.pathExtension.lowercased() == format.ext else {
            status = "Choose a .\(format.ext) file for \(format.title)."
            return
        }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            status = "This file already exists. Choose a new name."
            return
        }
        #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
        let work: UpdateLease?
        do { work = try UpdateLease.work(engine) }
        catch { status = String(describing:error); return }
        #endif
        let job = Process()
        let pipe = Pipe(), log = RenderLog()
        job.executableURL = engine
        var environment = childEnvironment()
        environment.removeValue(forKey: "OPENAI_API_KEY")
        environment["IVGOBO_PROGRESS"] = "1"
        job.environment = environment
        let selection = exportRange
        var options = Array(fields.prefix(3)) + [String(writtenFrames)] + format.cli
        if let target = video.mbps { options += ["--mbps", String(target)] }
        if let selection { options += ["--start-frame", String(selection.lowerBound)] }
        if let root {
            guard adjacent(url), !url.lastPathComponent.hasPrefix("."), session.media(source.lastPathComponent) != nil else {
                status = "Keep the source and export in the project folder."
                return
            }
            job.currentDirectoryURL = root
            job.arguments = ["--project", "render", source.lastPathComponent, url.lastPathComponent] + options
        } else {
            job.arguments = ["--supervised", "render", source.path, url.path] + options
        }
        job.standardInput = pipe
        let formatAtStart = format
        let expected = writtenFrames
        let jobID = UUID()
        let began = Date()
        job.terminationHandler = { [weak self] task in
            let details = log.detail
            let modules = log.modules
            let finalProgress = log.snapshot
            let verified = task.terminationStatus == 0 &&
                log.confirmed([url], format:formatAtStart, frames:expected, width:video.width, height:video.height, fps:video.fps)
            let portable = verified ? PortableMovie.capture(url,
                fallback:log.metrics?["fallback_origin"] as? JSON,
                expected:(log.metrics?["fileStamps"] as? [String])?.first) : nil
            let bakeSummary = log.bakeSummary
            let bitrate = (log.metrics?["actual_mbps"] as? Double).map { String(format:"  •  %.2f Mbps", $0) } ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
                defer { withExtendedLifetime(work) {} }
                #endif
                self.progressTask?.cancel()
                self.progressTask = nil
                self.process = nil
                self.control = nil
                self.busy = false
                // A finished manual job supersedes any older activity in this
                // window, including when the current export was cancelled.
                var result = ActivityEvent(session:jobID,scope:"",project:"")
                result.job = jobID.uuidString
                result.renderName = selection.map { "Range \($0.lowerBound)–\($0.upperBound)" } ?? "Video"
                result.source = source.lastPathComponent
                result.output = verified ? url.lastPathComponent : ""
                result.stage = verified ? "done" : self.cancelled ? "cancelled" : "failed"
                result.action = verified ? "Export complete" : self.cancelled ? "Export cancelled" : "Export failed"
                if result.stage == "failed" && details.contains("WebGL shader error:") {
                    result.renderName = "WebGL shader error"
                }
                result.format = formatAtStart.rawValue
                result.width = video.width
                result.height = video.height
                result.fps = video.fps
                result.done = verified ? expected : finalProgress?.done ?? 0
                result.total = expected
                result.elapsed = max(0,Date().timeIntervalSince(began))
                result.libraries = finalProgress?.libraries ?? modules?.keys.sorted() ?? []
                if verified {
                    self.selectClip(url, modules: modules)
                    if let portable, self.adjacent(url), var project=self.document {
                        project.movies=portable.adding(to:project.movies)
                        self.document=project
                    }
                    self.status = "Exported \(self.format.title)  •  \(url.lastPathComponent)" + bitrate + bakeSummary
                    self.changed()
                    self.flush()
                    self.playback.play()
                } else if self.cancelled {
                    self.status = "Export cancelled."
                } else {
                    self.status = task.terminationStatus == 0
                        ? "Export failed. The movie receipt could not be verified. Check the output file."
                        : "Export failed. " + details.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                self.lastManualRender = result
                self.monitor.recordManual(result)
            }
        }
        do {
            try log.run(job)
            playback.pause()
            process = job
            control = pipe
            cancelled = false
            exportFrames = 0
            manualJob = jobID.uuidString
            lastManualRender = nil
            exportProgress = .preparing(writtenFrames)
            elapsedSeconds = 0
            busy = true
            status = "Exporting \(url.lastPathComponent)…"
            let started = ProcessInfo.processInfo.systemUptime
            progressTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                    guard !Task.isCancelled, let self, self.process === job else { return }
                    if let progress = log.snapshot, progress != self.exportProgress { self.exportProgress = progress }
                    let count = self.exportProgress.position
                    let seconds = Int(ProcessInfo.processInfo.systemUptime - started)
                    if count != self.exportFrames { self.exportFrames = count }
                    if seconds != self.elapsedSeconds { self.elapsedSeconds = seconds }
                }
            }
        } catch { status = "Could not start the IVGobo renderer." }
    }

    func prepareToClose() -> Bool {
        if busy { cancel(); return false }
        if replying { stopReply() }
        guard flush() else { return false }
        projectMode = false
        disconnectAgent()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { prepareToClose() }
}
