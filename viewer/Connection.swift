import Foundation

/// One clipboard message for any MCP client. Keep creative decisions out of it.
struct Connection {
    let folder: URL?
    let instructions: String

    init(engine: URL, folder: URL?, document: URL? = nil, projectID: UUID? = nil) throws {
        let project = folder?.standardizedFileURL.resolvingSymlinksInPath()
        var directory: ObjCBool = false
        guard engine.isFileURL, FileManager.default.isExecutableFile(atPath: engine.path),
              engine.path.rangeOfCharacter(from:.controlCharacters) == nil
            else { throw CocoaError(.fileReadInvalidFileName) }
        if let project {
            guard project.isFileURL, project.path != "/", project.path.rangeOfCharacter(from:.controlCharacters) == nil,
                  FileManager.default.fileExists(atPath:project.path,isDirectory:&directory), directory.boolValue
            else { throw CocoaError(.fileReadInvalidFileName) }
        }
        self.folder = project
        var target = project
        if let document {
            guard let project, document.isFileURL, document.pathExtension.lowercased() == "ivgobo",
                  document.path.rangeOfCharacter(from: .controlCharacters) == nil,
                  document.deletingLastPathComponent().resolvingSymlinksInPath().path == project.path,
                  (try document.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            target = project.appendingPathComponent(document.lastPathComponent)
        }
        let args = ["mcp"] + (target.map { [$0.path] } ?? [])
        // Use a stable launch path only for the active local development build.
        // Installed apps and explicitly selected older builds keep their own path.
        let resolved = engine.resolvingSymlinksInPath()
        let releases = (0..<5).reduce(resolved) { url, _ in url.deletingLastPathComponent() }
        let stable = releases.deletingLastPathComponent()
            .appendingPathComponent("current/IVGobo.app/Contents/Helpers/ivgobo")
        let useStable = releases.lastPathComponent == "releases" &&
            releases.deletingLastPathComponent().lastPathComponent == ".build" &&
            stable.resolvingSymlinksInPath().path == resolved.path
        let service: [String: Any] = ["command": useStable ? stable.path : engine.path, "args": args]
        let object = ["mcpServers": ["ivgobo": service]]
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        var lines = [
            "Use IVGobo via MCP for my request. " + ProductGuide.creativeFreedom,
            "For scene work, ivgobo_environment reports live imports, versions, timing and project settings.",
            ProductGuide.metal + " See graphics in ivgobo_environment.",
            ProductGuide.editing,
            ProductGuide.lookup + " Show the matching table in my language. This lookup needs no project."
        ]
        if document != nil, let projectID {
            lines.append("Before changing files, verify the intended project.id is \(projectID.uuidString).")
        }
        if target == nil {
            lines.append("Run in my source folder or your local task workspace. If your client starts elsewhere, append that folder’s absolute path after mcp in args.")
        }
        lines.append("For production work, manage the .ivgobo file for me. Use ivgobo_project operation ensure for autosave. With multiple projects, list and open the matching one. Keep the connection for active jobs, verify completion, save the chosen result and leave it open unless I ask otherwise.")
        lines.append("For a series, ivgobo_execute and ivgobo_run support batches. For work outside IVGobo, optional ivgobo_project activity updates share one activity_id per task.")
        lines += ["", "Local MCP launch settings (stdio)", String(decoding: bytes, as: UTF8.self)]
        instructions = lines.joined(separator: "\n")
    }
}
