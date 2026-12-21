import Foundation
import MapKit
import CoreLocation
import SwiftData

/// A coffee shop found through live Apple Maps search (Sprint 8, directed
/// by Risha Dec 1, 2026: people should find shops near them with ease, not
/// only shops in our list). A discovered place is transient: it is shown
/// in Discover with a Found Nearby badge, and only becomes a saved Shop
/// when the user checks in or saves it to Want To Go. It never carries
/// verified hours and is never presented as directory data.
struct DiscoveredPlace: Identifiable, Hashable, Codable {
    /// Stable within a session: normalized name plus rounded coordinates,
    /// so the same place found twice is one place.
    let id: String
    var name: String
    var address: String
    var neighborhood: String
    var latitude: Double
    var longitude: Double
    var phoneNumber: String?
    var websiteURL: String?

    init(
        name: String,
        address: String,
        neighborhood: String,
        latitude: Double,
        longitude: Double,
        phoneNumber: String? = nil,
        websiteURL: String? = nil
    ) {
        self.name = name
        self.address = address
        self.neighborhood = neighborhood
        self.latitude = latitude
        self.longitude = longitude
        self.phoneNumber = phoneNumber
        self.websiteURL = websiteURL
        self.id = Self.makeID(name: name, latitude: latitude, longitude: longitude)
    }

    static func makeID(name: String, latitude: Double, longitude: Double) -> String {
        let lat = (latitude * 10000).rounded() / 10000
        let lng = (longitude * 10000).rounded() / 10000
        return "\(LivePlaceSearch.normalizedName(name))|\(lat),\(lng)"
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    func distance(from location: CLLocation?) -> CLLocationDistance? {
        guard let location else { return nil }
        return location.distance(from: CLLocation(latitude: latitude, longitude: longitude))
    }

    /// "0.4 mi" or nil when no location is available. Same formatting as
    /// Shop.distanceText so rows read the same in both layers.
    func distanceText(from location: CLLocation?) -> String? {
        guard let distance = distance(from: location) else { return nil }
        let miles = distance / 1609.34
        if miles < 0.1 {
            return "Here"
        }
        if miles < 10 {
            return String(format: "%.1f mi", miles)
        }
        return String(format: "%.0f mi", miles)
    }

    /// The Shop record saved when the user checks in or saves this place.
    /// Hours stay unknown (empty), the source says where it came from, and
    /// the verified date is the day the user confirmed it by being there.
    func makeShop(confirmedAt: Date = Date()) -> Shop {
        Shop(
            id: UUID(),
            name: name,
            address: address,
            neighborhood: neighborhood,
            latitude: latitude,
            longitude: longitude,
            kind: .independent,
            hours: .empty,
            source: "Apple Maps live search",
            lastVerifiedDate: confirmedAt,
            isPublished: true,
            isDiscovered: true,
            phoneNumber: phoneNumber,
            websiteURL: websiteURL
        )
    }
}

/// Live nearby search through Apple MapKit (free, no API key), merged with
/// the verified directory: a live result that matches a directory shop is
/// dropped in favor of the verified record, and the rest fill the gaps.
/// The matching and filtering rules are pure functions so they are unit
/// tested without MapKit.
enum LivePlaceSearch {
    /// Two places this close with matching names are the same shop.
    static let matchRadiusMeters: CLLocationDistance = 75

    // MARK: - Pure logic

    /// Lowercase words only, single spaces: "Detroit Brew-ti-ful Coffee
    /// House" becomes "detroit brew ti ful coffee house".
    static func normalizedName(_ name: String) -> String {
        let lowered = name.lowercased()
        let words = lowered.split { !$0.isLetter && !$0.isNumber }
        return words.joined(separator: " ")
    }

    /// True when two names are the same shop name, allowing one to carry
    /// extra words ("Madcap" and "Madcap Coffee"). Whole words only, so
    /// "Alba" never matches "Albanese".
    static func namesMatch(_ a: String, _ b: String) -> Bool {
        let left = normalizedName(a)
        let right = normalizedName(b)
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left == right { return true }
        return " \(left) ".contains(" \(right) ") || " \(right) ".contains(" \(left) ")
    }

    /// Name words that signal a coffee shop when the MapKit category is
    /// missing or broader (a restaurant that is really a coffee house).
    static let coffeeNameSignals = ["coffee", "espresso", "cafe", "café", "roastery", "roasting"]

