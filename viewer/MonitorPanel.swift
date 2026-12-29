import SwiftUI
import AppKit

// Small composited layer. No per-frame SwiftUI updates, no renderer callbacks.
private struct SignalBar: NSViewRepresentable {
    let fraction:Double?
    let moving:Bool
    let tint:Color
    var animated = true
    final class Strip: PanelSurface {
        let track=CALayer(), fill=CALayer(), light=CAGradientLayer()
        var fraction:Double?
        var motion=false
        var span: CGFloat = -1
        override init(frame: NSRect) {
            super.init(frame:frame)
            wantsLayer=true
            layer?.addSublayer(track)
            track.backgroundColor=NSColor(white:0.21,alpha:1).cgColor
            track.masksToBounds=true
            track.addSublayer(fill)
            fill.masksToBounds=true
            track.addSublayer(light)
            light.colors=[NSColor.clear.cgColor,NSColor(srgbRed:0.69,green:0.89,blue:1,alpha:0.62).cgColor,NSColor.clear.cgColor]
            light.startPoint=CGPoint(x:0,y:0.5)
            light.endPoint=CGPoint(x:1,y:0.5)
        }
        required init?(coder:NSCoder) { nil }
        override func motionChanged() {
            if !movingAllowed { light.removeAnimation(forKey:"pass"); fill.removeAnimation(forKey:"tint") }
            needsLayout=true
        }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.frame=bounds
            track.cornerRadius=bounds.height/2
            fill.frame=CGRect(x:0,y:0,width:bounds.width*(fraction ?? 0),height:bounds.height)
            // Only a task without reported progress may sweep the entire track.
            let clip = fraction == nil ? track : fill
            if light.superlayer !== clip { clip.addSublayer(light) }
            let length=bounds.width
            light.frame=CGRect(x:0,y:0,width:min(60,length),height:bounds.height)
            light.isHidden = !motion || !movingAllowed || clip.bounds.width<=0
            if light.isHidden { light.removeAnimation(forKey:"pass") }
            else if light.animation(forKey:"pass")==nil || span != length {
                let slide=CABasicAnimation(keyPath:"transform.translation.x")
                slide.fromValue = -light.bounds.width
                slide.toValue = length
                slide.duration=1.65
                slide.repeatCount = .infinity
                span=length
                light.add(slide,forKey:"pass")
            }
            CATransaction.commit()
        }
    }
    func makeNSView(context:Context)->Strip { Strip(frame:.zero) }
    static func dismantleNSView(_ view: Strip, coordinator: ()) { view.allowMotion = false }
    func updateNSView(_ view:Strip,context:Context) {
        view.allowMotion = animated
        let amount = fraction.map { min(1,max(0,$0)) }
        let ink = NSColor(tint).cgColor
        guard amount != view.fraction || moving != view.motion || view.fill.backgroundColor != ink else { return }
        let prior = view.fill.backgroundColor
        view.withoutActions { view.fill.backgroundColor=ink }
        if let prior, prior != ink, view.movingAllowed, view.motion, moving {
            let fade=CABasicAnimation(keyPath:"backgroundColor")
            fade.fromValue=prior
            fade.toValue=ink
            fade.duration=0.28
            view.fill.add(fade,forKey:"tint")
        } else if !moving { view.fill.removeAnimation(forKey:"tint") }
        view.fraction = amount
        view.motion = moving
        view.needsLayout=true
    }
}

enum MonitorReadout {
    static func batchSteps(_ event: ActivityEvent) -> String? {
        guard !event.batch.isEmpty, event.steps > 0, (0...event.steps).contains(event.completed)
        else { return nil }
        let unit = event.steps == 1 ? "step" : "steps"
        return "\(event.completed)/\(event.steps) \(unit) done"
    }

    // Frame counts belong to one render. Publication can still fail after the last frame.
    static func renderPercent(done: Int, total: Int, confirmed: Bool) -> Int? {
        guard total > 0 else { return nil }
        return min(confirmed ? 100 : 99, done * 100 / total)
    }
}

