import SwiftUI
import AppKit

enum Ink {
    static let base = Color(white: 0.087)
    static let panel = Color(white: 0.103)
    static let inset = Color(white: 0.176)
    static let edge = Color(white: 0.245)
    static let muted = Color(white: 0.70)
    static let mint = Color(red: 0.353, green: 0.624, blue: 0.831)
    static let active = Color(red: 0.078, green: 0.451, blue: 0.902)
    static let ready = Color(red:0.38,green:0.80,blue:0.64)
    static let line = Color.black.opacity(0.92)
    static let warning = Color(red: 1, green: 0.65, blue: 0.5)
}

struct Iris: View {
    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            ZStack {
                ForEach(0..<6, id: \.self) { i in
                    Ellipse()
                        .stroke(LinearGradient(colors: [Ink.mint, Color(red: 0.32, green: 0.65, blue: 0.93)],
                                               startPoint: .top, endPoint: .bottom), lineWidth: side * 0.047)
                        .frame(width: side * 0.45, height: side * 0.8)
                        .offset(x: side * 0.16).rotationEffect(.degrees(Double(i) * 60 + 25))
                }
            }.frame(width: side, height: side)
        }.aspectRatio(1, contentMode: .fit)
    }
}

struct ToolButton: ButtonStyle {
    var primary = false
    var selected = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .foregroundStyle(primary ? .white : (selected ? Ink.mint : .white.opacity(0.84)))
            .padding(.horizontal, 8).frame(height: 24)
            .background(primary ? Ink.active : selected ? Ink.mint.opacity(0.1) : Ink.inset,
                        in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(primary ? Color.clear : Ink.edge))
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.43)
            .contentShape(Rectangle())
    }
}

private struct ProjectButtonLabel: LabelStyle {
    let compact: Bool
    func makeBody(configuration:Configuration) -> some View {
        if compact { configuration.icon }
        else { Label(configuration).labelStyle(.titleAndIcon) }
    }
}

