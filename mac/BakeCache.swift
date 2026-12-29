import Foundation
import WebKit

/// Each stream has a fixed recipe. A hit is decided for the complete requested
/// range before invoking any simulation, never separately on a later frame.
@MainActor
final class BakeCache: NSObject, WKScriptMessageHandlerWithReply, WKURLSchemeHandler {
    private final class Track {
        let recipe, kind: String
        let layerBytes: Int
        let still, independent: Bool
        var stream: BakeStream?
        var pending = false
        var reason: String?
        var last = -1
        var computed = 0
        init(recipe: String, kind: String, layerBytes: Int, still: Bool, independent: Bool) {
            self.recipe = recipe
            self.kind = kind
            self.layerBytes = layerBytes
            self.still = still
            self.independent = independent
        }
        var sampleIndex: Int { still ? 0 : last }
    }

    private let project: URL?
    private let staging: URL
    private let count: Int
    private let runtime, simulationRuntime: String
    private let mode: String
    private let source: String
    private var folder: BakeFolder?
    private var tracks = [String: Track]()
    private var environments = [Bool:String]()
    var verifyModels: ([String:String]) -> Bool = { $0.isEmpty }
    private var downloads = [String:(track: Track, data: Data)]()
    private var uploads = [String:Track]()
    var seekStart = 0
    private(set) var needsReplay = false
    var index: Int? {
        didSet {
            downloads.removeAll()
            uploads.removeAll()
        }
    }

    init(project: URL?, staging: URL, count: Int, catalog: ModuleCatalog, width: Int, height: Int, fps: Int, source: String, inputKey:String = "") {
        self.staging = staging
        self.project = project
        self.count = count
        self.source = ModuleCatalog.digest(Data(source.utf8))
        mode = ProcessInfo.processInfo.environment["IVGOBO_BAKE"] ?? "auto"
        let kit = Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        var base = ["bake-3", catalog.revision, kit, ProcessInfo.processInfo.operatingSystemVersionString]
        if !inputKey.isEmpty { base.append(inputKey) }
        // Preserve the exact 0.13 key unless the scene opts in to reuse across resolutions.
        runtime = (base + ["\(width)x\(height)@\(fps)"]).joined(separator: "|")
        simulationRuntime = (base + ["independent@\(fps)"]).joined(separator: "|")
    }

    private func context(_ project: URL, independent: Bool) throws -> String {
        if let cached = environments[independent] { return cached }
        let key = try batchHash(["runtime":independent ? simulationRuntime : runtime])
        environments[independent] = key
        return key
    }

