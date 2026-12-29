import Foundation

/// Recover a vertical translation when a sidebar, scrollbar or animation changes
/// every full-width row. A single moving widget is never sufficient evidence.
struct LiveScrollMotion {
    struct Seam {
        let shift: Int
        let footer: Int
        var support = 0
    }

    private static let columns = 6
    private static let samples = 16

    static func match(_ old: ScrollingPixels, _ new: ScrollingPixels) -> Seam? {
        guard old.width == new.width, old.height == new.height,
              old.width >= samples * columns, old.height >= 48 else { return nil }
        var estimates: [Seam] = []
        for column in 0..<columns {
            if Task.isCancelled { return nil }
            let a = Strip(old, column: column), b = Strip(new, column: column)
            if let seam = a.translation(to: b) { estimates.append(seam) }
        }
        // A sidebar may have its own displacement. A three-to-one consensus
        // can outvote it; two equally plausible scrolling panes cannot.
        let groups = Dictionary(grouping: estimates, by: \.shift)
        guard let (shift, agreement) = groups.max(by: { $0.value.count < $1.value.count }),
              shift >= 0, agreement.count >= 2,
              let footer = agreement.map(\.footer).min() else { return nil }
        // A stationary navigation column can occupy a third of the selection.
        // Only discount stationary votes if a majority of ALL strips moved
        // together. Two competing scrolling panes must still fail consensus.
        let stationary = groups[0]?.count ?? 0
        let ignored = shift > 0 && agreement.count > columns / 2 ? stationary : 0
        guard agreement.count * 4 >= (estimates.count - ignored) * 3 else { return nil }
        return Seam(shift: shift, footer: footer, support: agreement.count)
    }

    private struct Strip {
        let values: [Int]
        let keys: [UInt64]

        init(_ image: ScrollingPixels, column: Int) {
            // Encode horizontal contrast, not absolute color. Three adjacent
            // rows form a landmark. Repeated landmarks are excluded below.
            let xs = (0..<samples).map { (column * samples + $0) * image.width / (columns * samples) }
            var values = [Int](), keys = [UInt64]()
            values.reserveCapacity(samples * image.height)
            keys.reserveCapacity(image.height)
            var key: UInt64 = 0
            for y in 0..<image.height {
                var previous = 0
                for x in xs {
                    let i = (y * image.width + x) * 4
                    let value = (Int(image.rgba[i]) + 2 * Int(image.rgba[i + 1]) + Int(image.rgba[i + 2])) / 4
                    values.append(value)
                    key = (key << 1) | (abs(previous - value) > 24 ? 1 : 0)
                    previous = value
                }
                keys.append(key & 0xffff_ffff_ffff)
            }
            self.values = values
            self.keys = keys
        }

        private func landmarks() -> [UInt64: Int] {
            var unique: [UInt64: Int] = [:]
            for y in 2..<keys.count {
                let key = keys[y]
                unique[key] = unique[key] == nil ? y : -1
            }
            return unique
        }

        func translation(to next: Strip) -> Seam? {
            let old = landmarks(), new = next.landmarks()
            if zip(values, next.values).allSatisfy({ abs($0 - $1) <= 8 }),
               old.values.lazy.filter({ $0 >= 0 }).prefix(6).count == 6 {
                return Seam(shift: 0, footer: 0)
            }
            var votes: [Int: Int] = [:]
            for (key, y) in new where y >= 0 {
                guard let from = old[key], from >= 0, from != y else { continue }
                votes[from - y, default: 0] += 1
            }
            guard let (shift, count) = votes.max(by: { $0.value < $1.value }),
                  count >= 6, count * 4 >= votes.values.reduce(0, +) * 3 else { return nil }
            // Opposing motion must count against a proposed downward join.
            if shift < 0 { return Seam(shift: shift, footer: 0) }
            // Exclude stationary top/bottom rows. Validate the proposed offset
            // against all sampled pixels, not just the matching landmarks.
            func changed(_ i: Int) -> Bool { abs(values[i] - next.values[i]) > 12 }
            guard let first = values.indices.first(where: changed), let last = values.indices.last(where: changed) else { return nil }
            let top = first / samples, bottom = last / samples + 1
            let overlap = bottom - top - shift
            guard overlap >= max(24, keys.count / 6) else { return nil }
            var good = 0, bad = 0, start = bottom, end = top
            for y in top..<(bottom - shift) {
                if new[next.keys[y]] == y, old[next.keys[y]] == y + shift {
                    start = min(start, y); end = y
                }
                for i in (y * samples)..<((y + 1) * samples) {
                    if abs(values[i + shift * samples] - next.values[i]) > 8 { bad += 1 }
                    else if changed(i) { good += 1 }
                }
            }
            guard end - start >= overlap / 3, good >= 24, bad * 4 <= good else { return nil }
            return Seam(shift: shift, footer: keys.count - bottom)
        }
    }
}