struct Workspace: View {
    @ObservedObject var studio: Studio
    @State private var showModules = false
    @State private var showFormats = false
    @State private var panelWidth = 328.0
    @State private var expanded = true
    @State private var initialWidth: Double?
    @FocusState private var editingField: Int?
    @State private var dropping = false
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                header(width:geo.size.width)
                Ink.line.frame(height:1)
                HStack(spacing: 0) {
                    let fullChat = studio.showChat && geo.size.width < 850
                    if studio.showChat {
                        let limit = max(310, min(540, geo.size.width - 558))
                        Conversation(studio: studio)
                            .id(studio.session.handle)
                            .frame(width: fullChat ? geo.size.width : min(panelWidth, limit)).background(Ink.panel)
                        if !fullChat {
                        Rectangle().fill(Ink.edge).frame(width: 1).overlay {
                            Color.clear.frame(width: 9).contentShape(Rectangle())
                                .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                                .gesture(DragGesture(coordinateSpace: .global).onChanged { value in
                                    if initialWidth == nil { initialWidth = min(panelWidth, limit) }
                                    panelWidth = max(310, min(limit, (initialWidth ?? panelWidth) + value.translation.width))
                                }.onEnded { _ in initialWidth = nil })
                        }.zIndex(1)
                        }
                    }
                    if !fullChat {
                    VStack(spacing: 0) {
                        HStack(spacing: 9) {
                            if let clip = studio.clip {
                                let name = clip.lastPathComponent
                                Button { NSWorkspace.shared.activateFileViewerSelecting([clip]) } label: {
                                    HStack(spacing: 6) {
                                        Text("Viewing").font(.system(size:11)).fixedSize()
                                        Text(verbatim: ClipLabel.displayName(name))
                                            .fontWeight(.medium).foregroundStyle(.white.opacity(0.92))
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                }.buttonStyle(.plain).help("Reveal \(name) in Finder")
                                    .accessibilityLabel(Text(verbatim: "Viewing " + name))
                                    .accessibilityHint("Reveal in Finder")
                                ClipInfo(playback: studio.playback)
                            } else {
                                SceneInfo(studio:studio, monitor:studio.monitor)
                            }
                            if let modules = studio.clipModules, !modules.isEmpty {
                                Button { showModules.toggle() } label: {
                                    Image(systemName: studio.moduleChanges.isEmpty ? "shippingbox" : "exclamationmark.triangle")
                                        .foregroundStyle(studio.moduleChanges.isEmpty ? Ink.muted : Color.orange)
                                }.buttonStyle(.plain).help("Modules loaded for this export")
                                 .popover(isPresented: $showModules) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("Export modules").font(.headline)
                                        ScrollView {
                                            VStack(alignment: .leading, spacing: 6) {
                                                ForEach(modules.keys.sorted(), id: \.self) { name in
                                                    Text(name + "  " + (modules[name] ?? "")).monospaced()
                                                }
                                                if !studio.moduleChanges.isEmpty {
                                                    Divider()
                                                    Text("Changes since export").foregroundStyle(.orange)
                                                    ForEach(studio.moduleChanges, id: \.self) { Text($0) }
                                                }
                                            }.frame(maxWidth: .infinity, alignment: .leading)
                                        }.frame(maxHeight: 200)
                                    }.textSelection(.enabled).padding(16).frame(width: 300)
                                }
                            }
                            Spacer(minLength: 2)
                            if let result = studio.unviewedVideo {
                                Text("New video ready").font(.system(size:11, weight:.semibold))
                                    .foregroundStyle(Ink.ready).lineLimit(1).fixedSize()
                                    .help("View → Latest Video · " + result.lastPathComponent)
                                    .accessibilityHint("Choose Latest Video in the View menu.")
                            } else if let source = studio.source {
                                Button { NSWorkspace.shared.activateFileViewerSelecting([source]) } label: {
                                    Label(source.lastPathComponent, systemImage: "chevron.left.forwardslash.chevron.right")
                                        .lineLimit(1).truncationMode(.middle)
                                }.buttonStyle(.plain).help("Reveal \(source.lastPathComponent) in Finder")
                            }
                            if studio.document != nil { ProjectFiles(studio: studio) }
                        }.foregroundStyle(Ink.muted)
                            .frame(height: studio.document == nil && studio.source == nil && studio.clip == nil ? 0 : 29).clipped()
                        Preview(studio: studio, playback: studio.playback)
                            .overlay {
                                if dropping {
                                    RoundedRectangle(cornerRadius: 11).fill(Ink.base.opacity(0.88))
                                        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Ink.mint, lineWidth: 2))
                                        .overlay(Label("Drop to open", systemImage: "arrow.down.doc")
                                            .font(.headline).foregroundStyle(Ink.mint))
                                        .allowsHitTesting(false)
                                }
                            }
                            .dropDestination(for: URL.self) { urls, _ in
                                studio.acceptDrop(urls)
                            } isTargeted: { dropping = $0 && studio.canChange }
                        if studio.showNotice {
                            ExportStatus(studio:studio, controls:false).padding(.vertical,4)
                        }
                    }.padding(.horizontal, 10)
                    }
                }
                Ink.line.frame(height:2)
                MonitorPanel(monitor:studio.monitor,studio:studio,expanded:$expanded,
                             compact:geo.size.height < 680, narrow:geo.size.width < 740)
            }
        }
        .font(.system(size: 12))
        .background(Ink.base).tint(Ink.mint).preferredColorScheme(.dark)
        .onChange(of: editingField) { _, value in studio.editingSettings = value != nil }
        .onChange(of: studio.session.handle) { _, _ in editingField = nil }
        .sheet(isPresented: $studio.showExportSettings, onDismiss: {
            guard studio.exportAfterDismiss else { return }
            studio.exportAfterDismiss = false
            if !studio.busy { studio.renderOrStop() }
        }) {
            VStack(alignment:.leading,spacing:15) {
                HStack {
                    Text("Export settings").font(.headline)
                    Spacer()
                    Button("Done") { studio.showExportSettings = false }.keyboardShortcut(.cancelAction)
                }
                exportBar
            }.padding(18).frame(width:632).preferredColorScheme(.dark)
                .onDisappear { editingField = nil; studio.editingSettings = false }
        }
        .sheet(item: $studio.inspection) { item in ModelInspector(studio: studio, selection: item) }
        .sheet(isPresented: $studio.showSettings) { AssistantSettings(studio: studio) }
    }

    private func header(width:CGFloat) -> some View {
        HStack(spacing: 7) {
            Iris().frame(width: 22)
            if width >= 740 { Text("IVGobo").font(.system(size: 15, weight: .semibold)).tracking(-0.6).fixedSize() }
            Divider().frame(height: 22).padding(.horizontal, 7)
            VStack(alignment: .leading, spacing: 3) {
                if let doc=studio.document { Text(doc.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle) }
                if studio.document != nil {
                    HStack(spacing: 5) {
                        Circle().fill(studio.saveError || studio.session.nearLimit ? Ink.warning : Ink.mint).frame(width: 5, height: 5)
                        if studio.saveError {
                            Button("Recover…", action: studio.recoverProject)
                                .buttonStyle(.link).font(.system(size: 11)).disabled(!studio.canChange)
                                .help("Save failed. Save a recovery copy in another folder. " + studio.status)
                        } else {
                        Text(studio.dirty ? "Saving…" :
                             studio.session.nearLimit ? "Near limit" : studio.session.isCompact ? "Saved · v3" : "Saved")
                            .help(studio.session.nearLimit ?
                                  "Project close to 16 MiB. Start a new project for more large scenes." :
                                  studio.session.isCompact ? "Compressed chat requires IVGobo 0.35.3 or newer." : "Project saved")
                            .font(.system(size: 11)).foregroundStyle(Ink.muted)
                        }
                    }
                }
            }
            Spacer()
            Group {
                Button(action: studio.newProject) { Label("New", systemImage: "plus").fixedSize() }
                    .disabled(!studio.canChange).help("New project (⌘N)")
                Button(action: studio.openFile) { Label("Open", systemImage: "folder").fixedSize() }
                    .disabled(!studio.canChange).help("Open project, source, model or video (⌘O)")
                Button(action: studio.save) { Label("Save",systemImage:"square.and.arrow.down").fixedSize() }
                    .help("Save project (⌘S)").accessibilityLabel("Save project").disabled(!studio.canChange)
            }.labelStyle(ProjectButtonLabel(compact:width < 880))
            Button(action: studio.copyAgentInstructions) {
                ZStack {
                    Label("Copy MCP Instructions", systemImage: "doc.on.doc").opacity(studio.copiedInstructions ? 0 : 1)
                    Label("Copied", systemImage: "checkmark").opacity(studio.copiedInstructions ? 1 : 0)
                }.fixedSize()
            }
            .buttonStyle(ToolButton(primary: !studio.copiedInstructions,selected: studio.copiedInstructions))
            .accessibilityIdentifier("copy-mcp-instructions")
            .accessibilityLabel(studio.copiedInstructions ? "Instructions copied" : "Copy MCP Instructions")
            .help("Copy instructions for your agent to open or create the project.")
            Button(action: studio.toggleChat) { Label("Chat", systemImage: "bubble.left.and.text.bubble.right").fixedSize() }
                .buttonStyle(ToolButton(selected: studio.showChat))
                .accessibilityLabel(studio.showChat ? "Hide project chat" : "Show project chat")
                .help("Toggle project chat (⌥⌘S)")
            Button(action: studio.showVideoEditor) {
                Label("Video Editor",systemImage:"film").fixedSize()
            }.help("Learn about IVEDITOR").accessibilityIdentifier("video-editor")
        }.buttonStyle(ToolButton()).padding(.horizontal, 10).frame(height: 44).background(Ink.panel)
    }

    private var exportBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(alignment: .bottom, spacing: 7) {
                ForEach(Array(["Width", "Height", "FPS", "Frames"].enumerated()), id: \.offset) { i, label in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.muted)
                        TextField(label, text: Binding(get: { studio.fields[i] }, set: {
                            studio.fields[i] = String($0.filter { $0.isASCII && $0.isNumber }.prefix(7))
                            studio.changed()
                        }))
                        .focused($editingField, equals: i)
                        .onSubmit { editingField = nil }
                        .onExitCommand { editingField = nil }
                        .textFieldStyle(.plain).monospacedDigit().padding(.horizontal, 8).frame(height: 24)
                        .background(Ink.base, in: RoundedRectangle(cornerRadius: 3)).disabled(studio.busy)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(editingField == i ? Ink.mint : Ink.edge))
                        .accessibilityLabel(label)
                    }.frame(minWidth: CGFloat([52,52,44,76][i]), maxWidth: CGFloat([70,70,53,85][i]))
                }
                Spacer(minLength: 0)
                VStack(alignment:.leading, spacing:6) {
                    Text("Format").font(.system(size:11,weight:.medium)).foregroundStyle(Ink.muted)
                    Button { showFormats.toggle() } label: {
                        HStack(spacing:5) {
                            Text(studio.formatLabel).font(.system(size:12,weight:.medium))
                                .lineLimit(1).minimumScaleFactor(0.85)
                            Spacer(minLength:0)
                            Image(systemName:"chevron.down").font(.system(size:9,weight:.bold)).foregroundStyle(Ink.mint)
                        }.padding(.horizontal,9).frame(height:24)
                            .background(Ink.inset,in:RoundedRectangle(cornerRadius:3))
                    }.buttonStyle(.plain).accessibilityLabel("Export format").accessibilityValue(studio.format.supportsBitrate && studio.mbps != nil ? studio.formatLabel : studio.format.title)
                        .help(studio.format.note).disabled(!studio.canChange)
                        .popover(isPresented:$showFormats,arrowEdge:.top) {
                            VStack(alignment:.leading,spacing:4) {
                                ForEach(ExportFormat.allCases,id:\.self) { kind in
                                    Button {
                                        showFormats = false
                                        studio.format = kind
                                        studio.changed()
                                    } label: {
                                        HStack(spacing:12) {
                                            Image(systemName:studio.format == kind ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(studio.format == kind ? Ink.mint : Ink.muted)
                                            VStack(alignment:.leading,spacing:4) {
                                                Text(kind.title).font(.system(size:13,weight:.semibold))
                                                Text(kind.note).font(.system(size:11)).foregroundStyle(Ink.muted)
                                            }
                                            Spacer()
                                        }.padding(10).contentShape(Rectangle())
                                         .background(studio.format == kind ? Ink.mint.opacity(0.09) : .clear,
                                                     in:RoundedRectangle(cornerRadius:8))
                                    }.buttonStyle(.plain)
                                }
                                if studio.format.supportsBitrate {
                                    Divider().padding(.horizontal, 8)
                                    RateControl(studio:studio, presented:$showFormats)
                                }
                            }.padding(7).frame(width:332)
                        }
                }.frame(minWidth:129,idealWidth:144,maxWidth:160)
                Button {
                    if studio.busy { studio.cancel() }
                    else {
                        studio.showExportSettings = false
                        studio.exportAfterDismiss = true
                    }
                } label: {
                    Label(studio.busy ? "Stop" : "Export", systemImage: studio.busy ? "stop.fill" : "arrow.up.to.line")
                        .frame(width: 64)
                }.buttonStyle(ToolButton(primary: true)).fixedSize().disabled(!studio.canExport || (studio.busy && studio.cancelled))
                    .help("Export \(studio.format.title) or stop the current export (⌘E)")
            }
            ExportStatus(studio: studio)
        }
    }
}