    /// Keeps cafes, plus places whose name clearly signals coffee, so
    /// restaurants that merely serve coffee do not flood the list.
    static func isCoffeePlace(name: String, category: MKPointOfInterestCategory?) -> Bool {
        if category == .cafe { return true }
        let normalized = normalizedName(name)
        return coffeeNameSignals.contains { normalized.contains($0) }
    }

    /// True when a discovered place is the same shop as a directory record:
    /// within the match radius and the names agree.
    static func matches(_ place: DiscoveredPlace, shop: Shop) -> Bool {
        guard namesMatch(place.name, shop.name) else { return false }
        let placeLocation = CLLocation(latitude: place.latitude, longitude: place.longitude)
        let shopLocation = CLLocation(latitude: shop.latitude, longitude: shop.longitude)
        return placeLocation.distance(from: shopLocation) <= matchRadiusMeters
    }

    /// The discovered places with no directory match, in input order.
    /// Matched places are dropped: the verified record wins completely.
    static func unmatched(_ places: [DiscoveredPlace], against shops: [Shop]) -> [DiscoveredPlace] {
        places.filter { place in
            !shops.contains { matches(place, shop: $0) }
        }
    }

    /// One entry per place id, first occurrence wins. The same shop can
    /// come back from both the nearby query and a typed query.
    static func deduplicated(_ places: [DiscoveredPlace]) -> [DiscoveredPlace] {
        var seen = Set<String>()
        return places.filter { seen.insert($0.id).inserted }
    }

    // MARK: - MapKit queries

    /// Coffee places around a center point. The query asks Apple Maps for
    /// coffee points of interest; the category filter is the safety net.
    /// Arrival checks pass `cafeCategoryOnly` so a first-visit prompt
    /// only ever names a place Apple Maps categorizes as a cafe. The
    /// wider name-signal filter stays a Discover browsing choice.
    static func searchNearby(
        center: CLLocationCoordinate2D,
        radiusMeters: CLLocationDistance = 5000,
        cafeCategoryOnly: Bool = false
    ) async throws -> [DiscoveredPlace] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = "coffee"
        request.resultTypes = .pointOfInterest
        request.region = MKCoordinateRegion(
            center: center,
            latitudinalMeters: radiusMeters * 2,
            longitudinalMeters: radiusMeters * 2
        )
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.compactMap { item in
            guard let place = place(from: item) else { return nil }
            if cafeCategoryOnly {
                guard item.pointOfInterestCategory == .cafe else { return nil }
            } else {
                guard isCoffeePlace(name: place.name, category: item.pointOfInterestCategory)
                else { return nil }
            }
            return place
        }
    }

    /// A typed search ("Brewtiful", "coffee", "Midtown"), biased to the
    /// visible map region. A result whose name contains what the user
    /// typed is kept even when its category is not cafe: a name search
    /// must find the named shop.
    static func search(
        query: String,
        region: MKCoordinateRegion
    ) async throws -> [DiscoveredPlace] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        request.resultTypes = .pointOfInterest
        request.region = region
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.compactMap { item in
            guard let place = place(from: item) else { return nil }
            let nameContainsQuery = ShopFilter.searchMatches(place.name, query: trimmed)
            guard nameContainsQuery || isCoffeePlace(name: place.name, category: item.pointOfInterestCategory)
            else { return nil }
            return place
        }
    }

    /// Converts a MapKit result into a discovered place. Returns nil when
    /// the result has no usable name or coordinate.
    static func place(from item: MKMapItem) -> DiscoveredPlace? {
        guard let name = item.name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let placemark = item.placemark
        let coordinate = placemark.coordinate
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        return DiscoveredPlace(
            name: name,
            address: formattedAddress(from: placemark),
            neighborhood: placemark.subLocality ?? placemark.locality ?? "Detroit",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            phoneNumber: item.phoneNumber,
            websiteURL: item.url?.absoluteString
        )
    }

    /// "20438 Plymouth Rd, Detroit, MI 48228" from placemark parts, with
    /// missing parts skipped rather than shown as blanks.
    static func formattedAddress(from placemark: MKPlacemark) -> String {
        var street = ""
        if let number = placemark.subThoroughfare, !number.isEmpty {
            street = number + " "
        }
        if let road = placemark.thoroughfare, !road.isEmpty {
            street += road
        }
        var cityState = ""
        if let city = placemark.locality, !city.isEmpty {
            cityState = city
        }
        if let state = placemark.administrativeArea, !state.isEmpty {
            cityState += cityState.isEmpty ? state : ", \(state)"
        }
        if let zip = placemark.postalCode, !zip.isEmpty {
            cityState += cityState.isEmpty ? zip : " \(zip)"
        }
        return [street, cityState]
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined(separator: ", ")
    }
}

