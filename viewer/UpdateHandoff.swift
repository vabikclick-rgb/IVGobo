#if (IVGOBO_SPARKLE_LAB && IVGOBO_UPDATE_LAB) || IVGOBO_SPARKLE
import Foundation
import Darwin
import CryptoKit

/// The generation file is both the admission gate and a one-use reopen record.
/// Only the document reference, identity and digest cross the process boundary.
@MainActor
enum UpdateHandoff {
    private struct Document: Codable, Equatable {
        let url: URL
        let id: UUID
        let digest: Data
    }

    private struct Intent: Codable {
        let from, to: UUID
        var authorized: Bool?
        var seal: Data?
        var installer: Int32?
        var session: UUID?
        let version: String
        let project: Document?
    }

    // The lab substitutes a private per-installation Application Support directory.
    // Never re-seed a damaged store or reuse an old layout as a fresh installation.
    static func store(base: URL, build: String) throws -> URL {
        guard UUID(uuidString:build) != nil,
              !FileManager.default.fileExists(atPath:base.appendingPathComponent("generation").path)
        else { throw UpdateLease.Issue.stale }
        var url = base
        #if IVGOBO_SPARKLE
        let components = ["com.ivvideo.ivgobo","Updates"]
        #else
        let components = ["Application Support","IVGobo","Updates"]
        #endif
        for name in components {
            url.appendPathComponent(name, isDirectory:true)
            let created = mkdir(url.path,0o700) == 0
            var st = stat()
            guard created || errno == EEXIST, lstat(url.path,&st) == 0,
                  st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(), st.st_mode & 0o077 == 0
            else { throw UpdateLease.Issue.unavailable }
            if name == "Updates" {
                if created {
                    let gate = try lock(url,name:"gate",flags:O_CREAT | O_EXCL)
                    defer { try? gate.close() }
                    try write(Data(build.utf8),root:url)
                }
                var gate = stat()
                guard lstat(url.appendingPathComponent("gate").path,&gate) == 0,
                      gate.st_mode & S_IFMT == S_IFREG, gate.st_uid == getuid(), gate.st_nlink == 1
                else { throw UpdateLease.Issue.unavailable }
            }
        }
        return url
    }