private func clockText(_ seconds: Double) -> String {
    let cs = Int((seconds * 100).rounded())
    return String(format: "%02d:%02d.%02d", cs / 6000, cs / 100 % 60, cs % 100)
}

private struct RateControl: View {
    @ObservedObject var studio: Studio
    @Binding var presented: Bool
    @State private var input = ""
    private var rate: Double? {
        guard let value = Double(input.replacingOccurrences(of:",",with:".")), H264Rate.valid(value) else { return nil }
        return value
    }
    private func save(_ value: Double?) {
        guard studio.canChange else { return }
        studio.mbps = value
        studio.changed()
        presented = false
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("Average video bitrate").font(.system(size:12,weight:.medium))
            HStack(spacing:8) {
                TextField("Auto",text:$input)
                    .accessibilityLabel("Target Mbps").monospacedDigit().frame(width:85)
                    .onSubmit { if let rate { save(rate) } }
                Text("Mbps").foregroundStyle(Ink.muted)
                Spacer()
                Button("Auto") { save(nil) }
                Button("Apply") { if let rate { save(rate) } }
                    .disabled(rate == nil)
            }
            Text(!input.isEmpty && rate == nil ? "Enter a positive rate up to 2147.483647 Mbps." :
                 "Target bitrate is an average. Actual bitrate can vary.")
                .font(.system(size:11)).foregroundStyle(Ink.muted)
        }.padding(10).onAppear { input = studio.mbps.map { String($0) } ?? "" }
    }
}

