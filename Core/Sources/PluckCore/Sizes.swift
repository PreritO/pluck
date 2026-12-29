import Foundation

/// Real sizes read out of the words on a product page. Metres.
public struct Sizes: Equatable, Sendable {
    /// Only what the page labels, or what a drawing on it points at.
    public var width: Float?
    public var height: Float?
    public var depth: Float?
    /// The longest side mentioned.
    public var longest: Float

    init(width: Float? = nil, height: Float? = nil, depth: Float? = nil, longest: Float? = nil) {
        (self.width, self.height, self.depth) = (width, height, depth)
        self.longest = longest ?? [width, height, depth].compactMap { $0 }.max() ?? 0
    }

    /// `16"D x 16"W x 61"H`, `40 x 40 x 155 cm`, `Height: 61 inches`. Nil when there's nothing usable.
    public init?(_ text: String) {
        guard let s = Self.best(in: text.components(separatedBy: "\n")) else { return nil }
        self = s
    }

    /// The size that belongs to the thing in the picture. Pages mention plenty of others: the box it ships in, the TV that
    /// fits on it, what other shoppers bought. `tall` is how tall the thing looks for its width, `usual` how big such things are.
    public static func best(in lines: [String], tall: Float? = nil, usual: Float? = nil) -> Sizes? {
        var found: [(size: Sizes, score: Float)] = []
        for (size, score) in candidates(lines.map(plain).joined(separator: "\n")) {
            var score = score
            if let tall, let h = size.height, let w = size.width {
                // From an angle both sides show, and from above some of the top does, so this is only a rough check.
                let real = h / w, flat = h / (w + 0.7 * (size.depth ?? 0))
                if tall > real * 2 || tall < flat * 0.6 { score -= 4 }
            }
            if let usual { score += (0.4...2.5).contains(size.longest / usual) ? 1 : -2 }
            // Said twice, it's more likely to be the point of the page.
            if let i = found.firstIndex(where: { abs($0.size.longest - size.longest) < 0.01 && ($0.size.height == nil || size.height == nil || abs($0.size.height! - size.height!) < 0.01) }) {
                let better = score > found[i].score ? size : found[i].size
                found[i] = (better, max(score, found[i].score) + 0.5)
            } else { found.append((size, score)) }
        }
        // The first of the best: pages put their own thing above everyone else's.
        guard let top = found.map(\.score).max(), top > 0 else { return nil }
        return found.first { $0.score == top }?.size
    }

    /// A line worth showing Claude, because it's about how big something is.
    public static func mentions(_ line: String) -> Bool { !candidates(plain(line)).isEmpty || !Self.all("\(number)\\s*\(unit)", in: plain(line)).isEmpty }

    // MARK: Drawings

    /// Words and where they are, in pixels from the top left.
    public struct Label: Sendable {
        public var text: String
        public var at: CGRect
        public init(_ text: String, at: CGRect) { self.text = text; self.at = at }
    }

    /// Product drawings have arrows with a bare size on them. One beside the thing is its height, one above or below its width.
    public static func drawn(_ labels: [Label], around thing: CGRect) -> Sizes? {
        let near = thing.insetBy(dx: -thing.width * 0.35, dy: -thing.height * 0.45)
        var across: [Float] = [], up: [Float] = [], round = false
        for l in labels where near.contains(CGPoint(x: l.at.midX, y: l.at.midY)) {
            // Nothing but the size, or it's a sentence about something else.
            guard let m = all("^\\W*(ø|dia\\.?|[hwdl]\\b:?)?\\s*(\(number))\\s*(\(unit))\\s*([hwdl]?)\\W*$", in: plain(l.text)).first, let size = metres(m[2], m[3]) else { continue }
            if m[1] == "ø" || m[1].hasPrefix("dia") { round = true; across.append(size); continue }
            switch m[1].first ?? m[4].first {
            case "h": up.append(size)
            case "w", "l": across.append(size)
            case "d": continue
            default:
                let beside = l.at.midY > thing.minY + thing.height * 0.1 && l.at.midY < thing.maxY - thing.height * 0.05
                    && (l.at.midX < thing.minX + thing.width * 0.08 || l.at.midX > thing.maxX - thing.width * 0.08)
                if beside { up.append(size) } else if l.at.midY < thing.minY + thing.height * 0.1 || l.at.midY > thing.maxY - thing.height * 0.1 { across.append(size) }
            }
        }
        // Smaller ones are its shelves and legs.
        guard let w = across.max(), let h = up.max() else { return nil }
        let tall = Float(thing.height / thing.width) / (h / w)
        guard (0.6...2).contains(tall) else { return nil }
        return Sizes(width: w, height: h, depth: round ? w : nil)
    }

