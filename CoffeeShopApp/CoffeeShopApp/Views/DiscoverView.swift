import SwiftUI
import SwiftData
import MapKit
import CoreLocation

/// Discover (Screens 2, 3, 4): the map and list of Detroit coffee shops,
/// search by name or neighborhood, and the Open Now, Independent Only, and
/// neighborhood filters. Map and list filter the same array through
/// ShopFilter, so they can never disagree (Story S2).
struct DiscoverView: View {
    @Query(filter: #Predicate<Shop> { $0.isPublished }, sort: \Shop.name) private var shops: [Shop]
    @EnvironmentObject private var directoryStore: DirectoryStore
    @EnvironmentObject private var locationService: LocationService
    @EnvironmentObject private var checkInManager: CheckInManager

    private enum Mode: String, CaseIterable {
        case map = "Map"
        case list = "List"
    }

    @State private var mode: Mode = .map
    @State private var criteria = ShopFilterCriteria()
    @State private var showFilters = false
    @State private var selectedShopID: UUID?
    @State private var selectedDiscoveredID: String?
    @State private var showManualCheckIn = false
    @State private var navigationPath = NavigationPath()
    @State private var didCenterOnUser = false
    @StateObject private var liveSearch = LiveSearchModel()
    @State private var searchDebounce: Task<Void, Never>?
    /// The map region currently on screen, for typed searches and the
    /// Search This Area button (Sprint 8).
    @State private var visibleRegion = MKCoordinateRegion(
        center: DetroitCenter.coordinate,
        span: MKCoordinateSpan(latitudeDelta: 0.09, longitudeDelta: 0.09)
    )
    /// Where the last nearby search ran, so the Search This Area button
    /// only appears after the map moves away from it.
    @State private var lastSearchedCenter: CLLocationCoordinate2D?
    @State private var cameraPosition = MapCameraPosition.region(
        MKCoordinateRegion(
            center: DetroitCenter.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.09, longitudeDelta: 0.09)
        )
    )

    private var filteredShops: [Shop] {
        ShopFilter.apply(shops, criteria: criteria, userLocation: locationService.lastLocation)
    }

    /// Live results with directory matches removed (checked again here,
    /// so a place saved by check in never shows twice), then filtered by
    /// the same criteria as the directory (Sprint 8).
    private var discoveredPlaces: [DiscoveredPlace] {
        let unmatched = LivePlaceSearch.unmatched(liveSearch.places, against: shops)
        return LivePlaceSearch.filterDiscovered(unmatched, criteria: criteria)
    }

    /// The one merged list both the map and the list draw from.
    private var mergedItems: [DiscoverItem] {
        LivePlaceSearch.merged(
            shops: filteredShops,
            places: discoveredPlaces,
            userLocation: locationService.lastLocation
        )
    }

    private var selectedShop: Shop? {
        guard let selectedShopID else { return nil }
        return shops.first { $0.id == selectedShopID }
    }

    private var selectedDiscoveredPlace: DiscoveredPlace? {
        guard let selectedDiscoveredID else { return nil }
        return discoveredPlaces.first { $0.id == selectedDiscoveredID }
    }