struct SceneInfo:View {
    @ObservedObject var studio:Studio
    @ObservedObject var monitor:StudioMonitor

    // A draft has export defaults even before a scene exists. Only an actual
    // job supplies display metadata here. Playback has its own ClipInfo.
    static func readout(_ event: ActivityEvent?, manual: VideoSettings?, written: Int) -> String? {
        if let e = event, e.connected, e.running, e.width > 0, e.height > 0, e.fps > 0, e.total > 0 {
            return "\(e.width) × \(e.height)  ·  \(e.fps) fps  ·  \(e.total) frames"
        }
        if let v = manual, written > 0 {
            return "\(v.width) × \(v.height)  ·  \(v.fps) fps  ·  \(written) frames"
        }
        return nil
    }

    var body:some View {
        Group {
            if let text = Self.readout(monitor.active, manual: studio.busy ? studio.video : nil,
                                       written: studio.busy ? studio.writtenFrames : 0) {
                Label(text,systemImage:"film")
            }
        }.monospacedDigit().font(.system(size:11)).fixedSize()
    }
}

enum ClipLabel {
    // Match RenderTask's default movie names only. Keep the actual URL intact.
    static func displayName(_ name: String) -> String {
        guard name.utf8.count > 36 else { return name }
        let token = String(name.prefix(36))
        guard let id = UUID(uuidString: token), id.uuidString.lowercased() == token else { return name }
        let suffix = String(name.dropFirst(36))
        guard ExportFormat.allCases.contains(where: { suffix == "-\($0.rawValue).\($0.ext)" })
        else { return name }
        return "\(token.prefix(6))…\(token.suffix(4))\(suffix)"
    }
}

