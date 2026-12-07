import Foundation

public protocol UsageProvider: Sendable {
    var id: ProviderID { get }
    func fetch(now: Date) async -> ProviderSnapshot
}

/// Shared failure → snapshot conversion so every provider reports the same
/// actionable states instead of disappearing from the panel.
func failureSnapshot(
    id: ProviderID,
    state: ProviderState,
    message: String,
    errorDetail: String? = nil,
    retryAfter: Date? = nil,
    plan: String? = nil,
    account: String? = nil,
    now: Date) -> ProviderSnapshot
{
    ProviderSnapshot(
        id: id,
        plan: plan,
        account: account,
        state: state,
        message: message,
        errorDetail: errorDetail,
        retryAfter: retryAfter,
        updatedAt: now)
}

func loginHint(for id: ProviderID) -> String {
    id.loginHint
}
