import Foundation
import UserNotifications

/// Local notifications for the arrival prompt (Sprint 3). The prompt is a
/// local notification with the approved actions: Check In, Not This Shop,
/// Dismiss. No remote push is used in version 1.
final class NotificationService: NSObject, ObservableObject {
    static let shared = NotificationService()

    static let categoryID = "CHECK_IN_PROMPT"
    static let checkInActionID = "CHECK_IN"
    static let notThisShopActionID = "NOT_THIS_SHOP"
    static let dismissActionID = "DISMISS"
    static let shopIDUserInfoKey = "shopID"
    /// First-visit prompt payload keys. The discovered place travels
    /// with the notification because it is not a saved Shop yet, so
    /// Check In, Dismiss, and Not This Shop still work when the app
    /// was closed and relaunches to handle the tap.
    private static let firstVisitPromptIDKey = "firstVisitPromptID"
    private static let firstVisitNameKey = "firstVisitName"
    private static let firstVisitAddressKey = "firstVisitAddress"
    private static let firstVisitNeighborhoodKey = "firstVisitNeighborhood"
    private static let firstVisitLatitudeKey = "firstVisitLatitude"
    private static let firstVisitLongitudeKey = "firstVisitLongitude"
    private static let firstVisitPhoneKey = "firstVisitPhone"
    private static let firstVisitWebsiteKey = "firstVisitWebsite"

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    /// Plain language status for Settings. Notifications are local only:
    /// the prompt is scheduled on the phone, nothing is sent to a server.
    var statusDescription: String {
        switch authorizationStatus {
        case .notDetermined:
            return "Not set yet"
        case .denied:
            return "Off. Prompts cannot appear."
        case .authorized:
            return "On. Prompts can appear."
        case .provisional:
            return "On, quietly for now. Prompts can appear."
        case .ephemeral:
            return "On for this session."
        @unknown default:
            return "Unknown"
        }
    }

