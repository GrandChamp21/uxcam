import Foundation

// Deuces Wild Bonus (boosted paytable) with Ultimate X 3-play.
// Card = rank * 4 + suit. rank 0 = deuce ... 12 = ace. suit 0 = spades, 1 = hearts, 2 = diamonds, 3 = clubs.
enum Engine {
    static let ranks = ["2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K", "A"]
    static let suits = ["♠", "♥", "♦", "♣"]
    static let names = ["Royal flush", "Four deuces + ace", "Four deuces", "Royal flush with deuces", "Five aces",
                        "Five 3s, 4s, 5s", "Five 6s thru kings", "Straight flush", "Four of a kind", "Full house",
                        "Flush", "Straight", "Three of a kind", "Nothing"]
    static let pay: [Double] = [800, 400, 200, 25, 80, 40, 20, 13, 4, 3, 3, 1, 1, 0]
    static let mult: [Int] = [2, 2, 2, 2, 2, 2, 2, 12, 7, 6, 4, 3, 2, 1]
    // Worth of a next-hand multiplier, in bets per hand, from an exact analysis of all deals with this paytable.
    static let multWorth: [Int: Double] = [1: 0, 2: 0.9822, 3: 1.9666, 4: 2.9517, 6: 4.9247, 7: 5.9120, 12: 10.8493]
    static let totals = [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 30, 31, 36]

    static func label(_ c: Int) -> String { ranks[c >> 2] + suits[c & 3] }

    private static let straightMasks: [Int] = {
        var m = [(1 << 12) | (1 << 1) | (1 << 2) | (1 << 3)]
        for s in 2...10 {
            var x = 0
            for v in s...(s + 4) { let b = v - 2; if b >= 1 && b <= 12 { x |= 1 << b } }
            m.append(x)
        }
        return m
    }()

    /// Category index (0 = royal ... 13 = nothing) of a 5-card hand. `counts` is a 13-slot scratch buffer.
    @inline(__always)
    static func evaluate(_ cards: UnsafePointer<Int>, _ counts: UnsafeMutablePointer<Int>) -> Int {
        for r in 0..<13 { counts[r] = 0 }
        var d = 0, rm = 0, su = -1, fl = true, nd = 0
        for k in 0..<5 {
            let c = cards[k], r = c >> 2, s = c & 3
            if r == 0 { d += 1; continue }
            nd += 1; counts[r] += 1; rm |= 1 << r
            if su < 0 { su = s } else if s != su { fl = false }
        }
        if d == 4 { return (rm >> 12) & 1 == 1 ? 1 : 2 }
        var mx = 0, mr = 0, pairs = 0
        for r in 1..<13 {
            if counts[r] > mx { mx = counts[r]; mr = r }
            if counts[r] >= 2 { pairs += 1 }
        }
        let distinct = nd == rm.nonzeroBitCount
        var st = false
        if distinct { for m in straightMasks where rm & ~m == 0 { st = true; break } }
        let royal = fl && distinct && (rm & ~0x1F00) == 0
        if royal && d == 0 { return 0 }
        if mx + d >= 5 { return mr == 12 ? 4 : (mr <= 3 ? 5 : 6) }
        if royal { return 3 }
        if fl && st { return 7 }
        if mx + d >= 4 { return 8 }
        if (d == 0 && mx == 3 && pairs == 2) || (d == 1 && pairs == 2) { return 9 }
        if fl { return 10 }
        if st { return 11 }
        if mx + d >= 3 { return 12 }
        return 13
    }

    struct Hold {
        let mask: Int          // bit i set = keep card i
        let probs: [Double]    // chance of each final hand, per hand
        let pay: Double        // expected pay per hand at 1x, in bets
        let worth: Double      // expected worth of the next-hand multiplier, in bets
        var win: Double { 1 - probs[13] }
        func value(total: Int) -> Double { Double(total) * pay + 3 * worth } // all 3 hands, in bets per hand
    }

    /// All 32 holds for a 5-card hand. About 1.7 million draws; run off the main thread.
    static func analyze(_ hand: [Int]) -> [Hold] {
        precondition(hand.count == 5)
        let deck = (0..<52).filter { !hand.contains($0) }
        let n = deck.count
        let cards = UnsafeMutablePointer<Int>.allocate(capacity: 5)
        let scratch = UnsafeMutablePointer<Int>.allocate(capacity: 13)
        defer { cards.deallocate(); scratch.deallocate() }
        var out: [Hold] = []
        out.reserveCapacity(32)
        for h in 0..<32 {
            var k = 0
            for i in 0..<5 where h >> i & 1 == 1 { cards[k] = hand[i]; k += 1 }
            let need = 5 - k
            var counts = [Double](repeating: 0, count: 14)
            var total = 0.0
            if need == 0 {
                counts[evaluate(cards, scratch)] += 1; total = 1
            } else {
                var idx = Array(0..<need)
                while true {
                    for i in 0..<need { cards[k + i] = deck[idx[i]] }
                    counts[evaluate(cards, scratch)] += 1
                    total += 1
                    var i = need - 1
                    while i >= 0 && idx[i] == n - need + i { i -= 1 }
                    if i < 0 { break }
                    idx[i] += 1
                    var j = i + 1
                    while j < need { idx[j] = idx[j - 1] + 1; j += 1 }
                }
            }
            let p = counts.map { $0 / total }
            var pay = 0.0, worth = 0.0
            for c in 0..<14 { pay += p[c] * Engine.pay[c]; worth += p[c] * (multWorth[mult[c]] ?? 0) }
            out.append(Hold(mask: h, probs: p, pay: pay, worth: worth))
        }
        return out
    }

    static func ranked(_ holds: [Hold], total: Int) -> [Hold] {
        holds.sorted { $0.value(total: total) > $1.value(total: total) }
    }
}
