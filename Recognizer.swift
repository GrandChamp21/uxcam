import Foundation
import Vision
import CoreGraphics
import UIKit

/// Finds the 5 dealt cards and the Ultimate X multipliers in a photo of the game screen.
struct Recognition {
    var cards: [Int]            // 5 card codes, left to right, or empty if not found
    var multipliers: [Int]      // multiplier labels found next to the hands (e.g. [2, 12])
}

final class Recognizer {
    private struct Token { let text: String; let rect: CGRect } // rect in image pixels, origin top-left

    // MARK: entry point
    func recognize(_ image: CGImage) -> Recognition {
        let tokens = readText(image)
        let cards = findCards(tokens, in: image)
        let mults = findMultipliers(tokens)
        return Recognition(cards: cards, multipliers: mults)
    }

    // MARK: text
    private func readText(_ image: CGImage) -> [Token] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.minimumTextHeight = 0.015
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        try? handler.perform([req])
        let W = CGFloat(image.width), H = CGFloat(image.height)
        var out: [Token] = []
        for obs in req.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            let s = cand.string
            // split into whitespace-separated words, each with its own box
            var start = s.startIndex
            while start < s.endIndex {
                while start < s.endIndex, s[start].isWhitespace { start = s.index(after: start) }
                if start >= s.endIndex { break }
                var end = start
                while end < s.endIndex, !s[end].isWhitespace { end = s.index(after: end) }
                let word = String(s[start..<end])
                if let box = try? cand.boundingBox(for: start..<end)?.boundingBox {
                    let r = CGRect(x: box.minX * W, y: (1 - box.maxY) * H, width: box.width * W, height: box.height * H)
                    out.append(Token(text: word, rect: r))
                }
                start = end
            }
        }
        return out
    }

    // MARK: cards
    private func rankIndex(_ raw: String) -> Int? {
        var t = raw.uppercased().filter { !"♠♥♦♣♤♡♢♧".contains($0) }
        t = t.replacingOccurrences(of: "IO", with: "10").replacingOccurrences(of: "1O", with: "10")
            .replacingOccurrences(of: "LO", with: "10").replacingOccurrences(of: "T", with: "10")
        if t == "0" || t == "O" { return nil }
        return Engine.ranks.firstIndex(of: t)
    }

    private func findCards(_ tokens: [Token], in image: CGImage) -> [Int] {
        let cands = tokens.compactMap { t -> (Int, CGRect)? in
            guard let r = rankIndex(t.text) else { return nil }
            return (r, t.rect)
        }
        guard cands.count >= 5 else { return [] }
        // The dealt cards are the biggest row of 5 rank labels of similar size.
        var best: [(Int, CGRect)] = []
        var bestH: CGFloat = 0
        for c in cands {
            let h = c.1.height
            let row = cands.filter { abs($0.1.height - h) < 0.3 * h && abs($0.1.midY - c.1.midY) < 0.6 * h }
            guard row.count >= 5 else { continue }
            let meanH = row.map { $0.1.height }.reduce(0, +) / CGFloat(row.count)
            if meanH > bestH { bestH = meanH; best = row }
        }
        guard best.count >= 5 else { return [] }
        // drop overlapping duplicates, keep the 5 tallest, then left to right
        var picked: [(Int, CGRect)] = []
        for c in best.sorted(by: { $0.1.height > $1.1.height }) where !picked.contains(where: { $0.1.intersects(c.1) }) {
            picked.append(c)
            if picked.count == 5 { break }
        }
        guard picked.count == 5 else { return [] }
        picked.sort { $0.1.minX < $1.1.minX }
        var codes: [Int] = []
        for (rank, rect) in picked {
            guard let suit = SuitClassifier.shared.suit(near: rect, in: image) else { return [] }
            let code = rank * 4 + suit
            if codes.contains(code) { return [] }
            codes.append(code)
        }
        return codes
    }

    // MARK: multipliers ("2X", "12x", "x4" ...)
    private func findMultipliers(_ tokens: [Token]) -> [Int] {
        let valid: Set<Int> = [2, 3, 4, 6, 7, 12]
        let ms = tokens.compactMap { t -> (Int, CGRect)? in
            let s = t.text.uppercased().replacingOccurrences(of: "×", with: "X")
            let digits = s.filter(\.isNumber)
            guard s.contains("X"), s.count <= 4, let v = Int(digits), valid.contains(v) else { return nil }
            return (v, t.rect)
        }
        guard !ms.isEmpty else { return [] }
        // Ultimate X shows one label per hand, stacked in a column. Take the largest column of 1-3 labels.
        var best: [(Int, CGRect)] = []
        for m in ms {
            let col = ms.filter { abs($0.1.midX - m.1.midX) < 1.5 * m.1.height && abs($0.1.height - m.1.height) < 0.35 * m.1.height }
            if col.count <= 3 && col.count > best.count { best = col }
        }
        return best.map { $0.0 }
    }
}

