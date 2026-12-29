import Foundation
import Darwin

// A point-to-point request to the viewer in this login session, separate from
// render events. The receiver validates both the file and its persisted UUID.
struct ProjectWindowRequest: Codable, Sendable {
    enum Operation: String,Codable { case open, refresh, close, status }
    let operation: Operation
    let path: String
    let id: UUID
    let previous: String?

    static let channel = ActivityEvent.channel + ".documents"

    func send() -> String {
        let response = exchange()
        guard operation == .open, response == "unconfirmed" else { return response }
        // A late open can already have succeeded. Never replay it over user edits.
        let probe = Self(operation:.status,path:path,id:id,previous:nil)
        return probe.exchange() == "opened" ? "opened" : response
    }

    private func exchange() -> String {
        guard ActivityEvent.enabled,
              let port = CFMessagePortCreateRemote(nil,Self.channel as CFString)
                ?? CFMessagePortCreateRemote(nil,ActivityEvent.channel as CFString),
              let data = try? JSONEncoder().encode(self) else { return "headless" }
        var reply: Unmanaged<CFData>?
        let waits = operation != .refresh
        let timeout: CFTimeInterval = operation == .status ? 0.25 : (operation == .open ? 1.6 : 0.8)
        let code = CFMessagePortSendRequest(port,2,data as CFData,0.12,timeout,
            waits ? CFRunLoopMode.defaultMode.rawValue : nil,&reply)
        let response = reply?.takeRetainedValue()
        // A late reply can also surface as a transport failure. Only an
        // explicit viewer reply confirms what happened in the window.
        if operation == .status && (code != 0 || response == nil) { return "unconfirmed" }
        guard code == 0 else { return operation == .open ? "unconfirmed" : "unavailable" }
        guard let response else { return operation == .open ? "unconfirmed" : "sent" }
        let state = String(decoding:response as Data,as:UTF8.self)
        return ["opened","closed","busy","other","unchanged","empty","pending"].contains(state) ? state : "unavailable"
    }
}

// The agent owns only a selection of existing media, never a chat or a draft.
// Keep the last known selection so a concurrent manual change wins.
struct ProjectSelection: Equatable {
    var source: String?
    var clip: String?
    var modules: [String:String]?
    var movies: [PortableMovie]?
    var settings: VideoSettings?
    init(_ file: ProjectFile) {
        source=file.source
        clip=file.clip
        modules=file.clipModules
        movies=file.movies
        settings=file.settings
    }
    func apply(to file:inout ProjectFile) {
        file.source=source
        file.clip=clip
        file.clipModules=modules
        file.movies=movies
        file.settings=settings
    }
}

final class AgentDocument: @unchecked Sendable {
    let url: URL
    let id: UUID
    private let lock = NSLock()
    private var base: ProjectSelection
    private var pendingSource: String?
    private var pendingMovies=[PortableMovie]()
    private var pendingClip: String?
    private var managed = false
    private var notify = false
    private var issue: String?
    var warning: String? { lock.withLock { issue } }
    var automatic: Bool { lock.withLock { managed } }

    init(_ url:URL, file:ProjectFile) {
        self.url=url
        id=file.id
        base=ProjectSelection(file)
    }
    func manage(notifyViewer: Bool) {
        lock.withLock { managed=true; notify=notifyViewer }
    }
    func window(_ operation:ProjectWindowRequest.Operation, previous:String? = nil) -> String {
        ProjectWindowRequest(operation:operation,path:url.path,id:id,previous:previous).send()
    }

    func record(source:String, clip:String? = nil, fallback:JSON? = nil, expected:String? = nil, deferSave:Bool = false) {
        lock.withLock {
            pendingSource=source
            if let clip {
                pendingClip=clip
                if let movie=PortableMovie.capture(url.deletingLastPathComponent().appendingPathComponent(clip),fallback:fallback,expected:expected) {
                    pendingMovies=movie.adding(to:pendingMovies)
                }
            }
            if managed && !deferSave { autosave() }
        }
    }

    func finishBatch() {
        lock.withLock {
            if managed { autosave() }
        }
    }

    private func autosave() {
        do { try commit(source:nil,clip:nil) }
        catch { issue = "Project not saved. " + error.localizedDescription }
    }

    func save(source:String? = nil, clip:String? = nil) throws {
        try lock.withLock { try commit(source:source,clip:clip) }
    }

    private func commit(source:String?,clip:String?) throws {
        let active = ProjectSession()
        try active.open(url)
        guard let file=active.file, let token=active.handle, file.id==id else { throw DocumentError.wrongSession }
        var next=ProjectSelection(file)
        let selectedSource = source ?? pendingSource
        let selectedClip = clip ?? pendingClip
        guard selectedSource != nil || selectedClip != nil else { base=next; issue=nil; return }
        guard base==next else { throw DocumentError.changed }
        if let name=selectedSource {
            guard ["svg","html","htm"].contains((name as NSString).pathExtension.lowercased()),
                  active.media(name) != nil else { throw DocumentError.invalidPath }
            next.source=name
        }
        for movie in pendingMovies { next.movies=movie.adding(to:next.movies) }
        if let name=selectedClip {
            guard ["mov","mp4","webp"].contains((name as NSString).pathExtension.lowercased()),
                  active.media(name) != nil else { throw DocumentError.invalidPath }
            next.clip=name
            next.modules=nil
            if let origin=try? ClipOrigin.lookup(url.deletingLastPathComponent(),file:name,frame:nil,movies:next.movies),
               origin["known"] as? Bool == true {
                next.modules=origin["modules"] as? [String:String]
                if let width=integer(origin["width"]),let height=integer(origin["height"]),
                   let fps=integer(origin["fps"]),let frames=integer(origin["frames"]),
                   let raw=origin["format"] as? String,let format=ExportFormat(rawValue:raw),
                   let ranges=origin["ranges"] as? [JSON],ranges.count==1,
                   integer(ranges[0]["start_frame"])==0,integer(origin["part"])==1,origin["layer"]==nil {
                    let video=VideoSettings(width:width,height:height,fps:fps,frames:frames,
                        format:format == .h264 ? nil : format,mbps:origin["target_mbps"] as? Double)
                    if video.valid { next.settings=video }
                }
            }
        }
        if next != base {
            try active.edit(token) { next.apply(to:&$0) }
            base=next
            if notify { _ = window(.refresh) }
        }
        pendingSource=nil
        pendingMovies.removeAll()
        pendingClip=nil
        issue=nil
    }
}

// Process completion and status polling can race. Record the movie once,
// including clients that never poll ivgobo_status.
final class AgentMovie: @unchecked Sendable {
    let source:String, clip:String
    private let lock = NSLock()
    private var document:AgentDocument?
    init(_ document:AgentDocument, source:String, clip:String) {
        self.document=document
        self.source=source
        self.clip=clip
    }
    func completed(fallback:JSON? = nil, expected:String? = nil) {
        lock.withLock {
            document?.record(source:source,clip:clip,fallback:fallback,expected:expected)
            document=nil
        }
    }
}
