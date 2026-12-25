import Foundation

/// Keep new recommendations ahead of the previous session, including clips
/// found by paging past a refresh batch containing only text and photos.
struct ClipRefresh<ID: Hashable> {
    private var previous = Set<ID>()
    private var promoted: [ID] = []
    private(set) var pending = false

    mutating func begin(_ ids: [ID]) {
        self.previous = Set(ids)
        self.pending = true
    }

    mutating func order(_ ids: [ID], finished: Bool) -> (ids: [ID], reset: Bool) {
        var reset = false
        if self.pending {
            let fresh = ids.filter { !self.previous.contains($0) }
            if !fresh.isEmpty {
                self.promoted = fresh
                self.pending = false
                reset = true
            } else if finished {
                self.pending = false
            }
        }
        let available = Set(ids)
        let front = Set(self.promoted)
        return (self.promoted.filter { available.contains($0) } + ids.filter { !front.contains($0) }, reset)
    }
}

enum ClipPolicy {
    static func accepts(duration: Double, width: Int32, height: Int32) -> Bool {
        return duration > 0 && duration <= 180 && width > 0 && height >= width
    }

    static func page(offset: CGFloat, height: CGFloat, count: Int) -> Int {
        guard count > 0, height > 0 else { return 0 }
        return max(0, min(count - 1, Int((offset / height).rounded())))
    }
}
