import Foundation
import SwiftData
import CoreLocation
import UIKit

/// One arrival waiting for an answer: the in app check in prompt (Screen 6).
/// A directory arrival carries its shop id. A first-visit arrival
/// carries the discovered place instead, because that cafe is not a
/// saved Shop until the user checks in.
struct PendingArrival: Identifiable, Equatable {
    var id: UUID
    var shopID: UUID?
    var shopName: String
    var neighborhood: String
    var arrivedAt: Date
    var discoveredPlace: DiscoveredPlace?

    init(shop: Shop, arrivedAt: Date = Date()) {
        self.id = shop.id
        self.shopID = shop.id
        self.shopName = shop.name
        self.neighborhood = shop.neighborhood
        self.arrivedAt = arrivedAt
        self.discoveredPlace = nil
    }

    init(promptID: UUID, place: DiscoveredPlace, arrivedAt: Date = Date()) {
        self.id = promptID
        self.shopID = nil
        self.shopName = place.name
        self.neighborhood = place.neighborhood
        self.arrivedAt = arrivedAt
        self.discoveredPlace = place
    }

    var isFirstVisit: Bool { discoveredPlace != nil }
}

/// Orchestrates the automatic check in flow (Stories S5, S6, S7).
/// Region entry starts the brief stay check; the local notification prompt
/// is delivered only if the user is still inside the region when it
/// completes, and an exit cancels it. The visit always saves to SwiftData
/// before any jogger is offered (Flow C step 3).
///
/// Dec 4, 2026 field test (Risha's phone, build 1): driving past Madcap
/// Coffee fired a prompt. iOS delivered the region exit too late to
/// cancel the scheduled notification. Two guards now cover that: every
/// location update cancels a scheduled prompt once the user is clearly
/// gone, and delivery itself requires a fresh fix that still puts the
/// user at the shop. A wrong prompt is worse than none.
///
/// First-visit prompts (Risha's pick, Dec 21, 2026) extend the same
/// flow to a cafe that is not in the published directory: a location
/// wake runs the Apple Maps cafe search, one unambiguous cafe within
/// 100 m becomes a candidate, and the same brief stay, cancellation,
/// fresh-fix, no-repeat, and recovery rules apply. Checking in saves
/// the discovered shop locally through the live-search flow, so later
/// visits use normal region monitoring. Nothing is published to any
/// shared directory.
@MainActor
final class CheckInManager: ObservableObject {
    /// The brief stay rule: a prompt fires only after this long inside a
    /// shop region, so walking past a shop never prompts.
    static let briefStaySeconds: TimeInterval = 300
    /// A prompt may only be delivered on a location fix this fresh, so a
    /// stale fix from an earlier stop never prompts.
    static let promptLocationMaxAge: TimeInterval = 120
    /// Delivery requires the user to still be at the shop: the region
    /// plus a small margin for GPS drift.
    static let promptDeliveryRadius: CLLocationDistance = 150
    /// A scheduled prompt is cancelled once the user is clearly gone,
    /// even if iOS has not delivered the region exit yet.
    static let promptCancelRadius: CLLocationDistance = 300
    /// First-visit candidate checks search this far around the user.
    /// The candidate itself must be much closer; the wider net is what
    /// lets the ambiguity guard see the second cafe.
    static let firstVisitSearchRadius: CLLocationDistance = 500
    /// Candidate checks are throttled so location wakes never turn
    /// into continuous Apple Maps querying.
    static let firstVisitSearchMinInterval: TimeInterval = 90
    static let firstVisitSearchMinMoveMeters: CLLocationDistance = 50

