import AppKit
import Darwin

struct SystemLoad: Equatable {
    var cpu: Double?
    var used: Double = 0
    let physical = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    var history = [Double]()
    private var previous: [UInt32]?

    mutating func sample() {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_,host) }
        var cpuInfo = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue:cpuInfo)/4)
        let result = withUnsafeMutablePointer(to:&cpuInfo) { p in
            p.withMemoryRebound(to:integer_t.self,capacity:Int(count)) {
                host_statistics(host,HOST_CPU_LOAD_INFO,$0,&count)
            }
        }
        if result == KERN_SUCCESS {
            let t = cpuInfo.cpu_ticks
            let ticks = [t.0,t.1,t.2,t.3]
            if let previous {
                let delta = zip(ticks,previous).map { Double($0 &- $1) }
                let total = delta.reduce(0,+)
                if total > 0 {
                    let load = 1 - delta[Int(CPU_STATE_IDLE)]/total
                    cpu = load
                    history = Array((history+[load]).suffix(48))
                }
            }
            previous = ticks
        }
        var vm = vm_statistics64()
        var length = mach_msg_type_number_t(MemoryLayout.size(ofValue:vm)/4)
        let status = withUnsafeMutablePointer(to:&vm) { p in
            p.withMemoryRebound(to:integer_t.self,capacity:Int(length)) {
                host_statistics64(host,HOST_VM_INFO64,$0,&length)
            }
        }
        if status == KERN_SUCCESS {
            let pages = Double(vm.active_count) + Double(vm.wire_count) + Double(vm.compressor_page_count)
            used = min(physical, pages * Double(vm_kernel_page_size) / 1_073_741_824)
        }
    }
}

// Use the existing per-session counter. A repeated packet is not a call.
struct ToolTraffic {
    private(set) var total = 0
    private(set) var names = [String]()
    private(set) var bins = [Int](repeating:0,count:32)
    private var second: Int?
    mutating func advance(_ now:Int) {
        defer { second=now }
        guard let second, now>second else { return }
        let shift=min(bins.count,now-second)
        bins.removeFirst(shift)
        bins.append(contentsOf:repeatElement(0,count:shift))
    }
    mutating func receive(_ packet: ActivityEvent, prior: ActivityEvent?, now:Int) {
        let delta=packet.calls-(prior?.calls ?? 0)
        guard delta>0 else { return }
        advance(now)
        total+=delta
        bins[bins.count-1]+=delta
        let name=packet.lastCall ?? packet.action
        if names.first != name {
            names.insert(name,at:0)
            if names.count>5 { names.removeLast() }
        }
    }
}

// Compare the running viewer with the connected processes. A mutable
// installation link or a matching release number cannot identify a build.
struct ConnectionBuilds: Equatable {
    var summary = ""
    var help = ""
    var warning = false

    init(_ events:[ActivityEvent], viewerID:UUID?, version:String) {
        guard !events.isEmpty else { return }
        var different = 0, unknown = 0
        var details = ["Viewer · \(version) · \(viewerID?.uuidString ?? "No build ID")"]
        for event in events.sorted(by:{ $0.session.uuidString < $1.session.uuidString }) {
            let status:String
            if let viewerID, let id = event.buildID {
                status = id == viewerID ? "Same build" : "Build mismatch"
                if id != viewerID { different += 1 }
            } else {
                status = "Unknown build"
                unknown += 1
            }
            let release = event.serverVersion.flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown version"
            details.append("\(event.client) · \(release) · \(event.buildID?.uuidString ?? "No build ID") · \(status)")
        }
        warning = different + unknown > 0
        summary = different > 0 ? "Build mismatch · \(different)" :
                  unknown > 0 ? "Unknown build · \(unknown)" : "Same build"
        if warning {
            details.append("Let active jobs finish. In the intended IVGobo version, choose Copy MCP Instructions. Update the saved launch command in your MCP client and reconnect.")
        }
        help = details.joined(separator:"\n")
    }
}

