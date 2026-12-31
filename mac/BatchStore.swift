import Foundation
import CryptoKit
import Darwin

func batchDigest(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

func batchHash(_ object: JSON) throws -> String {
    batchDigest(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
}

func batchID(_ raw: Any?) throws -> String {
    guard let id = raw as? String, (1...64).contains(id.utf8.count),
          id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                              (97...122).contains($0) || $0 == 95 || $0 == 45 })
    else { throw Failure("Use 1–64 letters (ASCII), digits, underscores or hyphens for IDs") }
    return id
}

// Retain the directory descriptor for the lifetime of a writer. Atomic rename lets
// other clients inspect the last completed checkpoint without taking the lock.
final class BatchStore {
    private let fd: Int32
    private let name: String
    private let limit = 12 << 20
    let identity: String

    private let context: JSON
    private let owner: String?

    private static func context(_ tools: ProjectTools, _ version: String) throws -> JSON {
        let project = try tools.metadata()
        var s = stat()
        guard stat(tools.directory.path, &s) == 0 else { throw Failure("Project folder unavailable") }
        let resource = tools.engine.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/BuildID.txt")
        let build = (try? String(contentsOf: resource, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ["path": tools.directory.path, "device": s.st_dev, "inode": s.st_ino,
                "project": project?["id"] ?? tools.planned?.file.id.uuidString ?? "",
                "document": project?["file"] ?? tools.planned?.url.lastPathComponent ?? "",
                "version": version, "build": build ?? "", "journal": 2]
    }

    static func identity(_ tools: ProjectTools, _ version: String) throws -> String {
        try batchHash(context(tools, version))
    }

    init(tools: ProjectTools, version: String, id: String, create: Bool) throws {
        let fields = try Self.context(tools, version)
        context = fields
        identity = try batchHash(fields)
        if let binding = tools.binding {
            owner = try batchHash(["project": binding.id.uuidString, "document": binding.url.lastPathComponent])
        } else { owner = nil }
        name = try batchID(id) + ".json"
        let root = tools.directory.appendingPathComponent(".ivgobo-runs").path
        if create && mkdir(root, 0o700) != 0 && errno != EEXIST {
            throw Failure("Cannot create the project run directory")
        }
        let handle = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard handle >= 0 else { throw Failure("Run directory missing or invalid") }
        fd = handle
    }
    deinit { close(fd) }

    #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
    private var holdsWriter = false

    private var marker: URL { marker(for:identity) }

    private func marker(for identity:String) -> URL {
        let id = String(name.dropLast(5))
        let key = batchDigest(Data((identity + "/" + id).utf8))
        #if IVGOBO_SPARKLE
        return UpdateLease.directory.appendingPathComponent("batch-" + key)
        #else
        return URL(fileURLWithPath:ProcessInfo.processInfo.environment["IVGOBO_UPDATE_LAB_ROOT"]!)
            .appendingPathComponent("batch-" + key)
        #endif
    }

    func markBatch() throws {
        try Data().write(to:marker, options:.atomic)
    }

    func clearMarker() {
        // Never recursively remove a directory, even if the marker was replaced.
        _ = unlink(marker.path)
    }

    func reconcileMarker(retiring prior:String? = nil) {
        // A crash can leave the marker after a successful terminal checkpoint.
        // Re-read the exact project/build journal under its writer lock before
        // removing anything. Never trust a stale snapshot or history listing.
        let temporary = !holdsWriter
        if temporary && (try? acquire()) == nil { return }
        defer { if temporary { release() } }
        guard let doc = try? load(name, allowHistory:prior != nil),
              let saved = doc["identity"] as? String, saved == (prior ?? identity),
              saved == identity || (holdsWriter && matchesFormerBuild(doc)),
              let state = doc["state"] as? String, ["done","cancelled","failed"].contains(state),
              doc["current"] == nil, let rows = doc["rows"] as? [JSON],
              let request = doc["request"] as? JSON, let steps = request["steps"] as? [JSON],
              !rows.isEmpty, rows.count == steps.count else { return }
        for (row,step) in zip(rows,steps) {
            guard let id = row["id"] as? String, id == step["id"] as? String,
                  let tool = row["name"] as? String, tool == step["name"] as? String,
                  row["publication_id"] == nil, let status = row["state"] as? String,
                  ["done","cancelled","failed","skipped"].contains(status),
                  state != "done" || status == "done" else { return }
        }
        _ = unlink(marker(for:saved).path)
    }
    #endif

    func acquire() throws {
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Another batch owns this project") }
        #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
        holdsWriter = true
        #endif
    }
    func release() {
        #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
        holdsWriter = false
        #endif
        _ = flock(fd, LOCK_UN)
    }

    // Legacy checkpoints contain only the full identity digest. A folder move
    // destroys the evidence of ownership, so only try known releases in place.
    private lazy var legacyIdentities: Set<String> = {
        var fields = context
        fields.removeValue(forKey: "build")
        fields.removeValue(forKey: "journal")
        let releases = (28...35).map { "0.\($0).0-dev" } +
            ["0.28.1-dev","0.33.1-dev","0.34.1-dev","0.34.2-dev",
             "0.35.1-dev","0.35.2-dev","0.35.3-dev","0.35.4-dev"]
        return Set(releases.compactMap { version in
            fields["version"] = version
            return try? batchHash(fields)
        })
    }()

    // Only an explicit cancel under the writer lock may retire a checkpoint
    // from a different build. Recompute its full directory and document binding.
    // The 1.0.1 release wrote a digest without saving its build fields.
    private func matchesFormerBuild(_ doc:JSON) -> Bool {
        guard let saved = doc["identity"] as? String, owner != nil else { return false }
        var prior = context
        if let version = doc["writer_version"] as? String, let build = doc["writer_build"] as? String {
            guard version.utf8.count <= 64, UUID(uuidString:build) != nil else { return false }
            prior["version"] = version
            prior["build"] = build
        } else {
            prior["version"] = "1.0.1"
            prior["build"] = "5CB206E2-146E-40BB-A807-09A61AA2597D"
        }
        return (try? batchHash(prior)) == saved
    }

    func loadForCancellation() throws -> JSON? {
        guard let doc = try load(allowHistory:true) else { return nil }
        guard doc["identity"] as? String == identity || matchesFormerBuild(doc) else {
            throw Failure("Cannot confirm the original project folder and build")
        }
        return doc
    }

    func load(allowHistory: Bool = false) throws -> JSON? {
        let doc = try load(name, allowHistory: allowHistory)
        #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
        #if IVGOBO_UPDATE_LAB
        guard ProcessInfo.processInfo.environment["IVGOBO_UPDATE_LAB_ROOT"] != nil else { return doc }
        #endif
        if doc?["identity"] as? String == identity,
           FileManager.default.fileExists(atPath:marker.path) {
            reconcileMarker()
        }
        #endif
        return doc
    }

    private func load(_ name: String, allowHistory: Bool) throws -> JSON? {
        let input = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if input < 0 && errno == ENOENT { return nil }
        let data = try BatchFiles.read(input, limit: limit)
        guard var doc = try JSONSerialization.jsonObject(with: data) as? JSON,
              let saved = doc["identity"] as? String, let request = doc["request"] as? JSON,
              let id = request["run_id"] as? String, id + ".json" == name,
              try batchHash(request) == doc["fingerprint"] as? String,
              doc["rows"] is [JSON], doc["revision"] is String, doc["state"] is String
        else { throw Failure("Run belongs to a different project or build, or its journal changed") }
        let invalid = Failure("Run belongs to a different project or build, or its journal changed")
        if doc["journal"] == nil {
            guard allowHistory, owner != nil, legacyIdentities.contains(saved) else { throw invalid }
        } else {
            guard integer(doc["journal"]) == 2,
                  doc["owner"] as? String == owner,
                  saved == identity || (allowHistory && owner != nil) else { throw invalid }
        }
        doc.removeValue(forKey: "journal")
        doc.removeValue(forKey: "owner")
        return doc
    }

    static func recent(_ tools: ProjectTools, version: String) throws -> [JSON] {
        let root = tools.directory.appendingPathComponent(".ivgobo-runs")
        var info = stat()
        if lstat(root.path, &info) != 0 && errno == ENOENT { return [] }
        let store = try BatchStore(tools: tools, version: version, id: "list", create: false)
        let copy = dup(store.fd)
        guard copy >= 0 else { throw Failure("Cannot list run directory") }
        guard let directory = fdopendir(copy) else {
            close(copy)
            throw Failure("Cannot list run directory")
        }
        defer { closedir(directory) }
        var candidates = [(String, timespec)]()
        while let entry = readdir(directory) {
            let file = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            guard file.hasSuffix(".json"), (try? batchID(String(file.dropLast(5)))) != nil,
                  fstatat(store.fd, file, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { continue }
            candidates.append((file, info.st_mtimespec))
        }
        candidates.sort {
            ($0.1.tv_sec, $0.1.tv_nsec, $0.0) > ($1.1.tv_sec, $1.1.tv_nsec, $1.0)
        }
        // Bound parsing even if the directory contains many unrelated runs.
        var runs = [JSON]()
        for (file, _) in candidates.prefix(64) {
            guard let doc = try? store.load(file, allowHistory: true),
                  let state = doc["state"] as? String,
                  ["running","done","paused","failed","cancelled"].contains(state) else { continue }
            runs.append(["run_id": String(file.dropLast(5)), "recorded_state": state,
                         "read_only": doc["identity"] as? String != store.identity])
            if runs.count == 16 { break }
        }
        return runs
    }

    func save(_ doc: JSON) throws {
        var checkpoint = doc
        if doc["identity"] as? String == identity {
            checkpoint["writer_version"] = context["version"]
            checkpoint["writer_build"] = context["build"]
        }
        checkpoint["journal"] = 2
        checkpoint["owner"] = owner
        let data = try JSONSerialization.data(withJSONObject: checkpoint, options: [.withoutEscapingSlashes])
        guard data.count <= limit else { throw Failure("Batch journal size limit exceeded") }
        let tmp = "." + UUID().uuidString
        let output = openat(fd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw Failure("Cannot create batch checkpoint") }
        var committed = false
        defer { if !committed { _ = unlinkat(fd, tmp, 0) } }
        let handle = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard renameat(fd, tmp, fd, name) == 0 else { throw Failure("Cannot commit batch checkpoint") }
        committed = true
    }
}
