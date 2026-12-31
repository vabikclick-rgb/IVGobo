import Foundation
import Darwin
import Compression
import CryptoKit

struct VideoSettings: Codable, Equatable {
    var width = 1920
    var height = 1080
    var fps = 25
    var frames = 100
    var format: ExportFormat?
    var mbps: Double?
    var exportFormat: ExportFormat { format ?? .h264 }
    var valid: Bool {
        (mbps.map { exportFormat.supportsBitrate && H264Rate.valid($0) } ?? true) &&
        (2...8192).contains(width) && (2...8192).contains(height) &&
        width % 2 == 0 && height % 2 == 0 && width * height <= 16_777_216 &&
        (1...240).contains(fps) && (1...1_000_000).contains(frames)
    }
}

struct SceneOffer: Codable, Equatable {
    let html: String
    let settings: VideoSettings
    var svg: Bool?
    var fileExtension: String { svg == true ? "svg" : "html" }
}

// Only a small receipt is kept in the project. Image data is transient.
struct FrameReceipt: Codable, Equatable {
    let frame: Int
    let x, y, width, height: Int
    let draft: Bool
    var confirmed: Bool?
}

/// Small, inert receipts for reconnecting to project jobs. No tool arguments or media.
struct ProjectAction: Codable, Equatable {
    var tool: String
    var state: String?
    var runID: String?
    var job: String?
    var file: String?
    var image: Bool?
    var imagePrepared: Bool?
    var projectID: UUID?
    var projectFile: String?

    func belongs(to id:UUID?, file:String?) -> Bool {
        projectID != nil && projectID == id && projectFile != nil && projectFile == file
    }
}

struct ProjectFile: Codable, Equatable {
    struct Message: Codable, Equatable {
        enum Role: String, Codable { case user, assistant }
        var id = UUID()
        var created = Date()
        var role: Role
        var text: String
        var interrupted: Bool?
        var scene: SceneOffer?
        var sharedFrames: [FrameReceipt]?
        var actions: [ProjectAction]?
        // A snapshot for this reply only, excluded from subsequent API input.
        var comparison: String?
        var tokenUsage: [String:Int]?
    }

    var formatVersion = 2
    var settings: VideoSettings?
    var assistantModelID: String?
    var assistantEffort: String?
    var id = UUID()
    var name: String
    var source: String?
    var clip: String?
    var model: String?
    // nil means unknown (manual selection or older project), [:] means no modules served.
    var clipModules: [String: String]?
    var movies: [PortableMovie]?
    var draft = ""
    var chat: [Message] = []
    // Wire-only. ProjectSession always exposes an expanded chat.
    var compressedChat: ChatArchive?
}

// v3 keeps the document metadata readable and the entire chat in one
// LZFSE block. Never trust a decoded length supplied by the document.
struct ChatArchive: Codable, Equatable {
    static let limit = 96 << 20
    let length: Int
    let lzfse: Data
    let sha256: Data

    init(_ raw: Data, capacity: Int) throws {
        guard !raw.isEmpty, raw.count <= Self.limit else { throw DocumentError.size }
        let budget = min(raw.count, capacity)
        var packed = Data(count: budget)
        let count = packed.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            raw.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, budget,
                    src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard count > 0 else { throw DocumentError.size }
        packed.count = count
        length = raw.count
        lzfse = packed
        sha256 = Data(SHA256.hash(data: packed))
    }

    func unpack() throws -> Data {
        guard (1...Self.limit).contains(length), !lzfse.isEmpty,
              Data(SHA256.hash(data: lzfse)) == sha256 else { throw DocumentError.badFormat }
        // The extra byte distinguishes a complete block from a truncated output buffer.
        var raw = Data(count: length + 1)
        let count = raw.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            lzfse.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, length + 1,
                    src.bindMemory(to: UInt8.self).baseAddress!, lzfse.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard count == length else { throw DocumentError.badFormat }
        raw.count = length
        return raw
    }
}