@MainActor final class StudioMonitor: ObservableObject {
    private(set) var ledger=TaskLedger()
    var lines:[TaskLedger.Line] { ledger.lines }
    // Non-render requests have their own task rows. A failed status read
    // must never relabel a finished movie as a failed render.
    var renderStatus: ActivityEvent? {
        if let e=active,e.inProgress || !e.batch.isEmpty || !e.job.isEmpty { return e }
        return ledger.lastRender
    }
    struct Result {
        let url:URL
        let modules:[String:String]
        let source:String
    }
    @Published private(set) var active: ActivityEvent?
    @Published private(set) var connections = 0
    private let viewerID: UUID? = {
        guard let url = Bundle.main.url(forResource:"BuildID",withExtension:"txt"),
              let raw = try? String(contentsOf:url,encoding:.utf8) else { return nil }
        return UUID(uuidString:raw.trimmingCharacters(in:.whitespacesAndNewlines))
    }()
    private let viewerVersion = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "Dev"
    @Published private var builds = ConnectionBuilds([],viewerID:nil,version:"")
    var buildSummary:String { builds.summary }
    var buildWarning:Bool { builds.warning }
    var buildHelp:String { builds.help }
    private(set) var traffic = ToolTraffic()
    @Published private(set) var other = ""
    @Published private(set) var load = SystemLoad()
    @Published private(set) var latestResult: Result?
    var latest: URL? { latestResult?.url }
    @Published private(set) var available = false
    @Published var follow = true
    weak var studio: Studio?
    private var port: CFMessagePort?
    private var documents: CFMessagePort?
    private var ticker: Task<Void,Never>?
    private var scan: Task<Void,Never>?
    private var peers = [UUID:(ActivityEvent,Double)]()
    private var root:URL?
    private var scope = "", folderScope = ""
    private var lastOutput = ""
    private var pendingOutput = ""
    private var directoryObserver: DispatchSourceFileSystemObject?
    private var fileChanges = false
    private var lastReload = 0.0
    var monitoring: Bool { port != nil }
    @Published private(set) var otherEvent: ActivityEvent?
    @Published private(set) var nextRequest: ProjectWindowRequest?
    private var nextScope = ""
    var otherActivity: Bool { !other.isEmpty }
    var localWork: Bool {
        peers.values.contains { matches($0.0) && $0.0.inProgress } ||
        lines.contains { $0.external && $0.state == .running }
    }
    // Only the document channel carries a path. Never use a status label
    // as a path or expose a different project's media to the active ledger.
    func noteRequest(_ request:ProjectWindowRequest, url:URL) {
        if request.operation == .open {
            nextScope = ActivityEvent.scope(url.deletingLastPathComponent(),request.id,url.lastPathComponent)
            nextRequest = request
        } else if request.operation == .close, request.id == nextRequest?.id, request.path == nextRequest?.path {
            nextScope = ""
            nextRequest = nil
        }
        updatePeers()
    }

