import Foundation
import Testing
import SwiftData
import MapKit
import CoreLocation
@testable import CoffeeShopApp

/// Live nearby search matching, merging, and materialization (Sprint 8).
/// The MapKit calls themselves need a device; everything that decides
/// what the user sees is pure logic and tested here.
@MainActor
struct LivePlaceSearchTests {
    private func makeShop(
        name: String = "Madcap Coffee",
        latitude: Double = 42.3314,
        longitude: Double = -83.0458,
        kind: ShopKind = .independent,
        neighborhood: String = "Downtown"
    ) -> Shop {
        Shop(
            id: UUID(),
            name: name,
            address: "1 Test Street",
            neighborhood: neighborhood,
            latitude: latitude,
            longitude: longitude,
            kind: kind,
            hours: .empty,
            source: "Test fixture",
            lastVerifiedDate: Date()
        )
    }

    private func makePlace(
        name: String = "Madcap Coffee",
        latitude: Double = 42.3314,
        longitude: Double = -83.0458,
        neighborhood: String = "Downtown"
    ) -> DiscoveredPlace {
        DiscoveredPlace(
            name: name,
            address: "1 Test Street, Detroit, MI 48226",
            neighborhood: neighborhood,
            latitude: latitude,
            longitude: longitude
        )
    }

    // MARK: - Name normalization and matching

    @Test func normalizedNameLowercasesAndSplitsPunctuation() {
        #expect(LivePlaceSearch.normalizedName("Detroit Brew-ti-ful Coffee House") == "detroit brew ti ful coffee house")
        #expect(LivePlaceSearch.normalizedName("  Alba  ") == "alba")
        #expect(LivePlaceSearch.normalizedName("Café Sous Terre!") == "café sous terre")
    }

    @Test func namesMatchAllowsExtraWords() {
        #expect(LivePlaceSearch.namesMatch("Madcap", "Madcap Coffee"))
        #expect(LivePlaceSearch.namesMatch("Madcap Coffee", "Madcap"))
        #expect(LivePlaceSearch.namesMatch("Alba", "Alba"))
        #expect(LivePlaceSearch.namesMatch("The Congregation", "Congregation"))
    }

    @Test func namesMatchRequiresWholeWords() {
        #expect(!LivePlaceSearch.namesMatch("Alba", "Albanese Bakery"))
        #expect(!LivePlaceSearch.namesMatch("Madcap Coffee", "Cap Coffee"))
        #expect(!LivePlaceSearch.namesMatch("", "Madcap"))
        #expect(!LivePlaceSearch.namesMatch("Madcap", ""))
    }

    // MARK: - Coffee category filter

    @Test func cafeCategoryAlwaysKept() {
        #expect(LivePlaceSearch.isCoffeePlace(name: "Some Place", category: .cafe))
    }

    @Test func coffeeNameSignalsKeptWithoutCategory() {
        #expect(LivePlaceSearch.isCoffeePlace(name: "Brewtiful Coffee House", category: .restaurant))
        #expect(LivePlaceSearch.isCoffeePlace(name: "Germack Roasting Co.", category: nil))
        #expect(LivePlaceSearch.isCoffeePlace(name: "The Espresso Bar", category: nil))
    }

    @Test func plainRestaurantDropped() {
        #expect(!LivePlaceSearch.isCoffeePlace(name: "Joe's Diner", category: .restaurant))
        #expect(!LivePlaceSearch.isCoffeePlace(name: "Sweet Bakery", category: .bakery))
    }

    // MARK: - Directory matching

    @Test func matchNeedsNameAndProximity() {
        let shop = makeShop()
        #expect(LivePlaceSearch.matches(makePlace(), shop: shop))
        // Same name about 500 m north: a different location, no match.
        #expect(!LivePlaceSearch.matches(makePlace(latitude: 42.3359), shop: shop))
        // Same spot, different name: no match.
        #expect(!LivePlaceSearch.matches(makePlace(name: "Other Coffee"), shop: shop))
    }

