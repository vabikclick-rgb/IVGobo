import Foundation
import Darwin

/// Position counts source steps for legacy batch clients. Done counts only
/// requested frames, each after every output channel accepted its pixels.
struct RenderProgress: Codable, Sendable, Equatable {
    let position, done, total: Int
    let stage, seek, reason: String
    let warmup: Int
    var libraries: [String]? = nil
    static let keys = ["stage","frames_done","frames_total","percent","seek_mode",
                       "warmup_reason","warmup_frames","warmup_done"]
    static func preparing(_ count: Int) -> Self {
        Self(position:0,done:0,total:count,stage:"preparing",seek:"pending",reason:"pending",warmup:0)
    }
    var valid: Bool {
        (1...1_000_000).contains(total) && (0...total).contains(done) &&
        (0...1_000_000).contains(position) && (0...1_000_000).contains(warmup) &&
        ["preparing","warmup","rendering","gap","finishing","publishing"].contains(stage) &&
        ["pending","direct","sequential","replay","from_zero"].contains(seek) &&
        ["pending","none","scene_requires_history","bake_unavailable","cache_disabled","cache_refresh"].contains(reason)
    }
    func fields(completed: Bool = false) -> [String:Any] {
        ["stage":completed ? "done" : stage,"frames_done":completed ? total : done,"frames_total":total,
         "percent":completed ? 100.0 : Double(min(999, done*1000/total))/10,
         "seek_mode":seek,"warmup_reason":reason,"warmup_frames":warmup,"warmup_done":min(position,warmup)]
    }
}

/// Drain both pipes while the child is alive. Diagnostics (including scene
/// errors) must never be interpreted as a module report from the renderer.
final class RenderLog: Sendable {
    static let marker = "IVGOBO_MODULES "
    private let output = Reader(limit: 512 * 1024)
    private let errors = Reader(limit: 4096, reports: true)

    // The worker sees staged files. The parent must see the same inodes after publication.
    static func stamp(_ url: URL) -> String? {
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG,
              s.st_nlink == 1, s.st_size > 0 else { return nil }
        return "\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec)"
    }

    func confirmed(_ files: [URL], format: ExportFormat?, frames: Int, width: Int, height: Int, fps: Int) -> Bool {
        guard modules != nil, let metrics, let stamps = metrics["fileStamps"] as? [String],
              !files.isEmpty, stamps.count == files.count,
              metrics["dimensions"] as? [Int] == [width,height,fps],
              metrics["frameCount"] as? Int == frames,
              zip(files,stamps).allSatisfy({ Self.stamp($0.0) == $0.1 }) else { return false }
        if let format { return movieReceipt(for: format, frames: frames) != nil }
        return metrics["still"] as? Bool == true && frames == 1
    }

    static func line(_ modules: [String: String]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return marker + String(decoding: try encoder.encode(modules), as: UTF8.self)
    }

    func run(_ process: Process) throws {
        process.standardOutput = output.pipe
        process.standardError = errors.pipe
        output.start()
        errors.start()
        do {
            try process.run()
        } catch {
            try? output.pipe.fileHandleForWriting.close()
            try? errors.pipe.fileHandleForWriting.close()
            throw error
        }
    }

