import Foundation
import CoreLocation

/// The Discover search and filter state (Stories S2 and S3). Pure logic,
/// so map and list can never disagree: both views filter the same array
/// through `ShopFilter.apply`.
struct ShopFilterCriteria: Equatable {
    var searchText: String = ""
    var openNowOnly: Bool = false
    var independentOnly: Bool = false
    /// Nil means all Detroit.
    var neighborhood: String? = nil

    var isActive: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
            || openNowOnly
            || independentOnly
            || neighborhood != nil
    }

    /// The active filters as plain words ("Open Now, Downtown"), for the
    /// no results state and the Filters button's VoiceOver value. Nil
    /// when no filter is on. The search text is not a filter: it stays
    /// visible in the search field itself.
    var activeFiltersDescription: String? {
        var parts: [String] = []
        if openNowOnly { parts.append("Open Now") }
        if independentOnly { parts.append("Independent Only") }
        if let neighborhood { parts.append(neighborhood) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

enum ShopFilter {
    /// Lowercase letters and numbers only: "Detroit Brew-ti-ful Coffee
    /// House" becomes "detroitbrewtifulcoffeehouse", so a search for
    /// "brewtiful" finds it however the name is punctuated (Risha,
    /// Dec 1, 2026: search must forgive hyphens and spacing).
    static func squashed(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// True when a typed query matches a name or neighborhood, forgiving
    /// hyphens, spaces, and punctuation on both sides. An empty query
    /// matches everything.
    static func searchMatches(_ text: String, query: String) -> Bool {
        let squashedQuery = squashed(query)
        guard !squashedQuery.isEmpty else { return true }
        return squashed(text).contains(squashedQuery)
    }

    /// Applies search, Open Now, Independent Only, and neighborhood to one
    /// array, then sorts local first: independent shops before chains, then
    /// by distance when a location is known, otherwise by neighborhood and
    /// name (Flow B step 3). Chains stay visible, just after the locals.
    static func apply(
        _ shops: [Shop],
        criteria: ShopFilterCriteria,
        now: Date = Date(),
        userLocation: CLLocation? = nil
    ) -> [Shop] {
        let query = squashed(criteria.searchText)
        let filtered = shops.filter { shop in
            if !query.isEmpty {
                let nameMatches = searchMatches(shop.name, query: criteria.searchText)
                let neighborhoodMatches = searchMatches(shop.neighborhood, query: criteria.searchText)
                guard nameMatches || neighborhoodMatches else { return false }
            }
            if criteria.openNowOnly {
                // Shops with unknown hours are not shown as open; the
                // detail screen says their hours are not verified yet.
                guard shop.weeklyHours.isOpen(at: now) == true else { return false }
            }
            if criteria.independentOnly {
                guard shop.kind == .independent else { return false }
            }
            if let neighborhood = criteria.neighborhood {
                guard shop.neighborhood == neighborhood else { return false }
            }
            return true
        }
        if let userLocation {
            return filtered.sorted { left, right in
                if left.kind != right.kind {
                    return left.kind == .independent
                }
                return (left.distance(from: userLocation) ?? .greatestFiniteMagnitude)
                    < (right.distance(from: userLocation) ?? .greatestFiniteMagnitude)
            }
        }
        return filtered.sorted {
            if $0.kind != $1.kind {
                return $0.kind == .independent
            }
            if $0.neighborhood != $1.neighborhood {
                return $0.neighborhood < $1.neighborhood
            }
            return $0.name < $1.name
        }
    }

    /// Sorted neighborhood list for the filter picker.
    static func neighborhoods(in shops: [Shop]) -> [String] {
        Array(Set(shops.map(\.neighborhood))).sorted()
    }

    /// The nearest shops to a location, used by the correction list and
    /// manual check in. Sample shops are never offered for a real check in.
    static func nearest(
        to location: CLLocation,
        from shops: [Shop],
        excluding excludedID: UUID? = nil,
        limit: Int = 5
    ) -> [Shop] {
        shops
            .filter { !$0.isSample && $0.id != excludedID }
            .sorted { ($0.distance(from: location) ?? .greatestFiniteMagnitude) < ($1.distance(from: location) ?? .greatestFiniteMagnitude) }
            .prefix(limit)
            .map { $0 }
    }
}
