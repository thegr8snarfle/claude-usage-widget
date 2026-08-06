import Foundation

/// Reads the signed-in account/plan from `~/.claude.json` → `oauthAccount`.
///
/// Kept separate from `SessionUsageReader` so each stays focused on one JSON
/// subtree; both decode the same (already page-cached) file, which is cheap.
enum AccountReader {

    // Only the fields we need; the rest of the large config is ignored.
    private struct RawFile: Decodable {
        let oauthAccount: OAuthAccount?
    }
    private struct OAuthAccount: Decodable {
        let organizationType: String?
        let billingType: String?
        let displayName: String?
        let hasExtraUsageEnabled: Bool?
        let claudeCodeTrialEndsAt: String?
    }

    /// Returns `nil` only when the file can't be read or decoded (caller treats
    /// that as "unknown", not as "signed out" — an unreadable file is a
    /// different failure from an absent account).
    static func read(_ url: URL) -> AccountInfo? {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode(RawFile.self, from: data)
        else { return nil }

        // No cached profile ⇒ nobody has completed a login on this machine.
        guard let a = raw.oauthAccount else { return .unauthenticated }

        // `billingType` is "stripe_subscription" / "invoice" for real plans and
        // "none" for API-key use. Absent organizationType ⇒ not a plan account.
        let auth: AccountInfo.Auth
        if let type = a.organizationType, !type.isEmpty, a.billingType != "none" {
            auth = .subscription
        } else {
            auth = .apiOrConsole
        }

        return AccountInfo(
            auth: auth,
            planID: a.organizationType,
            planName: a.organizationType.map(AccountInfo.planName(for:)),
            displayName: a.displayName,
            hasExtraUsageEnabled: a.hasExtraUsageEnabled ?? false,
            trialEndsAt: DateUtil.parseISO(a.claudeCodeTrialEndsAt)
        )
    }
}
