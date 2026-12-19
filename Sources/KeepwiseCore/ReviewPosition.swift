package enum ReviewPosition {
    package static func step(current: Int?, delta: Int, count: Int) -> Int {
        guard let current, count > 0 else { return 0 }
        return min(max(0, current + delta), count - 1)
    }

    package static func start(_ paths: [String], saved: String?) -> Int {
        saved.flatMap { paths.firstIndex(of: $0) } ?? 0
    }
}