enum DocumentError: LocalizedError {
    case invalidPath, noProject, locked, changed, badFormat, wrongSession, exists, size
    var errorDescription: String? {
        switch self {
        case .changed: return "Another app changed this project. Use Save As to keep your changes."
        case .locked: return "This file is busy. Try saving again."
        case .badFormat: return "This project is damaged or uses an unsupported format."
        case .noProject: return "Create or open a project first."
        case .wrongSession: return "The active project has changed."
        case .exists: return "Could not create the file. Choose a new name and check folder permissions."
        case .size: return "This project exceeds the current 16 MiB limit."
        case .invalidPath: return "Check the project file and folder."
        }
    }
}

/// Only one current document. An open-session ID is deliberately not persisted.
/// The same project reopened later must never accept an old request's callback.
final class ProjectSession {
    struct Handle: Hashable {
        let project: UUID
        fileprivate let opened = UUID()
    }
    private struct OpenDocument {
        let url: URL
        let handle: Handle
        var value: ProjectFile
        var saved: Data
    }
    private var active: OpenDocument?
    var url: URL? { active?.url }
    var file: ProjectFile? { active?.value }
    var handle: Handle? { active?.handle }
    private static let limit = 16 * 1024 * 1024
    private static let threshold = 14 << 20
    var nearLimit: Bool { (active?.saved.count ?? 0) >= Self.threshold }
    var isCompact: Bool { active?.value.formatVersion == 3 }

