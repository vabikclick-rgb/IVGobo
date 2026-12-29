import Foundation

/// One project, one row per reported task. A status poll, hello or a
/// short-lived client's normal exit never displaces the last result.
struct TaskLedger {
    enum State: String {
        case running, done, failed, cancelled, paused, unconfirmed
    }
    struct Line: Identifiable, Equatable {
        let id: String
        let session: UUID
        let time: Date
        let action: String
        let detail: String
        var state: State
        var progress: Int?
        var renderName: String?
        var label: String {
            guard let renderName else { return action }
            return state == .done ? renderName + " ready" : renderName
        }
        var external: Bool { id.hasPrefix("agent/") }
    }
    private(set) var lines = [Line]()
    private(set) var successes = 0
    private(set) var renders = 0
    let group = UUID()
    private var timestamps = [UUID:Date]()
    private var touched = [String:Double]()
    private(set) var lastRender: ActivityEvent?

    mutating func expire(online:Set<UUID>, now:Double) {
        for index in lines.indices where lines[index].state == .running {
            let line=lines[index]
            // A client can reconnect with the same opaque ID. Never infer
            // completion or failure from a missing connection.
            if line.external ? now - (touched[line.id] ?? now) > 90 : !online.contains(line.session) {
                lines[index].state = .unconfirmed
            }
        }
    }
    mutating func consume(_ e:ActivityEvent, now:Double) {
        if let note=e.update {
            let key="agent/"+note.id.uuidString
            if let prior=lines.first(where:{$0.id==key}),
               prior.action != note.kind.title || ![.running,.unconfirmed].contains(prior.state) { return }
            store(Line(id:key,session:e.session,time:Date(),action:note.kind.title,detail:"Reported by "+e.client,
                       state:State(rawValue:note.state.rawValue) ?? .unconfirmed,progress:note.progress),now)
            return
        }
        if !e.connected {
            expire(online:Set(lines.map(\.session)).subtracting([e.session]),now:now)
        }
        guard timestamps[e.session] != e.time else { return }
        if timestamps.count >= 64 { timestamps.removeAll(keepingCapacity:true) }
        timestamps[e.session] = e.time
        if !e.job.isEmpty && !e.running {
            lastRender = e
        }
        guard !["Connected","Connect project","Check project"].contains(e.action) else { return }
        let key: String
        if !e.batch.isEmpty {
            guard !e.step.isEmpty else { return }
            key="batch/"+e.session.uuidString+"/"+e.batch+"/"+e.step
            // Step completion already arrived before the batch summary.
            if !e.batching, let step=lines.first(where:{$0.id==key}),
               ![.running,.unconfirmed].contains(step.state) { return }
        } else if !e.job.isEmpty { key="render/"+e.job }
        else { key=UUID().uuidString }
        let state:State = e.stage=="idle" ? .done :
            State(rawValue:e.stage) ?? (e.inProgress ? .running : .unconfirmed)
        let description = e.action == "Render complete" ? (e.format=="png" ? "Frame ready" : "Video ready") : e.action
        let label=e.step.isEmpty ? description : e.step
        var detail=e.source.isEmpty ? e.client : e.source
        if e.renderTitle != nil && !e.step.isEmpty { detail=e.step + " · " + detail }
        store(Line(id:key,session:e.session,time:e.time,action:label,detail:detail,
                   state:state,progress:nil,renderName:e.renderTitle),now)
    }
    private mutating func store(_ line:Line,_ now:Double) {
        if let i=lines.firstIndex(where:{$0.id==line.id}) {
            let old=lines.remove(at:i)
            if old.state == .done {
                successes -= 1
                if old.renderName != nil { renders -= 1 }
            }
        }
        if line.state == .done {
            successes += 1
            if line.renderName != nil { renders += 1 }
        }
        touched[line.id]=now
        lines.insert(line,at:0)
        if lines.count>40 {
            let i=lines.lastIndex(where:{$0.state != .running}) ?? (lines.count-1)
            touched[lines.remove(at:i).id]=nil
        }
    }
}
