import Foundation
import CryptoKit
import Darwin

/// The package registry is shipped alongside the engine, never read from a scene.
/// No request from JavaScript is ever converted to a path on disk.
struct ModuleCatalog {
    struct Registry: Codable {
        let format: Int
        let packages: [Package]
    }
    struct Package: Codable {
        let name, version, entry: String
        let files: [String: String]
        let aliases: [String: String]?
        let requires: [String: String]?
        let browserExports: [String]?
    }
    enum Issue: Error, CustomStringConvertible {
        case invalid, missing, mismatch, dependency(String)
        var description: String {
            switch self {
            case .dependency(let name): return "Check the required module version for \(name)."
            case .invalid: return "Invalid module registry or import name."
            case .missing: return "Missing or unsafe module file."
            case .mismatch: return "Module contents do not match the installed registry."
            }
        }
    }

    let revision: String
    private(set) var versions = [String: String]()
    private(set) var browserExports = [String: [String]]()
    private(set) var imports = [String: String]()
    private(set) var scripts = [String: Data]()
    private(set) var owners = [String: String]()
    var labels: [String] { versions.keys.sorted().map { "\($0)@\(versions[$0]!)" } }

    init(engine: URL) throws {
        let directory = engine.standardizedFileURL.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Modules", isDirectory: true)
        try self.init(directory: directory)
    }

    init(directory: URL) throws {
        let bytes = try Self.read("registry.json", in: directory)
        revision = Self.digest(bytes)
        guard let registry = try? JSONDecoder().decode(Registry.self, from: bytes), registry.format == 1,
              registry.packages.count <= 1024 else {
            throw Issue.invalid
        }
        for (index, package) in registry.packages.enumerated() {
            guard Self.valid(name: package.name, version: package.version), imports[package.name] == nil,
                  package.files[package.entry] != nil, !package.entry.hasSuffix(".wasm") else { throw Issue.invalid }
            let prefix = "ivmodule://bundle/p\(index)/"
            for (path, digest) in package.files {
                guard Self.safe(path), path.hasSuffix(".mjs") || path.hasSuffix(".js") ||
                        path.hasSuffix(".wasm") else { throw Issue.invalid }
                let data = try Self.read(path, in: directory)
                if path.hasSuffix(".wasm"), !data.starts(with:[0,97,115,109,1,0,0,0]) { throw Issue.invalid }
                let actual = Self.digest(data)
                guard actual == digest else { throw Issue.mismatch }
                if path == package.entry, let names = package.browserExports {
                    scripts[prefix + path] = try Self.browserModule(data, names: names)
                    browserExports[package.name] = names
                } else {
                    scripts[prefix + path] = data
                }
                owners[prefix + path] = package.name
            }
            imports[package.name] = prefix + package.entry
            versions[package.name] = package.version
            for (alias, path) in package.aliases ?? [:] {
                let folder = alias.hasSuffix("/") && path.hasSuffix("/")
                guard alias.hasPrefix(package.name + "/"), imports[alias] == nil,
                      Self.safe(folder ? String(alias.dropLast()) : alias),
                      Self.safe(folder ? String(path.dropLast()) : path),
                      folder ? package.files.keys.contains(where: { $0.hasPrefix(path) }) : package.files[path] != nil
                else { throw Issue.invalid }
                imports[alias] = prefix + path
            }
        }
        for package in registry.packages {
            for (name, version) in package.requires ?? [:] {
                guard name != package.name, Self.valid(name: name, version: version),
                      versions[name] == version else { throw Issue.dependency(name) }
            }
        }
    }

    // Some publishers provide a standalone browser script. Run it only when the
    // module is imported. Keep the original bytes and verify them before use.
    private static func browserModule(_ bytes: Data, names: [String]) throws -> Data {
        guard !names.isEmpty, names.count <= 256, Set(names).count == names.count,
              names.allSatisfy({ name in
                  !name.isEmpty && name.utf8.count <= 128 && name != "default" &&
                  name.utf8.enumerated().allSatisfy { i, c in
                      (65...90).contains(c) || (97...122).contains(c) ||
                      c == 36 || c == 95 || (i > 0 && (48...57).contains(c))
                  }
              }) else { throw Issue.invalid }
        var result = Data("(function(){\n".utf8)
        result.append(bytes)
        result.append(Data("\n}).call(globalThis);\n".utf8))
        for (i,name) in names.enumerated() {
            let line = """
            const ivExport\(i) = globalThis["\(name)"];
            if (ivExport\(i) === undefined) throw Error("Missing browser export: \(name)");
            export { ivExport\(i) as \(name) };

            """
            result.append(Data(line.utf8))
        }
        result.append(Data("export default ivExport0;\n".utf8))
        return result
    }

    var mapTag: String {
        get throws {
            if imports.isEmpty { return "" }
            let bytes = try JSONSerialization.data(withJSONObject: ["imports": imports],
                                                    options: [.sortedKeys, .withoutEscapingSlashes])
            return "<script type=\"importmap\">" + String(decoding: bytes, as: UTF8.self) + "</script>"
        }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func valid(name: String, version: String) -> Bool {
        name.utf8.count <= 256 && version.utf8.count <= 128 &&
            safe(name) && safe(version) && !version.contains("/")
    }

    static func safe(_ text: String) -> Bool {
        let valid = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.@+")
        return !text.isEmpty && text.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && !$0.hasPrefix(".") && $0.unicodeScalars.allSatisfy(valid.contains)
        }
    }

    static func read(_ path: String, in directory: URL, maxBytes: Int = 64 * 1024 * 1024) throws -> Data {
        let file = directory.appendingPathComponent(path)
        guard file.resolvingSymlinksInPath().path == file.path else { throw Issue.missing }
        let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.missing }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_size > 0, st.st_size <= maxBytes,
              let data = try stream.read(upToCount: Int(st.st_size)), data.count == st.st_size else { throw Issue.missing }
        return data
    }
}