private struct ClipInfo: View {
    @ObservedObject var playback: Playback
    var body: some View {
        if !playback.dimensions.isEmpty && playback.fps > 0 {
            let rate = playback.fps.formatted(.number.precision(.fractionLength(0...2)))
            Text(playback.dimensions + "  ·  " + rate + " fps  ·  \(Int((playback.fps * playback.duration).rounded())) frames")
                .font(.system(size: 11, weight: .medium)).monospacedDigit().fixedSize()
                .foregroundStyle(Ink.muted)
                .help("Resolution and frame rate of the current video")
        }
    }
}

private struct ExportStatus: View {
    @ObservedObject var studio: Studio
    var controls = true
    @State private var details = false
    @State private var choosingRange = false

    var body: some View {
        HStack(spacing: 8) {
            if studio.busy, studio.video != nil {
                let update = studio.exportProgress
                let warming = update.stage == "warmup"
                let total = warming ? update.warmup : update.total
                let count = warming ? min(update.position,total) : update.done
                let percent = MonitorReadout.renderPercent(done:count, total:total, confirmed:false) ?? 0
                let label = studio.cancelled ? "Stopping…" : warming ? "Warming up…" :
                    update.stage == "preparing" ? "Preparing…" : update.stage == "rendering" ? "Exporting" : "Finishing…"
                Text(label).foregroundStyle(Ink.mint)
                GeometryReader { geo in
                    Capsule().fill(Ink.inset).overlay(alignment: .leading) {
                        Capsule().fill(Ink.mint).frame(width: geo.size.width * CGFloat(percent) / 100)
                    }
                }.frame(height: 5)
                    .accessibilityRepresentation {
                        ProgressView(value: Double(percent), total: 100)
                            .accessibilityLabel("Export progress")
                    }
                Text("\(count) / \(total) frames · \(percent)%").monospacedDigit()
                Text(String(format: "%02d:%02d", studio.elapsedSeconds / 60, studio.elapsedSeconds % 60))
                    .monospacedDigit().foregroundStyle(Ink.muted)
            } else {
                let warning = studio.exportProblem
                let text = warning ?? studio.status
                let alert = warning != nil || studio.saveError || text.hasPrefix("Export failed")
                Button { details.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: alert ? "exclamationmark.triangle" : "info.circle")
                        Text(text).lineLimit(1).truncationMode(.tail)
                    }.foregroundStyle(alert ? Ink.warning : Ink.muted)
                }.buttonStyle(.plain).help(text).popover(isPresented: $details, arrowEdge: .top) {
                    ScrollView {
                        Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(width: 352).frame(maxHeight: 156).padding(16)
                }
                Spacer(minLength: 0)
                if controls {
                if studio.video == nil {
                    Button("Restore settings") {
                        studio.updateSettings(studio.document?.settings ?? VideoSettings())
                        studio.changed()
                    }.buttonStyle(.link).fixedSize()
                } else if let video = studio.video {
                    Button { choosingRange.toggle() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "timeline.selection")
                            Text(studio.exportRange.map { "F \($0.lowerBound)–\($0.upperBound)" } ?? "Full clip")
                            Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold))
                        }.foregroundStyle(Ink.mint).monospacedDigit().contentShape(Rectangle())
                    }.buttonStyle(.plain).fixedSize().disabled(!studio.canChange)
                        .accessibilityLabel("Export range")
                        .help("Choose the first and last frames to export")
                        .popover(isPresented: $choosingRange, arrowEdge: .top) {
                            ExportRangePanel(studio: studio, video: video)
                        }
                    Divider()
                    Label(clockText(Double(studio.writtenFrames) / Double(video.fps)), systemImage: "clock")
                        .monospacedDigit().foregroundStyle(Ink.muted).fixedSize()
                        .help("Export duration at the selected frame rate")
                }
                }
            }
        }.font(.system(size: 12)).frame(height: 17)
    }
}