    func start(_ owner: Studio) {
        studio = owner
        guard ActivityEvent.enabled else { return }
        var context = CFMessagePortContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),
                                           retain:nil,release:nil,copyDescription:nil)
        let receive: CFMessagePortCallBack = { _,tag,data,info in
            guard let info, let data, CFDataGetLength(data) <= 16384 else { return nil }
            let owner = Unmanaged<StudioMonitor>.fromOpaque(info).takeUnretainedValue()
            if tag == 2, let request=try? JSONDecoder().decode(ProjectWindowRequest.self,from:data as Data) {
                let state=MainActor.assumeIsolated { owner.studio?.handleDocument(request) ?? "unavailable" }
                return Unmanaged.passRetained(Data(state.utf8) as CFData)
            }
            guard tag == 1, let message=try? JSONDecoder().decode(ActivityEvent.self,from:data as Data),
                  message.valid else { return nil }
            MainActor.assumeIsolated { owner.receive(message) }
            return nil
        }
        port = CFMessagePortCreateLocal(nil,ActivityEvent.channel as CFString,receive,&context,nil)
        if let port {
            // Keep request/reply traffic independent of lossy activity updates.
            // The original endpoint still accepts requests from older clients.
            documents = CFMessagePortCreateLocal(nil,ProjectWindowRequest.channel as CFString,receive,&context,nil)
            if let documents { CFMessagePortSetDispatchQueue(documents,.main) }
            CFMessagePortSetDispatchQueue(port,.main)
            available = true
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
            }
        }
    }

    deinit {
        ticker?.cancel()
        scan?.cancel()
        directoryObserver?.cancel()
        if let documents { CFMessagePortInvalidate(documents) }
        if let port { CFMessagePortInvalidate(port) }
    }

    private func tick() {
        let clock = ProcessInfo.processInfo.systemUptime
        peers = peers.filter { clock - $0.value.1 < 5.5 }
        updatePeers()
        if lines.contains(where:{$0.state == .running}) {
            let previous=lines
            ledger.expire(online:Set(peers.keys),now:clock)
            if lines != previous { objectWillChange.send() }
        }
        studio?.finishDeferredOpen()
        traffic.advance(Int(clock))
        if let studio, studio.window.isVisible { load.sample() }
        if fileChanges, clock-lastReload > 1, active?.inProgress != true {
            reload()
        }
    }

    func bind(_ owner:Studio) {
        scan?.cancel()
        directoryObserver?.cancel()
        directoryObserver = nil
        nextScope = ""
        nextRequest = nil
        root = owner.root
        scope = ""
        folderScope = ""
        latestResult = nil
        if owner.unviewedVideo != nil { owner.unviewedVideo = nil }
        lastOutput = ""
        pendingOutput = ""
        ledger = TaskLedger()
        active = nil
        traffic = ToolTraffic()
        fileChanges = false
        if let root {
            scope = ActivityEvent.scope(root,owner.document?.id,owner.session.url?.lastPathComponent)
            folderScope = ActivityEvent.scope(root)
            // Directory events are hints only. The source and extended
            // attributes of a finished movie are checked before preview.
            let fd = open(root.path,O_EVTONLY|O_CLOEXEC)
            if fd >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,
                    eventMask:[.write,.rename],queue:.main)
                source.setEventHandler { [weak self] in self?.fileChanges = true }
                source.setCancelHandler { close(fd) }
                source.resume()
                directoryObserver = source
            }
            reload(initial:true)
        }
        updatePeers()
    }

    private func matches(_ packet:ActivityEvent) -> Bool {
        !scope.isEmpty && (packet.scope == scope || packet.scope == folderScope)
    }
    // Receipt time is only for expiring dead peers. Heartbeats must not
    // change which project is displayed or interrupt a running job.
    private func preferred(_ events:[ActivityEvent], current:ActivityEvent?) -> ActivityEvent? {
        if let current, let live=events.first(where:{ $0.session == current.session && $0.inProgress }) {
            return live
        }
        return events.max { a,b in
            if a.inProgress != b.inProgress { return b.inProgress }
            if a.time != b.time { return a.time < b.time }
            return a.session.uuidString < b.session.uuidString
        }
    }
    private func updatePeers() {
        let local = peers.values.compactMap { matches($0.0) ? $0.0 : nil }
        let nextBuilds = ConnectionBuilds(local,viewerID:viewerID,version:viewerVersion)
        if builds != nextBuilds { builds = nextBuilds }
        let candidates = peers.values.compactMap { entry -> ActivityEvent? in
            let e=entry.0
            guard !matches(e) else { return nil }
            // Only an explicit window request can reserve a Switch button
            // before or after a render. Idle background clients stay silent.
            return (nextRequest == nil ? e.inProgress : e.scope == nextScope) ? e : nil
        }
        let remote = preferred(candidates,current:otherEvent)
        if remote != otherEvent { otherEvent = remote }
        let otherName = nextRequest.map { URL(fileURLWithPath:$0.path).lastPathComponent } ?? remote?.project ?? ""
        if other != otherName { other = otherName }
        if connections != local.count { connections = local.count }
        if let current = preferred(local,current:active) {
            if current != active { active = current }
        } else if active?.connected == true {
            active?.connected = false
        }
    }
    func recordManual(_ result:ActivityEvent) {
        objectWillChange.send()
        ledger.consume(result,now:ProcessInfo.processInfo.systemUptime)
    }

    func receive(_ packet:ActivityEvent) {
        let prior=peers[packet.session]?.0
        if packet.connected {
            if peers.count >= 32 && peers[packet.session] == nil { return }
            peers[packet.session] = (packet,ProcessInfo.processInfo.systemUptime)
        } else { peers[packet.session] = nil }
        guard matches(packet) else { updatePeers(); return }
        let total = traffic.total
        traffic.receive(packet,prior:prior,now:Int(ProcessInfo.processInfo.systemUptime))
        let previous=lines
        ledger.consume(packet,now:ProcessInfo.processInfo.systemUptime)
        if total != traffic.total || lines != previous { objectWillChange.send() }
        if !packet.connected { active = packet }
        updatePeers()
        // A batch can publish many videos. Decode one poster at the end,
        // never one per intermediate clip or on every heartbeat.
        if !packet.preview.isEmpty && packet.preview != lastOutput &&
            !packet.batching {
            lastOutput = packet.preview
            pendingOutput = packet.preview
            reload()
        }
    }

    private nonisolated static func newest(in folder:URL, files:[ProjectMedia], wanted:String,
                                           scope:String, folderScope:String) -> Result? {
        let candidates = files.filter { $0.video && (wanted.isEmpty || $0.url.lastPathComponent == wanted) }
        guard !candidates.isEmpty else {return nil}
        var loneDocument: Bool?
        for item in candidates.prefix(64) {
            if Task.isCancelled {return nil}
            let name = item.url.lastPathComponent
            guard let info = try? ClipOrigin.lookup(folder,file:name,frame:nil),
                  info["known"] as? Bool == true, info["layer"] == nil,
                  integer(info["part"]) == 1, let source = info["source"] as? String else { continue }
            if let owner = info["project_scope"] as? String {
                guard owner == scope || owner == folderScope else {continue}
            } else {
                // Pre-0.27 files have no project identifier. Never guess
                // between two documents sharing an old output directory.
                if loneDocument == nil {
                    let names = try? FileManager.default.contentsOfDirectory(atPath:folder.path)
                    loneDocument = names?.filter { $0.lowercased().hasSuffix(".ivgobo") }.count == 1
                }
                guard loneDocument == true else { continue }
            }
            return Result(url:item.url,modules:info["modules"] as? [String:String] ?? [:],source:source)
        }
        return nil
    }

    private func reload(initial:Bool = false) {
        guard let root, let studio else {return}
        fileChanges = false
        lastReload = ProcessInfo.processInfo.systemUptime
        let desired = pendingOutput
        let token = studio.session.handle
        let existing = studio.clip
        scan?.cancel()
        scan = Task { [weak self,weak studio,scope,folderScope] in
            guard let list = try? await ProjectMedia.list(in:root, videosOnly:true), !Task.isCancelled else { return }
            let result = await Task.detached(priority:.utility) {
                Self.newest(in:root,files:list,wanted:desired,scope:scope,folderScope:folderScope)
            }.value
            guard !Task.isCancelled, let self, let studio, studio.session.handle == token, self.root == root else {return}
            pendingOutput = ""
            // A notification is only a hint. Use the existing origin and project
            // checks before announcing anything. Do no extra polling or decoding.
            guard let result, studio.session.media(result.url.lastPathComponent) == result.url else {
                if desired.isEmpty || latest?.lastPathComponent == desired {
                    if latestResult != nil { latestResult = nil }
                    if studio.unviewedVideo != nil { studio.unviewedVideo = nil }
                }
                return
            }
            let wasLatest = latest
            latestResult = result
            if let pending = studio.unviewedVideo, pending != result.url { studio.unviewedVideo = nil }
            guard follow, !studio.busy, !studio.playback.playing, studio.clip == existing,
                  !initial || existing == nil, result.url != existing,
                  (!desired.isEmpty || existing == nil || existing == wasLatest),
                  active?.inProgress != true || !desired.isEmpty else {
                // Reopening a folder can find an old movie. Only announce a
                // confirmed output event while this particular document is open.
                if !initial, !desired.isEmpty, studio.clip != result.url, studio.unviewedVideo != result.url {
                    studio.unviewedVideo = result.url
                }
                return
            }
            studio.previewOutput(result)
        }
    }
}