    // Lock only the document inode, never the project directory used by Rust during export.
    private func locked<T>(_ url: URL, write: Bool = false, backup: Bool = false, body: (Data) throws -> T) throws -> T {
        guard url.isFileURL, url.pathExtension.lowercased() == (backup ? "backup" : "ivgobo") else { throw DocumentError.invalidPath }
        let fd = Darwin.open(url.path, (write ? O_RDWR : O_RDONLY) | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw DocumentError.invalidPath }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var statbuf = stat()
        guard fstat(fd, &statbuf) == 0 else { throw DocumentError.invalidPath }
        if statbuf.st_nlink == 0 { throw DocumentError.changed }
        guard statbuf.st_mode & S_IFMT == S_IFREG,
              statbuf.st_nlink == 1 else { throw DocumentError.invalidPath }
        guard flock(fd, (write ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else { throw DocumentError.locked }
        var now = stat()
        guard lstat(url.path, &now) == 0, now.st_ino == statbuf.st_ino,
              now.st_dev == statbuf.st_dev else { throw DocumentError.changed }
        guard statbuf.st_size <= Self.limit else { throw DocumentError.size }
        guard let data = try stream.read(upToCount: Self.limit + 1), data.count == statbuf.st_size else {
            throw DocumentError.badFormat
        }
        return try body(data)
    }

    private func validate(_ file: ProjectFile) throws {
        guard Set(file.chat.map(\.id)).count == file.chat.count,
              file.chat.allSatisfy({ $0.scene?.settings.valid != false }),
              file.compressedChat == nil, (1...3).contains(file.formatVersion), !file.name.isEmpty, file.settings?.valid != false else { throw DocumentError.badFormat }
        if let model = file.model, !GLBModel.validName(model) { throw DocumentError.invalidPath }
        if let modules = file.clipModules {
            guard file.clip != nil, modules.count <= 1024,
                  modules.allSatisfy({ ModuleCatalog.valid(name: $0.key, version: $0.value) })
            else { throw DocumentError.badFormat }
        }
        if let source = file.source, !["html","htm","svg"].contains((source as NSString).pathExtension.lowercased()) {
            throw DocumentError.invalidPath
        }
        if let clip = file.clip, !["mov","mp4","webp"].contains((clip as NSString).pathExtension.lowercased()) {
            throw DocumentError.invalidPath
        }
        for leaf in [file.source, file.clip].compactMap({ $0 }) {
            guard !leaf.isEmpty, !leaf.hasPrefix("."), !leaf.contains("/"), !leaf.contains("\\"),
                  !leaf.contains(":"), leaf.rangeOfCharacter(from: .controlCharacters) == nil else { throw DocumentError.invalidPath }
        }
    }

    private func encode(_ file: inout ProjectFile, previous: OpenDocument? = nil) throws -> Data {
        try validate(file)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        // Draft and selection changes do not require re-encoding the expanded chat.
        if let previous, previous.value.formatVersion == 3, file.chat == previous.value.chat {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let archived = try decoder.decode(ProjectFile.self, from: previous.saved)
            if let block = archived.compressedChat {
                var wire = file
                wire.chat = []
                wire.compressedChat = block
                let bytes = try encoder.encode(wire)
                if bytes.count <= Self.limit { return bytes }
            }
        }
        // Skip a large transient pretty-printed document once the chat alone
        // guarantees the file would exceed the disk limit.
        let payload = file.chat.reduce(0) { $0 + $1.text.utf8.count + ($1.scene?.html.utf8.count ?? 0) }
        guard payload <= ChatArchive.limit else { throw DocumentError.size }
        let plain = payload > Self.limit ? nil : try encoder.encode(file)
        if let plain, plain.count < Self.threshold, file.formatVersion != 3 { return plain }
        if !file.chat.isEmpty {
            let compact = JSONEncoder()
            compact.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            // Native Date encoding preserves fractional seconds inside v3.
            let raw = try compact.encode(file.chat)
            if let archive = try? ChatArchive(raw, capacity: Self.limit * 3 / 4) {
                var wire = file
                wire.formatVersion = 3
                wire.chat = []
                wire.compressedChat = archive
                let bytes = try encoder.encode(wire)
                if bytes.count <= Self.limit && (file.formatVersion == 3 || bytes.count < (plain?.count ?? Int.max)) {
                    file.formatVersion = 3
                    return bytes
                }
            }
        }
        guard let plain, plain.count <= Self.limit else { throw DocumentError.size }
        if file.formatVersion != 3 { return plain }
        file.formatVersion = 2
        return try encoder.encode(file)
    }

    // Publish only after a complete write. Never overwrite an existing destination.
    private func publish(_ bytes: Data, at url: URL) throws {
        let stage = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        // Create with private permissions before the first byte of history is written.
        let fd = Darwin.open(stage.path,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        do {
            try output.write(contentsOf:bytes)
            try output.close()
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at:stage)
            throw error
        }
        guard Darwin.renamex_np(stage.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: stage)
            if code != EEXIST { throw POSIXError(POSIXErrorCode(rawValue:code) ?? .EIO) }
            throw DocumentError.exists
        }
    }

    private func preserveLegacy(_ old: OpenDocument) throws {
        let revision = SHA256.hash(data: old.saved).prefix(12).map { String(format: "%02x", $0) }.joined()
        let name = ".ivgobo-\(old.value.id.uuidString)-v\(old.value.formatVersion)-\(revision).backup"
        let url = old.url.deletingLastPathComponent().appendingPathComponent(name)
        do { try publish(old.saved, at: url) }
        catch DocumentError.exists { /* A previous migration attempt may have completed the copy. */ }
        try locked(url, backup: true) { data in
            guard data == old.saved else { throw DocumentError.changed }
        }
    }

    func create(_ url: URL, name: String, source: String? = nil, clip: String? = nil) throws {
        let value = ProjectFile(name: name, source: source, clip: clip)
        try createCopy(url, value: value)
    }

    func createCopy(_ url: URL, value: ProjectFile) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "ivgobo" else { throw DocumentError.invalidPath }
        var value = value
        let bytes = try encode(&value)
        try publish(bytes, at: url)
        active = OpenDocument(url: url, handle: Handle(project: value.id), value: value, saved: bytes)
    }

    // Compare with the actual saved revision. ISO 8601 drops subsecond
    // precision from in-memory message dates when a document is written.
    var persistedFile: ProjectFile? {
        guard let bytes=active?.saved else { return nil }
        return try? decode(bytes)
    }