struct ExportRangePanel: View {
    @ObservedObject var studio: Studio
    let video: VideoSettings
    @Environment(\.dismiss) private var dismiss
    @State private var first: String
    @State private var last: String
    @State private var draggingFirst: Bool?

    init(studio: Studio, video: VideoSettings) {
        self.studio = studio
        self.video = video
        let end = video.frames - 1
        _first = State(initialValue: String(min(studio.exportRange?.lowerBound ?? 0, end)))
        _last = State(initialValue: String(min(studio.exportRange?.upperBound ?? end, end)))
    }

    static func selection(_ first: String, _ last: String, length: Int) -> ClosedRange<Int>? {
        guard let a = Int(first), let b = Int(last), a >= 0, a <= b, b < length else { return nil }
        return a...b
    }

    private var selected: ClosedRange<Int>? { Self.selection(first, last, length: video.frames) }
    private func field(_ label: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).foregroundStyle(Ink.muted)
            TextField(label, text: Binding(get: { value.wrappedValue }, set: {
                value.wrappedValue = String($0.filter { $0.isASCII && $0.isNumber }.prefix(7))
            })).textFieldStyle(.plain).font(.system(size: 14).monospacedDigit()).foregroundStyle(.white)
                .padding(9).background(Ink.inset, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityLabel(label)
            if studio.clip != nil, studio.playback.fps == Double(video.fps),
               abs(studio.playback.duration * Double(video.fps) - Double(video.frames)) < 0.01 {
                Button("Use playhead") {
                    studio.playback.pause()
                    value.wrappedValue = String(studio.playback.frameIndex)
                }.buttonStyle(.plain).foregroundStyle(Ink.mint)
                    .help("Set \(label.lowercased()) to the current preview frame")
            }
        }
    }

    private var track: some View {
        GeometryReader { area in
            let span = max(1, area.size.width - 14)
            let scale = CGFloat(max(1,video.frames - 1))
            let left = CGFloat(selected?.lowerBound ?? 0) / scale * span
            let right = CGFloat(selected?.upperBound ?? (video.frames - 1)) / scale * span
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.inset).frame(height: 6)
                Capsule().fill(Ink.mint.opacity(0.7)).frame(width: right - left + 1, height: 6).offset(x: left + 7)
                Circle().fill(Ink.mint).frame(width: 14, height: 14).offset(x: left)
                Circle().fill(Ink.mint).frame(width: 14, height: 14).offset(x: right)
            }.frame(height: 26).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let point = min(span, max(0, drag.location.x - 7))
                    if draggingFirst == nil {
                        draggingFirst = left == right ? point < left : abs(point - left) < abs(point - right)
                    }
                    let frame = min(video.frames-1, Int((point / span * scale).rounded()))
                    if draggingFirst == true {
                        first = String(min(frame,Int(last) ?? video.frames-1))
                    } else {
                        last = String(max(frame,Int(first) ?? 0))
                    }
                }.onEnded { _ in draggingFirst = nil })
        }.frame(height: 26)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Export range").font(.headline).foregroundStyle(.white)
                Spacer()
                Text("0 – \(video.frames - 1)  ·  \(video.fps) fps").foregroundStyle(Ink.muted)
            }
            HStack(spacing: 16) {
                field("First frame", $first)
                field("Last frame", $last)
            }
            track
            if let r = selected {
                HStack {
                    Text("\(r.count) \(r.count == 1 ? "frame" : "frames")  ·  Both ends included")
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Text(clockText(Double(r.count) / Double(video.fps))).monospacedDigit().foregroundStyle(Ink.mint)
                }
            } else {
                Text("Choose ordered frames from 0 to \(video.frames - 1).").foregroundStyle(Ink.warning)
            }
            Divider()
            HStack(spacing: 10) {
                Button("Full clip") { if studio.setExportRange(nil) { dismiss() } }
                    .buttonStyle(.plain).foregroundStyle(Ink.mint)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if let selected, studio.setExportRange(selected) { dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(selected == nil)
            }
        }.padding(18).frame(width: 356).font(.system(size: 12)).tint(Ink.mint)
            .background(Ink.panel).preferredColorScheme(.dark)
    }
}