    /// The in app prompt, shown as a sheet when set.
    @Published var pendingPrompt: PendingArrival?
    /// The visit just saved, shown in the confirmation sheet.
    @Published var savedVisit: Visit?
    /// The visit the Add Memory sheet is open for (Sprint 4). Set from
    /// the confirmation sheet after a save; cleared when the sheet closes.
    @Published var memoryVisit: Visit?
    /// Set when a check in hits same day duplicate protection, so the UI
    /// opens the existing visit instead of creating a second one.
    @Published var duplicateVisit: Visit?
    /// Today's dismissed arrivals, for the quiet recovery card.
    @Published var recoveryArrivals: [DismissedArrival] = []
    /// The shop a correction is being made from (Not This Shop flow).
    @Published var correctionSource: Shop?
    /// The visit a correction is editing (Sprint 4, Story S15). When set,
    /// picking a shop re-points this visit instead of saving a new one.
    /// Only the Add Memory sheet sets this; the prompt flow never does.
    var correctionTargetVisit: Visit?
    /// The visit just deleted, kept for the 10 second Undo window
    /// (Sprint 6, Story S13). The Visited Undo bar shows while set.
    @Published var deletedVisit: DeletedVisitSnapshot?
    /// The Undo window timer. Cancelled on Undo or on a new delete.
    private var deleteExpiryTask: Task<Void, Never>?
    /// Shops with an arrival prompt scheduled and waiting out the brief
    /// stay check. Location updates sweep this set: clearly gone means
    /// cancelled, exit event or not.
    private var scheduledPromptShopIDs: Set<UUID> = []
    /// A prompt waiting on one fresh location fix before it may deliver.
    private var awaitingFreshLocationShopID: UUID?
    /// First-visit prompt state, persisted on device so cancellation
    /// and the no-repeat rule survive the app being killed.
    private let firstVisitStateStore = FirstVisitPromptStateStore()
    private var scheduledFirstVisit: ScheduledFirstVisitPrompt?
    private var awaitingFreshFirstVisit: ScheduledFirstVisitPrompt?
    private var firstVisitSearchTask: Task<Void, Never>?
    private var firstVisitBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var lastFirstVisitSearchAt: Date?
    private var lastFirstVisitSearchLocation: CLLocation?
    /// Observes remote settings changes from sync, so a prompts flip
    /// on another device starts or stops monitoring here.
    private var settingsChangedObserver: NSObjectProtocol?

    private let context: ModelContext
    private let visitStore: VisitStore
    private let wantToGoStore: WantToGoStore
    private let locationService: LocationService
    private let notificationService: NotificationService

    init(
        context: ModelContext,
        locationService: LocationService,
        notificationService: NotificationService
    ) {
        self.context = context
        self.visitStore = VisitStore(context: context)
        self.wantToGoStore = WantToGoStore(context: context)
        self.locationService = locationService
        self.notificationService = notificationService
        self.scheduledFirstVisit = firstVisitStateStore.scheduledPrompt

        // Callbacks hop to the main actor explicitly: location and
        // notification callbacks arrive outside Swift concurrency.
        locationService.onRegionEntry = { [weak self] shopID in
            Task { @MainActor in self?.handleRegionEntry(shopID) }
        }
        locationService.onRegionExit = { [weak self] shopID in
            Task { @MainActor in self?.handleRegionExit(shopID) }
        }
        locationService.onSignificantMove = { [weak self] in
            Task { @MainActor in self?.handleLocationUpdate() }
        }
        locationService.onFirstVisitRegionExit = { [weak self] promptID in
            Task { @MainActor in self?.handleFirstVisitRegionExit(promptID) }
        }
        notificationService.onForegroundPrompt = { [weak self] shopID in
            Task { @MainActor in self?.deliverPrompt(for: shopID) }
        }
        notificationService.onNotificationTapped = { [weak self] shopID in
            Task { @MainActor in self?.deliverPrompt(for: shopID) }
        }
        notificationService.onCheckInAction = { [weak self] shopID in
            Task { @MainActor in self?.checkInFromNotification(shopID: shopID) }
        }
        notificationService.onNotThisShopAction = { [weak self] shopID in
            Task { @MainActor in self?.startCorrection(for: shopID) }
        }
        notificationService.onDismissAction = { [weak self] shopID in
            Task { @MainActor in self?.dismissFromNotification(shopID: shopID) }
        }
        notificationService.onFirstVisitForegroundPrompt = { [weak self] promptID, place in
            Task { @MainActor in self?.deliverFirstVisitPrompt(promptID: promptID, place: place) }
        }
        notificationService.onFirstVisitNotificationTapped = { [weak self] promptID, place in
            Task { @MainActor in self?.deliverFirstVisitPrompt(promptID: promptID, place: place) }
        }
        notificationService.onFirstVisitCheckInAction = { [weak self] promptID, place in
            Task { @MainActor in self?.checkInFromFirstVisitNotification(promptID: promptID, place: place) }
        }
        notificationService.onFirstVisitNotThisShopAction = { [weak self] promptID, place in
            Task { @MainActor in self?.startCorrection(promptID: promptID, place: place) }
        }
        notificationService.onFirstVisitDismissAction = { [weak self] promptID, place in
            Task { @MainActor in self?.dismissFromFirstVisitNotification(promptID: promptID, place: place) }
        }
        settingsChangedObserver = NotificationCenter.default.addObserver(
            forName: .coffeeShopSettingsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.syncPromptsSetting() }
        }

