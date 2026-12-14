import Foundation

// The tuning panel's sliders (after FeedPrototype's `NewsFeedTuningView`): one share per row, always adding up to 1.

/// Row `index` takes `value` (0…1); the other rows share the rest in the proportions they had in `start`, the shares
/// when the finger came down, so pulling one row to 100 % and back gives the rest their old mix again. When the others
/// were all at 0 they split the rest evenly.
public func newsMixShares(start: [Double], index: Int, value: Double) -> [Double] {
    guard start.indices.contains(index) else {
        return start
    }
    let value = min(1.0, max(0.0, value))
    if start.count == 1 {
        return [1.0]
    }
    let othersBefore = 1.0 - start[index]
    var shares = start
    for other in shares.indices where other != index {
        shares[other] = othersBefore > 0.0001 ? start[other] * (1.0 - value) / othersBefore : (1.0 - value) / Double(shares.count - 1)
    }
    shares[index] = value
    return shares
}

/// Equal shares for `count` rows.
public func newsMixEvenShares(count: Int) -> [Double] {
    guard count > 0 else {
        return []
    }
    return Array(repeating: 1.0 / Double(count), count: count)
}

/// Whole percents that add up to exactly 100 (largest remainder): the rows show these.
public func newsMixPercents(_ shares: [Double]) -> [Int] {
    let total = shares.reduce(0.0, +)
    guard total > 0.0 else {
        return shares.map { _ in 0 }
    }
    let exact = shares.map { $0 / total * 100.0 }
    var percents = exact.map { Int(floor($0)) }
    var remaining = 100 - percents.reduce(0, +)
    let order = exact.indices.sorted(by: { lhs, rhs in
        let l = exact[lhs] - floor(exact[lhs])
        let r = exact[rhs] - floor(exact[rhs])
        return l != r ? l > r : lhs < rhs
    })
    var position = 0
    while remaining > 0 && !order.isEmpty {
        percents[order[position % order.count]] += 1
        remaining -= 1
        position += 1
    }
    return percents
}

/// The server's interest categories a mix turns on: a row at 5 % or more (the slider's first detent). The server's
/// feed takes a topic only on or off (`feed.setInterestCategories`).
public func newsMixSelectedTopics(ids: [Int32], shares: [Double]) -> [Int32] {
    return zip(ids, shares).filter { $0.1 >= 0.05 - 0.0001 }.map(\.0)
}