    @Test func unmatchedDropsDirectoryDuplicatesOnly() {
        let shop = makeShop()
        let duplicate = makePlace()
        let newPlace = makePlace(name: "Brewtiful Coffee House", latitude: 42.372056, longitude: -83.240828)
        let result = LivePlaceSearch.unmatched([duplicate, newPlace], against: [shop])
        #expect(result.count == 1)
        #expect(result.first?.name == "Brewtiful Coffee House")
    }

    @Test func deduplicatedKeepsFirstPerPlace() {
        let place = makePlace()
        let result = LivePlaceSearch.deduplicated([place, place])
        #expect(result.count == 1)
    }

    // MARK: - Merged order

    @Test func mergedSortsLocalFirstThenDistance() {
        let user = CLLocation(latitude: 42.3314, longitude: -83.0458)
        let nearChain = makeShop(name: "Chain Near", latitude: 42.3315, kind: .chain)
        let farLocal = makeShop(name: "Local Far", latitude: 42.3400, kind: .independent)
        let nearPlace = makePlace(name: "Found Near", latitude: 42.3316)
        let items = LivePlaceSearch.merged(
            shops: [nearChain, farLocal],
            places: [nearPlace],
            userLocation: user
        )
        #expect(items.map(\.name) == ["Found Near", "Local Far", "Chain Near"])
    }

    @Test func mergedVerifiedWinsTieAtSameSpot() {
        let user = CLLocation(latitude: 42.3314, longitude: -83.0458)
        let shop = makeShop(name: "Verified Spot")
        let place = makePlace(name: "Other Name Same Spot")
        let items = LivePlaceSearch.merged(shops: [shop], places: [place], userLocation: user)
        #expect(items.first?.name == "Verified Spot")
    }

    @Test func mergedWithoutLocationSortsByNeighborhoodThenName() {
        let shop = makeShop(name: "Zulu Coffee", neighborhood: "Corktown")
        let place = makePlace(name: "Alpha Coffee", neighborhood: "Corktown")
        let items = LivePlaceSearch.merged(shops: [shop], places: [place], userLocation: nil)
        #expect(items.map(\.name) == ["Alpha Coffee", "Zulu Coffee"])
    }

    // MARK: - Discovered filtering

    @Test func filterDiscoveredHonorsSearchAndNeighborhood() {
        let place = makePlace(name: "Brewtiful Coffee House", neighborhood: "Weatherby")
        var criteria = ShopFilterCriteria()
        criteria.searchText = "brewtiful"
        #expect(LivePlaceSearch.filterDiscovered([place], criteria: criteria).count == 1)
        criteria.searchText = "midtown"
        #expect(LivePlaceSearch.filterDiscovered([place], criteria: criteria).isEmpty)
        criteria.searchText = ""
        criteria.neighborhood = "Weatherby"
        #expect(LivePlaceSearch.filterDiscovered([place], criteria: criteria).count == 1)
        criteria.neighborhood = "Midtown"
        #expect(LivePlaceSearch.filterDiscovered([place], criteria: criteria).isEmpty)
    }

    @Test func filterDiscoveredOpenNowExcludesUnknownHours() {
        let place = makePlace()
        var criteria = ShopFilterCriteria()
        criteria.openNowOnly = true
        #expect(LivePlaceSearch.filterDiscovered([place], criteria: criteria).isEmpty)
        criteria.openNowOnly = false
        criteria.independentOnly = true
        #expect(LivePlaceSearch.filterDiscovered([place], criteria: criteria).count == 1)
    }

    // MARK: - Hyphen and spacing forgiveness (Risha, Dec 1, 2026)

