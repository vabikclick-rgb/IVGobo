import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ModelSelection: Identifiable {
    let id = UUID()
    let url: URL
}

extension Studio {
    static var modelType: UTType { UTType(filenameExtension: "glb") ?? .data }

    @objc func chooseModel() {
        guard canChange, flush() else { return }
        let panel = NSOpenPanel()
        panel.title = "Inspect 3D Model"
        panel.message = "Preview a self-contained GLB. You can add a copy to the project after inspection."
        panel.allowedContentTypes = [Self.modelType]
        panel.directoryURL = root
        panel.resolvesAliases = false
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.open(url) }
        }
    }

    func localModel(_ url: URL) -> Bool {
        guard let root else { return false }
        return url.deletingLastPathComponent().resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path
    }

    func addModel(_ model: GLBModel, from item: ModelSelection) throws {
        guard let root, inspection?.id == item.id, document != nil else { throw DocumentError.wrongSession }
        var name = item.url.lastPathComponent
        if localModel(item.url) {
            guard let current = try? GLBModel(url: item.url), current.data == model.data else {
                throw GLBModel.Issue("This model changed. Reopen it to check the latest version.")
            }
        } else {
            let base = item.url.deletingPathExtension().lastPathComponent
            var index = 1
            while FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) {
                index += 1
                name = "\(base)-\(index).glb"
            }
            try model.copy(into: root, name: name)
        }
        document?.model = name
        includeModel = false
        changed()
        inspection = nil
        if flush() { status = "Model ready. \(name)" }
    }
}

struct ModelInspector: View {
    @ObservedObject var studio: Studio
    let selection: ModelSelection
    @State private var model: GLBModel?
    @State private var loaded = false
    @State private var issue = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "cube").font(.system(size: 19)).foregroundStyle(Ink.mint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Model inspector").font(.system(size: 11)).foregroundStyle(Ink.muted)
                    Text(selection.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if let model {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(model.data.count), countStyle: .file))
                        .font(.caption).foregroundStyle(Ink.muted)
                }
                Button("Close") { studio.inspection = nil }.keyboardShortcut(.cancelAction).buttonStyle(ToolButton())
                if studio.root != nil {
                    Button(studio.localModel(selection.url) ? "Use in project" : "Add to project") {
                        guard let model else { return }
                        do { try studio.addModel(model, from: selection) }
                        catch { issue = String(describing: error) }
                    }.buttonStyle(ToolButton(primary: true)).disabled(!loaded)
                     .help("Keep the original file and select the project copy for chat or rendering")
                }
            }.frame(height: 64).padding(.horizontal, 20).background(Ink.panel)
            Divider()
            if !issue.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.warning).font(.title)
                    Text(issue).multilineTextAlignment(.center).textSelection(.enabled)
                }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let model {
                ModelViewport(engine: studio.engine, model: model) { reason in
                    if let reason { issue = reason } else { loaded = true }
                }
            } else {
                ProgressView("Reading model…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: min(1000, max(730, studio.window.contentLayoutRect.width - 50)),
               height: min(676, max(460, studio.window.contentLayoutRect.height - 62)))
        .background(Ink.base).preferredColorScheme(.dark)
        .task(id: selection.id) {
            let url = selection.url
            do {
                let file = try await Task.detached(priority: .userInitiated) { try GLBModel(url: url) }.value
                if !Task.isCancelled { model = file }
            } catch { issue = (error as? GLBModel.Issue)?.description ?? "Could not read this model." }
        }
    }
}

struct ModelViewport: NSViewRepresentable {
    let engine: URL
    let model: GLBModel
    let result: (String?) -> Void

    @MainActor
    final class Bridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let result: (String?) -> Void
        init(_ result: @escaping (String?) -> Void) { self.result = result }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let text = message.body as? String else { return }
            result(text == "ready" ? nil : String(text.prefix(320)))
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            result("The 3D preview stopped. Close and reopen this file.")
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url?.absoluteString
            decisionHandler(url == "ivgobo://inspector/" || url == "about:blank" ? .allow : .cancel)
        }
    }

    func makeCoordinator() -> Bridge { Bridge(result) }

    @MainActor
    func makePreview(_ bridge: Bridge) throws -> WKWebView {
        let catalog = try ModuleCatalog(engine: engine)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(ModuleServer(catalog: catalog), forURLScheme: "ivmodule")
        config.setURLSchemeHandler(ModelServer(preview: model.data), forURLScheme: "ivasset")
        config.userContentController.add(bridge, name: "inspector")
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = bridge
        let resources = engine.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        var html = try String(contentsOf: resources.appendingPathComponent("Resources/Inspector.html"), encoding: .utf8)
        // The pinned Basis worker builds JS bindings dynamically. Blob workers
        // inherit the document policy. Keep this exception local to Basis previews.
        if model.usesBasis {
            html = html.replacingOccurrences(of:"'wasm-unsafe-eval'",with:"'unsafe-eval'")
        }
        let source = try html.replacingOccurrences(of: "<!-- import map -->", with: catalog.mapTag)
        web.loadHTMLString(source, baseURL: URL(string: "ivgobo://inspector/"))
        return web
    }

    func makeNSView(context: Context) -> WKWebView {
        do { return try makePreview(context.coordinator) }
        catch {
            DispatchQueue.main.async { result("Cannot load the inspector. Check the installed modules.") }
            return WKWebView()
        }
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    static func dismantleNSView(_ web: WKWebView, coordinator: Bridge) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "inspector")
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }
}
