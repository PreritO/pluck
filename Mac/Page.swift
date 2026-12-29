import AppKit
import PluckCore

/// The page as pictures: everything but the objects, and the objects alone. The phone finds the laptop
/// by looking for the two combined.
struct Page {
    var empty: CGImage
    var objects: CGImage
    /// Where each card is, 0 to 1 from the top left.
    var rects: [UUID: CGRect]
    /// Where each shelf's name is, the same way.
    var tabs: [CGRect] = []

    @MainActor static func draw(_ cards: [Card], shelves: [String], active: Int, size: CGSize) -> Page? {
        let k: CGFloat = min(2, 3000 / size.width), w = size.width, h = size.height, u = min(w, h * 1.5) / 100
        let cols = cards.count <= 1 ? 1 : cards.count <= 4 ? 2 : 3, rows = max(1, Int(ceil(Double(cards.count) / Double(cols))))
        let left = w * (cols == 3 ? 0.27 : 0.36), bar = u * 5.6, gap = u * 1.8, label = u * 3.6, margin = u * 3
        let side = min((w - left - margin - gap * CGFloat(cols - 1)) / CGFloat(cols), (h - margin * 2 - bar - (label + gap * 0.5) * CGFloat(rows)) / CGFloat(rows))
        guard side > 20 else { return nil }
        let gridW = side * CGFloat(cols) + gap * CGFloat(cols - 1), gridH = (side + label) * CGFloat(rows) + gap * 0.5 * CGFloat(rows - 1)
        let x0 = w - margin - gridW, y0 = bar + (h - bar - gridH) / 2
        // Shelf names run along the top, ending where the pictures end.
        var tabFont = NSFont.systemFont(ofSize: u * 1.9, weight: .bold)
        func wide(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: tabFont]).width + u * 2.4 }
        let room = w - left - margin, total = shelves.map(wide).reduce(0, +)
        if total > room { tabFont = .systemFont(ofSize: u * 1.9 * room / total, weight: .bold) }
        var tabs: [CGRect] = [], tx = w - margin - shelves.map(wide).reduce(0, +)
        for s in shelves { tabs.append(CGRect(x: tx, y: y0 - u * 5, width: wide(s), height: u * 3.4)); tx += wide(s) }
        var frames: [UUID: CGRect] = [:]
        for (i, c) in cards.enumerated() {
            frames[c.id] = CGRect(x: x0 + CGFloat(i % cols) * (side + gap), y: y0 + CGFloat(i / cols) * (side + label + gap * 0.5), width: side, height: side)
        }

        func layer(_ body: @escaping (CGContext) -> Void) -> CGImage? {
            Cutout.canvas(Int(w * k), Int(h * k)) { c in
                c.scaleBy(x: k, y: k)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
                body(c)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        // Frames count from the top, Core Graphics from the bottom.
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height) }
        func write(_ s: String, _ font: NSFont, _ color: NSColor, in r: CGRect, line: CGFloat = 1) {
            let p = NSMutableParagraphStyle()
            p.lineHeightMultiple = line
            p.lineBreakMode = .byWordWrapping
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p, .kern: -font.pointSize * 0.02])
                .draw(with: up(r), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        let ink = NSColor(srgbRed: 0.12, green: 0.10, blue: 0.09, alpha: 1)
        let empty = layer { c in
            c.setFillColor(CGColor(srgbRed: 0.955, green: 0.93, blue: 0.885, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            // A big uneven shape behind the title: gives the phone something no other page has.
            c.setFillColor(CGColor(srgbRed: 0.93, green: 0.45, blue: 0.25, alpha: 1))
            let r = left * 0.62
            c.fillEllipse(in: CGRect(x: -r * 0.55, y: -r * 0.6, width: r * 1.7, height: r * 1.7))
            c.setFillColor(CGColor(srgbRed: 0.12, green: 0.10, blue: 0.09, alpha: 1))
            c.fillEllipse(in: CGRect(x: r * 0.72, y: r * 0.62, width: r * 0.34, height: r * 0.34))
            let text = x0 - margin * 2
            write("Pull\none\nout.", .systemFont(ofSize: min(text * 0.34, h * 0.17), weight: .black), ink, in: CGRect(x: margin, y: margin * 1.1, width: text, height: h * 0.6), line: 0.84)
            write("Drop any photo\nhere to add it.", .systemFont(ofSize: u * 2.1, weight: .bold), ink, in: CGRect(x: margin, y: h - margin - u * 5.4, width: text, height: u * 5.6))
            for (i, name) in shelves.enumerated() {
                if i == active {
                    c.setFillColor(ink.cgColor)
                    c.addPath(CGPath(roundedRect: up(tabs[i]), cornerWidth: u * 1.7, cornerHeight: u * 1.7, transform: nil))
                    c.fillPath()
                }
                let paper = NSColor(srgbRed: 0.955, green: 0.93, blue: 0.885, alpha: 1), high = tabFont.ascender - tabFont.descender
                write(name, tabFont, i == active ? paper : ink, in: tabs[i].insetBy(dx: u * 1.2 - 1, dy: (tabs[i].height - high * 1.05) / 2))
            }
            for card in cards {
                guard let f = frames[card.id] else { continue }
                c.saveGState()
                c.addPath(CGPath(roundedRect: up(f), cornerWidth: u * 1.2, cornerHeight: u * 1.2, transform: nil))
                c.clip()
                c.draw(card.cutout.empty, in: up(f))
                c.restoreGState()
                let row = CGRect(x: f.minX, y: f.maxY + u * 0.7, width: f.width, height: label)
                write(card.name, .systemFont(ofSize: u * 1.7, weight: .bold), ink, in: CGRect(x: row.minX, y: row.minY, width: row.width * 0.62, height: u * 2.3))
                if let s = card.size {
                    let t = Self.label(max(s.x, s.z), s.y, guess: card.folder != nil), font = NSFont.systemFont(ofSize: u * 1.5, weight: .medium)
                    let tw = (t as NSString).size(withAttributes: [.font: font]).width
                    write(t, font, ink.withAlphaComponent(0.6), in: CGRect(x: row.maxX - tw, y: row.minY + u * 0.2, width: tw + 4, height: u * 2.3))
                }
            }
        }
        let objects = layer { c in for card in cards { if let f = frames[card.id] { c.draw(card.cutout.object, in: up(f)) } } }
        guard let empty, let objects else { return nil }
        return Page(empty: empty, objects: objects, rects: frames.mapValues { CGRect(x: $0.minX / w, y: $0.minY / h, width: $0.width / w, height: $0.height / h) },
                    tabs: tabs.map { CGRect(x: $0.minX / w, y: $0.minY / h, width: $0.width / w, height: $0.height / h) })
    }

    /// Sizes of your photos are Claude's estimate, so they're rounded and say so.
    static func label(_ w: Float, _ h: Float, guess: Bool) -> String {
        guard guess else { return String(format: "%.2f × %.2f m", w, h) }
        let step: Float = max(w, h) < 0.3 ? 1 : 5
        func cm(_ v: Float) -> Int { Int(max((v * 100 / step).rounded() * step, step)) }
        return "about \(cm(w)) × \(cm(h)) cm"
    }

    var whole: CGImage? {
        Cutout.canvas(empty.width, empty.height) { c in
            let r = CGRect(x: 0, y: 0, width: empty.width, height: empty.height)
            c.draw(empty, in: r)
            c.draw(objects, in: r)
        }
    }

    func jpeg() -> Data? {
        whole.map { Maker.shrink($0, to: 1800) }.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.88]) }
    }
}
