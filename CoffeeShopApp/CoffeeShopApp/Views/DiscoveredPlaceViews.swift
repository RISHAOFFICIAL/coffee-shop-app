import SwiftUI
import SwiftData
import UIKit

/// The "Found nearby" badge on live search results (Sprint 8), so a
/// discovered place is never mistaken for a verified directory shop.
/// Outlined, where the Sample badge is filled: the two never blur.
struct FoundNearbyBadge: View {
    var body: some View {
        Text("Found nearby")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.appAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.appSurfaceAlt, in: Capsule())
            .overlay(Capsule().stroke(Color.appAccent, lineWidth: 1))
            .accessibilityLabel("Found nearby through live search, not a verified directory shop")
    }
}

/// A hollow map pin for discovered places: directory pins are filled
/// caramel, discovered pins are an outlined circle, so the verified
/// layer reads first at a glance.
struct DiscoveredPinView: View {
    let place: DiscoveredPlace
    var isSelected: Bool = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.appSurface)
                .frame(width: isSelected ? 40 : 32, height: isSelected ? 40 : 32)
                .overlay(Circle().stroke(Color.appAccent, lineWidth: 2))
                .shadow(color: .black.opacity(0.25), radius: 4, x: 0, y: 2)
            Image(systemName: "cup.and.saucer")
                .font(.system(size: isSelected ? 17 : 14))
                .foregroundStyle(.appAccent)
        }
        .accessibilityLabel("\(place.name) pin, found nearby")
    }
}

/// One discovered row in the Discover list, shaped like ShopRowView:
/// name, neighborhood, the honest hours line, and distance.
struct DiscoveredPlaceRowView: View {
    let place: DiscoveredPlace
    var distanceText: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(place.name)
                        .font(.coffeeCardTitle)
                        .foregroundStyle(.appText)
                        .lineLimit(1)
                    FoundNearbyBadge()
                }
                Text("\(place.neighborhood), Coffee shop")
                    .font(.coffeeSecondary)
                    .foregroundStyle(.appTextSecondary)
                Text("Hours not verified yet")
                    .font(.coffeeSecondary)
                    .foregroundStyle(.appTextSecondary)
            }
            Spacer()
            if let distanceText {
                Text(distanceText)
                    .font(.coffeeSecondary.weight(.semibold))
                    .foregroundStyle(.appTextSecondary)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.appTextSecondary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rowAccessibilityLabel)
    }

    private var rowAccessibilityLabel: String {
        var label = "\(place.name), found nearby, \(place.neighborhood), hours not verified yet"
        if let distanceText {
            label += ", \(distanceText) away"
        }
        return label
    }
}

/// The map preview card for a discovered place, shaped like PlaceCardView.
struct DiscoveredPlaceCardView: View {
    let place: DiscoveredPlace
    let onTap: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(place.name)
                        .font(.coffeeCardTitle)
                        .foregroundStyle(.appText)
                        .lineLimit(1)
                    FoundNearbyBadge()
                }
                Text("\(place.neighborhood), Coffee shop")
                    .font(.coffeeSecondary)
                    .foregroundStyle(.appTextSecondary)
                Text("Hours not verified yet")
                    .font(.coffeeSecondary)
                    .foregroundStyle(.appTextSecondary)
                Text("Tap for details, directions, check in")
                    .font(.coffeeSecondary)
                    .foregroundStyle(.appTextSecondary)
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.appTextSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close preview")
        }
        .padding(CoffeeSpacing.screenMargin)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .glassCard()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(place.name), found nearby, \(place.neighborhood), hours not verified yet")
        .accessibilityHint("Tap to open place detail")
    }
}

/// Detail for a discovered place (Sprint 8): name, address, distance,
/// phone and website when Apple Maps provides them, and the honest line
/// that it is not in the directory yet. Check In and Save to Want To Go
/// save it as a real Shop first (marked discovered, never verified),
/// then the screen becomes the regular shop detail.
struct DiscoveredPlaceDetailView: View {
    let place: DiscoveredPlace

    @State private var savedShop: Shop?
    @EnvironmentObject private var checkInManager: CheckInManager
    @EnvironmentObject private var locationService: LocationService
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        if let savedShop {
            ShopDetailView(shop: savedShop)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: CoffeeSpacing.screenMargin) {
                    header
                    actions
                    Text("Found through live search. Not in the Cupmarks directory yet, so hours are not verified. Check in or save it and it becomes one of your shops.")
                        .font(.coffeeSecondary)
                        .foregroundStyle(.appTextSecondary)
                }
                .padding(CoffeeSpacing.screenMargin)
            }
            .background(Color.appBackground)
            .navigationTitle("Shop Detail")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(place.name)
                    .font(.coffeeTitle)
                    .foregroundStyle(.appText)
                FoundNearbyBadge()
            }
            Text("Coffee shop, \(place.neighborhood), Detroit")
                .font(.coffeeBody)
                .foregroundStyle(.appTextSecondary)
            Text("Hours not verified yet")
                .font(.coffeeBody)
                .foregroundStyle(.appTextSecondary)
            if !place.address.isEmpty {
                Text(place.address)
                    .font(.coffeeBody)
                    .foregroundStyle(.appText)
            }
            if let distanceText = place.distanceText(from: locationService.lastLocation) {
                Text(distanceText + " away")
                    .font(.coffeeSecondary)
                    .foregroundStyle(.appTextSecondary)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button("Directions") {
                Directions.open(coordinate: place.coordinate, name: place.name)
            }
            .buttonStyle(PrimaryButtonStyle())
            Button("Check In Here") {
                let shop = DiscoveredShopStore.materialize(place, in: modelContext)
                savedShop = shop
                checkInManager.manualCheckIn(shop: shop)
            }
            .buttonStyle(SecondaryButtonStyle())
            Button("Save to Want To Go") {
                let shop = DiscoveredShopStore.materialize(place, in: modelContext)
                WantToGoStore(context: modelContext).save(shop: shop)
                savedShop = shop
            }
            .buttonStyle(SecondaryButtonStyle())
            if let phoneNumber = place.phoneNumber, !phoneNumber.isEmpty {
                Button("Call \(phoneNumber)") {
                    if let url = URL(string: "tel:\(phoneNumber.filter { $0.isNumber || $0 == "+" })") {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            if let websiteURL = place.websiteURL, let url = URL(string: websiteURL) {
                Button("Website") {
                    UIApplication.shared.open(url)
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
    }
}