struct ProgramIdle: View {
    @ObservedObject var monitor:StudioMonitor
    @ObservedObject var studio:Studio
    var body: some View {
        let busy=monitor.active?.inProgress == true || studio.busy
        ZStack {
            RadialGradient(colors:[Color(red:0.105,green:0.14,blue:0.18),Color(white:0.066)],
                           center:.center,startRadius:4,endRadius:285)
            VStack(spacing:12) {
                if busy {
                    let done = studio.busy ? studio.exportProgress.done : monitor.active?.done ?? 0
                    let total = studio.busy ? studio.exportProgress.total : monitor.active?.total ?? 0
                    let percent = MonitorReadout.renderPercent(done:done, total:total,
                        confirmed: !studio.busy && monitor.active?.stage == "done" && monitor.active?.output.isEmpty == false)
                    ZStack {
                        Circle().stroke(.white.opacity(0.09),lineWidth:4)
                        Circle().trim(from:0,to:Double(percent ?? 0)/100)
                            .stroke(AngularGradient(colors:[Ink.mint,Ink.ready,Ink.mint],center:.center),
                                    style:StrokeStyle(lineWidth:4,lineCap:.round))
                            .rotationEffect(.degrees(-90))
                            .shadow(color:Ink.mint.opacity(0.5),radius:5)
                        if let percent,done>0 {
                            Text("\(percent)%").font(.system(size:22,weight:.semibold)).monospacedDigit()
                        } else {
                            Iris().frame(width:44,height:44)
                        }
                    }.frame(width:90,height:90)
                    Text(studio.busy ? "Rendering video" : monitor.active?.action ?? "Working")
                        .font(.system(size:16,weight:.semibold))
                    Text(studio.busy ? studio.source?.lastPathComponent ?? "" : monitor.active?.source ?? "")
                        .foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
                } else {
                    Iris().frame(width:54,height:54).shadow(color:Ink.mint.opacity(0.3),radius:13)
                    Text(studio.document?.name ?? "IVGobo").font(.system(size:19,weight:.semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text(monitor.otherActivity ? "Another project is available" :
                        studio.document == nil ? "Copy MCP Instructions and paste them into your agent’s chat." :
                        monitor.connections>0 ? "Connected · Waiting for video" : "Your video will appear here.")
                        .foregroundStyle(Ink.muted).multilineTextAlignment(.center)
                }
            }.padding(.horizontal,24)
        }
    }
}

private struct MachineMeters: View {
    let load:SystemLoad
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("CPU")
                Spacer()
                Text(load.cpu.map { String(format:"%.0f%%",$0*100) } ?? "—")
                    .foregroundStyle(Ink.mint).monospacedDigit()
            }
            Canvas { ctx,size in
                for row in 1...3 {
                    let y=size.height*CGFloat(row)/4
                    ctx.fill(Path(CGRect(x:0,y:y,width:size.width,height:0.5)),with:.color(.white.opacity(0.08)))
                }
                let width=size.width/48
                for (i,value) in load.history.enumerated() {
                    let h=max(1,CGFloat(value)*size.height)
                    let x=CGFloat(48-load.history.count+i)*width
                    ctx.fill(Path(CGRect(x:x,y:size.height-h,width:max(1,width-1),height:h)),
                             with:.color(Ink.mint.opacity(0.9)))
                }
            }.frame(height:22).accessibilityLabel("Mac CPU history")
            HStack {
                Text("RAM")
                Spacer()
                Text(String(format:"%.1f / %.0f GiB",load.used,load.physical)).monospacedDigit().foregroundStyle(Ink.ready)
            }
            SignalBar(fraction:load.used/load.physical,moving:false,tint:Ink.ready).frame(height:4)
        }.font(.system(size:11,weight:.medium)).padding(.horizontal,13)
            .help("System-wide CPU and estimated active, wired and compressed memory on this Mac.")
    }
}