/// Works out a card's suit from the pixels around its rank label: colour first, then shape.
final class SuitClassifier {
    static let shared = SuitClassifier()
    private let size = 20
    private lazy var templates: [[Bool]] = ["suit.spade.fill", "suit.heart.fill", "suit.diamond.fill", "suit.club.fill"].map { renderTemplate($0) }

    private enum Ink { case red, black, blue, green }

    func suit(near rank: CGRect, in image: CGImage) -> Int? {
        let W = CGFloat(image.width), H = CGFloat(image.height)
        // the suit pip sits just below (corner index) or beside the rank; look in a box around and under it
        let h = rank.height, w = max(rank.width, h * 0.7)
        let area = CGRect(x: rank.minX - w * 0.5, y: rank.minY - h * 0.1, width: w * 2.0, height: h * 2.4)
            .intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard area.width > 8, area.height > 8, let px = Pixels(image, area) else { return nil }

        let bg = px.borderColor()
        let bgSat = bg.max - bg.min
        var inkMask = [Bool](repeating: false, count: px.w * px.h)
        var rs = 0.0, gs = 0.0, bs = 0.0, n = 0.0
        for y in 0..<px.h { for x in 0..<px.w {
            let c = px.at(x, y)
            if abs(c.r - bg.r) + abs(c.g - bg.g) + abs(c.b - bg.b) > 0.45 {
                inkMask[y * px.w + x] = true; rs += c.r; gs += c.g; bs += c.b; n += 1
            }
        }}
        guard n > 10 else { return nil }
        // On a coloured card (white rank on red/blue/green/black) the card colour tells the suit's colour.
        let colour: (r: Double, g: Double, b: Double) = bgSat > 0.25 || (bg.r + bg.g + bg.b) / 3 < 0.25
            ? (bg.r, bg.g, bg.b) : (rs / n, gs / n, bs / n)
        let ink = classify(colour)

        // Shape: the pip is the ink below the rank label.
        let rankBottom = Int((rank.maxY - area.minY) / area.height * CGFloat(px.h))
        var minX = px.w, minY = px.h, maxX = -1, maxY = -1
        for y in min(max(0, rankBottom), px.h)..<px.h { for x in 0..<px.w where inkMask[y * px.w + x] {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }}
        var shapeScores = [0.0, 0.0, 0.0, 0.0]
        if maxX > minX + 2, maxY > minY + 2 {
            let glyph = resample(inkMask, px.w, minX, minY, maxX, maxY)
            shapeScores = templates.map { iou(glyph, $0) }
        }
        switch ink {
        case .blue: return 2
        case .green: return 3
        case .red: return shapeScores[1] >= shapeScores[2] ? 1 : 2
        case .black: return shapeScores[0] >= shapeScores[3] ? 0 : 3
        }
    }

