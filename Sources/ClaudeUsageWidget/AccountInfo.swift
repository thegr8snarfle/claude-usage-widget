import Foundation

/// Who's signed in to Claude Code and on what plan.
///
/// Read from `~/.claude.json` → `oauthAccount`, the profile Claude Code caches at
/// login. No network call, no auth, and deliberately no Keychain access (reading
/// the stored credential would raise a system prompt).
struct AccountInfo: Sendable {

    /// How this machine pays for Claude Code — which decides whether plan-limit
    /// instrumentation means anything at all.
    enum Auth: Sendable {
        /// A Claude subscription (Pro/Max/Team/Enterprise). Has sliding windows.
        case subscription
        /// API key / console billing: usage-based, so there is no session window.
        case apiOrConsole
        /// Nobody is signed in.
        case unauthenticated
    }

    let auth: Auth
    /// Raw `organizationType`, e.g. `claude_pro`. Kept for diagnostics.
    let planID: String?
    /// Human-facing plan name, e.g. "Pro" or "Max 20×".
    let planName: String?
    let displayName: String?
    let hasExtraUsageEnabled: Bool
    let trialEndsAt: Date?

    static let unauthenticated = AccountInfo(
        auth: .unauthenticated, planID: nil, planName: nil,
        displayName: nil, hasExtraUsageEnabled: false, trialEndsAt: nil
    )

    /// True when the account is on a plan whose limits this app can visualize.
    var isSubscription: Bool { auth == .subscription }

    /// Short status line for the header / `--dump`.
    var summary: String {
        switch auth {
        case .subscription:   return planName ?? "Subscription"
        case .apiOrConsole:   return "API billing"
        case .unauthenticated: return "Not signed in"
        }
    }

    /// Map `organizationType` to a display name. The values Claude Code ships
    /// today are claude_pro / claude_max / claude_max_5x / claude_max_20x /
    /// claude_team / claude_enterprise; anything unrecognized is prettified
    /// rather than dropped, so a future plan still renders something sensible.
    static func planName(for organizationType: String) -> String {
        switch organizationType {
        case "claude_pro":        return "Pro"
        case "claude_max":        return "Max"
        case "claude_max_5x":     return "Max 5×"
        case "claude_max_20x":    return "Max 20×"
        case "claude_team":       return "Team"
        case "claude_enterprise": return "Enterprise"
        default:
            let stripped = organizationType.hasPrefix("claude_")
                ? String(organizationType.dropFirst("claude_".count))
                : organizationType
            return stripped
                .split(separator: "_")
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                .joined(separator: " ")
        }
    }
}

extension AccountInfo.Auth: Equatable {}
