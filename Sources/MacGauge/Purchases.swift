import SwiftUI
import StoreKit

@MainActor final class Purchases: ObservableObject {
    static let productID = "pacekiln.pro.monthly"
    let usesAppStore: Bool
    private let publicKey: Data?
    private let defaults: UserDefaults
    private var expiration: Date?
    private var expirationTimer: Timer?

    init(usesAppStore: Bool = Bundle.main.object(forInfoDictionaryKey:"PacekilnAppStore") as? Bool == true,
         publicKey: Data? = Bundle.main.url(forResource:"PacekilnLicense",withExtension:"pub").flatMap { try? Data(contentsOf:$0) },
         defaults: UserDefaults = .standard) {
        self.usesAppStore = usesAppStore
        self.publicKey = publicKey
        self.defaults = defaults
    }

    var hasPro: Bool { active && (expiration.map { $0 > Date() } ?? true) }

    private static let licensePreference = "pacekiln.directLicense"
    var canActivateDirect: Bool { publicKey != nil }
    @Published private(set) var product: Product?
    @Published private(set) var active = false
    @Published private(set) var loading = false
    @Published private(set) var message: String?
    private var listener: Task<Void,Never>?

    func start() {
        if !usesAppStore {
            Task { await refreshEntitlement() }
            return
        }
        guard listener == nil else { return }
        listener = Task { [weak self] in
            for await update in Transaction.updates {
                guard let self else { return }
                guard case .verified(let transaction) = update, transaction.productID == Self.productID else { continue }
                await self.refreshEntitlement()
                await transaction.finish()
            }
        }
        Task { await refreshEntitlement() }
    }

    func refreshEntitlement() async {
        if !usesAppStore {
            let license = publicKey.flatMap { key in
                defaults.string(forKey:Self.licensePreference).flatMap { DirectLicense.verified($0,publicKey:key) }
            }
            expirationTimer?.invalidate()
            expiration = license?.expiresAt
            active = license != nil
            if let expiration {
                let timer = Timer(fire:expiration,interval:0,repeats:false) { [weak self] _ in
                    Task { @MainActor in await self?.refreshEntitlement() }
                }
                RunLoop.main.add(timer,forMode:.common)
                expirationTimer = timer
            }
            return
        }
        var entitled = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == Self.productID, transaction.revocationDate == nil,
               !transaction.isUpgraded { entitled = true }
        }
        active = entitled
    }

    func loadProduct() async {
        guard usesAppStore, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            product = try await Product.products(for:[Self.productID]).first { $0.type == .autoRenewable }
            message = product == nil ? "The App Store hasn’t made this subscription available." : nil
        } catch { message = "Could not load the subscription. Try again." }
    }

    func purchase() async {
        guard !loading, let product else { return }
        loading = true
        message = nil
        defer { loading = false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                guard transaction.productID == Self.productID else {
                    message = "The App Store returned an unexpected product."
                    return
                }
                await refreshEntitlement()
                await transaction.finish()
                if !active { message = "The App Store hasn’t confirmed access yet. Try Restore Purchases." }
            case .success(.unverified): message = "The App Store could not verify the purchase."
            case .pending: message = "Purchase pending. Access appears after the App Store confirms it."
            case .userCancelled: break
            @unknown default: message = "The App Store returned an unknown purchase result."
            }
        } catch { message = "Purchase could not be completed. Try again." }
    }

    func activate(_ code: String) async {
        guard !usesAppStore, let publicKey,
              DirectLicense.verified(code,publicKey:publicKey) != nil else {
            message = "The license code is invalid or has expired."
            return
        }
        defaults.set(code,forKey:Self.licensePreference)
        await refreshEntitlement()
        message = "License activated."
    }

    func restore() async {
        guard usesAppStore, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            try await AppStore.sync()
            await refreshEntitlement()
            message = active ? "Subscription restored." : "No active Pacekiln subscription was found."
        } catch { message = "Restore could not be completed. Try again." }
    }
}