/// A rotating highlight is independent of the measured progress arc.
private struct OrbitLight: NSViewRepresentable {
    let animate:Bool
    final class Dial: PanelSurface {
        private let light=CAShapeLayer()
        override init(frame:NSRect) {
            super.init(frame:frame)
            wantsLayer=true
            light.fillColor=nil
            light.strokeColor=NSColor(srgbRed:0.5,green:0.84,blue:1,alpha:1).cgColor
            light.lineWidth=1.6
            light.lineCap = .round
            light.strokeEnd=0.19
            light.isHidden=true
            layer?.addSublayer(light)
        }
        required init?(coder:NSCoder) { nil }
        override func layout() {
            super.layout()
            withoutActions {
                light.bounds=bounds
                light.position=CGPoint(x:bounds.midX,y:bounds.midY)
                light.path=CGPath(ellipseIn:bounds.insetBy(dx:1,dy:1),transform:nil)
            }
        }
        override func motionChanged() {
            light.isHidden = !movingAllowed
            if movingAllowed {
                let spin=CABasicAnimation(keyPath:"transform.rotation.z")
                spin.fromValue=0
                spin.toValue = -2*Double.pi
                spin.duration=1.55
                spin.repeatCount = .infinity
                light.add(spin,forKey:"orbit")
            } else { light.removeAllAnimations() }
        }
    }
    func makeNSView(context:Context)->Dial { Dial(frame:.zero) }
    func updateNSView(_ view:Dial,context:Context) { view.allowMotion=animate }
    static func dismantleNSView(_ view:Dial,coordinator:()) { view.allowMotion=false }
}

private struct RenderQueue: View {
    let event:ActivityEvent
    let animate:Bool
    let narrow:Bool
    private var codes:[Character] { Array(event.renderStates ?? "") }
    private var current:Int? { codes.firstIndex(of:"r") }
    private func item(_ index:Int,_ state:Character)->some View {
        let live=state=="r" && event.inProgress
        let pct=live ? MonitorReadout.renderPercent(done:event.done,total:event.total,confirmed:false) : nil
        let color=state=="d" ? Ink.ready : live ? Ink.mint : state=="f" ? Ink.warning : Ink.muted
        let symbol: String?=["d":"checkmark","f":"exclamationmark","s":"forward.end.fill",
                             "c":"xmark","p":"pause.fill"][String(state)]
        let text: String=["d":"Complete","f":"Failed","s":"Skipped","c":"Cancelled","p":"Paused",
                          "r":live ? (pct.map{"Rendering \($0)%"} ?? "Preparing") : "Unconfirmed"][String(state)] ?? "Queued"
        let hint="Render \(index+1) of \(codes.count) · " + text
        return ZStack {
            Circle().fill(color.opacity(state=="q" ? 0.04 : 0.13))
            Circle().strokeBorder(color.opacity(live || state=="q" ? 0.34 : 0.85),lineWidth:1.2)
            if let pct {
                Circle().trim(from:0,to:Double(pct)/100).stroke(color,style:StrokeStyle(lineWidth:2,lineCap:.round))
                    .rotationEffect(.degrees(-90)).padding(1)
            }
            if let symbol { Image(systemName:symbol).font(.system(size:10,weight:.bold)) }
            else { Text("\(index+1)").font(.system(size:index>=99 ? 8 : 10,weight:.semibold)) }
            if live { OrbitLight(animate:animate).padding(-2) }
        }.foregroundStyle(color).frame(width:20,height:20).padding(2)
            .help(hint).accessibilityElement(children:.ignore).accessibilityLabel(Text(hint))
    }
    var body:some View {
        let list=codes
        let visible=min(narrow ? 5 : 8,list.count)
        return HStack(spacing:6) {
            if list.count>visible { Text("\(list.filter{$0=="d"}.count)/\(list.count)").foregroundStyle(Ink.muted) }
            ScrollViewReader { proxy in
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(spacing:3) {
                        ForEach(list.indices,id:\.self) { i in item(i,list[i]).id(i) }
                    }
                }.frame(width:CGFloat(visible*27-3),height:26)
                .onAppear { if let current { proxy.scrollTo(current,anchor:.center) } }
                .onChange(of:current) { _,i in if let i { proxy.scrollTo(i,anchor:.center) } }
            }
        }
    }
}

