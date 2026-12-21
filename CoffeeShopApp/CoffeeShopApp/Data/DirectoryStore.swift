import Foundation
import SwiftData

/// What Discover can say about the directory right now. The offline state
/// is explicit: cached shops show with their age, never silently stale.
enum DirectoryState: Equatable {
    case loading
    case loaded(shopCount: Int, lastUpdated: Date)
    case offlineCached(shopCount: Int, lastUpdated: Date)
    case empty
    case error(message: String)

    var shopCount: Int {
        switch self {
        case .loaded(let count, _), .offlineCached(let count, _): return count
        default: return 0
        }
    }
}

/// Owns the Detroit directory pipeline: the bundled verified batch seeds the
/// on device cache, and a Supabase refresh replaces it when the project is
/// configured. Local reads always win; the network never blocks the UI.
/// Views read shops through `@Query`; this store only manages loading,
/// refresh, and the directory state line.
@MainActor
final class DirectoryStore: ObservableObject {
    @Published private(set) var state: DirectoryState = .loading
    /// The batch date of the bundled file, shown honestly in Discover.
    @Published private(set) var bundledBatchDate: Date?

    private let context: ModelContext
    private let client: SupabaseDirectoryClient
    private let lastUpdatedKey = "CoffeeShopApp.DirectoryLastUpdated"
    private let bundledBatchKey = "CoffeeShopApp.BundledBatchSeeded"

    init(context: ModelContext, client: SupabaseDirectoryClient = SupabaseDirectoryClient()) {
        self.context = context
        self.client = client
    }

    /// Seeds the cache from the bundled verified batch when it is empty or
    /// when the bundled batch is newer than the one already seeded, then
    /// attempts a network refresh when Supabase is configured.
    func load() async {
        state = .loading
        await seedFromBundleIfNeeded()
        await refresh()
    }

    /// Retries a failed refresh from the error or offline state.
    func retry() async {
        await refresh()
    }

    // MARK: - Bundled batch

    /// Upserts the bundled batch when the cache is empty or the bundled
    /// batch number is newer than the last one seeded, so an app update can
    /// grow the directory without a reinstall. Rows match by the stable
    /// shop UUID; nothing is deleted, so existing visits keep their shop.
    private func seedFromBundleIfNeeded() async {
        guard let url = Bundle.main.url(forResource: "detroit-shops-batch-1", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let batch = try? JSONDecoder().decode(ShopBatchFile.self, from: data) else {
            #if DEBUG
            // Debug only fallback so the UI stays testable without data.
            // Sample shops are labeled in the UI and compiled out of
            // release builds; see SampleData.swift.
            let cachedCount = (try? context.fetchCount(FetchDescriptor<Shop>())) ?? 0
            if cachedCount == 0 {
                for shop in SampleData.makeShops() {
                    context.insert(shop)
                }
                try? context.save()
            }
            #endif
            return
        }
        bundledBatchDate = ShopDTO.dateFormatter.date(from: batch.generated)
        let cachedCount = (try? context.fetchCount(FetchDescriptor<Shop>())) ?? 0
        let seededBatch = UserDefaults.standard.integer(forKey: bundledBatchKey)
        guard cachedCount == 0 || batch.batch > seededBatch else { return }
        var skipped = 0
        for dto in batch.shops where dto.toShop() == nil {
            skipped += 1
        }
        upsert(batch.shops)
        if skipped > 0 {
            print("Directory seed skipped \(skipped) unusable rows.")
        }
        UserDefaults.standard.set(batch.batch, forKey: bundledBatchKey)
        UserDefaults.standard.set(Date(), forKey: lastUpdatedKey)
    }

    // MARK: - Network refresh

    private func refresh() async {
        let allCached = (try? context.fetch(FetchDescriptor<Shop>())) ?? []
        let cachedCount = allCached.count
        let publishedCount = allCached.filter { $0.isPublished }.count
        let lastUpdated = UserDefaults.standard.object(forKey: lastUpdatedKey) as? Date ?? Date()
        guard SupabaseConfiguration.isConfigured else {
            // No Supabase project yet (Sprint 0 account holder step). The
            // bundled verified batch is the directory until then. The count
            // shown is published shops only; unpublished candidates in the
            // batch are not part of the public directory.
            if cachedCount == 0 {
                state = .empty
            } else {
                state = .loaded(shopCount: publishedCount, lastUpdated: lastUpdated)
            }
            return
        }
        do {
            let remote = try await client.fetchPublishedShops()
            upsert(remote)
            retireMissing(from: remote)
            try? context.save()
            UserDefaults.standard.set(Date(), forKey: lastUpdatedKey)
            let count = ((try? context.fetch(FetchDescriptor<Shop>())) ?? []).filter { $0.isPublished }.count
            state = .loaded(shopCount: count, lastUpdated: Date())
        } catch {
            if cachedCount > 0 {
                state = .offlineCached(shopCount: publishedCount, lastUpdated: lastUpdated)
            } else {
                state = .error(message: "The directory could not load. Check your connection and try again.")
            }
        }
    }

    /// Marks cached directory shops unpublished when the remote published
    /// list no longer includes them (a shop closed or was unpublished in
    /// Supabase). The row stays on the phone so existing visits keep their
    /// shop, but the shop stops appearing in Discover, manual check-in, and
    /// region monitoring. User entered shops, sample shops, and shops the
    /// user confirmed through live search are never retired by the remote
    /// directory: a discovered shop is the user's own record, not a
    /// directory row.
    private func retireMissing(from dtos: [ShopDTO]) {
        let publishedIDs = Set(dtos.map { $0.id })
        let existing = (try? context.fetch(FetchDescriptor<Shop>())) ?? []
        for shop in existing where !publishedIDs.contains(shop.id) {
            if shop.isUserEntered || shop.isSample || shop.isDiscovered { continue }
            shop.isPublished = false
            shop.updatedAt = Date()
        }
    }

    /// Inserts new directory rows and updates changed ones, matched by the
    /// stable Supabase UUID. User entered shops and sample shops are never
    /// overwritten by the remote directory. A shop the user confirmed
    /// through live search keeps its local published state while the
    /// directory row stays unpublished; if the directory later publishes
    /// that row, the verified record takes over and the discovered label
    /// comes off.
    private func upsert(_ dtos: [ShopDTO]) {
        let existing = (try? context.fetch(FetchDescriptor<Shop>())) ?? []
        var byID: [UUID: Shop] = [:]
        for shop in existing {
            byID[shop.id] = shop
        }
        for dto in dtos {
            guard let incoming = dto.toShop() else { continue }
            if let current = byID[dto.id] {
                if current.isUserEntered || current.isSample { continue }
                if current.isDiscovered, !incoming.isPublished { continue }
                if incoming.isPublished {
                    current.isDiscovered = false
                }
                current.name = incoming.name
                current.address = incoming.address
                current.neighborhood = incoming.neighborhood
                current.latitude = incoming.latitude
                current.longitude = incoming.longitude
                current.kindRaw = incoming.kindRaw
                current.hoursJSON = incoming.hoursJSON
                current.tags = incoming.tags
                current.photoURL = incoming.photoURL
                current.photoRights = incoming.photoRights
                current.source = incoming.source
                current.lastVerifiedDate = incoming.lastVerifiedDate
                current.isPublished = incoming.isPublished
                current.updatedAt = Date()
            } else {
                context.insert(incoming)
            }
        }
        try? context.save()
    }
}
