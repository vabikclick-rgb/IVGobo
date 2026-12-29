import WebKit
import CryptoKit

/// Expose GLB bytes only. The preview has a single in-memory file and no directory.
@MainActor
final class ModelServer: NSObject, WKURLSchemeHandler {
    private(set) var lastIssue: String?
    private(set) var readCount=0, byteCount=0
    private(set) var seconds=0.0
    private let directory: URL?
    private let preview: Data?
    // One server per WebScene. Retain at most one full model budget across
    // the scene. Never evict a revision and silently switch to newer bytes.
    private enum Revision {
        case snapshot(Data)
        case digest(SHA256.Digest)
    }
    private var revisions: [String: Revision] = [:]
    private(set) var digests = [String:String]()
    func verify(_ expected: [String:String]) -> Bool {
        guard let directory, expected.count <= 512 else { return false }
        for (name,hash) in expected {
            guard GLBModel.validName(name) else { return false }
            if digests[name] == nil {
                do { _ = try projectData(name,in:directory) } catch { return false }
            }
            if digests[name] != hash { return false }
        }
        return true
    }
    private var remaining = GLBModel.limit
    init(directory: URL) { self.directory = directory; preview = nil }
    init(preview: Data) { self.preview = preview; directory = nil }

    private func projectData(_ name: String, in directory: URL) throws -> Data {
        let revision = revisions[name]
        if case let .snapshot(data)? = revision { return data }
        guard revision != nil || revisions.count < 512 else {
            throw GLBModel.Issue("Over 512 GLB names in one render.")
        }
        let data = try GLBModel(url: directory.appendingPathComponent(name)).data
        if case let .digest(expected)? = revision {
            guard SHA256.hash(data: data) == expected else {
                throw GLBModel.Issue("GLB changed during rendering: " + name)
            }
        } else if data.count <= remaining {
            revisions[name] = .snapshot(data)
            remaining -= data.count
        } else {
            revisions[name] = .digest(SHA256.hash(data: data))
        }
        if revision == nil { digests[name] = ModuleCatalog.digest(data) }
        return data
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, task.request.httpMethod == "GET",
              url.host == "project", url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, url.path().hasPrefix("/"),
              let name = String(url.path().dropFirst()).removingPercentEncoding,
              GLBModel.validName(name) else {
            lastIssue = "Expected a plain GLB filename under ivasset://project/."
            task.didFailWithError(URLError(.badURL))
            return
        }
        do {
            let start=ProcessInfo.processInfo.systemUptime
            let bytes: Data
            if let directory {
                bytes = try projectData(name, in: directory)
            } else if let preview, name == "model.glb" {
                bytes = preview
            } else { throw URLError(.fileDoesNotExist) }
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                 headerFields: ["Access-Control-Allow-Origin":"*",
                                                                "Content-Type":"model/gltf-binary",
                                                                "Content-Length":String(bytes.count),
                                                                "Cache-Control":"no-store"]) else {
                throw URLError(.badServerResponse)
            }
            seconds+=ProcessInfo.processInfo.systemUptime-start
            byteCount+=bytes.count
            readCount+=1
            task.didReceive(response)
            task.didReceive(bytes)
            task.didFinish()
        } catch {
            lastIssue = (error as? GLBModel.Issue)?.description ?? "The requested GLB is unavailable."
            task.didFailWithError(URLError(.resourceUnavailable))
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