    private func begin(_ name: String, _ track: Track, _ shared: Bool, _ frame: Int) throws -> Track {
        guard tracks.count < 64 else { throw Failure("Too many bake tracks (64 per job)") }
        tracks[name] = track
        guard mode != "off" else { track.reason = "disabled"; return track }
        guard let project else { track.reason = "standalone"; return track }
        guard frame == seekStart || track.still else { track.reason = "starts after frame zero"; return track }
        do {
            if folder == nil { folder = try BakeFolder(project, staging: staging) }
            guard let folder else { throw Failure("Cannot open bake folder") }
            let key = try batchHash(["context":context(project, independent:track.independent),
                                     "source":shared ? "" : source, "name":name,
                                     "kind":track.kind, "recipe":track.recipe])
            track.stream = try BakeStream(folder: folder, key: key, frames: track.still ? 1 : count,
                                          refresh: mode == "refresh", first: track.still ? 0 : seekStart, verifyModels:verifyModels)
        } catch {
            // Storage is optional. The scene can still render normally.
            track.reason = String(describing: error)
        }
        return track
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        do {
            guard message.frameInfo.isMainFrame, let index, let args = message.body as? JSON,
                  integer(args["index"]) == index, let name = args["id"] as? String,
                  (1...96).contains(name.utf8.count), name.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw Failure("Invalid bake name or frame. Await the bake inside detail.waitUntil.") }

            if let payload = args["save"] as? String {
                guard let track = tracks[name], track.kind == "data", track.last == index, track.pending else {
                    throw Failure("No matching bake request")
                }
                track.pending = false
                track.stream?.append(Data(payload.utf8), at: index)
                replyHandler(true, nil)
                return
            }

            guard let kind = args["kind"] as? String, ["data","layer","buffer"].contains(kind),
                  let signature = args["recipe"] as? String, signature.utf8.count <= 2 << 20,
                  let shared = args["shared"] as? Bool, let still = args["still"] as? Bool,
                  let independent = args["independent"] as? Bool,
                  kind == "layer" ? !independent : !still else { throw Failure("Invalid bake descriptor") }
            var layerBytes = 0
            if kind == "layer" {
                guard let w = integer(args["w"]), let h = integer(args["h"]),
                      (1...8192).contains(w), (1...8192).contains(h), w*h <= 16_777_216
                else { throw Failure("Invalid bake layer size") }
                layerBytes = w*h*4
            }
            let recipe = ModuleCatalog.digest(Data((shared ? "shared:" : "local:").utf8) + Data(signature.utf8))
            let track = try tracks[name] ?? begin(name, Track(recipe:recipe, kind:kind, layerBytes:layerBytes,
                                                               still:still, independent:independent), shared, index)
            guard track.kind == kind, track.recipe == recipe, track.last < index, !track.pending,
                  track.layerBytes == layerBytes, track.independent == independent, track.still == still,
                  !still || track.last == -1
            else { throw Failure("Use a stable producer and inputs once per frame for bake '\(name)'") }
            track.last = index
            // Never invoke a stateful producer for the first time at a nonzero
            // frame. Even if JavaScript catches the rejection, retry from zero.
            if seekStart > 0 && !still && track.stream == nil {
                needsReplay = true
                throw Failure("Replay required for this track")
            }
            if let data = try track.stream?.sample(at: track.sampleIndex) {
                if kind != "data" {
                    let ticket = "ivbake://local/" + UUID().uuidString
                    downloads[ticket] = (track,data)
                    replyHandler(["download":ticket], nil)
                } else {
                    replyHandler(["hit": String(decoding:data, as:UTF8.self)], nil)
                }
            } else {
                track.computed += 1
                track.pending = track.stream != nil && track.stream?.issue == nil
                if kind != "data", track.pending {
                    let ticket = "ivbake://local/" + UUID().uuidString
                    uploads[ticket] = track
                    replyHandler(["upload":ticket], nil)
                } else {
                    replyHandler(["save": track.pending], nil)
                }
            }
        } catch { replyHandler(nil, String(describing: error)) }
    }

    // Single-use URLs live only during this frame. There is no mapping from
    // a request path to a local file and no access to any other job.
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let request = task.request
        guard let url = request.url, index != nil,
              let response = HTTPURLResponse(url:url, statusCode:200, httpVersion:"HTTP/1.1",
                  headerFields:["Access-Control-Allow-Origin":"*", "Cache-Control":"no-store",
                                "Content-Type":"application/octet-stream"])
        else { task.didFailWithError(URLError(.badURL)); return }
        do {
            let payload: Data
            if request.httpMethod == "GET", let blob = downloads.removeValue(forKey:url.absoluteString) {
                if blob.track.kind == "buffer" {
                    let length = BakeStream.number(blob.data.prefix(4))
                    guard blob.data.count >= 4, length <= Self.maxBuffer,
                          length > 0 || blob.data.count == 4 else { throw Failure("Invalid baked buffer size") }
                    payload = length == 0 ? Data() : try BakedPixels.unpack(Data(blob.data.dropFirst(4)), length:length)
                } else {
                    payload = try BakedPixels.unpack(blob.data, length:blob.track.layerBytes)
                }
            } else if request.httpMethod == "POST", let track = uploads.removeValue(forKey:url.absoluteString) {
                track.pending = false
                if track.kind == "buffer", let bytes = request.httpBody, bytes.count >= 4,
                   bytes.count <= Self.maxBuffer + 4, BakeStream.number(bytes.prefix(4)) == bytes.count - 4 {
                    // The length prefix also distinguishes a valid empty sample from a dropped body.
                    var record = Data(bytes.prefix(4))
                    if bytes.count > 4 { record.append(BakedPixels.pack(Data(bytes.dropFirst(4)))) }
                    track.stream?.append(record, at:track.sampleIndex)
                } else if track.kind == "layer", let bytes = request.httpBody, bytes.count == track.layerBytes {
                    track.stream?.append(BakedPixels.pack(bytes), at:track.sampleIndex)
                } else {
                    track.reason = track.kind == "buffer" ? "Buffer transfer unavailable or over 64 MiB" : "Binary layer transfer unavailable"
                    track.stream?.discard()
                    track.stream = nil
                }
                payload = Data([1])
            } else { throw URLError(.resourceUnavailable) }
            task.didReceive(response)
            task.didReceive(payload)
            task.didFinish()
        } catch { task.didFailWithError(error) }
    }

    static let maxBuffer = 64 << 20

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    func finish(models:[String:String]) -> JSON {
        var info = JSON()
        for (name, track) in tracks {
            let stream = track.stream
            stream?.finish(models:models)
            var item: JSON = ["kind":track.kind, "hits":stream?.hits ?? 0, "computed":track.computed,
                              "saved":stream?.published == true ? stream?.written ?? 0 : 0,
                              "bytes":stream?.bytes ?? 0]
            item["note"] = track.reason ?? stream?.issue
            if track.still { item["still"] = true }
            if track.independent { item["resolutionIndependent"] = true }
            info[name] = item
        }
        return info
    }
}
