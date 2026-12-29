#if (IVGOBO_SPARKLE_LAB && IVGOBO_UPDATE_LAB) || IVGOBO_SPARKLE
import AppKit
import SwiftUI

/// Nonmodal. The driver owns the update transaction, this panel owns only
/// the two choices still available for the current presentation.
@MainActor
final class UpdatePanel: NSObject, NSWindowDelegate {
    private enum Phase { case offer, transfer, message }
    private struct Display {
        var phase: Phase = .message
        var title = ""
        var detail = ""
        var size = ""
        var primary = ""
        var secondary = ""
        var fraction: Double?
    }
    private final class Model: ObservableObject {
        @Published var display = Display()
        @Published var visible = false
    }
    private let model = Model()
    private let panel = NSPanel(contentRect: NSRect(x:0,y:0,width:408,height:192),
                                styleMask:[.titled,.closable,.fullSizeContentView],
                                backing:.buffered, defer:false)
    private var confirm: (() -> Void)?
    private var dismiss: (() -> Void)?
    private var hasPosition = false

    override init() {
        super.init()
        panel.title = "IVGobo Update"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.appearance = NSAppearance(named:.darkAqua)
        panel.backgroundColor = NSColor(white:0.103,alpha:1)
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.delegate = self
        let host = NSHostingView(rootView: Contents(model:model,
            accept:{ [weak self] in self?.choose(true) },
            decline:{ [weak self] in self?.choose(false) }))
        if #available(macOS 13, *) { host.sizingOptions = [] }
        panel.contentView = host
    }

    func permission(_ reply:@escaping (Bool)->Void) {
        show(Display(phase:.offer,title:"Check for updates automatically?",
            detail:"IVGobo can check GitHub once a day. You decide when to download and restart.",
            primary:"Check Automatically",secondary:"Not Now"),
            confirm:{reply(true)},dismiss:{reply(false)})
    }

    func offer(version:String, size:UInt64, busy:Bool, install:@escaping ()->Void, later:@escaping ()->Void) {
        let bytes = size == 0 ? "" : ByteCountFormatter.string(fromByteCount:Int64(clamping:size),countStyle:.file)
        let detail = busy
            ? "IVGobo will wait for current work to finish, then save your project and restart."
            : "IVGobo will save your project and reopen it after the update."
        show(Display(phase:.offer, title:"IVGobo \(version) is available",detail:detail,size:bytes,
                     primary:busy ? "Update When Idle" : "Update & Restart",secondary:"Later"),
             confirm:install, dismiss:later)
    }

    func progress(title:String, detail:String, fraction:Double?, cancel:(()->Void)?) {
        let amount = fraction.flatMap { $0.isFinite ? min(1,max(0,$0)) : nil }
        show(Display(phase:.transfer,title:title,detail:detail,
                     secondary:cancel == nil ? "" : "Cancel Update",fraction:amount),
             confirm:nil, dismiss:cancel)
    }

    func message(title:String, detail:String) {
        show(Display(phase:.message,title:title,detail:detail,primary:"OK"),
             confirm:{}, dismiss:{})
    }

    func hide() {
        confirm = nil
        dismiss = nil
        model.visible = false
        panel.orderOut(nil)
    }

    private func show(_ next:Display, confirm:(()->Void)?, dismiss:(()->Void)?) {
        self.confirm = confirm
        self.dismiss = dismiss
        model.display = next
        panel.standardWindowButton(.closeButton)?.isEnabled = dismiss != nil
        if !hasPosition { panel.center(); hasPosition = true }
        if !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
        model.visible = panel.occlusionState.contains(.visible)
    }

    private func choose(_ primary:Bool) {
        guard let action = primary ? confirm : dismiss else { return }
        // A reply may synchronously replace this view with the next phase.
        hide()
        action()
    }

    func windowShouldClose(_ sender:NSWindow) -> Bool {
        choose(false)
        return false
    }

    func windowDidChangeOcclusionState(_ notification:Notification) {
        model.visible = panel.isVisible && panel.occlusionState.contains(.visible)
    }

    private struct Contents: View {
        @ObservedObject var model: Model
        let accept: () -> Void
        let decline: () -> Void
        @Environment(\.accessibilityReduceMotion) private var reduced

        var body: some View {
            let d = model.display
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:6) {
                    Iris().frame(width:18,height:18).accessibilityHidden(true)
                    Text("IVGobo").font(.system(size:12,weight:.semibold))
                    Text("Software Update").foregroundStyle(Ink.muted)
                    Spacer()
                    if !d.size.isEmpty { Text(d.size).monospacedDigit().foregroundStyle(Ink.muted) }
                }
                .font(.system(size:11)).padding(.leading,78).padding(.trailing,19).frame(height:36)
                .background(Ink.base)
                Ink.edge.frame(height:1)
                VStack(alignment:.leading,spacing:7) {
                    HStack(alignment:.firstTextBaseline) {
                        Text(d.title).font(.system(size:17,weight:.semibold)).lineLimit(1)
                            .truncationMode(.middle).help(d.title)
                        Spacer(minLength:6)
                        if let fraction = d.fraction {
                            Text("\(Int(fraction * 100))%")
                                .font(.system(size:14,weight:.medium,design:.monospaced))
                                .foregroundStyle(Ink.mint)
                        }
                    }
                    Text(d.detail).font(.system(size:12)).foregroundStyle(Ink.muted)
                        .lineSpacing(2).lineLimit(d.phase == .message ? 3 : 2)
                        .fixedSize(horizontal:false,vertical:true).help(d.detail)
                    if d.phase == .transfer { meter(d.fraction) }
                    Spacer(minLength:0)
                    HStack(spacing:9) {
                        Spacer()
                        if !d.secondary.isEmpty {
                            Button(d.secondary,action:decline).keyboardShortcut(.cancelAction)
                                .buttonStyle(ToolButton())
                        }
                        if !d.primary.isEmpty {
                            Button(d.primary,action:accept).buttonStyle(ToolButton(primary:true))
                        }
                    }
                }
                .padding(.horizontal,20).padding(.vertical,15)
            }
            .frame(width:408,height:192).background(Ink.panel)
            .foregroundStyle(Color.white.opacity(0.93)).preferredColorScheme(.dark).ignoresSafeArea(.container,edges:.top)
        }

        @ViewBuilder private func meter(_ amount:Double?) -> some View {
            if let amount {
                GeometryReader { geometry in
                    Capsule().fill(Ink.inset)
                        .overlay(alignment:.leading) {
                            Capsule().fill(LinearGradient(colors:[Ink.active,Ink.mint],
                                                         startPoint:.leading,endPoint:.trailing))
                                .frame(width:geometry.size.width * amount)
                                .animation(reduced || !model.visible ? nil : .easeOut(duration:0.16),value:amount)
                        }
                }
                .frame(height:5).padding(.top,4)
                .accessibilityElement().accessibilityLabel("Progress")
                .accessibilityValue("\(Int(amount * 100)) percent")
            } else if model.visible && !reduced {
                ProgressView().progressViewStyle(.linear).tint(Ink.mint)
            } else {
                // A quiet waiting state without inventing a percentage.
                Capsule().fill(Ink.inset).frame(height:5).padding(.top,4)
                    .accessibilityLabel("Progress unavailable")
            }
        }
    }
}
#endif