    private func classify(_ c: (r: Double, g: Double, b: Double)) -> Ink {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b)
        if mx - mn < 0.18 { return .black }
        if c.r == mx { return .red }
        if c.b == mx { return .blue }
        return .green
    }

    private func resample(_ m: [Bool], _ w: Int, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> [Bool] {
        var out = [Bool](repeating: false, count: size * size)
        for y in 0..<size { for x in 0..<size {
            let sx = x0 + (x * (x1 - x0 + 1)) / size, sy = y0 + (y * (y1 - y0 + 1)) / size
            out[y * size + x] = m[sy * w + sx]
        }}
        return out
    }

    private func iou(_ a: [Bool], _ b: [Bool]) -> Double {
        var i = 0, u = 0
        for k in 0..<a.count { if a[k] && b[k] { i += 1 }; if a[k] || b[k] { u += 1 } }
        return u == 0 ? 0 : Double(i) / Double(u)
    }

    private func renderTemplate(_ symbol: String) -> [Bool] {
        let cfg = UIImage.SymbolConfiguration(pointSize: 80, weight: .regular)
        guard let img = UIImage(systemName: symbol, withConfiguration: cfg)?.withTintColor(.black, renderingMode: .alwaysOriginal) else {
            return [Bool](repeating: false, count: size * size)
        }
        let r = UIGraphicsImageRenderer(size: img.size)
        let drawn = r.image { ctx in UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: img.size)); img.draw(at: .zero) }
        guard let cg = drawn.cgImage, let px = Pixels(cg, CGRect(x: 0, y: 0, width: cg.width, height: cg.height)) else {
            return [Bool](repeating: false, count: size * size)
        }
        var mask = [Bool](repeating: false, count: px.w * px.h)
        var minX = px.w, minY = px.h, maxX = 0, maxY = 0
        for y in 0..<px.h { for x in 0..<px.w where px.at(x, y).r < 0.5 {
            mask[y * px.w + x] = true; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }}
        return resample(mask, px.w, minX, minY, maxX, maxY)
    }
}

/// RGBA pixels of a region, downscaled to at most ~80 px on the long side.
struct Pixels {
    let w: Int, h: Int
    private let data: [UInt8]

    init?(_ image: CGImage, _ rect: CGRect) {
        guard let crop = image.cropping(to: rect.integral) else { return nil }
        let scale = min(1, 80 / CGFloat(max(crop.width, crop.height)))
        let lw = max(4, Int(CGFloat(crop.width) * scale)), lh = max(4, Int(CGFloat(crop.height) * scale))
        var buf = [UInt8](repeating: 0, count: lw * lh * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: lw, height: lh, bitsPerComponent: 8, bytesPerRow: lw * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: lw, height: lh))
            return true
        }
        guard ok else { return nil }
        w = lw; h = lh; data = buf
    }

    /// Colour at (x, y) with y measured from the top, components 0...1.
    func at(_ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double) {
        let i = (y * w + x) * 4 // CGContext rows start at the top for this bitmap
        return (Double(data[i]) / 255, Double(data[i + 1]) / 255, Double(data[i + 2]) / 255)
    }

    /// Median-ish colour of the region's outer border: the card's background.
    func borderColor() -> (r: Double, g: Double, b: Double, max: Double, min: Double) {
        var rs: [Double] = [], gs: [Double] = [], bs: [Double] = []
        for x in 0..<w { for y in [0, h - 1] { let c = at(x, y); rs.append(c.r); gs.append(c.g); bs.append(c.b) } }
        for y in 0..<h { for x in [0, w - 1] { let c = at(x, y); rs.append(c.r); gs.append(c.g); bs.append(c.b) } }
        let med = { (a: [Double]) -> Double in a.sorted()[a.count / 2] }
        let r = med(rs), g = med(gs), b = med(bs)
        return (r, g, b, max(r, g, b), min(r, g, b))
    }
}