    var snapshot: RenderProgress? { errors.snapshot }
    var progress: Int { snapshot?.position ?? 0 }
    var detail: String {
        String(decoding: errors.result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Only stdout from the worker after movie.finish() is authoritative.
    // Keep manual exports, activity indicators and the agent's status in sync.
    func movieReceipt(for format: ExportFormat, frames: Int) -> (format: String, tag: String, frames: Int)? {
        let lines = output.result.split(separator: 10, maxSplits: 2)
        guard lines.count > 1, lines[0].starts(with: Self.marker.utf8) else { return nil }
        let tokens = String(decoding: lines[1], as: UTF8.self).split(separator: " ")
        guard tokens.count == 3, tokens[0].hasPrefix("format="), tokens[1].hasPrefix("tag="),
              tokens[2].hasPrefix("frames="), let count = Int(tokens[2].dropFirst(7)) else { return nil }
        guard tokens[0].dropFirst(7) == format.rawValue, tokens[1].dropFirst(4) == format.tag,
              count == frames else { return nil }
        return (format.rawValue, format.tag, count)
    }

    var metrics: [String:Any]? {
        let prefix = "IVGOBO_RENDER ".utf8
        guard let line = output.result.split(separator: 10).first(where: { $0.starts(with: prefix) })
        else { return nil }
        guard var values=try? JSONSerialization.jsonObject(with: Data(line.dropFirst(prefix.count))) as? [String:Any]
            else { return nil }
        if var profile=values["profile"] as? [String:Any] {
            // Includes supervised process startup and output publication. The
            // client's next status poll is outside this interval.
            profile["process_ms"]=output.elapsedMS
            values["profile"]=profile
        }
        return values
    }

    var bakeSummary: String {
        guard let tracks = metrics?["bakes"] as? [String:[String:Any]], !tracks.isEmpty else { return "" }
        let hits = tracks.values.reduce(0) { $0 + ($1["hits"] as? Int ?? 0) }
        let saved = tracks.values.reduce(0) { $0 + ($1["saved"] as? Int ?? 0) }
        var notes = [String]()
        if hits > 0 { notes.append("Reused \(hits) baked samples") }
        if saved > 0 { notes.append("Saved \(saved) baked samples") }
        if let issue = tracks.values.compactMap({ $0["note"] as? String }).first {
            notes.append("Bake: \(issue)")
        }
        return notes.map { "  •  " + $0 }.joined()
    }

    var modules: [String: String]? {
        let first = output.result.prefix { $0 != 10 }
        guard first.starts(with: Self.marker.utf8) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: Data(first.dropFirst(Self.marker.utf8.count)))
    }

    // One writer. The group makes the captured bytes visible only after EOF.
    private final class Reader: @unchecked Sendable {
        let pipe = Pipe()
        private let limit: Int
        private let finished = DispatchGroup()
        private var bytes = Data()
        private let lock = NSLock()
        private var last: RenderProgress?
        var snapshot: RenderProgress? { lock.withLock { last } }

        private func consume(_ line: Data) {
            let marker = "IVGOBO_PROGRESS ".utf8
            if line.starts(with: marker),
               let update = try? JSONDecoder().decode(RenderProgress.self, from:Data(line.dropFirst(marker.count))),
               update.valid {
                lock.withLock { last = update }
            } else {
                bytes.append(line.prefix(limit - bytes.count))
            }
        }
        private let reports: Bool
        init(limit: Int, reports: Bool = false) { self.limit = limit; self.reports = reports }
        private var duration=0.0
        var elapsedMS:Double { finished.wait(); return duration }
        func start() {
            let start=ProcessInfo.processInfo.systemUptime
            DispatchQueue.global(qos: .utility).async(group: finished) { [self] in
                defer { duration=(ProcessInfo.processInfo.systemUptime-start)*1000 }
                var buffer = Data()
                // A fixed-length read may wait for a full buffer or EOF on macOS.
                // Drain available chunks so short progress lines reach live pollers.
                while true {
                    let part = pipe.fileHandleForReading.availableData
                    if part.isEmpty { break }
                    if !reports {
                        bytes.append(part.prefix(limit - bytes.count))
                        continue
                    }
                    buffer.append(part)
                    while let end = buffer.firstIndex(of: 10) {
                        consume(buffer[...end])
                        buffer.removeSubrange(...end)
                    }
                    if buffer.count > limit {
                        bytes.append(buffer.prefix(limit - bytes.count))
                        buffer.removeAll()
                    }
                }
                bytes.append(buffer.prefix(limit - bytes.count))
            }
        }
        var result: Data {
            finished.wait()
            return bytes
        }
    }
}
