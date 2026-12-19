import Foundation
import CoreLocation

/// Reverse geocoding with Apple's geocoder (free, no key). Results are cached in SQLite by
/// coordinates rounded to ~110 m, so a whole trip's photos cost only a handful of lookups.
public final class PlaceResolver {
    private let db: Database
    private let geocoder = CLGeocoder()
    private var lastRequest = Date.distantPast
    /// Circuit breaker for offline scans: stops after 3 consecutive network failures.
    private var consecutiveNetworkFailures = 0
    public var isOffline: Bool { consecutiveNetworkFailures >= 3 }
    /// Set when Local Only is enabled or place lookup is turned off, so callers break immediately without sleeping.
    public private(set) var isDisabled = false
    /// Apple throttles bursts; one request per ~1.2 s stays well under the limit.
    public var minInterval: TimeInterval = 1.2

    public init(db: Database) { self.db = db }

    public static func cacheKey(_ g: GPSInfo) -> String {
        String(format: "%.3f,%.3f", g.latitude, g.longitude)
    }

    public func resolve(_ gps: GPSInfo) async -> PlaceInfo? {
        let key = Self.cacheKey(gps)
        if let lookup = try? db.cachedPlaceLookup(key: key) {
            switch lookup {
            case .hit(let p): return p
            case .none: return nil
            case .miss: break
            }
        }
        guard !isOffline, !isDisabled, !Task.isCancelled else { return nil }
        do {
            try AppConfig.requirePlaceLookup()
        } catch {
            isDisabled = true
            return nil
        }
        for attempt in 0..<3 {
            if Task.isCancelled || isDisabled { return nil }
            do {
                try AppConfig.requirePlaceLookup()
            } catch {
                isDisabled = true
                return nil
            }
            let wait = minInterval - Date().timeIntervalSince(lastRequest)
            if wait > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) } catch { return nil }
            }
            if Task.isCancelled { return nil }
            do {
                try AppConfig.requirePlaceLookup()
            } catch {
                isDisabled = true
                return nil
            }
            lastRequest = Date()
            do {
                let marks = try await geocoder.reverseGeocodeLocation(
                    CLLocation(latitude: gps.latitude, longitude: gps.longitude),
                    preferredLocale: Locale.current)
                consecutiveNetworkFailures = 0
                guard let m = marks.first else {
                    try? db.cacheNoPlace(key: key)
                    return nil
                }
                // Avoid storing raw street/house numbers in formatted place names.
                let isStreetAddress = !(m.subThoroughfare ?? "").isEmpty
                    || (m.thoroughfare != nil && m.name == m.thoroughfare)
                    || (m.name?.first?.isNumber == true)
                let safeName = isStreetAddress ? nil : m.name
                let parts = [safeName, m.subLocality, m.locality, m.administrativeArea, m.country]
                var seen = Set<String>()
                let formatted = parts
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && seen.insert($0).inserted }
                    .joined(separator: ", ")
                guard !formatted.isEmpty else {
                    try? db.cacheNoPlace(key: key)
                    return nil
                }
                let p = PlaceInfo(name: safeName, locality: m.locality, subLocality: m.subLocality,
                                  adminArea: m.administrativeArea, country: m.country, formatted: formatted)
                try? db.cachePlace(key: key, p)
                return p
            } catch let e as CLError where e.code == .network {
                // Throttled or offline: back off between retries, never after the last attempt.
                if attempt < 2 {
                    do { try await Task.sleep(nanoseconds: UInt64(Double(5 * (attempt + 1)) * 1e9)) } catch { return nil }
                } else {
                    consecutiveNetworkFailures += 1
                }
            } catch let e as CLError where e.code == .geocodeFoundNoResult || e.code == .geocodeFoundPartialResult {
                consecutiveNetworkFailures = 0
                try? db.cacheNoPlace(key: key)
                return nil
            } catch {
                return nil
            }
        }
        return nil
    }
}
