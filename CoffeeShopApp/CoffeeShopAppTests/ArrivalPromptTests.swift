import Foundation
import Testing
import SwiftData
import CoreLocation
@testable import CoffeeShopApp

/// Arrival prompt delivery and cancellation decisions (Sprint 3 rules,
/// tightened after the Dec 4, 2026 field test: driving past Madcap
/// Coffee fired a prompt on Risha's phone because iOS delivered the
/// region exit too late to cancel the scheduled notification).
@MainActor
struct ArrivalPromptTests {
    @Test func briefStayRuleStaysFiveMinutes() {
        #expect(CheckInManager.briefStaySeconds == 300)
    }

    @Test func freshFixAtTheShopDelivers() {
        #expect(CheckInManager.shouldDeliverPrompt(distance: 40, locationAge: 10))
        #expect(CheckInManager.shouldDeliverPrompt(distance: 150, locationAge: 120))
    }

    @Test func freshFixFarFromTheShopDoesNotDeliver() {
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 151, locationAge: 10))
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 2_000, locationAge: 5))
    }

    @Test func staleFixNeverDelivers() {
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 20, locationAge: 121))
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 0, locationAge: 3_600))
    }

    @Test func missingFixNeverDelivers() {
        #expect(!CheckInManager.shouldDeliverPrompt(distance: nil, locationAge: 10))
        #expect(!CheckInManager.shouldDeliverPrompt(distance: 20, locationAge: nil))
        #expect(!CheckInManager.shouldDeliverPrompt(distance: nil, locationAge: nil))
    }

    @Test func scheduledPromptCancelsOnceClearlyGone() {
        #expect(CheckInManager.shouldCancelScheduledPrompt(distance: 301))
        #expect(CheckInManager.shouldCancelScheduledPrompt(distance: 5_000))
    }

    @Test func scheduledPromptSurvivesWhileStillNear() {
        #expect(!CheckInManager.shouldCancelScheduledPrompt(distance: 300))
        #expect(!CheckInManager.shouldCancelScheduledPrompt(distance: 80))
        #expect(!CheckInManager.shouldCancelScheduledPrompt(distance: nil))
    }

    // MARK: - First-visit candidate selection
    //
    // The user stands at 42.3314, -83.0458. Each 0.0001 of latitude
    // is about 11 m, so offsets below read as rough distances.

    private var userLocation: CLLocation {
        CLLocation(latitude: 42.3314, longitude: -83.0458)
    }

    private func makePlace(name: String = "Starbucks", latitudeOffset: Double = 0.0005) -> DiscoveredPlace {
        DiscoveredPlace(
            name: name,
            address: "1 Test Street, Detroit, MI 48226",
            neighborhood: "Downtown",
            latitude: 42.3314 + latitudeOffset,
            longitude: -83.0458
        )
    }

    private func makeShop(
        name: String = "Starbucks",
        latitudeOffset: Double = 0.0005,
        isPublished: Bool = true
    ) -> Shop {
        Shop(
            id: UUID(),
            name: name,
            address: "1 Test Street",
            neighborhood: "Downtown",
            latitude: 42.3314 + latitudeOffset,
            longitude: -83.0458,
            kind: .chain,
            hours: .empty,
            source: "Test fixture",
            lastVerifiedDate: Date(),
            isPublished: isPublished
        )
    }

    @Test func firstVisitCandidateWithinRadiusPrompts() {
        let place = makePlace(latitudeOffset: 0.0008)
        let result = FirstVisitPromptLogic.candidate(
            from: [place],
            shops: [],
            userLocation: userLocation
        )
        #expect(result?.id == place.id)
    }

    @Test func firstVisitCandidateOutsideRadiusStaysSilent() {
        let result = FirstVisitPromptLogic.candidate(
            from: [makePlace(latitudeOffset: 0.001)],
            shops: [],
            userLocation: userLocation
        )
        #expect(result == nil)
    }

    @Test func firstVisitSkipsPublishedDirectoryMatch() {
        let result = FirstVisitPromptLogic.candidate(
            from: [makePlace()],
            shops: [makeShop()],
            userLocation: userLocation
        )
        #expect(result == nil)
    }

    @Test func firstVisitPromptsForUnpublishedDirectoryCandidate() {
        // The Starbucks case: the row exists but is not published, so
        // normal monitoring never covers it and first-visit may prompt.
        let place = makePlace()
        let result = FirstVisitPromptLogic.candidate(
            from: [place],
            shops: [makeShop(isPublished: false)],
            userLocation: userLocation
        )
        #expect(result?.id == place.id)
    }

    @Test func firstVisitSkipsWhenPublishedShopIsJustAsClose() {
        let result = FirstVisitPromptLogic.candidate(
            from: [makePlace(latitudeOffset: 0.0005)],
            shops: [makeShop(name: "Madcap Coffee", latitudeOffset: -0.0005)],
            userLocation: userLocation
        )
        #expect(result == nil)
    }

    @Test func firstVisitPromptsWhenPublishedShopIsClearlyFarther() {
        let place = makePlace(latitudeOffset: 0.0002)
        let result = FirstVisitPromptLogic.candidate(
            from: [place],
            shops: [makeShop(name: "Madcap Coffee", latitudeOffset: -0.0012)],
            userLocation: userLocation
        )
        #expect(result?.id == place.id)
    }

    @Test func firstVisitSkipsAmbiguousPair() {
        let result = FirstVisitPromptLogic.candidate(
            from: [
                makePlace(name: "Starbucks", latitudeOffset: 0.0005),
                makePlace(name: "Other Cafe", latitudeOffset: -0.0006),
            ],
            shops: [],
            userLocation: userLocation
        )
        #expect(result == nil)
    }

    @Test func firstVisitSkipsWhenSecondCafeIsJustOutsideRadiusButClose() {
        let result = FirstVisitPromptLogic.candidate(
            from: [
                makePlace(name: "Starbucks", latitudeOffset: 0.0008),
                makePlace(name: "Other Cafe", latitudeOffset: -0.001),
            ],
            shops: [],
            userLocation: userLocation
        )
        #expect(result == nil)
    }

    @Test func firstVisitPromptsWhenNearestIsClearlyNearest() {
        let nearest = makePlace(name: "Starbucks", latitudeOffset: 0.0002)
        let result = FirstVisitPromptLogic.candidate(
            from: [
                makePlace(name: "Other Cafe", latitudeOffset: -0.0008),
                nearest,
            ],
            shops: [],
            userLocation: userLocation
        )
        #expect(result?.id == nearest.id)
    }

    @Test func firstVisitDuplicateListingsAreNotAmbiguous() {
        let result = FirstVisitPromptLogic.candidate(
            from: [
                makePlace(latitudeOffset: 0.0005),
                makePlace(latitudeOffset: 0.00055),
            ],
            shops: [],
            userLocation: userLocation
        )
        #expect(result?.name == "Starbucks")
    }

    @Test func firstVisitSkipsPlaceAlreadyPromptedToday() {
        let place = makePlace()
        let result = FirstVisitPromptLogic.candidate(
            from: [place],
            shops: [],
            userLocation: userLocation,
            excludedPlaceIDs: [place.id]
        )
        #expect(result == nil)
    }

    @Test func firstVisitSkipsShopAlreadyAnsweredToday() {
        let shop = makeShop(isPublished: false)
        let result = FirstVisitPromptLogic.candidate(
            from: [makePlace()],
            shops: [shop],
            userLocation: userLocation,
            excludedShopIDs: [shop.id]
        )
        #expect(result == nil)
    }

    // MARK: - First-visit state

    @Test func firstVisitPromptedStateIsSameDayOnly() throws {
        let suiteName = "CupmarksFirstVisitTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = FirstVisitPromptStateStore(defaults: defaults)
        let place = makePlace()
        let today = Date()
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: today))
        store.markPrompted(placeID: place.id, on: today)
        #expect(store.promptedPlaceIDs(on: today).contains(place.id))
        #expect(!store.promptedPlaceIDs(on: tomorrow).contains(place.id))
    }

    @Test func firstVisitScheduledPromptPersists() throws {
        let suiteName = "CupmarksFirstVisitTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = FirstVisitPromptStateStore(defaults: defaults)
        let scheduled = ScheduledFirstVisitPrompt(
            promptID: UUID(),
            place: makePlace(),
            detectedAt: Date(),
            fireAt: Date().addingTimeInterval(CheckInManager.briefStaySeconds)
        )
        store.scheduledPrompt = scheduled
        #expect(store.scheduledPrompt?.promptID == scheduled.promptID)
        #expect(store.scheduledPrompt?.place.id == scheduled.place.id)
        store.scheduledPrompt = nil
        #expect(store.scheduledPrompt == nil)
    }

    @Test func firstVisitDismissalKeepsRecoveryPlace() throws {
        let container = try ModelContainer(
            for: Schema([DismissedArrival.self]),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let store = VisitStore(context: context)
        let place = makePlace()
        store.recordDismissal(promptID: UUID(), place: place)
        let arrivals = store.todaysDismissals()
        #expect(arrivals.count == 1)
        #expect(arrivals.first?.discoveredPlaceID == place.id)
        #expect(arrivals.first?.discoveredPlace == place)
    }
}