    /// Fired when the user taps Check In on the notification.
    var onCheckInAction: ((UUID) -> Void)?
    /// Fired when the user taps Not This Shop on the notification.
    var onNotThisShopAction: ((UUID) -> Void)?
    /// Fired when the user taps Dismiss on the notification.
    var onDismissAction: ((UUID) -> Void)?
    /// Fired when the user taps the notification body itself.
    var onNotificationTapped: ((UUID) -> Void)?
    /// Fired when a prompt notification fires while the app is open, so the
    /// app can show the in app prompt instead of a banner.
    var onForegroundPrompt: ((UUID) -> Void)?
    /// First-visit prompt callbacks, carrying the prompt id and the
    /// discovered place from the notification payload.
    var onFirstVisitForegroundPrompt: ((UUID, DiscoveredPlace) -> Void)?
    var onFirstVisitNotificationTapped: ((UUID, DiscoveredPlace) -> Void)?
    var onFirstVisitCheckInAction: ((UUID, DiscoveredPlace) -> Void)?
    var onFirstVisitNotThisShopAction: ((UUID, DiscoveredPlace) -> Void)?
    var onFirstVisitDismissAction: ((UUID, DiscoveredPlace) -> Void)?

    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
    }

    func configureCategories() {
        let checkIn = UNNotificationAction(
            identifier: Self.checkInActionID,
            title: "Check In",
            options: [.authenticationRequired]
        )
        let notThisShop = UNNotificationAction(
            identifier: Self.notThisShopActionID,
            title: "Not This Shop",
            options: [.foreground]
        )
        let dismiss = UNNotificationAction(
            identifier: Self.dismissActionID,
            title: "Dismiss",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryID,
            actions: [checkIn, notThisShop, dismiss],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
    }

    func requestAuthorization() async -> Bool {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            await refreshStatus()
            return granted
        } catch {
            return false
        }
    }

    func refreshStatus() async {
        let settings = await center.notificationSettings()
        await MainActor.run {
            authorizationStatus = settings.authorizationStatus
        }
    }

    /// Schedules the arrival prompt to fire after the brief stay check.
    /// The delay is a notification trigger, not an app timer, so the prompt
    /// still arrives when the app is suspended or the phone is locked. An
    /// exit cancels it through `cancelArrivalPrompt`.
    func scheduleArrivalPrompt(for shop: Shop, after seconds: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = "Were you at \(shop.name)?"
        content.body = "\(shop.neighborhood), Detroit. One tap saves this visit."
        content.sound = .default
        content.categoryIdentifier = Self.categoryID
        content.userInfo = [Self.shopIDUserInfoKey: shop.id.uuidString]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        let request = UNNotificationRequest(
            identifier: requestIdentifier(for: shop.id),
            content: content,
            trigger: trigger
        )
        center.add(request) { error in
            if let error {
                print("Failed to schedule arrival prompt: \(error.localizedDescription)")
            }
        }
    }

    func cancelArrivalPrompt(for shopID: UUID) {
        center.removePendingNotificationRequests(withIdentifiers: [requestIdentifier(for: shopID)])
    }

    /// Schedules a first-visit prompt for a cafe found through live
    /// search. Same copy and brief stay delay as a directory prompt,
    /// with the found-nearby label kept honest in the body.
    func scheduleFirstVisitPrompt(promptID: UUID, place: DiscoveredPlace, after seconds: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = "Were you at \(place.name)?"
        content.body = "\(place.neighborhood), Detroit. Found nearby, not verified yet. One tap saves this visit."
        content.sound = .default
        content.categoryIdentifier = Self.categoryID
        var userInfo: [String: Any] = [
            Self.firstVisitPromptIDKey: promptID.uuidString,
            Self.firstVisitNameKey: place.name,
            Self.firstVisitAddressKey: place.address,
            Self.firstVisitNeighborhoodKey: place.neighborhood,
            Self.firstVisitLatitudeKey: place.latitude,
            Self.firstVisitLongitudeKey: place.longitude,
        ]
        if let phoneNumber = place.phoneNumber {
            userInfo[Self.firstVisitPhoneKey] = phoneNumber
        }
        if let websiteURL = place.websiteURL {
            userInfo[Self.firstVisitWebsiteKey] = websiteURL
        }
        content.userInfo = userInfo
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        let request = UNNotificationRequest(
            identifier: firstVisitRequestIdentifier(for: promptID),
            content: content,
            trigger: trigger
        )
        center.add(request) { error in
            if let error {
                print("Failed to schedule first-visit prompt: \(error.localizedDescription)")
            }
        }
    }

    func cancelFirstVisitPrompt(promptID: UUID) {
        center.removePendingNotificationRequests(
            withIdentifiers: [firstVisitRequestIdentifier(for: promptID)]
        )
    }

    private func firstVisitRequestIdentifier(for promptID: UUID) -> String {
        "arrival-first-visit-\(promptID.uuidString)"
    }

    /// Rebuilds the discovered place from a first-visit notification
    /// payload. Nil when the payload is a directory prompt or is
    /// missing fields, so a malformed payload never prompts.
    private func firstVisitPayload(from userInfo: [AnyHashable: Any]) -> (UUID, DiscoveredPlace)? {
        guard let promptIDString = userInfo[Self.firstVisitPromptIDKey] as? String,
              let promptID = UUID(uuidString: promptIDString),
              let name = userInfo[Self.firstVisitNameKey] as? String,
              let address = userInfo[Self.firstVisitAddressKey] as? String,
              let neighborhood = userInfo[Self.firstVisitNeighborhoodKey] as? String,
              let latitude = (userInfo[Self.firstVisitLatitudeKey] as? NSNumber)?.doubleValue,
              let longitude = (userInfo[Self.firstVisitLongitudeKey] as? NSNumber)?.doubleValue
        else { return nil }
        let place = DiscoveredPlace(
            name: name,
            address: address,
            neighborhood: neighborhood,
            latitude: latitude,
            longitude: longitude,
            phoneNumber: userInfo[Self.firstVisitPhoneKey] as? String,
            websiteURL: userInfo[Self.firstVisitWebsiteKey] as? String
        )
        return (promptID, place)
    }

    func cancelAllArrivalPrompts() {
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix("arrival-") }
            self.center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    private func requestIdentifier(for shopID: UUID) -> String {
        "arrival-\(shopID.uuidString)"
    }

    // MARK: - Delegate handling, called from AppDelegate

    /// A prompt fired while the app is open: show the in app prompt and
    /// suppress the banner.
    func handleForegroundNotification(_ notification: UNNotification) {
        let userInfo = notification.request.content.userInfo
        if let (promptID, place) = firstVisitPayload(from: userInfo) {
            onFirstVisitForegroundPrompt?(promptID, place)
            return
        }
        guard let idString = userInfo[Self.shopIDUserInfoKey] as? String,
              let shopID = UUID(uuidString: idString) else { return }
        onForegroundPrompt?(shopID)
    }

    func handleResponse(_ response: UNNotificationResponse) {
        let userInfo = response.notification.request.content.userInfo
        if let (promptID, place) = firstVisitPayload(from: userInfo) {
            switch response.actionIdentifier {
            case Self.checkInActionID:
                onFirstVisitCheckInAction?(promptID, place)
            case Self.notThisShopActionID:
                onFirstVisitNotThisShopAction?(promptID, place)
            case Self.dismissActionID:
                onFirstVisitDismissAction?(promptID, place)
            case UNNotificationDefaultActionIdentifier:
                onFirstVisitNotificationTapped?(promptID, place)
            default:
                break
            }
            return
        }
        guard let idString = userInfo[Self.shopIDUserInfoKey] as? String,
              let shopID = UUID(uuidString: idString) else { return }
        switch response.actionIdentifier {
        case Self.checkInActionID:
            onCheckInAction?(shopID)
        case Self.notThisShopActionID:
            onNotThisShopAction?(shopID)
        case Self.dismissActionID:
            onDismissAction?(shopID)
        case UNNotificationDefaultActionIdentifier:
            onNotificationTapped?(shopID)
        default:
            break
        }
    }
}