    @Test func searchMatchesForgivesHyphensAndSpacing() {
        // The shop is listed publicly with hyphens; the user types it joined.
        #expect(ShopFilter.searchMatches("Detroit Brew-ti-ful Coffee House", query: "brewtiful"))
        #expect(ShopFilter.searchMatches("Detroit Brew-ti-ful Coffee House", query: "brew ti ful"))
        #expect(ShopFilter.searchMatches("Detroit Brew-ti-ful Coffee House", query: "Brew-Ti-Ful"))
        #expect(ShopFilter.searchMatches("Detroit Brew-ti-ful Coffee House", query: "detroitbrewtiful"))
        #expect(ShopFilter.searchMatches("Brewtiful", query: "brew-ti-ful"))
        #expect(!ShopFilter.searchMatches("Detroit Brew-ti-ful Coffee House", query: "starbucks"))
        #expect(ShopFilter.searchMatches("Anything", query: ""))
    }

    @Test func filterDiscoveredFindsHyphenatedPlaceByJoinedQuery() {
        let place = makePlace(name: "Detroit Brew-ti-ful Coffee House", neighborhood: "Weatherby")
        var criteria = ShopFilterCriteria()
        criteria.searchText = "brewtiful"
        #expect(LivePlaceSearch.filterDiscovered([place], criteria: criteria).count == 1)
        criteria.searchText = "brew ti ful"
        #expect(LivePlaceSearch.filterDiscovered([place], criteria: criteria).count == 1)
    }

    // MARK: - Materialization

    @Test func makeShopCarriesHonestFields() {
        let place = DiscoveredPlace(
            name: "Brewtiful Coffee House",
            address: "20438 Plymouth Rd, Detroit, MI 48228",
            neighborhood: "Weatherby",
            latitude: 42.372056,
            longitude: -83.240828,
            phoneNumber: "(313) 397-7667",
            websiteURL: "https://detroitbrewtifulcoffeehouse.com"
        )
        let shop = place.makeShop()
        #expect(shop.isDiscovered)
        #expect(shop.isPublished)
        #expect(!shop.isUserEntered)
        #expect(shop.source == "Apple Maps live search")
        #expect(!shop.weeklyHours.hasAnyHours)
        #expect(shop.openStatusText == "Hours not verified yet")
        #expect(shop.phoneNumber == "(313) 397-7667")
        #expect(shop.websiteURL == "https://detroitbrewtifulcoffeehouse.com")
    }

    @Test func materializeReusesExistingShop() throws {
        let container = try ModelContainer(
            for: Schema([Shop.self]),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let place = makePlace(name: "Brewtiful Coffee House", latitude: 42.372056, longitude: -83.240828)
        let first = DiscoveredShopStore.materialize(place, in: context)
        let second = DiscoveredShopStore.materialize(place, in: context)
        #expect(first.id == second.id)
        #expect(try context.fetchCount(FetchDescriptor<Shop>()) == 1)
    }

    @Test func materializePromotesUnpublishedMatchForThisUserOnly() throws {
        let container = try ModelContainer(
            for: Schema([Shop.self]),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        // A Starbucks-style row: present in the data, kept out of the
        // published directory. The user's own check in makes it their
        // discovered shop so future visits can prompt.
        let unpublished = makeShop(name: "Starbucks", kind: .chain)
        unpublished.isPublished = false
        context.insert(unpublished)
        try context.save()
        let saved = DiscoveredShopStore.materialize(
            makePlace(name: "Starbucks"),
            in: context
        )
        #expect(saved.id == unpublished.id)
        #expect(saved.isPublished)
        #expect(saved.isDiscovered)
        #expect(try context.fetchCount(FetchDescriptor<Shop>()) == 1)
    }

    @Test func materializePrefersVerifiedDirectoryShop() throws {
        let container = try ModelContainer(
            for: Schema([Shop.self]),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let verified = makeShop()
        context.insert(verified)
        try context.save()
        let saved = DiscoveredShopStore.materialize(makePlace(), in: context)
        #expect(saved.id == verified.id)
        #expect(!saved.isDiscovered)
        #expect(try context.fetchCount(FetchDescriptor<Shop>()) == 1)
    }
}
