import Foundation
import CryptoKit
import Darwin

/// A project owns a bounded set of sequential streams. No scene-supplied string
/// is used as a file name. Publication requires a successful export and every
/// sample, so a stateful simulation never starts halfway through a cache miss.
final class BakeFolder {
    private let fd, stage: Int32
    private var available = 0
    private var diskAvailable = 0
    static let capacity = 1024 * 1024 * 1024
    private static let reserve = 256 * 1024 * 1024

    init(_ directory: URL, staging: URL) throws {
        let url = directory.appendingPathComponent(".ivgobo-bakes", isDirectory: true)
        if mkdir(url.path, 0o700) != 0 && errno != EEXIST { throw Failure("Bake folder unavailable") }
        let root = open(url.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        guard root >= 0 else { throw Failure("Invalid bake folder") }
        let tmp = open(staging.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        guard tmp >= 0 else { close(root); throw Failure("Invalid bake staging directory") }
        stage = tmp
        fd = root
        guard flock(root, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Bake folder is busy") }
        var free = Self.capacity
        for entry in try FileManager.default.contentsOfDirectory(atPath: url.path) {
            var s = stat()
            if fstatat(root, entry, &s, AT_SYMLINK_NOFOLLOW) == 0 {
                free -= min(free, max(0, Int(s.st_size)))
            }
            if free == 0 { break }
        }
        let disk = try url.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        available = free
        diskAvailable = max(0, disk - Self.reserve)
    }

    deinit { close(stage); close(fd) }

    // Charge only the growth of a replacement to the project, but reserve
    // physical space for every staged byte until publication.
    func reserve(_ bytes: Int, growth: Int) throws {
        guard growth <= available, bytes <= diskAvailable else { throw Failure("Bake storage limit reached") }
        available -= growth
        diskAvailable -= bytes
    }

    func release(_ bytes: Int, growth: Int) {
        available += growth
        diskAvailable += bytes
    }

    func reader(_ key: String, frames: Int, first: Int, verifyModels: ([String:String]) -> Bool) throws -> FileHandle? {
        let handle = openat(fd, key + ".ivb", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if handle < 0 && errno == ENOENT { return nil }
        guard handle >= 0 else { throw Failure("Cannot open bake") }
        let file = FileHandle(fileDescriptor: handle, closeOnDealloc: true)
        var s = stat()
        guard fstat(handle, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
              s.st_size <= Self.capacity,
              let header = try file.read(upToCount: BakeStream.headerSize),
              header.count == BakeStream.headerSize, header.starts(with: BakeStream.magic),
              header.dropFirst(BakeStream.magic.count).starts(with: key.utf8)
        else { throw Failure("Invalid bake file") }
        let count = BakeStream.number(header.suffix(4))
        guard count >= frames, s.st_size >= BakeStream.headerSize + 40 else { return nil }
        try file.seek(toOffset: UInt64(s.st_size - 4))
        guard let tail = try file.read(upToCount:4), tail.count == 4 else { return nil }
        let length = BakeStream.number(tail)
        guard length <= 262144, s.st_size >= BakeStream.headerSize + 40 + length else { return nil }
        try file.seek(toOffset: UInt64(s.st_size) - 40 - UInt64(length))
        let raw = try BakeStream.readRecord(file)
        guard raw.count == length, verifyModels(try JSONDecoder().decode([String:String].self,from:raw)) else { return nil }
        try file.seek(toOffset:UInt64(BakeStream.headerSize))
        // Records have variable lengths. Skip unused payloads without inflating
        // them, then verify every sample that will actually be consumed.
        var offset = UInt64(BakeStream.headerSize)
        for _ in 0..<first {
            guard let prefix = try file.read(upToCount: 4), prefix.count == 4,
                  (1...BakeStream.maxRecord).contains(BakeStream.number(prefix))
            else { throw Failure("Incomplete bake index") }
            offset += UInt64(36 + BakeStream.number(prefix))
            guard offset <= UInt64(s.st_size) else { throw Failure("Invalid bake offset") }
            try file.seek(toOffset: offset)
        }
        for _ in first..<frames { try autoreleasepool { _ = try BakeStream.readRecord(file) } }
        try file.seek(toOffset: offset)
        return file
    }

    func writer(_ name: String) throws -> FileHandle {
        let handle = openat(stage, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { throw Failure("Cannot stage bake") }
        return FileHandle(fileDescriptor: handle, closeOnDealloc: true)
    }

    func replacementSize(_ key: String) throws -> Int {
        let target = key + ".ivb"
        var s = stat()
        if fstatat(fd, target, &s, AT_SYMLINK_NOFOLLOW) == 0 {
            let old = openat(fd, target, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard old >= 0 else { throw Failure("Invalid bake destination") }
            let handle = FileHandle(fileDescriptor: old, closeOnDealloc: true)
            defer { try? handle.close() }
            let prefix = BakeStream.magic + Data(key.utf8)
            guard fstat(old, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_size <= Self.capacity,
                  try handle.read(upToCount: prefix.count) == prefix else {
                throw Failure("Unexpected file in bake folder")
            }
            return Int(s.st_size)
        }
        guard errno == ENOENT else { throw Failure("Cannot inspect bake destination") }
        return 0
    }

    func publish(_ name: String, as key: String, replacing size: Int) throws {
        let target = key + ".ivb"
        guard try replacementSize(key) == size else { throw Failure("Bake destination changed during export") }
        guard renameat(stage, name, fd, target) == 0 else { throw Failure("Cannot publish bake") }
    }

    func discard(_ name: String) -> Bool { unlinkat(stage, name, 0) == 0 }
}

final class BakeStream {
    static let magic = Data("IVGOBO-BAKE-01\n".utf8)
    static let headerSize = magic.count + 64 + 4
    static let maxRecord = 80 << 20
    private let tempName = ".bake-" + UUID().uuidString + ".part"
    private let folder: BakeFolder
    private let key: String
    private let frames: Int
    private let first: Int
    private var reader: FileHandle?
    private var writer: FileHandle?
    private var replacing = 0
    private var reserved = 0
    private(set) var hits = 0
    private(set) var written = 0
    private(set) var bytes = 0
    private(set) var issue: String?
    private(set) var published = false

    static func number(_ bytes: Data) -> Int {
        bytes.reduce(0) { ($0 << 8) | Int($1) }
    }

    static func field(_ n: Int) -> Data {
        withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) }
    }

    static func readRecord(_ file: FileHandle) throws -> Data {
        guard let prefix = try file.read(upToCount: 36), prefix.count == 36 else { throw Failure("Incomplete bake record") }
        let count = number(prefix.prefix(4))
        guard (1...maxRecord).contains(count),
              let payload = try file.read(upToCount: count), payload.count == count,
              prefix.suffix(32).elementsEqual(SHA256.hash(data: payload))
        else { throw Failure("Damaged bake sample") }
        return payload
    }

    init(folder: BakeFolder, key: String, frames: Int, refresh: Bool, first: Int = 0, verifyModels: ([String:String]) -> Bool = { $0.isEmpty }) throws {
        self.folder = folder
        self.key = key
        self.frames = frames
        self.first = first
        // A damaged entry is never used. A replacement is private until complete.
        if !refresh { reader = try? folder.reader(key, frames: frames, first: first, verifyModels:verifyModels) }
        if reader == nil {
            guard first == 0 else { throw Failure("The range needs sequential replay") }
            replacing = try folder.replacementSize(key)
            writer = try folder.writer(tempName)
            try reserve(Self.headerSize)
            try writer?.write(contentsOf: Self.magic + Data(key.utf8) + Self.field(frames))
        }
    }

    deinit { discard() }
    private func reserve(_ count: Int) throws {
        let growth = max(0, reserved + count - replacing) - max(0, reserved - replacing)
        try folder.reserve(count, growth: growth)
        reserved += count
    }

    func discard() {
        if let writer {
            try? writer.close()
            if folder.discard(tempName) {
                folder.release(reserved, growth: max(0, reserved - replacing))
            }
            self.writer = nil
        }
    }

    func sample(at index: Int) throws -> Data? {
        guard let reader else { return nil }
        guard index == first + hits else { throw Failure("Bake samples must be requested in frame order") }
        let data = try Self.readRecord(reader)
        hits += 1
        bytes += data.count
        return data
    }

    func append(_ data: Data, at index: Int) {
        guard let writer else { return }
        do {
            guard index == written, (1...Self.maxRecord).contains(data.count) else {
                throw Failure("Skipped or oversized bake sample")
            }
            try reserve(data.count + 36)
            try writer.write(contentsOf: Self.field(data.count) + Data(SHA256.hash(data: data)))
            try writer.write(contentsOf: data)
            written += 1
            bytes += data.count
        } catch {
            issue = String(describing: error)
            discard()
        }
    }

    func finish(models:[String:String] = [:]) {
        guard let writer else { return }
        defer { discard() }
        do {
            guard written == frames else { throw Failure("Incomplete bake was not saved") }
            let bytes = try JSONEncoder().encode(models)
            try reserve(40 + bytes.count)
            let size = Self.field(bytes.count)
            try writer.write(contentsOf:size + Data(SHA256.hash(data:bytes)) + bytes + size)
            try writer.synchronize()
            try writer.close()
            try folder.publish(tempName, as: key, replacing: replacing)
            self.writer = nil
            published = true
        } catch { issue = String(describing: error) }
    }
}