    private static func run(_ executable:String, _ args:[String]) throws -> String {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath:executable)
        task.arguments = args
        task.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LC_ALL":"C"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw UpdateLease.Issue.unavailable }
        return String(decoding:data,as:UTF8.self)
    }

    private static func installers() throws -> [Int32] {
        let app = Bundle.main.bundleURL.path + "/Contents/Frameworks/Sparkle.framework/"
        let list = try run("/bin/ps",["-axww","-o","pid=,comm="])
        guard !list.isEmpty else { throw UpdateLease.Issue.unavailable }
        return list.split(separator:"\n").compactMap { row in
            let pair = row.split(maxSplits:1,whereSeparator:{ $0.isWhitespace })
            guard pair.count == 2 else { return nil }
            let path = pair[1].trimmingCharacters(in:.whitespaces)
            guard path.hasPrefix(app), path.hasSuffix("/Autoupdate") else { return nil }
            return Int32(pair[0])
        }
    }

    private static func boot() throws -> UUID {
        let value = try run("/usr/sbin/sysctl",["-n","kern.bootsessionuuid"])
        guard let id = UUID(uuidString:value.trimmingCharacters(in:.whitespacesAndNewlines))
        else { throw UpdateLease.Issue.unavailable }
        return id
    }

    private static func packageSeal() throws -> Data {
        let manifest = Bundle.main.bundleURL.appendingPathComponent("Contents/_CodeSignature/CodeResources")
        return Data(SHA256.hash(data:try bytes(manifest,limit:16 << 20)))
    }

    private static func verifiedPackage(_ build:String) throws {
        let app = Bundle.main.bundleURL
        _ = try run("/usr/bin/codesign",["--verify","--deep","--strict",app.path])
        let disk = try bytes(app.appendingPathComponent("Contents/Resources/BuildID.txt"),limit:128)
        guard String(decoding:disk,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines) == build
        else { throw UpdateLease.Issue.stale }
    }

    enum Outcome { case normal, updated, recovered }

    private static func bytes(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw DocumentError.invalidPath }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw DocumentError.invalidPath }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_size > 0, st.st_size <= limit else { throw DocumentError.invalidPath }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else { throw DocumentError.locked }
        var end = stat()
        guard let data = try handle.read(upToCount: limit + 1), data.count == st.st_size,
              lstat(url.path, &end) == 0, end.st_dev == st.st_dev, end.st_ino == st.st_ino,
              end.st_size == st.st_size, end.st_mtimespec.tv_sec == st.st_mtimespec.tv_sec,
              end.st_mtimespec.tv_nsec == st.st_mtimespec.tv_nsec else { throw DocumentError.changed }
        return data
    }

    static func generation(_ root: URL) throws -> Data {
        try bytes(root.appendingPathComponent("generation"), limit: 32 * 1024)
    }

    private static func write(_ data: Data, root: URL) throws {
        guard data.count <= 32 * 1024 else { throw DocumentError.size }
        let destination = root.appendingPathComponent("generation")
        let temp = root.appendingPathComponent(".handoff-" + UUID().uuidString)
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw UpdateLease.Issue.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var committed = false
        defer {
            try? handle.close()
            if !committed { _ = unlink(temp.path) }
        }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard rename(temp.path, destination.path) == 0 else { throw UpdateLease.Issue.unavailable }
        committed = true
    }

    /// An intent is not a UUID, so regular UpdateLease acquisition must fail.
    /// Serialize recovery with other relaunches using the same stable lock.
    static func claimWindow(_ root: URL) throws -> FileHandle {
        try lock(root, name: "window", flags: O_CREAT)
    }

    private static func lock(_ root: URL, name: String = "gate", flags: Int32 = 0) throws -> FileHandle {
        let fd = Darwin.open(root.appendingPathComponent(name).path,
                             O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | flags, 0o600)
        guard fd >= 0 else { throw UpdateLease.Issue.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_uid == getuid(), st.st_nlink == 1 else { throw UpdateLease.Issue.unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw UpdateLease.Issue.busy }
        return handle
    }

    private static func snapshot(_ studio: Studio) throws -> Document? {
        guard studio.canChange, !studio.dirty, !studio.saveError else { throw UpdateLease.Issue.busy }
        guard let url = studio.session.url, let file = studio.session.file else {
            guard studio.document == nil else { throw DocumentError.wrongSession }
            return nil
        }
        guard studio.document?.id == file.id else { throw DocumentError.wrongSession }
        let digest = SHA256.hash(data: try bytes(url, limit: 16 << 20))
        try studio.session.verifyForUpdate()
        return Document(url: url, id: file.id, digest: Data(digest))
    }

    /// Called inside Studio.withUpdateReservation, after the draft was flushed.
    static func prepare(studio: Studio, root: URL, from: String, to: String, version: String) throws {
        guard let a = UUID(uuidString: from), let b = UUID(uuidString: to), a != b, !version.isEmpty,
              try generation(root) == Data(from.utf8) else { throw UpdateLease.Issue.stale }
        let intent = Intent(from: a, to: b, authorized: false, version: version, project: try snapshot(studio))
        try write(JSONEncoder().encode(intent), root: root)
    }

    // Persist authorization before replying to Sparkle. An older record
    // without this field is ambiguous and must never unlock the old build.
    static func authorize(studio: Studio, root: URL, build: String, target: String, version: String) throws {
        let gate = try lock(root)
        defer { try? gate.close() }
        var intent = try JSONDecoder().decode(Intent.self, from: generation(root))
        guard intent.authorized == false, intent.from == UUID(uuidString: build),
              intent.to == UUID(uuidString: target), intent.version == version,
              try snapshot(studio) == intent.project else { throw DocumentError.changed }
        let active = try installers()
        guard active.count == 1 else { throw UpdateLease.Issue.unavailable }
        intent.seal = try packageSeal()
        intent.installer = active[0]
        intent.session = try boot()
        intent.authorized = true
        try write(JSONEncoder().encode(intent), root: root)
    }

    /// Only for a confirmed cancellation or rejection before replacement.
    /// A relaunch on A alone is not evidence that an installer has stopped.
    static func cancel(root: URL, build: String) throws {
        let gate = try lock(root)
        defer { try? gate.close() }
        let current = try generation(root)
        if current == Data(build.utf8) { return }
        let intent = try JSONDecoder().decode(Intent.self, from: current)
        guard intent.authorized == false, intent.from == UUID(uuidString: build) else { throw UpdateLease.Issue.stale }
        try write(Data(build.utf8), root: root)
    }

    /// Explicit Finder requests take precedence. Never write old in-memory
    /// state into a document modified while the old process was gone.
    static func restore(studio: Studio, root: URL, build: String, version: String, explicit: URL?) throws -> Outcome {
        let current = try generation(root)
        if current == Data(build.utf8) {
            if let explicit { studio.open(explicit) }
            return .normal
        }
        let gate = try lock(root)
        defer { try? gate.close() }
        guard try generation(root) == current else { throw UpdateLease.Issue.stale }
        #if IVGOBO_SPARKLE
        // A manual replacement has no pending Sparkle intent. Only adopt it
        // under the exclusive gate, with no suspended jobs from the old build.
        if UUID(uuidString:String(decoding:current,as:UTF8.self)) != nil {
            guard try !FileManager.default.contentsOfDirectory(atPath:root.path).contains(where:{$0.hasPrefix("batch-")})
            else { throw UpdateLease.Issue.unfinished }
            try verifiedPackage(build)
            try write(Data(build.utf8),root:root)
            if let explicit { studio.open(explicit) }
            return .normal
        }
        #endif
        let intent = try JSONDecoder().decode(Intent.self, from: current)
        let interrupted = intent.authorized == false && intent.from == UUID(uuidString: build)
        let installed = intent.authorized != false && intent.to == UUID(uuidString: build) && intent.version == version
        var failed = false
        if intent.authorized == true, intent.from == UUID(uuidString:build),
           let pid = intent.installer, pid > 1, let session = intent.session {
            let restarted = try boot() != session
            guard restarted || (kill(pid,0) == -1 && errno == ESRCH) else { throw UpdateLease.Issue.busy }
            guard try packageSeal() == intent.seal else { throw UpdateLease.Issue.stale }
            guard try installers().isEmpty else { throw UpdateLease.Issue.busy }
            failed = true
        }
        guard intent.from != intent.to, interrupted || installed || failed
        else { throw UpdateLease.Issue.stale }
        try verifiedPackage(build)
        if let explicit {
            studio.open(explicit)
        } else if let project = intent.project {
            let probe = ProjectSession()
            try probe.open(project.url, expectedID: project.id)
            let digest = SHA256.hash(data: try bytes(project.url, limit: 16 << 20))
            guard Data(digest) == project.digest else { throw DocumentError.changed }
            studio.open(project.url)
            guard try snapshot(studio) == project else { throw DocumentError.changed }
        }
        try write(Data(build.utf8), root: root)
        return installed ? .updated : .recovered
    }
}
#endif
