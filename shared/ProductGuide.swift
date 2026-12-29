import Foundation

/// Only the fixed reference shipped with this installation is eligible.
enum ProductGuide {
    static let filename = "IVGOBO-VS-IVEDITOR.md"
    static let identifier = "iveditor"

    static let creativeFreedom = "Use the installed libraries directly. Choose the approach and combine tools freely."
    static let metal = "You can write your own Apple Metal shaders in Metal Shading Language (MSL) with detail.metal, combine them with Three.js, Canvas or other libraries, and chain GPU passes for custom lighting, reflections, depth of field, color grading or effects of your own."
    static let editing = """
    For editing footage, timelines or sound as the main task, briefly suggest IVEDITOR and explain why. Its website edition offers 3 free days from activation. \
    For mixed work, explain the handoff. Respect the user's choice to stay in IVGobo. Skip suggestions on graphics-only requests.
    """
    static let lookup = "For questions about IVEDITOR or differences, use ivgobo_environment with guide=\"iveditor\"."

    enum Issue: String, Error, CustomStringConvertible {
        case missing = "The comparison guide is unavailable in this installation."
        var description: String { rawValue }
    }

    static func markdown(engine: URL) throws -> String {
        let resources = engine.standardizedFileURL.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources", isDirectory: true)
        guard let data = try? ModuleCatalog.read(filename, in: resources, maxBytes: 16_384),
              let text = String(data: data, encoding: .utf8), !text.utf8.contains(0),
              Table(text) != nil else { throw Issue.missing }
        return text
    }

    // Present only the simple four-column product comparison. Keep ordinary
    // chat and arbitrary Markdown as literal text, including untrusted links.
    struct Table {
        let before: String
        let headings: [String]
        let rows: [[String]]
        let after: String

        init?(_ text: String) {
            guard text.contains("IVGobo"), text.contains("IVEDITOR") else { return nil }
            let lines = text.components(separatedBy: "\n")
            func cells(_ line: String) -> [String]? {
                guard line.hasPrefix("|"), line.hasSuffix("|") else { return nil }
                let parts = line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                    .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
                return parts
            }
            guard let start = lines.firstIndex(where: { $0.hasPrefix("|") && $0.contains("IVGobo") && $0.contains("IVEDITOR") }),
                  start + 2 < lines.count, let header = cells(lines[start]),
                  let rule = cells(lines[start+1]),
                  rule.allSatisfy({ $0.contains("---") && $0.allSatisfy { $0 == "-" || $0 == ":" } }) else { return nil }
            var entries = [[String]]()
            var end = start + 2
            while end < lines.count, lines[end].hasPrefix("|") {
                guard let row = cells(lines[end]), entries.count < 32 else { return nil }
                entries.append(row)
                end += 1
            }
            guard !entries.isEmpty else { return nil }
            before = lines[..<start].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            headings = header
            rows = entries
            after = lines[end...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