private struct CallStrip: View {
    let traffic:ToolTraffic
    let group:UUID
    let last:ActivityEvent?
    let narrow:Bool
    let animate:Bool
    private let violet=Color(red:0.71,green:0.62,blue:1)
    private func symbol(_ name:String)->String {
        switch name {
        case "Inspect models":return "cube"
        case "Inspect media","Inspect output","Get frame":return "photo.on.rectangle"
        case "Edit source","Create source":return "square.and.pencil"
        case "Read source":return "chevron.left.forwardslash.chevron.right"
        case "Start render":return "film"
        case "Validate batch":return "checkmark.shield"
        case "Run batch","Start batch":return "square.stack.3d.up"
        case "Inspect environment":return "cpu"
        case "Shape text":return "textformat"
        case "Save project":return "square.and.arrow.down"
        case "Request failed":return "exclamationmark.triangle"
        case "Agent update":return "bubble.left"
        default:return name.contains("Check") ? "waveform.path.ecg" : "folder"
        }
    }
    private var chart:some View {
        Canvas { ctx,size in
            let bins=traffic.bins
            let scale=Double(max(3,bins.max() ?? 0))
            let step=size.width/CGFloat(bins.count)
            for (i,v) in bins.enumerated() {
                let h=v==0 ? 1.5 : max(3,Double(v)/scale*size.height)
                let rect=CGRect(x:Double(i)*step,y:size.height-h,width:step-1,height:h)
                ctx.fill(Path(roundedRect:rect,cornerRadius:1),with:.color(violet.opacity(v==0 ? 0.24 : 0.95)))
            }
        }.frame(width:narrow ? 80 : 112,height:16)
    }
    var body:some View {
        HStack(spacing:10) {
            HStack(spacing:5) {
                Image(systemName:"bolt.horizontal.fill").foregroundStyle(violet)
                Text("\(traffic.total) \(traffic.total==1 ? "call" : "calls")").fontWeight(.semibold)
                chart
            }.fixedSize().background {
                BatchFlash(session:group,batch:"calls",completed:traffic.total,active:true,animated:animate)
                    .padding(-3).allowsHitTesting(false)
            }.help("Tool calls observed in this project, including status checks. Each bar covers one second.")
            Divider().frame(height:13)
            let queue = (last?.renderStates?.count ?? 0)>1
            if let name=traffic.names.first {
                Label(name,systemImage:symbol(name))
                    .foregroundStyle(name=="Request failed" ? Ink.warning : violet)
                    .layoutPriority(1).help("Latest tool call · " + name)
                if !narrow || !queue, traffic.names.count>1 {
                    ViewThatFits(in:.horizontal) {
                        HStack(spacing:8) {
                            Image(systemName:"chevron.left").font(.system(size:8))
                            Label(traffic.names[1],systemImage:symbol(traffic.names[1]))
                        }.fixedSize()
                        Color.clear.frame(width:0)
                    }.foregroundStyle(Ink.muted)
                }
            } else { Text("Waiting for calls").foregroundStyle(Ink.muted) }
            Spacer(minLength:0)
            if let last,queue {
                if !narrow { Text("Renders").foregroundStyle(Ink.muted) }
                RenderQueue(event:last,animate:animate,narrow:narrow).fixedSize()
            }
        }.padding(.horizontal,13).frame(height:30).lineLimit(1)
            .font(.system(size:11,weight:.medium)).monospacedDigit().background(Ink.inset)
    }
}

