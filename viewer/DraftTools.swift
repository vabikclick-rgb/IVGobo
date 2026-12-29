import Foundation
import Darwin

/// Run the same operations used by MCP on a private, disposable copy of exactly the
/// source allowed for this message. Model-supplied filenames never enter these calls.
actor DraftTools {
    let engine: URL
    let project: URL

    private let model: (String, Data)?

    init(engine: URL, project: URL, model: (String, Data)? = nil) {
        self.model = model
        self.engine = engine
        self.project = project
    }

    private func workingCopy() throws -> URL {
        try Task.checkCancellation()
        let folder = project.appendingPathComponent(".ivgobo-check-" + UUID().uuidString, isDirectory: true)
        guard Darwin.mkdir(folder.path, 0o700) == 0 else { throw ChatIssue.preview }
        return folder
    }

    func edit(_ source: SceneOffer, using patch: Patch) throws -> SceneOffer {
        guard !patch.before.isEmpty, patch.before != patch.after,
              !patch.before.utf8.contains(0), !patch.after.utf8.contains(0),
              patch.before.utf8.count + patch.after.utf8.count < 2_097_152 else { throw ChatIssue.patch }
        let folder = try workingCopy()
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let tools = try ProjectTools(engine: engine, document: nil, directory: folder)
            _ = try tools.call("ivgobo_create", ["file": "input.html", "html": source.html])
            _ = try tools.call("ivgobo_patch", ["file": "input.html", "to": "edit.html",
                                                "before": patch.before, "after": patch.after])
            let fd = Darwin.open(folder.appendingPathComponent("edit.html").path,
                                 O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw ChatIssue.patch }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_size > 0, info.st_size <= 2_097_152,
                  let data = try handle.read(upToCount: Int(info.st_size)), data.count == info.st_size,
                  let html = String(data: data, encoding: .utf8) else { throw ChatIssue.patch }
            return SceneOffer(html: html, settings: source.settings, svg:source.svg)
        } catch { throw ChatIssue.patch }
    }

    func inspect(_ scene: SceneOffer, area: FrameRequest) async throws -> String {
        let v = scene.settings
        _ = try area.receipt(for: v, draft: false)
        let folder = try workingCopy()
        defer { try? FileManager.default.removeItem(at: folder) }
        if let (name, bytes) = model {
            guard GLBModel.validName(name) else { throw ChatIssue.preview }
            try bytes.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
        }
        let tools = try ProjectTools(engine: engine, document: nil, directory: folder)
        defer { tools.shutdown() }
        do {
            let file = "scene." + scene.fileExtension
            _ = try tools.call("ivgobo_create", ["file": file, "html": scene.html])
            try Task.checkCancellation()
            let params: JSON = ["file": file, "width": v.width, "height": v.height, "fps": v.fps, "frame": area.frame]
            let started = try tools.call("ivgobo_render", params)
            guard let id = state(started)?["job"] as? String else { throw ChatIssue.preview }
            var query: JSON = ["job": id, "image": true]
            if area.width > 0 {
                query["x"] = area.x
                query["y"] = area.y
                query["width"] = area.width
                query["height"] = area.height
            }
            let deadline = ContinuousClock.now + .seconds(90)
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(70))
                let result = try tools.call("ivgobo_status", query)
                let status = state(result)?["state"] as? String
                if status == "running" { continue }
                guard status == "done", let blocks = result["content"] as? [JSON],
                      let image = blocks.first(where: { $0["type"] as? String == "image" }),
                      let data = image["data"] as? String else { throw ChatIssue.preview }
                return data
            }
            throw ChatIssue.preview
        } catch is CancellationError { throw CancellationError() }
        catch { throw ChatIssue.preview }
    }

    private func state(_ result: JSON) -> JSON? {
        guard let blocks = result["content"] as? [JSON], let text = blocks.first?["text"] as? String else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON
    }
}
