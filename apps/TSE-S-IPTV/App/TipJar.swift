import Foundation
import Observation
import OSLog
import StoreKit

/// Optional tips through In-App Purchase (consumables). Tips unlock nothing: every feature is free.
///
/// The products are created in App Store Connect (see README › Support the project). Until they exist,
/// or when the App Store can't be reached, `products` stays empty and the tip jar isn't shown.
@MainActor
@Observable
final class TipJar {
    /// Each App Store app has its own products, and product IDs are unique across every app, so the
    /// Apple TV, iPhone/iPad and Mac apps each use their own (Config/TipJar.storekit and TipJar-Mobile.storekit).
    static let productIDs = ["small", "medium", "large"].map { "\(productPrefix).tip.\($0)" }

    private static var productPrefix: String {
        #if os(tvOS)
        "cloud.thesoftwareengineer.tse_s_iptv"
        #elseif targetEnvironment(macCatalyst)
        "cloud.thesoftwareengineer.tse_s_iptv_mac"
        #else
        "cloud.thesoftwareengineer.tse_s_iptv_mobile"
        #endif
    }

    enum State: Equatable {
        case idle
        case purchasing(String)
        case thanks
        case pending
        case failed(String)
    }

    private(set) var products: [Product] = []
    private(set) var loaded = false
    var state: State = .idle
    private var updates: Task<Void, Never>?
    private static let log = Logger(subsystem: "cloud.thesoftwareengineer.tse-s-iptv", category: "tips")

    /// Finishes transactions that complete outside a purchase sheet (Ask to Buy, interrupted purchases).
    func start() {
        guard updates == nil else { return }
        updates = Task.detached {
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
            }
        }
    }

    func load() async {
        guard !loaded else { return }
        Self.log.info("Loading tip products")
        do {
            products = try await Product.products(for: Self.productIDs).sorted { $0.price < $1.price }
            // None yet (not set up in App Store Connect, or no StoreKit file): ask again next time.
            loaded = !products.isEmpty
            Self.log.info("Tip products: \(self.products.map(\.id), privacy: .public)")
        } catch {
            products = []  // offline or products not set up: hide the tip jar, try again next time
            Self.log.error("Tip products failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func tip(_ product: Product) async {
        state = .purchasing(product.id)
        do {
            switch try await product.purchase() {
            case .success(let result):
                guard case .verified(let transaction) = result else {
                    state = .failed("The App Store couldn't verify this tip. Please try again later.")
                    return
                }
                await transaction.finish()
                state = .thanks
            case .pending:
                state = .pending
            case .userCancelled:
                state = .idle
            @unknown default:
                state = .idle
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
