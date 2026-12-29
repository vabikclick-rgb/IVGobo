import AppKit
import SwiftUI

enum ProductLinks {
    private static func link(_ base:String, _ content:String) -> URL {
        var parts = URLComponents(string:base)!
        parts.queryItems = [
            URLQueryItem(name:"utm_source",value:"ivgobo"),
            URLQueryItem(name:"utm_medium",value:"desktop_app"),
            URLQueryItem(name:"utm_campaign",value:"ivgobo_referral"),
            URLQueryItem(name:"utm_content",value:content)
        ]
        return parts.url!
    }

    static let agency = link("https://ivvideo.com/", "about_agency")
    static let github = link("https://github.com/vabikclick-rgb", "about_github")
    static let editor = link("https://iveditor.ivvideo.com/", "about_iveditor")
    static let download = link("https://iveditor.ivvideo.com/en/download/", "video_editor_download")
}

@MainActor
final class AboutPanel: ProductPanel {
    init() { super.init("About IVGobo", AboutView()) }
}

@MainActor
class ProductPanel: NSPanel {
    init<Content:View>(_ heading:String, _ content:Content) {
        let view = NSHostingView(rootView:content)
        if #available(macOS 13.3, *) { view.safeAreaRegions = [] }
        super.init(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                   styleMask: [.titled, .closable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = heading
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        appearance = NSAppearance(named: .darkAqua)
        contentView = view
        center()
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

private struct AboutView: View {
    private let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "Development"
    private let accent = Color(red:0.45, green:0.83, blue:0.98)

    private var backdrop: some View {
        ZStack {
            Color(red:0.063, green:0.075, blue:0.102)
            RadialGradient(colors:[accent.opacity(0.20), .clear], center:.init(x:0.5,y:0.18),
                           startRadius:0, endRadius:206)
            Canvas { context, size in
                for i in 0..<16 {
                    let y = CGFloat(i) * 4
                    var path = Path()
                    path.move(to: CGPoint(x:0,y:48+y))
                    path.addCurve(to: CGPoint(x:size.width,y:115-y),
                                  control1:CGPoint(x:115,y:190-y),
                                  control2:CGPoint(x:size.width-95,y:-30+y))
                    context.stroke(path, with:.linearGradient(Gradient(colors:[
                        Color.mint.opacity(0.22), .clear, Color.indigo.opacity(0.34)]),
                        startPoint:.zero, endPoint:CGPoint(x:size.width,y:0)), lineWidth:0.7)
                }
            }.accessibilityHidden(true)
        }
    }

    private func site(_ title:String, _ detail:String, icon:String, url:URL) -> some View {
        Link(destination:url) {
            HStack(spacing:12) {
                Image(systemName:icon).font(.system(size:16,weight:.medium))
                    .foregroundStyle(accent).frame(width:32,height:32)
                    .background(accent.opacity(0.09),in:RoundedRectangle(cornerRadius:8))
                VStack(alignment:.leading,spacing:3) {
                    Text(title).font(.system(size:13,weight:.semibold))
                    Text(detail).font(.system(size:11.5)).foregroundStyle(.white.opacity(0.7))
                }
                Spacer(minLength:4)
                Image(systemName:"arrow.up.right").font(.system(size:11)).foregroundStyle(accent)
            }.padding(.horizontal,14).frame(height:57).contentShape(Rectangle())
        }.buttonStyle(.plain).help(url.absoluteString)
    }

    var body: some View {
        VStack(spacing:0) {
            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:104,height:104)
                .accessibilityHidden(true)
            Text("IVGobo").font(.system(size:30, weight:.bold, design:.rounded))
            Text("Version " + version).font(.system(size:12,weight:.medium)).foregroundStyle(accent)
                .padding(.top,3)
            Text("Developed by Uladzimir Vabishchevich")
                .font(.system(size:13)).foregroundStyle(.white.opacity(0.86)).padding(.vertical,17)
            VStack(spacing:0) {
                site("ivvideo.com", "Impactful Visuals · Video production agency",
                     icon:"globe", url:ProductLinks.agency)
                Divider().padding(.leading,58)
                site("IVEDITOR", "Video editor for Mac and Windows",
                     icon:"film", url:ProductLinks.editor)
                Divider().padding(.leading,58)
                site("GitHub", "Developer profile and public repositories",
                     icon:"chevron.left.forwardslash.chevron.right", url:ProductLinks.github)
            }
            .background(.white.opacity(0.05),in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).stroke(.white.opacity(0.09)).allowsHitTesting(false))
            Button("IVGobo Community License 1.0") {
                if let file = Bundle.main.url(forResource:"LICENSE",withExtension:nil) {
                    NSWorkspace.shared.open([file],withApplicationAt:URL(fileURLWithPath:"/System/Applications/TextEdit.app"),
                                            configuration:NSWorkspace.OpenConfiguration())
                }
            }.buttonStyle(.plain).font(.system(size:11)).foregroundStyle(accent).padding(.top,17)
        }
        .padding(.horizontal,26).padding(.top,22).padding(.bottom,20)
        .frame(width:404).foregroundStyle(.white).background(backdrop)
        .environment(\.colorScheme,.dark).ignoresSafeArea()
    }
}