    // MARK: Reading

    private static let unit = #"(?:"|inches|inch|in\b\.?|centimeters|centimetres|cm\b|mm\b|feet|foot|ft\b\.?|meters|metres|m\b)"#
    private static let number = #"\d{1,4}(?:[.,]\d{1,2})?(?:\s\d/\d{1,2})?"#

    /// One way of writing things: straight quotes, plain x, fractions as `1/2`, feet and inches as inches.
    private static func plain(_ s: String) -> String {
        var s = s.lowercased()
        for (a, b) in [("×", "x"), ("✕", "x"), ("”", "\""), ("“", "\""), ("″", "\""), ("’", "'"), ("′", "'"), ("''", "\""), ("½", " 1/2"), ("¼", " 1/4"), ("¾", " 3/4"),
                       ("⅛", " 1/8"), ("⅜", " 3/8"), ("⅝", " 5/8"), ("⅞", " 7/8"), ("⌀", "ø"), ("diameter", "dia")] { s = s.replacingOccurrences(of: a, with: b) }
        // Text recognition takes " for all sorts of things.
        s = s.replacingOccurrences(of: #"(?<=\d)(?:\*\*|\*|"\^|"\*)"#, with: "\"", options: .regularExpression)
        for m in all(#"(\d{1,2})\s*'\s*(\d{1,2}(?:\.\d)?)\s*""#, in: s) { s = s.replacingOccurrences(of: m[0], with: "\((Float(m[1]) ?? 0) * 12 + (Float(m[2]) ?? 0))\"") }
        // Furniture 13 feet and up isn't furniture, so that was a mark for inches.
        for m in all(#"(\d{1,3}(?:\.\d{1,2})?)'"#, in: s) { s = s.replacingOccurrences(of: m[0], with: (Float(m[1]) ?? 0) > 12 ? m[1] + "\"" : m[1] + " ft ") }
        return s
    }

    private static func metres(_ n: String, _ u: String) -> Float? {
        let bits = n.split(separator: " ")
        guard var v = Float(bits[0].replacingOccurrences(of: ",", with: ".")) else { return nil }
        if bits.count > 1 { let f = bits[1].split(separator: "/").compactMap { Float($0) }; if f.count == 2, f[1] > 0 { v += f[0] / f[1] } }
        let k: Float = switch u.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) {
        case "cm", "centimeters", "centimetres": 0.01
        case "mm": 0.001
        case "m", "meters", "metres": 1
        case "feet", "foot", "ft": 0.3048
        default: 0.0254
        }
        // Smaller or bigger than this is a screw or a house, not the thing in the picture.
        return (0.03...6).contains(v * k) ? v * k : nil
    }

    private static func all(_ pattern: String, in text: String) -> [[String]] { spots(pattern, in: text).map(\.groups) }
    private static func spots(_ pattern: String, in text: String) -> [(groups: [String], range: Range<String.Index>)] {
        guard let r = try? NSRegularExpression(pattern: pattern) else { return [] }
        return r.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            Range(m.range, in: text).map { whole in ((0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }, whole) }
        }
    }

    private static func candidates(_ text: String) -> [(Sizes, Float)] {
        var out: [(Sizes, Float)] = []
        /// The words leading up to something: the rest of its line, and the line before, where tables keep their labels.
        func before(_ r: Range<String.Index>) -> String {
            let lines = text[..<r.lowerBound].suffix(90).components(separatedBy: "\n")
            guard let mine = lines.last, mine.trimmingCharacters(in: .whitespaces).isEmpty, lines.count > 1, !lines[lines.count - 2].contains(where: \.isNumber) else { return lines.last ?? "" }
            return lines[lines.count - 2]
        }
        func trust(_ lead: String) -> Float {
            if lead.contains(/pack(ag|ed|ing)|shipping|carton|box |parcel/) { return -4 }
            if lead.contains(/seat|shelf|shelves|inside|interior|drawer|opening|clearance|cushion|cord|cable|mattress|fits|similar|also (like|bought|view)|compare|sponsored/) { return -3 }
            return lead.contains(/dimension|overall|size|measure/) ? 1.5 : 0
        }
        // Sides joined by x. The unit may come only once, at the end, and letters before or after each number, or listed first.
        let side = "([hwdl]?)\\b:?[ \\t]*(\(number))\\s*(\(unit)?)\\s*\\(?((?:height|width|depth|length|high|wide|deep|long|[hwdl])?)\\b\\)?\\.?"
        for (m, r) in spots("(?<![\\d.a-z])\(side)\\s*x\\s*\(side)(?:\\s*x\\s*\(side))?\\s*(\(unit)?)", in: text) {
            var sides: [(label: String, number: String, unit: String)] = []
            for i in [1, 5, 9] where !m[i + 1].isEmpty { sides.append((String((m[i].isEmpty ? m[i + 3] : m[i]).prefix(1)), m[i + 1], m[i + 2])) }
            let units: [String] = [m[13]] + sides.map { $0.unit }
            guard let u = units.first(where: { !$0.isEmpty }) else { continue }
            let lead = before(r)
            if sides.allSatisfy({ $0.label.isEmpty }), let order = all(#"\b([hwdl])\w*\s*x\s*([hwdl])\w*(?:\s*x\s*([hwdl])\w*)?\W*$"#, in: lead).last {
                for i in sides.indices where i + 1 < order.count { sides[i].label = order[i + 1] }
            }
            let long = sides.compactMap { metres($0.number, $0.unit.isEmpty ? u : $0.unit) }
            guard long.count == sides.count else { continue }
            func named(_ l: String) -> Float? { sides.firstIndex { $0.label == l }.map { long[$0] } }
            // Amazon calls the front to back of a chair its depth, others its length.
            let deep = named("d"), lengthwise = named("l"), wide = named("w") ?? lengthwise
            let s = Sizes(width: wide, height: named("h"), depth: deep ?? (named("w") != nil ? lengthwise : nil), longest: long.max())
            out.append((s, 1 + (long.count == 3 ? 1 : 0) + (s.height != nil ? 2 : 0) + trust(lead)))
        }
        // One at a time: `Height: 61 inches`, `70.9 inch wide`, `23.2" H`. The ones close together belong together.
        var singles: [(kind: Character, size: Float, line: Int, trust: Float)] = []
        func line(_ r: Range<String.Index>) -> Int { text[..<r.lowerBound].reduce(0) { $1 == "\n" ? $0 + 1 : $0 } }
        let after = "(?<![\\d.x])(?<!x )(\(number))[ \\t]*-?[ \\t]*(\(unit))[ \\t]*-?[ \\t]*(tall|high|height|wide|width|deep|depth|long|length|round|dia|[hwdl])\\b(?!\\s*x\\s*\\d)"
        for (m, r) in spots(after, in: text) { if let v = metres(m[1], m[2]) { singles.append((kind(m[3]), v, line(r), trust(before(r)))) } }
        for (m, r) in spots("\\b(height|width|depth|length|dia)\\b\\.?[^\\d\\n]{0,14}\\n?[^\\d\\n]{0,4}(\(number))\\s*(\(unit))(?!\\s*[hwdl]?\\s*x\\s*\\d)", in: text) {
            if let v = metres(m[2], m[3]) { singles.append((kind(m[1]), v, line(r), trust(before(r)))) }
        }
        func kind(_ w: String) -> Character { switch w { case "tall", "high", "height", "h": "h"; case "deep", "depth", "d": "d"; case "long", "length", "l": "l"; case "round", "dia": "o"; default: "w" } }
        singles.sort { $0.line < $1.line }
        var i = 0
        while i < singles.count {
            var group: [Character: Float] = [:], sure: Float = 0, last = singles[i].line
            while i < singles.count, singles[i].line - last <= 4, group[singles[i].kind] == nil || group[singles[i].kind] == singles[i].size {
                // Seat heights and cord lengths don't belong to any group.
                if singles[i].trust > -3 { group[singles[i].kind] = singles[i].size; sure = max(sure, singles[i].trust); last = singles[i].line }
                i += 1
            }
            if i < singles.count, singles[i].line - last <= 4, group[singles[i].kind] != nil, group[singles[i].kind] != singles[i].size, group.isEmpty { i += 1 }
            guard !group.isEmpty else { continue }
            let round = group["o"], s = Sizes(width: group["w"] ?? round ?? group["l"], height: group["h"], depth: group["d"] ?? round)
            // A length on its own is as likely to be a cord's.
            guard group.count > 1 || group["l"] == nil else { continue }
            out.append((s, Float(min(group.count, 3)) + (s.height != nil ? 1 : 0) - 0.5 + sure))
        }
        // `70.9" Mid Century TV Stand`, `Size: 70.9"`. Not the TV it's for.
        for (m, r) in spots("(?:^|\\n)\\W*(size\\W{0,3}|)(\(number))\\s*-?(\(unit))\\s*([a-z][^\\n]*|(?=\\n|$))", in: text) {
            guard let v = metres(m[2], m[3]), v > 0.1, !m[4].hasPrefix("x"), !(m[1].isEmpty && Finder.usualSize(saying: [m[4]]) == nil), m[4].prefixMatch(of: /(tv|television|screen|monitor|laptop)/) == nil else { continue }
            _ = r
            out.append((Sizes(longest: v), 1))
        }
        return out
    }
}
