import WebKit

@MainActor
final class ModuleServer: NSObject, WKURLSchemeHandler {
    let catalog: ModuleCatalog
    private(set) var loaded = [String: String]()
    init(catalog: ModuleCatalog) { self.catalog = catalog }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let bytes = catalog.scripts[url.absoluteString],
              let name = catalog.owners[url.absoluteString], let version = catalog.versions[name],
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type":url.pathExtension == "wasm" ? "application/wasm" : "text/javascript; charset=utf-8",
                                 "Content-Length":String(bytes.count),
                                 "Access-Control-Allow-Origin":"*", "Cache-Control":"no-store"]) else {
            task.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        task.didReceive(response)
        task.didReceive(bytes)
        loaded[name] = version
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