/// One row or pin in Discover: a verified directory shop or a live
/// discovered place. The two layers merge into one list so map and list
/// can never disagree about what is nearby.
enum DiscoverItem: Identifiable {
    case shop(Shop)
    case discovered(DiscoveredPlace)

    var id: String {
        switch self {
        case .shop(let shop): return "shop-\(shop.id.uuidString)"
        case .discovered(let place): return "place-\(place.id)"
        }
    }

    var name: String {
        switch self {
        case .shop(let shop): return shop.name
        case .discovered(let place): return place.name
        }
    }

    var neighborhood: String {
        switch self {
        case .shop(let shop): return shop.neighborhood
        case .discovered(let place): return place.neighborhood
        }
    }

    /// Local first: independents and discovered places (kind unknown,
    /// mostly local) before chains.
    var kindRank: Int {
        switch self {
        case .shop(let shop): return shop.kind == .independent ? 0 : 1
        case .discovered: return 0
        }
    }

    func distance(from location: CLLocation?) -> CLLocationDistance? {
        switch self {
        case .shop(let shop): return shop.distance(from: location)
        case .discovered(let place): return place.distance(from: location)
        }
    }
}

extension LivePlaceSearch {
    /// The merged Discover list: directory shops and discovered places in
    /// one order, local first, then by distance when a location is known
    /// (otherwise neighborhood and name). A verified shop wins ties, so
    /// the curated record always reads before a live result at the same
    /// spot.
    static func merged(
        shops: [Shop],
        places: [DiscoveredPlace],
        userLocation: CLLocation?
    ) -> [DiscoverItem] {
        let items = shops.map(DiscoverItem.shop) + places.map(DiscoverItem.discovered)
        return items.sorted { left, right in
            if left.kindRank != right.kindRank {
                return left.kindRank < right.kindRank
            }
            if let userLocation {
                let leftDistance = left.distance(from: userLocation) ?? .greatestFiniteMagnitude
                let rightDistance = right.distance(from: userLocation) ?? .greatestFiniteMagnitude
                if leftDistance != rightDistance {
                    return leftDistance < rightDistance
                }
            } else {
                if left.neighborhood != right.neighborhood {
                    return left.neighborhood < right.neighborhood
                }
                if left.name != right.name {
                    return left.name < right.name
                }
            }
            switch (left, right) {
            case (.shop, .discovered): return true
            case (.discovered, .shop): return false
            default: return left.name < right.name
            }
        }
    }

    /// Applies the Discover criteria to discovered places: search text
    /// matches name or neighborhood, Open Now excludes them (hours are
    /// unknown, same rule as directory shops), Independent Only keeps
    /// them (kind is unknown), and the neighborhood filter must match.
    static func filterDiscovered(
        _ places: [DiscoveredPlace],
        criteria: ShopFilterCriteria
    ) -> [DiscoveredPlace] {
        let query = ShopFilter.squashed(criteria.searchText)
        return places.filter { place in
            if !query.isEmpty {
                let nameMatches = ShopFilter.searchMatches(place.name, query: criteria.searchText)
                let neighborhoodMatches = ShopFilter.searchMatches(place.neighborhood, query: criteria.searchText)
                guard nameMatches || neighborhoodMatches else { return false }
            }
            if criteria.openNowOnly {
                return false
            }
            if let neighborhood = criteria.neighborhood {
                guard place.neighborhood == neighborhood else { return false }
            }
            return true
        }
    }
}

