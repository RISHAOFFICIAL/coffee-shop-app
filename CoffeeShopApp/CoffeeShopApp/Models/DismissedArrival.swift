import Foundation
import SwiftData

/// One dismissed check in prompt. Dismissing saves nothing and the same
/// arrival never prompts again, but the quiet same day recovery card in
/// Discover and Visited lets the user log it by hand (Flow C step 7).
/// Rows older than today are cleaned up when the recovery card refreshes.
///
/// A dismissed first-visit prompt has no saved Shop yet, so the row
/// also carries the discovered place fields. Logging it from the
/// recovery card materializes that place through the live-search flow.
/// The fields stay optional so directory dismissals and older rows
/// migrate without a schema change beyond added columns.
@Model
final class DismissedArrival {
    @Attribute(.unique) var id: UUID
    var shopID: UUID
    var shopName: String
    var neighborhood: String
    var dismissedAt: Date
    /// First-visit prompt fields, nil for directory shop dismissals.
    var discoveredPlaceID: String?
    var discoveredAddress: String?
    var discoveredLatitude: Double?
    var discoveredLongitude: Double?
    var discoveredPhoneNumber: String?
    var discoveredWebsiteURL: String?

    init(
        id: UUID = UUID(),
        shopID: UUID,
        shopName: String,
        neighborhood: String,
        dismissedAt: Date = Date(),
        discoveredPlace: DiscoveredPlace? = nil
    ) {
        self.id = id
        self.shopID = shopID
        self.shopName = shopName
        self.neighborhood = neighborhood
        self.dismissedAt = dismissedAt
        self.discoveredPlaceID = discoveredPlace?.id
        self.discoveredAddress = discoveredPlace?.address
        self.discoveredLatitude = discoveredPlace?.latitude
        self.discoveredLongitude = discoveredPlace?.longitude
        self.discoveredPhoneNumber = discoveredPlace?.phoneNumber
        self.discoveredWebsiteURL = discoveredPlace?.websiteURL
    }

    /// The discovered place behind a first-visit dismissal, rebuilt
    /// from the stored fields. Nil for directory dismissals.
    var discoveredPlace: DiscoveredPlace? {
        guard let discoveredAddress,
              let discoveredLatitude,
              let discoveredLongitude else { return nil }
        return DiscoveredPlace(
            name: shopName,
            address: discoveredAddress,
            neighborhood: neighborhood,
            latitude: discoveredLatitude,
            longitude: discoveredLongitude,
            phoneNumber: discoveredPhoneNumber,
            websiteURL: discoveredWebsiteURL
        )
    }
}