        refreshRecovery()
    }

    deinit {
        if let settingsChangedObserver {
            NotificationCenter.default.removeObserver(settingsChangedObserver)
        }
        deleteExpiryTask?.cancel()
        firstVisitSearchTask?.cancel()
    }

    // MARK: - Region events

    /// Pure delivery decision, split out for tests. A prompt may only
    /// show on a fresh fix that still puts the user at the shop. No
    /// fix, a stale fix, or a far fix all mean no prompt: a wrong
    /// prompt is worse than none.
    static func shouldDeliverPrompt(distance: Double?, locationAge: TimeInterval?) -> Bool {
        guard let distance, let locationAge else { return false }
        return locationAge <= promptLocationMaxAge && distance <= promptDeliveryRadius
    }

    /// Pure cancellation decision, split out for tests. A scheduled
    /// prompt is cancelled once the user is clearly gone, without
    /// waiting for iOS to deliver the region exit.
    static func shouldCancelScheduledPrompt(distance: Double?) -> Bool {
        guard let distance else { return false }
        return distance > promptCancelRadius
    }

    private func handleRegionEntry(_ shopID: UUID) {
        // One arrival, one prompt: a scheduled first-visit candidate
        // already passed the ambiguity guards, so a nearby directory
        // region does not add a second prompt for the same stay.
        guard scheduledFirstVisit == nil else { return }
        guard promptsEnabled, let shop = fetchShop(id: shopID), !shop.isSample, shop.isPublished else { return }
        // Never prompt twice for the same day: an existing visit or a
        // dismissal already answers this arrival.
        if visitStore.existingVisit(shopID: shopID, on: Date()) != nil { return }
        if recoveryArrivals.contains(where: { $0.shopID == shopID }) { return }
        notificationService.scheduleArrivalPrompt(for: shop, after: Self.briefStaySeconds)
        scheduledPromptShopIDs.insert(shopID)
    }

    private func handleRegionExit(_ shopID: UUID) {
        // Leaving cancels the pending prompt: the no drive by rule.
        notificationService.cancelArrivalPrompt(for: shopID)
        scheduledPromptShopIDs.remove(shopID)
    }

    /// Every location update (including background significant changes):
    /// cancel scheduled prompts for shops the user has clearly left,
    /// retry a delivery that was waiting on a fresh fix, refresh the
    /// monitored set, then check whether the user has arrived at a
    /// cafe that is not in the directory yet. The sweep is what stops
    /// a drive by prompt when iOS delivers the region exit late.
    private func handleLocationUpdate() {
        if let location = locationService.lastLocation {
            for shopID in Array(scheduledPromptShopIDs) {
                guard let shop = fetchShop(id: shopID) else {
                    scheduledPromptShopIDs.remove(shopID)
                    continue
                }
                if Self.shouldCancelScheduledPrompt(distance: shop.distance(from: location)) {
                    notificationService.cancelArrivalPrompt(for: shopID)
                    scheduledPromptShopIDs.remove(shopID)
                }
            }
            sweepScheduledFirstVisit(at: location)
        }
        if let awaiting = awaitingFreshLocationShopID {
            awaitingFreshLocationShopID = nil
            deliverPrompt(for: awaiting, isRetry: true)
        }
        if let awaiting = awaitingFreshFirstVisit {
            awaitingFreshFirstVisit = nil
            deliverFirstVisitPrompt(
                promptID: awaiting.promptID,
                place: awaiting.place,
                isRetry: true
            )
        }
        refreshMonitoredRegions()
        if let location = locationService.lastLocation {
            checkForFirstVisitCandidate(at: location)
        }
    }

    // MARK: - First-visit prompts

    /// Before the fire time, being clearly gone cancels the prompt
    /// without marking it, so a later real stay today can still
    /// prompt. After the fire time the prompt has fired: leaving
    /// marks the place prompted for that day, and an ignored prompt
    /// expires after two hours the same way. Either way the same
    /// place never prompts twice in one day, while tapping the fired
    /// notification still opens this same prompt.
    private func sweepScheduledFirstVisit(at location: CLLocation) {
        guard let scheduled = scheduledFirstVisit else { return }
        let now = Date()
        if now >= scheduled.fireAt.addingTimeInterval(2 * 60 * 60) {
            firstVisitStateStore.markPrompted(placeID: scheduled.place.id, on: scheduled.fireAt)
            clearScheduledFirstVisit()
            return
        }
        let distance = scheduled.place.distance(from: location)
        if Self.shouldCancelScheduledPrompt(distance: distance) {
            if now >= scheduled.fireAt {
                firstVisitStateStore.markPrompted(placeID: scheduled.place.id, on: scheduled.fireAt)
            } else {
                notificationService.cancelFirstVisitPrompt(promptID: scheduled.promptID)
            }
            clearScheduledFirstVisit()
        }
    }

    /// Leaving the candidate region cancels the pending prompt, the
    /// same no-drive-by rule as a directory shop exit.
    private func handleFirstVisitRegionExit(_ promptID: UUID) {
        guard let scheduled = scheduledFirstVisit, scheduled.promptID == promptID else { return }
        if Date() >= scheduled.fireAt {
            firstVisitStateStore.markPrompted(placeID: scheduled.place.id, on: scheduled.fireAt)
        } else {
            notificationService.cancelFirstVisitPrompt(promptID: promptID)
        }
        clearScheduledFirstVisit()
        refreshMonitoredRegions()
    }

    private func clearScheduledFirstVisit() {
        if let scheduled = scheduledFirstVisit {
            locationService.stopMonitoringFirstVisitRegion(promptID: scheduled.promptID)
        }
        scheduledFirstVisit = nil
        firstVisitStateStore.scheduledPrompt = nil
    }

    /// Runs the Apple Maps cafe search around the current location
    /// and schedules a prompt when exactly one safe candidate cafe is
    /// within reach. Throttled, and never while another prompt is
    /// scheduled, showing, or waiting on a fresh fix.
    private func checkForFirstVisitCandidate(at location: CLLocation) {
        guard promptsEnabled, locationService.isAuthorized else { return }
        guard scheduledFirstVisit == nil,
              scheduledPromptShopIDs.isEmpty,
              pendingPrompt == nil,
              awaitingFreshFirstVisit == nil else { return }
        // A stale or very rough fix cannot place the user at a cafe.
        let locationAge = Date().timeIntervalSince(location.timestamp)
        guard locationAge <= 180,
              location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= 150 else { return }
        if let lastAt = lastFirstVisitSearchAt,
           let lastLocation = lastFirstVisitSearchLocation,
           Date().timeIntervalSince(lastAt) < Self.firstVisitSearchMinInterval,
           location.distance(from: lastLocation) < Self.firstVisitSearchMinMoveMeters {
            return
        }
        lastFirstVisitSearchAt = Date()
        lastFirstVisitSearchLocation = location
        firstVisitSearchTask?.cancel()
        beginFirstVisitBackgroundTask()
        let backgroundTaskID = firstVisitBackgroundTaskID
        firstVisitSearchTask = Task { [weak self] in
            defer {
                self?.endFirstVisitBackgroundTask(backgroundTaskID)
            }
            do {
                let places = try await LivePlaceSearch.searchNearby(
                    center: location.coordinate,
                    radiusMeters: Self.firstVisitSearchRadius,
                    cafeCategoryOnly: true
                )
                guard !Task.isCancelled, let self else { return }
                // Judge the candidate against the freshest fix, not
                // the one that started the search.
                let judgeLocation = self.locationService.lastLocation ?? location
                self.scheduleFirstVisitCandidate(from: places, at: judgeLocation)
            } catch {
                if !Task.isCancelled {
                    print("First-visit candidate search failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func beginFirstVisitBackgroundTask() {
        guard firstVisitBackgroundTaskID == .invalid else { return }
        firstVisitBackgroundTaskID = UIApplication.shared.beginBackgroundTask(
            withName: "Cupmarks first-visit arrival check"
        ) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.firstVisitSearchTask?.cancel()
                self.endFirstVisitBackgroundTask(self.firstVisitBackgroundTaskID)
            }
        }
    }

    private func endFirstVisitBackgroundTask(_ taskID: UIBackgroundTaskIdentifier) {
        guard taskID != .invalid, firstVisitBackgroundTaskID == taskID else { return }
        firstVisitBackgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(taskID)
    }

    /// Applies the candidate guards and, when one cafe passes, starts
    /// its brief stay check: persisted schedule, candidate region,
    /// and the delayed local notification.
    private func scheduleFirstVisitCandidate(from places: [DiscoveredPlace], at location: CLLocation) {
        guard promptsEnabled,
              scheduledFirstVisit == nil,
              scheduledPromptShopIDs.isEmpty,
              pendingPrompt == nil else { return }
        let shops = (try? context.fetch(FetchDescriptor<Shop>())) ?? []
        var excludedPlaceIDs = firstVisitStateStore.promptedPlaceIDs()
        excludedPlaceIDs.formUnion(recoveryArrivals.compactMap(\.discoveredPlaceID))
        var excludedShopIDs = visitStore.todaysVisitShopIDs()
        excludedShopIDs.formUnion(recoveryArrivals.map(\.shopID))
        guard let candidate = FirstVisitPromptLogic.candidate(
            from: places,
            shops: shops,
            userLocation: location,
            excludedPlaceIDs: excludedPlaceIDs,
            excludedShopIDs: excludedShopIDs
        ) else { return }

        let now = Date()
        let scheduled = ScheduledFirstVisitPrompt(
            promptID: UUID(),
            place: candidate,
            detectedAt: now,
            fireAt: now.addingTimeInterval(Self.briefStaySeconds)
        )
        scheduledFirstVisit = scheduled
        firstVisitStateStore.scheduledPrompt = scheduled
        // Free one region slot for the candidate, then watch for the
        // exit that cancels the prompt.
        refreshMonitoredRegions()
        locationService.startMonitoringFirstVisitRegion(
            promptID: scheduled.promptID,
            coordinate: candidate.coordinate
        )
        notificationService.scheduleFirstVisitPrompt(
            promptID: scheduled.promptID,
            place: candidate,
            after: Self.briefStaySeconds
        )
    }

    /// Delivers a first-visit prompt in the app under the same rules
    /// as a directory prompt: fresh fix, still at the cafe, never
    /// twice for the same place in one day.
    private func deliverFirstVisitPrompt(promptID: UUID, place: DiscoveredPlace, isRetry: Bool = false) {
        if scheduledFirstVisit?.promptID == promptID {
            clearScheduledFirstVisit()
        }
        guard promptsEnabled else { return }
        if firstVisitStateStore.promptedPlaceIDs().contains(place.id) {
            return
        }
        if recoveryArrivals.contains(where: { $0.discoveredPlaceID == place.id }) { return }
        let shops = (try? context.fetch(FetchDescriptor<Shop>())) ?? []
        let visitedToday = visitStore.todaysVisitShopIDs()
        if shops.contains(where: { visitedToday.contains($0.id) && LivePlaceSearch.matches(place, shop: $0) }) {
            return
        }
        if let pendingPrompt, pendingPrompt.id != promptID {
            // Another prompt is already showing for this arrival.
            // Leave the quiet recovery card instead of stacking.
            firstVisitStateStore.markPrompted(placeID: place.id)
            visitStore.recordDismissal(promptID: promptID, place: place)
            refreshRecovery()
            refreshMonitoredRegions()
            return
        }
        let location = locationService.lastLocation
        let distance = location.flatMap { place.distance(from: $0) }
        let locationAge = location.map { Date().timeIntervalSince($0.timestamp) }
        guard Self.shouldDeliverPrompt(distance: distance, locationAge: locationAge) else {
            let fixIsStaleOrMissing = locationAge.map { $0 > Self.promptLocationMaxAge } ?? true
            if fixIsStaleOrMissing, !isRetry {
                awaitingFreshFirstVisit = ScheduledFirstVisitPrompt(
                    promptID: promptID,
                    place: place,
                    detectedAt: Date(),
                    fireAt: Date()
                )
                locationService.requestOneShotLocation()
            }
            return
        }
        firstVisitStateStore.markPrompted(placeID: place.id)
        pendingPrompt = PendingArrival(promptID: promptID, place: place)
        let settings = UserSettings.current(in: context)
        settings.lastPromptDate = Date()
        settings.lastPromptShopName = place.name
        settings.updatedAt = Date()
        try? context.save()
        refreshMonitoredRegions()
    }

    /// Delivers the prompt when the brief stay check completes. Delivery
    /// requires a fresh fix that still puts the user at the shop; a
    /// stale or missing fix requests one fresh fix and retries once,
    /// and a fresh far fix drops the prompt silently.
    private func deliverPrompt(for shopID: UUID, isRetry: Bool = false) {
        scheduledPromptShopIDs.remove(shopID)
        guard promptsEnabled, let shop = fetchShop(id: shopID), !shop.isSample, shop.isPublished else { return }
        if visitStore.existingVisit(shopID: shopID, on: Date()) != nil { return }
        if recoveryArrivals.contains(where: { $0.shopID == shopID }) { return }
        if let pendingPrompt, pendingPrompt.shopID != shopID {
            // Another prompt is already showing for this arrival.
            // Leave the quiet recovery card instead of stacking.
            visitStore.recordDismissal(shop: shop)
            refreshRecovery()
            return
        }
        let location = locationService.lastLocation
        let distance = location.flatMap { shop.distance(from: $0) }
        let locationAge = location.map { Date().timeIntervalSince($0.timestamp) }
        guard Self.shouldDeliverPrompt(distance: distance, locationAge: locationAge) else {
            let fixIsStaleOrMissing = locationAge.map { $0 > Self.promptLocationMaxAge } ?? true
            if fixIsStaleOrMissing, !isRetry {
                awaitingFreshLocationShopID = shopID
                locationService.requestOneShotLocation()
            }
            return
        }
        pendingPrompt = PendingArrival(shop: shop)
        let settings = UserSettings.current(in: context)
        settings.lastPromptDate = Date()
        settings.lastPromptShopName = shop.name
        settings.updatedAt = Date()
        try? context.save()
    }

    // MARK: - Prompt answers

    /// One tap save from the prompt (Story S6). A first-visit prompt
    /// materializes the discovered shop first, through the same
    /// live-search flow as a Discover check in, so future visits use
    /// normal region monitoring.
    func confirmCheckIn() {
        guard let prompt = pendingPrompt else { return }
        pendingPrompt = nil
        if let place = prompt.discoveredPlace {
            let shop = DiscoveredShopStore.materialize(place, in: context)
            save(shop: shop, source: .automatic)
            refreshMonitoredRegions()
            return
        }
        guard let shopID = prompt.shopID, let shop = fetchShop(id: shopID) else { return }
        save(shop: shop, source: .automatic)
    }

    func dismissPrompt() {
        guard let prompt = pendingPrompt else { return }
        pendingPrompt = nil
        if let place = prompt.discoveredPlace {
            visitStore.recordDismissal(promptID: prompt.id, place: place)
            refreshRecovery()
            return
        }
        guard let shopID = prompt.shopID, let shop = fetchShop(id: shopID) else { return }
        visitStore.recordDismissal(shop: shop)
        refreshRecovery()
    }

    func startCorrection(for shopID: UUID) {
        pendingPrompt = nil
        correctionTargetVisit = nil
        correctionSource = fetchShop(id: shopID)
    }

    /// Not This Shop from a first-visit prompt. The correction list
    /// only needs the cafe name and spot, so it gets a transient shop
    /// that is never inserted: the wrong place is not saved.
    func startCorrection(promptID: UUID, place: DiscoveredPlace) {
        pendingPrompt = nil
        correctionTargetVisit = nil
        if scheduledFirstVisit?.promptID == promptID {
            clearScheduledFirstVisit()
        }
        firstVisitStateStore.markPrompted(placeID: place.id)
        correctionSource = place.makeShop()
        refreshMonitoredRegions()
    }

    /// Picks the corrected shop. In the prompt flow this saves the check
    /// in for the picked shop; when an edit is in progress it re-points
    /// the existing visit instead, and no new visit is created.
    func correctCheckIn(to shop: Shop) {
        correctionSource = nil
        if let target = correctionTargetVisit {
            correctionTargetVisit = nil
            do {
                try visitStore.repointVisit(target, to: shop)
            } catch {
                print("Visit correction failed: \(error.localizedDescription)")
            }
            return
        }
        save(shop: shop, source: .automatic)
    }

    func dismissCorrection() {
        correctionTargetVisit = nil
        correctionSource = nil
    }

    // MARK: - Visit editing (Sprint 4, Story S15)

    /// Starts a shop correction for an existing visit, from the Add Memory
    /// sheet. The correction list is the Sprint 3 path; the target is what
    /// makes it edit instead of check in.
    func beginVisitCorrection(for visit: Visit) {
        correctionTargetVisit = visit
    }

    /// Clears the edit target when the correction list is left without
    /// picking a shop.
    func endVisitCorrection() {
        correctionTargetVisit = nil
    }

    /// Applies the joggers from the Add Memory sheet to a saved visit.
    /// A failed save is logged, never silent, and the visit itself is
    /// never at risk: it was already saved at check in.
    func saveMemory(
        for visit: Visit,
        rating: Int?,
        tags: [String],
        orderText: String?,
        note: String?,
        companionNames: [String],
        photoFilename: String?
    ) {
        do {
            try visitStore.updateMemory(
                for: visit,
                rating: rating,
                tags: tags,
                orderText: orderText,
                note: note,
                companionNames: companionNames,
                photoFilename: photoFilename
            )
        } catch {
            print("Saving memory failed: \(error.localizedDescription)")
        }
    }

    /// Opens the Add Memory sheet for a saved visit, replacing the
    /// confirmation sheet in the single check in sheet.
    func openMemory(for visit: Visit) {
        savedVisit = nil
        memoryVisit = visit
    }

    func clearMemory() {
        memoryVisit = nil
    }

    // MARK: - Notification actions

    private func checkInFromNotification(shopID: UUID) {
        scheduledPromptShopIDs.remove(shopID)
        guard let shop = fetchShop(id: shopID) else { return }
        save(shop: shop, source: .automatic)
    }

    private func dismissFromNotification(shopID: UUID) {
        scheduledPromptShopIDs.remove(shopID)
        guard let shop = fetchShop(id: shopID) else { return }
        visitStore.recordDismissal(shop: shop)
        refreshRecovery()
    }

    /// Check In tapped on a first-visit notification: save the
    /// discovered shop locally, then the visit, exactly like a
    /// Discover live-search check in.
    private func checkInFromFirstVisitNotification(promptID: UUID, place: DiscoveredPlace) {
        if scheduledFirstVisit?.promptID == promptID {
            clearScheduledFirstVisit()
        }
        firstVisitStateStore.markPrompted(placeID: place.id)
        let shop = DiscoveredShopStore.materialize(place, in: context)
        save(shop: shop, source: .automatic)
        refreshMonitoredRegions()
    }

    /// Dismiss tapped on a first-visit notification: no visit, no
    /// second notification, and the quiet recovery card for today.
    private func dismissFromFirstVisitNotification(promptID: UUID, place: DiscoveredPlace) {
        if scheduledFirstVisit?.promptID == promptID {
            clearScheduledFirstVisit()
        }
        firstVisitStateStore.markPrompted(placeID: place.id)
        visitStore.recordDismissal(promptID: promptID, place: place)
        refreshRecovery()
        refreshMonitoredRegions()
    }

    // MARK: - Manual check in (Story S7)

    func manualCheckIn(shop: Shop) {
        save(shop: shop, source: .manual)
    }

    func checkInByTypedName(name: String, neighborhood: String, address: String, coordinate: CLLocationCoordinate2D?) {
        if let target = correctionTargetVisit {
            correctionTargetVisit = nil
            do {
                try visitStore.repointVisitToTypedName(
                    target,
                    name: name,
                    address: address,
                    neighborhood: neighborhood,
                    coordinate: coordinate
                )
            } catch {
                print("Visit correction failed: \(error.localizedDescription)")
            }
            return
        }
        do {
            let visit = try visitStore.saveUnverifiedVisit(
                name: name,
                address: address,
                neighborhood: neighborhood,
                coordinate: coordinate
            )
            savedVisit = visit
        } catch {
            print("Typed name check in failed: \(error.localizedDescription)")
        }
    }

    /// Logs a visit from the recovery card, then clears that dismissal.
    /// A first-visit recovery materializes the discovered shop first,
    /// so logging it by hand still makes it one of the user's shops.
    func checkInFromRecovery(_ arrival: DismissedArrival) {
        if let place = arrival.discoveredPlace {
            let shop = DiscoveredShopStore.materialize(place, in: context)
            if save(shop: shop, source: .manual) {
                visitStore.removeDismissal(id: arrival.id)
                refreshRecovery()
                refreshMonitoredRegions()
            }
            return
        }
        guard let shop = fetchShop(id: arrival.shopID) else { return }
        save(shop: shop, source: .manual)
    }

    // MARK: - Want To Go check in (Sprint 5, Story S12)

    /// Checks in from a Want To Go card. The visit saves first; only then
    /// does the shop leave Want To Go, so a failed save never loses the
    /// saved shop. A shop already visited today still leaves the list,
    /// because it is already in Visited. A shared shop outside the
    /// directory saves as a typed in visit from the entry's own fields.
    func checkInFromWantToGo(_ entry: WantToGoEntry) {
        if let shop = fetchShop(id: entry.shopID) {
            if save(shop: shop, source: .manual) {
                wantToGoStore.remove(entry)
            }
            return
        }
        do {
            let visit = try visitStore.saveUnverifiedVisit(
                name: entry.shopName,
                address: entry.address,
                neighborhood: entry.neighborhood,
                coordinate: locationService.lastLocation?.coordinate
            )
            savedVisit = visit
            wantToGoStore.remove(entry)
            refreshRecovery()
        } catch {
            print("Check in failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Shared save path

    /// Saves a check in and reports whether it worked, so the Want To Go
    /// flow only removes the entry when the visit is actually saved.
    /// A same day duplicate counts as worked: the visit already exists.
    @discardableResult
    private func save(shop: Shop, source: VisitSource) -> Bool {
        do {
            let result = try visitStore.saveCheckIn(shop: shop, source: source)
            if result.wasDuplicate {
                duplicateVisit = result.visit
            } else {
                savedVisit = result.visit
            }
            refreshRecovery()
            return true
        } catch {
            print("Check in failed: \(error.localizedDescription)")
            return false
        }
    }

    func clearConfirmation() {
        savedVisit = nil
    }

    /// Clears whichever check in sheet is showing after a swipe dismiss.
    /// A swiped away prompt counts as a dismissal: it saves nothing, never
    /// repeats for this arrival, and leaves the recovery card for today.
    /// A swiped away memory sheet just closes; the visit stays saved.
    func dismissActiveSheet() {
        if pendingPrompt != nil {
            dismissPrompt()
            return
        }
        if memoryVisit != nil {
            clearMemory()
            return
        }
        if savedVisit != nil {
            savedVisit = nil
            return
        }
        if correctionSource != nil {
            correctionSource = nil
        }
    }

    func clearDuplicate() {
        duplicateVisit = nil
    }

    // MARK: - Prompts setting and monitoring

    var promptsEnabled: Bool {
        UserSettings.current(in: context).autoCheckInPromptsEnabled
    }

    /// Turning prompts off takes effect immediately: monitoring stops and
    /// pending prompts are cancelled (Story S13).
    func setPromptsEnabled(_ enabled: Bool) {
        let settings = UserSettings.current(in: context)
        settings.autoCheckInPromptsEnabled = enabled
        settings.updatedAt = Date()
        try? context.save()
        if enabled {
            startMonitoring()
        } else {
            stopAllPromptWork()
        }
    }

    /// Prompts off, from Settings or a synced setting: monitoring
    /// stops, pending prompts are cancelled, and no first-visit
    /// candidate check runs.
    private func stopAllPromptWork() {
        locationService.stopAllMonitoring()
        notificationService.cancelAllArrivalPrompts()
        scheduledPromptShopIDs = []
        awaitingFreshLocationShopID = nil
        firstVisitSearchTask?.cancel()
        awaitingFreshFirstVisit = nil
        clearScheduledFirstVisit()
        pendingPrompt = nil
    }

    /// Starts region monitoring for the nearest shops. Called on launch
    /// (when authorized and prompts are on) and when the user moves.
    /// A persisted first-visit schedule is restored or expired here,
    /// and one location fix is requested so arriving before launch
    /// still gets its candidate check.
    func startMonitoring() {
        guard promptsEnabled, locationService.isAuthorized else { return }
        locationService.startSignificantChangeMonitoring()
        if let scheduled = scheduledFirstVisit {
            if Date() >= scheduled.fireAt.addingTimeInterval(2 * 60 * 60) {
                firstVisitStateStore.markPrompted(placeID: scheduled.place.id, on: scheduled.fireAt)
                clearScheduledFirstVisit()
            } else {
                locationService.startMonitoringFirstVisitRegion(
                    promptID: scheduled.promptID,
                    coordinate: scheduled.place.coordinate
                )
            }
        }
        refreshMonitoredRegions()
        locationService.requestOneShotLocation()
    }

    func refreshMonitoredRegions() {
        guard promptsEnabled, locationService.isAuthorized else { return }
        let shops = (try? context.fetch(FetchDescriptor<Shop>())) ?? []
        let center = locationService.lastLocation
            ?? CLLocation(latitude: DetroitCenter.coordinate.latitude, longitude: DetroitCenter.coordinate.longitude)
        // One slot is lent to a scheduled first-visit candidate.
        let directoryLimit = scheduledFirstVisit == nil
            ? LocationService.maxMonitoredRegions
            : LocationService.maxMonitoredRegions - 1
        locationService.refreshMonitoredRegions(
            near: shops,
            center: center,
            directoryLimit: directoryLimit
        )
    }

    func refreshRecovery() {
        recoveryArrivals = visitStore.todaysDismissals()
    }

    // MARK: - Delete with Undo (Sprint 6, Story S13)

    /// Deletes a visit and starts the 10 second Undo window. A delete
    /// in progress is finalized first, so only one Undo bar ever shows.
    /// The photo file stays until the window expires, so Undo restores
    /// the visit whole.
    func deleteVisit(_ visit: Visit) {
        if let pending = deletedVisit {
            finalizeDeletion(of: pending)
        }
        deleteExpiryTask?.cancel()
        guard let snapshot = try? visitStore.deleteVisit(visit) else { return }
        deletedVisit = snapshot
        deleteExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            guard let self, let current = self.deletedVisit, current.id == snapshot.id else { return }
            self.finalizeDeletion(of: current)
            self.deletedVisit = nil
        }
    }

    /// Restores the deleted visit, whole, with the same id. The photo
    /// file was never removed, and the tombstone is cleared, so the
    /// backup row survives the next sync.
    func undoDelete() {
        deleteExpiryTask?.cancel()
        guard let snapshot = deletedVisit else { return }
        deletedVisit = nil
        try? visitStore.restoreVisit(from: snapshot)
    }

    /// The Undo window expired: the photo file goes, and the visit is
    /// gone from Visited, search, and the map. The backup row follows
    /// on the next sync, through the tombstone.
    private func finalizeDeletion(of snapshot: DeletedVisitSnapshot) {
        if let filename = snapshot.photoFilename {
            VisitPhotoStore.delete(filename: filename)
        }
    }

    /// Removes photo files no visit references, including stale drafts.
    /// Runs on launch; the app owns the folder, so nothing else in it
    /// is ever deleted by mistake.
    func cleanupOrphanedPhotos() {
        visitStore.cleanupOrphanedPhotos()
    }

    // MARK: - Helpers

    func fetchShop(id: UUID) -> Shop? {
        var descriptor = FetchDescriptor<Shop>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Reapplies the prompts setting after a remote sync changed it:
    /// prompts on starts monitoring, prompts off stops it and cancels
    /// pending prompts. The setting itself is never written here.
    private func syncPromptsSetting() {
        if promptsEnabled {
            startMonitoring()
        } else {
            stopAllPromptWork()
        }
    }
}
