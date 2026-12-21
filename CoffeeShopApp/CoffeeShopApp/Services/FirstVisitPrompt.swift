import Foundation
import CoreLocation

/// One first-visit arrival prompt waiting out the brief stay check.
/// The place is still only a live-search result at this point. It does
/// not become a saved Shop unless the user checks in or logs it from
/// the recovery card, so merely walking near a cafe never adds it to
/// the user's shops or to any shared directory.
struct ScheduledFirstVisitPrompt: Codable, Equatable {
    var promptID: UUID
    var place: DiscoveredPlace
    var detectedAt: Date
    var fireAt: Date
}

/// Pure candidate selection for first-visit prompts (Risha's pick,
/// Dec 21, 2026, after a Starbucks visit produced no prompt because
/// Starbucks is not in the published directory). The rules are strict
/// on purpose: a wrong prompt is worse than none.
enum FirstVisitPromptLogic {
    /// A first-visit candidate must be this close to the user when it
    /// is detected, matching the directory region radius.
    static let candidateRadiusMeters: CLLocationDistance = 100
    /// Other cafes this close can make the match ambiguous even when
    /// they sit just outside the candidate radius.
    static let ambiguityRadiusMeters: CLLocationDistance = 150
    /// The nearest cafe must beat every other nearby cafe by at least
    /// this much. Two cafes across the street from each other are a
    /// guess, and guesses stay silent.
    static let clearNearestMarginMeters: CLLocationDistance = 30

    /// Picks the one cafe that may prompt, or nil when there is no
    /// safe pick. `places` must already be cafe-category live-search
    /// results. A place that matches a published directory shop is
    /// skipped because that shop already has normal region monitoring.
    /// A published shop very close by also blocks the prompt: the user
    /// may be in that shop instead, and its own prompt handles it.
    static func candidate(
        from places: [DiscoveredPlace],
        shops: [Shop],
        userLocation: CLLocation,
        excludedPlaceIDs: Set<String> = [],
        excludedShopIDs: Set<UUID> = []
    ) -> DiscoveredPlace? {
        let distinctPlaces = distinct(places, userLocation: userLocation)
        let nearby = distinctPlaces.compactMap { place -> (place: DiscoveredPlace, distance: CLLocationDistance)? in
            guard let distance = place.distance(from: userLocation),
                  distance <= ambiguityRadiusMeters else { return nil }
            return (place, distance)
        }
        guard let nearest = nearby.first,
              nearest.distance <= candidateRadiusMeters,
              !excludedPlaceIDs.contains(nearest.place.id) else { return nil }

        // Already answered today through a saved shop: a visit or a
        // dismissal for the matching shop means no second prompt.
        if shops.contains(where: { excludedShopIDs.contains($0.id) && LivePlaceSearch.matches(nearest.place, shop: $0) }) {
            return nil
        }

        let publishedShops = shops.filter { $0.isPublished && !$0.isSample }
        if publishedShops.contains(where: { LivePlaceSearch.matches(nearest.place, shop: $0) }) {
            return nil
        }
        for shop in publishedShops {
            guard let shopDistance = shop.distance(from: userLocation),
                  shopDistance <= ambiguityRadiusMeters else { continue }
            if shopDistance <= nearest.distance + clearNearestMarginMeters {
                return nil
            }
        }

        if nearby.count > 1 {
            let second = nearby[1]
            if second.distance - nearest.distance < clearNearestMarginMeters {
                return nil
            }
        }
        return nearest.place
    }

    /// Collapses duplicate live results for the same cafe (same place
    /// id, or matching names at the same spot) so one cafe listed
    /// twice never reads as two ambiguous cafes. Nearest copy wins.
    private static func distinct(
        _ places: [DiscoveredPlace],
        userLocation: CLLocation
    ) -> [DiscoveredPlace] {
        let sorted = places.sorted {
            ($0.distance(from: userLocation) ?? .greatestFiniteMagnitude)
                < ($1.distance(from: userLocation) ?? .greatestFiniteMagnitude)
        }
        var kept: [DiscoveredPlace] = []
        for place in sorted {
            let isDuplicate = kept.contains { existing in
                if existing.id == place.id { return true }
                guard LivePlaceSearch.namesMatch(existing.name, place.name) else { return false }
                let existingLocation = CLLocation(latitude: existing.latitude, longitude: existing.longitude)
                let placeLocation = CLLocation(latitude: place.latitude, longitude: place.longitude)
                return existingLocation.distance(from: placeLocation) <= LivePlaceSearch.matchRadiusMeters
            }
            if !isDuplicate {
                kept.append(place)
            }
        }
        return kept
    }
}

/// Small on-device state for first-visit prompts: the one scheduled
/// prompt (so cancellation and no-repeat survive the app being
/// killed) and the places already prompted today. Stored only in
/// UserDefaults on this phone. No location trail is kept: the
/// scheduled record holds the cafe the prompt is about, and it is
/// cleared when the prompt fires, is cancelled, or is answered.
struct FirstVisitPromptStateStore {
    private let defaults: UserDefaults
    private let scheduledKey = "CoffeeShopApp.FirstVisitScheduledPrompt"
    private let promptedKey = "CoffeeShopApp.FirstVisitPromptedPlaces"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var scheduledPrompt: ScheduledFirstVisitPrompt? {
        get {
            guard let data = defaults.data(forKey: scheduledKey) else { return nil }
            return try? JSONDecoder().decode(ScheduledFirstVisitPrompt.self, from: data)
        }
        nonmutating set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: scheduledKey)
            } else {
                defaults.removeObject(forKey: scheduledKey)
            }
        }
    }

    /// Places whose first-visit prompt already fired on this day.
    /// The same place never prompts twice in one day.
    func promptedPlaceIDs(on date: Date = Date(), calendar: Calendar = .current) -> Set<String> {
        Set(promptedByDay()[dayKey(for: date, calendar: calendar)] ?? [])
    }

    func markPrompted(placeID: String, on date: Date = Date(), calendar: Calendar = .current) {
        var byDay = promptedByDay()
        let today = dayKey(for: date, calendar: calendar)
        var ids = Set(byDay[today] ?? [])
        ids.insert(placeID)
        byDay[today] = Array(ids)
        // Keep the marked day, the day before it, and the current
        // day only, so the record never grows into a history of
        // places and a prompt marked just after midnight for a late
        // evening fire time cannot erase today's record.
        let yesterday = calendar.date(byAdding: .day, value: -1, to: date) ?? date
        let now = Date()
        let keep: Set<String> = [
            today,
            dayKey(for: yesterday, calendar: calendar),
            dayKey(for: now, calendar: calendar),
        ]
        byDay = byDay.filter { keep.contains($0.key) }
        if let data = try? JSONEncoder().encode(byDay) {
            defaults.set(data, forKey: promptedKey)
        }
    }

    private func promptedByDay() -> [String: [String]] {
        guard let data = defaults.data(forKey: promptedKey),
              let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func dayKey(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}