struct MonitorPanel: View {
    @ObservedObject var monitor:StudioMonitor
    @ObservedObject var studio:Studio
    @Binding var expanded:Bool
    let compact:Bool
    let narrow:Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var animate: Bool { studio.monitorMotion && !reduced }
    @State private var showHistory=false
    private var online: Bool { monitor.connections>0 }
    private var event:ActivityEvent? { monitor.active }
    private var connection: String {
        if !monitor.available { return "Monitor unavailable" }
        if monitor.otherActivity { return "Other · " + monitor.other }
        if !online { return event == nil ? "MCP ready" : "MCP offline" }
        if monitor.buildWarning { return "MCP · " + monitor.buildSummary }
        let count = monitor.connections > 1 ? " +\(monitor.connections-1)" : ""
        return (event?.client ?? "MCP") + " connected" + count
    }
    private var external:TaskLedger.Line? {
        monitor.lines.first(where:{$0.external && $0.state == .running})
    }
    private var bar: some View {
        HStack(spacing:10) {
            Button { expanded.toggle() } label: {
                HStack(spacing:6) {
                    Image(systemName:expanded ? "chevron.down" : "chevron.right").font(.system(size:9,weight:.bold))
                    Text("Agent activity").fontWeight(.semibold)
                }.padding(.horizontal,12).frame(height:29).background(Ink.inset)
                    .overlay(alignment:.top) { Ink.mint.frame(height:2) }
            }.buttonStyle(.plain).accessibilityLabel("Toggle agent activity")
            HStack(spacing:7) {
                let color=monitor.otherActivity || (online && monitor.buildWarning) ? Ink.warning : online ? Ink.ready : Ink.muted
                Circle().fill(color).frame(width:7,height:7)
                    .shadow(color:color.opacity(online ? 0.82 : 0),radius:4)
                Text(connection).lineLimit(1).truncationMode(.middle).help(online && !monitor.otherActivity ? monitor.buildHelp : connection)
            }
            if monitor.otherActivity {
                if let remote=monitor.otherEvent {
                    Text(remote.inProgress ? (remote.batching ? "Batch" : "Rendering") : remote.action)
                        .foregroundStyle(Ink.mint).lineLimit(1)
                    if remote.inProgress, let percent=MonitorReadout.renderPercent(done:remote.done,total:remote.total,confirmed:false) {
                        Text("\(percent)%").foregroundStyle(Ink.mint).fixedSize()
                    }
                }
                if monitor.nextRequest != nil {
                    Button("Switch",action:studio.switchAgent).buttonStyle(.link)
                        .disabled(!studio.canSwitchAgent).help("Open the agent’s project")
                } else {
                    Button("Open…",action:studio.openFile).buttonStyle(.link).disabled(!studio.canChange)
                }
            }
            if let e=event, !monitor.otherActivity, online || !e.batch.isEmpty {
                Divider().frame(height:12)
                Text(e.batch.isEmpty ? "Single MCP" : "Batch MCP").foregroundStyle(Ink.mint).fixedSize()
                if let steps=MonitorReadout.batchSteps(e) {
                    Text(steps).fixedSize()
                        .background {
                            BatchFlash(session:e.session,batch:e.batch,completed:e.completed,
                                       active:e.connected && !["paused","cancelled","stopping","failed"].contains(e.stage),
                                       animated:animate)
                                .padding(.horizontal,-3).allowsHitTesting(false)
                        }
                        .help("Completed steps in this batch. The percentage below is for the current task.")
                }
            }
            Spacer(minLength:0)
            let running=monitor.lines.filter{$0.state == .running}.count
            if !monitor.otherActivity && running>0 { Text("\(running) active").foregroundStyle(Ink.mint).fixedSize() }
            let done=monitor.ledger.successes
            let renders=monitor.ledger.renders
            if !monitor.otherActivity && done>0 {
                let tasks = done == 1 ? "1 task" : "\(done) tasks"
                let rendered = renders == 1 ? "1 render" : "\(renders) renders"
                Label(renders>0 ? rendered : (narrow ? tasks : tasks + " done"),systemImage:"checkmark.circle.fill")
                    .background {
                        BatchFlash(session:monitor.ledger.group,batch:"renders",completed:renders,
                                   active:renders>0,animated:animate)
                            .padding(.horizontal,-4).allowsHitTesting(false)
                    }
                    .foregroundStyle(Ink.ready).fixedSize()
                    .accessibilityLabel(Text(tasks + " completed in this project, including " + rendered))
                    .help(tasks + " completed, including " + rendered + ". Open Recent tasks for details.")
            }
        }.font(.system(size:11,weight:.medium)).monospacedDigit().lineLimit(1)
            .padding(.trailing,13).frame(height:29).background(Ink.panel)
    }