    /// True while the directory itself is the thing on screen (loading,
    /// error, or empty), rather than the map or list.
    private var isShowingDirectoryState: Bool {
        switch directoryStore.state {
        case .loading where shops.isEmpty: return true
        case .error where shops.isEmpty: return true
        case .empty: return true
        default: return false
        }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if isShowingDirectoryState {
                    directoryStateView
                } else if mode == .map {
                    ZStack(alignment: .top) {
                        mapView
                        topControls
                    }
                } else {
                    VStack(spacing: 0) {
                        topControls
                        listView
                    }
                    .background(Color.appBackground)
                }
            }
            .navigationTitle("Cupmarks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { shopID in
                if let shop = shops.first(where: { $0.id == shopID }) {
                    ShopDetailView(shop: shop)
                } else {
                    GoneRecordView(message: "This shop is no longer in the directory.")
                }
            }
            .navigationDestination(for: String.self) { placeID in
                if let place = liveSearch.places.first(where: { $0.id == placeID }) {
                    DiscoveredPlaceDetailView(place: place)
                } else {
                    GoneRecordView(message: "This place is no longer in the live results.")
                }
            }
            .sheet(isPresented: $showFilters) {
                FiltersView(
                    neighborhoods: ShopFilter.neighborhoods(in: shops),
                    current: criteria
                ) { updated in
                    criteria = updated
                }
            }
            .sheet(isPresented: $showManualCheckIn) {
                ManualCheckInView()
            }
            .onChange(of: locationService.lastLocation) { _, location in
                guard let location else { return }
                if !didCenterOnUser {
                    didCenterOnUser = true
                    cameraPosition = .region(
                        MKCoordinateRegion(
                            center: location.coordinate,
                            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
                        )
                    )
                }
                if criteria.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    lastSearchedCenter = location.coordinate
                    liveSearch.refreshNearby(center: location, directory: shops)
                }
            }
            .onChange(of: criteria.searchText) { _, text in
                searchDebounce?.cancel()
                let query = text.trimmingCharacters(in: .whitespaces)
                if query.isEmpty {
                    liveSearch.clear()
                    if let location = locationService.lastLocation {
                        lastSearchedCenter = location.coordinate
                        liveSearch.refreshNearby(center: location, directory: shops, force: true)
                    }
                    return
                }
                searchDebounce = Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    liveSearch.searchText(query, region: visibleRegion, directory: shops)
                }
            }
            .onAppear {
                locationService.requestOneShotLocation()
                if let location = locationService.lastLocation,
                   criteria.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    lastSearchedCenter = location.coordinate
                    liveSearch.refreshNearby(center: location, directory: shops)
                }
            }
        }
    }

    // MARK: - Directory states

    @ViewBuilder
    private var directoryStateView: some View {
        ZStack(alignment: .top) {
            Color.appBackground.ignoresSafeArea()
            CupmarksBrandHeaderView()
                .padding(.horizontal, CoffeeSpacing.screenMargin)
                .padding(.top, 8)
            switch directoryStore.state {
            case .loading:
                DirectoryLoadingSkeletonView()
            case .error(let message):
                VStack(spacing: 14) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 36))
                        .foregroundStyle(.appAccent)
                    Text(message)
                        .font(.coffeeBody)
                        .foregroundStyle(.appTextSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button("Retry") {
                        Task { await directoryStore.retry() }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.horizontal, 32)
                }
            default:
                VStack(spacing: 12) {
                    Image(systemName: "cup.and.saucer")
                        .font(.system(size: 36))
                        .foregroundStyle(.appAccent)
                    Text("No shops in the directory yet.")
                        .font(.coffeeBody)
                        .foregroundStyle(.appTextSecondary)
                }
            }
        }
    }

    // MARK: - Map

    private var mapView: some View {
        Map(position: $cameraPosition) {
            ForEach(filteredShops) { shop in
                Annotation(shop.name, coordinate: shop.coordinate) {
                    Button {
                        selectedShopID = shop.id
                        selectedDiscoveredID = nil
                    } label: {
                        ShopPinView(shop: shop, isSelected: selectedShopID == shop.id)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Tap to preview this shop")
                }
            }
            ForEach(discoveredPlaces) { place in
                Annotation(place.name, coordinate: place.coordinate) {
                    Button {
                        selectedDiscoveredID = place.id
                        selectedShopID = nil
                    } label: {
                        DiscoveredPinView(place: place, isSelected: selectedDiscoveredID == place.id)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Tap to preview this place")
                }
            }
            UserAnnotation()
        }
        .mapStyle(.standard)
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .onMapCameraChange { context in
            visibleRegion = context.region
        }
        .ignoresSafeArea()
        .safeAreaInset(edge: .bottom) {
            if let shop = selectedShop {
                PlaceCardView(
                    shop: shop,
                    onTap: { navigationPath.append(shop.id) },
                    onClose: { selectedShopID = nil }
                )
                .padding(.horizontal, CoffeeSpacing.screenMargin)
                .padding(.bottom, 8)
            } else if let place = selectedDiscoveredPlace {
                DiscoveredPlaceCardView(
                    place: place,
                    onTap: { navigationPath.append(place.id) },
                    onClose: { selectedDiscoveredID = nil }
                )
                .padding(.horizontal, CoffeeSpacing.screenMargin)
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - List

    @ViewBuilder
    private var listView: some View {
        if mergedItems.isEmpty {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 36))
                    .foregroundStyle(.appAccent)
                Text("No shops match that in Detroit yet.")
                    .font(.coffeeBody)
                    .foregroundStyle(.appTextSecondary)
                    .multilineTextAlignment(.center)
                if let activeFilters = criteria.activeFiltersDescription {
                    Text("With these filters on: \(activeFilters).")
                        .font(.coffeeSecondary)
                        .foregroundStyle(.appTextSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                Button("Clear Filters") {
                    criteria = ShopFilterCriteria()
                }
                .buttonStyle(SecondaryButtonStyle())
                .padding(.horizontal, 32)
                Spacer()
            }
        } else {
            List {
                ForEach(mergedItems) { item in
                    switch item {
                    case .shop(let shop):
                        NavigationLink(value: shop.id) {
                            ShopRowView(
                                shop: shop,
                                distanceText: shop.distanceText(from: locationService.lastLocation)
                            )
                        }
                    case .discovered(let place):
                        NavigationLink(value: place.id) {
                            DiscoveredPlaceRowView(
                                place: place,
                                distanceText: place.distanceText(from: locationService.lastLocation)
                            )
                        }
                    }
                }
                directoryFooter
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.appBackground)
        }
    }

    private var directoryFooter: some View {
        Group {
            if case .loaded(_, let lastUpdated) = directoryStore.state {
                Text(directoryFooterText(lastUpdated: lastUpdated))
                    .font(.coffeeSecondary)
                    .foregroundStyle(.appTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else if case .offlineCached(_, let lastUpdated) = directoryStore.state {
                Text(directoryFooterText(lastUpdated: lastUpdated) + " Showing saved shops, it may be out of date.")
                    .font(.coffeeSecondary)
                    .foregroundStyle(.appTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }

    private func directoryFooterText(lastUpdated: Date) -> String {
        "Directory updated \(DateFormatters.mediumDate.string(from: lastUpdated))."
    }

    // MARK: - Top controls

    private var topControls: some View {
        VStack(spacing: 10) {
            CupmarksBrandHeaderView()

            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.appTextSecondary)
                    TextField("Search coffee shops", text: $criteria.searchText)
                        .font(.coffeeBody)
                        .foregroundStyle(.appText)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Search coffee shops by name or neighborhood")
                    if !criteria.searchText.isEmpty {
                        Button {
                            criteria.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.appTextSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: CoffeeSpacing.minTapTarget)
                .glassPill()

                Button {
                    showFilters = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.appText)
                            .frame(width: CoffeeSpacing.minTapTarget, height: CoffeeSpacing.minTapTarget)
                            .glassPill()
                        if criteria.openNowOnly || criteria.independentOnly || criteria.neighborhood != nil {
                            Circle()
                                .fill(Color.appAccent)
                                .frame(width: 10, height: 10)
                                .offset(x: -6, y: 6)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Filters")
                .accessibilityValue(criteria.activeFiltersDescription ?? "No filters")

                Button("Check In") {
                    showManualCheckIn = true
                }
                .font(.coffeeSecondary.weight(.semibold))
                .foregroundStyle(.appPrimaryText)
                .padding(.horizontal, 14)
                .frame(minHeight: CoffeeSpacing.minTapTarget)
                .background(Color.appPrimary, in: Capsule())
                .accessibilityLabel("Check in manually")
            }

            Picker("View", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 220)

            locationBanner
            offlineBanner
            liveSearchBanner
            searchThisAreaButton
            ForEach(checkInManager.recoveryArrivals) { arrival in
                RecoveryCardView(arrival: arrival) {
                    checkInManager.checkInFromRecovery(arrival)
                }
            }
        }
        .padding(.horizontal, CoffeeSpacing.screenMargin)
        .padding(.top, 8)
        .padding(.bottom, mode == .list ? 8 : 0)
    }

    @ViewBuilder
    private var locationBanner: some View {
        if !locationService.isAuthorized {
            Button {
                openSystemSettings()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "location.slash")
                    Text("Location is off. Showing Detroit. Tap to fix in Settings.")
                        .font(.coffeeSecondary.weight(.semibold))
                }
                .foregroundStyle(.appText)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .glassPill()
        }
    }

    @ViewBuilder
    private var offlineBanner: some View {
        if case .offlineCached = directoryStore.state {
            Button {
                Task { await directoryStore.retry() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark")
                    Text("You are offline. Showing saved shops. Tap to retry.")
                        .font(.coffeeSecondary.weight(.semibold))
                }
                .foregroundStyle(.appText)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .glassPill()
        }
    }

    /// Live search status (Sprint 8): a quiet line while searching, and
    /// an honest one when the live layer could not load. The directory
    /// stays on screen either way.
    @ViewBuilder
    private var liveSearchBanner: some View {
        if liveSearch.isSearching {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Searching nearby coffee shops...")
                    .font(.coffeeSecondary.weight(.semibold))
            }
            .foregroundStyle(.appText)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassPill()
        } else if liveSearch.lastSearchFailed {
            HStack(spacing: 8) {
                Image(systemName: "wifi.exclamationmark")
                Text("Live search could not load. Showing directory shops.")
                    .font(.coffeeSecondary.weight(.semibold))
            }
            .foregroundStyle(.appText)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassPill()
        }
    }

    /// True after the map moves about a kilometer from where the last
    /// nearby search ran, so the button only appears when it helps.
    private var mapMovedSinceSearch: Bool {
        guard let lastSearchedCenter else { return true }
        let searched = CLLocation(latitude: lastSearchedCenter.latitude, longitude: lastSearchedCenter.longitude)
        let visible = CLLocation(latitude: visibleRegion.center.latitude, longitude: visibleRegion.center.longitude)
        return searched.distance(from: visible) > 1000
    }

    @ViewBuilder
    private var searchThisAreaButton: some View {
        if mode == .map, mapMovedSinceSearch, !liveSearch.isSearching {
            Button {
                let center = CLLocation(
                    latitude: visibleRegion.center.latitude,
                    longitude: visibleRegion.center.longitude
                )
                lastSearchedCenter = visibleRegion.center
                liveSearch.refreshNearby(center: center, directory: shops, force: true)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text("Search this area")
                        .font(.coffeeSecondary.weight(.semibold))
                }
                .foregroundStyle(.appText)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .glassPill()
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// The first load skeleton (Sprint 7): placeholder rows shaped like shop
/// rows, instead of a bare spinner, while the directory loads with no
/// cache. A refresh with cached shops keeps showing the cached list, so
/// this only appears on a first load. The placeholder words are hidden
/// from VoiceOver; the container reads as one loading line. The redacted
/// treatment is static, so Reduce Motion needs no special case here.
struct DirectoryLoadingSkeletonView: View {
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<6, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    Text("Coffee shop name")
                        .font(.coffeeCardTitle)
                    Text("Neighborhood, Independent")
                        .font(.coffeeSecondary)
                    Text("Open Now, until 6 pm")
                        .font(.coffeeSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, CoffeeSpacing.screenMargin)
                .padding(.vertical, 12)
                Divider()
            }
            Spacer()
        }
        .redacted(reason: .placeholder)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading Detroit shops")
    }
}