    private func decode(_ bytes: Data) throws -> ProjectFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var value = try? decoder.decode(ProjectFile.self, from: bytes) else { throw DocumentError.badFormat }
        if value.formatVersion == 3 {
            guard value.chat.isEmpty, let archive = value.compressedChat,
                  let chat = try? JSONDecoder().decode([ProjectFile.Message].self, from: archive.unpack()),
                  !chat.isEmpty else { throw DocumentError.badFormat }
            value.chat = chat
            value.compressedChat = nil
        }
        try validate(value)
        return value
    }

    func open(_ url: URL, expectedID: UUID? = nil) throws {
        let bytes = try locked(url) { $0 }
        let value = try decode(bytes)
        if let expectedID, value.id != expectedID { throw DocumentError.wrongSession }
        active = OpenDocument(url: url, handle: Handle(project: value.id), value: value, saved: bytes)
    }

    // Keep callbacks bound to this session while advancing its saved revision.
    func adopt(_ incoming:ProjectSession) -> Bool {
        guard let old=active, let entry=incoming.active, entry.url==old.url,
              entry.value.id==old.value.id else { return false }
        active=OpenDocument(url:old.url,handle:old.handle,value:entry.value,saved:entry.saved)
        return true
    }

    // Independent recovery document. Never replace or switch the active project.
    func recoverReply(_ value: ProjectFile, in folder: URL) throws -> URL {
        guard value.id == file?.id, let reply = value.chat.last, reply.role == .assistant else {
            throw DocumentError.wrongSession
        }
        var copy = ProjectFile(settings: value.settings, name: "Recovered Chat")
        copy.chat = [reply]
        if let prompt = value.chat.dropLast().last, prompt.role == .user { copy.chat.insert(prompt, at: 0) }
        let dest = folder.appendingPathComponent("Recovered Chat \(copy.id).ivgobo")
        let rescue = ProjectSession()
        try rescue.createCopy(dest, value: copy)
        let check = ProjectSession()
        try check.open(dest, expectedID: copy.id)
        guard check.file == rescue.persistedFile else { throw DocumentError.changed }
        return dest
    }

    // Export the entire unsaved state to a new file without following media links.
    // If even a compact document cannot fit, keep readable JSON for manual recovery.
    func exportRecovery(_ value: ProjectFile, to folder: URL) throws -> URL {
        guard value.id == file?.id else { throw DocumentError.wrongSession }
        var copy = value
        copy.id = UUID()
        let base = folder.appendingPathComponent("Recovered \(copy.id)")
        let target = base.appendingPathExtension("ivgobo")
        let rescue = ProjectSession()
        do {
            try rescue.createCopy(target, value: copy)
        } catch DocumentError.size {
            let json = base.appendingPathExtension("json")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let bytes = try encoder.encode(["unsavedProject": value])
            try publish(bytes, at: json)
            guard try Data(contentsOf: json) == bytes else { throw DocumentError.changed }
            return json
        }
        let reader = ProjectSession()
        try reader.open(target, expectedID: copy.id)
        guard reader.file == rescue.persistedFile, reader.file?.settings == value.settings else { throw DocumentError.changed }
        return target
    }

    #if IVGOBO_UPDATE_LAB || IVGOBO_SPARKLE
    func verifyForUpdate() throws {
        guard let old=active else { return }
        try locked(old.url) { bytes in
            guard bytes == old.saved else { throw DocumentError.changed }
        }
    }
    #endif
    func close() { active = nil }

    func edit(_ token: Handle, _ mutate: (inout ProjectFile) -> Void) throws {
        guard let old = active else { throw DocumentError.noProject }
        var next = old
        guard next.handle == token else { throw DocumentError.wrongSession }
        mutate(&next.value)
        next.value.formatVersion = max(2, old.value.formatVersion)
        if next.value == old.value { return }
        let bytes = try encode(&next.value, previous: old)
        try locked(next.url, write: true) { current in
            guard current == next.saved else { throw DocumentError.changed }
            if old.value.formatVersion < 3 && next.value.formatVersion == 3 {
                try preserveLegacy(old)
            }
            try bytes.write(to: next.url, options: .atomic)
        }
        next.saved = bytes
        active = next
    }

    func media(_ name: String?) -> URL? {
        guard let name, let root = url?.deletingLastPathComponent(),
              !name.contains("/"), !name.contains("\\"), !name.contains(":"), !name.hasPrefix("."),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let path = root.appendingPathComponent(name)
        var st = stat()
        guard lstat(path.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        return path
    }

    func setDraft(_ text: String, in token: Handle) throws {
        try edit(token) { $0.draft = text }
    }

    func append(_ text: String, from role: ProjectFile.Message.Role, in token: Handle) throws {
        try edit(token) {
            $0.chat.append(.init(role: role, text: text))
            if role == .user { $0.draft = "" }
        }
    }
}
