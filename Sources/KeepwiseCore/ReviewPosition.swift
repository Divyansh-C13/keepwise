package enum ReviewPosition {
    package static func step(current: Int?, delta: Int, count: Int) -> Int {
        guard let current, count > 0 else { return 0 }
        return min(max(0, current + delta), count - 1)
    }

    package static func start(_ paths: [String], saved: String?) -> Int {
        saved.flatMap { paths.firstIndex(of: $0) } ?? 0
    }

    /// The next `size` files from the saved place, carrying on from the top at the end of the list, and the one after.
    package static func batch(_ paths: [String], saved: String?, size: Int) -> (paths: [String], start: Int, following: String?) {
        let from = start(paths, saved: saved), rest = Array(paths[from...] + paths[..<from])
        return (Array(rest.prefix(size)), 0, size < rest.count ? rest[size] : nil)
    }
}
