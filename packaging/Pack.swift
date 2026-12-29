import Foundation

/// Offline build tool. Only named scripts and notices can enter a bundle.
/// Verify provenance before placing files in the source directory.
@main
struct Pack {
    struct Plan: Decodable {
        struct Item: Decodable {
            let name, version, entry: String
            let aliases: [String: String]?
            let files: [String]
            let notices: [String]?
            let integrity: String?
            let sha256: [String: String]?
            let requires: [String: String]?
            let browserExports: [String]?
        }
        let format: Int
        let packages: [Item]
    }

    static func main() {
        do {
            let args = CommandLine.arguments
            guard args.count == 3 else { throw ModuleCatalog.Issue.invalid }
            let input = URL(fileURLWithPath: args[1], isDirectory: true).standardizedFileURL
            let output = URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL
            try build(from: input, to: output)
        } catch {
            FileHandle.standardError.write(Data("Module packaging failed: \(error)\n".utf8))
            exit(1)
        }
    }

    static func build(from input: URL, to output: URL) throws {
        let fm = FileManager.default
        let parent = output.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().path == parent.path,
              !fm.fileExists(atPath: output.path) else { throw ModuleCatalog.Issue.invalid }
        let bytes = try ModuleCatalog.read("registry.json", in: input)
        let plan = try JSONDecoder().decode(Plan.self, from: bytes)
        guard plan.format == 1 else { throw ModuleCatalog.Issue.invalid }
        let stage = parent.appendingPathComponent(".pack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        func include(_ path: String) throws -> String {
            guard ModuleCatalog.safe(path) else { throw ModuleCatalog.Issue.invalid }
            let data = try ModuleCatalog.read(path, in: input)
            let file = stage.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .withoutOverwriting)
            return ModuleCatalog.digest(data)
        }

        var packages = [ModuleCatalog.Package]()
        for item in plan.packages.sorted(by: { $0.name < $1.name }) {
            var files = [String: String]()
            for path in item.files { files[path] = try include(path) }
            var contents = files
            for path in item.notices ?? [] { contents[path] = try include(path) }
            if item.integrity != nil || item.sha256 != nil {
                guard let pins = item.sha256, pins == contents else { throw ModuleCatalog.Issue.mismatch }
            }
            packages.append(.init(name: item.name, version: item.version, entry: item.entry,
                                  files: files, aliases: item.aliases, requires: item.requires,
                                  browserExports: item.browserExports))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        try encoder.encode(ModuleCatalog.Registry(format: 1, packages: packages))
            .write(to: stage.appendingPathComponent("registry.json"), options: .withoutOverwriting)
        _ = try ModuleCatalog(directory: stage)
        try fm.moveItem(at: stage, to: output)
    }
}
