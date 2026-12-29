import Foundation

/// Reads real sizes out of the words on a product page.
public struct Sizes: Equatable, Sendable {
    /// Metres. Only what the page labels.
    public var height: Float?
    /// The longest side mentioned, in metres.
    public var longest: Float

    /// `16"D x 16"W x 61"H`, `40 x 40 x 155 cm`, `Height: 61 inches`. Nil when there's nothing usable.
    public init?(_ text: String) {
        let unit = #"(?:["”″]|''|inches|inch|in\b\.?|cm\b|mm\b|feet|ft\b|m\b)"#, number = #"\d{1,4}(?:[.,]\d{1,2})?"#
        let text = text.lowercased().replacingOccurrences(of: "×", with: "x")
        func metres(_ n: String, _ u: String) -> Float? {
            guard let v = Float(n.replacingOccurrences(of: ",", with: ".")) else { return nil }
            let k: Float = switch u.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) {
            case "cm": 0.01
            case "mm": 0.001
            case "m": 1
            case "feet", "ft": 0.3048
            default: 0.0254
            }
            // Smaller or bigger than this is a screw or a house, not the thing in the picture.
            return (0.03...6).contains(v * k) ? v * k : nil
        }
        func all(_ pattern: String) -> [[String]] {
            guard let r = try? NSRegularExpression(pattern: pattern) else { return [] }
            return r.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
                (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
            }
        }
        // Sides joined by x. The unit may come only once, at the end.
        let side = "(\(number))\\s*(\(unit)?)\\s*([hwdl]?)\\b\\.?"
        for m in all("\(side)\\s*x\\s*\(side)(?:\\s*x\\s*\(side))?\\s*(\(unit)?)") {
            let sides = [(m[1], m[2], m[3]), (m[4], m[5], m[6]), (m[7], m[8], m[9])].filter { !$0.0.isEmpty }
            guard let u = ([m[10]] + sides.map(\.1)).first(where: { !$0.isEmpty }) else { continue }
            let long = sides.compactMap { metres($0.0, $0.1.isEmpty ? u : $0.1) }
            guard long.count == sides.count, let most = long.max() else { continue }
            height = sides.first { $0.2 == "h" }.flatMap { metres($0.0, $0.1.isEmpty ? u : $0.1) }
            longest = most
            return
        }
        for m in all("height[^\\d\\n]{0,14}(\(number))\\s*(\(unit))") + all("(\(number))\\s*-?(\(unit))\\s*(?:tall|high|h\\b)") {
            guard let h = metres(m[1], m[2]) else { continue }
            height = h
            longest = h
            return
        }
        return nil
    }
}