    private func row(_ line:TaskLedger.Line,details:Bool)->some View {
        let icon:String
        let color:Color
        switch line.state {
        case .done: icon="checkmark.circle.fill";color=Ink.ready
        case .failed: icon="exclamationmark.circle.fill";color=Ink.warning
        case .running: icon="waveform";color=Ink.mint
        case .unconfirmed: icon="questionmark.circle";color=Ink.muted
        case .paused: icon="pause.circle";color=Ink.muted
        case .cancelled: icon="minus.circle";color=Ink.warning
        }
        return HStack(spacing:7) {
            Image(systemName:icon).foregroundStyle(color).frame(width:13)
                .accessibilityLabel(line.state.rawValue)
            if details { Text(line.time,style:.time).foregroundStyle(Ink.muted) }
            if line.external { Image(systemName:"bubble.left").foregroundStyle(Ink.muted) }
            Text(line.label).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(line.renderName != nil && line.state == .done ? Ink.ready : Color.primary)
            Spacer(minLength:0)
            if details {
                Text(line.detail).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
                Text(line.state.rawValue.capitalized).foregroundStyle(color)
            }
            if let percent=line.progress,line.state == .running {Text("\(percent)%").foregroundStyle(color)}
        }.font(.system(size:11)).help("\(line.state.rawValue.capitalized) · \(line.detail)")
    }

