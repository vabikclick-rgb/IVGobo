import Foundation
import Darwin

/// Own one connection to the bundled IVGobo MCP process, bound to the open
/// document. This keeps job handles alive between messages without a port,
/// a separate installation, or a second implementation of the tools.
actor ProjectAgent {
    struct Reply: Sendable {
        let text: String
        var png: String?
        var failed = false
    }

    let handle: ProjectSession.Handle
    private let engine: URL
    private let document: URL
    private let server = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var serial = 0
    private var names = Set<String>()
    private nonisolated let stop = Progress(totalUnitCount: 1)
    private let requestTimeout: TimeInterval
    private let pollTimeout: TimeInterval
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(engine: URL, document: URL, handle: ProjectSession.Handle,
         requestTimeout: TimeInterval = 90, pollTimeout: TimeInterval = 60) {
        self.requestTimeout = requestTimeout
        self.pollTimeout = pollTimeout
        self.engine = engine
        self.document = document
        self.handle = handle
    }

    nonisolated func close() async {
        // Signal even while the actor is inside poll. Only the actor closes FDs.
        stop.cancel()
        await shutdown()
    }

    private func shutdown() {
        stop.cancel()
        // EOF asks the server to pause a running batch and stop single jobs.
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
    }

    private func check(_ deadline: TimeInterval) throws {
        try Task.checkCancellation()
        guard !stop.isCancelled, now < deadline else { throw ChatIssue.connection }
    }

    private func wait(_ fd: Int32, _ event: Int32, until deadline: TimeInterval) throws {
        var watch = pollfd(fd: fd, events: Int16(event), revents: 0)
        while true {
            try check(deadline)
            let ms = max(1, min(100, Int32(ceil((deadline - now) * 1000))))
            let ready = Darwin.poll(&watch, 1, ms)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0, watch.revents & Int16(event) != 0 else { throw ChatIssue.connection }
            try check(deadline)
            return
        }
    }

    private func request(_ method: String, _ values: JSON = [:], until limit: TimeInterval = .infinity) throws -> JSON {
        let deadline = min(now + requestTimeout, limit)
        try check(deadline)
        guard server.isRunning else { throw ChatIssue.connection }
        serial += 1
        var params = values
        params["_meta"] = ["io.modelcontextprotocol/protocolVersion":"2026-07-28",
                            "io.modelcontextprotocol/clientCapabilities":[:] as JSON,
                            "io.modelcontextprotocol/clientInfo":["name":"ivgobo-chat","version":"1"]] as JSON
        let request: JSON = ["jsonrpc":"2.0", "id":serial, "method":method, "params":params]
        var data = try JSONSerialization.data(withJSONObject: request, options: .withoutEscapingSlashes)
        guard data.count <= 4 << 20 else { throw ChatIssue.toolSize }
        data.append(10)
        // A partial request or late response must never enter another exchange.
        var complete = false
        defer { if !complete { shutdown() } }
        let writer = input.fileHandleForWriting.fileDescriptor
        try data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                try wait(writer, POLLOUT, until: deadline)
                let count = Darwin.write(writer, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count > 0 else { throw ChatIssue.connection }
                sent += count
            }
        }
        let fd = output.fileHandleForReading.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 65536)
        var line = Data()
        while true {
            try wait(fd, POLLIN, until: deadline)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0, line.count + count <= 64 << 20 else { throw ChatIssue.connection }
            line.append(contentsOf: buffer.prefix(count))
            // The bundled server emits exactly one JSON line per request.
            if let end = buffer.prefix(count).firstIndex(of: 10) {
                guard end == count - 1 else { throw ChatIssue.connection }
                break
            }
        }
        try check(deadline)
        guard let response = try JSONSerialization.jsonObject(with: line) as? JSON,
              integer(response["id"]) == serial, let result = response["result"] as? JSON
        else { throw ChatIssue.connection }
        complete = true
        return result
    }

    private func invoke(_ name: String, _ arguments: JSON, until deadline: TimeInterval = .infinity) throws -> Reply {
        guard names.contains(name) else { throw ChatIssue.permission }
        let answer = try request("tools/call", ["name":name, "arguments":arguments], until: deadline)
        guard let parts = answer["content"] as? [JSON], let text = parts.first?["text"] as? String else {
            throw ChatIssue.connection
        }
        let image = parts.first { $0["type"] as? String == "image" && $0["mimeType"] as? String == "image/png" }
        return Reply(text: text, png: image?["data"] as? String, failed: answer["isError"] as? Bool == true)
    }

    /// Retrieve the live catalog for each turn. The server validates all
    /// optional and nested arguments just as it does for external clients.
    func discover() throws -> Data {
        guard !stop.isCancelled else { throw ChatIssue.connection }
        if !server.isRunning {
            guard serial == 0 else { throw ChatIssue.connection }
            server.executableURL = engine
            server.arguments = ["mcp",document.path]
            server.currentDirectoryURL = document.deletingLastPathComponent()
            var environment = ProcessInfo.processInfo.environment
            environment.removeValue(forKey:"OPENAI_API_KEY")
            server.environment = environment
            server.standardInput = input
            server.standardOutput = output
            server.standardError = FileHandle.nullDevice
            let writer = input.fileHandleForWriting.fileDescriptor
            guard fcntl(writer, F_SETNOSIGPIPE, 1) != -1 else { throw ChatIssue.connection }
            for fd in [writer, output.fileHandleForReading.fileDescriptor] {
                let flags = fcntl(fd, F_GETFL)
                guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else {
                    throw ChatIssue.connection
                }
            }
            try server.run()
        }
        guard let catalog = try request("tools/list")["tools"] as? [JSON], !catalog.isEmpty else {
            throw ChatIssue.connection
        }
        let specs: [JSON] = try catalog.map { item in
            guard let name = item["name"] as? String, name.hasPrefix("ivgobo_"),
                  let note = item["description"] as? String, let schema = item["inputSchema"] as? JSON
            else { throw ChatIssue.connection }
            return ["type":"function", "name":name, "description":note, "parameters":schema, "strict":false]
        }
        names = Set(specs.compactMap { $0["name"] as? String })
        // The viewer has already verified the local modules for this turn.
        // Check the live document identity without loading the modules again.
        let status = try invoke("ivgobo_project", ["operation":"status"])
        guard !status.failed,
              let fields = try JSONSerialization.jsonObject(with: Data(status.text.utf8)) as? JSON,
              fields["state"] as? String == "open",
              let project = fields["project"] as? JSON,
              project["id"] as? String == handle.project.uuidString,
              project["file"] as? String == document.lastPathComponent else { throw ChatIssue.connection }
        return try JSONSerialization.data(withJSONObject: specs, options: .sortedKeys)
    }

    func call(_ name: String, arguments: Data,
              progress: (@MainActor @Sendable (String) -> Void)? = nil) async throws -> Reply {
        guard let args = try JSONSerialization.jsonObject(with: arguments) as? JSON else { throw ChatIssue.tool }
        // A model status check can wait locally without repeated paid API
        // requests. Start, pause and cancel always return their own receipts.
        let poll = name == "ivgobo_status" ||
            (name == "ivgobo_run" && args["operation"] as? String == "status")
        let until = poll ? now + pollTimeout : .infinity
        while true {
            let reply: Reply
            do { reply = try invoke(name, args, until: until) }
            catch ChatIssue.toolSize { return Reply(text: ChatIssue.toolSize.rawValue, failed: true) }
            guard poll, !reply.failed, ProcessInfo.processInfo.systemUptime < until,
                  let status = try? JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? JSON,
                  ["running","stopping","pausing","cancelling"].contains(status["state"] as? String ?? "")
            else { return reply }
            if let progress, let stage = status["stage"] as? String, let done = integer(status["frames_done"]),
               let total = integer(status["frames_total"]), let percent = status["percent"] as? Double {
                let label = stage == "warmup" ? "Warming up" : stage.capitalized
                await progress("\(label) · \(done)/\(total) · \(Int(percent))%")
            }
            let remaining = until - now
            guard remaining > 0.3 else { return reply }
            try await Task.sleep(for: .milliseconds(300))
            guard now < until else { return reply }
        }
    }
}