struct Preview: View {
    @ObservedObject var studio: Studio
    @ObservedObject var playback: Playback
    @State private var matte = 0
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if studio.clip != nil {
                    if !playback.usesImagePlayer { StagePlayer(player: playback.player) }
                    if !playback.playing, let image = playback.alphaStill {
                        Image(nsImage:image).resizable().scaledToFit()
                            .background { matteSurface }
                            .allowsHitTesting(false)
                    } else if let image = playback.poster, playback.usesImagePlayer || (!playback.playing && playback.position == 0) {
                        Image(nsImage: image).resizable().scaledToFit().allowsHitTesting(false)
                    }
                    if playback.failed {
                        Label("Unable to play this video.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Ink.warning)
                    } else {
                        Color.clear.contentShape(Rectangle()).onTapGesture {
                            studio.window.makeFirstResponder(nil)
                            playback.togglePlay()
                        }.help("Play or pause (Space)")
                    }
                } else {
                    EmptyStage(studio: studio)
                }
            }
            .clipped()
            .overlay(Rectangle().stroke(Ink.line))
            if studio.clip != nil {
            HStack(spacing: 10) {
                HStack(spacing: 3) {
                    transport("backward.end.fill", "Previous frame (←)") { playback.step(-1) }
                    Button {
                        studio.window.makeFirstResponder(nil)
                        playback.togglePlay()
                    } label: {
                        Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                            .offset(x: playback.playing ? 0 : 1)
                            .foregroundStyle(.primary).frame(width: 26, height: 26)
                    }.help("Play or pause (Space)").accessibilityLabel(playback.playing ? "Pause" : "Play")
                    transport("forward.end.fill", "Next frame (→)") { playback.step(1) }
                }
                Text(clockText(playback.position)).fixedSize()
                Slider(value: Binding(get: { min(playback.position, max(playback.duration, 0.001)) },
                                      set: { playback.pause(); playback.seek($0) }),
                       in: 0...max(playback.duration, 0.001)).controlSize(.small).accessibilityLabel("Playhead")
                Text(clockText(playback.duration)).fixedSize().foregroundStyle(Ink.muted)
                if playback.fps > 0 {
                    Text("F " + String(playback.frameIndex))
                        .monospacedDigit().font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8).frame(minWidth: 46, minHeight: 22)
                        .background(Ink.inset, in: RoundedRectangle(cornerRadius: 5))
                        .help("Current frame, starting at zero")
                }
                transport("repeat", playback.looping ? "Stop looping" : "Loop playback") {
                    playback.looping.toggle()
                }.foregroundStyle(playback.looping ? Ink.mint : Ink.muted)
                    .background(playback.looping ? Ink.mint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                if playback.alphaMovie {
                    Button { matte = (matte + 1) % 3 } label: {
                        Image(systemName: ["checkerboard.rectangle","rectangle.fill","rectangle"][matte])
                            .foregroundStyle(Ink.mint)
                    }.disabled(playback.playing)
                        .help("Pause to switch the preview background between checkerboard, white and black")
                        .accessibilityLabel("Change alpha preview background")
                }
            }.monospacedDigit().font(.system(size: 12)).buttonStyle(.plain)
             .frame(height: 36).disabled(studio.clip == nil || playback.failed || playback.duration <= 0)
             .opacity(studio.clip == nil ? 0.55 : 1)
            }
        }
    }

    private func transport(_ icon: String, _ hint: String, action: @escaping () -> Void) -> some View {
        Button {
            studio.window.makeFirstResponder(nil)
            action()
        } label: {
            Image(systemName: icon).frame(width: 26, height: 28).contentShape(Rectangle())
        }.help(hint).accessibilityLabel(hint)
    }

    @ViewBuilder private var matteSurface: some View {
        if matte == 0 {
            Canvas { ctx,size in
                ctx.fill(Path(CGRect(origin:.zero,size:size)),with:.color(Color(white:0.16)))
                for row in 0..<Int(ceil(size.height/14)) {
                    for col in stride(from:row%2,to:Int(ceil(size.width/14)),by:2) {
                        let rect = CGRect(x:col*14,y:row*14,width:14,height:14)
                        ctx.fill(Path(rect),with:.color(Color(white:0.22)))
                    }
                }
            }.clipped()
        } else { (matte == 1 ? Color.white : Color.black) }
    }

}

struct EmptyStage: View {
    @ObservedObject var studio: Studio
    var body: some View {
        ZStack {
            Ink.base
            ProgramIdle(monitor:studio.monitor,studio:studio)
        }
    }
}
