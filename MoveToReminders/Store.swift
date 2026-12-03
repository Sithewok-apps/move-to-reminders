import Foundation
import StoreKit

/// One-time "Move to Reminders Pro" unlock ($4.99): move every list, with no task limit.
/// If the product isn't available (not set up yet, or no network), the app simply stays free.
@MainActor
final class Store: ObservableObject {
    static let proID = "com.sithewok.movetoreminders.pro"

    @Published private(set) var product: Product?
    @Published private(set) var isPro = false
    @Published var message: String?
    /// True while a purchase is in progress, so a second tap can't start another one.
    @Published private(set) var buying = false
    private var updates: Task<Void, Never>?

    init() {
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let t) = result { await t.finish() }
                await self?.refresh()
            }
        }
        Task { await load() }
    }

    deinit { updates?.cancel() }

    func load() async {
        await refresh()
        // Try a few times: one failed fetch (say, no signal at launch) shouldn't hide Pro for the whole session.
        for wait: UInt64 in [0, 3, 15] {
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            if let found = try? await Product.products(for: [Self.proID]).first {
                product = found
                break
            }
        }
    }

    func refresh() async {
        var owned = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let t) = result, t.productID == Self.proID, t.revocationDate == nil { owned = true }
        }
        isPro = owned
    }

    func buy() async {
        guard let product, !buying else { return }
        buying = true
        defer { buying = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                if case .verified(let t) = result { await t.finish() }
                await refresh()
            case .pending: message = "Purchase pending approval."
            case .userCancelled: break
            @unknown default: break
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func restore() async {
        do { try await AppStore.sync() } catch { message = error.localizedDescription; return }
        await refresh()
        if !isPro { message = "No previous purchase found." }
    }
}