/// Saves a discovered place as a real Shop when the user checks in or
/// saves it, reusing an existing matching shop so repeat check ins at
/// the same discovered place never create duplicates. A matching
/// unpublished row (for example a Starbucks candidate kept out of the
/// published directory) becomes this user's own discovered shop on
/// their check in, so future visits use normal arrival monitoring.
/// That promotion is local to this phone only: nothing is published
/// to any shared or global directory.
@MainActor
enum DiscoveredShopStore {
    @discardableResult
    static func materialize(_ place: DiscoveredPlace, in context: ModelContext) -> Shop {
        let all = (try? context.fetch(FetchDescriptor<Shop>())) ?? []
        if let existing = all.first(where: { LivePlaceSearch.matches(place, shop: $0) }) {
            if !existing.isPublished, !existing.isSample {
                existing.isPublished = true
                existing.isDiscovered = true
                if existing.phoneNumber == nil {
                    existing.phoneNumber = place.phoneNumber
                }
                if existing.websiteURL == nil {
                    existing.websiteURL = place.websiteURL
                }
                existing.updatedAt = Date()
                try? context.save()
                NotificationCenter.default.post(name: .coffeeShopDataChanged, object: nil)
            }
            return existing
        }
        let shop = place.makeShop()
        context.insert(shop)
        try? context.save()
        NotificationCenter.default.post(name: .coffeeShopDataChanged, object: nil)
        return shop
    }
}

/// The Discover live search state: runs nearby and typed searches, keeps
/// a short session cache so small pans do not re-query Apple Maps, and
/// always merges against the current directory so verified shops win.
/// A failed search leaves the directory on screen with a quiet note;
/// live search never blocks Discover.
@MainActor
final class LiveSearchModel: ObservableObject {
    @Published private(set) var places: [DiscoveredPlace] = []
    @Published private(set) var isSearching = false
    @Published private(set) var lastSearchFailed = false

    private var cache: [String: (date: Date, places: [DiscoveredPlace])] = [:]
    private var lastNearbyCenter: CLLocation?
    private var searchTask: Task<Void, Never>?

    private static let cacheTTL: TimeInterval = 600
    private static let nearbyRefreshMeters: CLLocationDistance = 400

    /// Nearby mode: coffee around the user. Skips the query when the
    /// user has barely moved since the last nearby search.
    func refreshNearby(center: CLLocation, directory: [Shop], force: Bool = false) {
        if !force, let last = lastNearbyCenter,
           center.distance(from: last) < Self.nearbyRefreshMeters, !places.isEmpty {
            return
        }
        lastNearbyCenter = center
        run(key: "nearby|\(gridKey(for: center.coordinate))", directory: directory) {
            try await LivePlaceSearch.searchNearby(center: center.coordinate)
        }
    }

    /// Search bar mode: the typed query through the same engine.
    func searchText(_ query: String, region: MKCoordinateRegion, directory: [Shop]) {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        run(key: "text|\(LivePlaceSearch.normalizedName(trimmed))|\(gridKey(for: region.center))", directory: directory) {
            try await LivePlaceSearch.search(query: trimmed, region: region)
        }
    }

    /// Clears live results, for example when the search text is cleared
    /// and nearby mode takes over again.
    func clear() {
        searchTask?.cancel()
        places = []
        isSearching = false
        lastSearchFailed = false
    }

    private func run(
        key: String,
        directory: [Shop],
        fetch: @escaping () async throws -> [DiscoveredPlace]
    ) {
        if let cached = cache[key], Date().timeIntervalSince(cached.date) < Self.cacheTTL {
            places = LivePlaceSearch.unmatched(cached.places, against: directory)
            lastSearchFailed = false
            return
        }
        searchTask?.cancel()
        isSearching = true
        searchTask = Task { [weak self] in
            do {
                let found = try await fetch()
                guard !Task.isCancelled, let self else { return }
                self.cache[key] = (Date(), found)
                self.places = LivePlaceSearch.unmatched(
                    LivePlaceSearch.deduplicated(found),
                    against: directory
                )
                self.lastSearchFailed = false
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.lastSearchFailed = true
            }
            self?.isSearching = false
        }
    }

    /// A coarse grid cell (about 500 m) so nearby searches cache per area.
    private func gridKey(for coordinate: CLLocationCoordinate2D) -> String {
        let lat = (coordinate.latitude * 200).rounded() / 200
        let lng = (coordinate.longitude * 200).rounded() / 200
        return "\(lat),\(lng)"
    }
}
