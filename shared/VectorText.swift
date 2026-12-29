import Foundation
import CoreText

/// One shaped line. Outlines are relative to each glyph origin, in SVG coordinates.
/// Keep Core Text's positions and UTF-16 indices, including ligatures and RTL runs.
enum VectorText {
    struct Issue: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    static func layout(_ args: [String: Any], directory: URL? = nil,
                       selected: [String:String]? = nil) throws -> [String: Any] {
        guard Set(args.keys).isSubset(of: ["text", "font", "fontFile", "size", "ligatures"]),
              args["fontFile"] == nil || (args["fontFile"] is String && args["font"] == nil),
              let text = args["text"] as? String, (1...1024).contains(text.utf16.count),
              text.rangeOfCharacter(from: .newlines) == nil, !text.utf8.contains(0),
              let name = (args["font"] ?? "Helvetica") as? String, (1...255).contains(name.utf8.count),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              let number = (args["size"] ?? 100) as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let size = Int(exactly: number), (1...4096).contains(size),
              let ligatures = (args["ligatures"] ?? true) as? NSNumber,
              CFGetTypeID(ligatures) == CFBooleanGetTypeID() else {
            throw Issue("Expected one line of 1–1024 UTF-16 units, font or fontFile, integer size 1–4096 and optional boolean ligatures.")
        }
        let font: CTFont
        if let file = args["fontFile"] as? String {
            try LocalMedia.validate(file)
            guard let directory, LocalMedia.kind(file) == "font", selected == nil || selected?[file] != nil
            else { throw Issue("Select a project TTF or OTF in media.") }
            let url = directory.appendingPathComponent(file)
            let revision = try selected?[file] ?? LocalMedia.stamp(url)
            let data = try LocalMedia.resource(url,kind:"font",revision:revision)
            guard let provider = CGDataProvider(data:data as CFData), let face = CGFont(provider)
            else { throw Issue("Cannot read the selected font.") }
            font = CTFontCreateWithGraphicsFont(face, CGFloat(size), nil, nil)
        } else {
            font = CTFontCreateWithNameAndOptions(name as CFString, CGFloat(size), nil, .preventAutoActivation)
        }
        let base = CTFontCopyPostScriptName(font) as String
        guard args["fontFile"] != nil || base.caseInsensitiveCompare(name) == .orderedSame else {
            throw Issue("Font unavailable. Use an installed PostScript name, for example Helvetica-Bold.")
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTLigatureAttributeName as String): ligatures.boolValue ? 1 : 0
        ]))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        var glyphs = [[String: Any]]()
        var budget = 2 * 1024 * 1024
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let actual = attributes[kCTFontAttributeName] as! CTFont
            let postscript = CTFontCopyPostScriptName(actual) as String
            var ids = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            let all = CFRange(location: 0, length: count)
            CTRunGetGlyphs(run, all, &ids)
            CTRunGetPositions(run, all, &positions)
            CTRunGetAdvances(run, all, &advances)
            CTRunGetStringIndices(run, all, &indices)
            var paths = [CGGlyph:String]()
            for i in ids.indices {
                let glyph = ids[i]
                let path = paths[glyph] ?? outline(actual, glyph)
                paths[glyph] = path
                budget -= path.utf8.count + postscript.utf8.count + 160
                guard budget >= 0 else { throw Issue("Too many path points. Split the text into shorter lines.") }
                glyphs.append(["id": Int(glyph), "font": postscript, "index": indices[i],
                               "x": positions[i].x, "y": -positions[i].y, "advance": advances[i].width, "d": path])
            }
        }
        return ["font": base, "size": size, "width": width, "ascent": ascent, "descent": descent,
                "leading": leading, "glyphs": glyphs]
    }

    private static func outline(_ font: CTFont, _ id: CGGlyph) -> String {
        guard id != 0, let path = CTFontCreatePathForGlyph(font, id, nil) else { return "" }
        func number(_ v: CGFloat) -> String {
            let n = (v * 1000).rounded() / 1000
            if let i = Int(exactly: n) { return String(i) }
            return String(Double(n))
        }
        var d = ""
        path.applyWithBlock { pointer in
            let item = pointer.pointee
            func point(_ i: Int) -> String {
                let p = item.points[i]
                return number(p.x) + " " + number(-p.y)
            }
            switch item.type {
            case .moveToPoint: d += "M" + point(0)
            case .addLineToPoint: d += "L" + point(0)
            case .addQuadCurveToPoint: d += "Q" + point(0) + " " + point(1)
            case .addCurveToPoint: d += "C" + point(0) + " " + point(1) + " " + point(2)
            case .closeSubpath: d += "Z"
            @unknown default: break
            }
        }
        return d
    }
}