    private var history:some View {
        VStack(alignment:.leading,spacing:6) {
            Button { showHistory.toggle() } label: {
                HStack {
                    Text("Recent tasks").fontWeight(.semibold)
                    Spacer()
                    Image(systemName:"clock.arrow.circlepath").foregroundStyle(Ink.muted)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("View task history for this project")
                .popover(isPresented:$showHistory) {
                    ScrollView {
                        VStack(alignment:.leading,spacing:11) {
                            Text("Recent tasks").font(.headline)
                            if monitor.lines.isEmpty { Text("No tasks yet.").foregroundStyle(Ink.muted) }
                            ForEach(monitor.lines) { row($0,details:true) }
                        }.padding(15).frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(width:500,height:245)
                }
            if monitor.lines.isEmpty {
                Text("Waiting for activity").foregroundStyle(Ink.muted).font(.system(size:11))
            }
            ForEach(monitor.lines.prefix(compact ? 3 : 4)) { row($0,details:false) }
            Spacer(minLength:0)
        }.padding(.horizontal,12).padding(.vertical,9)
    }

    private func stage(_ e:ActivityEvent)->String {
        if !e.connected && (e.running || e.stage == "running") { return "Unconfirmed" }
        switch e.stage {
        case "done":
            if !e.output.isEmpty, let name=e.renderTitle { return name + " ready" }
            return e.batching ? "Step complete" : "Complete"
        case "failed" where e.renderName == "WebGL shader error":return "WebGL shader error"
        case "rendering":return e.renderTitle ?? "Rendering"
        case "finishing":return "Finalizing"
        case "gap":return "Advancing scene"
        case "warmup":return "Warming up"
        case "idle":return "Ready"
        default:return e.stage.capitalized
        }
    }
    private var render:some View {
        let remote = monitor.renderStatus
        let local=studio.busy
        let manual=studio.lastManualRender
        let e = !local && remote?.inProgress != true && (manual?.time ?? .distantPast) > (remote?.time ?? .distantPast) ? manual : remote
        let report = !local && event?.inProgress != true ? external : nil
        let count=local ? studio.exportProgress.done : e?.done ?? 0
        let total=local ? studio.exportProgress.total : e?.total ?? 0
        let finish = !local && e?.stage=="done" && e?.output.isEmpty == false
        let stageName = local ? (studio.cancelled ? "stopping" : studio.exportProgress.stage) : e?.stage ?? ""
        let phase = TechnologyPhase(stage:stageName, connected:local || e?.connected == true, confirmed:finish)
        let failure = !local && ["failed","cancelled"].contains(e?.stage ?? "")
        let moving = phase == .rendering || phase == .writing ||
            (stageName == "preparing" && (local || e?.inProgress == true)) ||
            (report != nil && online)
        let percent = report != nil ? report?.progress :
            MonitorReadout.renderPercent(done:count, total:total, confirmed:finish)
        let color = report != nil ? Ink.mint : failure ? Ink.warning :
            finish ? Ink.ready : phase == .writing ? Color(red:1,green:0.73,blue:0.38) : Ink.mint
        let libs = local ? studio.exportProgress.libraries ?? [] : e?.libraries ?? studio.clipModules?.keys.sorted() ?? []
        let localTitle = studio.cancelled ? "Stopping" : phase == .writing ? "Finalizing" :
            studio.exportProgress.stage == "rendering" ? "Rendering" : "Exporting"
        let title = report?.action ?? (local ? localTitle : e.map(stage) ?? (studio.clip == nil ? "Ready" : "Video ready"))
        let source = local ? studio.source?.lastPathComponent : e?.source
        return VStack(alignment:.leading,spacing:7) {
            HStack(spacing:7) {
                Image(systemName:report != nil ? "bubble.left" : finish ? "checkmark.circle.fill" : e?.format=="png" ? "photo" : "film").foregroundStyle(color)
                Text(title).fontWeight(.semibold).layoutPriority(1)
                if report == nil,let s=source,!s.isEmpty {
                    Text(verbatim:s).foregroundStyle(Ink.muted).truncationMode(.middle).help(s)
                }
                Spacer(minLength:0)
                if let percent {
                    ZStack {
                        Circle().strokeBorder(color.opacity(0.2),lineWidth:2.5)
                        Circle().trim(from:0,to:Double(percent)/100).stroke(color,style:StrokeStyle(lineWidth:2.5,lineCap:.round))
                            .rotationEffect(.degrees(-90)).padding(1.25)
                        OrbitLight(animate:animate && moving).padding(-2)
                    }.frame(width:17,height:17).accessibilityHidden(true)
                    Text("\(percent)%").font(.system(size:14,weight:.semibold)).foregroundStyle(color).fixedSize()}
            }
            SignalBar(fraction:percent.map { Double($0)/100 },moving:moving,tint:color,animated:animate)
                .frame(height:5)
                .accessibilityLabel(report == nil && total>0 ? "Current render progress" : "Task progress")
                .accessibilityValue(percent.map{"\($0)%"} ?? title)
            if let report {
                Text(report.detail).font(.system(size:11)).foregroundStyle(Ink.muted)
            } else if total>0 {
                HStack(spacing:8) {
                    Text("\(count) / \(total) frames").fixedSize()
                    if !local,let e {
                        Text(e.format=="prores4444" ? "ProRes 4444" : e.format.uppercased())
                        let size = "\(e.width) × \(e.height) · \(e.fps) fps"
                        Text(verbatim:size).help(size)
                    }
                }.foregroundStyle(Ink.muted).font(.system(size:11))
                HStack(spacing:7) {
                    TechnologyStrip(job:local ? studio.manualJob : e?.job ?? "", names:libs,
                                    phase:phase, animated:animate)
                        .frame(maxWidth:.infinity).frame(height:14)
                        .overlay(alignment:.leading) {
                            if libs.isEmpty, let e, !local, !e.step.isEmpty {
                                Text(e.step).foregroundStyle(Ink.mint)
                            }
                        }
                    if let e,!local,e.elapsed>0 {
                        if let rate=e.bitrate { Text(String(format:"%.1f Mbps",rate)).fixedSize() }
                        else if e.elapsed>0.2 && count>0 { Text(String(format:"%.1f frames/s",Double(count)/e.elapsed)).fixedSize() }
                        Text(String(format:"%02d:%02d",Int(e.elapsed)/60,Int(e.elapsed)%60)).fixedSize()
                    }
                }.font(.system(size:11)).foregroundStyle(Ink.muted)
            } else {
                Text(e?.action ?? (online ? "Waiting for the next task" : "No active render"))
                    .foregroundStyle(Ink.muted).font(.system(size:11))
            }
        }.lineLimit(1).monospacedDigit().padding(.horizontal,14)
    }

    var body:some View {
        VStack(spacing:0) {
            bar
            if expanded {
                Ink.line.frame(height:1)
                GeometryReader { size in
                    HStack(spacing:0) {
                        history.frame(width:min(300,size.size.width*0.28))
                        Ink.line.frame(width:1)
                        render.frame(maxWidth:.infinity)
                        Ink.line.frame(width:1)
                        MachineMeters(load:monitor.load).frame(width:min(242,size.size.width*0.225))
                    }
                }.frame(height:compact ? 99 : 120)
                Ink.line.frame(height:1)
                CallStrip(traffic:monitor.traffic,group:monitor.ledger.group,last:monitor.renderStatus,
                          narrow:narrow,animate:animate)
            }
        }.background(Ink.panel).font(.system(size:12))
    }
}
